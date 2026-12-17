import AppKit

/// A signed candidate may need its own grants before it can replace the live
/// copy. This process runs only the guide. No window manager, migration, tray,
/// login registration or persistent input listener is started.
@MainActor
final class SignaturePreparation: NSObject, NSApplicationDelegate {
    private let settings = Settings(defaults: nil)
    private var guide: SetupController?
    private var timer: Timer?
    private let purpose: SetupPurpose
    private var lastProbe: CFTimeInterval = 0

    // Kept separate from out/release, so rebuilding the main app cannot replace
    // a candidate being dragged into Settings. After macOS Quit & Reopen there
    // may no longer be an installer waiting on this process's stdout.
    static func purpose(for bundle: URL, requested: Bool) -> SetupPurpose {
        guard bundle.standardizedFileURL.path.hasSuffix("/signature-preflight/release/Pull.app") else {
            return .service
        }
        return requested ? .prepare : .detached
    }

    init(_ purpose: SetupPurpose) {
        self.purpose = purpose
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        settings.options.thumbnails = false
        refresh(force: true)
        let guide = SetupController(
            settings: settings, requested: nil, purpose: purpose,
            recheck: { [weak self] in self?.refresh(force: true) },
            finish: { _ in NSApp.terminate(nil) })
        guide.proceed = { [weak self] in
            guard let self, self.purpose == .prepare, self.settings.running, !self.settings.secure,
                !self.settings.waitingForTap
            else { return }
            print("Pull-Continue-Installation")
            fflush(stdout)
            NSApp.terminate(nil)
        }
        self.guide = guide
        guide.show()
        timer = MainLoop.timer(0.5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        refresh(force: true)
        guide?.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        guide?.stop()
    }

    private func refresh(force: Bool = false) {
        let now = CACurrentMediaTime()
        let trusted = AXIsProcessTrusted()
        let secure = SystemWindow.secureInput
        if settings.secure != secure { settings.secure = secure }
        if settings.trusted != trusted { settings.trusted = trusted }
        if !trusted || secure {
            if settings.keysReady { settings.keysReady = false }
            if settings.mouseReady { settings.mouseReady = false }
            lastProbe = 0
        } else if force || (settings.waitingForTap && now - lastProbe > 0.85) {
            // The test tap is invalidated immediately, even when it succeeds.
            let ok = Diagnostics.canConnect(trusted: true)
            lastProbe = now
            if settings.mouseReady != ok { settings.mouseReady = ok }
            if settings.keysReady != ok { settings.keysReady = ok }
        }
        guide?.refresh()
    }
}
