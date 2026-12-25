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

    // A nil batch means no write was sent. After submission, read every
    // member even on partial failure so rollback can account for both sides.
    func animateGroup(_ changes: [Change]) -> [CGRect?]? {
        guard options.motion, SystemWindow.presentationDelay == 0, settings.running,
            !settings.secure, AXIsProcessTrusted(), !changes.isEmpty,
            changes.allSatisfy({ $0.window.element != nil && !options.excludes($0.target) && $0.after.isUsable })
        else { return nil }
        let ticket = token
        let goals = changes.map { WindowDestination($0.after, options: options) }
        let writes = zip(changes, goals).compactMap { change, goal in
            SnapMotion.Write(change.window, from: change.atWrite, to: change.after, in: goal.area)
        }
        let restore = Set(writes.map(\.pid)).compactMap(AXUIElement.suspendEnhancedUI)
        defer { for resume in restore { resume() } }
        guard
            SnapMotion.submit(
                writes,
                active: {
                    token == ticket
                        && changes.allSatisfy {
                            $0.window.identity == $0.target
                                && $0.window.frame?.matchesPlacement($0.atWrite, tolerance: 2) == true
                        }
                })
        else { return nil }
        return zip(changes, goals).map { change, goal in
            guard change.window.identity == change.target, let observed = change.window.frame else { return nil }
            if observed.matchesPlacement(change.after) { return observed }
            guard
                let actual = goal.align(
                    change.window, observed: observed, from: change.atWrite,
                    active: {
                        token == ticket && change.window.identity == change.target
                    }), goal.accepts(actual)
            else { return nil }
            return actual
        }
    }

    /// Return the actual frames for history, feedback and undo. A size limit
    /// changes the layout. Only a lost or externally changed window aborts it.
    func applyTogether(_ changes: [Change], pair: Bool = false, motion: Bool = true) -> [CGRect]? {
        let ticket = token
        let options = settings.options
        guard !changes.isEmpty, settings.running, !settings.secure, AXIsProcessTrusted(),
            changes.allSatisfy({
                $0.window.target == $0.target && !options.excludes($0.target) && $0.after.isUsable
            })
        else { return nil }
        var accepted: [CGRect] = []
        func active(_ change: Change) -> Bool {
            token == ticket && settings.running && !settings.secure && AXIsProcessTrusted()
                && change.window.identity == change.target
        }
        func interrupted() -> [CGRect]? {
            for (change, frame) in zip(changes, accepted).reversed()
            where frame != change.before && frame != change.atWrite && active(change)
                && change.window.frame == frame
            {
                change.window.apply(change.before)
            }
            settings.supportEvents.record(.groupMoved)
            return nil
        }
        func place(_ change: Change, from start: CGRect, at rect: CGRect) -> CGRect? {
            guard active(change), change.window.frame?.matchesPlacement(start, tolerance: 2) == true else {
                return nil
            }
            if start != rect { change.window.apply(rect) }
            guard let observed = change.window.frame else { return nil }
            // Accept small app rounding on arrival, then track the exact result.
            if observed.matchesPlacement(rect) { return observed }
            let goal = WindowDestination(rect, options: options)
            guard
                let frame = goal.align(change.window, observed: observed, from: start, active: { active(change) }),
                goal.accepts(frame)
            else { return nil }
            return frame
        }
        if motion, let batch = animateGroup(changes) {
            accepted = zip(changes, batch).map { $1 ?? $0.atWrite }
            guard !batch.contains(nil) else { return interrupted() }
        } else {
            for change in changes {
                guard let frame = place(change, from: change.atWrite, at: change.after) else {
                    return interrupted()
                }
                accepted.append(frame)
            }
        }
        // Only the actual write reveals app minima. Keep the opposite edge
        // pinned and give the constrained member room without another toggle.
        if pair, accepted.count == 2 {
            let constrained = accepted[0].size == changes[0].after.size ? 1 : 0
            let other = 1 - constrained
            let planned = changes[other].after
            let room = planned.makingRoom(
                for: accepted[constrained], insteadOf: changes[constrained].after, gap: options.spacing)
            if room != planned {
                guard let frame = place(changes[other], from: accepted[other], at: room) else {
                    return interrupted()
                }
                accepted[other] = frame
            }
        }
        guard zip(changes, accepted).allSatisfy({ $0.window.frame?.matchesPlacement($1, tolerance: 2) == true })
        else { return interrupted() }
        return accepted
    }

    func exchange(_ window: Window, swap: WindowSwap, hit: WindowSwap.Surface, controlled: Bool) {
        pendingLookup = nil
        let source = swap.source
        guard !options.excludes(hit.target), let released = swap.liveSource(for: hit),
            controlled || !released.matchesPlacement(source.frame)
        else { return }
        let ticket = token
        let sourceHelper = swap.helpers[source.target].flatMap { swap.pairs[$0] }
        let targetHelper = swap.helpers[hit.target].flatMap { swap.pairs[$0] }
        pendingLookup = PlacementLookup.run(
            frame: { hit.frame },
            read: { frame -> PlacementLookup? in
                // The source is already on its way across the seam. Revalidate
                // the released frame, but keep the press frame for rollback/undo.
                guard let other = PlacementLookup.resolve(hit.target, at: frame) else { return nil }
                guard other.window.target == hit.target,
                    let live = PlacementLookup.resolve(source.target, at: released),
                    live.window.target == source.target,
                    sourceHelper?.verify(window: live.window, at: released) != false,
                    targetHelper?.verify(window: other.window) != false
                else { return nil }
                return other
            },
            completion: { [weak self] result in
                guard let self, self.token == ticket else { return }
                self.pendingLookup = nil
                guard let other = result?.window, !window.same(as: other),
                    self.settings.running, !self.settings.secure, NSEvent.pressedMouseButtons == 0,
                    window.identity == source.target,
                    swap.liveSource(for: hit) == released
                else { return }
                let first = source.frame
                guard
                    let frames = self.applyTogether([
                        Change(window, source.target, before: first, after: hit.frame, atWrite: released),
                        Change(other, hit.target, before: hit.frame, after: first),
                    ])
                else { return }
                self.record(
                    window, before: first, after: frames[0], title: L10n.text("app.history.swap"), landed: true)
                self.record(
                    other, before: hit.frame, after: frames[1], title: L10n.text("app.history.swap"), landed: true)

                let pointer = MainLoop.pointer
                guard self.token == ticket, !self.settings.secure, NSEvent.pressedMouseButtons == 0,
                    hit.frame.contains(pointer)
                else { return }
                self.didExchange?(pointer)
                source.target.focus(window.element, verifyOnFailure: false)
            })
    }

    @discardableResult
    func pair(
        source: WindowTarget, selected: WindowTarget, direction: Direction, expected: (CGRect, CGRect)? = nil,
        exitingOverview: Bool = false
    ) -> Bool {
        guard source != selected, !options.excludes(source), !options.excludes(selected) else { return false }
        let frames = WindowStack.visibleFrames([source, selected], local: SettingsAccess.current)
        guard let f1 = frames[source], let f2 = frames[selected],
            expected.map({ $0.0 == f1 && $0.1 == f2 }) ?? true,
            let screen = NSScreen.owning(f2), NSScreen.owning(f1)?.displayID == screen.displayID,
            let a = source.resolve(at: f1), let b = selected.resolve(at: f2)
        else {
            notify(L10n.text("app.tiling.selectPair"))
            return false
        }
        advance()
        let area = options.tilingArea(on: screen)
        let first = direction.tiles.source.frame(area, gap: options.spacing, margin: options.margin)
        let second = direction.tiles.selected.frame(area, gap: options.spacing, margin: options.margin)
        guard
            let frames = applyTogether(
                [
                    Change(a, source, before: f1, after: first),
                    Change(b, selected, before: f2, after: second),
                ], pair: true, motion: !exitingOverview)
        else { return false }
        let landed = f1 != frames[0] || f2 != frames[1]
        if landed || !history.pairs.contains([source: f1, selected: f2]) {
            let title = L10n.text("app.history.pair")
            record(a, before: f1, after: frames[0], title: title, landed: landed, pairing: true)
            record(b, before: f2, after: frames[1], title: title, landed: landed, pairing: true)
            connect(source, frames[0], selected, frames[1])
        }
        a.raise()
        selected.focus(b.element)
        return true
    }
}
