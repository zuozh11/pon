import AppKit

/// A gesture and its optional companion selections share a token. Every new
/// press invalidates unfinished animation frames and late placement corrections.
@MainActor
final class Placement {
    let settings: Settings
    private(set) var token = 0
    private var soloSlots: [WindowTarget: CGRect] = [:]
    private(set) var history = LayoutHistory()
    var notify: (String) -> Void = { _ in }
    var didExchange: ((CGPoint) -> Void)?
    var didLand: ((WindowTarget, CGRect, Int) -> Void)?
    var recents: () -> [WindowTarget] = { [] }
    private var options: Preferences { settings.options }

    init(_ settings: Settings) { self.settings = settings }

    private struct Flight {
        let window: Window
        let before: CGRect
        let dest: CGRect
        let title: String
        let mark: Bool
        let tileDrag: Bool
        let ticket: Int
        var writer: SnapWriter?
        var last: CGRect?
    }
    private var held: (target: WindowTarget, flight: Flight, other: Bool)?
    private var regrab: (target: WindowTarget, slot: LayoutHistory.Slot)?
    private var flights: [WindowTarget: Flight] = [:]
    private var corrections = Set<WindowTarget>()
    private var pendingLookup: Task<Void, Never>? {
        willSet { pendingLookup?.cancel() }
    }
    var correcting: Bool { !corrections.isEmpty || pendingLookup != nil }

    // The chord owns down before it knows if a drag will follow. Invalidate
    // outstanding selections without joining AX writes or settling a flight.
    func controlPressed(hit: WindowTarget? = nil) {
        if let hit, let target = held?.target { held?.other = target != hit }
        pendingLookup = nil
        corrections.removeAll(keepingCapacity: true)
        // Also invalidate a released driver's afterUpdates callback. Once a
        // flight has started its token is needed for the normal settle path.
        if flights.isEmpty { token &+= 1 }
    }

    // Stop before a Ctrl hit test can queue behind a slow setter. A real
    // re-grab keeps its geometry. A click or a different window can finish the snap.
    func holdSnap() {
        held = nil
        regrab = nil
        // Only a released drag can be resumed. A command cancelled before
        // its worker starts will never deliver a completion to clear its slot.
        for (target, flight) in flights where !flight.tileDrag && flight.writer != nil {
            flight.writer?.stop()
            flights[target] = nil
            corrections.remove(target)
        }
        guard let (target, flight) = flights.first(where: { $0.value.writer != nil }) else { return }
        flights[target] = nil
        flight.writer?.stop()
        held = (target, flight, false)
    }

    func resolvePress(at point: CGPoint, in stack: [WindowSwap.Surface]) {
        guard let held, let source = stack.first(where: { $0.target == held.target }) else { return }
        // A same-frame sibling is not proof of a different click. Keep the
        // writer paused until the normal drag / mouse-up path decides.
        if source.frame.contains(point), let front = stack.first(where: { $0.frame.contains(point) }),
            front.target == held.target || WindowSwap.neighbor(of: front.target, in: stack) == held.target { return }
        endHold(click: true)
    }

    func endHold(click: Bool, missAt point: CGPoint? = nil) {
        guard let held, let writer = held.flight.writer else { return }
        self.held = nil
        let flight = held.flight
        func remember(_ rect: CGRect) {
            guard rect.matchesPlacement(flight.dest), (history.last?.token ?? flight.ticket) <= flight.ticket else { return }
            history.record(held.target, before: flight.before, after: rect, token: flight.ticket,
                           title: flight.title, mark: flight.mark)
            settings.undoTitle = history.last?.title
        }
        if !click && !held.other && point == nil {
            if let last = writer.last {
                if last.matchesPlacement(flight.dest) {
                    remember(last)
                } else {
                    // Keep restore-on-drag without publishing an intermediate tile.
                    regrab = (held.target, .init(original: flight.before, placed: last))
                }
            }
            return
        }
        guard settings.running, !options.excludes(held.target) else { return }
        let next = SnapWriter(continuing: writer)
        var resumed = flight
        resumed.writer = next
        flights[held.target] = resumed
        next.enqueue(flight.dest, missAt: point) { [weak self] actual in
            guard let self, self.flights[held.target]?.writer === next else { return }
            self.flights[held.target] = nil
            if let actual { remember(actual) }
        }
    }

