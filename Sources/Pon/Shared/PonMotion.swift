import AppKit

private func smooth(_ fraction: CGFloat) -> CGFloat {
    let t = min(1, max(0, fraction))
    return t * t * (3 - 2 * t)
}

enum PonApproach {
    static let range: CGFloat = 100
}

/// Pon-10's impact, in points around the grip center, positive Y down.
struct PonMotion {
    static let gripWidth: CGFloat = 7
    static let duration: TimeInterval = 0.60
    static let smokeTailEnd: TimeInterval = 0.1
    let opacity: CGFloat
    let accent: CGFloat
    let bar: CGRect
    let dot: CGRect
    let dotOpacity: CGFloat
    let smoke: [PonSmoke]

    init(elapsed: TimeInterval) {
        let milliseconds = CGFloat(elapsed) * 1000
        // Start on the first visible cloud sample, including one-tick contacts.
        smoke = PonSmoke.samples(at: milliseconds + 24)
        let t = max(0, milliseconds - 24)
        let a = 1 - exp(-t / 35)
        let b = 1 - smooth((t - 60) / 422)
        let spring = 1 - exp(-t / 55) * cos(t / 46)
        let recoil = sin(t / 38) * exp(-t / 115)
        let rise = smooth(t / 38)
        opacity = 1
        accent = b * rise
        // Blend into the resting grip over the last third.
        let width = 6 * (1 + 0.52 * b * a - 0.25 * recoil)
        let height = 52 * spring * (1 - 0.28 * b) + 11 * recoil
        let y = -8 * a * b - 3 * recoil - 11 * exp(-t / 29)
        let settle = rise * (1 - smooth((t - 360) / 210))
        let w = Self.gripWidth + (width - Self.gripWidth) * settle
        let h = 50 + (height - 50) * settle
        bar = CGRect(x: -w / 2, y: y * settle - h / 2, width: w, height: h)
        let r = 4 * a * (0.6 + 0.65 * b)
        dot = CGRect(x: -r, y: a * (13 + 12 * b) + 6 * recoil - r, width: 2 * r, height: 2 * r)
        dotOpacity = a * smooth((b - 0.22) / 0.32)
    }
}

/// The five keyframes, per-cloud timings and two SVG paths from Pon-05,
/// reused unchanged in Pon-10. The small streaks share the same timing curve.
struct PonSmoke {
    let point: CGPoint
    let width: CGFloat
    let angle: CGFloat
    let alpha: CGFloat
    let streak: Bool

    private static let clouds: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (35, -51, 35, 8), (61, -25, 48, 0), (58, 15, 44, 6), (31, 44, 32, 12),
        (84, -5, 20, 46), (57, 47, 15, 62), (63, -56, 13, 50),
    ]
    private static let keys: [(offset: CGFloat, travel: CGFloat, size: CGFloat, alpha: CGFloat)] = [
        (0, 0.03, 0.07, 0), (0.09, 0.31, 0.66, 1), (0.27, 0.67, 1.05, 1), (0.55, 0.88, 0.86, 0.96), (1, 1, 0.18, 0),
    ]

    private static func ease(_ x: CGFloat) -> CGFloat {
        // Invert x(t) for cubic-bezier(.2,.56,.38,1).
        var t = x
        for _ in 0..<4 {
            t -= (t * (0.6 + t * (-0.06 + t * 0.46)) - x) / (0.6 + t * (-0.12 + t * 1.38))
        }
        return t * (1.68 + t * (-0.36 - 0.32 * t))
    }

    static func samples(at time: CGFloat) -> [Self] {
        guard time >= 0, time < 470 else { return [] }
        var result = [Self]()
        result.reserveCapacity(20)
        func add(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ angle: CGFloat, _ phase: CGFloat, streak: Bool) {
            guard phase >= 0, let i = keys.lastIndex(where: { $0.offset <= phase }), i < keys.count - 1 else {
                return
            }
            let start = keys[i]
            let end = keys[i + 1]
            let k = ease((phase - start.offset) / (end.offset - start.offset))
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + k * (b - a) }
            let d = mix(start.travel, end.travel)
            let drift: CGFloat = i == 3 ? mix(2, streak ? 2 : 13) : (i == 2 ? k * 2 : 0)
            result.append(
                Self(
                    point: CGPoint(x: x * d, y: y * d - drift), width: size * mix(start.size, end.size),
                    angle: angle + (streak ? 0 : d * 24 * .pi / 180),
                    alpha: mix(start.alpha, end.alpha), streak: streak))
        }
        for s: CGFloat in [-1, 1] {
            for (i, cloud) in clouds.enumerated() {
                let (x, y, w, delay) = cloud
                let angle = s * CGFloat(i * 49 - 38) * .pi / 180
                add(
                    x * s, y + (s > 0 ? 5 : -4), w, angle, (time - delay) / CGFloat(350 + i % 3 * 24), streak: false
                )
            }
            for a: CGFloat in [-0.64, 0.04, 0.64] {
                let theta = a + s * 0.11
                add(s * 103 * cos(theta), 92 * sin(theta), 19, s * theta, time / 225, streak: true)
            }
        }
        return result
    }
}

struct PonDrawing {
    let c: CGContext

