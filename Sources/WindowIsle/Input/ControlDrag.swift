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
    var refreshTap: (() -> Void)?
    var active: Bool { gesture.isActive }

    init(settings: Settings, tiling: TilingEngine) {
        self.settings = settings
        self.tiling = tiling
    }

    func end() {
        if linked { tiling.divider.hide() }
        if case .dragging(let driver) = gesture { tiling.cancelControl(driver, restore: false) }
        clear()
    }

    func escape() -> Bool {
        guard case .dragging(let driver) = gesture else { return false }
        if linked { tiling.divider.cancelControl() } else { tiling.cancelControl(driver, restore: true) }
        gesture = .cancelled
        feedback.hide()
        return true
    }

    func updateFeedback() {
        guard case .dragging(let driver) = gesture, !tiling.previewing, settings.options.grid else {
            feedback.hide()
            return
        }
        if let rect = driver.window.frame { feedback.show(driver.target, frame: rect, options: settings.options) }
    }

    func handle(_ type: CGEventType, _ event: CGEvent, post: (CGEvent) -> Void) -> Bool {
        let release = type == .leftMouseUp
        defer { if release && active { clear() } }
        switch type {
        case .leftMouseDown:
            end()
            guard settings.options.controlDrag, settings.running,
                DragGesture.controlOnly(event.flags),
                !CGEventSource.buttonState(.hidSystemState, button: .right),
                !CGEventSource.buttonState(.hidSystemState, button: .center),
                let down = event.copy()
            else { return true }
            let displays = NSScreen.screens.map { flip($0.visibleFrame) }
            guard displays.contains(where: { $0.contains(event.location) }),
                let driver = AXFrameApplier.begin(
                    at: event.location, displays: displays,
                    center: settings.options.centerFraction),
                !settings.options.excludes(driver.owner)
            else { return true }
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
                if driver.target != .move { linked = tiling.divider.beginControl(driver) }
            case .dragging(let current): driver = current
            }
            if linked {
                tiling.divider.moveControl(to: point, finished: release) { [weak self] frame in
                    guard let self, self.linked, self.settings.options.grid else { return }
                    self.feedback.show(driver.target, frame: frame, options: self.settings.options)
                }
                return false
            }
            if driver.target == .move {
                tiling.control(at: point, bypass: event.flags.contains(.maskAlternate))
                if tiling.previewing { feedback.hide() }
                if release && tiling.finishControl(driver) { return false }
            }
            driver.enqueue(point, final: release) { [weak self] sender, frame in
                guard let self, case .dragging(let current) = self.gesture, current === sender,
                    self.settings.options.grid, !self.tiling.previewing
                else { return }
                self.feedback.show(sender.target, frame: frame, options: self.settings.options)
            }
            return false
        default: return true
        }
    }

    private func clear() {
        linked = false
        verifyRelease?.invalidate()
        verifyRelease = nil
        watch?.invalidate()
        watch = nil
        gesture = .idle
        feedback.hide()
    }
}
