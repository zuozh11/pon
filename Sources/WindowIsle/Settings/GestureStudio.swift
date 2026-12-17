import SwiftUI

enum Lesson: CaseIterable {
    case partner, quick, mission

    var rawValue: String {
        switch self {
        case .partner: L10n.text("gestures.lesson.partner")
        case .quick: L10n.text("gestures.lesson.quick")
        case .mission: L10n.text("gestures.lesson.mission")
        }
    }

    func instruction(_ stage: Int) -> (String, String) {
        switch (self, stage) {
        case (.partner, 0):
            (L10n.text("gestures.key.drag"), L10n.text("gestures.lesson.partner.drag"))
        case (.partner, 1):
            (L10n.text("gestures.key.edge"), L10n.text("gestures.lesson.partner.edge"))
        case (.partner, 2):
            (L10n.text("gestures.key.tab"), L10n.text("gestures.lesson.partner.tab"))
        case (.partner, _):
            (L10n.text("gestures.key.release"), L10n.text("gestures.lesson.partner.release"))
        case (.quick, 0):
            (L10n.text("gestures.key.drag"), L10n.text("gestures.lesson.quick.drag"))
        case (.quick, 1):
            (L10n.text("gestures.key.space"), L10n.text("gestures.lesson.quick.space"))
        case (.quick, 2):
            (L10n.text("gestures.key.layout"), L10n.text("gestures.lesson.quick.layout"))
        case (.quick, _):
            (L10n.text("gestures.key.done"), L10n.text("gestures.lesson.quick.done"))
        case (.mission, 0):
            (L10n.text("gestures.key.commandTab"), L10n.text("gestures.lesson.mission.commandTab"))
        case (.mission, 1):
            (L10n.text("gestures.key.tab"), L10n.text("gestures.lesson.mission.tab"))
        case (.mission, 2):
            (L10n.text("gestures.key.left"), L10n.text("gestures.lesson.mission.left"))
        case (.mission, _):
            (L10n.text("gestures.key.releaseCommand"), L10n.text("gestures.lesson.mission.releaseCommand"))
        }
    }
}

struct GestureStudio: View {
    @Environment(\.windowTint) private var tint
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var animate: Bool
    var active: Bool
    @State private var lesson = Lesson.partner
    @State private var stage = 0
    @State private var playing = false
    @State private var run = 0
    @State private var started = false

    private var motion: Bool { animate && !reduceMotion }

    private var playbackLabel: String {
        playing ? L10n.text("gestures.demo.pause") : L10n.text("gestures.demo.play")
    }

