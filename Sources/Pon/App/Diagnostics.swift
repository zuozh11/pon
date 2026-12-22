import AppKit
import PonLayout

@MainActor
enum Diagnostics {
    static func canConnect(trusted: Bool) -> Bool {
        let filter =
            trusted
            ? CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
                eventsOfInterest: (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.leftMouseDown.rawValue),
                callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil
            ) : nil
        if let filter { CFMachPortInvalidate(filter) }
        return filter != nil
    }

    static func preflight() {
        let language = L10n.resources.preferredLocalizations.first ?? "unknown"
        print("App=\(L10n.brand) language=\(language) home=\(Pane.home.title)")
        let trusted = AXIsProcessTrusted()
        let connected = canConnect(trusted: trusted)
        print(
            "AX=\(trusted) tap=\(connected) previews=\(CGPreflightScreenCaptureAccess()) "
                + "ids=\(SystemWindow.supportsNumbers) overview=\(SystemWindow.supportsDock) "
                + "screens=\(NSScreen.screens.count) secure=\(SystemWindow.secureInput)")
    }

    #if DEBUG || PON_LAB
        static func inspectOverview() {
            preflight()
            guard AXIsProcessTrusted(), !SystemWindow.secureInput, !OverviewSnapshot.isPresent() else { return }
            let source = SystemWindow.frontmost()
            let pointer = MainLoop.pointer
            print("focused=\(source != nil) screenIDs=\(NSScreen.screens.map(\.displayID))")
            let start = CACurrentMediaTime()
            SystemWindow.toggleOverview()
            var opened = false
            var last = -1.0
            while CACurrentMediaTime() - start < 1.2 {
                _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.025))
                let elapsed = CACurrentMediaTime() - start
                guard elapsed - last > 0.09 else { continue }
                last = elapsed
                let before = CACurrentMediaTime()
                guard let snapshot = OverviewSnapshot.read() else { continue }
                opened = true
                let read = CACurrentMediaTime() - before
                let count = Dictionary(grouping: snapshot.items, by: \.display).mapValues(\.count)
                let sourceVisible = snapshot.item(source) != nil
                let live = snapshot.items.filter(\.landed).count
                let hits = snapshot.items.filter { $0.matches(snapshot.hovered($0.frame.center, exact: true)) }
                    .count
                print(
                    "\(Int(elapsed * 1000))ms latency=\(Int(read * 1000))ms windows=\(count) source=\(sourceVisible) landed=\(live) exact=\(hits)"
                )
            }
            if opened && OverviewSnapshot.isPresent() {
                SystemWindow.toggleOverview()
                let deadline = Date(timeIntervalSinceNow: 2)
                while OverviewSnapshot.isPresent() && Date() < deadline {
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
                if let source, !OverviewSnapshot.isPresent(), MainLoop.pointer == pointer,
                    source != SystemWindow.frontmost()
                {
                    source.focus()
                }
            }
            print(
                "opened=\(opened) exited=\(!OverviewSnapshot.isPresent()) focusPreserved=\(SystemWindow.frontmost() == source)"
            )
        }
    #endif
}
