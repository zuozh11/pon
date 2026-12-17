import AppKit

/// Active filtering is switched off outside a Control chord. Even then we
/// buffer just one press, returning it unchanged for a click or another chord.
@MainActor
final class ControlDrag {
    private let settings: Settings
    private let tiling: TilingEngine
    private let feedback = DragFeedbackOverlay()
    private var gesture = DragGesture.idle
    private var watch: Timer?
    private var verifyRelease: Timer?
    private var linked = false
    private var native: NativeResize?
    private var nativePreview: Timer?
    private var nativePointer: NativeResize.Pointer?
    private var pendingRestore: DispatchWorkItem?
    var refreshTap: (() -> Void)?
    var active: Bool { gesture.isActive }

    init(settings: Settings, tiling: TilingEngine) {
        self.settings = settings
        self.tiling = tiling
        tiling.onControlSwapPreview = { [weak self] in self?.feedback.hide() }
    }

    func end() {
        interruptNative()
        if linked { tiling.divider.hide() }
        if case .dragging(let driver) = gesture { tiling.cancelControl(driver, restore: false) }
        clear()
    }

    func escape() -> Bool {
        guard case .dragging(let driver) = gesture else { return false }
        interruptNative()
        if linked { tiling.divider.cancelControl() } else { tiling.cancelControl(driver, restore: true) }
        tiling.divider.stopHint()
        gesture = .cancelled
        feedback.hide()
        return true
    }

    func handle(_ type: CGEventType, _ event: CGEvent, post: (CGEvent) -> Void) -> Bool {
        let release = type == .leftMouseUp
        defer { if release && active { clear() } }
        switch type {
        case .leftMouseDown:
            end()
            cancelRestore()
            guard settings.options.controlDrag, settings.running,
                DragGesture.controlOnly(event.flags),
                !CGEventSource.buttonState(.hidSystemState, button: .right),
                !CGEventSource.buttonState(.hidSystemState, button: .center),
                let down = event.copy()
            else { return true }
            let displays = NSScreen.screens.map {
                DragDisplay(frame: flip($0.frame), workArea: flip($0.visibleFrame))
            }
            guard displays.contains(where: { $0.workArea.contains(event.location) }),
                let driver = AXFrameApplier.begin(
                    at: event.location, displays: displays,
                    center: settings.options.centerFraction),
                !settings.options.excludes(driver.owner)
            else { return true }
            // Raise the exact window on press, before click and drag diverge.
            if let target = WindowTarget(driver.window), target.pid == driver.owner {
                target.focus(driver.window)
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
                guard DragGesture.controlOnly(event.flags),
                    DragGesture.moved(from: down.location, to: point)
                else {
                    if !release && DragGesture.controlOnly(event.flags) { return false }
                    clear()
                    post(down)
                    return true
                }
                driver = pending
                gesture = .dragging(driver)
                tiling.beginControl(driver)
                if driver.target != .move {
                    linked = tiling.divider.beginControl(driver)
                    if !linked && !release { beginNative(driver, down: down, post: post) }
                }
                if !linked, !release, settings.options.divider, let target = WindowTarget(driver.window) {
                    tiling.divider.prepareHint([(target, driver.initial)])
                    tiling.divider.startHint()
                }
            case .dragging(let current): driver = current
            }
            if linked {
                tiling.divider.moveControl(to: point, finished: release) { [weak self] frame in
                    guard let self, self.linked, self.settings.options.grid else { return }
                    self.feedback.show(driver.target, frame: frame, options: self.settings.options)
                }
                return false
            }
            if let native {
                let pointer = native.redirect(event)
                nativePointer = pointer
                feedback.movePointer(to: pointer.physical)
                if release { restoreAfterRelease(pointer) }
                return true
            }
            if driver.target == .move {
                tiling.control(
                    at: point, bypass: event.flags.contains(.maskAlternate),
                    sampleTime: release ? nil : Double(event.timestamp) / 1_000_000_000)
                if tiling.hidesDragGrid { feedback.hide() }
                if release && tiling.finishControl(driver) { return false }
            }
            driver.enqueue(point, final: release) { [weak self] sender, frame in
                guard let self, case .dragging(let current) = self.gesture, current === sender,
                    self.settings.options.grid, !self.tiling.hidesDragGrid
                else { return }
                self.feedback.show(sender.target, frame: frame, options: self.settings.options)
            }
            return false
        default: return true
        }
    }

    private func beginNative(_ driver: AXFrameApplier, down: CGEvent, post: (CGEvent) -> Void) {
        // Never send a down through another window. A covered or off-screen
        // handle keeps the original AX route for this entire gesture.
        guard let mapping = NativeResize(
            target: driver.target, frame: driver.initial, press: driver.press, displays: driver.displays.map(\.workArea)),
            let target = WindowTarget(driver.window), target.pid == driver.owner,
            let hit = WindowTarget.visible(including: SettingsWindow.visibleTarget)
                .first(where: { $0.frame.contains(mapping.anchor) }),
            hit.target == target, hit.frame.matchesPlacement(driver.initial, tolerance: 1.01)
        else { return }
        native = mapping
        feedback.beginPointer(at: driver.press)
        nativePointer = mapping.redirect(down)
        post(down)
        guard settings.options.grid else { return }
        feedback.show(driver.target, frame: driver.initial, options: settings.options)
        nativePreview = MainLoop.timer(1.0 / 60, repeats: true) { [weak self] _ in
            guard let self, self.native != nil, case .dragging(let current) = self.gesture,
                current === driver, let frame = target.nativeResizeFrame
            else { return }
            self.feedback.show(driver.target, frame: frame, options: self.settings.options)
        }
    }

    private func interruptNative() {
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
            up.post(tap: .cgAnnotatedSessionEventTap)
        }
        restoreAfterRelease(pointer)
    }

    private func restoreAfterRelease(_ pointer: NativeResize.Pointer) {
        // Let the translated mouse-up reach the app before revealing the cursor.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRestore = nil
            if let point = pointer.restorePoint(at: MainLoop.pointer), NSScreen.at(point) != nil {
                CGWarpMouseCursorPosition(point)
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
        nativePointer = nil
        nativePreview?.invalidate()
        nativePreview = nil
        native = nil
    }

    private func clear() {
        tiling.divider.stopHint()
        endNative()
        linked = false
        verifyRelease?.invalidate()
        verifyRelease = nil
        watch?.invalidate()
        watch = nil
        gesture = .idle
        feedback.hide()
    }
}
