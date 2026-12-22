import AppKit
import PonLayout

/// Candidates belong to one press. A verified but covered window becomes
/// available only once the moving source has exposed its whole badge.
@MainActor
final class SwapOffers {
    struct Offer: Equatable {
        let count: Int
        let hovered: WindowTarget?
        let armed: Bool
        let compact: CGRect?
    }
    var drawn: Offer?
    var swap: WindowSwap?
    private var checks: [Task<Void, Never>]?
    private var checked = Set<WindowTarget>()
    private(set) var ready: [WindowSwap.Invitation] = []
    var exposure: Task<Void, Never>?

    func cancel() {
        for task in checks ?? [] { task.cancel() }
        exposure?.cancel()
    }

    func target(at point: CGPoint) -> WindowTarget? {
        guard let item = swap?.destination(at: point), checked.contains(item.target) else { return nil }
        return item.target
    }

    func reveal(afterMovingSourceTo frame: CGRect) -> Bool {
        guard let revealed = swap?.reveal(afterMovingSourceTo: frame), !revealed.isEmpty else { return false }
        ready += revealed.filter { checked.contains($0.item.target) }
        return true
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
                    if self.swap?.covered.contains(actual.item.target) == false { ready.append(actual) }
                }
                if ready.count > count { changed(group) }
            }
        }
    }
}
