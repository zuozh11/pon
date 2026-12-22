import AppKit
import PonLayout

extension Placement {
    struct Change {
        let window: Window
        let target: WindowTarget
        let before: CGRect
        let atWrite: CGRect
        let after: CGRect

        // A swap checks the release position but undoes to the press position.
        init(_ window: Window, _ target: WindowTarget, before: CGRect, after: CGRect, atWrite: CGRect? = nil) {
            self.window = window
            self.target = target
            self.before = before
            self.atWrite = atWrite ?? before
            self.after = after
        }
    }

    /// Return the actual frames for history, feedback and undo. A size limit
    /// changes the layout. Only a lost or externally changed window aborts it.
    func applyTogether(_ changes: [Change], pair: Bool = false) -> [CGRect]? {
        let ticket = token
        let options = settings.options
        guard !changes.isEmpty, settings.running, !settings.secure, AXIsProcessTrusted(),
              changes.allSatisfy({ $0.window.target == $0.target && !options.excludes($0.target) && $0.after.isUsable })
        else { return nil }
        var accepted: [CGRect] = []
        func active(_ change: Change) -> Bool {
            token == ticket && settings.running && !settings.secure && AXIsProcessTrusted()
                && change.window.identity == change.target
        }
        func interrupted() -> [CGRect]? {
            for (change, frame) in zip(changes, accepted).reversed()
            where frame != change.before && frame != change.atWrite && active(change) && change.window.frame == frame {
                change.window.apply(change.before)
            }
            settings.supportEvents.record(.groupMoved)
            return nil
        }
        func place(_ change: Change, from start: CGRect, at rect: CGRect) -> CGRect? {
            guard active(change), change.window.frame?.matchesPlacement(start, tolerance: 2) == true else { return nil }
            if start != rect { change.window.apply(rect) }
            guard let observed = change.window.frame else { return nil }
            // Accept small app rounding on arrival, then track the exact result.
            if observed.matchesPlacement(rect) { return observed }
            let goal = WindowDestination(rect, options: options)
            guard let frame = goal.align(change.window, observed: observed, from: start, active: { active(change) }),
                  goal.accepts(frame) else { return nil }
            return frame
        }
        for change in changes {
            var rect = change.after
            if pair, let first = accepted.first {
                rect = rect.makingRoom(for: first, insteadOf: changes[0].after, gap: options.spacing)
            }
            guard let frame = place(change, from: change.atWrite, at: rect) else { return interrupted() }
            accepted.append(frame)
        }
        // A minimum may only become known when placing the second window.
        if pair, accepted.count == 2, accepted[0].size == changes[0].after.size {
            let first = changes[0].after
            let room = first.makingRoom(for: accepted[1], insteadOf: changes[1].after, gap: options.spacing)
            if room != first {
                guard let frame = place(changes[0], from: accepted[0], at: room) else { return interrupted() }
                accepted[0] = frame
            }
        }
        guard zip(changes, accepted).allSatisfy({ $0.window.frame?.matchesPlacement($1, tolerance: 2) == true })
        else { return interrupted() }
        return accepted
    }
}
