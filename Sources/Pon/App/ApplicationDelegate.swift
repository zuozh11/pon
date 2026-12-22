import AppKit
import Darwin
import PonLayout

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    let settings = Settings()
    private var legacy: LegacySession?
    private var checkingLegacy = false
    private var loginChecks: [Timer] = []
    private var terminating = false
    private var logout = false
    private lazy var settingsWindow = SettingsWindow(settings)
    private lazy var hub = EventHub(settings: settings)
    private var status: StatusController?
    private var assistant: SetupController?
    private var timer: Timer?
    private var signals: [DispatchSourceSignal] = []
    private var screenLayout: [CGDirectDisplayID: CGRect] = [:]
    private var permissionsAt: CFTimeInterval = 0
    private var workspaceSuspended = false
    private var locked = false
    private var sleeping = false
    private var lastStatus = ""
    private var starting = true
    var forwardOnly = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let event = NSAppleEventManager.shared().currentAppleEvent
        let login =
            event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == AEKeyword(keyAELaunchedAsLogInItem)
        if forwardOnly {
            // Wait for the open-application event so a login launch can stay silent.
            if !login {
                DistributedNotificationCenter.default().postNotificationName(
                    .init("local.zuozhi.Pull.showSettings"), object: nil,
                    userInfo: ["setup": args.contains("--setup"), "settings": args.contains("--settings")],
                    deliverImmediately: true)
            }
            NSApp.terminate(nil)
            return
        }
        for code in [SIGINT, SIGTERM] {
            signal(code, SIG_IGN)
            let handler = DispatchSource.makeSignalSource(signal: code, queue: .main)
            handler.setEventHandler { NSApp.terminate(nil) }
            handler.resume()
            signals.append(handler)
        }
        screenLayout = geometry()
        var rememberRequest = args.contains("--take-over") && !args.contains("--status-once")
        #if DEBUG || PON_LAB
            if args.contains("--transient-test") { rememberRequest = false }
        #endif
        let restoreOnly = args.contains("--restore-originals")
        let takeover = args.contains("--take-over") || (settings.manageLegacy && !args.contains("--status-once"))
        let previous = LegacySession()
        if restoreOnly || (!takeover && previous.count > 0) {
            let ok = previous.restore()
            if restoreOnly || args.contains("--background") {
                print("Restored=\(ok)")
                fflush(stdout)
                NSApp.terminate(nil)
                return
            }
            settings.takeoverError =
                ok ? L10n.text("app.takeover.restored", L10n.brand) : L10n.text("app.takeover.partial")
        } else if takeover {
            takeOver(save: rememberRequest)
        } else if !LegacySession.edgeInstances.isEmpty || LegacySession.cursorRunning
            || LegacySession.missionRunning() == true
        {
            settings.takeoverError = L10n.text("app.takeover.detected", L10n.brand)
        }
        settings.retryTakeover = { [weak self] in
            guard let self else { return }
            self.takeOver(save: true)
            self.permissionsAt = 0
            self.starting = true
            self.refresh()
        }
        setupMenu()
        status = StatusController(settings: settings, host: settingsWindow, hub: hub)
        settings.changed = { [weak self] previous in
            guard let self else { return }
            if previous.showMenuBarIcon != self.settings.options.showMenuBarIcon {
                // Visibility is independent of the service status cached by syncStatus().
                self.status?.sync()
                var otherChanges = previous
                otherChanges.showMenuBarIcon = self.settings.options.showMenuBarIcon
                if otherChanges == self.settings.options { return }
            }
            if previous.appearance != self.settings.options.appearance {
                self.settingsWindow.window?.appearance = self.settings.options.appearance.value
            }
            if previous.appearance != self.settings.options.appearance
                || previous.animate != self.settings.options.animate
            {
                self.assistant?.appearanceChanged()
            }
            self.hub.configure()
            self.syncStatus()
        }
        settings.beginSetup = { [weak self] requested in self?.presentSetup(requested) }
        subscribe()
        refresh()
        timer = MainLoop.timer(0.5, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 0.08
        if !args.contains("--status-once") {
            PonUpdates.shared.start()
            route(
                background: login || args.contains("--background"), setup: args.contains("--setup"),
                preferences: args.contains("--settings"))
        }
        if args.contains("--status-once") {
            print(
                "\(L10n.brand) \(UI.version) status=\(settings.status) trusted=\(settings.trusted) thumbnails=\(settings.capture) keyboard=\(settings.keysReady) mouse=\(settings.mouseReady) screens=\(screenLayout.count) temporary=\(legacy?.count ?? 0)"
            )
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !forwardOnly { route(reopen: true) }
        return true
    }

    private func route(
        background: Bool = false, reopen: Bool = false, setup: Bool = false, preferences: Bool = false
    ) {
        if reopen { recheck() }
        let defaults = UserDefaults.standard
        let welcomed =
            defaults.bool(forKey: SetupController.welcomed)
            && !defaults.bool(forKey: SetupController.pending)
        let destination = SetupLaunch.destination(
            background: background, explicitSetup: setup || (reopen && assistant != nil && !preferences),
            explicitSettings: preferences, welcomed: welcomed, snapshot: .read(settings),
            showMenuBarIcon: settings.options.showMenuBarIcon)
        switch destination {
        case .assistant: presentSetup(nil)
        case .settings:
            settingsWindow.show(
                settings.options.showMenuBarIcon && settings.takeoverError == nil ? .home : .general)
        case .none: if reopen { settingsWindow.show() }
        }
    }

    private func presentSetup(_ requested: SetupStep?) {
        guard !terminating else { return }
        recheck()
        settings.syncLogin()
        if let assistant {
            assistant.show(requested)
            return
        }
        settings.refreshDesktop()
        let controller = SetupController(
            settings: settings, requested: requested, recheck: { [weak self] in self?.recheck() },
            finish: { [weak self] preferences in
                self?.assistant = nil
                if preferences, let self {
                    self.settingsWindow.show(self.settings.running ? .home : .general)
                }
            })
        assistant = controller
        controller.show()
    }

    private func recheck() {
        permissionsAt = 0
        refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !forwardOnly else { return }
        terminating = true
        assistant?.stop()
        assistant = nil
        timer?.invalidate()
        for check in loginChecks { check.invalidate() }
        for source in signals { source.cancel() }
        hub.stop()
        AXFrameApplier.finishPendingUpdates()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        if let legacy, !legacy.restore(logout: logout) {
            NSLog("%@ could not restart %@", L10n.brand, legacy.summary)
        }
    }

    private func takeOver(save: Bool) {
        guard !terminating else { return }
        if legacy != nil {
            hub.stop()
            AXFrameApplier.finishPendingUpdates()
        }
        // Create the actual ports disabled first. A failed port installation
        // must never displace a working legacy tool.
        guard hub.prepareTakeover() else {
            return handBack(L10n.text("app.takeover.access"), checkInput: true)
        }
        let peers = LegacySession.edgeInstances
        let session = legacy ?? LegacySession()
        legacy = session
        guard peers.count <= 1, session.begin(edge: peers.first) else {
            return handBack(L10n.text("app.takeover.conflict"))
        }
        if save { settings.manageLegacy = true }
        settings.takeoverNeedsInput = false
        settings.takeoverError = nil
        settings.legacySummary = session.summary
        starting = true
        permissionsAt = 0
        scheduleConflictChecks()
    }

    private func handBack(_ reason: String, checkInput: Bool = false) {
        settings.takeoverNeedsInput = checkInput
        for check in loginChecks { check.invalidate() }
        settings.takeoverError = reason
        hub.stop()
        AXFrameApplier.finishPendingUpdates()
        if !(legacy ?? LegacySession()).restore() {
            settings.takeoverNeedsInput = false
            settings.takeoverError = L10n.text("app.takeover.failed")
        }
        legacy = nil
        settings.legacySummary = ""
    }

    private func scheduleConflictChecks() {
        guard legacy != nil, !terminating else { return }
        for check in loginChecks { check.invalidate() }
        loginChecks = [1.5, 6.0, 20.0].map { delay in
            MainLoop.timer(delay) { [weak self] _ in self?.checkConflict() }
        }
    }

    // Only recheck during login or after a legacy application relaunch.
    // The IPC query stays off the event-tap thread.
    private func checkConflict() {
        guard !checkingLegacy, !terminating, let active = legacy else { return }
        checkingLegacy = true
        Task { [weak self, weak active] in
            let conflict = await Task.detached {
                LegacySession.cursorRunning || LegacySession.missionRunning() == true
            }.value
            guard let self else { return }
            self.checkingLegacy = false
            guard let active, self.legacy === active, !self.terminating, !self.logout,
                conflict || !LegacySession.edgeInstances.isEmpty
            else { return }
            self.takeOver(save: false)
            self.refresh()
        }
    }

    private func syncStatus() {
        let value = settings.status
        guard value != lastStatus else { return }
        lastStatus = value
        status?.sync()
    }

    private func refresh() {
        settings.supportEvents.expire()
        let now = CACurrentMediaTime()
        if now >= permissionsAt || assistant?.awaitingPermission == true {
            if assistant != nil || settingsWindow.window != nil { settings.refreshDesktop() }
            let trusted = AXIsProcessTrusted()
            let capture = CGPreflightScreenCaptureAccess()
            if settings.capture != capture { settings.capture = capture }
            if !trusted && legacy != nil {
                handBack(L10n.text("app.takeover.revoked"))
            }
            if settings.trusted != trusted || starting {
                starting = false
                settings.trusted = trusted
                hub.configure()
            }
            permissionsAt = now + (trusted && settingsWindow.window == nil ? 5.0 : 1.5)
        }
        hub.health()
        if legacy != nil && settings.running && settings.waitingForTap {
            handBack(L10n.text("app.takeover.stopped"), checkInput: true)
        }
        syncStatus()
        assistant?.refresh()
    }

    private func subscribe() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(launched(_:)),
            name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        workspace.addObserver(
            self, selector: #selector(logoutBegan), name: NSWorkspace.willPowerOffNotification, object: nil)
        for name in [
            NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
            NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            workspace.addObserver(self, selector: #selector(workspaceEvent(_:)), name: name, object: nil)
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(
            self, selector: #selector(reopen(_:)), name: .init("local.zuozhi.Pull.showSettings"), object: nil)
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

    @objc private func launched(_ notification: Notification) {
        guard legacy != nil,
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            ["org.hammerspoon.Hammerspoon", "local.zuozhi.EdgeIsland"].contains(app.bundleIdentifier ?? ""),
            app.processIdentifier != getpid()
        else { return }
        scheduleConflictChecks()
    }

    @objc private func logoutBegan() { logout = true }

    @objc private func reopen(_ notification: Notification) {
        route(
            reopen: true, setup: notification.userInfo?["setup"] as? Bool == true,
            preferences: notification.userInfo?["settings"] as? Bool == true)
    }

    @objc private func active() {
        permissionsAt = 0
        settings.syncLogin()
        if !terminating && (assistant != nil || settingsWindow.window != nil) { refresh() }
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
        appMenu.addItem(
            withTitle: L10n.text("app.menu.about", L10n.brand), action: #selector(about), keyEquivalent: ""
        ).target = self
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: L10n.text("app.menu.settings"), action: #selector(preferences), keyEquivalent: ","
        ).target = self
        appMenu.addItem(
            withTitle: L10n.text("settings.setup.menu"), action: #selector(setupGuide), keyEquivalent: ""
        ).target = self
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: L10n.text("app.menu.quit", L10n.brand),
            action: #selector(quitPon), keyEquivalent: "q"
        ).target = self
        let edit = NSMenu(title: L10n.text("app.menu.edit"))
        let editItem = NSMenuItem()
        editItem.submenu = edit
        menu.addItem(editItem)
        for (text, selector, key) in [
            (L10n.text("app.menu.undo"), "undo:", "z"),
            (L10n.text("app.menu.redo"), "redo:", "Z"),
            (L10n.text("app.menu.cut"), "cut:", "x"),
            (L10n.text("app.menu.copy"), "copy:", "c"),
            (L10n.text("app.menu.paste"), "paste:", "v"),
            (L10n.text("app.menu.selectAll"), "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: text, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        NSApp.mainMenu = menu
    }

    @objc private func quitPon() { confirmPonQuit() }
    @objc private func setupGuide() { presentSetup(nil) }
    @objc private func preferences() { settingsWindow.show(.general) }
    @objc private func about() { settingsWindow.show(.about) }
}
