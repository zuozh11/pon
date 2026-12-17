import SwiftUI

/// A single, scrubbable illustration. The setup panel owns playback and interaction.
struct SetupArtwork: View, Animatable {
    enum Scene: Equatable { case access, input, previews, ready }

    let scene: Scene
    nonisolated var phase: Double
    let title: String
    @Environment(\.colorScheme) private var scheme
    private var night: Bool { scheme == .dark }
    private var gold: Color { Tint.pull.fill }

    nonisolated var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }

    private func progress(_ start: Double, _ end: Double) -> Double {
        let t = min(1, max(0, (phase - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                IsleLandscape(night: night)
                ZStack {
                    switch scene {
                    case .access, .input: permission
                    case .previews: previews
                    case .ready: desktop
                    }
                }
                .frame(width: 456, height: 202)
                .scaleEffect(min(size.width / 456, size.height / 202))
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .frame(idealWidth: 456, idealHeight: 202)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var permission: some View {
        let drag = progress(0.09, 0.47)
        let travel = progress(0.49, 0.73)
        let click = progress(0.73, 0.79) - progress(0.79, 0.87)
        let leave = progress(0.86, 1)
        let x = 62 + 155 * drag
        let y = 119 - 10 * drag - 24 * sin(.pi * drag)
        let side = 67 - 33 * drag + 5 * sin(.pi * drag)
        return ZStack {
            HStack(spacing: 0) {
                sidebar
                Rectangle().fill(.primary.opacity(0.09)).frame(width: 1)
                settingsPane
            }
            .frame(width: 312, height: 152)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.36)))
            .shadow(color: .black.opacity(0.24), radius: 13, y: 8)
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            .position(x: 263, y: 101)

            Image(nsImage: UI.icon).resizable().interpolation(.high)
                .frame(width: side, height: side)
                .rotationEffect(.degrees(-7 * sin(.pi * drag)))
                .shadow(color: .black.opacity(0.25 * (1 - drag)), radius: 6, y: 5)
                .position(x: x, y: y)

            pointer
                .scaleEffect(1 - 0.15 * click, anchor: .topLeading)
                .opacity(1 - leave)
                .position(
                    x: x + 18 + 149 * travel + 14 * leave,
                    y: y + 20 - 6 * travel + 14 * sin(.pi * travel) + 16 * leave)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                ForEach([Color.red, .orange, .green], id: \.self) { color in
                    Circle().fill(color.gradient).frame(width: 7, height: 7)
                }
                Spacer()
            }.padding(.leading, 6).frame(height: 20)
            Image(systemName: "magnifyingglass").font(.system(size: 8, weight: .medium))
                .foregroundStyle(.secondary).padding(.leading, 5)
                .frame(width: 62, height: 15, alignment: .leading)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                .padding(.bottom, 3)
            sidebarItem("wifi", .blue)
            sidebarItem("gearshape.fill", .gray)
            sidebarItem("hand.raised.fill", .blue, selected: true)
            sidebarItem("keyboard.fill", .indigo)
        }
        .padding(.horizontal, 6)
        .frame(width: 75, height: 152)
        .background(Color(white: night ? 0.16 : 0.94).opacity(0.95))
    }

    private func sidebarItem(_ symbol: String, _ color: Color, selected: Bool = false) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 8, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 14, height: 14)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 4))
            Capsule().fill(.primary.opacity(selected ? 0.33 : 0.15)).frame(height: 4)
        }
        .padding(.horizontal, 5).frame(height: 20)
        .background(.primary.opacity(selected ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 6))
    }

    private var settingsPane: some View {
        let highlight = progress(0.17, 0.36) - progress(0.46, 0.61)
        return ZStack(alignment: .topLeading) {
            Color(white: night ? 0.205 : 0.975)
            HStack(spacing: 7) {
                Image(systemName: scene == .access ? "accessibility" : "keyboard")
                    .foregroundStyle(.secondary).font(.system(size: 14, weight: .medium))
                Text(title).font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.78)
            }.frame(width: 210, alignment: .leading).position(x: 118, y: 23)
            VStack(alignment: .leading, spacing: 5) {
                Capsule().frame(width: 185, height: 4)
                Capsule().frame(width: 119, height: 4)
            }
            .foregroundStyle(.primary.opacity(0.13)).offset(x: 14, y: 41)
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(white: night ? 0.265 : 1))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1)))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(gold.opacity(highlight), lineWidth: 2))
                RoundedRectangle(cornerRadius: 7)
                    .stroke(.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .frame(width: 27, height: 27).opacity(1 - progress(0.37, 0.46))
                    .position(x: 21, y: 22)
                Text(L10n.brand).font(.system(size: 14, weight: .semibold))
                    .frame(width: 100, alignment: .leading).position(x: 93, y: 22)
                permissionSwitch.position(x: 182, y: 22)
            }.frame(width: 210, height: 44).position(x: 118, y: 84)
            HStack(spacing: 8) {
                Image(systemName: "plus")
                SwiftUI.Divider().frame(height: 10)
                Image(systemName: "minus").opacity(0.55)
            }
            .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 7).frame(height: 18)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 5))
            .offset(x: 13, y: 116)
        }
        .frame(width: 236, height: 152)
    }

    private var permissionSwitch: some View {
        let on = progress(0.77, 0.89)
        let ripple = progress(0.77, 0.99)
        return Capsule()
            .fill(.primary.opacity(0.22))
            .overlay(Capsule().fill(gold.gradient).opacity(on))
            .frame(width: 36, height: 22)
            .overlay {
                Circle().fill(.white)
                    .overlay(Circle().fill(Tint.graphite).opacity(on))
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.23), radius: 1.5, y: 1)
                    .offset(x: -7 + 14 * on)
            }
            .overlay {
                Capsule().stroke(gold.opacity(sin(.pi * ripple) * 0.8), lineWidth: 1.5)
                    .scaleEffect(1 + 0.65 * ripple)
            }
    }

    private var previews: some View {
        HStack(spacing: 14) {
            preview(.writing, reveal: progress(0.09, 0.78))
            preview(.gallery, reveal: progress(0.22, 0.91))
        }
        .padding(14)
        .background(Color(white: 0.08).opacity(0.85), in: RoundedRectangle(cornerRadius: 21))
        .overlay(RoundedRectangle(cornerRadius: 21).strokeBorder(.white.opacity(0.25)))
        .shadow(color: .black.opacity(0.28), radius: 14, y: 8)
    }

    private func preview(_ kind: MiniWindow.Kind, reveal: Double) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11).fill(.white.opacity(0.08 * (1 - reveal)))
            MiniWindow(kind: kind, night: night)
                .frame(width: 148, height: 108)
                .scaleEffect(0.68 + 0.32 * reveal)
                .opacity(min(1, 1.5 * reveal))
                .offset(y: -6 * reveal)
            ZStack {
                if kind == .writing {
                    VStack(spacing: 0) {
                        Rectangle().fill(gold.gradient).frame(height: 15)
                        ForEach(0..<3, id: \.self) { _ in
                            Rectangle().fill(Tint.graphite.opacity(0.18)).frame(height: 1)
                                .padding(.horizontal, 7).padding(.top, 9)
                        }
                        Spacer(minLength: 0)
                    }
                } else {
                    ForEach(0..<8, id: \.self) { index in
                        Capsule().fill(
                            Color(hue: Double(index) / 8, saturation: 0.78, brightness: 0.97).opacity(0.8)
                        )
                        .frame(width: 11, height: 19).offset(y: -11)
                        .rotationEffect(.degrees(Double(index) * 45))
                    }
                }
            }
            .frame(width: 54, height: 54)
            .background(.white)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .shadow(color: .black.opacity(0.34), radius: 5, y: 3)
            .scaleEffect(1 - 0.46 * reveal)
            .offset(y: 46 * reveal)
        }
        .frame(width: 148, height: 120)
    }

    private var desktop: some View {
        let drag = progress(0.1, 0.51)
        let snap = progress(0.59, 0.89)
        let hint = progress(0.38, 0.52) - progress(0.6, 0.84)
        let x = 192 - 184 * drag
        let y = 93 + 8 * drag - 12 * sin(.pi * drag)
        return ZStack {
            MiniWindow(kind: .gallery, night: night)
                .frame(width: 200, height: 156)
                .position(x: 333, y: 101)
            RoundedRectangle(cornerRadius: 11)
                .fill(gold.opacity(0.23))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(gold, lineWidth: 2))
                .frame(width: 200, height: 156).scaleEffect(0.9 + 0.1 * hint)
                .opacity(hint).position(x: 123, y: 101)
            MiniWindow(kind: .writing, night: night)
                .frame(width: 192 + 8 * snap, height: 131 + 25 * snap)
                .position(x: x + 115 * snap, y: y)
            Capsule().fill(.white).frame(width: 3, height: 26).shadow(radius: 2).opacity(snap)
            Image(systemName: "control").font(.system(size: 15, weight: .bold))
                .foregroundStyle(Tint.graphite).frame(width: 30, height: 25)
                .background(gold, in: RoundedRectangle(cornerRadius: 7))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                .position(x: x + 37, y: y + 31).opacity(1 - snap)
            pointer.position(x: x + 8, y: y + 11).opacity(1 - snap)
        }
    }

    private var pointer: some View {
        let arrow = Path { path in
            path.addLines([
                CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 18), CGPoint(x: 5.5, y: 14),
                CGPoint(x: 9, y: 22), CGPoint(x: 13, y: 20), CGPoint(x: 9.5, y: 13),
                CGPoint(x: 16, y: 13),
            ])
            path.closeSubpath()
        }
        return arrow.fill(.black)
            .overlay(arrow.stroke(.white, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round)))
            .frame(width: 17, height: 23)
            .shadow(color: .black.opacity(0.38), radius: 2, y: 1)
    }
}
