import AppKit
import PonLayout

// An interrupted native resize needs one session-level mouse-up.
// A delayed copy must never end a subsequent press.
struct NativeResizeRelease {
    private let marker = Int64.random(in: 1...Int64(Int32.max)) << 32
    private var sequence: UInt32 = 0
    private var pending: Int64?

    mutating func tag(_ event: CGEvent) {
        sequence &+= 1
        let id = marker | Int64(sequence)
        pending = id
        event.setIntegerValueField(.eventSourceUserData, value: id)
    }

    mutating func route(_ type: CGEventType, _ event: CGEvent) -> Bool? {
        if type == .leftMouseDown { pending = nil }
        guard type == .leftMouseUp else { return nil }
        let id = event.getIntegerValueField(.eventSourceUserData)
        guard (id >> 32) == (marker >> 32) else { return nil }
        guard pending == id else { return false }
        pending = nil
        return true
    }
}

/// Active filtering is switched off outside the chosen drag chord. Even then we
/// buffer just one press, returning it unchanged for a click or another chord.
@MainActor
final class ControlDrag {
    private let settings: Settings
    private let tiling: TilingEngine
    private let feedback = DragFeedbackOverlay()
    private var gesture = DragGesture.idle
    private var pressStack: WindowSwap.Stack?
    private var watch: Timer?
    private var verifyRelease: Timer?
    private var native: NativeResize?
    private var nativePreview: Timer?
    private var readingNativeFrame = false
    private var resizePreview = NativeHintClock()
    private var resizeHistory = NativeResize.History()
    private var hintStack: [WindowSwap.Surface] = []
    private var hintIndex: Int?
    private var helperCheck: Task<Void, Never>?
    private var pointerPreview: NativeResize.PointerPreview?
    private var nativePointer: NativeResize.Pointer?
    private var pendingRestore: DispatchWorkItem?
    var nativeRelease = NativeResizeRelease()
    var refreshTap: (() -> Void)?
    var pointerRestored: ((CGPoint) -> Void)?
    var resizingNatively: Bool { native != nil }
    var active: Bool { gesture.isActive }

    init(settings: Settings, tiling: TilingEngine) {
        self.settings = settings
        self.tiling = tiling
        tiling.onControlSwapPreview = { [weak self] in self?.feedback.hide() }
    }

    func end(emit: (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }) {
        interruptNative(emit: emit)
        if case .dragging(let driver) = gesture { tiling.cancelControl(driver, restore: false) }
        clear()
    }

    func escape() -> Bool {
        guard case .dragging(let driver) = gesture else { return false }
        interruptNative()
        tiling.cancelControl(driver, restore: true)
        tiling.divider.hints.stop()
        gesture = .cancelled
        feedback.hide()
        return true
    }

