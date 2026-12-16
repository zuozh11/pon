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
        private let tint = Tint.sea.color
        private let grid = ResizeRegionPreviewView()
        private let picker = PickerView()
        private let landing = LandingSurface(frame: .zero)
        private lazy var favorites = Gallery.sampleScenes(in: area)
        private lazy var island = Island.near(.init(x: 447, y: 108), in: area, favorites: 3)
        private let frameRate = 60
        private let canvas = CGContext(
            data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 1920 * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        private var windows: [String: NSImage] = [:]
        private lazy var coast: [NSImage] = [backdrop(night: false), backdrop(night: true)]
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
        private func label(
            _ value: String, at p: CGPoint, size: CGFloat, weight: NSFont.Weight, color: NSColor,
            center: Bool = false
        ) {
            let style: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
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
            let ink = night ? NSColor.white : NSColor(srgbRed: 0.07, green: 0.094, blue: 0.16, alpha: 1)
            paper.setFill()
            CGRect(origin: .zero, size: size).fill()
            image(UI.icon, CGRect(x: 27, y: 13, width: 54, height: 54))
            label("窗屿", at: .init(x: 87, y: 40), size: 23, weight: .bold, color: ink)
            label(
                "WindowIsle", at: .init(x: 147, y: 41), size: 16, weight: .medium,
                color: ink.withAlphaComponent(0.55))
            label(
                "·  操作演示", at: .init(x: 246, y: 41), size: 14, weight: .medium, color: ink.withAlphaComponent(0.54))
            for (i, lesson) in Lesson.allCases.enumerated() {
                let x = 646.0 + 102 * CGFloat(i)
                let active = i == chapter
                if active {
                    chip(
                        .init(x: x - 46, y: 22, width: 92, height: 36), 18,
                        color: tint.withAlphaComponent(night ? 0.26 : 0.12))
                }
                label(
                    lesson.rawValue, at: .init(x: x, y: 40), size: 16, weight: active ? .semibold : .medium,
                    color: active ? (night ? .white : tint) : ink.withAlphaComponent(0.50), center: true)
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
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 16.5, weight: .semibold)
            ]
            let width = 28 + (line.0 as NSString).size(withAttributes: attributes).width
            chip(
                .init(x: 32, y: 479, width: width, height: 38), 11,
                color: night ? NSColor(white: 1, alpha: 0.12) : .white,
                stroke: ink.withAlphaComponent(0.1))
            label(
                line.0, at: .init(x: 32 + width / 2, y: 498), size: 16.5, weight: .semibold, color: ink,
                center: true)
            label(line.1, at: .init(x: 48 + width, y: 498), size: 19, weight: .medium, color: ink)
            for i in 0..<3 {
                let x = 811.0 + Double(i) * 41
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
            let landed = progress(t, 4.86, 0.18)
            let source = mix(dragged, left, landed)
            window(mix(b, right, landed), gallery: true)
            window(source)
            if t >= 0.47 && t < 2.00 {
                grid.frame = CGRect(origin: .zero, size: source.size)
                group {
                    canvas.translateBy(x: source.minX, y: source.minY)
                    grid.renderExample(in: canvas)
                }
            }
            if t >= 2.0 && t < 4.96 {
                let preview = PreviewSpring(from: .init(x: 2, y: edge.y, width: 2, height: 2), to: left, at: 2)
                    .sample(t)
                region(preview.rect)
            }
            if t > 3.34 && t < 4.88 {
                let f = progress(t, 3.34, 0.18)
                group {
                    canvas.setAlpha(f)
                    region(right)
                    chip(
                        CGRect(x: right.midX - 158, y: right.midY - 130, width: 316, height: 272), 22,
                        color: NSColor(white: 0.05, alpha: 0.82), stroke: NSColor.white.withAlphaComponent(0.17))
                    window(
                        CGRect(x: right.midX - 140 + 20 * (1 - f), y: right.midY - 112, width: 280, height: 170),
                        gallery: true)
                    label(
                        "相册     1 / 2", at: .init(x: right.midX, y: right.midY + 81), size: 18, weight: .semibold,
                        color: .white, center: true)
                    label(
                        "Tab 换一个    松手一起放入", at: .init(x: right.midX, y: right.midY + 111), size: 14,
                        weight: .medium, color: .white.withAlphaComponent(0.82), center: true)
                }
            }
            if t > 5.4 {
                cursor = mix(edge, .init(x: left.maxX + 5, y: left.midY), progress(t, 5.5, 0.82))
                if t > 6.07 {
                    let length = t >= 6.6 && t <= 7.2 ? 52.0 : 40.0
                    chip(
                        .init(x: left.maxX + 2.5, y: left.midY - length / 2, width: 5, height: length), 2.5,
                        color: .white)
                }
            }
            pointer(cursor, held: (0.47...4.86).contains(t) || (6.6...7.2).contains(t))
            if t < 2.0 { return ("⌃  拖动", "按住 Control，从窗口中央拖向左边缘。") }
            if t < 3.34 { return ("贴边", "现在松手，只吸附这一扇。") }
            if t < 4.86 { return ("Tab", "保持拖动，轻按 Tab 预览搭档。用 ⇧Tab 往回挑。") }
            if t < 6.05 { return ("松开鼠标", "两扇窗一起落位。") }
            return ("拖动白条", "沿着中缝调整两扇窗的比例。")
        }

        private func islandPointer(_ t: Double) -> CGPoint {
            let start = CGPoint(x: 447, y: 108)
            let center = { (i: Int) -> CGPoint in
                let r = self.island.cells[i].rect
                return .init(x: r.midX + self.island.frame.minX, y: r.midY + self.island.frame.minY)
            }
            var p = mix(a.center, start, progress(t, 0.55, 0.64))
            let path: [(Double, Double, CGPoint)] = [
                (1.96, 0.47, center(0)), (2.74, 0.30, center(1)), (3.28, 0.25, center(2)),
                (3.72, 0.38, center(9)), (4.39, 0.23, center(4)), (4.72, 0.20, center(10)),
                (5.15, 0.37, center(2)),
                (
                    5.74, 0.34,
                    .init(x: island.frame.minX + island.shelf[0].midX, y: island.frame.minY + island.shelf[0].midY)
                ),
            ]
            for (start, duration, next) in path { p = mix(p, next, progress(t, start, duration)) }
            return p
        }
        private func setPickerClock(_ t: Double) {
            picker.sampleTime = t
            if t >= 1.3 && picker.model == nil {
                picker.model = island
                picker.favorites = favorites
            }
            guard t >= 1.3 else { return }
            let p = islandPointer(t)
            picker.selection = island.index(at: p)
            picker.chosen = island.favorite(at: p).map { favorites[$0].id }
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
            if t >= 0.32 && t < 1.3 {
                grid.frame = CGRect(origin: .zero, size: current.size)
                group {
                    canvas.translateBy(x: current.minX, y: current.minY)
                    grid.renderExample(in: canvas)
                }
            }
            if t >= 1.3 && t <= 6.90 {
                if let i = picker.selection { region(island.cells[i].tile.frame(area)) }
                if picker.chosen != nil && t < 6.57 {
                    region(left)
                    region(right)
                }
                let values = Overlay.Transition.expand.values
                let elapsed = (t - 1.30) * 20 + 0.32
                let i = Int(elapsed)
                let f = i >= values.count - 1 ? 1 : values[i] + (values[i + 1] - values[i]) * (elapsed - Double(i))
                let phase = 1 - progress(t, 6.57, 0.29)
                let bounds = CGRect(
                    x: 0, y: 0, width: (120 + 540 * f) * phase + 120 * (1 - phase),
                    height: max(2, island.frame.height * min(1, f) * phase))
                picker.frame = bounds
                group {
                    canvas.translateBy(x: island.frame.midX - bounds.width / 2, y: island.frame.minY)
                    canvas.setAlpha(min(1, f) * phase)
                    picker.renderExample(in: canvas)
                }
            }
            pointer(p, held: (0.32...6.57).contains(t))
            if t < 1.3 { return ("⌃  拖动", "从窗口中央起拖，指针留在屏幕中间。") }
            if t < 2.94 { return ("空格", "轻按空格，随手岛就在指针旁展开。") }
            if t < 5.62 { return ("滑过布局", "选中一格，预览会跟着指针切换。") }
            if t < 6.57 { return ("我的收藏", "拖到收藏名称上，预览整组布局。") }
            return ("松开鼠标", "恢复这组窗口的位置和比例。")
        }

        private func mission(_ t: Double) -> (String, String) {
            let open = progress(t, 0.87, 0.40)
            let close = progress(t, 5.85, 0.46)
            let origin = mix(
                mix(a, CGRect(x: 89, y: 68, width: 326, height: 203), open), Tile.right.frame(area), close)
            let picked = mix(
                mix(b, CGRect(x: 483, y: 73, width: 320, height: 200), open), Tile.left.frame(area), close)
            NSColor.black.withAlphaComponent(0.31 * open * (1 - close)).setFill()
            area.fill()
            window(picked, gallery: true)
            window(origin)
            if t > 1.24 && t < 5.9 {
                group {
                    canvas.setAlpha(progress(t, 1.24, 0.14))
                    OverviewHUD.sample(in: origin, origin: true)
                    OverviewHUD.sample(in: picked, origin: false)
                    let rim = NSBezierPath(roundedRect: picked.insetBy(dx: -2, dy: -2), xRadius: 12, yRadius: 12)
                    tint.setStroke()
                    rim.lineWidth = 3
                    rim.stroke()
                    for (frame, text, color) in [(origin, "出发窗口", NSColor.orange), (picked, "选中窗口", tint)] {
                        chip(.init(x: frame.midX - 48, y: frame.maxY - 14, width: 96, height: 33), 10, color: color)
                        label(
                            text, at: .init(x: frame.midX, y: frame.maxY + 2), size: 15, weight: .semibold,
                            color: .white, center: true)
                    }
                    if t > 3.50 {
                        let plate = CGRect(x: area.midX - 97, y: area.maxY - 82, width: 194, height: 65)
                        chip(plate, 15, color: NSColor(white: 0.08, alpha: 0.95))
                        chip(.init(x: plate.minX + 12, y: plate.minY + 10, width: 22, height: 45), 5, color: tint)
                        chip(
                            .init(x: plate.minX + 37, y: plate.minY + 10, width: 22, height: 45), 5,
                            color: NSColor(white: 0.34, alpha: 1))
                        label(
                            "松开 ⌘ 并排", at: .init(x: plate.minX + 76, y: plate.midY), size: 16, weight: .semibold,
                            color: .white)
                    }
                }
            }
            pointer(t < 1.25 ? a.center : CGPoint(x: 647, y: 171))
            if t < 1.45 { return ("⌘ Tab", "轻按切到上一扇窗，按住 ⌘ 进入原生调度中心。") }
            if t < 3.5 { return ("Tab", "暖光标记出发窗口，蓝色标记要去的窗口。") }
            if t < 5.85 { return ("⌘  ←", "按住 ⌘ 再按左方向键，把选中的窗口放在左边。") }
            return ("松开 ⌘", "两窗并排。需要还原时，从菜单栏点「撤销」。")
        }
    }
#endif
