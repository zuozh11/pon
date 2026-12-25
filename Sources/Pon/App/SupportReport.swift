import AppKit

/// A local, allowlisted snapshot. Don't enumerate windows, processes, user
/// accounts or logs, or interpolate any error supplied by another app.
@MainActor
struct SupportReport {
    let summary: String

    struct Hardware: Sendable {
        var model: String?
        var chip: String?
        var cores: Int?
        var memoryBytes: UInt64?
        var build: String?
        var input: String?

        static func read() -> Self {
            // Bounded reads from named OS properties only. Never fall back to
            // a device name, serial, IORegistry dump or system_profiler.
            func value(_ name: String, matching pattern: String) -> String? {
                var bytes = [UInt8](repeating: 0, count: 128)
                var length = bytes.count
                let rc = bytes.withUnsafeMutableBytes { sysctlbyname(name, $0.baseAddress, &length, nil, 0) }
                guard rc == 0 else { return nil }
                let text = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                return text.range(of: pattern, options: .regularExpression) != nil ? text : nil
            }
            var cores: Int32 = 0
            var size = MemoryLayout.size(ofValue: cores)
            let ok = sysctlbyname("hw.physicalcpu", &cores, &size, nil, 0) == 0
            return Self(
                model: value("hw.model", matching: #"^[A-Za-z]+[0-9]+,[0-9]+\z"#),
                chip: value("machdep.cpu.brand_string", matching: #"^(Apple|Intel|AMD)[a-zA-Z0-9 .()@-]{1,85}\z"#),
                cores: ok && cores > 0 ? Int(cores) : nil,
                memoryBytes: ProcessInfo.processInfo.physicalMemory,
                build: value("kern.osversion", matching: #"^[0-9]+[A-Z][0-9]+[a-z]?\z"#),
                input: SupportInput.summary)
        }
    }

    struct Display: Sendable {
        let builtIn: Bool
        let frame: CGRect
        let scale: CGFloat
        var usable: CGRect?
        var pixels: CGSize?
        var nominalHz: Double?
        var maximumFPS: Int?
        var rotation: Int = 0
        var mirrored = false
    }

    static func collect(settings: Settings) async -> SupportReport {
        let bundle = L10n.resources
        let status = service(settings, bundle)
        let options = settings.options
        let screens = NSScreen.screens
        let total = screens.count
        // Only the transient CoreGraphics query uses the display ID. No
        // NSScreen or device identifier is stored in the resulting report.
        let frames = screens.prefix(3).map {
            ($0.displayID, flip($0.frame), $0.backingScaleFactor, flip($0.visibleFrame), $0.maximumFramesPerSecond)
        }
        let (hardware, displays) = await Task.detached(priority: .userInitiated) {
            let displays = frames.map { id, frame, scale, usable, maximum in
                let mode = CGDisplayCopyDisplayMode(id)
                return Display(
                    builtIn: CGDisplayIsBuiltin(id) != 0, frame: frame, scale: scale, usable: usable,
                    pixels: mode.map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) },
                    nominalHz: mode?.refreshRate, maximumFPS: maximum,
                    rotation: Int(CGDisplayRotation(id).rounded()), mirrored: CGDisplayIsInMirrorSet(id) != 0)
            }
            return (Hardware.read(), displays)
        }.value
        return SupportReport(
            options: options, status: status, bundle: bundle, hardware: hardware,
            displays: displays, total: total)
    }

    init(
        options: Preferences, status: [String], bundle: Bundle, hardware: Hardware,
        displays: [Display], total: Int
    ) {
        var screens = displays.prefix(3).enumerated().flatMap { index, display in
            Self.displayLines(display, index, bundle)
        }
        let others = total - min(displays.count, 3)
        if others > 0 { screens.append(L10n.text("settings.diagnostics.more", in: bundle, others)) }
        let sections = [
            [L10n.text("settings.diagnostics.environment", in: bundle)] + Self.environment(hardware, bundle),
            [L10n.text("settings.diagnostics.displays", in: bundle)] + screens,
            [L10n.text("settings.diagnostics.service", in: bundle)] + status,
            [L10n.text("settings.diagnostics.features", in: bundle)] + Self.features(options, bundle),
        ]
        summary = sections.filter { $0.count > 1 }.map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
    }

