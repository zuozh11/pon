import Cocoa

func attribute(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var v: CFTypeRef?
    AXUIElementCopyAttributeValue(e, key as CFString, &v)
    return v
}
struct Window {
    let element: AXUIElement
    // Capture identity while the window is responsive. Its app may defer AX
    // reads while a sibling window is animating into the Dock.
    private let initialTarget: WindowTarget?
    var target: WindowTarget? { initialTarget ?? WindowTarget(element) }
    var frame: CGRect? { element.frame }
    // AX can lag the compositor while AppKit is in a title-bar tracking loop.
    func followsPointer(from initial: CGRect, down: CGPoint, to p: CGPoint) -> Bool {
        guard let target, let live = target.currentFrame, live.size == initial.size else { return false }
        let expected = initial.offsetBy(dx: p.x - down.x, dy: p.y - down.y)
        return hypot(live.minX - initial.minX, live.minY - initial.minY) > 2
            && abs(live.minX - expected.minX) < 3 && abs(live.minY - expected.minY) < 3
    }
    func setSize(_ size: CGSize) {
        var s = size
        let value = AXValueCreate(.cgSize, &s)!
        AXUIElementSetAttributeValue(element, "AXSize" as CFString, value)
    }
    func setPosition(_ origin: CGPoint) {
        var p = origin
        let value = AXValueCreate(.cgPoint, &p)!
        AXUIElementSetAttributeValue(element, "AXPosition" as CFString, value)
    }
    // With enhanced accessibility, AppKit animates AXSize and AXPosition separately.
    // A new write can cancel the previous one even when both report success.
    func withImmediateFrameChanges(_ change: () -> Void) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return change() }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        let key = "AXEnhancedUserInterface"
        guard attribute(app, key) as? Bool == true else { return change() }
        // Some apps change the flag even when the setter returns .notImplemented.
        // Always restore the original value before returning to the run loop.
        defer {
            if AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue) == .cannotComplete {
                AXUIElementSetMessagingTimeout(app, 0.1)
                AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue)
            }
        }
        AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanFalse)
        change()
    }
    func apply(_ rect: CGRect) {
        guard rect.isUsable else { return }
        withImmediateFrameChanges {
            setSize(rect.size)
            setPosition(rect.origin)
            setSize(rect.size)
        }
    }
    init?(_ p: CGPoint) {
        var hit: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        let result = AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit)
        if result == .notImplemented {
            guard let surface = WindowTarget.visible().first(where: { $0.frame.contains(p) }),
                let window = surface.target.resolve(at: surface.frame)
            else { return nil }
            self = window
            return
        }
        guard result == .success, let hit else { return nil }
        if let w = hit.element("AXWindow") ?? hit.element("AXTopLevelUIElement") {
            self.init(element: w)
        } else {
            self.init(element: hit)
        }
    }
    init?(element: AXUIElement) {
        self.element = element
        AXUIElementSetMessagingTimeout(element, 0.08)
        self.initialTarget = WindowTarget(element)
        var writable: DarwinBoolean = false
        guard let values = element.attributes(["AXRole", "AXFullScreen", "AXModal", "AXMinimized", "AXSheets"]),
            values[0] as? String == "AXWindow", values[1] as? Bool != true,
            values[2] as? Bool != true, values[3] as? Bool != true,
            (values[4] as? [AnyObject] ?? []).isEmpty, element.canSet(kAXPositionAttribute),
            AXUIElementIsAttributeSettable(element, "AXSize" as CFString, &writable) == .success,
            writable.boolValue
        else { return nil }
    }
}
