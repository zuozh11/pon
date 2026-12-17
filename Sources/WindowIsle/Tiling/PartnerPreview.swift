import AppKit
@preconcurrency import ScreenCaptureKit

extension Tile {
    var partner: Tile? {
        switch self {
        case .left: .right
        case .right: .left
        case .top: .bottom
        case .bottom: .top
        case .leading: .last
        case .trailing: .first
        case .first: .trailing
        case .last: .leading
        default: nil
        }
    }
}

struct PartnerCycle {
    private(set) var items: [WindowTarget] = []
    private(set) var current: WindowTarget?

    mutating func step(visible: [WindowTarget], recents: [WindowTarget], reverse: Bool) -> WindowTarget? {
        let available = Set(visible)
        var seen = Set<WindowTarget>()
        items = (items + recents + visible).filter { available.contains($0) && seen.insert($0).inserted }
        guard !items.isEmpty else {
            current = nil
            return nil
        }
        if let current, let i = items.firstIndex(of: current) {
            self.current = items[(i + (reverse ? -1 : 1) + items.count) % items.count]
        } else {
            current = reverse ? items.last : items.first
        }
        return current
    }
}

/// The preview is a click-through panel. It never activates the candidate,
/// changes its size or records it as focused until the button is released.
@MainActor
final class PartnerPreview {
    private let background = LandingSurface(frame: .zero)
    private let card = NSView()
    private let title = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let image = NSImageView()
    private lazy var panel = Overlay(background, level: NSWindow.Level.floating.rawValue + 1)
    private var capture: Task<Void, Never>?
    private var generation = 0
    private(set) var selected: WindowTarget?

    init() {
        image.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        hint.font = .systemFont(ofSize: 13, weight: .medium)
        for field in [title, hint] {
            field.alignment = .center
            field.lineBreakMode = .byTruncatingTail
        }
        card.wantsLayer = true
        card.layer?.cornerRadius = 22
        card.layer?.cornerCurve = .continuous
        card.layer?.borderWidth = 0.8
        card.layer?.borderColor = NSColor(white: 1, alpha: 0.17).cgColor
        title.textColor = .white
        image.wantsLayer = true
        image.layer?.masksToBounds = true
        image.layer?.cornerRadius = 10
        background.addSubview(card)
        for view in [image, title, hint] { card.addSubview(view) }
    }

    private func layout(in rect: CGRect, withPreview: Bool) -> CGRect {
        let available = max(1, rect.width - 16)
        if rect.height < 100 || (rect.height < 144 && available >= 244) {
            let width = min(available, 320)
            let height = max(1, min(80, rect.height - 8))
            let side = max(1, min(52, height - 12, width / 4))
            let textWidth = max(1, width - side - 24)
            card.frame = CGRect(
                x: ((rect.width - width) / 2).rounded(), y: ((rect.height - height) / 2).rounded(),
                width: width, height: height)
            image.frame = CGRect(x: 10, y: (height - side) / 2, width: side, height: side)
            title.frame = CGRect(x: side + 16, y: height / 2 - 2, width: textWidth, height: 25)
            hint.frame = CGRect(x: side + 16, y: height / 2 - 22, width: textWidth, height: 19)
            return image.frame
        }

        // Reserve the same centered viewport for every candidate, including failed captures.
        let compact = rect.height < 144
        let padding: CGFloat = compact ? 68 : 98
        let width = max(1, available - 36)
        let height = rect.height - padding - 16
        let icon = min(width, height, 99)
        let previewHeight = min(240, rect.height * 0.4, width, height).rounded()
        let h = withPreview ? max(icon, previewHeight) : icon
        let w = withPreview ? min(width, (h * 1.6).rounded()) : icon
        let cardWidth = min(available, max(w + 36, 264))
        card.frame = CGRect(
            x: ((rect.width - cardWidth) / 2).rounded(), y: ((rect.height - h - padding) / 2).rounded(),
            width: cardWidth, height: h + padding)
        let viewport = CGRect(x: (cardWidth - w) / 2, y: compact ? 58 : 80, width: w, height: h)
        image.frame = CGRect(x: viewport.midX - icon / 2, y: viewport.midY - icon / 2, width: icon, height: icon)
        let textWidth = max(1, cardWidth - 20)
        title.frame = .init(x: 10, y: compact ? 27 : 41, width: textWidth, height: 25)
        hint.frame = .init(x: 10, y: compact ? 6 : 17, width: textWidth, height: 19)
        return viewport
    }

    private func updateHint(canCycle: Bool) {
        hint.stringValue = canCycle ? L10n.text("app.partner.cycle") : L10n.text("app.partner.drop")
        if canCycle && hint.intrinsicContentSize.width > hint.bounds.width {
            hint.stringValue = L10n.text("app.partner.drop")
        }
        hint.isHidden = hint.intrinsicContentSize.width > hint.bounds.width
    }

