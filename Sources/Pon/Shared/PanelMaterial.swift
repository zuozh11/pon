import AppKit

/// Keep controls as direct children of the panel root. Companion uses that
/// hierarchy to find cards when a thumbnail arrives or a window disappears.
@MainActor
enum PanelMaterial {
    static func previewGlass(radius: CGFloat, opacity: CGFloat) -> NSView? {
        guard #available(macOS 26, *) else { return nil }
        let pane = NSGlassEffectView()
        pane.cornerRadius = radius
        pane.style = .regular
        pane.alphaValue = opacity
        pane.wantsLayer = true
        return pane
    }

    static func background(radius: CGFloat, legacy: NSVisualEffectView.Material) -> NSView {
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            return glass
        }
        let blur = NSVisualEffectView()
        blur.material = legacy
        blur.state = .active
        blur.blendingMode = .behindWindow
        blur.wantsLayer = true
        blur.layer?.cornerRadius = radius
        blur.layer?.masksToBounds = true
        return blur
    }

    static func install(in view: NSView, radius: CGFloat, legacy: NSVisualEffectView.Material = .hudWindow) {
        let plate = background(radius: radius, legacy: legacy)
        plate.frame = view.bounds
        plate.autoresizingMask = [.width, .height]
        view.addSubview(plate, positioned: .below, relativeTo: nil)
    }
}