    func advance(settle: Bool = true, pressing: Bool = false) {
        pendingLookup = nil
        regrab = nil
        if pressing { holdSnap() }
        let previous = flights
        flights.removeAll()
        for flight in previous.values { flight.writer?.stop() }
        if !previous.isEmpty && settings.running && AXIsProcessTrusted() {
            for (target, flight) in previous {
                guard let last = flight.last, flight.window.identity == target,
                    flight.window.frame == last
                else {
                    continue
                }
                if settle && last != flight.dest {
                    if last.size == flight.dest.size {
                        flight.window.moveOrigin(to: flight.dest.origin)
                    } else {
                        flight.window.apply(flight.dest)
                    }
                    if flight.window.frame?.matchesPlacement(flight.dest) != true {
                        if !flight.tileDrag, flight.window.frame == last { flight.window.apply(flight.before) }
                        continue
                    }
                }
                if let current = flight.window.frame {
                    record(
                        flight.window, before: flight.before, after: current, title: flight.title,
                        mark: flight.mark && settle)
                }
            }
        }
        corrections.removeAll(keepingCapacity: true)
        token &+= 1
        if !pressing {
            if settle { endHold(click: false) } else { held = nil }
        }
    }

    func record(_ window: Window, before: CGRect, after: CGRect, title: String, mark: Bool = true,
                landed: Bool = false) {
        guard let target = window.target else { return }
        history.record(target, before: before, after: after, token: token, title: title, mark: mark)
        if settings.undoTitle != history.last?.title { settings.undoTitle = history.last?.title }
        if landed { didLand?(target, after, token) }
    }

    // Capture the gesture before AX completion can race the next press.
    func linkedRecorder() -> LinkedResize.Recorder {
        let ticket = token
        return { [weak self] targets, start, end in
            guard let self, (self.history.last?.token ?? ticket) <= ticket else { return }
            let title = L10n.text("app.history.linked")
            for (i, target) in targets.enumerated() {
                let tiled = self.history.saved(for: target, at: start[i]) != nil
                self.history.record(target, before: start[i], after: end[i], token: ticket, title: title, mark: tiled)
            }
            if self.settings.undoTitle != self.history.last?.title { self.settings.undoTitle = self.history.last?.title }
        }
    }

    func slot(_ window: Window, at frame: CGRect) -> LayoutHistory.Slot? {
        guard let target = window.target else { return nil }
        if let regrab, regrab.target == target, regrab.slot.placed == frame {
            self.regrab = nil
            return regrab.slot
        }
        return history.saved(for: target, at: frame)
    }

