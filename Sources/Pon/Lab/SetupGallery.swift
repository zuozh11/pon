#if DEBUG || PON_LAB
    import AppKit
    import SwiftUI

    /// Render only our own views, using in-memory snapshots. No actual settings
    /// are opened and neither permissions nor user preferences are changed.
    @MainActor
    enum SetupGallery {
        static func run(directory: URL) async throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let settings = Settings(defaults: nil)
            settings.login = false
            settings.loginPending = false
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: SetupGuide.size),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.backgroundColor = .clear
            window.isOpaque = false
            defer { window.close() }

            func render<V: View>(_ view: V, size: CGSize, name: String, scheme: ColorScheme) async throws {
                let prefix = scheme == .dark ? "dark-" : "light-"
                let host = NSHostingView(
                    rootView:
                        view
                        .environment(\.colorScheme, scheme)
                        .environment(\.controlActiveState, .key))
                host.sizingOptions = []
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.setContentSize(size)
                window.contentView = host
                host.frame = CGRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(75))
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                try await Gallery.save(
                    window, as: directory.appendingPathComponent(prefix + name + ".png"), viewOnly: true)
            }

            if CommandLine.arguments.contains("--desktop-compatibility") {
                let enabled = Dictionary(uniqueKeysWithValues: DesktopSettings.Conflict.allCases.map { ($0, true) })
                settings.desktop = DesktopSettings(enabled: enabled, stageManagerState: true)
                let ready = SetupFlow(snapshot: SetupSnapshot(trusted: true, capture: true))
                let view = SetupGuide(model: SetupModel(ready), settings: settings, still: 1) { _ in }
                try await render(view, size: SetupGuide.size, name: "desktop", scheme: .light)
                return
            }

            let initial = SetupSnapshot(trusted: false, capture: false)
            let active = SetupSnapshot(trusted: true, capture: false)
            let live = SetupSnapshot(trusted: true, capture: true)
            let keyboard = SetupSnapshot(trusted: true, service: .inputMissing, capture: false)
            let reconnect = SetupSnapshot(trusted: true, service: .reconnecting, capture: false)
            var skip = SetupFlow(snapshot: active)
            skip.skipPreview()
            var waiting = SetupFlow(snapshot: initial)
            waiting.wait()
            var success = waiting
            success.update(active)
            var previews = SetupFlow(snapshot: active)
            previews.wait()
            let scenes: [(String, SetupFlow, Double)] = [
                ("access", .init(snapshot: initial), 0.32),
                ("input", .init(snapshot: keyboard), 0.95),
                ("reconnect", .init(snapshot: reconnect), 1),
                ("previews", .init(snapshot: active), 1),
                ("review", .init(snapshot: live, requested: .access), 1),
                ("icons", skip, 0.55),
                ("ready", .init(snapshot: live), 1),
                ("paused", .init(snapshot: .init(trusted: true, service: .paused, capture: true)), 1),
                ("conflict", .init(snapshot: .init(trusted: true, service: .conflict, capture: true)), 1),
            ]
            for scheme in [ColorScheme.light, .dark] {
                for (name, flow, still) in scenes {
                    let view = SetupGuide(model: SetupModel(flow), settings: settings, still: still) { _ in }
                    try await render(view, size: SetupGuide.size, name: name, scheme: scheme)
                }
                var candidate = live
                candidate.thumbnails = false
                for (name, purpose, snapshot) in [
                    (
                        "candidate", SetupPurpose.prepare,
                        SetupSnapshot(trusted: false, capture: false, thumbnails: false)
                    ),
                    ("prepared", .prepare, candidate),
                    ("detached", .detached, candidate),
                ] {
                    let model = SetupModel(SetupFlow(snapshot: snapshot), purpose: purpose)
                    let view = SetupGuide(model: model, settings: settings, still: snapshot.trusted ? 1 : 0.74) {
                        _ in
                    }
                    try await render(view, size: SetupGuide.size, name: name, scheme: scheme)
                }
                for (name, flow) in [
                    ("hint", waiting), ("preview-hint", previews), ("help", previews), ("success", success),
                ] {
                    let model = SetupModel(flow)
                    model.help = name == "help"
                    if name == "preview-hint" { model.direction = "arrow.left" }
                    try await render(
                        SetupHint(model: model) { _ in }, size: SetupHint.size, name: name, scheme: scheme)
                }
            }
            print("Setup gallery", L10n.resources.preferredLocalizations.first ?? "?", directory.path)
        }
    }
#endif
