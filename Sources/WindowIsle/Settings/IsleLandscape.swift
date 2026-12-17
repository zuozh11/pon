import SwiftUI

struct IsleLandscape: View {
    var night: Bool

    var body: some View {
        Canvas(opaque: true) { context, size in
            guard size.width > 0, size.height > 0 else { return }
            // Stretch the coast to the frame, but keep the sun and moon round.
            let sx = size.width / 640
            let sy = size.height / 240
            context.scaleBy(x: sx, y: sy)
            let scene = IslandScene(night: night)
            scene.sky(&context, aspect: sy / sx)
            scene.sea(&context)
            scene.coast(&context)
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct IslandScene {
    let night: Bool

    private func tint(_ day: UInt32, _ dark: UInt32, _ opacity: Double = 1) -> Color {
        let rgb = night ? dark : day
        return Color(
            .sRGB, red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
            blue: Double(rgb & 255) / 255, opacity: opacity)
    }

    private func wash(
        _ colors: [Color], _ x: CGFloat, _ y: CGFloat,
        _ endX: CGFloat, _ endY: CGFloat
    ) -> GraphicsContext.Shading {
        .linearGradient(
            Gradient(colors: colors), startPoint: CGPoint(x: x, y: y),
            endPoint: CGPoint(x: endX, y: endY))
    }

    private static let background = Path(CGRect(x: 0, y: 0, width: 640, height: 240))
    private static let seaBounds = Path(CGRect(x: 0, y: 144, width: 640, height: 96))

    func sky(_ g: inout GraphicsContext, aspect: CGFloat) {
        g.fill(
            Self.background,
            with: wash(
                [
                    tint(0xffd65a, 0x101323), tint(0xffe9a5, 0x242b46),
                    tint(0xffd085, 0x736073), tint(0xffa256, 0xf5a14a),
                ], 330, -5, 340, 147))
        g.fill(
            Self.background,
            with: .radialGradient(
                Gradient(colors: [
                    tint(0xfff4ae, 0xf9c34a), tint(0xffb94b, 0xb9883a, 0.68),
                    tint(0xff9064, 0x9a814d, 0.3), .clear,
                ]), center: CGPoint(x: 95, y: 115), startRadius: 19, endRadius: 266))

        if night {
            g.fill(Self.stars, with: .color(.white.opacity(0.78)))
        } else {
            g.fill(Self.birds, with: .color(tint(0x60412a, 0xffffff, 0.76)))
        }
        g.fill(
            Self.clouds,
            with: wash(
                [
                    tint(0xfffadd, 0xead4b5, 0.7), .clear,
                    tint(0xffdacd, 0xb7b1c9, 0.5),
                ], 0, 0, 640, 0))
        var light = g
        let r = min(22, 19 * pow(aspect, 0.65), 42 * aspect)
        light.translateBy(x: 96, y: 60)
        light.scaleBy(x: r, y: r / aspect)
        light.fill(
            Path(CGRect(x: -5, y: -5, width: 10, height: 10)),
            with: .radialGradient(
                Gradient(colors: [tint(0xfff2a3, 0xfff3be, 0.78), tint(0xffd074, 0xf3c675, 0.26), .clear]),
                center: .zero, startRadius: 0, endRadius: 5))
        light.fill(
            night ? Self.moon : Self.sun,
            with: wash(
                [
                    tint(0xfffffa, 0xfffef3), tint(0xfffbd0, 0xffd666),
                ], 0, -0.4, 0, 1))
    }

    private static let sun = Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2))
    private static let moon = Path(-0.15, -0.989) { p in
        p.curve(-1.43, -0.79, -1.2, 1, 0, 1)
        p.curve(0.48, 1, 0.85, 0.68, 0.97, 0.25)
        p.curve(0.17, 0.49, -0.28, -0.28, -0.15, -0.989)
    }

    private static let stars = Path { p in
        var seed: UInt32 = 432
        for i in 0..<94 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let x = CGFloat(seed % 640)
            let y = CGFloat((seed >> 16) % 101)
            guard abs(x - 96) > 26 || abs(y - 60) > 36 else { continue }
            let d: CGFloat = i % 9 == 0 ? 1.65 : (i % 3 == 0 ? 1.1 : 0.72)
            p.addEllipse(in: CGRect(x: x, y: y, width: d, height: d))
        }
    }

