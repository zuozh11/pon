import Cocoa

// A WindowServer ID survives repositioning. Keep the owner as well so a
// disappearing window can never turn a selection into a different app.
struct WindowTarget: Hashable, Sendable {
    let pid: pid_t
    let number: CGWindowID

    static func visible(including ownWindow: WindowTarget? = nil) -> [(target: WindowTarget, frame: CGRect)] {
        guard
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
                as? [[String: Any]]
        else { return [] }
        return list.compactMap { row in
            guard row["kCGWindowLayer"] as? Int == 0, let pid = row["kCGWindowOwnerPID"] as? pid_t,
                let id = row["kCGWindowNumber"] as? CGWindowID, let bounds = row["kCGWindowBounds"],
                let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary), frame.isUsable,
                (row["kCGWindowAlpha"] as? NSNumber)?.doubleValue != 0
            else { return nil }
            let target = WindowTarget(pid: pid, number: id)
            guard pid != getpid() || target == ownWindow else { return nil }
            return (target, frame)
        }
    }

    var currentFrame: CGRect? {
        Self.visible().first { $0.target == self }?.frame
    }

    // Some apps (including WeChat) expose resizable AX windows but do not
    // implement AXUIElementCopyElementAtPosition, even over their title bars.
    func resolve(at frame: CGRect) -> Window? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let windows = attribute(app, "AXWindows") as? [AXUIElement] else { return nil }
        if SystemWindow.supportsNumbers {
            guard let candidate = windows.first(where: { SystemWindow.number(of: $0) == number }),
                let exact = Window(element: candidate), exact.frame?.matchesPlacement(frame, tolerance: 2) == true
            else { return nil }
            return exact
        }
        let matches = windows.compactMap { Window(element: $0) }.filter {
            guard let f = $0.frame else { return false }
            return f.matchesPlacement(frame, tolerance: 2)
        }
        return matches.count == 1 ? matches.first : nil
    }
}

// Freeze the stacking order before the dragged window covers its destination.
// During a drag only hit-test the snapshot. Recheck the live target on release.
@MainActor
struct WindowSwap {
    typealias Surface = (target: WindowTarget, frame: CGRect)
    let source: Surface
    let area: CGRect
    private let behind: [Surface]
    private let gap: CGFloat

    init?(_ window: Window, frame: CGRect, down: CGPoint, gap: CGFloat = 10, atPress: [Surface]? = nil) {
        self.gap = gap
        guard let screen = NSScreen.screens.first(where: { flip($0.frame).contains(down) }) else {
            return nil
        }
        let area = flip(screen.visibleFrame)
        guard frame.isSplitSlot(in: area, gap: gap) else { return nil }
        var pid: pid_t = 0
        let list = atPress ?? WindowTarget.visible()
        guard AXUIElementGetPid(window.element, &pid) == .success,
            let front = list.first(where: { $0.frame.contains(down) }),
            front.target.pid == pid, window.target.map({ $0 == front.target }) ?? true,
            front.frame.matchesPlacement(frame, tolerance: 2)
        else { return nil }
        self.area = area
        source = (front.target, frame)
        behind = list.filter { $0.target != front.target }
    }

    func destination(at point: CGPoint) -> Surface? {
        guard let hit = behind.first(where: { $0.frame.contains(point) }),
            source.frame.canSwap(with: hit.frame, in: area, gap: gap)
        else { return nil }
        return hit
    }

    func resolve(_ hit: Surface, at point: CGPoint) -> Window? {
        let list = WindowTarget.visible()
        guard list.contains(where: { $0.target == source.target }),
            let current = list.first(where: { $0.target != source.target && $0.frame.contains(point) }),
            current.target == hit.target, current.frame == hit.frame
        else { return nil }
        return hit.target.resolve(at: hit.frame)
    }
}
