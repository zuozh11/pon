import SwiftUI

#if DEBUG || ISLE_LAB
// Legacy showcase and guide copy. The settings player uses DemoKind.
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
            (L10n.text("gestures.key.shake"), L10n.text("gestures.lesson.quick.shake"))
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
#endif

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
