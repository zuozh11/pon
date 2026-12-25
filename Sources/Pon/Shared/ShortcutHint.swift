import AppKit

/// The hint stays legible over both bright and dark material, and never
/// competes with the preview cards for keyboard focus.
final class ShortcutHint: NSView {
    convenience init(several: Bool, dark: Bool) {
        var parts = [("Tab", L10n.text("app.choice.window"))]
        if several { parts.append(("↑ ↓", L10n.text("app.choice.slot"))) }
        parts += [("↩", L10n.text("app.choice.place")), ("esc", L10n.text("app.choice.end"))]
        self.init(parts: parts, dark: dark)
    }

    convenience init(external: Bool, dark: Bool) {
        let confirm = external ? "↩" : L10n.text("gestures.key.releaseCommand")
        self.init(
            parts: [
                ("Tab", L10n.text("app.choice.window")),
                ("⇧ Tab", L10n.text("app.mission.previous")),
                (confirm, L10n.text("app.mission.switch")),
                ("esc", L10n.text("app.mission.cancel")),
            ], dark: dark, floating: true)
    }

    private init(parts: [(String, String)], dark: Bool, floating: Bool = false) {
        super.init(frame: .zero)
        wantsLayer = true
        // In the companion panel the parent already owns the glass.
        if floating {
            appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            PanelMaterial.install(in: self, radius: 14, legacy: dark ? .hudWindow : .popover)
        }
        var x: CGFloat = 10
        let ink = NSColor(white: dark ? 0.96 : 0.12, alpha: 1)
        for (key, action) in parts {
            let cap = NSTextField(labelWithString: key)
            cap.font = .systemFont(ofSize: key == "↩" ? 13 : 11.5, weight: .semibold)
            cap.textColor = key == "Tab" ? .black : ink
            cap.alignment = .center
            cap.sizeToFit()
            let width = max(22, ceil(cap.frame.width) + 6)
            let plate = NSView(frame: .init(x: x, y: 5, width: width, height: 18))
            plate.wantsLayer = true
            plate.layer?.cornerRadius = 6
            plate.layer?.backgroundColor =
                key == "Tab"
                ? NSColor.ponYellow.cgColor : NSColor(white: dark ? 1 : 0, alpha: dark ? 0.16 : 0.08).cgColor
            plate.layer?.borderColor = NSColor(white: dark ? 1 : 0, alpha: 0.16).cgColor
            plate.layer?.borderWidth = 0.5
            cap.frame = CGRect(x: 0, y: floor((18 - cap.frame.height) / 2), width: width, height: cap.frame.height)
            plate.addSubview(cap)
            addSubview(plate)
            x += width + 5
            let label = NSTextField(labelWithString: action)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = ink
            label.sizeToFit()
            label.setFrameOrigin(.init(x: x, y: floor((28 - label.frame.height) / 2)))
            addSubview(label)
            x += ceil(label.frame.width) + 11
        }
        setFrameSize(.init(width: x - 1, height: 28))
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var allowsVibrancy: Bool { false }
}
