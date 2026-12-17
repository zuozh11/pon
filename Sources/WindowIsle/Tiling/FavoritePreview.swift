import AppKit
import SwiftUI

extension PickerView {
    func drawFavorites(_ model: Island) {
        guard model.shelfCount > 0 else { return }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let detailColor = NSColor(white: 1, alpha: contrast ? 1 : 0.71)
        for (box, match) in zip(model.shelf, favorites) {
            let active = chosen == match.id
            let path = NSBezierPath(roundedRect: box, xRadius: 11, yRadius: 11)
            let bg = active ? tint.withAlphaComponent(0.34) : NSColor.white.withAlphaComponent(0.09)
            bg.setFill()
            path.fill()
            (active ? tint : NSColor.white.withAlphaComponent(0.13)).setStroke()
            path.lineWidth = active ? 1.5 : 1
            path.stroke()

            let icon = CGRect(x: box.minX + 10, y: box.midY - 11, width: 35, height: 22)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: icon, xRadius: 4, yRadius: 4).addClip()
            for (index, slot) in match.layout.slots.enumerated() {
                let unit = slot.unit
                let r = CGRect(
                    x: icon.minX + unit.minX * icon.width, y: icon.minY + unit.minY * icon.height,
                    width: unit.width * icon.width, height: unit.height * icon.height)
                let source = match.source == index
                (source
                    ? (tint.blended(withFraction: 0.24, of: .white) ?? tint)
                    : NSColor.white.withAlphaComponent(active ? 0.8 : 0.67)).setFill()
                NSBezierPath(roundedRect: r.insetBy(dx: 0.55, dy: 0.55), xRadius: 1.8, yRadius: 1.8).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let title = match.layout.name as NSString
            let detail =
                active
                ? (match.windows.count == 1
                    ? L10n.text("app.preview.one", match.windows.count)
                    : L10n.text("app.preview.many", match.windows.count))
                : match.windows.map(\.name).joined(separator: " · ")
            let x = icon.maxX + 10
            let width = box.maxX - x - 8
            title.draw(
                in: CGRect(x: x, y: box.minY + 6, width: width, height: 19),
                withAttributes: [
                    .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                    .paragraphStyle: style,
                ])
            (detail as NSString).draw(
                in: CGRect(x: x, y: box.minY + 25, width: width, height: 16),
                withAttributes: [
                    .foregroundColor: detailColor, .font: NSFont.systemFont(ofSize: 11),
                    .paragraphStyle: style,
                ])
        }
    }
}

/// Uses one click-through panel per preview, regardless of the number of slots.
/// Static until the selected layout changes. No screenshots or repeated AX reads.
@MainActor
final class FavoritePreview {
    private let view = Outline(frame: .zero)
    private lazy var panel = Overlay(view, level: NSWindow.Level.floating.rawValue)

    func show(_ match: SavedLayout.Match?, area: CGRect, options: Preferences) {
        guard let match else { return hide() }
        guard match.id != view.match?.id || view.bounds.size != area.size else { return }
        let frame = flip(area)
        let entering = view.match == nil || panel.frame != frame
        view.match = match
        view.options = options
        panel.setFrame(frame, display: true)
        view.needsDisplay = true
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        if entering && options.motion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.26
            fade.toValue = 1
            fade.duration = 0.12
            fade.timingFunction = .init(name: .easeOut)
            view.layer?.add(fade, forKey: "in")
        }
    }

    func hide() {
        guard view.match != nil else { return }
        view.match = nil
        view.layer?.removeAllAnimations()
        panel.clear()
    }

    private final class Outline: NSView {
        var match: SavedLayout.Match?
        var options = Preferences()
        override var isFlipped: Bool { true }
        override init(frame: CGRect) {
            super.init(frame: frame)
            wantsLayer = true
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            guard let match else { return }
            let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            let partnerColor = NSColor(white: 0.07, alpha: solid ? 1 : 0.82)
            for (index, slot) in match.layout.slots.enumerated() {
                let rect = slot.frame(on: bounds, spacing: options.spacing)
                let primary = match.source == index
                let color = options.tint.color
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5), xRadius: 16, yRadius: 16)
                color.withAlphaComponent(primary ? 0.21 : 0.13).setFill()
                path.fill()
                NSColor(white: 1, alpha: 0.62).setStroke()
                path.lineWidth = 4
                path.stroke()
                color.withAlphaComponent(primary ? 1 : 0.86).setStroke()
                path.lineWidth = primary ? 3 : 2
                path.stroke()
                guard rect.height > 60 && rect.width > 100 else { continue }
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                style.alignment = .center
                let label = match.windows[index].name as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
                    .foregroundColor: primary ? NSColor(options.tint.onFill) : NSColor.white,
                    .paragraphStyle: style,
                ]
                let w = min(rect.width - 30, min(302, label.size(withAttributes: attributes).width + 32))
                let chip = CGRect(x: rect.midX - w / 2, y: rect.minY + 18, width: w, height: 34)
                (primary ? color : partnerColor).setFill()
                NSBezierPath(roundedRect: chip, xRadius: 17, yRadius: 17).fill()
                label.draw(in: chip.insetBy(dx: 12, dy: 7), withAttributes: attributes)
            }
        }
    }
}