    private static func line(_ parts: String?...) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func environment(_ hardware: Hardware, _ bundle: Bundle) -> [String] {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(os.majorVersion).\(os.minorVersion)" + (os.patchVersion > 0 ? ".\(os.patchVersion)" : "")
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let product = "\(L10n.brand) \(UI.version)" + (build.map { " (\($0))" } ?? "")
        let system = "macOS \(version)" + (hardware.build.map { " (\($0))" } ?? "")
        #if arch(arm64)
            let arch = "arm64"
        #else
            let arch = "x86_64"
        #endif
        let machine = line(hardware.model, hardware.chip)
        let cpu = hardware.cores.map { L10n.text("settings.diagnostics.cores", in: bundle, $0) }
        let memory = hardware.memoryBytes.flatMap {
            $0 > 0
                ? L10n.text(
                    "settings.diagnostics.memory", in: bundle, String(format: "%.3g", Double($0) / 1_073_741_824))
                : nil
        }
        let specs = line(cpu, memory)
        var rows = [
            L10n.text("settings.diagnostics.app", in: bundle, product),
            L10n.text("settings.diagnostics.os", in: bundle, line(system, arch)),
        ]
        if !machine.isEmpty { rows.append(L10n.text("settings.diagnostics.model", in: bundle, machine)) }
        if !specs.isEmpty { rows.append(L10n.text("settings.diagnostics.specs", in: bundle, specs)) }
        if let input = hardware.input, !input.isEmpty {
            rows.append(L10n.text("settings.diagnostics.devices", in: bundle, input))
        }
        return rows
    }

    private static func displayLines(_ display: Display, _ index: Int, _ bundle: Bundle) -> [String] {
        func dimensions(_ size: CGSize) -> String { "\(Int(size.width))×\(Int(size.height))" }
        func geometry(_ rect: CGRect) -> String {
            "\(dimensions(rect.size)) pt (\(Int(rect.minX)),\(Int(rect.minY)))"
        }
        let kind =
            display.builtIn
            ? L10n.text("settings.diagnostics.builtin", in: bundle)
            : L10n.text("settings.diagnostics.external", in: bundle)
        let label =
            index == 0
            ? L10n.text("settings.diagnostics.primary", in: bundle)
            : L10n.text("settings.diagnostics.secondary", in: bundle, index)
        let scale = String(format: "%.3g", Double(display.scale))
        var rows = [
            line(
                label + " " + kind, geometry(display.frame), "@\(scale)x",
                display.rotation == 0 ? nil : "\(display.rotation)°",
                display.mirrored ? L10n.text("settings.diagnostics.mirrored", in: bundle) : nil)
        ]
        if let rect = display.usable, !rect.isEmpty {
            rows.append(L10n.text("settings.diagnostics.usable", in: bundle, geometry(rect)))
        }
        let pixels = display.pixels.flatMap { $0.width > 0 && $0.height > 0 ? dimensions($0) + " px" : nil }
        let nominal = display.nominalHz.flatMap {
            $0.isFinite && $0 > 0
                ? L10n.text("settings.diagnostics.nominal", in: bundle, String(format: "%.5g", $0)) : nil
        }
        let maximum = display.maximumFPS.flatMap {
            $0 > 0 ? L10n.text("settings.diagnostics.maximum", in: bundle, $0) : nil
        }
        let mode = line(pixels, nominal, maximum)
        if !mode.isEmpty { rows.append(L10n.text("settings.diagnostics.mode", in: bundle, mode)) }
        return rows
    }

