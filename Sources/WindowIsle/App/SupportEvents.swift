import Foundation

/// Only reviewed, payload-free failures enter this buffer. Localize at export so recording a failure
/// in an input callback never loads strings, touches the filesystem or publishes a UI update.
@MainActor
final class SupportEvents {
    enum Event {
        case windowLookupTimeout, listenerTimeout, listenerUnavailable, listenerRestored
        case overviewOpenTimeout, overviewCloseTimeout, focusFailed
        case sizeLimited, tileFailed, groupFailed, groupMoved

        fileprivate var description: String {
            switch self {
            case .windowLookupTimeout: L10n.text("app.support.windowLookupTimeout")
            case .listenerTimeout: L10n.text("app.support.listenerTimeout")
            case .listenerUnavailable: L10n.text("app.support.listenerUnavailable")
            case .listenerRestored: L10n.text("app.support.listenerRestored")
            case .overviewOpenTimeout: L10n.text("app.mission.openTimeout")
            case .overviewCloseTimeout: L10n.text("app.mission.closeTimeout")
            case .focusFailed: L10n.text("app.mission.focusFailed")
            case .sizeLimited: L10n.text("app.tiling.limited")
            case .tileFailed: L10n.text("app.tiling.noFit")
            case .groupFailed: L10n.text("app.tiling.groupNoFit")
            case .groupMoved: L10n.text("app.tiling.moved")
            }
        }
    }

    private var entries: [(time: ContinuousClock.Instant, event: Event)] = []
    private let now: () -> ContinuousClock.Instant
    private var listenerAvailable = true

    init(now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    func record(_ event: Event) {
        let time = now()
        expire(before: time)
        if entries.count == 20 { entries.removeFirst() }
        entries.append((time, event))
    }

    // Do not log a normal launch, a deliberate stop, or repeated retries during the same outage.
    func listenerReady(_ ready: Bool) {
        guard ready != listenerAvailable else { return }
        listenerAvailable = ready
        record(ready ? .listenerRestored : .listenerUnavailable)
    }

    func expire() {
        guard !entries.isEmpty else { return }
        expire(before: now())
    }

    private func expire(before time: ContinuousClock.Instant) {
        while let first = entries.first, first.time.duration(to: time) >= .seconds(600) {
            entries.removeFirst()
        }
    }

    var text: String {
        let time = now()
        expire(before: time)
        return entries.map { entry in
            let seconds = Int(entry.time.duration(to: time).components.seconds)
            return L10n.text("app.support.entry", seconds, entry.event.description)
        }.joined(separator: "\n")
    }
}
