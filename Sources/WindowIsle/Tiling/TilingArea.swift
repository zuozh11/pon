import AppKit

extension Preferences {
    /// AX coordinates. Keep physical edges for gesture detection and ordinary window movement.
    func tilingArea(on screen: NSScreen) -> CGRect {
        let visible = flip(screen.visibleFrame)
        guard avoidStageManager else { return visible }
        let manager = "com.apple.WindowManager" as CFString
        guard DesktopSettings.stageManagerEnabled,
              CFPreferencesCopyAppValue("AutoHide" as CFString, manager) as? Bool != true
        else { return visible }
        let dock = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String
        return Self.reservingStageStrip(in: visible, display: flip(screen.frame), onRight: dock == "left")
    }

    static func reservingStageStrip(in visible: CGRect, display: CGRect, onRight: Bool) -> CGRect {
        // The thumbnails collapse as windows approach. Use a stable estimate from
        // the physical edge, counting any space already excluded by visibleFrame.
        let width = min(190, max(150, (display.width * 0.11).rounded()), floor(display.width / 4))
        let usable = display.divided(atDistance: width, from: onRight ? .maxXEdge : .minXEdge).remainder
        let area = visible.intersection(usable)
        return area.isEmpty ? visible : area
    }
}