    @discardableResult
    func place(
        _ window: Window, at dest: CGRect, original: CGRect, title: String, mark: Bool = true,
        deferFailure: ((CGRect?) -> Void)? = nil, tileDrag: Bool = false,
        commandFrame: CGRect? = nil, then done: @escaping (Bool) -> Void = { _ in }
    ) -> Bool {
        guard dest.isUsable, window.allowed(by: options),
              window.element != nil || SettingsAccess.clamped(dest.size) == dest.size else {
            done(false)
            return false
        }
        // A directly held AX window is sufficient for a single placement. If
        // WindowServer identity is unavailable, skip history and interpolation.
        let target = window.target
        let ticket = token
        // A remote resize can trigger a full browser relayout. Never queue
        // interpolated sizes behind one another, even on a fast display.
        let direct = tileDrag || commandFrame != nil || deferFailure != nil
        let initial: CGRect?
        if tileDrag { initial = target?.presentedFrame ?? window.frame }
        else if direct { initial = commandFrame ?? original }
        else { initial = window.frame }
        let start = initial ?? original
        // Center is the only interpolated external command. Do not resize it
        // five times, or take back a window resized after command selection.
        let moveOnly = !direct && window.element != nil && target != nil && original.size == dest.size
            && NSScreen.owning(original)?.displayID == NSScreen.owning(dest)?.displayID
        if moveOnly && initial != original {
            done(false)
            return false
        }
        let writer = direct && initial != nil && target?.pid != getpid()
            ? target.map { SnapWriter(window, target: $0, start: start, rollback: commandFrame, drop: tileDrag) } : nil
        if let target {
            flights[target]?.writer?.stop()
            flights[target] = Flight(
                window: window, before: original, dest: dest, title: title, mark: mark,
                tileDrag: tileDrag, ticket: ticket, writer: writer)
        }
        let finish: @MainActor @Sendable (CGRect?) -> Void = { [weak self] applied in
            guard let self, self.token == ticket else { return }
            if let target {
                guard self.flights[target]?.writer === writer else { return }
                self.flights[target] = nil
            }
            guard self.settings.running, AXIsProcessTrusted() else { return done(false) }
            guard let actual = applied, actual.matchesPlacement(dest) else {
                if let deferFailure {
                    deferFailure(applied)
                    return done(false)
                }
                if tileDrag {
                    guard let target else { return done(false) }
                    self.verifyDrop(target, at: dest, read: {
                        guard self.settings.running, AXIsProcessTrusted(), !self.options.excludes(target),
                            NSEvent.pressedMouseButtons == 0, window.identity == target
                        else { return nil }
                        return target.currentFrame
                    }) { frame in
                        if let frame {
                            self.record(window, before: original, after: frame, title: title, mark: mark, landed: true)
                        }
                        done(frame != nil)
                    }
                    return
                }
                // An app may accept a partial size. Do not strand it near an edge.
                if writer == nil, let applied, applied != original, window.frame == applied {
                    if moveOnly { window.moveOrigin(to: original.origin) }
                    else { window.apply(original) }
                }
                self.settings.supportEvents.record(.sizeLimited)
                self.notify(L10n.text("app.tiling.limited"))
                done(false)
                return
            }
            self.record(window, before: original, after: actual, title: title, mark: mark,
                        landed: tileDrag || deferFailure != nil || actual != original)
            done(true)
        }
        if let writer {
            writer.enqueue(dest, finished: finish)
            return true
        }
        let begin = DispatchTime.now()
        let frames: [Double] = direct || window.element == nil || target == nil || start == dest || !options.motion ? [1] : SnapMotion.steps
        for (i, t) in frames.enumerated() {
            let deadline = begin + Double(i) * SnapMotion.interval
            DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
                guard let self, self.token == ticket else { return }
                if let target {
                    guard let flight = self.flights[target], flight.writer === writer else { return }
                }
                if window.element == nil, window.identity == nil {
                    if t == 1 { finish(nil) }
                    return
                }
                if t < 1 && DispatchTime.now() >= deadline + SnapMotion.interval { return }
                guard self.settings.running && AXIsProcessTrusted() else {
                    if t == 1 { finish(nil) }
                    return
                }
                func tween(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * t).rounded() }
                if start != dest {
                    let rect = CGRect(
                        x: tween(start.minX, dest.minX), y: tween(start.minY, dest.minY),
                        width: tween(start.width, dest.width), height: tween(start.height, dest.height))
                    if moveOnly { window.moveOrigin(to: rect.origin) }
                    else { window.apply(rect) }
                }
                let actual = window.frame
                if moveOnly, actual?.size != start.size {
                    if let target { self.flights[target] = nil }
                    done(false)
                    return
                }
                if t == 1 { finish(actual) }
                else if let target { self.flights[target]?.last = actual }
            }
        }
        return true
    }

    // AX can still report an animation frame on release. Check the compositor once.
    // Never write from this callback or undo a drag because of a transient mismatch.
    func verifyDrop(
        _ target: WindowTarget, at dest: CGRect, read: @escaping () -> CGRect?,
        completion: @escaping (CGRect?) -> Void
    ) {
        let ticket = token
        corrections.insert(target)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3 * SnapMotion.interval) { [weak self] in
            guard let self, self.token == ticket, self.corrections.remove(target) != nil else { return }
            guard let frame = read() else { return completion(nil) }
            guard frame.matchesPlacement(dest) else {
                self.settings.supportEvents.record(.tileFailed)
                self.notify(L10n.text("app.tiling.noFit"))
                return completion(nil)
            }
            completion(frame)
        }
    }

    static func canCorrect(_ frame: CGRect, original: CGRect, partial: CGRect?, dest: CGRect) -> Bool {
        // AX can still return the old frame (or nil) before only one of the
        // two requested attributes takes effect. Accept only the exact mix.
        frame.matchesPlacement(dest) || frame.matchesPlacement(original) || frame == partial
            || (frame.origin == dest.origin && frame.size == original.size)
            || (frame.origin == original.origin && frame.size == dest.size)
    }

    func placeSelection(
        _ window: Window, target: WindowTarget, original: CGRect, at dest: CGRect,
        completion: @escaping (Bool) -> Void
    ) {
        let ticket = token
        var partial: CGRect?
        corrections.insert(target)
        let accepted = place(
            window, at: dest, original: original, title: L10n.text("app.history.fill"), deferFailure: { partial = $0 }
        ) { [weak self] success in
            guard let self else { return }
            self.verifySelection(window, target: target, original: original, dest: dest, ticket: ticket,
                                 initial: partial, success: success, completion: completion)
            if success { completion(true) }
        }
        if !accepted {
            corrections.remove(target)
            completion(false)
        }
    }

    private func verifySelection(_ window: Window, target: WindowTarget, original: CGRect, dest: CGRect,
                                 ticket: Int, initial: CGRect?, success: Bool, completion: @escaping (Bool) -> Void) {
        var reported = success
        var partial = initial
        // Activation may restore the app's old frame. A new gesture supersedes
        // this transaction, including delayed corrections for a failed first try.
        for delay in [0.23, 0.48] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.token == ticket, self.corrections.contains(target) else { return }
                if delay == 0.48 { self.corrections.remove(target) }
                guard self.settings.running, !self.options.excludes(target), AXIsProcessTrusted() else {
                    self.corrections.remove(target)
                    if !reported {
                        reported = true
                        completion(false)
                    }
                    return
                }
                var success = false
                if NSEvent.pressedMouseButtons == 0, let visible = target.currentFrame,
                    !(reported && visible.matchesPlacement(dest)),
                    let frame = window.frame, visible.matchesPlacement(frame),
                    window.identity == target
                {
                    // Activation can restore the original frame. Do not take an unrelated
                    // move or resize as permission to snap this window again.
                    guard Self.canCorrect(frame, original: original, partial: partial, dest: dest) else {
                        self.corrections.remove(target)
                        if !reported { completion(false) }
                        return
                    }
                    var current: CGRect? = frame
                    if !frame.matchesPlacement(dest) {
                        window.apply(dest)
                        current = window.frame
                        partial = current
                    }
                    if let current, current.matchesPlacement(dest) {
                        partial = nil
                        if !reported {
                            self.record(window, before: original, after: current, title: L10n.text("app.history.fill"),
                                        landed: true)
                        }
                        success = true
                    } else if delay == 0.48 {
                        window.apply(original)
                        self.history.retract(target, token: ticket)
                        self.settings.undoTitle = self.history.last?.title
                        self.settings.supportEvents.record(.tileFailed)
                        self.notify(L10n.text("app.tiling.noFit"))
                    }
                }
                if !reported && (success || delay == 0.48) {
                    reported = true
                    completion(success)
                }
            }
        }
    }

    // atWrite is the actual release position. Only an exchange restores
    // the dragged source to a different (mouse-down) position on failure.
    private typealias Change = GroupChange<Window>

    private func applyTogether(_ changes: [Change]) -> Bool {
        let ticket = token
        guard !changes.isEmpty, settings.running, !settings.secure, AXIsProcessTrusted(),
            changes.allSatisfy({ $0.window.target == $0.target && !options.excludes($0.target) && $0.after.isUsable })
        else { return false }
        let result = Self.applyGroup(changes, read: { $0.frame }, write: { $0.apply($1) },
            readForRollback: { change in
                guard self.token == ticket, self.settings.running, !self.settings.secure, AXIsProcessTrusted(),
                      change.window.identity == change.target else { return nil }
                return change.window.frame
            }, clampedSize: { $0.minimumSize })
        switch result {
        case .applied: return true
        case .rejected:
            settings.supportEvents.record(.groupFailed)
            notify(L10n.text("app.tiling.groupNoFit"))
        case .moved:
            settings.supportEvents.record(.groupMoved)
            notify(L10n.text("app.tiling.moved"))
        }
        return false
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
        pendingLookup = PlacementLookup.run(frame: { hit.frame }) { frame -> PlacementLookup? in
            // The source is already on its way across the seam. Revalidate
            // the released frame, but keep the press frame for rollback/undo.
            guard let other = PlacementLookup.resolve(hit.target, at: frame) else { return nil }
            guard other.window.target == hit.target,
                let live = PlacementLookup.resolve(source.target, at: released),
                live.window.target == source.target,
                sourceHelper?.verify(window: live.window, at: released) != false,
                targetHelper?.verify(window: other.window) != false else { return nil }
            return other
        } completion: { [weak self] result in
            guard let self, self.token == ticket else { return }
            self.pendingLookup = nil
            guard let other = result?.window, !window.same(as: other),
                self.settings.running, !self.settings.secure, NSEvent.pressedMouseButtons == 0,
                window.identity == source.target,
                swap.liveSource(for: hit) == released
            else { return }
            let first = source.frame
            guard self.applyTogether([
                Change(window, source.target, before: first, after: hit.frame, atWrite: released),
                Change(other, hit.target, before: hit.frame, after: first)
            ]) else { return }
            self.record(window, before: first, after: hit.frame, title: L10n.text("app.history.swap"), landed: true)
            self.record(other, before: hit.frame, after: first, title: L10n.text("app.history.swap"), landed: true)

            // The pointer is now over the source. Keep the exact destination
            // handle from the swap, even for two windows of the same process.
            let pointer = MainLoop.pointer
            guard self.token == ticket, !self.settings.secure, NSEvent.pressedMouseButtons == 0,
                hit.frame.contains(pointer) else { return }
            self.didExchange?(pointer)
            hit.target.focus(other.element, verifyOnFailure: false)
        }
    }

    @discardableResult
    func pair(
        source: WindowTarget, selected: WindowTarget, direction: Direction, expected: (CGRect, CGRect)? = nil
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
        let first = direction.tiles.source.frame(area, gap: options.spacing)
        let second = direction.tiles.selected.frame(area, gap: options.spacing)
        guard applyTogether([
            Change(a, source, before: f1, after: first),
            Change(b, selected, before: f2, after: second)
        ]) else { return false }
        record(a, before: f1, after: first, title: L10n.text("app.history.pair"), landed: f1 != first || f2 != second)
        record(b, before: f2, after: second, title: L10n.text("app.history.pair"), landed: f1 != first || f2 != second)
        a.raise()
        selected.focus(b.element)
        return true
    }

    func undoDrag(_ step: LayoutHistory.Step, window: Window, start: CGRect) {
        guard history.last == step, settings.running, !settings.secure, let source = window.target else { return }
        let ticket = token
        typealias Member = (change: LayoutHistory.Change, hit: PlacementLookup)
        // Share the cancellation path with exchanges, including Esc and a new press.
        pendingLookup = PlacementLookup.run(attempts: 2, frame: { source.presentedFrame }) { released -> [Member]? in
            guard let plan = step.undoingDrag(source, start: start, released: released) else { return nil }
            let frames = await MainActor.run {
                WindowStack.visibleFrames(Set(plan.map(\.target)), local: SettingsAccess.current)
            }
            var resolved: [Member] = []
            for item in plan {
                guard !Task.isCancelled, let frame = frames[item.target],
                      frame.matchesPlacement(item.after, tolerance: 2),
                      let hit = PlacementLookup.resolve(item.target, at: frame),
                      hit.window.target == item.target else { return nil }
                resolved.append((item, hit))
            }
            return resolved
        } completion: { [weak self] result in
            guard let self, self.token == ticket else { return }
            self.pendingLookup = nil
            guard self.history.last == step, self.settings.running, !self.settings.secure,
                  NSEvent.pressedMouseButtons == 0, let result else { return }
            let visible = WindowStack.visibleFrames(Set(result.map { $0.change.target }), local: SettingsAccess.current)
            var changes: [Change] = []
            for (item, hit) in result {
                guard visible[item.target] == hit.frame,
                      item.target != source || window.same(as: hit.window),
                      NSScreen.owning(item.before) != nil, !self.options.excludes(item.target) else { return }
                changes.append(Change(hit.window, item.target, before: hit.frame, after: item.before))
            }
            self.advance()
            guard self.applyTogether(changes) else { return }
            self.completeUndo(step)
        }
    }

    func undo() {
        guard let step = history.last else { return notify(L10n.text("app.history.empty")) }
        advance()
        undo(step, allowPresentationDelay: true)
    }

    private func undo(_ step: LayoutHistory.Step, allowPresentationDelay: Bool) {
        guard history.last == step, settings.running, !settings.secure, AXIsProcessTrusted() else { return }
        let visible = WindowStack.visibleFrames(Set(step.changes.map(\.target)), local: SettingsAccess.current)
        var changes: [Change] = []
        for item in step.changes.reversed() {
            // Immediately after a swap the app can already report the new
            // bounds while the compositor still shows the release frame.
            // Keep the record for one frame only if AX confirms the same ID.
            if allowPresentationDelay, let current = visible[item.target],
                !current.matchesPlacement(item.after, tolerance: 2), !options.excludes(item.target),
                item.target.resolve(at: item.after)?.identity == item.target {
                let ticket = token
                pendingLookup = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(SnapMotion.interval))
                    guard let self, !Task.isCancelled, token == ticket else { return }
                    pendingLookup = nil
                    guard NSEvent.pressedMouseButtons == 0, !SystemWindow.secureInput else { return }
                    undo(step, allowPresentationDelay: false)
                }
                return
            }
            guard let current = visible[item.target],
                current.matchesPlacement(item.after, tolerance: 2),
                !options.excludes(item.target), NSScreen.owning(item.before) != nil,
                let window = item.target.resolve(at: current)
            else {
                history.pop(restored: false)
                settings.undoTitle = history.last?.title
                notify(L10n.text("app.history.skipped"))
                return
            }
            changes.append(Change(window, item.target, before: current, after: item.before))
        }
        guard applyTogether(changes) else { return }
        completeUndo(step)
    }

    private func completeUndo(_ step: LayoutHistory.Step) {
        history.pop(restored: true)
        settings.undoTitle = history.last?.title
        notify(L10n.text("app.history.undone", step.title))
    }

    func perform(_ action: Action, on explicit: WindowTarget? = nil) {
        guard settings.running else { return notify(settings.status) }
        if let explicit, !explicit.canParticipate { return }
        if action == .undo { return undo() }
        let direct = action.tile != nil || action == .solo || action == .restore || action == .nextDisplay
        if direct, let pid = explicit?.pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier,
            pid != getpid(), !options.excludes(pid) {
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
                    let target = explicit ?? SystemWindow.application(pid).element(kAXFocusedWindowAttribute)
                        .flatMap { WindowTarget($0) }
                    guard let target, let old = candidates.first(where: { $0.target == target }) else { return nil }
                    guard let result = PlacementLookup.resolve(target, at: old.frame),
                        result.window.target == target else { return nil }
                    return result
                }.value
                guard !Task.isCancelled, let self, self.token == ticket else { return }
                self.pendingLookup = nil
                guard self.settings.running, explicit != nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                    let lookup, let target = lookup.window.target, lookup.isCurrent(target),
                    let screen = NSScreen.owning(lookup.frame)
                else { return self.notify(L10n.text("app.tiling.select")) }
                self.perform(action, target: target, window: lookup.window, old: lookup.frame, screen: screen, direct: true)
            }
            return
        }
        guard let target = explicit ?? SettingsWindow.focusedTarget ?? SystemWindow.frontmost(), !options.excludes(target),
            let old = target.currentFrame, let window = target.resolve(at: old), let screen = NSScreen.owning(old)
        else { return notify(L10n.text("app.tiling.select")) }
        advance()
        perform(action, target: target, window: window, old: old, screen: screen, direct: direct)
    }

    private func perform(_ action: Action, target: WindowTarget, window w: Window, old: CGRect,
                         screen: NSScreen, direct: Bool) {
        let area = options.tilingArea(on: screen)
        let dest: CGRect
        if let tile = action.tile {
            dest = tile.frame(area, gap: options.spacing)
        } else {
            switch action {
            case .solo:
                let full = Tile.full.frame(area, gap: options.spacing)
                if old.matchesPlacement(full) {
                    guard
                        let saved = soloSlots[target]
                            ?? history.saved(for: target, at: old)?.original
                    else { return notify(L10n.text("app.tiling.noTile")) }
                    dest = NSScreen.owning(saved) == nil ? saved.centered(in: area) : saved
                } else {
                    if soloSlots.count >= 64 { soloSlots.removeAll(keepingCapacity: true) }
                    soloSlots[target] = old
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
                    gap: options.spacing)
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
                    let other = recent.first(where: ids.contains) ?? visible.first { ids.contains($0.target) }?.target
                    guard let other, let item = visible.first(where: { $0.target == other }) else {
                        return self.notify(L10n.text("app.tiling.noOther"))
                    }
                    self.pair(source: other, selected: target, direction: .left, expected: (item.frame, old))
                }
                return
            default: return
            }
        }
        place(w, at: dest, original: old, title: action.title, mark: action != .restore,
              commandFrame: direct ? old : nil) { [weak self] success in
            if let self, success, action == .solo, old.matchesPlacement(Tile.full.frame(area, gap: self.options.spacing)) {
                self.soloSlots[target] = nil
            }
        }
    }
}

