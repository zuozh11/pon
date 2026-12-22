import AppKit

enum SetupStep: String, Equatable, CaseIterable {
    case access, input, previews, ready

    var privacyURL: URL? {
        let pane: String
        switch self {
        case .access: pane = "Accessibility"
        case .input: pane = "ListenEvent"
        case .previews: pane = "ScreenCapture"
        case .ready: return nil
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane)
    }

    func paneName(major: Int) -> String {
        switch self {
        case .access:
            major >= 27
                ? L10n.text("settings.setup.control.modern") : L10n.text("settings.permissions.accessibility")
        case .input: L10n.text("settings.permissions.input")
        case .previews:
            major >= 14 ? L10n.text("settings.setup.capture.modern") : L10n.text("settings.permissions.capture")
        case .ready: ""
        }
    }

    var pane: String { paneName(major: ProcessInfo.processInfo.operatingSystemVersion.majorVersion) }

    var label: String {
        switch self {
        case .access: L10n.text("settings.setup.control.short")
        case .input: L10n.text("settings.permissions.input")
        case .previews: L10n.text("settings.setup.capture.short")
        case .ready: L10n.text("settings.setup.done")
        }
    }
}

struct SetupSnapshot: Equatable {
    enum Service: Equatable {
        case running, paused, locked, conflict, inputMissing, reconnecting
    }

    var trusted: Bool
    var service: Service = .running
    var capture: Bool
    var thumbnails = true
    var supportsCapture = true

    var needsInput: Bool { trusted && (service == .inputMissing || service == .reconnecting) }
    var controlsReady: Bool { trusted && service == .running }
    var previewReady: Bool { supportsCapture && thumbnails && capture }

    @MainActor static func read(_ settings: Settings) -> SetupSnapshot {
        let service: Service
        if settings.paused {
            service = .paused
        } else if settings.suspended || settings.secure {
            service = .locked
        } else if settings.takeoverError != nil {
            // An unsuccessful takeover stops both taps. Guide the user to the
            // missing permission, but require a deliberate retry before takeover.
            service =
                settings.trusted && settings.takeoverNeedsInput && !CGPreflightListenEventAccess()
                ? .inputMissing : .conflict
        } else if settings.waitingForTap {
            // A working tap is the signal we need. Do not request an extra grant
            // merely because the read-only pointer optimization is unavailable.
            service = CGPreflightListenEventAccess() ? .reconnecting : .inputMissing
        } else {
            service = .running
        }
        let supported: Bool
        if #available(macOS 14, *) { supported = true } else { supported = false }
        return SetupSnapshot(
            trusted: settings.trusted, service: service, capture: settings.capture,
            thumbnails: settings.options.usesThumbnails, supportsCapture: supported)
    }
}

enum SetupLaunch: Equatable {
    case none, assistant, settings

    static func destination(
        background: Bool, explicitSetup: Bool, explicitSettings: Bool, welcomed: Bool,
        snapshot: SetupSnapshot, showMenuBarIcon: Bool = true
    ) -> Self {
        if explicitSetup { return .assistant }
        if explicitSettings { return .settings }
        if background { return .none }
        if !welcomed || !snapshot.trusted || snapshot.needsInput { return .assistant }
        return !showMenuBarIcon || snapshot.service == .conflict ? .settings : .none
    }
}

/// State is local to one visit. System grants always come from a fresh read,
/// never from a button click, file drop or a persisted "completed" flag.
struct SetupFlow: Equatable {
    enum Phase: Equatable { case guide, waiting, confirmed }
    private(set) var snapshot: SetupSnapshot
    private(set) var step: SetupStep
    private(set) var phase: Phase = .guide
    private(set) var skippedPreviews = false
    private(set) var inspecting = false

    init(snapshot: SetupSnapshot, requested: SetupStep? = nil) {
        self.snapshot = snapshot
        step = .ready
        if let requested { visit(requested) } else { step = next }
    }

    var next: SetupStep {
        guard snapshot.trusted else { return .access }
        if snapshot.needsInput { return .input }
        if snapshot.controlsReady && snapshot.supportsCapture && snapshot.thumbnails
            && !snapshot.capture && !skippedPreviews
        {
            return .previews
        }
        return .ready
    }

    var steps: [SetupStep] {
        var result: [SetupStep] = [.access]
        if step == .input || snapshot.needsInput { result.append(.input) }
        if snapshot.supportsCapture && snapshot.thumbnails
            && (!snapshot.trusted || snapshot.controlsReady || snapshot.needsInput)
        {
            result.append(.previews)
        }
        return result + [.ready]
    }

    func granted(_ page: SetupStep) -> Bool {
        switch page {
        case .access: snapshot.trusted
        case .input: snapshot.controlsReady
        case .previews: snapshot.previewReady
        case .ready: snapshot.controlsReady
        }
    }

    mutating func visit(_ page: SetupStep) {
        phase = .guide
        if !snapshot.trusted || page == .ready || (page == .input && !snapshot.needsInput)
            || (page == .previews
                && (!snapshot.controlsReady || !snapshot.supportsCapture || !snapshot.thumbnails))
        {
            step = next
            inspecting = false
        } else {
            step = page
            inspecting = granted(page)
        }
    }

    mutating func wait() {
        guard phase == .guide, step != .ready, !granted(step) else { return }
        phase = .waiting
    }

    mutating func back() {
        if phase == .waiting {
            phase = .guide
        } else {
            inspecting = false
            step = next
            phase = .guide
        }
    }

    mutating func skipPreview() {
        guard step == .previews, !granted(step) else { return }
        skippedPreviews = true
        visit(.ready)
    }

    mutating func update(_ new: SetupSnapshot) {
        guard snapshot != new else { return }
        let wasGranted = granted(step)
        snapshot = new
        // A required grant can disappear while the user is in System Settings.
        if !new.trusted && step != .access {
            visit(.access)
        } else if new.needsInput && (step == .previews || step == .ready) {
            visit(.input)
        } else if step == .previews && (!new.controlsReady || !new.thumbnails || !new.supportsCapture) {
            visit(.ready)
        } else if step == .input && !new.needsInput && !new.controlsReady {
            visit(.ready)
        } else if step == .ready {
            step = next
        } else if !wasGranted && granted(step) {
            inspecting = false
            phase = .confirmed
        } else if wasGranted && !granted(step) {
            inspecting = false
            phase = .guide
        }
    }

    mutating func advance() {
        guard phase == .confirmed, granted(step) else { return }
        visit(.ready)
    }
}