    static func service(
        _ settings: Settings, _ bundle: Bundle,
        windowNumbers: Bool = SystemWindow.supportsNumbers, dock: Bool = SystemWindow.supportsDock
    ) -> [String] {
        // Cached grants only. A missing event tap alone doesn't imply that the
        // user denied Input Monitoring.
        let options = settings.options
        let service: String
        if settings.takeoverError != nil {
            service =
                settings.takeoverNeedsInput
                ? L10n.text("settings.diagnostics.needsInput", in: bundle)
                : L10n.text("app.status.waiting", in: bundle)
        } else if settings.paused {
            service = L10n.text("app.status.paused", in: bundle)
        } else if !settings.trusted {
            service = L10n.text("app.status.access", in: bundle)
        } else if settings.suspended {
            service = L10n.text("app.status.suspended", in: bundle)
        } else {
            service = L10n.text("app.status.running", in: bundle)
        }
        let input: String
        if !settings.running {
            input = L10n.text("settings.diagnostics.stopped", in: bundle)
        } else if settings.waitingForTap {
            input = line(
                options.requiresKeyboard && !settings.keysReady
                    ? L10n.text("settings.diagnostics.keys", in: bundle) : nil,
                options.requiresMouse && !settings.mouseReady
                    ? L10n.text("settings.diagnostics.mouse", in: bundle) : nil)
        } else {
            input = L10n.text("settings.diagnostics.ready", in: bundle)
        }
        let permissions = line(
            settings.trusted
                ? L10n.text("settings.diagnostics.access", in: bundle)
                : L10n.text("settings.diagnostics.noAccess", in: bundle),
            settings.capture
                ? L10n.text("settings.diagnostics.capture", in: bundle)
                : L10n.text("settings.diagnostics.noCapture", in: bundle))
        let issues = line(
            settings.willHandBack ? L10n.text("settings.diagnostics.legacy", in: bundle) : nil,
            !windowNumbers ? L10n.text("settings.diagnostics.noNumbers", in: bundle) : nil,
            !dock && options.commandTab ? L10n.text("settings.diagnostics.dockFallback", in: bundle) : nil)
        var rows = [
            L10n.text("settings.diagnostics.permissions", in: bundle, permissions),
            L10n.text("settings.diagnostics.status", in: bundle, line(service, input)),
        ]
        if settings.secure { rows.append(L10n.text("settings.diagnostics.secure", in: bundle)) }
        if !issues.isEmpty { rows.append(L10n.text("settings.diagnostics.issues", in: bundle, issues)) }
        return rows
    }

    private static func features(_ options: Preferences, _ bundle: Bundle) -> [String] {
        let drag = line(
            L10n.text(
                "settings.diagnostics.drag", in: bundle, options.dragModifierSymbols,
                Int((options.centerFraction * 100).rounded())),
            options.grid ? L10n.text("settings.diagnostics.grid", in: bundle) : nil,
            options.ignored.isEmpty
                ? nil : L10n.text("settings.diagnostics.exceptions", in: bundle, options.ignored.count))
        let fill =
            switch options.islandMode {
            case .off: L10n.text("settings.diagnostics.islandOff", in: bundle)
            case .single: L10n.text("settings.diagnostics.single", in: bundle)
            case .assisted: L10n.text("gestures.tile.auto", in: bundle)
            }
        let handle = L10n.text("settings.diagnostics.handle", in: bundle)
        let tile = line(
            L10n.text("settings.diagnostics.tile", in: bundle, Int(options.gap), Int(options.margin)),
            options.edge ? L10n.text("settings.diagnostics.edges", in: bundle) : nil,
            options.divider ? handle : nil, fill)
        let mode =
            options.smartQuickSwitch
            ? L10n.text("settings.diagnostics.covered", in: bundle)
            : L10n.text("settings.diagnostics.recent", in: bundle)
        let overview = line(
            options.commandTab
                ? L10n.text(
                    "settings.diagnostics.overview", in: bundle, mode, Int((options.depthStrength * 100).rounded()))
                : L10n.text("settings.diagnostics.system", in: bundle),
            options.smartFocus ? L10n.text("settings.diagnostics.focus", in: bundle) : nil)
        return [drag, tile, overview]
    }
}

extension L10n {
    fileprivate static func text(_ key: String, in bundle: Bundle, _ arguments: CVarArg...) -> String {
        string(key, in: bundle, arguments: arguments)
    }
}
