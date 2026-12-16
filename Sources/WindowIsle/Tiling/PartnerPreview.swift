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
    private let background = NSVisualEffectView()
    private let title = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let image = NSImageView()
    private lazy var panel = Overlay(background, level: NSWindow.Level.floating.rawValue + 1)
    private var capture: Task<Void, Never>?
    private var generation = 0
    private(set) var selected: WindowTarget?

    init() {
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 19
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1.5
        image.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        hint.font = .systemFont(ofSize: 13, weight: .medium)
        hint.textColor = .secondaryLabelColor
        for field in [title, hint] {
            field.alignment = .center
            field.lineBreakMode = .byTruncatingTail
        }
        for view in [image, title, hint] { background.addSubview(view) }
    }

    func hide() {
        guard selected != nil else { return }
        generation &+= 1
        selected = nil
        capture?.cancel()
        capture = nil
        image.image = nil
        panel.clear()
    }

    func show(_ target: WindowTarget, in rect: CGRect, cycle: PartnerCycle, options: Preferences) {
        guard let app = target.owner else { return hide() }
        let oldIndex = selected.flatMap { cycle.items.firstIndex(of: $0) }
        capture?.cancel()
        generation &+= 1
        let ticket = generation
        selected = target
        background.layer?.borderColor = options.tint.color.withAlphaComponent(0.70).cgColor
        let index = (cycle.items.firstIndex(of: target) ?? 0) + 1
        title.stringValue = (app.localizedName ?? "窗口") + "    \(index) / \(cycle.items.count)"
        hint.stringValue = cycle.items.count > 1 ? "Tab 换一个    松手一起放入" : "松手一起放入"
        let height = max(32, min(350, rect.height * 0.55))
        let y = (rect.height - height - 62) / 2
        title.frame = CGRect(x: 8, y: y + 25, width: rect.width - 16, height: 25)
        hint.frame = CGRect(x: 8, y: y, width: rect.width - 16, height: 19)
        let size = min(height, rect.width - 24, 100)
        image.frame = CGRect(x: (rect.width - size) / 2, y: y + 65 + (height - size) / 2, width: size, height: size)
        image.image = app.icon
        image.wantsLayer = true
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
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.42
            fade.toValue = 1
            fade.duration = 0.12
            image.layer?.add(fade, forKey: "cardFade")
        } else {
            image.layer?.removeAllAnimations()
        }
        panel.setFrame(flip(rect), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        guard #available(macOS 14, *), options.thumbnails, CGPreflightScreenCaptureAccess() else { return }
        capture = Task(priority: .userInitiated) { [weak self] in
            // Avoid scheduling captures for candidates that are just being skipped.
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled,
                let content = try? await SCShareableContent.excludingDesktopWindows(
                    true, onScreenWindowsOnly: true),
                let window = content.windows.first(where: { $0.windowID == target.number }),
                let picture = await Companion.capture(window), !Task.isCancelled,
                let self, self.generation == ticket
            else { return }
            self.image.frame = CGRect(x: 24, y: y + 65, width: rect.width - 48, height: height)
            self.image.image = NSImage(cgImage: picture, size: CGSize(width: picture.width, height: picture.height))
        }
    }
}
