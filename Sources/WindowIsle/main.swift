import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.025)

if CommandLine.arguments.contains("--check-access") {
    Diagnostics.preflight()
    exit(0)
}
#if DEBUG
if CommandLine.arguments.contains("--verify-windows") {
    Task { @MainActor in
        let result = await LiveChecks().run()
        exit(result ? 0 : 1)
    }
    app.run()
    exit(1)
}
if CommandLine.arguments.contains("--inspect-overview") {
    Diagnostics.inspectOverview()
    exit(0)
}
#endif
