#if DEBUG || ISLE_LAB
    import AppKit
    import SwiftUI

    /// Export the real guide and helper over a fictional desktop. The permission
    /// list and pointer are illustrations, never captures from System Settings.
    @MainActor
    struct SetupFilm {
        let access: NSImage
        let previews: NSImage
        let ready: NSImage
        let hint: NSImage
        let success: NSImage
        let night: Bool

        init(_ directory: URL, night: Bool) throws {
            self.night = night
            func snapshot(_ scene: String) throws -> NSImage {
                let prefix = night ? "dark-" : "light-"
                guard let result = NSImage(contentsOf: directory.appendingPathComponent(prefix + scene + ".png"))
                else { throw CocoaError(.fileReadCorruptFile) }
                return result
            }
            access = try snapshot("access")
            previews = try snapshot("previews")
            ready = try snapshot("icons")
            hint = try snapshot("hint")
            success = try snapshot("success")
        }

        func render(proof: Bool) throws {
            let frames =
                proof
                ? [36, 83, 162, 207, 246, 317, 374, 434, 490, 564, 640, 731, 840, 912, 974]
                : Array(0..<1020)
            let canvas = CGContext(
                data: nil, width: 1920, height: 1200, bitsPerComponent: 8, bytesPerRow: 1920 * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
            for frame in frames {
                try autoreleasepool {
                    let view = SetupFilmFrame(images: self, t: Double(frame) / 60)
                        .frame(width: 960, height: 600)
                        .environment(\.colorScheme, night ? .dark : .light)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    renderer.render(rasterizationScale: 2) { _, draw in
                        canvas.saveGState()
                        canvas.scaleBy(x: 2, y: 2)
                        draw(canvas)
                        canvas.restoreGState()
                    }
                    if let buffer = canvas.data {
                        try FileHandle.standardOutput.write(
                            contentsOf: Data(
                                bytesNoCopy: buffer, count: canvas.bytesPerRow * canvas.height, deallocator: .none))
                    }
                }
            }
        }
    }

    private struct SetupFilmFrame: View {
        let images: SetupFilm
        let t: Double
        private var night: Bool { images.night }
        private var chinese: Bool {
            L10n.resources.preferredLocalizations.first?.lowercased().hasPrefix("zh") == true
        }

        private func run(_ start: Double, _ duration: Double) -> Double {
            min(1, max(0, (t - start) / duration))
        }

        private func ease(_ start: Double, _ duration: Double) -> Double {
            let v = run(start, duration)
            return v * v * (3 - 2 * v)
        }

        var body: some View {
            let enter = ease(3.62, 0.28)
            let leave = ease(8.57, 0.27)
            let finish = ease(12.05, 0.24)
            ZStack {
                IsleLandscape(night: night)
                Color.black.opacity(night ? 0.50 : 0.34)
                HStack(spacing: 8) {
                    Image(nsImage: UI.icon).resizable().frame(width: 30, height: 30)
                    Text(L10n.brand + (chinese ? "  ·  权限向导演示" : "  ·  Setup Demo"))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(.white).padding(.leading, 5).padding(.trailing, 15).frame(height: 38)
                .background(.black.opacity(0.48), in: Capsule()).position(x: 111, y: 40)
                if enter < 1 {
                    guide(images.access, .access, phase: run(0.12, 3.2))
                        .scaleEffect(1 - 0.06 * enter).opacity(1 - enter)
                }
                if enter > 0 && leave < 1 {
                    pair
                        .offset(y: (1 - enter) * 11 - 6 * leave)
                        .opacity(enter - leave)
                }
                if leave > 0 && finish < 1 {
                    guide(images.previews, .previews, phase: run(8.94, 2.1))
                        .offset(y: (1 - leave) * 10).opacity(leave)
                }
                if finish > 0 {
                    guide(images.ready, .ready, phase: run(12.56, 3.2))
                        .offset(y: (1 - finish) * 7).opacity(finish)
                }
                mouse
            }.frame(width: 960, height: 600).clipped()
        }

        private func guide(_ sheet: NSImage, _ step: SetupStep, phase: Double) -> some View {
            ZStack(alignment: .topLeading) {
                Image(nsImage: sheet).resizable().frame(width: 516, height: 528)
                HStack(spacing: 8) {
                    ForEach([Color.red, .orange, .green], id: \.self) { color in
                        Circle().fill(color == .red ? color : Color.secondary.opacity(0.24)).frame(
                            width: 12, height: 12)
                    }
                }.offset(x: 11, y: 10)
                SetupIllustration(step: step, play: true, still: phase, enabled: true)
                    .frame(width: 456, height: 202).offset(x: 30, y: 47)
            }
            .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
            .compositingGroup().shadow(color: .black.opacity(0.35), radius: 22, y: 14)
        }

        private var drag: Double { ease(5.15, 1.24) }
        private var dragX: CGFloat { 191 + 367 * drag }
        private var dragY: CGFloat { 259 + 52 * drag - 53 * sin(.pi * drag) }

        private var pair: some View {
            let done = ease(7.82, 0.16)
            return ZStack {
                ZStack {
                    Image(nsImage: images.hint).resizable()
                    Image(nsImage: images.success).resizable().opacity(done)
                }
                .frame(width: SetupHint.size.width, height: SetupHint.size.height).shadow(color: .black.opacity(0.27), radius: 18, y: 9)
                .position(x: 191, y: 300)
                example.position(x: 632, y: 300)
                if t > 5.15 && t < 6.4 {
                    let side = 79 - 37 * drag
                    Image(nsImage: UI.icon).resizable().frame(width: side, height: side)
                        .shadow(color: .black.opacity(0.3), radius: 6, y: 5)
                        .position(x: dragX, y: dragY)
                }
            }
        }

        private var example: some View {
            let on = ease(7.52, 0.15)
            let added = ease(6.32, 0.17)
            return ZStack(alignment: .topLeading) {
                Color(white: night ? 0.17 : 0.965)
                VStack(alignment: .leading, spacing: 15) {
                    HStack(spacing: 6) {
                        ForEach([Color.red, .orange, .green], id: \.self) { color in
                            Circle().fill(color.gradient).frame(width: 11, height: 11)
                        }
                    }.padding(.bottom, 27)
                    ForEach(
                        ["wifi", "headphones", "gearshape.fill", "hand.raised.fill", "keyboard.fill"], id: \.self
                    ) { name in
                        HStack(spacing: 9) {
                            Image(systemName: name)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.white).frame(width: 24, height: 24)
                                .background(
                                    (name == "gearshape.fill" ? Color.gray : .blue).gradient,
                                    in: RoundedRectangle(cornerRadius: 6))
                            Capsule().fill(.primary.opacity(0.2)).frame(width: 72, height: 6)
                        }
                        .padding(6)
                        .background(
                            .primary.opacity(name == "hand.raised.fill" ? 0.10 : 0),
                            in: RoundedRectangle(cornerRadius: 10))
                    }
                }.padding(17).frame(width: 158, height: 348, alignment: .top)
                    .background(.primary.opacity(0.048))
                Text(SetupStep.access.pane).font(.system(size: 19, weight: .semibold))
                    .frame(width: 343, alignment: .leading).offset(x: 180, y: 48)
                VStack(alignment: .leading, spacing: 8) {
                    Capsule().frame(width: 310, height: 6)
                    Capsule().frame(width: 196, height: 6)
                }.foregroundStyle(.primary.opacity(0.11)).offset(x: 181, y: 95)
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(white: night ? 0.225 : 1))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(Tint.pull.fill.opacity(0.87 * (ease(5.38, 0.42) - added)), lineWidth: 2)
                    )
                    .frame(width: 353, height: 68).offset(x: 177, y: 151)
                Image(nsImage: UI.icon).resizable().frame(width: 42, height: 42)
                    .position(x: 204, y: 185).opacity(added)
                Text(L10n.brand).font(.system(size: 17, weight: .medium))
                    .offset(x: 237, y: 175).opacity(added)
                Capsule().fill(.primary.opacity(0.23))
                    .overlay(Capsule().fill(Color.blue).opacity(on))
                    .frame(width: 42, height: 25)
                    .overlay(Circle().fill(.white).padding(2).shadow(radius: 1).offset(x: -8.5 + 17 * on))
                    .position(x: 493, y: 185).opacity(added)
                HStack(spacing: 15) {
                    Image(systemName: "plus")
                    Image(systemName: "minus").opacity(0.5)
                }
                .font(.system(size: 13, weight: .medium)).padding(9)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                .offset(x: 178, y: 239)
                Text(chinese ? "系统设置示意" : "System Settings illustration")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .frame(width: 313, alignment: .trailing).offset(x: 213, y: 307)
            }
            .frame(width: 556, height: 348)
            .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
            .compositingGroup().shadow(color: .black.opacity(0.32), radius: 22, y: 14)
        }

        private var mouse: some View {
            let settings = ease(2.68, 0.74)
            let grab = ease(3.93, 1.08)
            let toggle = ease(6.46, 0.89)
            let skip = ease(10.68, 1.19)
            let pos =
                t < 8.5
                ? CGPoint(
                    x: 801 - 193 * settings - 407 * grab + (dragX - 191) + 285 * toggle,
                    y: 441 + 79 * settings - 249 * grab + (dragY - 259) - 10 * toggle)
                : CGPoint(x: 817 - 437 * skip, y: 397 + 124 * skip)
            let cursor = NSCursor.arrow
            let pressed = [3.51, 7.52, 11.97].contains { t > $0 - 0.06 && t < $0 + 0.10 }
            let a = ease(2.56, 0.22) - ease(8.16, 0.19) + ease(10.59, 0.23) - ease(12.12, 0.18)
            return ZStack {
                Circle().fill(Tint.pull.fill.opacity(0.55))
                    .frame(width: 34, height: 34).position(pos).opacity(pressed ? 1 : 0)
                Image(nsImage: cursor.image).resizable()
                    .frame(width: cursor.image.size.width * 1.36, height: cursor.image.size.height * 1.36)
                    .position(
                        x: pos.x + (cursor.image.size.width / 2 - cursor.hotSpot.x) * 1.36,
                        y: pos.y + (cursor.image.size.height / 2 - cursor.hotSpot.y) * 1.36)
            }.opacity(a)
        }
    }
#endif
