import SwiftUI

#if DEBUG || ISLE_LAB
// Legacy showcase and guide copy. Settings use the interactive desktop.
enum Lesson: CaseIterable {
    case partner, quick, mission

    var rawValue: String {
        switch self {
        case .partner: L10n.text("gestures.lesson.partner")
        case .quick: L10n.text("gestures.lesson.quick")
        case .mission: L10n.text("gestures.lesson.mission")
        }
    }

}
#endif

struct MiniWindow: View {
    enum Kind { case writing, gallery, calendar }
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
            if kind == .calendar {
                box(x, 15, width * 0.55, 6, 3, ink.opacity(0.68))
                box(x, 28, width * 0.35, 3, 1.5, .pink.opacity(0.74))
                let pitch = width / 7
                for day in 0..<35 {
                    let column = day % 7
                    let center = CGPoint(x: x + pitch * (CGFloat(column) + 0.5),
                                         y: 49 + CGFloat(day / 7) * (h - 65) / 4)
                    if day == 17 {
                        box(center.x - 7, center.y - 7, 14, 14, 7, .pink)
                    }
                    box(center.x - 2, center.y - 2, 4, 4, 2,
                        day == 17 ? .white : ink.opacity(column < 5 ? 0.5 : 0.2))
                }
            } else if kind == .writing {
                box(x, 15, width * 0.52, 6, 2.5, ink.opacity(0.66))
                box(x, 29, width * 0.34, 3, 1.4, .orange.opacity(0.78))
                let lines: [CGFloat] = [1, 0.88, 0.95, 0.55, 0.86, 1, 0.72, 0.33]
                for i in 0..<max(8, Int((h - 50) / 12)) {
                    let y = 44 + CGFloat(i) * 10 + CGFloat(i / 4) * 7
                    if y >= h - 10 { break }
                    let fraction = lines[i % lines.count]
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
                        let diameter = min(tileHeight * 0.29, tileWidth * 0.28)
                    let sun = CGRect(
                            x: rect.minX + tileWidth * 0.64, y: y + tileHeight * 0.21,
                            width: diameter, height: diameter)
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
