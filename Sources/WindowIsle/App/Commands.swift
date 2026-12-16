import AppKit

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
        case .left: "左半屏"
        case .right: "右半屏"
        case .top: "上半屏"
        case .bottom: "下半屏"
        case .upperLeft: "左上角"
        case .upperRight: "右上角"
        case .lowerLeft: "左下角"
        case .lowerRight: "右下角"
        case .first: "左侧三分之一"
        case .middle: "中间三分之一"
        case .last: "右侧三分之一"
        case .leading: "左侧三分之二"
        case .trailing: "右侧三分之二"
        case .maximize: "铺满屏幕"
        case .center: "居中"
        case .restore: "还原窗口"
        case .nextDisplay: "移到下一块屏幕"
        case .pair: "与上一窗口并排"
        case .solo: "临时独享"
        case .undo: "撤销上次布局"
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
    var isAllowed: Bool {
        let main = flags.intersection([.maskCommand, .maskControl, .maskAlternate])
        guard !main.isEmpty, Self.names[code] != nil, code != 53 else { return false }
        if flags.contains(.maskCommand) && [12, 13, 48, 49, 50, 46, 4, 43].contains(code) { return false }
        // Keep system navigation and selection shortcuts out of a global filter.
        if Direction(rawValue: code) != nil && main.rawValue.nonzeroBitCount < 2 { return false }
        if flags == .maskControl && code == 49 { return false }
        if main == .maskCommand && [6, 7, 8, 9, 0, 1, 51, 3].contains(code) { return false }
        if flags == [.maskShift, .maskCommand] && [20, 21, 23, 22].contains(code) { return false }
        if flags == .maskCommand && [0, 6, 7, 8, 9, 1, 3, 15, 31, 45, 35, 17, 37].contains(code) { return false }
        return true
    }
    var title: String {
        let keys: [(CGEventFlags, String)] = [
            (.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘"),
        ]
        return keys.filter { flags.contains($0.0) }.map(\.1).joined() + (Self.names[code] ?? "键 \(code)")
    }
    static let names: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "−", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩",
        37: "L", 38: "J", 39: "’", 40: "K", 41: "；", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
        49: "空格", 50: "｀", 51: "⌫", 53: "Esc", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5",
        97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
}