    func handle(_ type: CGEventType, _ event: CGEvent, post: (CGEvent) -> Void) -> Bool {
        let release = type == .leftMouseUp
        defer { if release && active { clear(released: true) } }
        switch type {
        case .leftMouseDown:
            // A lost release must precede this new press at the same tap.
            end(emit: post)
            cancelRestore()
            guard settings.running,
                settings.options.matchesDrag(event.flags),
                !CGEventSource.buttonState(.hidSystemState, button: .right),
                !CGEventSource.buttonState(.hidSystemState, button: .center),
                let down = event.copy()
            else { return true }
            let displays = NSScreen.screens.map {
                DragDisplay(frame: flip($0.frame), workArea: flip($0.visibleFrame))
            }
            guard displays.contains(where: { $0.workArea.contains(event.location) }) else { return true }
            tiling.placement.holdSnap()
            let driver: AXFrameApplier?
            if let local = SettingsWindow.visibleTarget, let window = SettingsWindow.window(for: local),
                let hit = NSApp.window(withWindowNumber: WindowStack.top(at: event.location))
            {
                guard hit === window, flip(window.frame).contains(event.location),
                    !PracticeArea.contains(event.location, in: window), local.isSettings
                else {
                    tiling.placement.endHold(click: true)
                    return true
                }
                driver = AXFrameApplier(
                    settings: local, frame: flip(window.frame), at: event.location,
                    displays: displays, center: settings.options.centerFraction)
            } else {
                driver = AXFrameApplier.begin(
                    at: event.location, displays: displays,
                    center: settings.options.centerFraction,
                    onTimeout: { settings.supportEvents.record(.windowLookupTimeout) })
            }
            guard let driver else {
                tiling.placement.endHold(click: false, missAt: event.location)
                return true
            }
            guard driver.local?.isSettings == true || !settings.options.excludes(driver.owner) else {
                tiling.placement.endHold(click: true)
                return true
            }
            let hit = driver.id
            tiling.controlPressed(hit: hit)
            if driver.target == .move, settings.options.swap || settings.options.quickIsland {
                pressStack = WindowSwap.stack(at: event.location)
            }
            // Raise the exact window on press, before click and drag diverge.
            if let target = hit, target.pid == driver.owner {
                // Neither branch uses the result. Avoid another synchronous AX
                // read of the frontmost app when the raise fails.
                target.focus(driver.window, verifyOnFailure: false)
            }
            gesture = .pressed(down, driver)
            watch = MainLoop.timer(0.30, repeats: true) { [weak self] _ in
                guard let self else { return }
                // The active tap consumes mouse-down before it reaches the session.
                // Quartz HID still records the real button while the session reports up.
                if !AXIsProcessTrusted() {
                    self.end()
                    self.refreshTap?()
                    return
                }
                guard !CGEventSource.buttonState(.hidSystemState, button: .left),
                    self.verifyRelease == nil
                else { return }
                // HID is updated before the corresponding up reaches the run loop.
                // Give that event priority over lost-release recovery. clear() cancels
                // this one-shot, including when another press starts immediately.
                self.verifyRelease = MainLoop.timer(0.055) { [weak self] _ in
                    guard let self else { return }
                    self.verifyRelease = nil
                    guard self.active, !CGEventSource.buttonState(.hidSystemState, button: .left) else { return }
                    self.end()
                    self.refreshTap?()
                }
            }
            return false
        case .rightMouseDown, .otherMouseDown:
            if pendingRestore != nil { cancelRestore() }
            if case .pressed(let down, _) = gesture {
                clear()
                post(down)
            }
            return true
        case .leftMouseDragged, .leftMouseUp:
            let point = event.location
            let driver: AXFrameApplier
            switch gesture {
            case .idle: return true
            case .cancelled: return false
            case .pressed(let down, let pending):
                guard settings.options.matchesDrag(event.flags),
                    DragGesture.moved(from: down.location, to: point)
                else {
                    if !release && settings.options.matchesDrag(event.flags) { return false }
                    tiling.placement.endHold(click: release)
                    clear()
                    post(down)
                    return true
                }
                driver = pending
                gesture = .dragging(driver)
                tiling.beginControl(driver, atPress: release ? nil : pressStack)
                pressStack = nil
                if !release { beginIndependentDrag(driver, down: down, post: post) }
            case .dragging(let current): driver = current
            }
            if let native {
                let pointer = native.redirect(event, stripping: settings.options.dragFlags)
                if nativePreview != nil {
                    resizeHistory.move(from: resizePreview.point, to: pointer.edge, at: CACurrentMediaTime())
                    resizePreview.move(to: pointer.edge)
                }
                nativePointer = pointer
                if release {
                    restoreAfterRelease(pointer)
                } else {
                    pointerPreview?.enqueue(pointer.physical) { [feedback] in feedback.movePointer(to: $0) }
                }
                return true
            }
            if driver.target == .move {
                tiling.control(
                    at: point, bypass: settings.options.bypassesTiling(event.flags),
                    released: release, time: TimeInterval(event.timestamp) / 1_000_000_000)
                if tiling.hidesDragGrid { feedback.hide() }
                if release && tiling.finishControl(driver) { return false }
            }
            if driver.local != nil {
                if let frame = driver.updateSettings(point), !release {
                    showGrid(driver, frame: frame)
                    refreshHint(frame, measured: true)
                }
                return false
            }
            driver.enqueue(point, final: release) { [weak self] sender, frame in
                guard let self, case .dragging(let current) = self.gesture, current === sender else { return }
                self.showGrid(sender, frame: frame)
                self.refreshHint(frame, measured: true)
            }
            return false
        default: return true
        }
    }

