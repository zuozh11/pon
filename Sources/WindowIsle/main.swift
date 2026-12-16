import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.025)

if CommandLine.arguments.contains("--check-access") {
    Diagnostics.preflight()
    exit(0)
}
#if DEBUG || ISLE_LAB
    if let i = CommandLine.arguments.firstIndex(of: "--gallery"), CommandLine.arguments.indices.contains(i + 1) {
        let folder = URL(fileURLWithPath: CommandLine.arguments[i + 1])
        Task { @MainActor in
            do { try await Gallery.run(directory: folder) } catch {
                print("Gallery error: \(error)")
                exit(1)
            }
            exit(0)
        }
        app.run()
        exit(1)
    }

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

let bundleID = Bundle.main.bundleIdentifier ?? "local.zuozhi.EdgeIsland"
if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first(where: {
    $0.processIdentifier != getpid() && !$0.isTerminated
}) {
    if existing.executableURL?.lastPathComponent == "WindowIsle" {
        if !CommandLine.arguments.contains("--background") {
            DistributedNotificationCenter.default().postNotificationName(
                .init("local.zuozhi.WindowIsle.showSettings"), object: nil, userInfo: nil, deliverImmediately: true)
        }
    } else {
        print("EdgeIsland is still running. Close it before starting WindowIsle.")
        if !CommandLine.arguments.contains("--background") && !CommandLine.arguments.contains("--status-once") {
            let alert = NSAlert()
            alert.messageText = "请先退出旧版 EdgeIsland"
            alert.informativeText = "窗屿沿用原应用的授权。退出旧版再打开窗屿，就能避免同一次拖动被处理两次。"
            alert.runModal()
        }
    }
    exit(0)
}
let delegate = ApplicationDelegate()
app.delegate = delegate
withExtendedLifetime(delegate) { app.run() }
