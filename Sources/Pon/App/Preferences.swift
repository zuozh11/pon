import AppKit
import Combine
import PonLayout
import ServiceManagement

enum Appearance: String, Codable, CaseIterable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"
    var title: String {
        switch self {
        case .system: L10n.text("app.appearance.system")
        case .light: L10n.text("app.appearance.light")
        case .dark: L10n.text("app.appearance.dark")
        }
    }
    var value: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

struct Preferences: Equatable, Codable {
    var appearance = Appearance.system
    var animate = true
    var showMenuBarIcon = true
    var dragModifiers: Set<DragModifier> = [.control]
    var controlDrag = true
    var grid = true
    var centerFraction = 0.25
    var quickIsland = true
    var edge = true
    var avoidStageManager = true
    var divider = true
    var swap = true
    var restoreOnDrag = true
    var gap = Tile.defaultGap
    var margin = Tile.defaultMargin
    var companions = true
    var thumbnails = true
    var commandTab = true
    var smartFocus = false
    var smartQuickSwitch = true
    var holdDelay: TimeInterval { 0.18 }
    var hoverDelay: TimeInterval { 0.25 }
    var openTimeout: TimeInterval { 1.5 }
    var closeTimeout: TimeInterval { 1.5 }
    var reverseKeyCode: UInt16 { 50 }
    var missionPairing = true
    var appIcons = true
    var depthStrength = 1.0
    var blueSelection = true
    var closeControls = true
    var windowShortcuts = true
    var ignored: [String] = []
    var hotkeys: [String: Shortcut] = [:]

    var activeHotkeys: [String: Shortcut] {
        hotkeys.filter { key, _ in Action(rawValue: key).map(Action.tools.contains) == true }
    }
    var hasOverview: Bool { commandTab }
    var requiresMouse: Bool { controlDrag || (hasOverview && (closeControls || missionPairing)) }
    var requiresKeyboard: Bool {
        controlDrag || tileDrag || divider || smartFocus || hasOverview || !activeHotkeys.isEmpty
    }
    var tileDrag: Bool { edge || quickIsland || swap }
    var canSnapFromCenter: Bool { controlDrag && edge }
    var usesThumbnails: Bool {
        thumbnails && quickIsland && companions
    }
    var spacing: CGFloat { CGFloat(gap) }
    var motion: Bool { animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func excludes(_ pid: pid_t) -> Bool {
        if pid == getpid() || pid < 1 { return true }
        #if DEBUG || PON_LAB
            if CommandLine.arguments.contains("--verify-windows") {
                guard let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                    ["local.pon.fixture.notes", "local.pon.fixture.canvas"].contains(id)
                else { return true }
            }
        #endif
        if ignored.isEmpty { return false }
        guard let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return false }
        return ignored.contains(id)
    }

    mutating func normalize() {
        depthStrength = min(1, max(0, depthStrength))
        gap = min(24, max(4, (gap / 2).rounded() * 2))
        margin = min(24, max(4, (margin / 2).rounded() * 2))
        centerFraction = min(0.50, max(0.15, centerFraction))
        if dragModifiers.isEmpty { dragModifiers = [.control] }
        hotkeys = hotkeys.filter { Action(rawValue: $0.key) != nil && $0.value.isAllowed }
        // Older builds allowed assigning a chord already stored for a hidden action.
        // Keep the active binding and leave the returning action unassigned on conflict.
        let returning: [Action] = [.restore, .pair, .solo]
        let existing = Action.tools.filter { !returning.contains($0) }
        var used = Set<Shortcut>()
        for action in existing + returning {
            if let shortcut = hotkeys[action.rawValue], !used.insert(shortcut).inserted {
                hotkeys[action.rawValue] = nil
            }
        }
    }

