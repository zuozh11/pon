import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.025)

if CommandLine.arguments.contains("--check-access") {
    Diagnostics.preflight()
    exit(0)
}
#if DEBUG || ISLE_LAB
    if let i = CommandLine.arguments.firstIndex(of: "--setup-film"), CommandLine.arguments.indices.contains(i + 1) {
        do {
            let folder = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            try SetupFilm(folder, night: CommandLine.arguments.contains("--night"))
                .render(proof: CommandLine.arguments.contains("--proof"))
        } catch {
            FileHandle.standardError.write(Data("Setup movie: \(error)\n".utf8))
            exit(1)
        }
        exit(0)
    }
    if let i = CommandLine.arguments.firstIndex(of: "--setup-gallery"),
        CommandLine.arguments.indices.contains(i + 1)
    {
        let folder = URL(fileURLWithPath: CommandLine.arguments[i + 1])
        Task { @MainActor in
            do {
                if CommandLine.arguments.contains("--check-guide") {
                    try await SetupChecks().run(folder)
                } else {
                    try await SetupGallery.run(directory: folder)
                }
            } catch {
                print("Setup gallery error: \(error)")
                exit(1)
            }
            exit(0)
        }
        app.run()
        exit(1)
    }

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

let args = CommandLine.arguments
let preparation = SignaturePreparation.purpose(
    for: Bundle.main.bundleURL, requested: args.contains("--prepare-access"))
if args.contains("--prepare-access") && preparation == .service { exit(2) }
if preparation != .service {
    let delegate = SignaturePreparation(preparation)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
    exit(0)
}
let background = args.contains("--background") || args.contains("--status-once")
let lease: FileHandle?
do {
    lease = ServiceInstance.hasOlderCopy ? nil : try ServiceInstance.claim()
} catch {
    NSLog("%@ cannot reserve the window service: %@", L10n.brand, String(describing: error))
    exit(1)
}
let duplicate = lease == nil
if duplicate && background { exit(0) }
let serviceLaunch = !duplicate && !args.contains("--restore-originals") && !args.contains("--status-once")
let freshInstall = serviceLaunch && Upgrade.importIfNeeded()
let delegate = ApplicationDelegate()
#if PULL_UPDATES && !DEBUG && !ISLE_LAB
    if freshInstall, Bundle.main.bundleIdentifier == "local.zuozhi.Pull",
       Bundle.main.bundleURL.pathExtension == "app", !delegate.settings.login {
        delegate.settings.setLogin(true)
    }
#endif
delegate.forwardOnly = duplicate
app.delegate = delegate
withExtendedLifetime((delegate, lease)) { app.run() }
