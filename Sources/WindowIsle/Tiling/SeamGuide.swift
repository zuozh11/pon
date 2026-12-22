import AppKit

// Record stationary windows behind a participant by identity, frame and
// order. Same-app layers still require the helper proof below.
struct LinkedPress: Sendable {
    struct Background: Equatable, Sendable {
        let owner: WindowTarget
        let frame: CGRect
    }
    var pairs: [WindowTarget: FixedHelpers.Pair] = [:]
    var backgrounds: [WindowTarget: Background] = [:]

    subscript(target: WindowTarget) -> FixedHelpers.Pair? { pairs[target] }
    var values: Dictionary<WindowTarget, FixedHelpers.Pair>.Values { pairs.values }
}

// A floating rectangle alone does not prove a click is intercepted.
// AppKit reports the window a mouse-down would actually reach. Only step
// below our own grip or a noninteractive overlay, never a foreign window.
enum GripHit {
    case ordinary(WindowTarget), desktop, unknown

    @MainActor static func read(_ point: CGPoint, grip: NSPanel) -> Self {
        guard let id = CGWindowID(exactly: WindowStack.top(at: point, ignoring: grip)), id > 0,
              let row = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              row["kCGWindowNumber"] as? CGWindowID == id,
              let level = row["kCGWindowLayer"] as? Int else { return .unknown }
        if level <= Int(CGWindowLevelForKey(.desktopIconWindow)) { return .desktop }
        guard level == 0, let owner = row["kCGWindowOwnerPID"] as? pid_t else { return .unknown }
        return .ordinary(WindowTarget(pid: owner, number: id))
    }

    struct Proof {
        let layers: [WindowTarget.Floating]
        var required: Set<WindowTarget> = []
    }

    static func verified(_ layers: [WindowTarget.Floating], at points: [CGPoint],
                         in windows: [WindowSwap.Surface], pairs: [WindowTarget: FixedHelpers.Pair] = [:],
                         hit: (CGPoint) -> Self) -> Proof? {
        let relevant = layers.filter { layer in points.contains(where: layer.frame.contains) }
        var proof = Proof(layers: relevant)
        for point in points where relevant.contains(where: { $0.frame.contains(point) }) {
            switch hit(point) {
            case .ordinary(let target):
                guard let match = WindowStack.receiver(target.number, at: point, in: windows),
                      match.target == target else { return nil }
                if let pair = match.pair {
                    guard pairs[pair.front] == pair else { return nil }
                    proof.required.insert(target)
                }
            case .desktop where !windows.contains(where: { $0.frame.contains(point) }): continue
            default: return nil
            }
        }
        return proof
    }
}

// Only the original split can be resized. Stationary neighbors never
// become participants, even when the preview ends over one.
struct LinkedLanding: Sendable {
    var pairs: [WindowTarget: FixedHelpers.Pair] = [:]
    var backgrounds: [WindowTarget: LinkedPress.Background] = [:]
    var behind: [WindowTarget: WindowTarget] { pairs.mapValues(\.back) }
    var center: CGPoint = .zero
    var origin: CGPoint = .zero
    var local: WindowTarget?
    var required: Set<WindowTarget> = []
    var frames: [CGRect] = []

    var passThrough: [WindowTarget.Floating] = []

    func unverified(_ layers: [WindowTarget.Floating]) -> [CGRect] {
        layers.compactMap { layer in
            guard layer.frame.contains(center) || layer.frame.contains(origin),
                  !passThrough.contains(layer) else { return nil }
            return layer.frame
        }
    }

    func blocked(by covers: [CGRect]) -> Bool {
        covers.contains { $0.contains(center) || $0.contains(origin) }
    }

    func recheck(_ windows: [WindowSwap.Surface], covers: [CGRect], resolved: [WindowTarget]) -> Bool {
        guard !blocked(by: covers), required.isSubset(of: resolved) else { return false }
        guard resolved.count == frames.count, zip(resolved, frames).allSatisfy({ target, frame in
            windows.first(where: { $0.target == target })?.frame == frame
        }) else { return false }
        var remaining = Set(resolved)
        for pair in pairs.values where remaining.contains(pair.back) {
            guard FixedHelpers.Pair.candidate(pair.front, in: windows) == pair else { return false }
        }
        for window in windows {
            if let pair = pairs[window.target], remaining.contains(pair.back) { continue }
            if remaining.remove(window.target) != nil {
                if remaining.isEmpty { return true }
            } else if window.frame.contains(center) || window.frame.contains(origin) {
                guard let lower = backgrounds[window.target], lower.frame == window.frame,
                      let owner = resolved.firstIndex(where: { $0 == lower.owner || $0 == pairs[lower.owner]?.back }),
                      !remaining.contains(resolved[owner]) else { return false }
            }
        }
        return false
    }

    func resolve<Handle>(_ targets: [WindowTarget], frames: [CGRect],
                         lookup: (WindowTarget, CGRect) -> Handle?,
                         overlay: (WindowTarget, Handle) -> Bool) -> (targets: [WindowTarget], windows: [Handle])? {
        var ids: [WindowTarget] = []
        var windows: [Handle] = []
        for (front, frame) in zip(targets, frames) {
            if let direct = lookup(front, frame) {
                ids.append(front)
                windows.append(direct)
            } else {
                guard let back = behind[front], let window = lookup(back, frame),
                    overlay(front, window) else { return nil }
                ids.append(back)
                windows.append(window)
            }
        }
        guard Set(ids).count == targets.count, required.isSubset(of: ids) else { return nil }
        return (ids, windows)
    }
}

