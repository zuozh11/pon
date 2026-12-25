import PonLayout
import SwiftUI

extension StudioScene {
    /// The guide uses the user's spacing and the same burst as the live seam.
    /// All timing is relative to the player's clock to allow pause and scrub.
    static func pon(at seconds: TimeInterval, gap: CGFloat) -> Self {
        func ease(_ from: Double, _ to: Double) -> CGFloat {
            let t = max(0, min(1, (seconds - from) / (to - from)))
            return t * t * (3 - 2 * t)
        }
        var scene = StudioScene()
        scene.floatingPair = true
        let parked = 1.72
        // Invert the approach's smoothstep so scrubbing and live playback
        // both start the burst at the first in-range frame.
        let fraction = 1 - min(1, (SplitSeam.maximumGap(gap) - gap) / 80)
        let contact = 0.4 + (parked - 0.4) * (0.5 - sin(asin(1 - 2 * Double(fraction)) / 3))
        let reach = ease(2.15, 2.7)
        let adjust = 72 * ease(2.85, 3.93)
        let distance = gap + 80 * (1 - ease(0.4, parked))
        let left = CGRect(x: 66 - gap / 2, y: 36, width: 235 + adjust, height: 168)
        let right = CGRect(x: left.maxX + distance, y: 36, width: 235 - adjust, height: 168)
        scene.windows = [Window(.writing, left), Window(.gallery, right)]
        let center = CGPoint(x: left.maxX + distance / 2, y: screen.midY)
        if distance <= SplitSeam.maximumGap(gap) {
            scene.handle = center
            let elapsed = max(0, seconds - contact)
            if elapsed < PonMotion.duration { scene.ponElapsed = elapsed }
        }
        scene.pressed = (0.40...2.08).contains(seconds) || (2.8...3.98).contains(seconds)
        let approach = ease(0.08, 0.40)
        let title = CGPoint(x: right.minX + 102 + 48 * (1 - approach), y: right.minY + 12 + 54 * (1 - approach))
        let away = ease(4.02, 4.42)
        scene.pointer = CGPoint(
            x: title.x + (center.x - title.x) * reach + 46 * away,
            y: title.y + (center.y - title.y) * reach + 12 * away)
        return scene
    }

    func floatingSeam(gap: CGFloat) -> SplitSeam? {
        guard floatingPair, windows.count == 2,
            let seam = SplitSeam(windows[0].frame, windows[1].frame, spacing: gap), seam.vertical
        else { return nil }
        return seam
    }

    mutating func checkContact(gap: CGFloat, time: TimeInterval, animated: Bool) {
        guard let seam = floatingSeam(gap: gap) else {
            if let center = handle {
                apartSince = time
                if animated, let start = ponStarted, ponElapsed != nil, time - start < PonMotion.smokeTailEnd {
                    smokeCenter = center
                } else {
                    ponElapsed = nil
                }
            }
            handle = nil
            return
        }
        let returning = apartSince.map { time - $0 < SeamArrival.disconnectDelay } ?? false
        if handle == nil {
            smokeCenter = nil
            ponStarted = !returning && animated ? time : nil
            ponElapsed = ponStarted == nil ? nil : 0
        }
        apartSince = nil
        handle = seam.strip.center
    }
}

struct StudioBurst: View {
    let elapsed: TimeInterval
    var smokeOnly = false

    var body: some View {
        let sample = PonMotion(elapsed: elapsed)
        Canvas { context, size in
            context.withCGContext { cg in
                cg.translateBy(x: size.width / 2, y: size.height / 2)
                PonDrawing.draw(in: cg, sample: sample, elapsed: elapsed, smokeOnly: smokeOnly)
            }
        }
        .frame(width: 264, height: 264)
        .background {
            if !smokeOnly {
                let base = NSColor(white: 241.0 / 255, alpha: 1)
                Capsule().fill(Color(nsColor: base.blended(withFraction: sample.accent, of: .ponYellow) ?? base))
                    .frame(width: sample.bar.width, height: sample.bar.height)
                    .overlay(
                        Capsule().fill(.black.opacity(0.42 * sample.coreOpacity)).frame(width: 1.5, height: 16)
                    )
                    .shadow(color: .black.opacity(sample.shadowOpacity), radius: 4)
                    .offset(y: sample.bar.midY)
            }
        }
        .allowsHitTesting(false)
    }
}
