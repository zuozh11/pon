import AppKit
import PonLayout

/// A gesture and its optional companion selections share a token. Every new
/// press invalidates unfinished animation frames and late placement corrections.
@MainActor
final class Placement {
    let settings: Settings
    private(set) var token = 0
    private var soloSlots: [WindowTarget: LayoutHistory.Slot] = [:]

    func soloSlot(for target: WindowTarget) -> LayoutHistory.Slot? { soloSlots[target] }

    func updateSoloSlot(
        for target: WindowTarget, restored: Bool, original: CGRect, placed: CGRect,
        pair: LayoutHistory.Pair? = nil
    ) {
        // The pre-restore frame is the solo frame. Only resume the pair
        // when the original two positions are still occupied.
        if let pair, pair[target]?.matchesPlacement(restored ? placed : original, tolerance: 2) == true,
            pair.allSatisfy({ id, frame in
                id == target || id.currentFrame?.matchesPlacement(frame, tolerance: 2) == true
            })
        {
            history.connect(pair)
        }
        if restored {
            soloSlots[target] = nil
        } else {
            if soloSlots.count >= 64 { soloSlots.removeAll(keepingCapacity: true) }
            soloSlots[target] = .init(original: original, placed: placed)
        }
    }

    private(set) var history = LayoutHistory()

    func connect(_ a: WindowTarget, _ first: CGRect, _ b: WindowTarget, _ second: CGRect) {
        guard a != b else { return }
        history.connect([a: first, b: second])
    }

    func prunePairs(on desktop: [WindowStack.Surface]) {
        guard flights.isEmpty, !correcting, !history.pairs.isEmpty else { return }
        let frames = Dictionary(desktop.map { ($0.target, $0.frame) }, uniquingKeysWith: { a, _ in a })
        let solo = soloSlots
        history.prunePairs { pair in
            pair.allSatisfy { id, frame in
                guard let current = frames[id] else { return id.presentedFrame != nil }
                if frame.matchesPlacement(current, tolerance: 2) { return true }
                guard let slot = solo[id] else { return false }
                return slot.original.matchesPlacement(frame) && slot.placed.matchesPlacement(current)
            }
        }
    }

    var notify: (String) -> Void = { _ in }
    var didExchange: ((CGPoint) -> Void)?
    var didLand: ((WindowTarget, CGRect, Int) -> Void)?
    var recents: () -> [WindowTarget] = { [] }
    var options: Preferences { settings.options }

    init(_ settings: Settings) { self.settings = settings }

    private struct Flight {
        let window: Window
        let before: CGRect
        let goal: WindowDestination
        var dest: CGRect { goal.rect }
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
    var pendingLookup: Task<Void, Never>? {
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
            front.target == held.target || WindowSwap.neighbor(of: front.target, in: stack) == held.target
        {
            return
        }
        endHold(click: true)
    }