    var body: some View {
        let instruction = lesson.instruction(stage)
        Surface(radius: 17) {
            VStack(spacing: 0) {
                DemoDesktop(lesson: lesson, step: stage, night: scheme == .dark)
                    .frame(height: 228)
                    .clipped()
                    .animation(motion ? .spring(response: 0.42, dampingFraction: 0.86) : nil, value: stage)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        L10n.text("gestures.demo.progress", stage + 1, instruction.1))
                VStack(spacing: 13) {
                    HStack(spacing: 14) {
                        Picker(L10n.text("gestures.demo.title"), selection: $lesson) {
                            ForEach(Lesson.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                        .onChange(of: lesson) { _ in replay() }
                        Spacer(minLength: 0)
                        HStack(spacing: 2) {
                            ForEach(0..<4, id: \.self) { i in
                                Button {
                                    playing = false
                                    stage = i
                                } label: {
                                    Capsule().fill(i <= stage ? tint.fill : Color.secondary.opacity(0.25))
                                        .frame(width: 19, height: 4).padding(.vertical, 9)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel(L10n.text("gestures.demo.step", i + 1)).buttonStyle(.plain)
                            }
                        }
                        Button {
                            if playing {
                                playing = false
                            } else {
                                if stage == 3 { stage = 0 }
                                playing = true
                                run &+= 1
                            }
                        } label: {
                            Image(
                                systemName: playing
                                    ? "pause.fill" : (stage == 3 ? "arrow.counterclockwise" : "play.fill"))
                        }.buttonStyle(PlainIcon(active: true))
                            .help(playbackLabel)
                            .accessibilityLabel(playbackLabel)
                    }
                    HStack(spacing: 9) {
                        Keycap(instruction.0)
                        Text(instruction.1)
                            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 2)
                        Button {
                            playing = false
                            stage = (stage + 1) % 4
                        } label: {
                            Image(systemName: "chevron.right.circle").font(.system(size: 17))
                                .foregroundStyle(.secondary).frame(width: 27, height: 23)
                        }.buttonStyle(.plain)
                            .help(L10n.text("gestures.demo.next"))
                            .accessibilityLabel(L10n.text("gestures.demo.next"))
                    }.frame(minHeight: 24)
                }.padding(.horizontal, 18).padding(.vertical, 15)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .onAppear {
            if !started && active && motion {
                started = true
                replay()
            }
        }
        .onChange(of: active) { visible in
            if !visible {
                playing = false
            } else if !started && motion {
                started = true
                replay()
            }
        }
        .task(id: run) {
            guard active, playing else { return }
            while playing && stage < 3 {
                do { try await Task.sleep(for: .milliseconds(2050)) } catch { return }
                guard !Task.isCancelled, active, playing else { return }
                stage += 1
            }
            playing = false
        }
    }

    private func replay() {
        stage = 0
        playing = motion && active
        run &+= 1
    }
}

struct DemoDesktop: View {
    let lesson: Lesson
    let step: Int
    let night: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let a = left
            let b = right
            let mission = lesson == .mission && (step == 1 || step == 2)
            ZStack {
                IsleLandscape(night: night)
                if mission { Color.black.opacity(0.25) }
                if lesson == .partner && (1...2).contains(step) {
                    exampleTile(width: w * 0.45, height: h * 0.78, at: CGPoint(x: w * 0.266, y: h * 0.51))
                }
                if lesson == .quick && step == 2 {
                    exampleTile(width: w * 0.61, height: h * 0.78, at: CGPoint(x: w * 0.341, y: h * 0.51))
                }
                MiniWindow(kind: .gallery, night: night)
                    .frame(width: b.width * w, height: b.height * h)
                    .overlay {
                        if mission || (lesson == .partner && step == 2) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.blue.opacity(0.15))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.blue, lineWidth: 3))
                        }
                    }
                    .position(x: b.midX * w, y: b.midY * h)
                    .zIndex(1)
                MiniWindow(kind: .writing, night: night)
                    .frame(width: a.width * w, height: a.height * h)
                    .shadow(color: mission ? Color.yellow.opacity(0.86) : .clear, radius: 7)
                    .position(x: a.midX * w, y: a.midY * h)
                    .zIndex(2)
                if step == 3 {
                    let x = lesson == .quick ? 0.655 : 0.50
                    Capsule().fill(.white).frame(width: 3, height: 28).shadow(radius: 3)
                        .position(x: w * x, y: h * 0.51).zIndex(3)
                }
                if lesson == .quick && (step == 1 || step == 2) {
                    DemoIsland(active: step == 2 ? 2 : nil)
                        .frame(width: min(354, w * 0.68), height: 76)
                        .position(x: w * 0.5, y: h * 0.54)
                        .transition(.scale(scale: 0.65).combined(with: .opacity)).zIndex(4)
                }
                if mission {
                    ForEach(0...1, id: \.self) { index in
                        Image(systemName: index == 0 ? "doc.text.fill" : "photo.fill")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 33, height: 33)
                            .background(
                                (index == 0 ? Tint.pull.fill : Color.blue).gradient,
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                            .shadow(radius: 4)
                            .position(x: w * (index == 0 ? a.midX : b.midX), y: h * (index == 0 ? a.maxY : b.maxY))
                    }.zIndex(4)
                }
                if step < 3 {
                    let pointer = pointerPosition
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 20, weight: .heavy)).foregroundStyle(.white)
                        .overlay(
                            Image(systemName: "cursorarrow").font(.system(size: 16, weight: .black))
                                .foregroundStyle(.black)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .position(x: w * pointer.x, y: h * pointer.y)
                        .zIndex(5)
                    Keycap(lesson.instruction(step).0, surface: true)
                        .position(x: min(w - 52, max(54, w * pointer.x + 48)), y: min(h - 21, h * pointer.y + 24))
                        .zIndex(6)
                }
            }.frame(width: w, height: h)
        }
    }

    private var pointerPosition: CGPoint {
        switch (lesson, step) {
        case (.partner, 1), (.partner, 2): .init(x: 0.035, y: 0.50)
        case (.quick, 1): .init(x: 0.50, y: 0.365)
        case (.quick, 2): .init(x: 0.41, y: 0.52)
        case (.mission, 1), (.mission, 2): .init(x: 0.69, y: 0.51)
        default: .init(x: 0.396, y: 0.47)
        }
    }

    private var left: CGRect {
        if step == 3 {
            return CGRect(
                x: lesson == .mission ? 0.51 : 0.04, y: 0.12,
                width: lesson == .quick ? 0.606 : 0.45, height: 0.78)
        }
        if lesson == .mission && step > 0 { return CGRect(x: 0.11, y: 0.21, width: 0.34, height: 0.54) }
        if lesson == .partner && step > 0 { return CGRect(x: -0.16, y: 0.195, width: 0.42, height: 0.6) }
        return CGRect(x: 0.185, y: 0.14, width: 0.427, height: 0.665)
    }
    private var right: CGRect {
        if step == 3 {
            return CGRect(
                x: lesson == .quick ? 0.665 : (lesson == .mission ? 0.04 : 0.51),
                y: 0.12, width: lesson == .quick ? 0.295 : 0.45, height: 0.78)
        }
        if lesson == .mission && step > 0 { return CGRect(x: 0.54, y: 0.20, width: 0.355, height: 0.56) }
        if lesson == .partner && step == 2 { return CGRect(x: 0.51, y: 0.12, width: 0.45, height: 0.78) }
        return CGRect(x: 0.495, y: 0.30, width: 0.392, height: 0.6)
    }

    private func exampleTile(width: CGFloat, height: CGFloat, at point: CGPoint) -> some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.ultraThinMaterial)
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(0.74)))
            .frame(width: width, height: height).position(point)
    }
}

