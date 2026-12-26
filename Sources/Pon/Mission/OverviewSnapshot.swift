import AppKit
import PonLayout

extension WindowTarget {
    func allowsOverview(_ options: Preferences, settings: WindowTarget?, quit: Bool = false) -> Bool {
        if pid == getpid() { return !quit && self == settings }
        return !options.excludes(pid)
    }

    @MainActor
    func focusFromOverview() {
        guard pid == getpid() else {
            focus()
            return
        }
        guard let window = SettingsWindow.window(for: self) else { return }
        SettingsWindow.bringToFront(window)
    }
}

struct OverviewItem {
    let element: AXUIElement
    let target: WindowTarget
    let frame: CGRect
    let live: CGRect
    let display: CGDirectDisplayID
    var tile: MissionTile { MissionTile(id: target.number, frame: frame) }
    var landed: Bool { MissionGeometry.landed(frame, live: live) }

    func matches(_ other: OverviewItem?) -> Bool {
        guard let other else { return false }
        return target == other.target && frame == other.frame && display == other.display
    }

    func containsCross(_ point: CGPoint) -> Bool {
        hypot(point.x - frame.minX, point.y - frame.minY + 1) <= 11
    }
}

/// Only one frame of the system's overview. Eagerly discard AX references
/// after a tick; live window IDs are the stable bridge back to the desktop.
struct OverviewSnapshot {
    let process: pid_t
    let root: AXUIElement
    let items: [OverviewItem]
    let helpers: FixedHelpers

    // Space enlarges a surface without updating its AX button. Even an
    // exact AX hit on a different button can then be hidden underneath it.
    func enlarged(on display: CGDirectDisplayID) -> Bool {
        items.contains {
            $0.display == display && $0.live.width > $0.frame.width + 2.01
                && $0.live.height > $0.frame.height + 2.01
        }
    }

    func settledTiles(on display: CGDirectDisplayID) -> [MissionTile] {
        let local = items.filter { $0.display == display }
        guard !enlarged(on: display), local.allSatisfy(\.landed) else { return [] }
        // AX can report the destination for the whole animation. Compare
        // consecutive compositor frames before accepting a new selection.
        return local.map { MissionTile(id: $0.tile.id, frame: $0.live) }
    }

    func sameGeometry(as previous: Self?) -> Bool {
        guard let previous, process == previous.process else { return false }
        return items.elementsEqual(previous.items) { $0.matches($1) && $0.live == $1.live }
    }

    static func children(of element: AXUIElement) -> [AXUIElement] {
        let list = (attribute(element, "AXChildren") as? [AXUIElement]) ?? []
        for item in list { AXUIElementSetMessagingTimeout(item, 0.025) }
        return list
    }

    static let owners = ["com.apple.WindowManager", "com.apple.dock"]

    private static func displays(in bundles: [String] = owners) -> (pid_t, AXUIElement, [AXUIElement])? {
        for bundle in bundles {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else {
                continue
            }
            let root = SystemWindow.application(app.processIdentifier, timeout: 0.025)
            var groups = children(of: root)
            if bundle == "com.apple.dock" {
                guard let mc = groups.first(where: { attribute($0, "AXIdentifier") as? String == "mc" }) else {
                    continue
                }
                groups = children(of: mc)
            }
            let displays = groups.filter { attribute($0, "AXIdentifier") as? String == "mc.display" }
            if !displays.isEmpty { return (app.processIdentifier, root, displays) }
        }
        return nil
    }

    static func isPresent() -> Bool { displays() != nil }

    private static func bounds(_ value: AnyObject?) -> CGRect? {
        var r = CGRect.zero
        guard let value, CFGetTypeID(value) == AXValueGetTypeID(),
            AXValueGetValue(value as! AXValue, .cgRect, &r), r.isUsable
        else { return nil }
        return r
    }

    // An empty WindowManager display can mask a populated Dock tree.
    // Only native entry may change owners. Command-Tab pins its original process.
    @MainActor
    static func nativeFrame(_ first: OverviewSnapshot?, dock: () -> OverviewSnapshot?) -> OverviewSnapshot? {
        guard let first else { return dock() }
        guard first.items.isEmpty, let alternate = dock(), !alternate.items.isEmpty else { return first }
        return alternate
    }

