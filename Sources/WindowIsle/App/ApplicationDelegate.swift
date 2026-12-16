import AppKit
import Darwin

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    let settings = Settings()
    private lazy var settingsWindow = SettingsWindow(settings)
    private lazy var hub = EventHub(settings: settings)
    private var status: StatusController?
    private var timer: Timer?
    private var signals: [DispatchSourceSignal] = []
    private var screenLayout: [CGDirectDisplayID: CGRect] = [:]
    private var permissionsAt: CFTimeInterval = 0
    private var workspaceSuspended = false
    private var locked = false
    private var sleeping = false
    private var lastStatus = ""
    private var starting = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        screenLayout = geometry()
        setupMenu()
        status = StatusController(settings: settings, host: settingsWindow, hub: hub)
        settings.changed = { [weak self] previous in
            guard let self else { return }
            if previous.appearance != self.settings.options.appearance {
                self.settingsWindow.window?.appearance = self.settings.options.appearance.value
            }
            self.hub.configure()
            self.syncStatus()
        }
        settings.requestAccess = { [weak self] in
            if !AXIsProcessTrusted() {
                let key = "AXTrustedCheckOptionPrompt"
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            }
            Settings.privacyPanel("Accessibility")
            self?.permissionsAt = 0
        }
        settings.requestCapture = { [weak self] in
            self?.hub.tiling.companion.requestPreviews()
            self?.permissionsAt = 0
        }
        subscribe()
        refresh()
        timer = MainLoop.timer(0.5, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 0.08
        for code in [SIGINT, SIGTERM] {
            signal(code, SIG_IGN)
            let handler = DispatchSource.makeSignalSource(signal: code, queue: .main)
            handler.setEventHandler { NSApp.terminate(nil) }
            handler.resume()
            signals.append(handler)
        }
        let args = CommandLine.arguments
        if args.contains("--settings")
            || (!args.contains("--background") && !UserDefaults.standard.bool(forKey: "WindowIsle.welcome"))
        {
            settingsWindow.show(.home)
            UserDefaults.standard.set(true, forKey: "WindowIsle.welcome")
        }
        if args.contains("--status-once") {
            print(
                "WindowIsle \(UI.version) status=\(settings.status) trusted=\(settings.trusted) thumbnails=\(settings.capture) keyboard=\(settings.keysReady) mouse=\(settings.mouseReady) screens=\(screenLayout.count)"
            )
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        for source in signals { source.cancel() }
        hub.stop()
        AXFrameApplier.finishPendingUpdates()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    private func syncStatus() {
        let value = settings.status
        guard value != lastStatus else { return }
        lastStatus = value
        status?.sync()
    }

    private func refresh() {
        let now = CACurrentMediaTime()
        if now >= permissionsAt {
            let trusted = AXIsProcessTrusted()
            let capture = CGPreflightScreenCaptureAccess()
            if settings.capture != capture { settings.capture = capture }
            if settings.trusted != trusted || starting {
                starting = false
                settings.trusted = trusted
                hub.configure()
            }
            permissionsAt = now + (trusted && settingsWindow.window == nil ? 5.0 : 1.5)
        }
        hub.health()
        syncStatus()
    }

    private func subscribe() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
            NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            workspace.addObserver(self, selector: #selector(workspaceEvent(_:)), name: name, object: nil)
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(
            self, selector: #selector(reopen), name: .init("local.zuozhi.WindowIsle.showSettings"), object: nil)
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            distributed.addObserver(self, selector: #selector(workspaceEvent(_:)), name: .init(name), object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(active),
            name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    @objc private func reopen() { settingsWindow.show() }

    @objc private func active() {
        permissionsAt = 0
        settings.syncLogin()
    }

    @objc private func workspaceEvent(_ notification: Notification) {
        switch notification.name {
        case NSWorkspace.willSleepNotification: sleeping = true
        case NSWorkspace.didWakeNotification: sleeping = false
        case NSWorkspace.sessionDidResignActiveNotification: workspaceSuspended = true
        case NSWorkspace.sessionDidBecomeActiveNotification: workspaceSuspended = false
        case .init("com.apple.screenIsLocked"): locked = true
        case .init("com.apple.screenIsUnlocked"): locked = false
        default: return
        }
        let suspended = sleeping || workspaceSuspended || locked
        if suspended != settings.suspended {
            settings.suspended = suspended
            permissionsAt = 0
            hub.configure()
            refresh()
        }
    }

    private func geometry() -> [CGDirectDisplayID: CGRect] {
        Dictionary(NSScreen.screens.map { ($0.displayID, $0.frame) }, uniquingKeysWith: { first, _ in first })
    }

    @objc private func screensChanged() {
        let next = geometry()
        // The Dock can change the visible frame while entering Mission Control.
        guard next != screenLayout else { return }
        screenLayout = next
        hub.drag.end()
        hub.tiling.interrupt(immediate: true)
        hub.mission.cancelAll()
    }

    private func setupMenu() {
        let menu = NSMenu()
        let appMenu = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        menu.addItem(appItem)
        appMenu.addItem(withTitle: "关于窗屿", action: #selector(about), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "设置…", action: #selector(preferences), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出窗屿", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "编辑")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        menu.addItem(editItem)
        for (text, selector, key) in [
            ("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"),
            ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: text, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        NSApp.mainMenu = menu
    }

    @objc private func preferences() { settingsWindow.show(.general) }
    @objc private func about() { settingsWindow.show(.about) }
}
