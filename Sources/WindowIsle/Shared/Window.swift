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
    @MainActor
    func followsPointer(from initial: CGRect, down: CGPoint, to p: CGPoint) -> Bool {
        guard let target, let live = target.currentFrame else { return false }
        let top = NSScreen.at(p).map { flip($0.visibleFrame).minY }
        return live.followsDrag(from: initial, down: down, to: p, visibleTop: top)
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
    func withImmediateFrameChanges(_ change: () -> Void) {
        element.withImmediateFrameChanges(change)
    }
    func apply(_ rect: CGRect) {
        guard rect.isUsable else { return }
        withImmediateFrameChanges {
            setSize(rect.size)
            setPosition(rect.origin)
            setSize(rect.size)
        }
    }
    init?(_ p: CGPoint, in pid: pid_t) {
        // A system-wide hit can synchronously enter Pull's SwiftUI views
        // on the lookup queue, even when the captured window belongs elsewhere.
        guard pid > 0, pid != getpid() else { return nil }
        var hit: AXUIElement?
        let app = SystemWindow.application(pid)
        let result = AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &hit)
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
