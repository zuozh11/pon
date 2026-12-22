import Cocoa

// A WindowServer ID survives repositioning. Keep the owner as well so a
// disappearing window can never turn a selection into a different app.
struct WindowTarget: Hashable, Sendable {
    let pid: pid_t
    let number: CGWindowID
    private let lifetime: UInt64

    init(pid: pid_t, number: CGWindowID) {
        self.pid = pid
        self.number = number
        lifetime = pid == SettingsAccess.pid ? SettingsAccess.lifetime : 0
    }

    var isSettings: Bool { pid == SettingsAccess.pid && self == SettingsAccess.current }

    var canParticipate: Bool { pid != SettingsAccess.pid || isSettings }

    struct Floating: Equatable, Sendable {
        let target: WindowTarget
        let frame: CGRect
        let level: Int
    }

    static func visible(including ownWindow: WindowTarget? = nil) -> [WindowStack.Surface] {
        stack(including: ownWindow, floating: nil)
    }

    static func stack(including ownWindow: WindowTarget?, floating: ((Floating) -> Void)?) -> [WindowStack.Surface] {
        WindowStack.read(includeFloating: floating != nil) { row in
            guard row.target.pid != getpid() || row.target == ownWindow else { return nil }
            if row.level != 0 {
                floating?(row)
                return nil
            }
            return (row.target, row.frame)
        }
    }
}

enum WindowStack {
    typealias Surface = (target: WindowTarget, frame: CGRect)

    static func accepts(level: Int) -> Bool {
        level >= 0 && level != Int(CGWindowLevelForKey(.cursorWindow))
    }

    // Read once in front-to-back order. Focus keeps interactive local
    // windows as blockers; actions expose only the live Settings window.
    static func read<T>(includeFloating: Bool, _ map: (WindowTarget.Floating) -> T?) -> [T] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
            as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let level = row["kCGWindowLayer"] as? Int,
                  level == 0 || (includeFloating && accepts(level: level)),
                  let pid = row["kCGWindowOwnerPID"] as? pid_t,
                  let number = row["kCGWindowNumber"] as? CGWindowID,
                  (row["kCGWindowAlpha"] as? NSNumber)?.doubleValue != 0,
                  let bounds = row["kCGWindowBounds"],
                  let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary), frame.isUsable else { return nil }
            return map(.init(target: WindowTarget(pid: pid, number: number), frame: frame, level: level))
        }
    }

    // A positive click identifies a recipient, not permission to operate.
    // If the recipient differs from the front row, preserve the complete
    // proposed pair so each action can demand fresh AX proof before writing.
    struct Receiver {
        let target: WindowTarget
        let pair: FixedHelpers.Pair?
        var front: WindowTarget { pair?.front ?? target }
    }

    static func receiver(_ number: CGWindowID, at point: CGPoint, in windows: [Surface],
                         clipped: [WindowTarget: CGRect] = [:]) -> Receiver? {
        guard number != 0, let i = windows.firstIndex(where: { (clipped[$0.target] ?? $0.frame).contains(point) })
        else { return nil }
        let first = windows[i].target
        if first.number == number { return Receiver(target: first, pair: nil) }
        guard let pair = FixedHelpers.Pair.candidate(in: windows, at: i), pair.back.number == number,
              clipped[first] == clipped[pair.back], pair.accepts(point) else { return nil }
        return Receiver(target: pair.back, pair: pair)
    }

    @MainActor static func top(at point: CGPoint, ignoring grip: NSWindow? = nil) -> Int {
        let p = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
        var below = 0
        for _ in 0..<8 {
            let number = NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: below)
            guard number > 0, number != below else { return 0 }
            guard let local = NSApp?.window(withWindowNumber: number),
                  local === grip || local.ignoresMouseEvents else { return number }
            below = number
        }
        return 0
    }

    @MainActor static func systemOwner(_ target: WindowTarget) -> Bool {
        target.owner?.bundleURL?.path.hasPrefix("/System/Library/CoreServices/") == true
    }

    @MainActor static func blockingFrames(_ layers: [WindowTarget.Floating], windows: [Surface],
                                          clipped: [WindowTarget: CGRect] = [:], point: CGPoint? = nil) -> [CGRect] {
        guard !layers.isEmpty else { return [] }
        return blockingLayers(layers, screens: NSScreen.screens.map { flip($0.frame) },
            windows: windows, clipped: clipped, point: point, systemOwner: systemOwner,
            hit: { CGWindowID(exactly: top(at: $0)) }).map(\.frame)
    }

    // A display-sized Dock-level surface can be present even when the
    // system is routing clicks to the ordinary windows below. Keep every
    // other floating row, including smaller windows from the same owner.
    static func blockingLayers(_ layers: [WindowTarget.Floating], screens: [CGRect], windows: [Surface],
                               clipped: [WindowTarget: CGRect], point: CGPoint?,
                               systemOwner: (WindowTarget) -> Bool, hit: (CGPoint) -> CGWindowID?) -> [WindowTarget.Floating] {
        layers.compactMap { layer in
            guard layer.level == Int(CGWindowLevelForKey(.dockWindow)), screens.contains(layer.frame),
                  systemOwner(layer.target) else { return layer }
            func visible(_ item: Surface) -> CGRect { clipped[item.target] ?? item.frame }
            let probe: CGPoint
            if let point, layer.frame.contains(point) {
                probe = point
            } else {
                // A drag can start on another display. A positive ordinary
                // hit is still necessary before showing any offer here.
                guard let window = windows.first(where: { layer.frame.contains(visible($0).center) })
                else { return layer }
                probe = visible(window).center
            }
            guard let number = hit(probe), number != layer.target.number,
                  receiver(number, at: probe, in: windows, clipped: clipped) != nil else { return layer }
            return nil
        }
    }
}
