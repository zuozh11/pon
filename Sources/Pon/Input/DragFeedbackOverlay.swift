import AppKit

extension ResizeTarget {
    // A 24-point glyph in the same top-left coordinate system as the grid.
    var directionPath: CGPath {
        let path = CGMutablePath()
        func pair(angle: CGFloat, reach: CGFloat, wing: CGFloat) {
            let transform = CGAffineTransform(translationX: 12, y: 12).rotated(by: angle)
            for side: CGFloat in [-1, 1] {
                let base = side * (reach - wing)
                path.move(to: CGPoint(x: base, y: -wing), transform: transform)
                path.addLine(to: CGPoint(x: side * reach, y: 0), transform: transform)
                path.addLine(to: CGPoint(x: base, y: wing), transform: transform)
            }
        }
        if self == .move {
            pair(angle: 0, reach: 10.2, wing: 3.2)
            pair(angle: .pi / 2, reach: 10.2, wing: 3.2)
        } else {
            pair(angle: atan2(CGFloat(row.rawValue), CGFloat(column.rawValue)), reach: 9.7, wing: 3.7)
        }
        return path
    }

    /// A resizing NSPanel allocates a new Retina backing surface for every size.
    /// Keep a little space on the moving edges. Drawing and hit testing still
    /// use the exact accepted AX frame, including for top and left anchors.
    func feedbackCanvas(for frame: CGRect, keeping prior: CGRect?) -> CGRect {
        guard self != .move else { return frame }
        if let prior, prior.contains(frame) { return prior }
        func capacity(_ length: CGFloat, _ axis: Band, _ old: CGFloat) -> CGFloat {
            guard axis != .middle else { return length }
            if old >= length { return old }
            return ceil((length + 24) / 128) * 128
        }
        return anchored(
            size: CGSize(
                width: capacity(frame.width, column, prior?.width ?? 0),
                height: capacity(frame.height, row, prior?.height ?? 0)), in: frame)
    }
}

private final class FeedbackPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class DragFeedbackOverlay {
    private let panel = makePanel(frame: .zero)
    private let view = ResizeRegionPreviewView(frame: .zero)
    private var canvas: CGRect?
    private lazy var pointerPanel = Self.makePanel(frame: .zero)
    private var hotSpot: CGPoint?

    init() {
        panel.contentView = view
        panel.setAccessibilityElement(false)
    }

    func show(_ target: ResizeTarget, frame: CGRect, options: Preferences) {
        if view.centerFraction != options.centerFraction {
            view.centerFraction = options.centerFraction
            view.needsDisplay = true
        }
        let next = target.feedbackCanvas(for: frame, keeping: canvas)
        if view.target != target { view.target = target }
        view.windowRegion = frame.offsetBy(dx: -next.minX, dy: -next.minY)
        if canvas != next {
            canvas = next
            panel.setFrame(flip(next), display: false)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        canvas = nil
        if panel.isVisible { panel.orderOut(nil) }
    }

    // WindowServer can show the native resize handle's location between two
    // physical samples. Show the pointer at the untouched input position instead.
    func beginPointer(at point: CGPoint) {
        let cursor = NSCursor.currentSystem ?? .arrow
        let image = cursor.image
        let defaults = UserDefaults.standard.persistentDomain(forName: "com.apple.universalaccess")
        let scale = max(1, (defaults?["mouseDriverCursorSize"] as? NSNumber)?.doubleValue ?? 1)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let view = NSImageView(frame: CGRect(origin: .zero, size: size))
        view.image = image
        view.imageScaling = .scaleProportionallyUpOrDown
        pointerPanel.contentView = view
        pointerPanel.setContentSize(size)
        pointerPanel.level = .popUpMenu
        pointerPanel.setAccessibilityElement(false)
        setBackgroundCursor(true)
        guard CGDisplayHideCursor(CGMainDisplayID()) == .success else {
            setBackgroundCursor(false)
            return
        }
        hotSpot = CGPoint(x: cursor.hotSpot.x * scale, y: cursor.hotSpot.y * scale)
        movePointer(to: point)
        pointerPanel.orderFrontRegardless()
    }

    func movePointer(to point: CGPoint) {
        guard let hotSpot else { return }
        let origin = CGPoint(x: point.x - hotSpot.x, y: point.y - hotSpot.y)
        pointerPanel.setFrameOrigin(flip(CGRect(origin: origin, size: pointerPanel.frame.size)).origin)
    }

    func endPointer() {
        guard hotSpot != nil else { return }
        hotSpot = nil
        _ = CGDisplayShowCursor(CGMainDisplayID())
        pointerPanel.orderOut(nil)
        setBackgroundCursor(false)
    }

    private static func makePanel(frame: NSRect) -> NSPanel {
        let panel = FeedbackPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary,
        ]
        return panel
    }
}

