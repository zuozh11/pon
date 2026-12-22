import Foundation

/// Observations only. Never persist system overrides in the user's gesture preferences.
struct DesktopSettings: Equatable {
    enum Conflict: CaseIterable {
        case edges, top, option, grouping
    }

    // Missing values are unknown, not proof that the switch is off.
    var enabled: [Conflict: Bool] = [:]
    var stageManagerState: Bool?
    var stageManager: Bool { stageManagerState == true }

    private static func windowManager(_ key: String) -> Bool? {
        CFPreferencesCopyAppValue(key as CFString, "com.apple.WindowManager" as CFString) as? Bool
    }

    static var stageManagerEnabled: Bool { windowManager("GloballyEnabled") == true }

    static func read() -> Self {
        var result = Self(stageManagerState: windowManager("GloballyEnabled"))
        if #available(macOS 15, *) {
            result.enabled[.edges] = windowManager("EnableTilingByEdgeDrag")
            result.enabled[.top] = windowManager("EnableTopTilingByEdgeDrag")
            result.enabled[.option] = windowManager("EnableTilingOptionAccelerator")
        }
        result.enabled[.grouping] =
            CFPreferencesCopyAppValue(
                "expose-group-apps" as CFString, "com.apple.dock" as CFString) as? Bool
        return result
    }

    func relevant(to options: Preferences) -> Set<Conflict> {
        Set(
            enabled.keys.filter { issue in
                guard enabled[issue] == true else { return false }
                return switch issue {
                case .edges: options.edge
                case .top, .option: options.edge || options.quickIsland
                case .grouping: options.hasOverview
                }
            })
    }
}
