import AppKit

struct GroupChange<Handle> {
    let window: Handle
    let target: WindowTarget
    let before: CGRect
    let atWrite: CGRect
    let after: CGRect

    init(_ window: Handle, _ target: WindowTarget, before: CGRect, after: CGRect, atWrite: CGRect? = nil) {
        self.window = window
        self.target = target
        self.before = before
        self.atWrite = atWrite ?? before
        self.after = after
    }

    // A setter may only move or only resize. A third size is evidence of
    // our write only if the window independently reports that minimum.
    func ownsPartial(_ frame: CGRect, minimum: @autoclosure () -> CGSize?) -> Bool {
        guard frame != atWrite, frame.origin == atWrite.origin || frame.origin == after.origin else { return false }
        if frame.size == after.size || frame.size == atWrite.size { return true }
        guard frame.origin == after.origin, let minimum = minimum() else { return false }
        let width = max(after.width, minimum.width)
        let height = max(after.height, minimum.height)
        return width <= max(atWrite.width, after.width) && height <= max(atWrite.height, after.height)
            && frame.size == CGSize(width: width, height: height)
    }
}

extension Placement {
    enum GroupResult { case applied, rejected, moved }

    static func applyGroup<Handle>(
        _ changes: [GroupChange<Handle>], read: (Handle) -> CGRect?, write: (Handle, CGRect) -> Void,
        readForRollback: (GroupChange<Handle>) -> CGRect?, clampedSize: (Handle) -> CGSize?
    ) -> GroupResult {
        // Keep the first readback, not the requested frame. Never adopt a
        // later external move just because the rest of this group failed.
        var accepted: [CGRect] = []
        func rollback() {
            for (change, frame) in zip(changes, accepted).reversed()
            where frame != change.before && frame != change.atWrite && readForRollback(change) == frame {
                write(change.window, change.before)
            }
        }
        for change in changes {
            write(change.window, change.after)
            let observed = read(change.window)
            guard let frame = observed, frame.matchesPlacement(change.after, tolerance: 2) else {
                if let observed, change.ownsPartial(observed, minimum: clampedSize(change.window)) {
                    accepted.append(observed)
                }
                rollback()
                return .rejected
            }
            accepted.append(frame)
        }
        guard changes.allSatisfy({ read($0.window)?.matchesPlacement($0.after, tolerance: 2) == true }) else {
            rollback()
            return .moved
        }
        return .applied
    }
}

extension Window {
    // Only consulted for an unexpected size on the failure path.
    var minimumSize: CGSize? {
        guard let element else { return SettingsAccess.minimum }
        guard let value = attribute(element, "AXMinSize") ?? attribute(element, "AXMinimumSize"),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }
}
