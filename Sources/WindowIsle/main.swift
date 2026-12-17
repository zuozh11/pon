import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.025)

if CommandLine.arguments.contains("--check-access") {
    Diagnostics.preflight()
    exit(0)
}
#if DEBUG || ISLE_LAB
    if CommandLine.arguments.contains("--showcase") {
        do { try Showcase().render() } catch {
            FileHandle.standardError.write(Data("Showcase: \(error)\n".utf8))
            exit(1)
        }
        exit(0)
    }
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

let bundleID = Bundle.main.bundleIdentifier ?? "local.zuozhi.Pull"
let peers = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
    $0.processIdentifier != getpid() && !$0.isTerminated
}
let args = CommandLine.arguments
let background = args.contains("--background") || args.contains("--status-once")
if peers.contains(where: { $0.executableURL?.lastPathComponent == "Pull" }) {
    if !background {
        DistributedNotificationCenter.default().postNotificationName(
            .init("local.zuozhi.Pull.showSettings"), object: nil, userInfo: nil, deliverImmediately: true)
    }
    exit(0)
}
if !args.contains("--restore-originals") && !args.contains("--status-once") {
    Upgrade.importIfNeeded()
}
let delegate = ApplicationDelegate()
app.delegate = delegate
withExtendedLifetime(delegate) { app.run() }