    private static let birds = Path(145, 41) { p in
        p.curve(149, 40, 149, 41, 151, 42)
        p.curve(153, 39, 156, 37, 160, 37)
        p.curve(155, 39, 154, 40, 151, 44)
        p.curve(149, 42, 148, 42, 145, 41)
        p.move(163, 50)
        p.curve(166, 49, 167, 50, 168, 51)
        p.curve(169, 49, 171, 49, 173, 49)
        p.line(168, 52.5)
        p.move(181, 35)
        p.line(185, 36)
        p.line(189, 33)
        p.line(185, 37.5)
    }

    private static let clouds = Path(0, 38) { p in
        p.curve(20, 36, 32, 43, 67, 46)
        p.curve(45, 47, 21, 43, 0, 44)
        p.move(0, 74)
        p.curve(16, 73, 29, 78, 83, 78)
        p.curve(49, 82, 19, 78, 0, 81)
        p.move(105, 92)
        p.curve(156, 90, 182, 75, 216, 79)
        p.curve(246, 82, 254, 70, 306, 72)
        p.curve(258, 75, 220, 92, 105, 92)
        p.move(146, 58)
        p.curve(190, 57, 221, 38, 273, 39)
        p.curve(233, 41, 205, 58, 146, 58)
        p.move(348, 87)
        p.curve(480, 85, 552, 21, 640, 24)
        p.line(640, 38)
        p.curve(574, 31, 470, 93, 348, 87)
        p.move(459, 44)
        p.curve(524, 30, 555, 9, 606, 6)
        p.curve(562, 12, 523, 35, 459, 44)
    }

    func sea(_ g: inout GraphicsContext) {
        g.fill(
            Self.seaBounds,
            with: wash(
                [
                    tint(0xffe49f, 0xc68c52), tint(0xa9afb1, 0x675865),
                    tint(0x61a3b4, 0x304260), tint(0x286889, 0x11192e),
                ], 0, 144, 0, 240))
        g.fill(
            Self.seaBounds,
            with: .radialGradient(
                Gradient(colors: [
                    tint(0xfffebf, 0xffe486), tint(0xffca68, 0xf5b84e, 0.82),
                    tint(0xffa660, 0xeba562, 0.33), .clear,
                ]), center: CGPoint(x: 96, y: 144), startRadius: 2, endRadius: 135))
        g.fill(
            Self.shadows,
            with: wash(
                [
                    tint(0x6b5161, 0x201b34, 0.8),
                    tint(0x425572, 0x343044, 0.1),
                ], 0, 148, 0, 218))
        g.fill(
            Self.ripples,
            with: wash(
                [
                    tint(0xfff9ce, 0xffe897, 0.54),
                    tint(0xe9fffb, 0x89b4c9, 0.2),
                ], 0, 146, 0, 228))
        g.fill(
            Self.glitter,
            with: wash(
                [
                    tint(0xffffdd, 0xfff6cf),
                    tint(0xfff39b, 0xffc735, 0.4),
                ], 0, 144, 0, 219))
        g.fill(
            Self.swell,
            with: wash(
                [tint(0x345e80, 0x192738), tint(0x6cc5c4, 0x35516d)],
                116, 221, 545, 178))
        g.stroke(
            Self.swell,
            with: wash(
                [.clear, tint(0xecffda, 0x8fabc2, 0.85), .clear],
                136, 0, 597, 0), lineWidth: 1.35)
        g.fill(
            Self.breaker,
            with: wash(
                [
                    tint(0xa2ded1, 0x3e647a), tint(0x387592, 0x1c344b),
                    tint(0x25394b, 0x0d1224),
                ], 320, 190, 324, 266))
        g.stroke(
            Self.breaker,
            with: wash(
                [
                    tint(0xfffecb, 0x8fbbcc, 0.9), .clear,
                    tint(0xfff1c7, 0xb4c9d3, 0.78),
                ], 0, 0, 640, 0), lineWidth: 1.25)
    }

    private static let shadows = Path(640, 148) { p in
        p.line(358, 148)
        p.line(478, 153)
        p.line(446, 154)
        p.curve(495, 155, 492, 164, 565, 164)
        p.line(514, 166)
        p.curve(604, 174, 559, 183, 640, 194)
        p.move(387, 155)
        p.line(426, 155)
        p.line(406, 157)
        p.line(419, 158)
        p.line(401, 161)
        p.line(410, 162)
        p.line(393, 161)
        p.line(401, 159)
        p.line(390, 158)
        p.line(398, 157)
        p.move(0, 151)
        p.line(85, 151)
        p.line(35, 156)
        p.line(58, 157)
        p.curve(9, 164, 24, 178, 0, 179)
    }