    // New fields inherit their defaults when opening an older preference file.
    static func load(_ defaults: UserDefaults) -> Preferences {
        let base = Preferences()
        guard let saved = defaults.dictionary(forKey: Settings.key),
            let data = try? JSONEncoder().encode(base),
            var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return base }
        // Disabled or superseded controls must not leave invisible custom behavior behind.
        let fixed: Set<String> = ["controlDrag", "swap", "restoreOnDrag", "thumbnails"]
        for (key, value) in saved where fields[key] != nil && !fixed.contains(key) { fields[key] = value }
        // Earlier versions used the same spacing along seams and screen edges.
        if saved["margin"] == nil, let oldGap = saved["gap"] { fields["margin"] = oldGap }
        // A single switch must never opt a user back into either destructive shortcut.
        if saved["windowShortcuts"] == nil {
            let close = saved["closeShortcut"] as? Bool ?? saved["closeControls"] as? Bool ?? true
            fields["windowShortcuts"] = close && (saved["quitShortcut"] as? Bool ?? true)
        }
        if let keys = saved["dragModifiers"] as? [String] {
            fields["dragModifiers"] = keys.filter { DragModifier(rawValue: $0) != nil }
        } else {
            fields["dragModifiers"] = [DragModifier.control.rawValue]
        }
        // Older versions required both switches to open Quick Island.
        if saved["island"] as? Bool == false { fields["quickIsland"] = false }
        guard let merged = try? JSONSerialization.data(withJSONObject: fields),
            var result = try? JSONDecoder().decode(Preferences.self, from: merged)
        else { return base }
        // Before the slider, only navigation sessions ever created a backdrop.
        if saved["depthStrength"] == nil && !result.hasOverview && saved["originGlow"] as? Bool != true
            && !result.blueSelection
        {
            result.depthStrength = 0
        }
        result.normalize()
        return result
    }
}

@MainActor
final class Settings: ObservableObject {
    let supportEvents = SupportEvents()
    nonisolated static let key = "Pull.preferences.v1"
    private let defaults: UserDefaults?
    @Published var options: Preferences {
        didSet {
            guard oldValue != options else { return }
            if let data = try? JSONEncoder().encode(options),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                defaults?.set(object, forKey: Self.key)
            }
            changed?(oldValue)
        }
    }
    @Published var desktop = DesktopSettings()

    func refreshDesktop() {
        let current = DesktopSettings.read()
        if desktop != current { desktop = current }
    }

    @Published var paused = false { didSet { if oldValue != paused { changed?(options) } } }
    @Published var trusted = false
    @Published var capture = false
    @Published var mouseReady = false
    @Published var keysReady = false
    @Published var secure = false
    @Published var suspended = false
    @Published var recording: Action?
    @Published var manageLegacy = false {
        didSet { defaults?.set(manageLegacy, forKey: LegacySession.setting) }
    }
    @Published var legacySummary = ""
    @Published var takeoverError: String?
    var takeoverNeedsInput = false
    var retryTakeover: (() -> Void)?
    var willHandBack: Bool { !legacySummary.isEmpty }
    @Published var login = false
    @Published var loginPending = false
    @Published var loginError: String?
    @Published var recentAction: String?
    @Published var undoTitle: String?
    var changed: ((Preferences) -> Void)?
    var beginSetup: ((SetupStep?) -> Void)?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        options = defaults.map(Preferences.load) ?? Preferences()
        manageLegacy = defaults?.bool(forKey: LegacySession.setting) ?? false
        syncLogin()
    }

    var running: Bool { trusted && !paused && !suspended && takeoverError == nil }
    var waitingForTap: Bool {
        running && ((options.requiresMouse && !mouseReady) || (options.requiresKeyboard && !keysReady))
    }
    var status: String {
        if takeoverError != nil { return L10n.text("app.status.waiting") }
        if paused { return L10n.text("app.status.paused") }
        if !trusted { return L10n.text("app.status.access") }
        if suspended { return L10n.text("app.status.suspended") }
        if secure { return L10n.text("app.status.secure") }
        if waitingForTap { return L10n.text("app.status.reconnecting") }
        return L10n.text("app.status.running")
    }

    func syncLogin() {
        let status = SMAppService.mainApp.status
        let needsApproval = status == .requiresApproval
        if loginPending != needsApproval { loginPending = needsApproval }
        let enabled = status == .enabled || needsApproval
        if login != enabled { login = enabled }
    }

    func setLogin(_ active: Bool) {
        loginError = nil
        do {
            if active { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginError = L10n.text("app.login.error")
        }
        syncLogin()
    }
}
