import Foundation

/// The earlier WindowIsle release used EdgeIsland's preferences domain. Bring over
/// only user choices. A held session or a startup decision belongs to the old app.
enum Upgrade {
    // Keep the previous format opaque and intact for returning to an older release.
    static let legacyLayoutKey = "Pull.layouts.v1"
    static let oldDomain = "local.zuozhi.EdgeIsland"
    static let marker = "Pull.didImportWindowIsle1"

    /// Returns true only for a first launch without current or legacy settings.
    static func importIfNeeded(into target: UserDefaults = .standard) -> Bool {
        guard !target.bool(forKey: marker) else { return false }
        let previous = target.persistentDomain(forName: oldDomain) ?? [:]
        return migrate(previous, into: target)
    }

    @discardableResult
    static func migrate(_ previous: [String: Any], into target: UserDefaults) -> Bool {
        guard !target.bool(forKey: marker) else { return false }
        if target.object(forKey: Settings.key) == nil {
            // A transition build can share the previous domain. Prefer its newer choices.
            if let recent = previous[Settings.key] as? [String: Any] {
                target.set(recent, forKey: Settings.key)
            } else if var options = previous["WindowIsle.preferences.v1"] as? [String: Any] {
                if options["tint"] as? String == Tint.sea.rawValue { options.removeValue(forKey: "tint") }
                target.set(options, forKey: Settings.key)
            }
        }
        if target.object(forKey: legacyLayoutKey) == nil,
            let saved = (previous[legacyLayoutKey] ?? previous["WindowIsle.layouts.v1"]) as? Data
        {
            target.set(saved, forKey: legacyLayoutKey)
        }
        target.set(true, forKey: marker)
        guard target.object(forKey: Settings.key) == nil,
              target.object(forKey: legacyLayoutKey) == nil,
              target.object(forKey: SetupController.welcomed) == nil,
              previous["WindowIsle.welcome"] == nil
        else { return false }

        // Keep Sparkle’s plist fallback unchanged for upgrades with no explicit choice.
        if target.object(forKey: "SUAutomaticallyUpdate") == nil {
            target.set(true, forKey: "SUAutomaticallyUpdate")
        }
        return true
    }
}
