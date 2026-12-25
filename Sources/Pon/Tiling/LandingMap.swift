import AppKit

/// A small glass replica of the screen. Both inputs are in top-left coordinates.
final class LandingMap: NSView {
    private let tile = CALayer()
    private let screen = CGRect(x: 14, y: 12, width: 48, height: 30)
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 76, height: 54))
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        PanelMaterial.install(in: self, radius: 19)
        let outline = NSView(frame: screen)
        outline.wantsLayer = true
        outline.layer?.cornerRadius = 6
        outline.layer?.borderWidth = 1.5
        outline.layer?.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        outline.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
        addSubview(outline)
        let ink = NSView(frame: bounds)
        ink.wantsLayer = true
        ink.layer?.addSublayer(tile)
        tile.cornerRadius = 3.5
        tile.backgroundColor = NSColor.ponYellow.cgColor
        addSubview(ink)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ target: CGRect, in area: CGRect) {
        guard area.width > 0, area.height > 0 else { return }
        let box = screen.insetBy(dx: 3, dy: 3)
        let sx = box.width / area.width
        let sy = box.height / area.height
        // The tile's parent is unflipped.
        let region = CGRect(
            x: box.minX + (target.minX - area.minX) * sx,
            y: box.minY + (area.maxY - target.maxY) * sy,
            width: target.width * sx, height: target.height * sy
        ).intersection(box)
        tile.frame = region.isNull ? .zero : region
    }
}