    private func showPreview(_ picture: NSImage, in viewport: CGRect) {
        // Clip the bitmap corners, not the empty margins around a letterboxed image.
        let scale = min(viewport.width / picture.size.width, viewport.height / picture.size.height)
        let width = max(1, (picture.size.width * scale).rounded())
        let height = max(1, (picture.size.height * scale).rounded())
        image.frame = CGRect(
            x: viewport.midX - width / 2, y: viewport.midY - height / 2, width: width, height: height)
        image.image = picture
    }

    func hide() {
        guard selected != nil else { return }
        generation &+= 1
        selected = nil
        capture?.cancel()
        capture = nil
        title.stringValue = ""
        image.image = nil
        panel.clear()
    }

    func show(_ target: WindowTarget, in rect: CGRect, cycle: PartnerCycle, options: Preferences) {
        guard let app = target.owner else { return hide() }
        if selected == nil {
            let workspace = NSWorkspace.shared
            let solid = workspace.accessibilityDisplayShouldReduceTransparency
            let contrast = workspace.accessibilityDisplayShouldIncreaseContrast
            card.layer?.backgroundColor = NSColor(white: 0.05, alpha: solid ? 1 : 0.82).cgColor
            hint.textColor = NSColor(white: 1, alpha: contrast ? 1 : 0.78)
        }
        let oldIndex = selected.flatMap { cycle.items.firstIndex(of: $0) }
        capture?.cancel()
        generation &+= 1
        let ticket = generation
        selected = target
        background.tint = options.tint.color
        let index = (cycle.items.firstIndex(of: target) ?? 0) + 1
        let appName = app.localizedName ?? L10n.text("app.window.fallback")
        title.stringValue = L10n.text("app.partner.app", appName, index, cycle.items.count)
        let withPreview: Bool
        if #available(macOS 14, *) {
            withPreview = options.thumbnails && CGPreflightScreenCaptureAccess()
        } else {
            withPreview = false
        }
        let viewport = layout(in: rect, withPreview: withPreview)
        updateHint(canCycle: cycle.items.count > 1)
        image.image = app.icon
        if options.motion {
            let offset: CGFloat = oldIndex.map { $0 < index - 1 ? 16 : -16 } ?? 0
            let distance = CABasicAnimation(keyPath: "transform")
            distance.fromValue =
                image.layer?.presentation()?.transform
                ?? CATransform3DTranslate(CATransform3DMakeScale(0.89, 0.89, 1), offset, 0, 0)
            if image.layer?.animation(forKey: "card") == nil {
                distance.fromValue = CATransform3DTranslate(CATransform3DMakeScale(0.91, 0.91, 1), offset, 0, 0)
            }
            distance.toValue = CATransform3DIdentity
            distance.duration = 0.17
            distance.timingFunction = .init(name: .easeOut)
            image.layer?.add(distance, forKey: "card")
            if oldIndex == nil {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.42
                fade.toValue = 1
                fade.duration = 0.12
                image.layer?.add(fade, forKey: "cardFade")
            }
        } else {
            image.layer?.removeAllAnimations()
        }
        panel.setFrame(flip(rect), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        let duplicate = cycle.items.filter { $0.pid == target.pid }.count > 1
        guard withPreview || duplicate else { return }
        capture = Task(priority: .userInitiated) { [weak self] in
            // Avoid scheduling captures for candidates that are just being skipped.
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            if duplicate {
                let name = await Task.detached {
                    target.axElement().flatMap { attribute($0, kAXTitleAttribute) as? String }
                }.value
                guard !Task.isCancelled, self?.generation == ticket else { return }
                if let name, !name.isEmpty {
                    self?.title.stringValue = L10n.text("app.partner.title", name, index, cycle.items.count)
                }
            }
            guard #available(macOS 14, *), withPreview, !Task.isCancelled,
                let content = try? await SCShareableContent.excludingDesktopWindows(
                    true, onScreenWindowsOnly: true),
                let window = content.windows.first(where: {
                    $0.windowID == target.number && $0.owningApplication?.processID == target.pid
                }),
                let picture = await Companion.capture(window), !Task.isCancelled,
                let self, self.generation == ticket
            else { return }
            let size = CGSize(width: picture.width, height: picture.height)
            self.showPreview(NSImage(cgImage: picture, size: size), in: viewport)
        }
    }
}

/// Draw inside the existing click-through landing surface.
@MainActor
final class PartnerHint: NSView {
    init(width: CGFloat) {
        let label = NSTextField(wrappingLabelWithString: L10n.text("app.partner.discover"))
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.alignment = .center
        label.textColor = .white
        let limit = min(width - 32, 300)
        let size = label.cell!.cellSize(forBounds: CGRect(x: 0, y: 0, width: limit, height: 100))
        label.frame = CGRect(x: 16, y: 10, width: ceil(size.width), height: ceil(size.height))
        super.init(frame: CGRect(x: 0, y: 0, width: label.frame.width + 32, height: label.frame.height + 20))
        addSubview(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.1, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 13, yRadius: 13).fill()
    }
}
