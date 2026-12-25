import Cocoa
import PonLayout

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

    // A single-window description may include a minimized or off-Space
    // surface. Only tracking a known drag can use the raw presentation.
    private var descriptionRow: [String: Any]? {
        guard number != 0 else { return nil }
        return (CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]])?.first
    }

    var presentedFrame: CGRect? { descriptionRow.flatMap(presentedFrame(in:)) }

    func presentedFrame(in row: [String: Any]) -> CGRect? {
        guard row["kCGWindowOwnerPID"] as? pid_t == pid, row["kCGWindowNumber"] as? CGWindowID == number,
            let bounds = row["kCGWindowBounds"] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: bounds), rect.isUsable
        else { return nil }
        return rect
    }

    func switchFrame(in row: [String: Any]) -> CGRect? {
        guard row["kCGWindowIsOnscreen"] as? Bool == true, row["kCGWindowLayer"] as? Int == 0,
            (row["kCGWindowAlpha"] as? NSNumber)?.doubleValue != 0
        else { return nil }
        return presentedFrame(in: row)
    }

    var currentFrame: CGRect? {
        if pid == SettingsAccess.pid { return SettingsAccess.frame(self) }
        return descriptionRow.flatMap(switchFrame(in:))
    }

    @MainActor var switchFrame: CGRect? {
        guard pid != getpid() || self == SettingsWindow.visibleTarget else { return nil }
        return descriptionRow.flatMap(switchFrame(in:))
    }

    struct Floating: Equatable, Sendable {
        let target: WindowTarget
        let frame: CGRect
        let level: Int
    }

    static func visible(including ownWindow: WindowTarget? = nil) -> [WindowStack.Surface] {
        stack(including: ownWindow, floating: nil)
    }

    static func stack(including ownWindow: WindowTarget?, floating: ((Floating) -> Void)?) -> [WindowStack.Surface]
    {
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

    // Stay on the main actor: a concurrent WindowServer read can wait on
    // this same process's pending Core Animation commit. IDs cannot prove z-order.
    @MainActor static func visibleFrames(
        _ targets: Set<WindowTarget>, local: WindowTarget?,
        describe: (CFArray) -> CFArray? = { CGWindowListCreateDescriptionFromArray($0) }
    ) -> [WindowTarget: CGRect] {
        // Quartz expects raw window IDs, not retained NSNumber objects.
        var ids: [UnsafeRawPointer?] = targets.filter { $0.number != 0 }
            .map { UnsafeRawPointer(bitPattern: UInt($0.number)) }
        guard !ids.isEmpty, let list = CFArrayCreate(nil, &ids, ids.count, nil),
            let rows = describe(list) as? [[String: Any]]
        else { return [:] }
        var frames: [WindowTarget: CGRect] = [:]
        for row in rows {
            guard let number = row["kCGWindowNumber"] as? CGWindowID,
                let pid = row["kCGWindowOwnerPID"] as? pid_t
            else { continue }
            let target = WindowTarget(pid: pid, number: number)
            guard targets.contains(target), pid != getpid() || target == local else { continue }
            frames[target] = target.switchFrame(in: row)
        }
        return frames
    }

    static func accepts(level: Int) -> Bool {
        level >= 0 && level != Int(CGWindowLevelForKey(.cursorWindow))
    }

    // Read once in front-to-back order. Focus keeps interactive local
    // windows as blockers; actions expose only the live Settings window.
    static func read<T>(includeFloating: Bool, _ map: (WindowTarget.Floating) -> T?) -> [T] {
        guard
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
                as? [[String: Any]]
        else { return [] }
        return rows.compactMap { row in
            guard let level = row["kCGWindowLayer"] as? Int,
                level == 0 || (includeFloating && accepts(level: level)),
                let pid = row["kCGWindowOwnerPID"] as? pid_t,
                let number = row["kCGWindowNumber"] as? CGWindowID,
                (row["kCGWindowAlpha"] as? NSNumber)?.doubleValue != 0,
                let bounds = row["kCGWindowBounds"],
                let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary), frame.isUsable
            else { return nil }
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

    static func receiver(
        _ number: CGWindowID, at point: CGPoint, in windows: [Surface],
        clipped: [WindowTarget: CGRect] = [:]
    ) -> Receiver? {
        guard number != 0, let i = windows.firstIndex(where: { (clipped[$0.target] ?? $0.frame).contains(point) })
        else { return nil }
        let first = windows[i].target
        if first.number == number { return Receiver(target: first, pair: nil) }
        guard let pair = FixedHelpers.Pair.candidate(in: windows, at: i), pair.back.number == number,
            clipped[first] == clipped[pair.back], pair.accepts(point)
        else { return nil }
        return Receiver(target: pair.back, pair: pair)
    }

    @MainActor static func top(at point: CGPoint, ignoring grip: NSWindow? = nil) -> Int {
        let p = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
        var below = 0
        for _ in 0..<8 {
            let number = NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: below)
            guard number > 0, number != below else { return 0 }
            guard let local = NSApp?.window(withWindowNumber: number),
                local === grip || local.ignoresMouseEvents
            else { return number }
            below = number
        }
        return 0
    }

    @MainActor static func systemOwner(_ target: WindowTarget) -> Bool {
        target.owner?.bundleURL?.path.hasPrefix("/System/Library/CoreServices/") == true
    }

    @MainActor static func blockingFrames(
        _ layers: [WindowTarget.Floating], windows: [Surface],
        clipped: [WindowTarget: CGRect] = [:], point: CGPoint? = nil,
        forSwap: Bool = false
    ) -> [CGRect] {
        guard !layers.isEmpty else { return [] }
        return blockingLayers(
            layers, screens: NSScreen.screens.map { flip($0.frame) },
            windows: windows, clipped: clipped, point: point, forSwap: forSwap, systemOwner: systemOwner,
            hit: { CGWindowID(exactly: top(at: $0)) }
        ).map(\.frame)
    }

    // Screen-sized recording overlays may pass clicks through to the dragged
    // window. Only swap can use that press as proof. Smaller panels still block.
    static func blockingLayers(
        _ layers: [WindowTarget.Floating], screens: [CGRect], windows: [Surface],
        clipped: [WindowTarget: CGRect], point: CGPoint?, forSwap: Bool = false,
        systemOwner: (WindowTarget) -> Bool, hit: (CGPoint) -> CGWindowID?
    ) -> [WindowTarget.Floating] {
        layers.compactMap { layer in
            guard screens.contains(layer.frame) else { return layer }
            let onPressDisplay = forSwap && point.map { layer.frame.contains($0) } == true
            guard
                onPressDisplay
                    || (layer.level == Int(CGWindowLevelForKey(.dockWindow)) && systemOwner(layer.target))
            else { return layer }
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
                receiver(number, at: probe, in: windows, clipped: clipped) != nil
            else { return layer }
            return nil
        }
    }
}
