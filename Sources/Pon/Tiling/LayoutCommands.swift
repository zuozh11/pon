import AppKit
import PonLayout

extension Placement {
    func perform(_ action: Action, on explicit: WindowTarget? = nil) {
        guard settings.running else { return notify(settings.status) }
        if let explicit, !explicit.canParticipate { return }
        if action == .undo { return undo() }
        // Never pin a WindowServer tween as a command's undo position.
        let delay = SystemWindow.presentationDelay
        if delay > 0 {
            guard let target = explicit ?? SettingsWindow.focusedTarget ?? SystemWindow.frontmost() else { return }
            advance()
            let ticket = token
            pendingLookup = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, self.token == ticket else { return }
                self.pendingLookup = nil
                guard !self.settings.secure, NSEvent.pressedMouseButtons == 0,
                    explicit != nil || (SettingsWindow.focusedTarget ?? SystemWindow.frontmost()) == target
                else { return }
                self.perform(action, on: target)
            }
            return
        }
        let direct =
            action.tile != nil || action == .center || action == .solo || action == .restore
            || action == .nextDisplay
        if direct, let pid = explicit?.pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier,
            pid != getpid(), !options.excludes(pid)
        {
            // Pin the candidate frames at invocation. Resolve the focused AX
            // window off the input thread, without retargeting a different app.
            let candidates: [WindowStack.Surface]
            if let explicit {
                candidates = explicit.currentFrame.map { [(explicit, $0)] } ?? []
            } else {
                candidates = WindowTarget.visible().filter { $0.target.pid == pid }
            }
            advance()
            let ticket = token
            pendingLookup = Task { [weak self] in
                let lookup = await Task.detached(priority: .userInitiated) { () -> PlacementLookup? in
                    let target =
                        explicit
                        ?? SystemWindow.application(pid).element(kAXFocusedWindowAttribute)
                        .flatMap { WindowTarget($0) }
                    guard let target, let old = candidates.first(where: { $0.target == target }) else { return nil }
                    guard let result = PlacementLookup.resolve(target, at: old.frame),
                        result.window.target == target
                    else { return nil }
                    return result
                }.value
                guard !Task.isCancelled, let self, self.token == ticket else { return }
                self.pendingLookup = nil
                guard self.settings.running,
                    explicit != nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                    let lookup, let target = lookup.window.target, lookup.isCurrent(target),
                    let screen = NSScreen.owning(lookup.frame)
                else { return self.notify(L10n.text("app.tiling.select")) }
                self.perform(
                    action, target: target, window: lookup.window, old: lookup.frame, screen: screen)
            }
            return
        }
        guard let target = explicit ?? SettingsWindow.focusedTarget ?? SystemWindow.frontmost(),
            !options.excludes(target),
            let old = target.currentFrame, let window = target.resolve(at: old), let screen = NSScreen.owning(old)
        else { return notify(L10n.text("app.tiling.select")) }
        advance()
        perform(action, target: target, window: window, old: old, screen: screen)
    }

    private func perform(
        _ action: Action, target: WindowTarget, window w: Window, old: CGRect,
        screen: NSScreen
    ) {
        let area = options.tilingArea(on: screen)
        let dest: CGRect
        let restoringSolo =
            action == .solo
            && (old.matchesPlacement(Tile.full.frame(area, gap: options.spacing, margin: options.margin))
                || soloSlot(for: target)?.placed.matchesPlacement(old) == true)
        if let tile = action.tile {
            dest = tile.frame(area, gap: options.spacing, margin: options.margin)
        } else {
            switch action {
            case .solo:
                let full = Tile.full.frame(area, gap: options.spacing, margin: options.margin)
                if restoringSolo {
                    guard
                        let saved = soloSlot(for: target)?.original
                            ?? history.saved(for: target, at: old)?.original
                    else { return notify(L10n.text("app.tiling.noTile")) }
                    dest = NSScreen.owning(saved) == nil ? saved.centered(in: area) : saved
                } else {
                    dest = full
                }
            case .center: dest = old.centered(in: area)
            case .restore:
                guard let slot = history.saved(for: target, at: old) else {
                    return notify(L10n.text("app.tiling.noPosition"))
                }
                dest = NSScreen.owning(slot.original) == nil ? slot.original.centered(in: area) : slot.original
            case .nextDisplay:
                let displays = NSScreen.screens
                guard displays.count > 1, let i = displays.firstIndex(of: screen) else {
                    return notify(L10n.text("app.tiling.oneDisplay"))
                }
                dest = old.transferred(
                    from: area, to: options.tilingArea(on: displays[(i + 1) % displays.count]),
                    gap: options.spacing, margin: options.margin)
            case .pair:
                let stack = WindowTarget.visible(including: SettingsAccess.current)
                let visible = stack.filter {
                    $0.target != target && !options.excludes($0.target) && NSScreen.owning($0.frame) == screen
                        && ($0.target.isSettings || $0.target.owner?.activationPolicy == .regular)
                }
                let ticket = token
                let recent = recents()
                pendingLookup = WindowTarget.checkHelpers(in: stack, candidates: Set(visible.map(\.target))) {
                    [weak self] ids in
                    guard let self, self.token == ticket else { return }
                    self.pendingLookup = nil
                    guard self.settings.running, !self.settings.secure else { return }
                    let other =
                        recent.first(where: ids.contains) ?? visible.first { ids.contains($0.target) }?.target
                    guard let other, let item = visible.first(where: { $0.target == other }) else {
                        return self.notify(L10n.text("app.tiling.noOther"))
                    }
                    self.pair(source: other, selected: target, direction: .left, expected: (item.frame, old))
                }
                return
            default: return
            }
        }
        let pair = action == .solo ? history.pairs.first { $0[target] != nil } : nil
        place(
            w, at: dest, original: old, title: action.title, mark: action != .restore
        ) { [weak self] actual in
            guard let self, action == .solo, let actual else { return }
            self.updateSoloSlot(for: target, restored: restoringSolo, original: old, placed: actual, pair: pair)
        }
    }
}
