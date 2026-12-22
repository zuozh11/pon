import Cocoa
import PonLayout

func attribute(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var v: CFTypeRef?
    AXUIElementCopyAttributeValue(e, key as CFString, &v)
    return v
}
struct Window {
    let element: AXUIElement?
    // Capture identity while the window is responsive. Its app may defer AX
    // reads while a sibling window is animating into the Dock.
    private let initialTarget: WindowTarget?
    var target: WindowTarget? { initialTarget ?? element.flatMap(WindowTarget.init) }
    var identity: WindowTarget? {
        if let element { return WindowTarget(element) }
        guard let initialTarget, initialTarget.isSettings else { return nil }
        return initialTarget
    }
    var frame: CGRect? {
        if let element { return element.frame }
        return initialTarget.flatMap(SettingsAccess.frame)
    }

    init?(settings target: WindowTarget) {
        guard target.isSettings else { return nil }
        initialTarget = target
        element = nil
    }

    func allowed(by options: Preferences) -> Bool {
        if let initialTarget { return !options.excludes(initialTarget) }
        return !options.excludes(pid)
    }

    func same(as other: Window) -> Bool {
        if let element, let peer = other.element { return CFEqual(element, peer) }
        return element == nil && other.element == nil && identity != nil && identity == other.identity
    }
    @MainActor func raise() {
        if let element {
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        } else if let id = identity {
            id.focus()
        }
    }
    // AX can lag the compositor while AppKit is in a title-bar tracking loop.
    @MainActor
    func followsPointer(from initial: CGRect, down: CGPoint, to p: CGPoint, trail: DragTrail) -> Bool {
        guard let target, let live = target.presentedFrame else { return false }
        let top = NSScreen.at(p).map { flip($0.visibleFrame).minY }
        return trail.matches(live, from: initial, down: down, latest: p, visibleTop: top, at: CACurrentMediaTime())
    }
    func setSize(_ size: CGSize) {
        guard let element else {
            if let frame { apply(CGRect(origin: frame.origin, size: size)) }
            return
        }
        var s = size
        let value = AXValueCreate(.cgSize, &s)!
        AXUIElementSetAttributeValue(element, "AXSize" as CFString, value)
    }
    func setPosition(_ origin: CGPoint) {
        guard let element else {
            if let frame { apply(CGRect(origin: origin, size: frame.size)) }
            return
        }
        var p = origin
        let value = AXValueCreate(.cgPoint, &p)!
        AXUIElementSetAttributeValue(element, "AXPosition" as CFString, value)
    }
    func withImmediateFrameChanges(_ change: () -> Void) {
        if let element { element.withImmediateFrameChanges(change) } else { change() }
    }
    func moveOrigin(to point: CGPoint) {
        withImmediateFrameChanges { setPosition(point) }
    }

    func apply(_ rect: CGRect) {
        guard rect.isUsable else { return }
        if element == nil, let initialTarget { return SettingsAccess.apply(rect, to: initialTarget) }
        withImmediateFrameChanges {
            setSize(rect.size)
            setPosition(rect.origin)
            setSize(rect.size)
        }
    }
    init?(_ p: CGPoint, in pid: pid_t) {
        // A system-wide hit can synchronously enter Pon!'s SwiftUI views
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
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid != SettingsAccess.pid else { return nil }
        self.element = element
        AXUIElementSetMessagingTimeout(element, 0.08)
        self.initialTarget = WindowTarget(element)
        guard Self.supportsPlacement(element) == true else { return nil }
    }

    // A missing AX reply is not proof that the window is fixed. Only a
    // confirmed positive authorizes Window construction or a swap hint.
    static func supportsPlacement(_ element: AXUIElement) -> Bool? {
        guard let values = element.attributes(["AXRole", "AXFullScreen", "AXModal", "AXMinimized", "AXSheets"]),
            let role = values[0] as? String
        else { return nil }
        guard role == "AXWindow", values[1] as? Bool != true, values[2] as? Bool != true,
            values[3] as? Bool != true, (values[4] as? [AnyObject] ?? []).isEmpty
        else { return false }
        for key in [kAXPositionAttribute, kAXSizeAttribute] {
            var writable: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(element, key as CFString, &writable) == .success else {
                return nil
            }
            if !writable.boolValue {
                // A movable standard window can keep its fixed size. Never
                // promote an unknown, non-resizable helper to a layout target.
                return key == kAXSizeAttribute
                    && attribute(element, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
            }
        }
        return true
    }
}
