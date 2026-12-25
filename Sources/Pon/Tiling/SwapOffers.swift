import AppKit
import PonLayout

@MainActor
final class SwapOffers {
    struct Reveal: Equatable {
        let covered: CGRect
        let opacity: CGFloat

        init?(zone: CGRect, pointer: CGPoint, source: CGRect) {
            let distance = zone.swapDistance(to: pointer)
            guard distance < 180 else { return nil }
            let canvas = zone.swapCanvas
            let overlap = canvas.intersection(source)
            guard !overlap.isNull else { return nil }
            let t = min(1, (180 - distance) / 120)
            opacity = t * t * (3 - 2 * t)
            // The badge layer uses a bottom-left origin, unlike the drag coordinates.
            covered = CGRect(
                x: overlap.minX - canvas.minX, y: canvas.maxY - overlap.maxY,
                width: overlap.width, height: overlap.height)
        }
    }

    struct Offer: Equatable {
        let count: Int
        let reveals: [WindowTarget: Reveal]
        let hovered: WindowTarget?
        let armed: Bool
        let compact: CGRect?
    }
    var drawn: Offer?
    var swap: WindowSwap?
    private var checks: [Task<Void, Never>]?
    private var checked = Set<WindowTarget>()
    private(set) var ready: [WindowSwap.Invitation] = []

    func cancel() {
        for task in checks ?? [] { task.cancel() }
    }

    func target(at point: CGPoint) -> WindowTarget? {
        guard let item = swap?.destination(at: point), checked.contains(item.target) else { return nil }
        return item.target
    }

    func reveals(at point: CGPoint, source: CGRect) -> [WindowTarget: Reveal] {
        var result: [WindowTarget: Reveal] = [:]
        for box in ready {
            if let reveal = Reveal(zone: box.zone, pointer: point, source: source) {
                result[box.item.target] = reveal
            }
        }
        return result
    }

    func verify(controlled: Bool, helper: WindowTarget?, changed: @escaping ([WindowSwap.Invitation]) -> Void) {
        guard checks == nil, let swap else { return }
        if controlled, let front = swap.helpers[swap.source.target], front != helper { return }
        let pairs = swap.pairs
        let owners = Dictionary(grouping: swap.invitations, by: { $0.item.target.pid })
        checks = owners.values.map { group in
            SwapProbe.run(
                Set(group.map { $0.item.target }),
                probe: {
                    SwapProbe.read($0, pairs: pairs)
                }
            ) { [weak self] replies in
                guard let self else { return }
                let count = ready.count
                for invitation in group where replies[invitation.item.target] != nil {
                    guard let actual = self.swap?.accepted(invitation, replies: replies) else { continue }
                    checked.insert(actual.item.target)
                    ready.append(actual)
                }
                if ready.count > count { changed(group) }
            }
        }
    }
}
