import ApplicationServices
import Foundation

extension AXUIElement {
    func attributes(_ names: [String]) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(self, names as CFArray, [], &values) == .success,
            let result = values as? [AnyObject], result.count == names.count
        else { return nil }
        return result
    }

    func element(_ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    func canSet(_ attribute: String) -> Bool {
        var flag = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(self, attribute as CFString, &flag) == .success && flag.boolValue
    }

    static func rect(_ values: [AnyObject]) -> CGRect? {
        var frame = CGRect.zero
        guard CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID(),
            AXValueGetValue(values[0] as! AXValue, .cgPoint, &frame.origin),
            AXValueGetValue(values[1] as! AXValue, .cgSize, &frame.size),
            frame.origin.x.isFinite, frame.origin.y.isFinite,
            frame.width.isFinite, frame.height.isFinite, !frame.isEmpty
        else { return nil }
        return frame
    }

    var frame: CGRect? {
        attributes([kAXPositionAttribute, kAXSizeAttribute]).flatMap(Self.rect)
    }

    // An animated position restore can land after a new gesture and silently
    // reset its accepted size. Include move-only windows and Escape restores.
    func withImmediateFrameChanges<Result>(_ change: () -> Result) -> Result {
        var pid: pid_t = 0
        guard AXUIElementGetPid(self, &pid) == .success else { return change() }
        let restore = Self.suspendEnhancedUI(pid)
        defer { restore?() }
        return change()
    }

    static func suspendEnhancedUI(_ pid: pid_t) -> (() -> Void)? {
        guard pid != SettingsAccess.pid else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        let key = "AXEnhancedUserInterface"
        guard attribute(app, key) as? Bool == true else { return nil }
        // Some apps change the flag even if the setter reports notImplemented.
        AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanFalse)
        return {
            if AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue) == .cannotComplete {
                AXUIElementSetMessagingTimeout(app, 0.1)
                AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue)
            }
        }
    }

    // A timed-out AX message may still take effect. Read back the window even
    // on failure instead of inferring the result from the setter's status.
    func setPosition(_ point: CGPoint) -> CGRect? {
        var value = point
        guard let position = AXValueCreate(.cgPoint, &value) else { return nil }
        AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, position)
        return frame
    }

    func setSize(_ size: CGSize) -> CGRect? {
        var value = size
        guard let dimensions = AXValueCreate(.cgSize, &value) else { return nil }
        AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, dimensions)
        return frame
    }
}

struct AXWindow {
    let element: AXUIElement
    let frame: CGRect

    static func locate(
        _ point: CGPoint, deadline: DispatchTime,
        hitTest: (CGPoint, inout AXUIElement?) -> AXError = { point, hit in
            AXUIElementCopyElementAtPosition(
                AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        },
        visible: () -> [WindowSwap.Surface] = { WindowTarget.visible() }
    ) -> AXWindow? {
        // Cancelling a running DispatchWorkItem cannot interrupt an AX call.
        // Once it returns, leave the serial lane free for the next press.
        guard DispatchTime.now() < deadline else { return nil }
        var hit: AXUIElement?
        let status = hitTest(point, &hit)
        guard DispatchTime.now() < deadline else { return nil }
        if status == .success, let hit {
            var pid: pid_t = 0
            guard AXUIElementGetPid(hit, &pid) == .success, pid != SettingsAccess.pid else { return nil }
            return AXWindow(hit: hit, at: point, deadline: deadline)
        }
        // Some clients implement the windows list but not hit testing. Never
        // use the fallback for errors from an unresponsive app or a dialog.
        guard status == .notImplemented else { return nil }
        let stack = visible()
        guard let i = stack.firstIndex(where: { $0.frame.contains(point) }),
            DispatchTime.now() < deadline
        else { return nil }
        // This fallback can authorize input. Demand fresh proof for the hit
        // pair only, never a cached role or a scan of unrelated owners.
        let front = stack[i]
        var target = front.target
        if let pair = FixedHelpers.Pair.candidate(in: stack, at: i),
            pair.accepts(point), pair.verify(press: point, deadline: deadline)
        {
            target = pair.back
        }
        guard DispatchTime.now() < deadline,
            let window = target.resolve(at: front.frame), window.target == target, let element = window.element
        else { return nil }
        return AXWindow(hit: element, at: point, deadline: deadline)
    }

    init?(hit: AXUIElement, at point: CGPoint, deadline: DispatchTime) {
        // AXWindow reaches through nested web views. Matching on bounds or PID alone
        // can select a companion window with exactly the same rectangle.
        guard DispatchTime.now() < deadline else { return nil }
        let parent = hit.element(kAXWindowAttribute)
        guard DispatchTime.now() < deadline else { return nil }
        let window = parent ?? hit.element(kAXTopLevelUIElementAttribute) ?? hit
        guard DispatchTime.now() < deadline,
            let values = window.attributes([
                kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXSubroleAttribute,
                "AXFullScreen", kAXMinimizedAttribute, kAXModalAttribute, "AXSheets",
            ]), let frame = AXUIElement.rect(values), frame.contains(point),
            values[2] as? String == kAXWindowRole, values[3] as? String == kAXStandardWindowSubrole,
            values[4] as? Bool != true, values[5] as? Bool != true, values[6] as? Bool != true,
            (values[7] as? [AnyObject] ?? []).isEmpty,
            DispatchTime.now() < deadline, window.canSet(kAXPositionAttribute)
        else { return nil }
        element = window
        self.frame = frame
    }
}

extension AXWindow {
    struct GripControl {
        let role: String
        let window: WindowTarget?
        let orientation: String?
        let frame: CGRect?

        func allowsRightGrip(of target: WindowTarget, parent: () -> Self?) -> Bool {
            guard window == target else { return false }
            let bar = role == kAXValueIndicatorRole ? parent() : self
            guard let bar, bar.window == target else { return false }
            if bar.role != kAXScrollBarRole { return true }
            if let orientation = bar.orientation { return orientation == kAXHorizontalOrientationValue }
            guard let frame = bar.frame else { return false }
            return frame.width > frame.height
        }
    }

    // Only queried on the AX worker, for the exact translated right edge.
    // Never change the process-wide timeout on the system AX element.
    static func clearRightGrip(on element: AXUIElement, at point: CGPoint, deadline: DispatchTime) -> Bool {
        func budget(_ item: AXUIElement) -> Bool {
            let now = DispatchTime.now()
            guard now < deadline else { return false }
            let remaining = Float(deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000_000
            return AXUIElementSetMessagingTimeout(item, remaining) == .success
        }
        func control(_ item: AXUIElement) -> GripControl? {
            guard budget(item),
                let values = item.attributes([
                    kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXWindowAttribute,
                    kAXOrientationAttribute,
                ]), let role = values[2] as? String, DispatchTime.now() < deadline
            else { return nil }
            let owner: AXUIElement
            if role == kAXWindowRole {
                owner = item
            } else if CFGetTypeID(values[3]) == AXUIElementGetTypeID() {
                owner = values[3] as! AXUIElement
            } else {
                return nil
            }
            return GripControl(
                role: role, window: WindowTarget(owner),
                orientation: values[4] as? String, frame: AXUIElement.rect(values))
        }
        guard DispatchTime.now() < deadline, let target = WindowTarget(element) else { return false }
        let app = AXUIElementCreateApplication(target.pid)
        var hit: AXUIElement?
        guard budget(app), AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
            let hit, let child = control(hit)
        else { return false }
        return child.allowsRightGrip(of: target) {
            guard budget(hit), let parent = hit.element(kAXParentAttribute) else { return nil }
            return control(parent)
        }
    }
}