    private func showGrid(_ driver: AXFrameApplier, frame: CGRect) {
        if settings.options.grid, !tiling.hidesDragGrid {
            feedback.show(driver.target, frame: frame, options: settings.options)
        }
    }

    private func refreshHint(_ frame: CGRect, measured: Bool) {
        if let i = hintIndex, hintStack[i].frame != frame || (measured && native != nil) {
            hintStack[i].frame = frame
            tiling.divider.hints.refresh(hintStack, measured: measured)
        }
    }

    private func prepareHints(_ stack: [WindowSwap.Surface], target: WindowTarget, driver: AXFrameApplier) {
        guard settings.options.divider, let snapshot = NativeHintSnapshot(source: target, in: stack) else { return }
        hintStack = stack
        hintIndex = snapshot.index
        tiling.divider.hints.prepare([(target, driver.initial)]) { snapshot.updating(driver.frame) }
    }

    private func beginIndependentDrag(_ driver: AXFrameApplier, down: CGEvent, post: (CGEvent) -> Void) {
        guard driver.target != .move || settings.options.divider || settings.options.tileDrag,
            let target = driver.id, target.pid == driver.owner
        else { return }
        let stack = tiling.controlSnapshot ?? WindowTarget.visible(including: SettingsWindow.visibleTarget)
        prepareHints(stack, target: target, driver: driver)
        // One role check for the entire gesture, shared by hints, smart fill
        // and swap. Never use this filtered view to redirect a mouse-down.
        if let pair = stack.indices.lazy.compactMap({ FixedHelpers.Pair.candidate(in: stack, at: $0) })
            .first(where: { $0.back == target && $0.accepts(driver.press) })
        {
            let helper = pair.front
            helperCheck = SwapProbe.run(
                [helper],
                probe: { _ in
                    guard pair.verifyMoving() else { return [:] }
                    return [helper: true]
                },
                deliver: { [weak self, weak driver] answers in
                    guard let self, let driver, case .dragging(let current) = self.gesture,
                        current === driver, answers[helper] == true
                    else { return }
                    if let index = self.hintIndex {
                        let frame = self.hintStack[index].frame
                        self.prepareHints(
                            stack.filter { row in
                                row.target != helper && !pair.controls.contains { $0.target == row.target }
                            }, target: target, driver: driver)
                        self.refreshHint(frame, measured: true)
                    }
                    self.tiling.verifiedControlHelper(helper, for: target)
                })
        }
        // Never send a down through another window. A covered or off-screen
        // handle keeps the original AX route for this entire gesture.
        guard driver.local == nil,
            let mapping = NativeResize(
                target: driver.target, frame: driver.initial, press: driver.press,
                displays: driver.displays.map(\.workArea)),
            let hit = stack.first(where: { $0.frame.contains(mapping.anchor) }),
            hit.target == target, hit.frame.matchesPlacement(driver.initial, tolerance: 1.01)
        else { return }
        // A scrollbar can own even the last point of the rim. An
        // inconclusive or cold lookup stays on the verified AX driver.
        guard driver.allowsNativeGrip else { return }
        native = mapping
        pointerPreview = NativeResize.PointerPreview()
        feedback.beginPointer(at: driver.press)
        nativePointer = mapping.redirect(down, stripping: settings.options.dragFlags)
        post(down)
        let grid = settings.options.grid
        guard grid || hintIndex != nil else { return }
        resizePreview = NativeHintClock()
        resizePreview.move(to: mapping.anchor)
        let refreshRate =
            grid
            ? NSScreen.screens.first(where: {
                flip($0.frame).contains(mapping.anchor)
            })?.maximumFramesPerSecond ?? 60 : 60
        var cadence = NativeResize.GridCadence(grid: grid, refreshRate: refreshRate)
        let interval = cadence.interval
        nativePreview = MainLoop.timer(cadence.tickInterval, repeats: true) { [weak self] timer in
            guard let self, self.nativePreview === timer else { return }
            let start = CACurrentMediaTime()
            if !cadence.shouldSample(at: start) {
                guard self.resizePreview.hasPendingMove,
                    !self.resizeHistory.fineStep(mapping) || self.resizePreview.slow || self.readingNativeFrame
                else { return }
                let frame = self.resizeHistory.intermediateFrame(
                    mapping: mapping, start: driver.initial, edge: self.resizePreview.point,
                    previous: cadence.lastFrame)
                if cadence.changed(frame) { self.showGrid(driver, frame: frame) }
                return
            }
            let available = !self.readingNativeFrame && self.resizePreview.canRead(at: start)
            let step = self.resizePreview.advance(canCheck: available, now: start)
            guard step != .idle else { return }
            let request = self.resizePreview
            // Draw once per sample. Predict only while the reader is busy
            // or backed off, never ahead of a responsive native resize.
            if step == .follow {
                if !available || request.slow {
                    let frame = mapping.previewFrame(
                        driver.initial, edge: request.point, measured: self.resizeHistory.gridLimits)
                    if grid, cadence.changed(frame) { self.showGrid(driver, frame: frame) }
                    self.refreshHint(frame, measured: false)
                }
            }
            guard available else { return }
            self.readingNativeFrame = true
            Task { @MainActor [weak self] in
                let frame = await Task.detached(priority: .userInitiated) { driver.frame }.value
                guard let self else { return }
                defer { self.readingNativeFrame = false }
                guard self.nativePreview === timer, self.resizePreview.reversal == request.reversal else { return }
                var witness: CGRect?
                let observedAt = CACurrentMediaTime()
                if grid, step == .follow, let frame, frame.isUsable, observedAt - start < interval,
                    self.resizeHistory.shouldCheck(
                        mapping.previewFrame(driver.initial, edge: request.point), actual: frame,
                        target: driver.target, at: observedAt)
                {
                    witness = await Task.detached(priority: .userInitiated) { target.presentedFrame }.value
                    guard self.nativePreview === timer, self.resizePreview.reversal == request.reversal else {
                        return
                    }
                }
                let now = CACurrentMediaTime()
                let elapsed = now - start
                self.resizePreview.completed(at: now, elapsed: elapsed, interval: interval, empty: frame == nil)
                let use = self.resizePreview.use(request: request, elapsed: elapsed, interval: interval)
                guard let frame, frame.isUsable else {
                    if !request.slow, step == .follow, use == .present {
                        let fallback = mapping.previewFrame(
                            driver.initial, edge: request.point, measured: self.resizeHistory.gridLimits)
                        if grid, cadence.changed(fallback) { self.showGrid(driver, frame: fallback) }
                        self.refreshHint(fallback, measured: false)
                    }
                    return
                }
                guard use != .evidence else { return }
                let current = self.resizePreview.generation == request.generation
                let latest = self.resizePreview.point
                let caughtUp =
                    !current && use == .present && elapsed < interval
                    && (mapping.caughtUp(frame, start: driver.initial, edge: latest)
                        || self.sameContact(
                            frame, mapping: mapping, start: driver.initial,
                            requested: request.point, latest: latest))
                let result = self.resizeHistory.resolve(
                    frame, mapping: mapping, start: driver.initial,
                    edge: caughtUp ? self.resizePreview.point : request.point, at: caughtUp ? now : start,
                    witness: elapsed <= interval ? witness : nil)
                if use == .present {
                    self.refreshHint(result.frame, measured: (current || caughtUp) && result.measured)
                    // A new input can arrive during AX. Grid travel includes
                    // it even if contact cannot be confirmed on this frame.
                    let checking = step == .check && current
                    if grid, !request.slow, !checking || elapsed < interval {
                        let projected = mapping.previewFrame(
                            driver.initial, edge: latest, measured: self.resizeHistory.gridLimits)
                        let display =
                            elapsed < interval
                            ? self.resizeHistory.gridFrame(
                                frame, mapping: mapping, start: driver.initial, edge: latest, at: now,
                                previous: cadence.lastFrame, checking: checking) : projected
                        if cadence.changed(display) { self.showGrid(driver, frame: display) }
                    }
                    if grid, current {
                        let settled = self.resizeHistory.settledGrid(frame, initial: driver.initial, at: start)
                        if step == .check,
                            settled || mapping.caughtUp(frame, start: driver.initial, edge: request.point),
                            cadence.changed(frame)
                        {
                            self.showGrid(driver, frame: frame)
                        }
                    }
                }
            }
        }
    }

