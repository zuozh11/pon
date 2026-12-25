import CoreGraphics
import Foundation

package enum Tile: CaseIterable, Sendable {
    case left, right, top, bottom, tl, tr, bl, br, full, first, middle, last, leading, trailing

    package static let halves: [Tile] = [.left, .right]
    package static let wideLeft: [Tile] = [.leading, .last]
    package static let quarters: [Tile] = [.tl, .bl, .tr, .br]

    package static let defaultGap = 10.0
    package static let defaultMargin = 10.0

    package func frame(_ area: CGRect) -> CGRect {
        frame(area, gap: Self.defaultGap, margin: Self.defaultMargin)
    }

    package func frame(_ area: CGRect, preview: Bool = false, gap: CGFloat, margin: CGFloat? = nil) -> CGRect {
        let outer = margin ?? gap
        let w = area.width
        let h = area.height
        let a = floor(w / 3)
        let b = floor(2 * w / 3)
        var l: CGFloat = 0
        var t: CGFloat = 0
        var r = w
        var d = h
        switch self {
        case .left, .tl, .bl: r = floor(w / 2)
        case .right, .tr, .br: l = floor(w / 2)
        case .first: r = a
        case .last: l = w - a
        case .middle:
            l = a
            r = preview ? w - a : b
        case .leading: r = b
        case .trailing: l = w - b
        default: break
        }
        switch self {
        case .top, .tl, .tr: d = floor(h / 2)
        case .bottom, .bl, .br: t = floor(h / 2)
        default: break
        }
        let inner: CGFloat = preview ? gap : gap / 2
        l += l == 0 ? outer : (preview && self == .right ? 0 : inner)
        r -= r == w ? outer : inner
        t += t == 0 ? outer : (preview && self == .bottom ? 0 : inner)
        d -= d == h ? outer : (preview && self == .top ? 0 : inner)
        return CGRect(x: area.minX + l, y: area.minY + t, width: r - l, height: d - t)
    }
}
