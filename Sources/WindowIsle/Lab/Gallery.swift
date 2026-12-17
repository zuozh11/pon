#if DEBUG || ISLE_LAB
    import AppKit
    import SwiftUI
    @preconcurrency import ScreenCaptureKit

    @MainActor
    enum Gallery {
        static func save(_ window: NSWindow, as url: URL, viewOnly: Bool = false) async throws {
            if #available(macOS 14, *), !viewOnly, CommandLine.arguments.contains("--capture-own-windows"),
                CGPreflightScreenCaptureAccess()
            {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                if let item = content.windows.first(where: {
                    $0.windowID == window.windowNumber && $0.owningApplication?.processID == getpid()
                }) {
                    let filter = SCContentFilter(desktopIndependentWindow: item)
                    let config = SCStreamConfiguration()
                    config.width = Int(item.frame.width * 2)
                    config.height = Int(item.frame.height * 2)
                    config.showsCursor = false
                    config.ignoreShadowsSingleWindow = true
                    let cg = try await SCScreenshotManager.captureImage(
                        contentFilter: filter, configuration: config)
                    guard let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
                    else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    try data.write(to: url)
                    return
                }
            }
            let content = window.contentView
            let frameView = window.styleMask.contains(.titled) ? content?.superview : nil
            guard let view = frameView ?? content,
                let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { throw CocoaError(.fileWriteUnknown) }
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: url)
        }

        private static func extras(settings: Settings, folder: URL) async throws {
            let test = StatusPopover(
                settings: settings, library: settings.library,
                focused: "IsleNotes", run: { _ in }, show: { _ in }, recall: { _ in })
            let holder = NSHostingController(rootView: test)
            if let anchor = NSApp.windows.first(where: { $0.isVisible && $0.title == L10n.text("settings.window.title", L10n.brand) })?.contentView {
                let pop = NSPopover()
                pop.animates = false
                pop.contentViewController = holder
                pop.show(
                    relativeTo: .init(x: 330, y: anchor.bounds.midY, width: 8, height: 10), of: anchor,
                    preferredEdge: .maxX)
                if let bubble = holder.view.window {
                    for (mode, label) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
                        pop.appearance = NSAppearance(named: mode)
                        try await Task.sleep(for: .milliseconds(310))
                        // A popover shares a compositing group with its parent.
                        // ScreenCaptureKit may scale both into the popover's bounds.
                        try await save(
                            bubble, as: folder.appendingPathComponent(label + "-menu.png"), viewOnly: true)
                    }
                }
                pop.close()
            }
            guard let screen = NSScreen.main else { return }
            let model = Island.near(flip(screen.visibleFrame).center, in: flip(screen.visibleFrame))
            let picker = PickerView()
            picker.tint = settings.options.tint.color
            picker.model = model
            let panel = Overlay(picker, level: NSWindow.Level.floating.rawValue)
            panel.setFrame(flip(model.frame), display: true)
            panel.orderFrontRegardless()
            defer { panel.clear() }
            picker.selection = 0
            try await Task.sleep(for: .milliseconds(490))
            try await save(panel, as: folder.appendingPathComponent("island.png"))
            picker.selection = 9
            try await Task.sleep(for: .milliseconds(50))
            try await save(panel, as: folder.appendingPathComponent("island-flight.png"))
            try await Task.sleep(for: .milliseconds(195))
            try await save(panel, as: folder.appendingPathComponent("island-landing.png"))
            let area = flip(screen.visibleFrame)
            let shelf = Island.near(area.center, in: area, favorites: 3)
            picker.model = shelf
            panel.setFrame(flip(shelf.frame), display: true)
            picker.favorites = sampleScenes(in: area)
            picker.selection = nil
            picker.chosen = picker.favorites[1].id
            try await Task.sleep(for: .milliseconds(500))
            try await save(panel, as: folder.appendingPathComponent("island-favorites.png"))
        }

        static func sampleScenes(in area: CGRect) -> [SavedLayout.Match] {
            let english = !(L10n.resources.preferredLocalizations.first?.lowercased().hasPrefix("zh") ?? false)
            let fixtures: [(String, [Tile], [String])] = english ? [
                ("Read Together", [.left, .right], ["Preview", "Notes"]),
                ("Code", [.left, .tr, .br], ["IDEA", "Codex", "Chrome"]),
                ("Sort Photos", [.leading, .last], ["Photos", "Finder"]),
            ] : [
                ("并肩阅读", [.left, .right], ["预览", "备忘录"]),
                ("写代码", [.left, .tr, .br], ["IDEA", "Codex", "Chrome"]),
                ("整理照片", [.leading, .last], ["照片", "访达"]),
            ]
            return fixtures.enumerated().map { i, sample in
                let candidates = sample.1.enumerated().map { j, tile in
                    SavedLayout.Candidate(
                        id: .init(pid: 0, number: UInt32(j + 1)), name: sample.2[j],
                        bundle: "fixture.\(j)", rect: tile.frame(area))
                }
                let layout = SavedLayout(
                    name: sample.0,
                    slots: candidates.map {
                        SavedLayout.Slot(bundle: $0.bundle, name: $0.name, rect: $0.rect, area: area, spacing: 10)
                    })
                return SavedLayout.Match(layout: layout, windows: candidates, source: i == 1 ? 1 : 0)
            }
        }

        private static func saveLandscape(_ mode: Appearance, to directory: URL) throws {
            let coast = ImageRenderer(
                content: IsleLandscape(night: mode == .dark).frame(width: 896, height: 378))
            coast.scale = 2
            if let cg = coast.cgImage {
                try NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(
                    to: directory.appendingPathComponent(mode == .dark ? "night.png" : "day.png"))
            }
        }

        /// An offscreen contact sheet for development Macs. Do not activate the app,
        /// touch real windows, or request any system permissions.
        static func renderOffscreen(directory: URL) async throws {
            let settings = Settings(defaults: nil)
            settings.trusted = true
            settings.keysReady = true
            settings.mouseReady = true
            settings.capture = true
            let nav = SettingsNavigation()
            let args = CommandLine.arguments
            let size = args.contains("--compact") ? CGSize(width: 834, height: 640) : CGSize(width: 936, height: 720)
            let homeOnly = args.contains("--home-only")
            let setupOnly = args.contains("--setup-pages")
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.backgroundColor = .windowBackgroundColor
            defer { window.close() }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            func render<V: View>(_ view: V, _ file: String, _ dimensions: CGSize) async throws {
                let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).environment(\.controlActiveState, .key))
                host.sizingOptions = []
                window.setContentSize(dimensions)
                window.contentView = host
                host.frame = CGRect(origin: .zero, size: dimensions)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(file.hasSuffix("-snap") ? 600 : 120))
                host.layoutSubtreeIfNeeded()
                if file.hasSuffix("-snap") {
                    func finish(_ v: NSView) {
                        if let sample = v as? PickerView {
                            sample.stopFlight()
                            sample.updateLayer()
                        }
                        for child in v.subviews { finish(child) }
                    }
                    finish(host)
                }
                host.displayIfNeeded()
                try await save(window, as: directory.appendingPathComponent(file + ".png"), viewOnly: true)
            }
            print("Locale", L10n.resources.preferredLocalizations.first ?? "?", L10n.brand, Pane.home.title)
            for mode in [Appearance.light, Appearance.dark] {
                try saveLandscape(mode, to: directory)
                settings.options.appearance = mode
                let scheme: ColorScheme = mode == .light ? .light : .dark
                let name = mode == .light ? "light-" : "dark-"
                window.appearance = mode.value
                for pane in Pane.allCases where !homeOnly || pane == .home {
                    if setupOnly && pane != .about && pane != .general { continue }
                    nav.pane = pane
                    try await render(
                        SettingsView(settings: settings, navigation: nav).environment(\.colorScheme, scheme),
                        name + pane.file, size)
                }
                if !homeOnly {
                    var flow = SetupFlow(snapshot: SetupSnapshot(trusted: true, capture: false))
                    flow.wait()
                    let hint = SetupHint(model: SetupModel(flow)) { _ in }
                    try await render(hint.environment(\.colorScheme, scheme), name + "permission", SetupHint.size)
                    if setupOnly { continue }
                    let menu = StatusPopover(
                        settings: settings, library: settings.library, focused: "Finder",
                        run: { _ in }, show: { _ in }, recall: { _ in })
                    try await render(
                        menu.environment(\.colorScheme, scheme).frame(maxHeight: .infinity, alignment: .top),
                        name + "menu", .init(width: 314, height: 413))
                    try await render(
                        HelpSheet().environment(\.colorScheme, scheme), name + "help", .init(width: 595, height: 592))
                }
            }
        }

        static func run(directory: URL) async throws {
            if CommandLine.arguments.contains("--offscreen") {
                try await renderOffscreen(directory: directory)
                return
            }
            let activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Settings visual tests")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let previous = NSWorkspace.shared.frontmostApplication
            let settings = Settings(defaults: nil)
            settings.trusted = AXIsProcessTrusted()
            settings.capture = CGPreflightScreenCaptureAccess()
            settings.keysReady = true
            settings.mouseReady = true
            let host = SettingsWindow(settings, gallery: true)
            host.show(.home)
            guard let window = host.window else { throw CocoaError(.fileWriteUnknown) }
            defer {
                window.close()
                previous?.activate(options: [])
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let compact = CommandLine.arguments.contains("--compact")
            if compact { window.setContentSize(CGSize(width: 834, height: 640)) }
            try await Task.sleep(for: .milliseconds(400))
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .milliseconds(280))
            }
            print("App active=\(NSApp.isActive) settings key=\(window.isKeyWindow)")
            for mode in [Appearance.light, Appearance.dark] {
                try saveLandscape(mode, to: directory)
                settings.options.appearance = mode
                window.appearance = mode.value
                for pane in Pane.allCases {
                    if CommandLine.arguments.contains("--home-only") && pane != .home { continue }
                    host.navigation.pane = pane
                    try await Task.sleep(for: .milliseconds(pane == .snap ? 550 : 230))
                    window.displayIfNeeded()
                    try await save(
                        window,
                        as: directory.appendingPathComponent(
                            (mode == .light ? "light-" : "dark-") + pane.file + ".png"))
                    print("Rendered \(mode) \(pane.rawValue) \(window.frame.size)")
                }
            }
            try await extras(settings: settings, folder: directory)
            window.appearance = NSAppearance(named: .aqua)
            host.navigation.pane = .home
            host.navigation.guide = true
            try await Task.sleep(for: .milliseconds(460))
            if let sheet = window.attachedSheet {
                try await save(sheet, as: directory.appendingPathComponent("guide.png"))
                host.navigation.guide = false
                try await Task.sleep(for: .milliseconds(300))
            }
        }
    }
#endif