final class ResizeRegionPreviewView: NSView {
    var windowRegion: CGRect? { didSet { if windowRegion != oldValue { needsDisplay = true } } }
    var centerFraction: CGFloat = 0.25
    var target: ResizeTarget = .move {
        didSet {
            if target != oldValue { needsDisplay = true }
        }
    }

    // No screen-sized bitmap needs repainting during a resize. The fixed
    // layer tree only receives new coordinates and the occasional color change.
    private let grid = CALayer()
    private let column = CALayer()
    private let row = CALayer()
    private let fill = CALayer()
    private let outline = CALayer()
    private let direction = CAShapeLayer()
    private let halo = CAShapeLayer()
    private var drawnTarget: ResizeTarget?
    private let dark = (0..<4).map { _ in CALayer() }
    private let light = (0..<4).map { _ in CALayer() }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.addSublayer(grid)
        grid.cornerRadius = 18
        grid.cornerCurve = .continuous
        outline.cornerRadius = 10
        outline.cornerCurve = .continuous
        fill.cornerCurve = .continuous
        fill.borderColor = NSColor.white.withAlphaComponent(0.8).cgColor
        fill.borderWidth = 1
        grid.masksToBounds = true
        grid.borderWidth = 1
        outline.borderWidth = 2
        for stroke in [halo, direction] {
            stroke.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
            stroke.fillColor = nil
            stroke.lineJoin = .round
            stroke.lineCap = .round
            outline.addSublayer(stroke)
        }
        halo.strokeColor = NSColor.white.withAlphaComponent(0.88).cgColor
        halo.lineWidth = 4
        direction.strokeColor = NSColor.ponYellow.cgColor
        direction.lineWidth = 2.1
        for bar in dark { bar.backgroundColor = NSColor.black.withAlphaComponent(0.14).cgColor }
        for bar in light { bar.backgroundColor = NSColor.white.withAlphaComponent(0.67).cgColor }
        for part in [column, row, fill] + dark + light + [outline] { grid.addSublayer(part) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let region = windowRegion ?? bounds
        grid.frame = region
        let area = CGRect(origin: .zero, size: region.size)
        let center = ResizeTarget.move.region(in: area, center: centerFraction)
        column.frame = CGRect(x: center.minX, y: 0, width: center.width, height: area.height)
        row.frame = CGRect(x: 0, y: center.minY, width: area.width, height: center.height)
        let zone = target.region(in: area, center: centerFraction)
        let inset = min(4, min(zone.width, zone.height) / 8)
        outline.frame = zone.insetBy(dx: inset, dy: inset)
        if drawnTarget != target {
            direction.path = target.directionPath
            halo.path = direction.path
            drawnTarget = target
        }
        let scale = min(1, min(zone.width, zone.height) / 40)
        for stroke in [halo, direction] {
            stroke.position = CGPoint(x: outline.bounds.midX, y: outline.bounds.midY)
            stroke.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        }
        fill.cornerRadius = outline.cornerRadius - inset
        fill.frame = zone.insetBy(dx: 2 * inset, dy: 2 * inset)

        grid.borderColor = NSColor.white.withAlphaComponent(0.64).cgColor
        let wash = NSColor.white.withAlphaComponent(0.045).cgColor
        row.backgroundColor = wash
        column.backgroundColor = wash
        fill.backgroundColor = NSColor.ponYellow.withAlphaComponent(0.12).cgColor
        outline.borderColor = NSColor.ponYellow.withAlphaComponent(0.95).cgColor
        for (lines, width) in [(dark, CGFloat(1.8)), (light, CGFloat(0.9))] {
            for i in 0...1 {
                let x = (i == 0 ? center.minX : center.maxX) - width / 2
                let y = (i == 0 ? center.minY : center.maxY) - width / 2
                lines[i].frame = CGRect(x: x, y: 0, width: width, height: area.height)
                lines[i + 2].frame = CGRect(x: 0, y: y, width: area.width, height: width)
            }
        }
    }

    #if DEBUG || PON_LAB
        func renderExample(in context: CGContext) {
            updateLayer()
            grid.render(in: context)
        }
    #endif
}