struct DemoIsland: View {
    let active: Int?
    var body: some View {
        HStack(spacing: 7) {
            ForEach(Island.layouts.indices, id: \.self) { index in
                let group = Island.layouts[index]
                let offset = Island.layouts.prefix(index).reduce(0) { $0 + $1.count }
                MiniLayout(frames: MiniLayout.units(group), active: active.map { $0 - offset }, dark: true)
            }
        }
        .padding(9)
        .background(Color(white: 0.055), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.17)))
        .shadow(color: .black.opacity(0.4), radius: 10, y: 5)
    }
}

struct MiniWindow: View {
    enum Kind { case writing, gallery }
    let kind: Kind
    let night: Bool
    var body: some View {
        Canvas { context, size in
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ color: Color) {
                context.fill(
                    Path(
                        roundedRect: .init(x: x, y: y, width: max(1, w), height: max(1, h)),
                        cornerRadius: r), with: .color(color))
            }
            let w = size.width
            let h = size.height
            let paper = night ? Color(white: 0.15) : .white
            let ink = night ? Color.white : Color(red: 0.07, green: 0.13, blue: 0.23)
            let rail = min(59, w * 0.23)
            box(0, 0, w, h, 0, paper)
            box(0, 0, rail, h, 0, kind == .writing ? Color.orange.opacity(0.11) : Color.blue.opacity(0.1))
            for (i, light) in [Color(red: 1, green: 0.36, blue: 0.33), Color.orange, Color.green].enumerated() {
                box(8 + CGFloat(i) * 8, 9, 5.5, 5.5, 3, light)
            }
            for i in 0..<5 {
                let y = 27 + CGFloat(i) * 14
                if y > h - 10 { break }
                if i == 0 { box(5, y - 3, rail - 10, 11, 3, ink.opacity(0.085)) }
                box(9, y, 5, 5, 1.8, (kind == .writing ? Color.orange : Color.blue).opacity(i == 0 ? 0.93 : 0.5))
                box(17, y + 1, max(4, rail - 25 - CGFloat(i % 3) * 3), 3, 1.5, ink.opacity(0.24))
            }
            let x = rail + 13
            let width = w - x - 13
            if kind == .writing {
                box(x, 15, width * 0.52, 6, 2.5, ink.opacity(0.66))
                box(x, 29, width * 0.34, 3, 1.4, .orange.opacity(0.78))
                for i in 0..<8 {
                    let y = 44 + CGFloat(i) * 10 + (i >= 4 ? 7 : 0)
                    if y >= h - 10 { break }
                    let fraction: CGFloat = [1, 0.88, 0.95, 0.55, 0.86, 1, 0.72, 0.33][i]
                    box(x, y, width * fraction, 3.5, 1.75, ink.opacity(night ? 0.32 : 0.16))
                }
            } else {
                box(x, 14, width * 0.4, 6, 2.5, ink.opacity(0.68))
                let tileWidth = (width - 6) / 2
                let tileHeight = (h - 46) / 2
                let paints: [[Color]] = [[.orange, .pink], [.cyan, .blue], [.mint, .teal], [.purple, .indigo]]
                for i in 0..<4 {
                    let x0 = x + CGFloat(i % 2) * (tileWidth + 6)
                    let y = 28 + CGFloat(i / 2) * (tileHeight + 6)
                    let rect = CGRect(x: x0, y: y, width: tileWidth, height: tileHeight)
                    let tile = Path(roundedRect: rect, cornerRadius: 4.5)
                    let paint = Gradient(colors: [paints[i][0].opacity(0.56), paints[i][1]])
                    context.fill(
                        tile,
                        with: .linearGradient(
                            paint, startPoint: .init(x: rect.midX, y: y),
                            endPoint: .init(x: rect.midX, y: rect.maxY)))
                    context.drawLayer { layer in
                        layer.clip(to: tile)
                        let sun = CGRect(
                            x: rect.minX + tileWidth * 0.64, y: y + tileHeight * 0.21,
                            width: tileHeight * 0.29, height: tileHeight * 0.29)
                        layer.fill(Path(ellipseIn: sun), with: .color(.white.opacity(0.75)))
                        var path = Path()
                        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                        path.addLine(to: CGPoint(x: rect.minX + tileWidth * 0.37, y: rect.minY + tileHeight * 0.4))
                        path.addLine(to: CGPoint(x: rect.midX + 5, y: rect.midY + 5))
                        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + tileHeight * 0.53))
                        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                        path.closeSubpath()
                        layer.fill(path, with: .color(.black.opacity(0.14)))
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.32)))
        .shadow(color: Color.black.opacity(0.26), radius: 10, y: 6)
    }
}
