import Cocoa
import PonLayout

extension WindowTarget {
    // A non-resizable helper can cover a standard window pixel for pixel.
    // Only trust the AX hit directly beneath it in the mouse-down snapshot.
    func pressSnapshot(
        _ hit: WindowTarget, at point: CGPoint, in surfaces: [WindowSwap.Surface],
        verifyOverlay: () -> Bool
    ) -> [WindowSwap.Surface]? {
        guard let receiver = WindowStack.receiver(hit.number, at: point, in: surfaces),
            receiver.front == self, receiver.target == hit
        else { return nil }
        guard receiver.pair != nil else { return surfaces }
        guard verifyOverlay() else { return nil }
        return surfaces.filter { $0.target != self }
    }

    var fixedHelper: AXUIElement? {
        var writable: DarwinBoolean = false
        guard let helper = axElement(),
            attribute(helper, kAXSubroleAttribute) as? String == kAXUnknownSubrole,
            AXUIElementIsAttributeSettable(helper, kAXSizeAttribute as CFString, &writable) == .success,
            !writable.boolValue
        else { return nil }
        return helper
    }

    func isOverlay(above window: Window) -> Bool {
        guard let element = window.element else { return false }
        return fixedHelper != nil && attribute(element, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
    }

    // Some apps (including WeChat) expose resizable AX windows but do not
    // implement AXUIElementCopyElementAtPosition, even over their title bars.
    func resolve(at frame: CGRect) -> Window? {
        if pid == SettingsAccess.pid {
            guard let local = Window(settings: self), local.frame?.matchesPlacement(frame, tolerance: 2) == true
            else { return nil }
            return local
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let windows = attribute(app, "AXWindows") as? [AXUIElement] else { return nil }
        if SystemWindow.supportsNumbers {
            guard let candidate = windows.first(where: { SystemWindow.number(of: $0) == number }),
                let exact = Window(element: candidate), exact.frame?.matchesPlacement(frame, tolerance: 2) == true
            else { return nil }
            return exact
        }
        let matches = windows.compactMap { Window(element: $0) }.filter {
            guard let f = $0.frame else { return false }
            return f.matchesPlacement(frame, tolerance: 2)
        }
        return matches.count == 1 ? matches.first : nil
    }
}

// Freeze the stacking order before the dragged window covers its destination.
// During a drag only hit-test the snapshot. Recheck the live target on release.
@MainActor
struct WindowSwap {
    typealias Surface = WindowStack.Surface
    typealias Stack = (windows: [Surface], floating: [CGRect], clipped: [WindowTarget: CGRect])

    static func stack(at point: CGPoint? = nil) -> Stack {
        var layers: [WindowTarget.Floating] = []
        let windows = WindowTarget.stack(including: SettingsWindow.visibleTarget) { layers.append($0) }
        var clipped: [WindowTarget: CGRect] = [:]
        if NSScreen.screensHaveSeparateSpaces, NSScreen.screens.count > 1 {
            let screens = NSScreen.screens.map {
                FocusStack.Screen(flip($0.frame), top: flip($0.visibleFrame).minY, id: $0.displayID)
            }
            // Invisible tails on the next Space cannot occlude a window.
            // Keep the full frames for identity, exchange and undo.
            for item in windows where !screens.contains(where: { $0.bounds.contains(item.frame) }) {
                clipped[item.target] = FocusStack.Screen.visible(item.frame, separate: screens) {
                    FocusDisplay.owner(of: item.target.number)
                }
            }
        }
        let covers = WindowStack.blockingFrames(
            layers, windows: windows, clipped: clipped, point: point, forSwap: true
        )
        return (windows, covers, clipped)
    }

    struct Invitation {
        let item: Surface
        let zone: CGRect
        let area: CGRect
    }

    let source: Surface
    private(set) var invitations: [Invitation]
    private(set) var pairs: [WindowTarget: FixedHelpers.Pair] = [:]
    var behind: [WindowTarget: WindowTarget] { pairs.mapValues(\.back) }
    private(set) var helpers: [WindowTarget: WindowTarget] = [:]

    nonisolated static func neighbor(of front: WindowTarget, in windows: [Surface]) -> WindowTarget? {
        FixedHelpers.Pair.candidate(front, in: windows)?.back
    }
    private let sourceArea: CGRect
    private let press: CGPoint
    private var initialHit: WindowTarget?
    private var leftPress = false
    private(set) var covered = Set<WindowTarget>()

    init?(_ window: Window, frame: CGRect, down: CGPoint, atPress: Stack, options: Preferences) {
        guard let screen = NSScreen.at(down), let target = window.target,
            let front = atPress.windows.first(where: { (atPress.clipped[$0.target] ?? $0.frame).contains(down) }),
            front.frame.matchesPlacement(frame, tolerance: 2),
            front.target == target
                || (Self.neighbor(of: front.target, in: atPress.windows) == target
                    && (atPress.clipped[target] ?? front.frame).contains(down))
        else { return nil }
        let others = NSScreen.screens.filter { $0.displayID != screen.displayID }.map { flip($0.visibleFrame) }
        let helper = front.target != target ? front.target : nil
        self.init(
            source: (target, frame), down: down, area: flip(screen.visibleFrame),
            windows: atPress.windows, otherAreas: others, floating: atPress.floating,
            clipped: atPress.clipped, sourceHelper: helper,
            excluded: { $0 != SettingsAccess.pid && options.excludes($0) })
    }

    init(
        source: Surface, down: CGPoint, area: CGRect, windows: [Surface], otherAreas: [CGRect] = [],
        floating: [CGRect] = [], clipped: [WindowTarget: CGRect] = [:], sourceHelper: WindowTarget? = nil,
        excluded: (pid_t) -> Bool = { _ in false }
    ) {
        self.source = source
        sourceArea = area
        press = down
        guard area.intersects(source.frame), !source.frame.swapZone.isNull else {
            invitations = []
            return
        }
        let areas = [area] + otherAreas
        var covers = floating
        var offers: [Invitation] = []
        var sourceInFront = false
        let origin = clipped[source.target] ?? source.frame
        if let sourceHelper, let pair = FixedHelpers.Pair.candidate(sourceHelper, in: windows),
            pair.back == source.target, !pair.controls.contains(where: { $0.frame.contains(down) })
        {
            pairs[sourceHelper] = pair
            helpers[source.target] = sourceHelper
        }
        for (index, item) in windows.enumerated() {
            if item.target == helpers[source.target] { continue }
            if item.target == source.target {
                sourceInFront = true
                continue
            }
            // Excluded apps and non-resizable helpers still block lower windows.
            defer { covers.append(clipped[item.target] ?? item.frame) }
            let visible = clipped[item.target] ?? item.frame
            guard let work = areas.max(by: { visible.overlap($0) < visible.overlap($1) }) else { continue }
            let exposed = visible.intersection(work)
            let zone = exposed.contains(item.frame.swapZone) ? item.frame.swapZone : exposed.swapZone
            guard !zone.isNull, !covers.contains(where: { zone.swapIntersects($0) }),
                item.target.canParticipate, !excluded(item.target.pid)
            else { continue }
            if sourceInFront, zone.swapIntersects(origin) { covered.insert(item.target) }
            if let pair = FixedHelpers.Pair.candidate(in: windows, at: index),
                pair.back != source.target, pair.back != helpers[source.target],
                (clipped[pair.back] ?? pair.frame).contains(zone),
                !pair.controls.contains(where: { zone.swapIntersects($0.frame) })
            {
                pairs[item.target] = pair
            }
            offers.append(Invitation(item: item, zone: zone, area: work))
        }
        invitations = offers
        initialHit = offers.first { $0.zone.swapContains(down) }?.item.target
    }

    // A positive fallback reply is emitted only after AX verified both
    // roles. Preserve the original badge, cover latch and press guard.
    mutating func accepted(_ box: Invitation, replies: [WindowTarget: Bool]) -> Invitation? {
        let front = box.item.target
        if replies[front] == true { return box }
        guard replies[front] == false, let back = pairs[front]?.back, replies[back] == true,
            let i = invitations.firstIndex(where: { $0.item.target == front })
        else { return nil }
        let actual = Invitation(item: (back, box.item.frame), zone: box.zone, area: box.area)
        invitations[i] = actual
        helpers[back] = front
        if covered.remove(front) != nil { covered.insert(back) }
        if initialHit == front { initialHit = back }
        return actual
    }

    // Exposure is latched independently. Returning over a revealed target
    // is precisely how the user drops there. Other blockers remain frozen.
    mutating func reveal(afterMovingSourceTo frame: CGRect) -> [Invitation] {
        guard frame.isUsable else { return [] }
        return invitations.filter { !$0.zone.swapIntersects(frame) && covered.remove($0.item.target) != nil }
    }

    // Starting over a hidden destination requires leaving and re-entering
    // the badge. A nudge past a nearby boundary is not a swap either.
    mutating func destination(at point: CGPoint) -> Surface? {
        if !leftPress { leftPress = hypot(point.x - press.x, point.y - press.y) >= 12 }
        let hit = invitations.first { $0.zone.swapContains(point) }
        if initialHit != nil {
            guard hit?.item.target != initialHit else { return nil }
            initialHit = nil
        }
        guard leftPress, let hit, !covered.contains(hit.item.target) else { return nil }
        return hit.item
    }

    func stillFits(_ hit: Surface, in areas: [CGRect]) -> Bool {
        guard let invitation = invitations.first(where: { $0.item.target == hit.target }) else { return false }
        // A Dock or menu-bar change can alter the work area mid-drag.
        return hit.frame == invitation.item.frame
            && areas.contains { $0.contains(sourceArea.center) }
            && areas.contains { $0.contains(invitation.area.center) }
    }

    // The drag already hit an armed invitation. Only validate its two
    // windows; a new overlay cannot change the user's selection.
    func liveSource(for hit: Surface) -> CGRect? {
        guard stillFits(hit, in: NSScreen.screens.map({ flip($0.frame) })) else { return nil }
        // A batch of IDs does not prove z-order. Only a helper pair needs it.
        if helpers[source.target] != nil || helpers[hit.target] != nil {
            return releasedSource(for: hit, in: WindowTarget.visible(including: SettingsWindow.visibleTarget))
        }
        let frames = WindowStack.visibleFrames([source.target, hit.target], local: SettingsAccess.current)
        return frames[hit.target] == hit.frame ? frames[source.target] : nil
    }

    func releasedSource(for hit: Surface, in windows: [Surface]) -> CGRect? {
        guard let released = windows.first(where: { $0.target == source.target })?.frame,
            windows.contains(where: { $0.target == hit.target && $0.frame == hit.frame })
        else { return nil }
        for (target, frame) in [(source.target, released), hit] {
            guard let front = helpers[target] else { continue }
            guard let pair = pairs[front], pair.back == target,
                pair.selectedLayers(in: windows)?.frame == frame
            else { return nil }
        }
        return released
    }
}

extension CGRect {
    fileprivate func overlap(_ area: CGRect) -> CGFloat {
        let part = intersection(area)
        return part.isNull ? 0 : part.width * part.height
    }
}

// Only test capabilities here. Geometry comes from the press snapshot,
// then both live frames and identities are verified again on release.
enum SwapProbe {
    static func read(_ targets: Set<WindowTarget>) -> [WindowTarget: Bool] {
        guard let pid = targets.first?.pid else { return [:] }
        if pid == SettingsAccess.pid {
            return Dictionary(uniqueKeysWithValues: targets.map { ($0, $0.isSettings) })
        }
        guard SystemWindow.supportsNumbers else { return [:] }
        let app = SystemWindow.application(pid)
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return [:] }
        var results: [WindowTarget: Bool] = [:]
        for window in windows {
            if Task.isCancelled || results.count == targets.count { break }
            AXUIElementSetMessagingTimeout(window, 0.05)
            guard let target = WindowTarget(window), targets.contains(target) else { continue }
            results[target] = Window.supportsPlacement(window)
        }
        return results
    }

    static func read(_ targets: Set<WindowTarget>, pairs: [WindowTarget: FixedHelpers.Pair]) -> [WindowTarget: Bool]
    {
        var answers = read(targets)
        for front in targets where answers[front] != true {
            guard let pair = pairs[front], !Task.isCancelled, pair.verify() else { continue }
            answers[front] = false
            answers[pair.back] = true
        }
        return answers
    }

    // One enumeration per owner. A slow owner never delays another. Retry
    // only unanswered IDs, without polling or withholding successful siblings.
    static func run(
        _ targets: Set<WindowTarget>,
        probe: @escaping @Sendable (Set<WindowTarget>) -> [WindowTarget: Bool] = read,
        deliver: @escaping @MainActor @Sendable ([WindowTarget: Bool]) -> Void
    ) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            var missing = targets
            for pass in 0...1 {
                if pass == 1 { try? await Task.sleep(for: .milliseconds(45)) }
                guard !Task.isCancelled else { return }
                var replies = probe(missing)
                missing.subtract(replies.keys)
                if pass == 1 {
                    for target in missing { replies[target] = false }
                }
                if !replies.isEmpty {
                    await MainActor.run {
                        if !Task.isCancelled { deliver(replies) }
                    }
                }
                if missing.isEmpty { return }
            }
        }
    }
}
