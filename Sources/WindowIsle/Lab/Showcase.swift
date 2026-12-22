#if DEBUG || ISLE_LAB
    import AppKit
    import SwiftUI

    /// Offline visual tests and the quick-start movie. Nothing is read from the
    /// user's desktop. The picker, hover path, hit regions and HUD use production
    /// renderers; only the two example windows and the pointer are choreographed.
    @MainActor
    final class Showcase {
        private let size = CGSize(width: 960, height: 540)
        private let stage = CGRect(x: 32, y: 80, width: 896, height: 378)
        private let area = CGRect(x: 0, y: 0, width: 896, height: 378)
        private let a = CGRect(x: 144, y: 48, width: 399, height: 239)
        private let b = CGRect(x: 439, y: 107, width: 352, height: 224)
        private let tint = Tint.pull.color
        private let darkInk = NSColor(srgbRed: 0.07, green: 0.094, blue: 0.16, alpha: 1)
        private let useChinese = L10n.resources.preferredLocalizations.first?.lowercased().hasPrefix("zh") == true
        private let grid = ResizeRegionPreviewView()
        private let picker = PickerView()
        private let landing = LandingSurface(frame: .zero)
        private lazy var shelf: DragShelf = {
            var row = DragShelf(in: area, canUndo: false)!
            row.update(row.entrance.center, blocked: false)
            return row
        }()
        private lazy var island = shelf.island
        private let frameRate = 60
        private let canvas = CGContext(
            data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 1920 * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        private var windows: [String: NSImage] = [:]
        private lazy var coast: [NSImage] = [backdrop(night: false), backdrop(night: true)]

        private func copy(_ zh: String, _ en: String) -> String {
            useChinese ? zh : en
        }

        private func backdrop(night: Bool) -> NSImage {
            let render = ImageRenderer(
                content: IsleLandscape(night: night).frame(width: area.width, height: area.height))
            render.scale = 2
            return render.nsImage!
        }

        func render() throws {
            let args = CommandLine.arguments
            var proof: URL?
            if let index = args.firstIndex(of: "--proof"), args.indices.contains(index + 1) {
                proof = URL(fileURLWithPath: args[index + 1])
                try FileManager.default.createDirectory(at: proof!, withIntermediateDirectories: true)
            }
            grid.accent = tint
            landing.tint = tint
            picker.tint = tint
            for frame in 0..<(frameRate * 24) {
                try autoreleasepool {
                    let t = Double(frame) / Double(frameRate)
                    let part = frame / (frameRate * 8)
                    let local = t - Double(part * 8)
                    if part == 1 { setPickerClock(local) }
                    if proof != nil
                        && ![
                            0, 80, 156, 234, 321, 414, 501, 609, 647, 676, 697, 749, 791, 833, 874, 945, 999, 1083,
                            1154, 1218, 1367,
                        ].contains(frame)
                    {
                        return
                    }
                    let gc = NSGraphicsContext(cgContext: canvas, flipped: true)
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = gc
                    canvas.saveGState()
                    canvas.translateBy(x: 0, y: 1080)
                    canvas.scaleBy(x: 2, y: -2)
                    canvas.interpolationQuality = .high
                    draw(chapter: part, time: local)
                    canvas.restoreGState()
                    NSGraphicsContext.restoreGraphicsState()
                    if let proof, let image = canvas.makeImage() {
                        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                            .write(to: proof.appendingPathComponent("frame\(frame).png"))
                    } else if let buffer = canvas.data {
                        try FileHandle.standardOutput.write(
                            contentsOf: Data(
                                bytesNoCopy: buffer, count: canvas.bytesPerRow * canvas.height, deallocator: .none))
                    }
                }
            }
        }

        private func group(_ draw: () -> Void) {
            canvas.saveGState()
            draw()
            canvas.restoreGState()
        }
        private func chip(_ rect: CGRect, _ radius: CGFloat, color: NSColor, stroke: NSColor? = nil) {
            let shape = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            color.setFill()
            shape.fill()
            if let stroke {
                stroke.setStroke()
                shape.lineWidth = 1.5
                shape.stroke()
            }
        }
        private func textWidth(_ value: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
            (value as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width
        }
        private func label(
            _ value: String, at p: CGPoint, size: CGFloat, weight: NSFont.Weight, color: NSColor,
            center: Bool = false, maxWidth: CGFloat? = nil
        ) {
            var fontSize = size
            if let maxWidth {
                let width = textWidth(value, size: size, weight: weight)
                if width > maxWidth { fontSize = (size * maxWidth / width).rounded(.down) }
            }
            let style: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: weight), .foregroundColor: color,
            ]
            let dimensions = (value as NSString).size(withAttributes: style)
            (value as NSString).draw(
                at: .init(
                    x: (p.x - (center ? dimensions.width / 2 : 0)).rounded(),
                    y: (p.y - dimensions.height / 2).rounded()), withAttributes: style)
        }
        private func image(_ value: NSImage, _ rect: CGRect, alpha: CGFloat = 1) {
            value.draw(
                in: rect, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
        }
        private func window(_ rect: CGRect, gallery: Bool = false, night: Bool = false) {
            let key = "\(gallery)-\(night)-\(Int(rect.width))-\(Int(rect.height))"
            let imageValue: NSImage
            if let cached = windows[key] {
                imageValue = cached
            } else {
                let view = MiniWindow(kind: gallery ? .gallery : .writing, night: night)
                    .frame(width: rect.width, height: rect.height).padding(20)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                imageValue = renderer.nsImage!
                if windows.count > 32 { windows.removeAll() }
                windows[key] = imageValue
            }
            image(imageValue, rect.insetBy(dx: -20, dy: -20))
        }
        private func pointer(_ point: CGPoint, held: Bool = false) {
            if held {
                chip(
                    .init(x: point.x - 12, y: point.y - 12, width: 24, height: 24), 12,
                    color: tint.withAlphaComponent(0.31), stroke: NSColor.white.withAlphaComponent(0.7))
            }
            let arrow = NSCursor.arrow
            let s: CGFloat = 1.45
            image(
                arrow.image,
                .init(
                    x: point.x - arrow.hotSpot.x * s, y: point.y - arrow.hotSpot.y * s,
                    width: arrow.image.size.width * s, height: arrow.image.size.height * s))
        }
        private func progress(_ t: Double, _ begin: Double, _ span: Double) -> CGFloat {
            let u = min(1, max(0, (t - begin) / span))
            return u * u * (3 - 2 * u)
        }
        private func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            .init(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        private func mix(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
            .init(
                origin: mix(a.origin, b.origin, t),
                size: .init(width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t))
        }
        private func draw(chapter: Int, time t: Double) {
            let night = chapter == 1
            let paper =
                night
                ? NSColor(srgbRed: 0.046, green: 0.064, blue: 0.11, alpha: 1)
                : NSColor(srgbRed: 0.967, green: 0.975, blue: 0.993, alpha: 1)
            let ink = night ? NSColor.white : darkInk
            paper.setFill()
            CGRect(origin: .zero, size: size).fill()
            image(UI.icon, CGRect(x: 27, y: 13, width: 54, height: 54))
            label(L10n.brand, at: .init(x: 87, y: 40), size: 23, weight: .bold, color: ink)
            let subtitleX = 87 + textWidth(L10n.brand, size: 23, weight: .bold) + 14
            label(
                copy("操作演示", "Gesture Demo"), at: .init(x: subtitleX, y: 41), size: 15, weight: .medium,
                color: ink.withAlphaComponent(0.65))
            var trailing = stage.maxX
            for (i, lesson) in Lesson.allCases.enumerated().reversed() {
                let title = lesson.rawValue
                let width = max(92, ceil(textWidth(title, size: 16, weight: .semibold)) + 28)
                let tab = CGRect(x: trailing - width, y: 22, width: width, height: 36)
                let active = i == chapter
                if active { chip(tab, 18, color: tint) }
                label(
                    title, at: tab.center, size: 16, weight: active ? .semibold : .medium,
                    color: active ? darkInk : ink.withAlphaComponent(0.65), center: true)
                trailing = tab.minX - 10
            }
            var line = ("", "")
            group {
                let mask = NSBezierPath(roundedRect: stage, xRadius: 21, yRadius: 21)
                mask.addClip()
                canvas.translateBy(x: stage.minX, y: stage.minY)
                image(coast[night ? 1 : 0], area)
                if chapter == 0 {
                    line = partner(t)
                } else if chapter == 1 {
                    line = nearby(t)
                } else {
                    line = mission(t)
                }
            }
            let width = 28 + textWidth(line.0, size: 16.5, weight: .semibold)
            chip(
                .init(x: 32, y: 479, width: width, height: 38), 11,
                color: night ? NSColor(white: 1, alpha: 0.12) : .white,
                stroke: ink.withAlphaComponent(0.1))
            label(
                line.0, at: .init(x: 32 + width / 2, y: 498), size: 16.5, weight: .semibold, color: ink,
                center: true)
            let captionX = 48 + width
            let progressX = stage.maxX - 117
            label(
                line.1, at: .init(x: captionX, y: 498), size: 19, weight: .medium, color: ink,
                maxWidth: progressX - captionX - 20)
            for i in 0..<3 {
                let x = progressX + CGFloat(i) * 41
                chip(.init(x: x, y: 496, width: 35, height: 4), 2, color: ink.withAlphaComponent(0.12))
                let w = i < chapter ? 35 : i == chapter ? max(0, t / 8 * 35) : 0
                if w > 0 { chip(.init(x: x, y: 496, width: w, height: 4), 2, color: tint) }
            }
            let curtain = 1 - min(chapter == 0 ? 1 : progress(t, 0, 0.26), 1 - progress(t, 7.8, 0.2))
            if curtain > 0 {
                NSColor(srgbRed: 0.046, green: 0.064, blue: 0.11, alpha: curtain).setFill()
                CGRect(origin: .zero, size: size).fill()
            }
        }

        private func region(_ rect: CGRect) {
            guard rect.width > 4 && rect.height > 4 else { return }
            landing.frame = CGRect(origin: .zero, size: rect.size)
            group {
                canvas.translateBy(x: rect.minX, y: rect.minY)
                landing.updateLayer()
                landing.layer?.render(in: canvas)
            }
        }
        private func partner(_ t: Double) -> (String, String) {
            var left = Tile.left.frame(area)
            var right = Tile.right.frame(area)
            let delta = 76 * progress(t, 6.63, 0.54)
            left.size.width += delta
            right.origin.x += delta
            right.size.width -= delta
            let edge = CGPoint(x: 3, y: area.midY)
            let slide = progress(t, 0.9, 1.15)
            var cursor = mix(a.center, edge, slide)
            let dragged = a.offsetBy(dx: cursor.x - a.midX, dy: cursor.y - a.midY)
            let landed = progress(t, 2.65, 0.20)
            let source = mix(dragged, left, landed)
            let moveRight = progress(t, 3.35, 1.20)
            let rightEdge = CGPoint(x: area.maxX - 4, y: area.midY)
            let galleryPoint = mix(b.center, rightEdge, moveRight)
            let galleryDrag = b.offsetBy(dx: galleryPoint.x - b.midX, dy: galleryPoint.y - b.midY)
            window(mix(galleryDrag, right, progress(t, 4.86, 0.18)), gallery: true)
            if t >= 2.65 && t < 5.4 {
                cursor = mix(edge, galleryPoint, progress(t, 2.65, 0.7))
            }
            window(source)
            if t >= 0.47 && t < 2.00 {
                grid.frame = CGRect(origin: .zero, size: source.size)
                group {
                    canvas.translateBy(x: source.minX, y: source.minY)
                    grid.renderExample(in: canvas)
                }
            }
            if t >= 2.0 && t < 2.75 {
                let preview = PreviewSpring(from: .init(x: 2, y: edge.y, width: 2, height: 2), to: left, at: 2)
                    .sample(t)
                region(preview.rect)
            }
            if t > 4.5 && t < 4.94 { region(right) }
            if t > 5.4 {
                cursor = mix(rightEdge, .init(x: left.maxX + 5, y: left.midY), progress(t, 5.5, 0.82))
                if t > 6.07 {
                    let length = t >= 6.6 && t <= 7.2 ? 52.0 : 40.0
                    chip(
                        .init(x: left.maxX + 2.5, y: left.midY - length / 2, width: 5, height: length), 2.5,
                        color: .white)
                }
            }
            pointer(cursor, held: (0.47...2.65).contains(t) || (3.35...4.86).contains(t) || (6.6...7.2).contains(t))
            if t < 2.0 {
                return (
                    L10n.text("gestures.key.drag"),
                    copy("按住 Control，从窗口中央拖向左边缘。", "Hold Control and drag from the window’s center to the left edge."))
            }
            if t < 2.65 {
                return (copy("贴边", "At the Edge"), copy("现在松手，只吸附这一扇。", "Release now to snap just this window."))
            }
            if t < 4.86 {
                return (
                    L10n.text("gestures.key.drag"),
                    copy("再把另一扇窗拖到右边缘。", "Drag the other window to the right edge."))
            }
            if t < 6.05 {
                return (L10n.text("gestures.key.release"), copy("两扇窗一起落位。", "Both windows snap into place."))
            }
            return (
                copy("平铺把手", "Tiling Handle"),
                copy("沿着中缝调整两扇窗的比例。", "Drag the white divider to resize both windows."))
        }

        private func islandPointer(_ t: Double) -> CGPoint {
            let center = { (i: Int) -> CGPoint in
                let r = self.island.cells[i].rect.applying(.init(scaleX: self.island.scale, y: self.island.scale))
                return .init(x: r.midX + self.island.frame.minX, y: r.midY + self.island.frame.minY)
            }
            let entry = shelf.entrance.center
            var p = mix(a.center, entry, progress(t, 0.55, 0.13))
            let path: [(Double, Double, CGPoint)] = [
                (1.96, 0.47, center(1)), (2.74, 0.30, center(2)), (3.28, 0.25, center(3)),
                (3.72, 0.38, center(10)), (4.39, 0.23, center(5)), (4.72, 0.20, center(11)),
                (5.15, 0.37, center(3)), (5.74, 0.34, center(1)),
            ]
            for (start, duration, next) in path { p = mix(p, next, progress(t, start, duration)) }
            return p
        }
        private func setPickerClock(_ t: Double) {
            picker.sampleTime = t
            if t >= 0.68 && picker.model == nil {
                picker.model = island
                picker.shelf = shelf
            }
            guard t >= 0.68 else { return }
            let p = islandPointer(t)
            picker.selection = island.index(at: p)
        }
        private func nearby(_ t: Double) -> (String, String) {
            let p = islandPointer(t)
            let end = progress(t, 6.57, 0.20)
            let left = Tile.left.frame(area)
            let right = Tile.right.frame(area)
            let moving = a.offsetBy(dx: p.x - a.midX, dy: p.y - a.midY)
            window(mix(b, right, end), gallery: true, night: true)
            let current = mix(moving, left, end)
            window(current, night: true)
            if t >= 0.32 && t < 6.57 {
                grid.frame = CGRect(origin: .zero, size: current.size)
                group {
                    canvas.translateBy(x: current.minX, y: current.minY)
                    grid.renderExample(in: canvas)
                }
            }
            if t >= 0.32 && t <= 7.12 {
                if let i = picker.selection, t < 6.57 { region(island.cells[i].tile.frame(area)) }
                let kind: Overlay.Transition = t < 0.68 ? .appear : (t < 6.57 ? .expand : .release)
                let from = kind == .appear ? CGSize(width: 120, height: 2)
                    : (kind == .expand ? shelf.compact.size : island.frame.size)
                let to = kind == .appear ? shelf.compact.size
                    : (kind == .expand ? island.frame.size : CGSize(width: 120, height: 2))
                let start = kind == .appear ? 0.32 : (kind == .expand ? 0.68 : 6.57)
                let step = max(0, (t - start) * 20 + (kind == .release ? -0.85 : 0.32))
                let f = Overlay.Transition.at(kind.values, step)
                let alpha = Overlay.Transition.at(kind.opacity, step)
                let bounds = CGRect(x: 0, y: 0, width: from.width + (to.width - from.width) * f,
                                    height: from.height + (to.height - from.height) * min(1, f))
                picker.frame = bounds
                group {
                    canvas.translateBy(x: island.frame.midX - bounds.width / 2, y: island.frame.minY)
                    canvas.setAlpha(kind == .appear ? alpha : (kind == .release ? 1 - alpha : 1))
                    picker.renderExample(in: canvas)
                }
            }
            pointer(p, held: (0.32...6.57).contains(t))
            if t < 1.3 {
                return (
                    L10n.text("gestures.key.drag"),
                    copy("把窗口拖到屏幕顶部中央。", "Drag the window to the top center."))
            }
            if t < 2.94 {
                return (
                    L10n.text("gestures.lesson.quick"), L10n.text("gestures.lesson.quick.presets"))
            }
            if t < 5.62 {
                return (
                    copy("滑过布局", "Preview Tiles"),
                    copy("选中一格，预览会跟着指针切换。", "Move across the tiles to preview each position."))
            }
            if t < 6.57 {
                return (
                    copy("选中左侧", "Choose Left"),
                    copy("拖到左半格，预览窗口位置。", "Drag over the left tile to preview the position."))
            }
            return (
                L10n.text("gestures.key.release"),
                copy("两扇窗口并排显示。", "Place both windows side by side."))
        }

        private func mission(_ t: Double) -> (String, String) {
            let open = progress(t, 0.87, 0.40)
            let close = progress(t, 5.85, 0.46)
            let origin = mix(
                mix(a, CGRect(x: 89, y: 68, width: 326, height: 203), open), a, close)
            let picked = mix(
                mix(b, CGRect(x: 483, y: 73, width: 320, height: 200), open), b, close)
            NSColor.black.withAlphaComponent(0.31 * open * (1 - close)).setFill()
            area.fill()
            if t < 5.85 {
                window(picked, gallery: true)
                window(origin)
            } else {
                window(origin)
                window(picked, gallery: true)
            }
            if t > 1.24 && t < 5.9 {
                group {
                    canvas.setAlpha(progress(t, 1.24, 0.14))
                    OverviewHUD.sample(in: origin, origin: true)
                    // Simulate the system rim in the offline demo only.
                    let rim = NSBezierPath(roundedRect: picked.insetBy(dx: -2, dy: -2), xRadius: 12, yRadius: 12)
                    NSColor.systemBlue.setStroke()
                    rim.lineWidth = 3
                    rim.stroke()
                    OverviewHUD.sample(in: picked, origin: false)
                    let text = copy("照片", "Photos")
                    let width = textWidth(text, size: 15, weight: .semibold) + 28
                    chip(.init(x: picked.midX - width / 2, y: picked.maxY - 16, width: width, height: 32),
                         16, color: NSColor(white: 0.14, alpha: 1))
                    label(text, at: .init(x: picked.midX, y: picked.maxY), size: 15, weight: .semibold,
                          color: .white, center: true)
                }
            }
            pointer(t < 1.25 ? a.center : CGPoint(x: 647, y: 171))
            if t < 1.45 {
                return (
                    "⌘ Tab",
                    copy("轻按切到上一扇窗，按住 ⌘ 进入原生调度中心。", "Tap to switch back. Keep holding ⌘ to open Mission Control."))
            }
            if t < 3.5 {
                return (
                    "Tab",
                    copy("强调色四角标记出发窗口，浅蓝灰四角标记上一次窗口。蓝色遮罩跟随选择。", "Accent corners mark the original window. Pale blue-gray corners mark the previous window. Blue shading follows the selection."))
            }
            if t < 5.85 {
                return (
                    "⌘",
                    copy("移动指针，选中想要查看的窗口。", "Point to the window you want to use."))
            }
            return (
                L10n.text("gestures.key.releaseCommand"),
                copy("所选窗口回到前面。", "The selected window comes to the front."))
        }
    }
#endif