extension VisibleSplit {
    func neighbors(in windows: [WindowSwap.Surface]) -> LinkedPress {
        var result = LinkedPress()
        var seen: [WindowSwap.Surface] = []
        for (index, row) in windows.enumerated() {
            if seen.count == targets.count { break }
            guard targets.contains(row.target) else {
                if let owner = seen.first(where: { $0.target.pid != row.target.pid && $0.frame.contains(row.frame) }) {
                    result.backgrounds[row.target] = .init(owner: owner.target, frame: row.frame)
                } else if targets.count == 2, let near = seen.first,
                          !targets.contains(where: { $0.pid == row.target.pid }),
                          !near.frame.intersects(row.frame), !seam.strip.intersects(row.frame),
                          let far = targets.firstIndex(where: { $0 != near.target }),
                          seam.frames[far].intersects(row.frame) {
                    // A separate window over the far pane may already be there
                    // when the user grabs the exposed divider.
                    result.backgrounds[row.target] = .init(owner: near.target, frame: row.frame)
                }
                continue
            }
            seen.append(row)
            guard let pair = FixedHelpers.Pair.candidate(in: windows, at: index),
                  !targets.contains(pair.back) else { continue }
            result.pairs[pair.front] = pair
        }
        return result
    }

    func landing(at proposed: SplitSeam, handle: CGRect, in windows: [WindowSwap.Surface],
                 pressed: LinkedPress) -> LinkedLanding? {
        let center = seam.vertical
            ? CGPoint(x: proposed.strip.midX, y: handle.midY)
            : CGPoint(x: handle.midX, y: proposed.strip.midY)
        var plan = LinkedLanding(center: center, origin: handle.center, frames: seam.frames)
        plan.local = windows.first { $0.target.pid == getpid() }?.target
        let live = neighbors(in: windows)
        if !pressed.pairs.isEmpty || !pressed.backgrounds.isEmpty {
            plan.pairs = live.pairs.filter { pressed[$0.key] == $0.value }
            let path = handle.union(handle.offsetBy(dx: center.x - handle.midX, dy: center.y - handle.midY))
            guard !plan.pairs.values.contains(where: { pair in
                pair.controls.contains { path.intersects($0.frame) }
            }) else { return nil }
        }
        var remaining = Set(targets)
        for window in windows {
            if remaining.remove(window.target) != nil {
                if remaining.isEmpty { return plan }
            } else if window.frame.contains(center) {
                if let lower = live.backgrounds[window.target], pressed.backgrounds[window.target] == lower {
                    plan.backgrounds[window.target] = lower
                    continue
                }
                guard plan.behind.values.contains(window.target) else { return nil }
                plan.required.insert(window.target)
            }
        }
        return nil
    }
}

// AppKit's unflipped canvas stays fixed while each destination moves.
// Keep the full window geometry even when only part of it is on-screen.
struct SeamPreviewLayout {
    let canvas: CGRect

    init(_ start: SplitSeam) {
        canvas = start.frames.reduce(CGRect.null) { $0.union($1) }.integral
    }

    func local(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX - canvas.minX, y: canvas.maxY - rect.maxY,
               width: rect.width, height: rect.height)
    }
}

@MainActor
final class SeamGuide {
    private let panel: Overlay
    private let split: VisibleSplit
    private let layout: SeamPreviewLayout
    private let destinations: [LandingSurface]
    private let animated: Bool
    private var handoff: SeamHandoff?

    init(split: VisibleSplit, tint: NSColor, animated: Bool) {
        self.split = split
        self.animated = animated
        layout = SeamPreviewLayout(split.seam)
        let view = NSView(frame: CGRect(origin: .zero, size: layout.canvas.size))
        view.wantsLayer = true
        panel = Overlay(view, level: NSWindow.Level.floating.rawValue - 1)
        panel.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        panel.setFrame(flip(layout.canvas), display: false)
        destinations = split.seam.frames.map { _ in
            let surface = LandingSurface(frame: .zero)
            surface.tint = tint
            view.addSubview(surface)
            return surface
        }
    }

    func show(_ seam: SplitSeam) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (surface, frame) in zip(destinations, seam.frames) {
            let local = layout.local(frame)
            if surface.frame != local { surface.frame = local }
        }
        if !panel.isVisible, animated {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.09
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.contentView?.layer?.add(fade, forKey: "appear")
        }
        CATransaction.commit()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func prepareHandoff(grip: NSPanel) {
        handoff = SeamHandoff(split: split, grip: grip, guide: panel)
    }

    func presentHandoff(grip: NSPanel) { handoff?.present(grip: grip, guide: panel) }

    func fadeOut() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return hide() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.09
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
            handoff?.panel?.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in self.hide() }
        }
    }

    func hide() {
        handoff?.hide()
        handoff = nil
        panel.orderOut(nil)
    }
}
