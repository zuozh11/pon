import CoreGraphics
import Foundation

/// Time-parametrized interpolation. Retargeting samples both position and
/// derivative, so a fast reversal never starts from the old destination.
struct FlightArc {
    let start: CGPoint
    let velocity: CGPoint
    let end: CGPoint
    let began: TimeInterval
    let duration: TimeInterval
    let lift: CGFloat

    init(start: CGPoint, velocity: CGPoint = .zero, end: CGPoint, at time: TimeInterval) {
        self.start = start
        self.velocity = velocity
        self.end = end
        began = time
        let distance = hypot(end.x - start.x, end.y - start.y)
        duration = min(0.215, 0.112 + distance * 0.00021)
        lift = min(29, distance * 0.19)
    }

    func sample(_ time: TimeInterval) -> (point: CGPoint, velocity: CGPoint) {
        let t = min(1, max(0, (time - began) / duration))
        let r = 1 - t
        let p = t * t * (3 - 2 * t)
        let dp = 6 * r * t / duration
        let v = duration * t * r * r
        let dv = r * (1 - 3 * t)
        let height = lift * 16 * t * t * r * r
        let dy = lift * 32 * t * r * (1 - 2 * t) / duration
        let point = CGPoint(
            x: start.x + (end.x - start.x) * p + v * velocity.x,
            y: start.y + (end.y - start.y) * p + v * velocity.y - height)
        let speed = CGPoint(
            x: (end.x - start.x) * dp + dv * velocity.x,
            y: (end.y - start.y) * dp + dv * velocity.y - dy)
        return (point, speed)
    }
}

struct PreviewSpring {
    static let duration: TimeInterval = 0.28
    struct Values {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var w: CGFloat = 0
        var h: CGFloat = 0
    }
    let from: CGRect
    let to: CGRect
    let time: TimeInterval
    let initial: Values

    init(from: CGRect, to: CGRect, at time: TimeInterval, velocity: Values = Values()) {
        self.from = from
        self.to = to
        self.time = time
        initial = velocity
    }

    func sample(_ now: TimeInterval) -> (rect: CGRect, velocity: Values) {
        let elapsed = max(0, now - time)
        if elapsed >= Self.duration { return (to, Values()) }
        let rate: Double = 35
        let decay = exp(-rate * elapsed)
        func value(_ prior: CGFloat, _ end: CGFloat, _ speed: CGFloat) -> (CGFloat, CGFloat) {
            let c = prior - end
            let m = speed + rate * c
            return (end + (c + m * elapsed) * decay, (speed - rate * m * elapsed) * decay)
        }
        let (x, dx) = value(from.midX, to.midX, initial.x)
        let (y, dy) = value(from.midY, to.midY, initial.y)
        let (width, dw) = value(from.width, to.width, initial.w)
        let (height, dh) = value(from.height, to.height, initial.h)
        return (
            CGRect(x: x - width / 2, y: y - height / 2, width: max(2, width), height: max(2, height)),
            Values(x: dx, y: dy, w: dw, h: dh)
        )
    }
}