// The worker relinquishes the AX handle before the main actor uses it.
// No activation, raise or frame write is allowed on the lookup task.
struct PlacementLookup: @unchecked Sendable {
    let window: Window
    let frame: CGRect

    static func resolve(_ target: WindowTarget, at frame: CGRect) -> PlacementLookup? {
        guard let window = target.resolve(at: frame) else { return nil }
        return PlacementLookup(window: window, frame: frame)
    }

    func isCurrent(_ target: WindowTarget) -> Bool {
        window.pid == target.pid && (!SystemWindow.supportsNumbers || window.identity == target)
            && target.currentFrame == frame
    }

    @MainActor
    static func run<Value: Sendable>(
        attempts: Int = 1, frame: @escaping @Sendable () -> CGRect?,
        read: @escaping @Sendable (CGRect) async -> Value?,
        completion: @escaping @MainActor @Sendable (Value?) -> Void
    ) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            var initial: CGRect?
            for attempt in 0..<attempts {
                if attempt > 0 {
                    try? await Task.sleep(for: .milliseconds(90))
                }
                guard !Task.isCancelled else { return }
                guard let current = frame() else { continue }
                if let initial, current != initial { break }
                initial = current
                guard !Task.isCancelled, let result = await read(current) else { continue }
                await MainActor.run {
                    if !Task.isCancelled { completion(result) }
                }
                return
            }
            await MainActor.run {
                if !Task.isCancelled { completion(nil) }
            }
        }
    }
}
