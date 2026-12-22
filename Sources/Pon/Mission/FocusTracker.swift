import AppKit

private func focusChanged(
    _ observer: AXObserver, _ element: AXUIElement, _ name: CFString,
    _ context: UnsafeMutableRawPointer?
) {
    guard let context else { return }
    let watcher = Unmanaged<FocusTracker>.fromOpaque(context).takeUnretainedValue()
    let source = ObjectIdentifier(observer)
    MainActor.assumeIsolated { watcher.focusChangedByApp(source) }
}

/// Only subscribe to the front application's window. Mission Control hover
/// never enters the history. A short poll covers apps with no AX notifications.
@MainActor
final class FocusTracker {
    private var recents = WindowRecents()
    private var screens = ScreenHistory()
    private var observer: AXObserver?
    private var pid: pid_t?
    private var activation: NSObjectProtocol?
    private var retry: Timer?
    private var notification: Task<Void, Never>?
    private weak var recentActivation: NSRunningApplication?
    private var retryUntil: CFTimeInterval = 0
    private(set) var frozen = false
    var history: [WindowTarget] { recents.history }

    func start() {
        guard activation == nil else { return }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.refresh(app) }
        }
        refresh()
    }

    func stop() {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        reset()
        frozen = false
        recentActivation = nil
    }

    private func reset() {
        notification?.cancel()
        notification = nil
        retry?.invalidate()
        retry = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        pid = nil
    }

    var front: NSRunningApplication? {
        if CACurrentMediaTime() < retryUntil, let recentActivation, !recentActivation.isTerminated {
            return recentActivation
        }
        return NSWorkspace.shared.frontmostApplication
    }

    static func frontmost(_ application: NSRunningApplication? = nil) -> WindowTarget? {
        guard let app = application ?? NSWorkspace.shared.frontmostApplication else { return nil }
        guard app.processIdentifier == getpid() else { return SystemWindow.frontmost(app) }
        return SettingsWindow.focusedTarget
    }

    // The app may still be inside makeKeyWindow when its notification
    // arrives. Never wait for its AX response on the input run loop.
    fileprivate func focusChangedByApp(_ source: ObjectIdentifier) {
        guard let observer, ObjectIdentifier(observer) == source, !frozen, let pid else { return }
        notification?.cancel()
        notification = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let target = await Self.focusedWindow(pid)
            guard !Task.isCancelled, let self, !self.frozen, self.pid == pid,
                self.front?.processIdentifier == pid, let target, target.pid == pid
            else { return }
            self.remember(target)
        }
    }

    private nonisolated static func focusedWindow(_ pid: pid_t) async -> WindowTarget? {
        SystemWindow.application(pid).element(kAXFocusedWindowAttribute).flatMap(WindowTarget.init)
    }

    private func remember(_ target: WindowTarget) {
        if target != history.first, let frame = target.switchFrame, let display = NSScreen.owning(frame) {
            screens.remember(target, on: display.displayID)
        }
        recents.remember(target)
    }

    func refresh(_ activated: NSRunningApplication? = nil) {
        guard activation != nil, !frozen, let application = activated ?? front else { return }
        notification?.cancel()
        let newPID = application.processIdentifier
        if activated != nil || pid != newPID {
            recentActivation = application
            retryUntil = CACurrentMediaTime() + 0.2
        }
        if pid != newPID {
            reset()
            pid = newPID
            var candidate: AXObserver?
            if newPID != getpid(), AXObserverCreate(newPID, focusChanged, &candidate) == .success, let candidate {
                let app = SystemWindow.application(newPID)
                let result = AXObserverAddNotification(
                    candidate, app, kAXFocusedWindowChangedNotification as CFString,
                    Unmanaged.passUnretained(self).toOpaque())
                if result == .success {
                    observer = candidate
                    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(candidate), .commonModes)
                }
            }
        }
        if let target = Self.frontmost(application) {
            remember(target)
        } else if newPID != getpid(), CACurrentMediaTime() < retryUntil && retry == nil {
            retry = MainLoop.timer(0.03) { [weak self] _ in
                self?.retry = nil
                self?.refresh()
            }
        }
    }

    func health() {
        if observer == nil || pid != NSWorkspace.shared.frontmostApplication?.processIdentifier { refresh() }
    }

    func normalize(_ aliases: [WindowTarget: WindowTarget]) {
        recents.normalize(aliases)
        screens.normalize(aliases)
    }

    func freeze(
        _ stack: [(target: WindowTarget, frame: CGRect)], candidates: [CGDirectDisplayID: [WindowTarget]],
        smartQuickSwitch: Bool, aliases: [WindowTarget: WindowTarget] = [:]
    ) -> (restore: WindowTarget?, entries: [CGDirectDisplayID: ScreenHistory.Entry]) {
        let visible = stack.map(\.target)
        notification?.cancel()
        frozen = true
        let app = front
        let owned = visible.filter { $0.pid == app?.processIdentifier && $0.pid != getpid() }
        let focused = Self.frontmost(app).map { aliases[$0] ?? $0 }
        let source = focused ?? owned.first(where: { $0 == history.first }) ?? owned.first
        let certain = focused != nil || owned.count == 1
        if certain, let source {
            recents.remember(source)
            if let id = candidates.first(where: { $0.value.contains(source) })?.key {
                screens.remember(source, on: id)
            }
        }
        let displays = Dictionary(uniqueKeysWithValues: NSScreen.screens.map { ($0.displayID, flip($0.frame)) })
        return (
            certain ? source : nil,
            screens.entries(
                candidates: candidates, stack: stack, displays: displays, smartQuickSwitch: smartQuickSwitch)
        )
    }

    func resume() {
        frozen = false
        recentActivation = nil
        refresh()
    }
}