    @MainActor
    static func readNative() -> OverviewSnapshot? {
        nativeFrame(read(in: ["com.apple.WindowManager"])) { read(in: ["com.apple.dock"]) }
    }

    @MainActor
    static func read(in bundles: [String] = owners) -> OverviewSnapshot? {
        guard let (pid, root, groups) = displays(in: bundles) else { return nil }
        let visible = WindowTarget.visible(including: SettingsWindow.visibleTarget)
        let checked = FixedHelpers.inspect(visible)
        let lookup = Dictionary(
            checked.windows.map { ($0.target.number, $0) }, uniquingKeysWith: { first, _ in first })
        var items: [OverviewItem] = []
        for display in groups {
            let id = (attribute(display, "AXDisplayID") as? NSNumber)?.uint32Value
            let parent = id ?? bounds(attribute(display, "AXFrame")).flatMap { NSScreen.owning($0)?.displayID }
            var buttons = children(of: display)
            if let group = buttons.first(where: { attribute($0, "AXIdentifier") as? String == "mc.windows" }) {
                buttons = children(of: group)
            }
            for element in buttons {
                guard let values = element.attributes(["AXRole", "wid", "AXEnabled", "AXFrame"]),
                    values[0] as? String == "AXButton",
                    let n = (values[1] as? NSNumber)?.uint32Value, let surface = lookup[n],
                    values[2] as? Bool != false, let frame = bounds(values[3]) ?? element.frame,
                    let displayID = parent ?? NSScreen.owning(frame)?.displayID
                else { continue }
                items.append(
                    OverviewItem(
                        element: element, target: surface.target, frame: frame,
                        live: surface.frame, display: displayID))
            }
        }
        return OverviewSnapshot(process: pid, root: root, items: items, helpers: checked)
    }

    func item(_ target: WindowTarget?) -> OverviewItem? {
        guard let target else { return nil }
        return items.first { $0.target == target }
    }

    func hovered(_ point: CGPoint, exact: Bool) -> OverviewItem? {
        var element: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &element)
        guard status == .success else { return nil }
        for _ in 0..<(exact ? 1 : 8) {
            guard let hit = element else { return nil }
            if let id = (attribute(hit, "wid") as? NSNumber)?.uint32Value,
                let item = items.first(where: { $0.target.number == id })
            {
                if !exact { return item }
                guard CFEqual(hit, item.element), item.frame.contains(point), !enlarged(on: item.display),
                    item.live.matchesPlacement(item.frame, tolerance: 2.01)
                else { return nil }
                return item
            }
            element = hit.element("AXParent")
        }
        return nil
    }

    func cross(at p: CGPoint, previous: OverviewItem?) -> OverviewItem? {
        cross(at: p, previous: previous) { hovered($0, exact: true) }
    }

    func cross(at p: CGPoint, previous: OverviewItem?, exactHit: (CGPoint) -> OverviewItem?) -> OverviewItem? {
        if let target = exactHit(p) { return target }
        // Only the visible button may extend beyond its thumbnail. Never bridge a gap to another tile.
        guard let previous, previous.containsCross(p),
            !items.contains(where: { $0.frame.contains(p) }),
            let corner = exactHit(CGPoint(x: previous.frame.minX + 8, y: previous.frame.minY + 8)),
            previous.matches(corner)
        else { return nil }
        return corner
    }

    func pointer(_ point: CGPoint, in candidates: [OverviewItem]) -> (index: Int, hit: Bool)? {
        // Do not let a delayed AX hit override the pointer's current tile.
        // Only overlapping thumbnails need the system to resolve their order.
        let position = MissionGeometry.pointer(point, in: candidates.map(\.tile))
        if position?.hit == false, items.contains(where: { $0.frame.contains(point) }),
            let hit = hovered(point, exact: false), hit.frame.contains(point),
            let i = candidates.firstIndex(where: { $0.target == hit.target })
        {
            return (i, true)
        }
        return position
    }
}
