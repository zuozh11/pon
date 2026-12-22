import AppKit

// The worker relinquishes the AX handle before the main actor uses it.
// No activation, raise or frame write is allowed on the lookup task.
struct PlacementLookup: @unchecked Sendable {
    let window: Window
    let frame: CGRect

    static func resolve(_ target: WindowTarget, at frame: CGRect) -> PlacementLookup? {
        guard let window = target.resolve(at: frame) else { return nil }
        return PlacementLookup(window: window, frame: frame)
    }

    func isCurrent(_ target: WindowTarget) -> Bool {
        window.pid == target.pid && (!SystemWindow.supportsNumbers || window.identity == target)
            && target.currentFrame == frame
    }

    @MainActor
    static func run<Value: Sendable>(
        attempts: Int = 1, frame: @escaping @Sendable () -> CGRect?,
        followSelection: Bool = false,
        read: @escaping @Sendable (CGRect) async -> Value?,
        completion: @escaping @MainActor @Sendable (Value?) -> Void
    ) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            var initial: CGRect?
            for attempt in 0..<attempts {
                if attempt > 0 {
                    try? await Task.sleep(for: .milliseconds(90))
                }
                guard !Task.isCancelled else { return }
                guard let current = frame() else { continue }
                if !followSelection, let initial, current != initial { break }
                initial = current
                guard !Task.isCancelled, let result = await read(current) else { continue }
                let delivered = await MainActor.run {
                    guard !Task.isCancelled else { return true }
                    if followSelection, frame() != current { return false }
                    completion(result)
                    return true
                }
                if delivered { return }
            }
            await MainActor.run {
                if !Task.isCancelled { completion(nil) }
            }
        }
    }
}
