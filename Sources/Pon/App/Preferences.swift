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

enum Tint: String, Codable, CaseIterable {
    case pon = "pull"  // Preserve the stored color choice.
    case sea = "海蓝"
    case iris = "鸢紫"
    case lagoon = "湖绿"
    case dusk = "落日"
    case system = "系统"
    var title: String {
        switch self {
        case .pon: L10n.text("app.tint.pon")
        case .sea: L10n.text("app.tint.sea")
        case .iris: L10n.text("app.tint.iris")
        case .lagoon: L10n.text("app.tint.lagoon")
        case .dusk: L10n.text("app.tint.dusk")
        case .system: L10n.text("app.tint.system")
        }
    }
    var color: NSColor {
        switch self {
        case .pon: return NSColor(srgbRed: 1, green: 0.82, blue: 0.17, alpha: 1)
        case .sea: return NSColor(srgbRed: 0.10, green: 0.48, blue: 0.96, alpha: 1)
        case .iris: return NSColor(srgbRed: 0.48, green: 0.36, blue: 0.94, alpha: 1)
        case .lagoon: return NSColor(srgbRed: 0.02, green: 0.58, blue: 0.54, alpha: 1)
        case .dusk: return NSColor(srgbRed: 0.91, green: 0.35, blue: 0.15, alpha: 1)
        case .system: return .controlAccentColor
        }
    }
}

struct Preferences: Equatable, Codable {
    var appearance = Appearance.system
    var tint = Tint.pon
    var animate = true
    var showMenuBarIcon = true
    var dragModifiers: Set<DragModifier> = [.control]
    var controlDrag = true
    var grid = false
    var centerFraction = 0.25
    var quickIsland = true
    var edge = true
    var avoidStageManager = true
    var divider = true
    var swap = true
    var restoreOnDrag = true
    var gap = 10.0
    var companions = true
    var thumbnails = true
    var commandTab = true
    var smartFocus = true
    var smartQuickSwitch = true
    var holdDelay: TimeInterval { 0.18 }
    var hoverDelay: TimeInterval { 0.25 }
    var openTimeout: TimeInterval { 1.5 }
    var closeTimeout: TimeInterval { 1.5 }
    var reverseKeyCode: UInt16 { 50 }
    var appIcons = true
    var depthStrength = 1.0
    var tabCorners = true
    var blueSelection = true
    var closeControls = true
    var closeShortcut = true
    var quitShortcut = true
    var ignored: [String] = []
    var hotkeys: [String: Shortcut] = [:]

    var activeHotkeys: [String: Shortcut] {
        hotkeys.filter { key, _ in Action(rawValue: key).map(Action.tools.contains) == true }
    }
    var hasOverview: Bool { commandTab }
    var requiresMouse: Bool { controlDrag || (hasOverview && closeControls) }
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
        if saved["closeShortcut"] == nil { fields["closeShortcut"] = fields["closeControls"] }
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
        if saved["depthStrength"] == nil && !result.hasOverview && saved["originGlow"] as? Bool != true && !result.blueSelection {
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
