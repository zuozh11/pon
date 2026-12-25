import AppKit
import PonLayout

@MainActor
final class SwapOffers {
    struct Offer: Equatable {
        let count: Int
        let raised: WindowTarget?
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

    // Keep the current badge through the outer band, but never obscure a direct hit.
    func raised(at point: CGPoint) -> WindowTarget? {
        var nearest: WindowTarget?
        var best = CGFloat.infinity
        var retained: WindowTarget?
        for box in ready {
            let target = box.item.target
            if box.zone.swapContains(point) { return target }
            let distance = box.zone.swapDistance(to: point)
            if target == drawn?.raised, distance <= 90 { retained = target }
            if distance <= 60, distance < best {
                nearest = target
                best = distance
            }
        }
        return retained ?? nearest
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
