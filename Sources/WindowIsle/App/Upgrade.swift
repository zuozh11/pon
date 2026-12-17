import Foundation

/// The earlier WindowIsle release used EdgeIsland's preferences domain. Bring over
/// only user choices. A held session or a startup decision belongs to the old app.
enum Upgrade {
    static let oldDomain = "local.zuozhi.EdgeIsland"
    static let marker = "Pull.didImportWindowIsle1"

    static func importIfNeeded(into target: UserDefaults = .standard) {
        guard !target.bool(forKey: marker) else { return }
        let previous = target.persistentDomain(forName: oldDomain) ?? [:]
        migrate(previous, into: target)
    }

    static func migrate(_ previous: [String: Any], into target: UserDefaults) {
        guard !target.bool(forKey: marker) else { return }
        if target.object(forKey: Settings.key) == nil {
            // A transition build can share the previous domain. Prefer its newer choices.
            if let recent = previous[Settings.key] as? [String: Any] {
                target.set(recent, forKey: Settings.key)
            } else if var options = previous["WindowIsle.preferences.v1"] as? [String: Any] {
                if options["tint"] as? String == Tint.sea.rawValue { options.removeValue(forKey: "tint") }
                target.set(options, forKey: Settings.key)
            }
        }
        if target.object(forKey: LayoutLibrary.key) == nil,
            let saved = (previous[LayoutLibrary.key] ?? previous["WindowIsle.layouts.v1"]) as? Data
        {
            target.set(saved, forKey: LayoutLibrary.key)
        }
        target.set(true, forKey: marker)
    }
}
