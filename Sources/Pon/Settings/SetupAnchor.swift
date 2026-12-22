import AppKit
import PonLayout

enum SetupAnchor {
    // Both frames are in AppKit screen coordinates, including on secondary displays.
    static func placement(for panel: CGSize, beside target: CGRect?, within visibleFrame: CGRect) -> CGRect {
        let width = min(panel.width, visibleFrame.width)
        let height = min(panel.height, visibleFrame.height)
        let gap: CGFloat = 12
        func fit(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(
                x: min(max(x, visibleFrame.minX), visibleFrame.maxX - width),
                y: min(max(y, visibleFrame.minY), visibleFrame.maxY - height),
                width: width, height: height)
        }

        guard let target, target.isUsable, visibleFrame.intersects(target) else {
            return fit(visibleFrame.minX + gap, visibleFrame.midY - height / 2)
        }

        // Compress the gap at a screen edge before giving up a side.
        let y = target.midY - height / 2
        let left = fit(target.minX - width - gap, y)
        if left.maxX <= target.minX { return left }
        let right = fit(target.maxX + gap, y)
        if right.minX >= target.maxX { return right }
        let x = target.midX - width / 2
        let above = fit(x, target.maxY + gap)
        if above.minY >= target.maxY { return above }
        let below = fit(x, target.minY - height - gap)
        if below.maxY <= target.minY { return below }

        // Keep unavoidable overlap on the sidebar, away from the switches on the right.
        let moreRoomAbove = visibleFrame.maxY - target.maxY > target.minY - visibleFrame.minY
        return fit(visibleFrame.minX, moreRoomAbove ? visibleFrame.maxY - height : visibleFrame.minY)
    }

    // Align with the first list. On a 740 pt Settings window this puts the
    // entire card over the sidebar and keeps both permission lists uncovered.
    static func guideFrame(for size: CGSize, beside target: CGRect?, within area: CGRect, step: SetupStep) -> CGRect
    {
        if step == .previews, let target, target.width >= 680, target.height >= 470 {
            let card = CGRect(
                x: target.minX - 8, y: target.maxY - target.height * 0.34 - size.height / 2,
                width: size.width, height: size.height
            ).integral
            if area.contains(card) { return card }
        }
        return placement(for: size, beside: target, within: area)
    }

    @MainActor
    static func showsRecordingPane() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication,
            app.bundleIdentifier == "com.apple.systempreferences", AXIsProcessTrusted()
        else { return false }
        let node = SystemWindow.application(app.processIdentifier, timeout: 0.03)
        guard let window = node.element("AXMainWindow"),
            let name = attribute(window, "AXTitle") as? String
        else { return false }
        return name == SetupStep.previews.pane || name == "Screen & System Audio Recording"
            || name == "录屏与系统录音"
    }

    @MainActor
    static func settingsFrame() -> CGRect? {
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            .map(\.processIdentifier)
        guard !pids.isEmpty else { return nil }
        // WindowTarget reads on-screen layer-zero metadata only. Ignore small dialogs
        // and prefer the main window over a sheet in front of it.
        let main = WindowTarget.visible()
            .filter { pids.contains($0.target.pid) && $0.frame.width >= 520 && $0.frame.height >= 360 }
            .map(\.frame)
            .max { $0.width * $0.height < $1.width * $1.height }
        return main.map(flip)
    }
}
