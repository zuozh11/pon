import AppKit
import PonLayout

// Capture only the participants and their possible AX owners at mouse-down.
// The pointer's destination has no say in which windows are resized.
struct LinkedParticipants: Sendable {
    let targets: [WindowTarget]
    private let frames: [CGRect]
    private(set) var pairs: [WindowTarget: FixedHelpers.Pair] = [:]

    @MainActor init(_ split: VisibleSplit, in windows: [WindowStack.Surface]) {
        targets = split.targets
        frames = split.seam.frames
        for target in split.targets {
            if let pair = FixedHelpers.Pair.candidate(target, in: windows),
                !split.targets.contains(pair.back)
            {
                pairs[target] = pair
            }
        }
    }

    func recheck(_ windows: [WindowStack.Surface], resolved: [WindowTarget]) -> Bool {
        guard resolved.count == frames.count,
            zip(resolved, frames).allSatisfy({ target, frame in
                windows.first(where: { $0.target == target })?.frame.matchesPlacement(frame, tolerance: 2) == true
            })
        else { return false }
        for pair in pairs.values where resolved.contains(pair.back) {
            guard let live = pair.selectedLayers(in: windows),
                live.frame.matchesPlacement(pair.frame, tolerance: 2)
            else { return false }
        }
        return true
    }

    func resolve<Handle>(
        lookup: (WindowTarget, CGRect) -> Handle?,
        overlay: (WindowTarget, Handle) -> Bool
    ) -> (targets: [WindowTarget], windows: [Handle])? {
        var ids: [WindowTarget] = []
        var windows: [Handle] = []
        for (front, frame) in zip(targets, frames) {
            if let direct = lookup(front, frame) {
                ids.append(front)
                windows.append(direct)
            } else {
                guard let back = pairs[front]?.back, let window = lookup(back, frame),
                    overlay(front, window)
                else { return nil }
                ids.append(back)
                windows.append(window)
            }
        }
        guard Set(ids).count == targets.count else { return nil }
        return (ids, windows)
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
        CGRect(
            x: rect.minX - canvas.minX, y: canvas.maxY - rect.maxY,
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

    init(split: VisibleSplit, animated: Bool) {
        self.split = split
        self.animated = animated
        layout = SeamPreviewLayout(split.seam)
        let view = NSView(frame: CGRect(origin: .zero, size: layout.canvas.size))
        view.wantsLayer = true
        panel = Overlay(view, level: NSWindow.Level.floating.rawValue - 1)
        panel.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        panel.setFrame(flip(layout.canvas), display: false)
        destinations = split.seam.frames.map { _ in
            let surface = LandingSurface()
            view.addSubview(surface)
            return surface
        }
    }

    func show(_ seam: SplitSeam) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (surface, frame) in zip(destinations, seam.frames) {
            let local = layout.local(frame)
            if surface.frame != local {
                surface.frame = local
                surface.showMap(frame, in: layout.canvas, center: surface.bounds.center)
            }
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