    private static let ripples = Path { p in
        var seed: UInt32 = 789
        for _ in 0..<112 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let x = CGFloat(seed % 660) - 20
            let t = CGFloat((seed >> 16) % 100) / 100
            let w = CGFloat(seed % 34 + 6)
            let y = 145 + t * t * 80
            p.move(x, y)
            p.curve(x + w * 0.5, y - t - 0.2, x + w * 0.6, y - t, x + w, y)
            p.curve(x + w * 0.5, y + t + 0.5, x + w * 0.4, y, x, y)
        }
    }

    private static let glitter = Path { p in
        for i in 0..<46 {
            let t = CGFloat(i) / 46
            let x = 96 + sin(CGFloat(i) * 4.3) * (9 + t * 29)
            let y = 145 + t * t * 72
            let w = (0.8 + cos(CGFloat(i) * 3.7) * 0.6) * (8 + t * 8)
            p.move(x - w, y)
            p.curve(x, y - t - 0.8, x, y - t, x + w, y)
            p.curve(x, y + t + 1, x, y + t, x - w, y)
        }
    }

    private static let swell = Path(0, 192) { p in
        p.curve(179, 218, 235, 223, 381, 198)
        p.curve(498, 178, 550, 199, 640, 188)
        p.line(642, 188)
        p.line(642, 242)
        p.line(-2, 242)
    }

    private static let breaker = Path(0, 210) { p in
        p.curve(110, 192, 227, 245, 425, 219)
        p.curve(507, 208, 551, 180, 640, 179)
        p.line(642, 179)
        p.line(642, 242)
        p.line(-2, 242)
    }

    func coast(_ g: inout GraphicsContext) {
        g.fill(
            Self.peaks,
            with: wash(
                [
                    tint(0xffb663, 0xb27e49), tint(0xbf7770, 0x5d5368),
                    tint(0x695969, 0x3f3954),
                ], 53, 0, 586, 0))
        g.fill(
            Self.ridge,
            with: wash(
                [
                    tint(0x5e4b5a, 0x171a2d), tint(0xad7262, 0x38374a),
                    tint(0xf0a564, 0x97744e),
                ], 342, 84, 328, 146))
        g.fill(
            Self.headland,
            with: wash(
                [
                    tint(0x513c3e, 0x0f1323), tint(0x313449, 0x162336),
                    tint(0x37546b, 0x2f3746),
                ], 548, 52, 561, 159))
        g.fill(
            Self.faces,
            with: wash(
                [
                    tint(0xffd075, 0xfbb445), tint(0xb26b49, 0x815138),
                    tint(0x635361, 0x413743),
                ], 557, 47, 583, 133))
        g.fill(Self.rockShadows, with: wash([tint(0x1e1928, 0x080b13, 0.66), .clear], 578, 67, 589, 144))
        g.fill(
            Self.foreground,
            with: wash(
                [tint(0x1c1b24, 0x080a12), tint(0x292b39, 0x111526)],
                0, 87, 0, 165))
    }

    private static let peaks = Path(0, 85) { p in
        p.curve(14, 89, 19, 97, 25, 97)
        p.line(37, 97)
        p.curve(53, 101, 55, 114, 68, 118)
        p.curve(98, 128, 84, 134, 126, 137)
        p.curve(162, 138, 167, 110, 202, 115)
        p.curve(222, 118, 223, 125, 243, 124)
        p.curve(262, 124, 259, 113, 274, 111)
        p.curve(288, 109, 288, 96, 303, 101)
        p.curve(356, 118, 350, 81, 392, 87)
        p.curve(417, 92, 476, 37, 494, 49)
        p.curve(510, 61, 512, 53, 530, 70)
        p.line(640, 87)
        p.line(640, 144)
        p.line(0, 144)
    }

    private static let ridge = Path(0, 96) { p in
        p.curve(42, 106, 21, 130, 75, 142)
        p.line(79, 145)
        p.line(0, 145)
        p.move(134, 145)
        p.curve(154, 137, 172, 145, 188, 136)
        p.curve(223, 117, 242, 148, 284, 128)
        p.curve(319, 111, 324, 125, 375, 107)
        p.curve(404, 97, 410, 82, 426, 81)
        p.curve(444, 79, 451, 64, 463, 74)
        p.curve(490, 82, 489, 114, 559, 107)
        p.line(640, 117)
        p.line(640, 145)
    }

    // The sunlit facets and the shadow side share the same ridgeline.
    private static let cliff = Path(392, 130) { p in
        p.curve(425, 118, 450, 132, 475, 111)
        p.line(489, 108)
        p.line(498, 96)
        p.line(513, 91)
        p.curve(528, 82, 524, 62, 544, 61)
        p.line(554, 46)
        p.line(571, 42)
        p.curve(588, 41, 583, 27, 613, 30)
        p.line(640, 20)
    }

    private static let headland = Path { p in
        p.addPath(cliff)
        p.line(640, 151)
        p.line(310, 148)
        p.curve(333, 140, 352, 146, 392, 130)
    }

    private static let faces = Path { p in
        p.addPath(cliff)
        p.line(610, 37)
        p.line(601, 36)
        p.line(590, 47)
        p.line(578, 50)
        p.line(568, 70)
        p.line(572, 53)
        p.line(562, 55)
        p.line(551, 81)
        p.line(537, 89)
        p.line(526, 107)
        p.line(546, 65)
        p.line(532, 73)
        p.curve(517, 104, 510, 109, 487, 115)
        p.line(498, 104)
        p.line(482, 114)
        p.curve(456, 135, 431, 121, 392, 130)
    }

    private static let rockShadows = Path(568, 70) { p in
        p.line(578, 50)
        p.line(590, 47)
        p.line(601, 36)
        p.line(597, 64)
        p.line(590, 79)
        p.line(592, 63)
        p.curve(574, 88, 585, 106, 538, 131)
        p.line(563, 103)
        p.move(537, 89)
        p.line(551, 81)
        p.line(562, 55)
        p.line(552, 95)
        p.line(511, 129)
        p.move(482, 114)
        p.line(498, 104)
        p.line(464, 132)
    }

    private static let cypress = Path(0, 2) { p in
        p.curve(-1, -6, 2, -8, -5, -13)
        p.line(-12, -14)
        p.line(-8, -16)
        p.curve(-16, -17, -14, -15, -17, -18)
        p.line(-21, -18)
        p.curve(-19, -23, -13, -21, -11, -24)
        p.curve(-8, -26, 0, -26, 2, -23)
        p.line(8, -21)
        p.curve(9, -18, 1, -20, 0, -17)
        p.line(-5, -17)
        p.line(1, -10)
        p.line(4, -14)
        p.curve(6, -17, 13, -15, 14, -13)
        p.line(7, -12)
        p.line(3, -9)
        p.line(2, 2)
    }

    private static let foreground = Path(0, 108) { p in
        p.curve(27, 116, 20, 127, 41, 130)
        p.line(48, 141)
        p.line(59, 145)
        p.line(61, 149)
        p.line(74, 152)
        p.line(0, 154)
        p.move(387, 155)
        p.line(397, 152)
        p.line(402, 146)
        p.line(410, 144)
        p.line(414, 152)
        p.line(426, 155)
        p.move(441, 154)
        p.line(449, 151)
        p.line(461, 151)
        p.line(468, 146)
        p.curve(512, 146, 512, 119, 548, 116)
        p.line(556, 110)
        p.curve(582, 109, 576, 82, 604, 84)
        p.line(617, 81)
        p.line(640, 64)
        p.line(640, 159)
        p.closeSubpath()
        for (x, y, scale): (CGFloat, CGFloat, CGFloat) in [
            (9, 113, 0.83), (23, 124, 0.4),
            (557, 111, 0.36), (568, 108, 0.52), (594, 88, 0.95),
            (604, 86, 0.69), (623, 80, 0.51), (636, 72, 1.34),
        ] {
            p.addPath(cypress, transform: CGAffineTransform(translationX: x, y: y).scaledBy(x: scale, y: scale))
        }
    }
}

extension Path {
    fileprivate init(_ x: CGFloat, _ y: CGFloat, _ draw: (inout Path) -> Void) {
        self.init()
        move(x, y)
        draw(&self)
    }

    fileprivate mutating func move(_ x: CGFloat, _ y: CGFloat) {
        move(to: CGPoint(x: x, y: y))
    }

    fileprivate mutating func line(_ x: CGFloat, _ y: CGFloat) {
        addLine(to: CGPoint(x: x, y: y))
    }

    fileprivate mutating func curve(
        _ ax: CGFloat, _ ay: CGFloat, _ bx: CGFloat, _ by: CGFloat,
        _ x: CGFloat, _ y: CGFloat
    ) {
        addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: ax, y: ay), control2: CGPoint(x: bx, y: by))
    }
}
