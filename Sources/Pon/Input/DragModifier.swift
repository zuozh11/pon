import CoreGraphics

enum DragModifier: String, CaseIterable, Codable {
    case control, fn, option, command

    var symbol: String {
        switch self {
        case .control: "⌃"
        case .fn: "fn"
        case .option: "⌥"
        case .command: "⌘"
        }
    }

    var flag: CGEventFlags {
        switch self {
        case .control: .maskControl
        case .fn: .maskSecondaryFn
        case .option: .maskAlternate
        case .command: .maskCommand
        }
    }
}

extension Preferences {
    var dragModifierSymbols: String {
        DragModifier.allCases.filter(dragModifiers.contains).map(\.symbol).joined()
    }

    var dragFlags: CGEventFlags {
        dragModifiers.reduce(into: CGEventFlags()) { $0.insert($1.flag) }
    }

    // Ignore lock and device bits. An empty or incomplete chord must never capture a plain click.
    func matchesDrag(_ flags: CGEventFlags) -> Bool {
        let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn, .maskShift]
        return controlDrag && !dragModifiers.isEmpty && flags.intersection(modifiers) == dragFlags
    }

    func bypassesTiling(_ flags: CGEventFlags) -> Bool {
        flags.contains(.maskAlternate) && !dragModifiers.contains(.option)
    }
}
