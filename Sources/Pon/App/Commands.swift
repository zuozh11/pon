import AppKit
import PonLayout

enum Direction: UInt16, CaseIterable, Equatable {
    case left = 123
    case right = 124
    case down = 125
    case up = 126
    var horizontal: Bool { self == .left || self == .right }
    var leading: Bool { self == .left || self == .up }
    var arrow: String {
        switch self {
        case .left: "←"
        case .right: "→"
        case .up: "↑"
        case .down: "↓"
        }
    }
    // The arrow always describes the selected window, never the source.
    var tiles: (selected: Tile, source: Tile) {
        switch self {
        case .left: (.left, .right)
        case .right: (.right, .left)
        case .up: (.top, .bottom)
        case .down: (.bottom, .top)
        }
    }
}

enum Action: String, CaseIterable, Codable, Identifiable {
    case left, right, top, bottom, upperLeft, upperRight, lowerLeft, lowerRight
    case first, middle, last, leading, trailing, maximize, center, restore, nextDisplay
    case pair, solo, undo
    var id: String { rawValue }
    static let quick: [Action] = [.left, .right, .maximize, .center, .restore, .nextDisplay]
    static let halves: [Action] = [.left, .right, .top, .bottom]
    static let corners: [Action] = [.upperLeft, .upperRight, .lowerLeft, .lowerRight]
    static let thirds: [Action] = [.first, .middle, .last, .leading, .trailing]
    static let tools: [Action] = [.maximize, .center, .restore, .nextDisplay, .pair, .solo, .undo]

    var title: String {
        switch self {
        case .left: L10n.text("app.action.left")
        case .right: L10n.text("app.action.right")
        case .top: L10n.text("app.action.top")
        case .bottom: L10n.text("app.action.bottom")
        case .upperLeft: L10n.text("app.action.upperLeft")
        case .upperRight: L10n.text("app.action.upperRight")
        case .lowerLeft: L10n.text("app.action.lowerLeft")
        case .lowerRight: L10n.text("app.action.lowerRight")
        case .first: L10n.text("app.action.first")
        case .middle: L10n.text("app.action.middle")
        case .last: L10n.text("app.action.last")
        case .leading: L10n.text("app.action.leading")
        case .trailing: L10n.text("app.action.trailing")
        case .maximize: L10n.text("app.action.maximize")
        case .center: L10n.text("app.action.center")
        case .restore: L10n.text("app.action.restore")
        case .nextDisplay: L10n.text("app.action.nextDisplay")
        case .pair: L10n.text("app.action.pair")
        case .solo: L10n.text("app.action.solo")
        case .undo: L10n.text("app.action.undo")
        }
    }
    var tile: Tile? {
        switch self {
        case .left: .left
        case .right: .right
        case .top: .top
        case .bottom: .bottom
        case .upperLeft: .tl
        case .upperRight: .tr
        case .lowerLeft: .bl
        case .lowerRight: .br
        case .first: .first
        case .middle: .middle
        case .last: .last
        case .leading: .leading
        case .trailing: .trailing
        case .maximize: .full
        default: nil
        }
    }
    var icon: String {
        switch self {
        case .left: "rectangle.lefthalf.filled"
        case .right: "rectangle.righthalf.filled"
        case .top: "rectangle.tophalf.filled"
        case .bottom: "rectangle.bottomhalf.filled"
        case .upperLeft: "arrow.up.left.square"
        case .upperRight: "arrow.up.right.square"
        case .lowerLeft: "arrow.down.left.square"
        case .lowerRight: "arrow.down.right.square"
        case .first, .middle, .last, .leading, .trailing: "rectangle.split.3x1"
        case .maximize: "arrow.up.left.and.arrow.down.right"
        case .center: "rectangle.center.inset.filled"
        case .restore: "arrow.down.right.and.arrow.up.left"
        case .nextDisplay: "display.2"
        case .pair: "rectangle.split.2x1"
        case .solo: "rectangle.inset.filled"
        case .undo: "arrow.uturn.backward"
        }
    }
}

struct Shortcut: Codable, Hashable, Sendable {
    private static let modifierMask: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
    let code: UInt16
    let modifiers: UInt64

    init(code: UInt16, flags: CGEventFlags) {
        self.code = code
        modifiers = flags.intersection(Self.modifierMask).rawValue
    }

    private var flags: CGEventFlags { CGEventFlags(rawValue: modifiers) }
    var clearsBinding: Bool { (code == 51 || code == 117) && modifiers == 0 }

    var isAllowed: Bool {
        let main = flags.intersection([.maskCommand, .maskControl, .maskAlternate])
        guard !main.isEmpty, Self.names[code] != nil, code != 53 else { return false }
        // Protect navigation, editing and system actions by chord. A Command
        // shortcut does not automatically reserve its Control/Option variants.
        if Direction(rawValue: code) != nil && main.rawValue.nonzeroBitCount < 2 { return false }
        if flags == .maskControl && code == 49 { return false }
        if main == .maskCommand {
            if [0, 1, 3, 4, 6, 7, 8, 9, 12, 13, 43, 46, 48, 49, 50, 51].contains(code) { return false }
            if flags == .maskCommand && [15, 17, 31, 35, 37, 45].contains(code) { return false }
            if flags.contains(.maskShift) && [20, 21, 22, 23].contains(code) { return false }
        }
        if main == [.maskCommand, .maskAlternate] && [4, 12, 13, 46, 49].contains(code) { return false }
        if flags == [.maskCommand, .maskControl] && [12, 49].contains(code) { return false }
        return true
    }
    var title: String {
        let keys: [(CGEventFlags, String)] = [
            (.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘"),
        ]
        return keys.filter { flags.contains($0.0) }.map(\.1).joined()
            + (Self.names[code] ?? L10n.text("app.key.unknown", Int(code)))
    }

    // AppKit expects one unshifted character, not the localized label used in Settings.
    var menuKeyEquivalent: String? {
        guard isAllowed, let name = Self.names[code] else { return nil }
        let special: NSEvent.SpecialKey
        switch code {
        case 27: return "-"
        case 36: return "\r"
        case 39: return "'"
        case 41: return ";"
        case 49: return " "
        case 50: return "`"
        case 51: special = .backspace
        case 117: special = .deleteForward
        case 123: special = .leftArrow
        case 124: special = .rightArrow
        case 125: special = .downArrow
        case 126: special = .upArrow
        default:
            if name.first == "F", let number = Int(name.dropFirst()) {
                return Unicode.Scalar(NSEvent.SpecialKey.f1.rawValue + number - 1).map(String.init)
            }
            return name.lowercased()
        }
        return Unicode.Scalar(special.rawValue).map(String.init)
    }

    var menuModifiers: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(flags.intersection(Self.modifierMask).rawValue))
    }

    static let names: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "−", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩",
        37: "L", 38: "J", 39: L10n.text("app.key.quote"), 40: "K", 41: L10n.text("app.key.semicolon"),
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
        49: L10n.text("app.key.space"), 50: L10n.text("app.key.grave"), 51: "⌫", 53: "Esc", 117: "⌦",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5",
        97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
}