    private func interruptNative(emit: (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }) {
        guard let pointer = nativePointer else { return }
        endNative()
        // The app received a down. Balance it before Esc restores the frame,
        // even when a lost physical release or a disabled tap ended the drag.
        if let up = CGEvent(
            mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pointer.edge,
            mouseButton: .left)
        {
            up.flags = []
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            // EventHub passes this balancing up exactly once, even while
            // the cancelled gesture is swallowing physical drag events.
            nativeRelease.tag(up)
            emit(up)
        }
        restoreAfterRelease(pointer)
    }

    private func restoreAfterRelease(_ pointer: NativeResize.Pointer) {
        // Let the translated mouse-up reach the app before revealing the cursor.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRestore = nil
            let current = MainLoop.pointer
            if let point = pointer.restorePoint(at: current), NSScreen.at(point) != nil,
                CGWarpMouseCursorPosition(point) == .success
            {
                self.pointerRestored?(point)
            } else if current == pointer.physical {
                // Some apps leave the cursor at its physical position.
                self.pointerRestored?(current)
            }
            self.feedback.endPointer()
        }
        pendingRestore = work
        DispatchQueue.main.async(execute: work)
    }

    private func cancelRestore() {
        guard let pending = pendingRestore else { return }
        pending.cancel()
        pendingRestore = nil
        feedback.endPointer()
    }

    private func endNative() {
        helperCheck?.cancel()
        helperCheck = nil
        hintIndex = nil
        hintStack = []
        pointerPreview = nil
        nativePointer = nil
        nativePreview?.invalidate()
        nativePreview = nil
        resizeHistory = NativeResize.History()
        native = nil
    }

    private func clear(released: Bool = false) {
        if case .pressed = gesture { tiling.placement.endHold(click: false) }
        if released { tiling.divider.hints.finish(control: true) } else { tiling.divider.hints.stop() }
        endNative()
        verifyRelease?.invalidate()
        verifyRelease = nil
        watch?.invalidate()
        watch = nil
        pressStack = nil
        gesture = .idle
        feedback.hide()
    }
}

