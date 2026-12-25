import AppKit

enum SnapMotion {
    static let interval = 1.0 / 60
    static let duration = 4 * interval

    // Prepare values before the Dock calls. Each AX element belongs to one
    // lane only, including when several windows belong to the same app.
    struct Write: @unchecked Sendable {
        let element: AXUIElement
        let pid: pid_t
        let values: [(CFString, AXValue)]

        init?(_ window: Window, from start: CGRect, to goal: CGRect, in area: CGRect) {
            guard start != goal, let element = window.element, let target = window.target else { return nil }
            self.element = element
            pid = target.pid
            var size = goal.size
            var origin = goal.origin
            let position = AXValueCreate(.cgPoint, &origin)!
            let dimensions = AXValueCreate(.cgSize, &size)!
            var changes: [(CFString, AXValue)] = []
            if start.origin != origin { changes.append((kAXPositionAttribute as CFString, position)) }
            if start.size != size { changes.append((kAXSizeAttribute as CFString, dimensions)) }
            let fitsHere = area.contains(CGRect(origin: start.origin, size: size))
            let fitsThere = area.contains(CGRect(origin: origin, size: start.size))
            let shrinking = start.width >= size.width && start.height >= size.height
            if shrinking || (fitsHere && !fitsThere) {
                changes.reverse()
            } else if !fitsHere && !fitsThere && changes.count == 2
                && (size.width < start.width || size.height < start.height)
            {
                // A mixed resize may need to finish growth on the new display.
                changes.reverse()
                changes.append((kAXSizeAttribute as CFString, dimensions))
            }
            values = changes
        }

        func send(active: () -> Bool = { true }) {
            for (attribute, value) in values {
                guard active() else { return }
                AXUIElementSetAttributeValue(element, attribute, value)
            }
        }
    }

    static func submit(_ writes: [Write], active: () -> Bool) -> Bool {
        guard !writes.isEmpty else { return false }
        let lanes = Array(Dictionary(grouping: writes, by: \.pid).values)
        guard SystemWindow.beginPlacement(active: active) else { return false }
        if lanes.count == 1 {
            for write in lanes[0] { write.send() }
        } else {
            DispatchQueue.concurrentPerform(iterations: lanes.count) { i in
                for write in lanes[i] { write.send() }
            }
        }
        return true
    }
}
