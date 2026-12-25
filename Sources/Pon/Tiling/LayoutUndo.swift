import AppKit
import PonLayout

/// Resolve only the original IDs at their recorded positions. An AX miss and
/// an explicit move are different outcomes, even when the other windows succeed.
private struct UndoPlan: Sendable {
    let changes: [LayoutHistory.Change]
    private(set) var hits: [WindowTarget: PlacementLookup] = [:]
    private(set) var awaitingPresentation = false

    @MainActor func visibleFrames() -> [WindowTarget: CGRect] {
        WindowStack.visibleFrames(Set(changes.map(\.target)), local: SettingsAccess.current)
    }

    mutating func resolve(in visible: [WindowTarget: CGRect], allowPresentationDelay: Bool = false) {
        for item in changes {
            guard let current = visible[item.target] else { continue }
            if item.stillPlaced(at: current) {
                hits[item.target] = PlacementLookup.resolve(item.target, at: current)
            } else if allowPresentationDelay, item.target.resolve(at: item.after)?.identity == item.target {
                // WindowServer can trail AX by one frame immediately after a swap.
                awaitingPresentation = true
                return
            }
        }
    }

    func window(for id: WindowTarget, at frame: CGRect, returning: Placement.Change?) -> Window? {
        guard let hit = hits[id], hit.frame.matchesPlacement(frame, tolerance: 2) else { return nil }
        if let returning, returning.target == id, !returning.window.same(as: hit.window) { return nil }
        return hit.window
    }
}

extension LayoutHistory.Change {
    @MainActor fileprivate func destination(from frame: CGRect, options: Preferences) -> CGRect? {
        if let screen = NSScreen.owning(before), display == nil || display?.id == screen.displayID {
            return before
        }
        guard let screen = NSScreen.owning(frame) ?? NSScreen.main else { return nil }
        let area = options.tilingArea(on: screen)
        guard let display else { return before.centered(in: area) }
        return before.transferred(from: display.area, to: area, gap: options.spacing, margin: options.margin)
    }
}

extension Placement {
    func undoDrag(_ step: LayoutHistory.Step, window: Window, start: CGRect) {
        guard history.last == step, settings.running, !settings.secure, let source = window.target else { return }
        let ticket = token
        pendingLookup = PlacementLookup.run(
            attempts: 2, frame: { source.presentedFrame },
            read: {
                released -> (CGRect, UndoPlan)? in
                var plan = UndoPlan(changes: step.undoingDrag(source, start: start, released: released))
                let frames = await plan.visibleFrames()
                guard !Task.isCancelled else { return nil }
                plan.resolve(in: frames)
                // A missing peer never delays windows that are ready to restore.
                guard !plan.hits.isEmpty || plan.changes.isEmpty else { return nil }
                return (released, plan)
            },
            completion: { [weak self] result in
                guard let self, self.token == ticket else { return }
                self.pendingLookup = nil
                guard self.history.last == step, self.settings.running, !self.settings.secure,
                    NSEvent.pressedMouseButtons == 0, let (released, plan) = result
                else { return }
                self.advance()
                let returning = Change(window, source, before: released, after: start)
                self.restore(step, plan: plan, returning: returning)
            })
    }

    func undo() {
        guard let step = history.last else { return notify(L10n.text("app.history.empty")) }
        advance()
        undo(step, allowPresentationDelay: true)
    }

    private func undo(_ step: LayoutHistory.Step, allowPresentationDelay: Bool) {
        guard history.last == step, settings.running, !settings.secure, AXIsProcessTrusted() else { return }
        var plan = UndoPlan(changes: step.changes.reversed().filter { !options.excludes($0.target) })
        let delay = SystemWindow.presentationDelay
        if delay == 0 {
            plan.resolve(in: plan.visibleFrames(), allowPresentationDelay: allowPresentationDelay)
            guard plan.awaitingPresentation else { return restore(step, plan: plan) }
        }
        let ticket = token
        pendingLookup = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(delay, SnapMotion.interval)))
            guard let self, !Task.isCancelled, token == ticket else { return }
            pendingLookup = nil
            guard NSEvent.pressedMouseButtons == 0, !SystemWindow.secureInput else { return }
            undo(step, allowPresentationDelay: false)
        }
    }

    private func restore(_ step: LayoutHistory.Step, plan: UndoPlan, returning: Change? = nil) {
        guard history.last == step, AXIsProcessTrusted(), settings.running, !settings.secure else { return }
        let live = plan.visibleFrames()
        var restored: [WindowTarget: CGRect] = [:]
        var retry = Set<WindowTarget>()
        var changes: [Change] = []
        for item in plan.changes {
            let id = item.target
            guard let frame = live[id], !options.excludes(id), item.stillPlaced(at: frame) else { continue }
            guard let window = plan.window(for: id, at: frame, returning: returning),
                let dest = item.destination(from: frame, options: options)
            else {
                retry.insert(id)
                continue
            }
            changes.append(Change(window, id, before: frame, after: dest))
        }
        let results = animateGroup(changes) ?? changes.map { applyTogether([$0], motion: false)?.first }
        for (change, result) in zip(changes, results) {
            if let result { restored[change.target] = result } else { retry.insert(change.target) }
        }
        // Return an unrelated window used to reach the island only after
        // a member of the actual layout has been restored.
        if let returning, !restored.isEmpty, !plan.changes.contains(where: { $0.target == returning.target }),
            returning.target.currentFrame == returning.before
        {
            _ = applyTogether([returning], motion: false)
        }
        finishUndo(restored: restored, retry: retry)
        if restored.count == step.changes.count {
            notify(L10n.text("app.history.undone", step.title))
        } else if !restored.isEmpty {
            notify(L10n.text("app.history.partial"))
        } else if retry.isEmpty {
            notify(L10n.text("app.history.skipped"))
        }
    }
}