extension ControlDrag {
    private func sameContact(
        _ frame: CGRect, mapping: NativeResize, start: CGRect,
        requested: CGPoint, latest: CGPoint
    ) -> Bool {
        guard let hintIndex, frame != mapping.previewFrame(start, edge: requested) else { return false }
        return Self.sameContact(
            frame, latest: mapping.previewFrame(start, edge: latest),
            in: hintStack, source: hintIndex, spacing: settings.options.spacing)
    }

    // One point of grip rounding must not suppress an entire approach.
    // Require the same geometric peers on the same sides for both frames.
    // Divider still resolves visibility and occlusion from the real frame.
    static func sameContact(
        _ frame: CGRect, latest: CGRect, in stack: [WindowSwap.Surface],
        source: Int, spacing: CGFloat
    ) -> Bool {
        guard
            max(
                abs(frame.minX - latest.minX), abs(frame.maxX - latest.maxX),
                abs(frame.minY - latest.minY), abs(frame.maxY - latest.maxY)) <= 1
        else { return false }
        var matched = false
        for i in stack.indices where i != source {
            let peer = stack[i].frame
            let actual = SplitSeam(frame, peer, spacing: spacing, allowUnequal: true)
            let proposed = SplitSeam(latest, peer, spacing: spacing, allowUnequal: true)
            guard actual?.vertical == proposed?.vertical,
                (actual?.frames.first == frame) == (proposed?.frames.first == latest)
            else { return false }
            if actual != nil { matched = true }
        }
        return matched
    }
}