    static func draw(in context: CGContext, elapsed: TimeInterval, smokeOnly: Bool = false) {
        let painter = Self(c: context)
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setShadow(offset: .zero, blur: 2.7, color: CGColor(gray: 0, alpha: 0.26))
        if smokeOnly {
            let fade = 1 - smooth((elapsed / PonMotion.smokeTailEnd - 0.5) * 2)
            if fade > 0 { painter.clouds(PonMotion(elapsed: elapsed).smoke, remaining: fade) }
        } else {
            painter.burst(elapsed)
        }
    }

    private func ink(_ weight: CGFloat, alpha: CGFloat = 1) {
        let white = NSColor(white: 241.0 / 255, alpha: 1)
        let color = white.blended(withFraction: weight, of: NSColor.ponYellow)?.cgColor ?? NSColor.ponYellow.cgColor
        c.setFillColor(color)
        c.setStrokeColor(color)
        c.setAlpha(alpha)
    }

    private func capsule(_ rect: CGRect) {
        guard rect.width > 0 && rect.height > 0 else { return }
        let r = min(rect.width, rect.height) / 2
        c.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        c.fillPath()
    }

    private func burst(_ time: TimeInterval) {
        let sample = PonMotion(elapsed: time)
        if !sample.smoke.isEmpty { clouds(sample.smoke) }
        ink(sample.accent, alpha: sample.opacity)
        capsule(sample.bar)
        c.setAlpha(sample.dotOpacity)
        capsule(sample.dot)
        c.setFillColor(CGColor(gray: 0, alpha: 0.42))
        c.setAlpha(smooth((time - 0.42) / 0.16))
        capsule(CGRect(x: -0.75, y: sample.bar.midY - 8, width: 1.5, height: 16))
    }

    // Composite the two immutable paths once at 2× like the source SVG.
    private static let puff: CGImage? = {
        guard
            let bitmap = CGContext(
                data: nil, width: 128, height: 112, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        bitmap.scaleBy(x: 2, y: 2)
        // Exact 64 × 56 two-tone SVG from the approved smoke.
        let base = CGMutablePath()
        let top = CGMutablePath()
        base.move(to: .init(x: 12, y: 42))
        base.addCurve(to: .init(x: 16, y: 17), control1: .init(x: -3, y: 36), control2: .init(x: 2, y: 17))
        base.addCurve(to: .init(x: 48, y: 15), control1: .init(x: 19, y: 0), control2: .init(x: 43, y: -1))
        base.addCurve(to: .init(x: 53, y: 42), control1: .init(x: 65, y: 13), control2: .init(x: 68, y: 38))
        base.addCurve(to: .init(x: 26, y: 50), control1: .init(x: 49, y: 55), control2: .init(x: 34, y: 56))
        base.addQuadCurve(to: .init(x: 12, y: 42), control: .init(x: 15, y: 54))
        top.move(to: .init(x: 10, y: 39))
        top.addCurve(to: .init(x: 18, y: 17), control1: .init(x: -1, y: 31), control2: .init(x: 5, y: 16))
        top.addCurve(to: .init(x: 47, y: 17), control1: .init(x: 20, y: 1), control2: .init(x: 43, y: 1))
        top.addCurve(to: .init(x: 53, y: 38), control1: .init(x: 62, y: 13), control2: .init(x: 67, y: 34))
        top.addQuadCurve(to: .init(x: 42, y: 37), control: .init(x: 46, y: 40))
        top.addQuadCurve(to: .init(x: 23, y: 43), control: .init(x: 35, y: 50))
        top.addQuadCurve(to: .init(x: 10, y: 39), control: .init(x: 13, y: 47))
        let shade = CGColor(srgbRed: 225 / 255, green: 220 / 255, blue: 241 / 255, alpha: 1)
        let highlight = CGColor(srgbRed: 1, green: 253 / 255, blue: 245 / 255, alpha: 1)
        bitmap.setShadow(offset: .zero, blur: 1, color: CGColor(gray: 0, alpha: 0.2))
        bitmap.setFillColor(shade)
        bitmap.addPath(base)
        bitmap.fillPath()
        bitmap.setShadow(offset: .zero, blur: 0, color: nil)
        bitmap.setFillColor(highlight)
        bitmap.addPath(top)
        bitmap.fillPath()
        return bitmap.makeImage()
    }()

    private func clouds(_ samples: [PonSmoke], remaining: CGFloat? = nil) {
        let bounds = CGRect(x: -32, y: -28, width: 64, height: 56)
        for item in samples.reversed() where remaining == nil || !item.streak {
            c.saveGState()
            c.translateBy(x: item.point.x, y: item.point.y)
            c.rotate(by: item.angle)
            if item.streak {
                ink(1, alpha: item.alpha)
                let height = 4 * item.width / 19
                capsule(CGRect(x: -item.width / 2, y: -height / 2, width: item.width, height: height))
            } else if let puff = Self.puff {
                c.scaleBy(x: item.width / 64, y: item.width / 64)
                c.setAlpha(item.alpha * (remaining ?? 1))
                c.setShadow(offset: .zero, blur: 0, color: nil)
                c.interpolationQuality = .medium
                c.draw(puff, in: bounds)
            }
            c.restoreGState()
        }
    }
}
