import AppKit

/// System Settings, Finder and Pull are separate processes. Keep the boundary
/// small so the same guide can be exercised without changing anyone's grants.
@MainActor
struct SetupDesktop {
    enum Front { case settings, finder, pull, other }

    var front: @MainActor () -> Front
    var settingsFrame: @MainActor () -> CGRect?
    var open: @MainActor (URL) -> Bool
    var reveal: @MainActor () -> Void
    var interactive: Bool

    static let live = SetupDesktop(
        front: {
            let app = NSWorkspace.shared.frontmostApplication
            if app?.processIdentifier == getpid() { return .pull }
            switch app?.bundleIdentifier {
            case "com.apple.systempreferences": return .settings
            case "com.apple.finder": return .finder
            default: return .other
            }
        },
        settingsFrame: SetupAnchor.settingsFrame,
        open: { NSWorkspace.shared.open($0) },
        reveal: { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) },
        interactive: true)
}