    func endHold(click: Bool, missAt point: CGPoint? = nil) {
        guard let held, let writer = held.flight.writer else { return }
        self.held = nil
        let flight = held.flight
        func remember(_ rect: CGRect) {
            guard flight.goal.accepts(rect), (history.last?.token ?? flight.ticket) <= flight.ticket else { return }
            history.record(
                held.target, before: flight.before, after: rect, token: flight.ticket,
                title: flight.title, mark: flight.mark, display: display(of: flight.before))
            settings.undoTitle = history.last?.title
        }
        if !click && !held.other && point == nil {
            if let last = writer.last {
                if flight.goal.accepts(last) {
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
        next.enqueue(flight.goal, missAt: point) { [weak self] actual in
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
                    guard
                        let final = flight.goal.align(
                            flight.window, observed: flight.window.frame, from: last,
                            active: { flight.window.identity == target }),
                        flight.goal.accepts(final)
                    else { continue }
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

    private func display(of frame: CGRect) -> LayoutHistory.Display? {
        NSScreen.owning(frame).map { .init(id: $0.displayID, area: options.tilingArea(on: $0)) }
    }

    func record(
        _ window: Window, before: CGRect, after: CGRect, title: String, mark: Bool = true,
        landed: Bool = false, pairing: Bool = false
    ) {
        guard let target = window.target else { return }
        history.record(
            target, before: before, after: after, token: token, title: title, mark: mark,
            display: display(of: before), pairing: pairing)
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
                self.history.record(
                    target, before: start[i], after: end[i], token: ticket, title: title, mark: tiled,
                    display: self.display(of: start[i]))
            }
            if targets.count == 2, let step = self.history.last, step.token == ticket,
                step.previousPairs.contains(where: { pair in
                    targets.indices.allSatisfy { pair[targets[$0]]?.matchesPlacement(start[$0], tolerance: 2) == true }
                })
            {
                self.connect(targets[0], end[0], targets[1], end[1])
            }
            if self.settings.undoTitle != self.history.last?.title {
                self.settings.undoTitle = self.history.last?.title
            }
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
        commandFrame: CGRect? = nil, then done: @escaping (CGRect?) -> Void = { _ in }
    ) -> Bool {
        guard dest.isUsable, window.allowed(by: options) else {
            done(nil)
            return false
        }
        // A directly held AX window is sufficient for a single placement. If
        // WindowServer identity is unavailable, skip history and interpolation.
        let target = window.target
        let ticket = token
        let goal = WindowDestination(dest, options: options)
        // A remote resize can trigger a full browser relayout. Never queue
        // interpolated sizes behind one another, even on a fast display.
        let direct = tileDrag || commandFrame != nil || deferFailure != nil
        let initial: CGRect?
        if tileDrag {
            initial = target?.presentedFrame ?? window.frame
        } else if direct {
            initial = commandFrame ?? original
        } else {
            initial = window.frame
        }
        let start = initial ?? original
        // Center is the only interpolated external command. Do not resize it
        // five times, or take back a window resized after command selection.
        let moveOnly =
            !direct && window.element != nil && target != nil && original.size == dest.size
            && NSScreen.owning(original)?.displayID == NSScreen.owning(dest)?.displayID
        if moveOnly && initial != original {
            done(nil)
            return false
        }
        let writer =
            direct && initial != nil && target?.pid != getpid()
            ? target.map { SnapWriter(window, target: $0, start: start, drop: tileDrag) } : nil
        if let target {
            flights[target]?.writer?.stop()
            flights[target] = Flight(
                window: window, before: original, goal: goal, title: title, mark: mark,
                tileDrag: tileDrag, ticket: ticket, writer: writer)
        }
        let finish: @MainActor @Sendable (CGRect?) -> Void = { [weak self] applied in
            guard let self, self.token == ticket else { return }
            if let target {
                guard self.flights[target]?.writer === writer else { return }
                self.flights[target] = nil
            }
            guard self.settings.running, AXIsProcessTrusted() else { return done(nil) }
            guard let actual = applied, goal.accepts(actual) else {
                if let deferFailure {
                    deferFailure(applied)
                    return done(nil)
                }
                if tileDrag {
                    guard let target else { return done(nil) }
                    self.verifyDrop(
                        target, at: goal,
                        read: {
                            guard self.settings.running, AXIsProcessTrusted(), !self.options.excludes(target),
                                NSEvent.pressedMouseButtons == 0, window.identity == target
                            else { return nil }
                            return target.currentFrame
                        },
                        completion: { frame in
                            if let frame {
                                self.record(
                                    window, before: original, after: frame, title: title, mark: mark, landed: true)
                            }
                            done(frame)
                        })
                    return
                }
                done(nil)
                return
            }
            self.record(
                window, before: original, after: actual, title: title, mark: mark,
                landed: tileDrag || deferFailure != nil || actual != original)
            done(actual)
        }
        if let writer {
            writer.enqueue(goal, finished: finish)
            return true
        }
        let begin = DispatchTime.now()
        let frames: [Double] =
            direct || window.element == nil || target == nil || start == dest || !options.motion
            ? [1] : SnapMotion.steps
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
                    if moveOnly { window.moveOrigin(to: rect.origin) } else { window.apply(rect) }
                }
                let actual = window.frame
                if moveOnly, actual?.size != start.size {
                    if let target { self.flights[target] = nil }
                    done(nil)
                    return
                }
                if t == 1 {
                    finish(
                        goal.align(window, observed: actual, from: start) {
                            self.token == ticket && (target == nil || window.identity == target)
                        })
                } else if let target {
                    self.flights[target]?.last = actual
                }
            }
        }
        return true
    }

    // AX can still report an animation frame on release. Check the compositor once.
    // Never write from this callback or undo a drag because of a transient mismatch.
    func verifyDrop(
        _ target: WindowTarget, at goal: WindowDestination, read: @escaping () -> CGRect?,
        completion: @escaping (CGRect?) -> Void
    ) {
        let ticket = token
        corrections.insert(target)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3 * SnapMotion.interval) { [weak self] in
            guard let self, self.token == ticket, self.corrections.remove(target) != nil else { return }
            guard let frame = read(), goal.accepts(frame) else { return completion(nil) }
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
        beside first: (window: Window, frame: CGRect)? = nil,
        completion: @escaping (Bool) -> Void
    ) {
        let ticket = token
        func finish(_ success: Bool) {
            if success, let first, let step = history.last, step.token == ticket,
                let placed = step.changes.first(where: { $0.target == target })?.after
            {
                let room = first.frame.makingRoom(for: placed, insteadOf: dest, gap: options.spacing)
                if room != first.frame, let id = first.window.target, first.window.identity == id,
                    !options.excludes(id), first.window.frame == first.frame, window.frame == placed
                {
                    first.window.apply(room)
                    let goal = WindowDestination(room, options: options)
                    if let actual = goal.align(
                        first.window, observed: first.window.frame, from: first.frame,
                        active: { self.token == ticket && first.window.identity == id }),
                        goal.accepts(actual)
                    {
                        record(
                            first.window, before: first.frame, after: actual,
                            title: L10n.text("app.history.fill"), landed: true)
                    }
                }
            }
            if success, let first, let id = first.window.target, let a = first.window.frame,
                let b = window.frame, SplitSeam.probe(for: a, beside: b, spacing: options.spacing) != nil
            {
                connect(id, a, target, b)
            }
            completion(success)
        }
        var partial: CGRect?
        corrections.insert(target)
        place(
            window, at: dest, original: original, title: L10n.text("app.history.fill"),
            deferFailure: { partial = $0 },
            then: { [weak self] actual in
                guard let self else { return }
                self.verifySelection(
                    window, target: target, original: original, dest: actual ?? dest, ticket: ticket,
                    initial: partial, success: actual != nil, completion: finish)
                if actual != nil { finish(true) }
            })
    }

    private func verifySelection(
        _ window: Window, target: WindowTarget, original: CGRect, dest: CGRect,
        ticket: Int, initial: CGRect?, success: Bool, completion: @escaping (Bool) -> Void
    ) {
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
                    let goal = WindowDestination(dest, options: self.options)
                    if !frame.matchesPlacement(dest) {
                        window.apply(dest)
                        current = goal.align(window, observed: window.frame, from: frame) {
                            self.token == ticket && window.identity == target
                        }
                        partial = current
                    }
                    if let current, goal.accepts(current) {
                        partial = nil
                        if !reported || current != dest {
                            self.record(
                                window, before: original, after: current, title: L10n.text("app.history.fill"),
                                landed: true)
                        }
                        success = true
                    } else if delay == 0.48, current == original {
                        self.history.retract(target, token: ticket)
                        self.settings.undoTitle = self.history.last?.title
                    }
                }
                if !reported && (success || delay == 0.48) {
                    reported = true
                    completion(success)
                }
            }
        }
    }

    func finishUndo(restored: [WindowTarget: CGRect], retry: Set<WindowTarget>) {
        history.finishUndo(restored: restored, retry: retry)
        settings.undoTitle = history.last?.title
    }
}
