import XCTest
@testable import Pull

final class NativeAxisPreviewTests: XCTestCase {
    private let original = CGRect(x: 0, y: 0, width: 400, height: 400)
    private let source = WindowTarget(pid: 1, number: 1)

    @MainActor
    func testRepeatedReadDoesNotFreezeTheVerifiedAxis() {
        // Four 30 Hz samples of a title bar travelling along a vertical seam.
        // The normal axis has a small, uncalibrated grab offset.
        for vertical in [true, false] {
            func point(_ normal: CGFloat, _ tangent: CGFloat) -> CGPoint {
                vertical ? CGPoint(x: normal, y: tangent) : CGPoint(x: tangent, y: normal)
            }
            let p = point(43, 160)
            let old = original.offsetBy(dx: p.x, dy: p.y)
            var grab = NativeGrabHistory()
            for (i, y) in ([160, 94, 78, 78, 111] as [CGFloat]).enumerated() {
                let t = Double(i) / 30
                if i != 3 { grab.move(to: point(40, y), now: t) }
                if i == 4 { grab.invalidatePreview(at: t) }
                let stale = grab.isEarlier(old, original: original, press: .zero, now: t + 0.001, freeMove: true)
                grab.recordContact(old, source: source, seams: [])
                XCTAssertEqual(stale, i != 0)
                if i != 0 { XCTAssertEqual(grab.previewInput(at: t + 0.001), point(43, y)) }
                XCTAssertEqual(grab.adjustedPress(.zero), .zero)
            }
            XCTAssertFalse(grab.isEarlier(old, original: original, press: .zero, now: 0.2, freeMove: true))
            XCTAssertNil(grab.previewInput(at: 0.2))
        }
    }

    @MainActor
    func testDiagonalEvidenceSurvivesHighRateInputWithoutBecomingARealGrab() {
        var grab = NativeGrabHistory()
        let old = original.offsetBy(dx: 40, dy: 43)
        grab.move(to: CGPoint(x: 40, y: 40), now: 0)
        grab.move(to: CGPoint(x: 43, y: 43), now: 0.002)
        XCTAssertFalse(grab.isEarlier(old, original: original, press: .zero, now: 0.003, freeMove: true))
        grab.recordContact(old, source: source, seams: [])
        for i in 1...100 {
            let t = 0.003 + Double(i) / 1000
            let point = CGPoint(x: 43 + i, y: 43 + 2 * i)
            grab.move(to: point, now: t)
            if !i.isMultiple(of: 8) { continue }
            XCTAssertTrue(grab.isEarlier(old, original: original, press: .zero, now: t, freeMove: true))
            XCTAssertEqual(grab.previewInput(at: t), point)
            XCTAssertFalse(grab.follows(at: t))
        }
        XCTAssertFalse(grab.isEarlier(old.insetBy(dx: 1, dy: 0), original: original, press: .zero, now: 0.105, freeMove: true))
        XCTAssertNil(grab.previewInput(at: 0.105))
    }

    @MainActor
    func testRepeatedReadRequiresAnIndependentMatchAndStopsAtAConstraint() {
        let old = original.offsetBy(dx: 43, dy: 60)
        var grab = NativeGrabHistory()
        grab.move(to: CGPoint(x: 40, y: 50), now: 0)
        XCTAssertFalse(grab.isEarlier(old, original: original, press: .zero, now: 0.001, freeMove: true))
        grab.recordContact(old, source: source, seams: [])
        grab.move(to: CGPoint(x: 35, y: 70), now: 0.01)
        XCTAssertFalse(grab.isEarlier(old, original: original, press: .zero, now: 0.011, freeMove: true))
        XCTAssertNil(grab.previewInput(at: 0.011))

        grab.reset()
        grab.move(to: CGPoint(x: 40, y: 60), now: 0)
        XCTAssertFalse(grab.isEarlier(old, original: original, press: .zero, now: 0.001, freeMove: true))
        grab.recordContact(old, source: source, seams: [])
        grab.move(to: CGPoint(x: 38, y: 62), now: 0.01)
        XCTAssertTrue(grab.isEarlier(old, original: original, press: .zero, now: 0.011, freeMove: true))
        XCTAssertEqual(grab.previewInput(at: 0.011), CGPoint(x: 43, y: 62))
        XCTAssertFalse(grab.isEarlier(old, original: original, press: .zero, now: 0.012, freeMove: false))
        XCTAssertNil(grab.previewInput(at: 0.012))
        grab.reset()
        XCTAssertNil(grab.previewInput(at: 0.013))
    }

    @MainActor
    func testRepeatedContactWhileLeavingCannotRetrigger() throws {
        let old = original.offsetBy(dx: 43, dy: 60)
        let seam = try XCTUnwrap(SplitSeam(old, old.offsetBy(dx: old.width + 10, dy: 0)))
        let split = VisibleSplit(seam: seam, targets: [source, .init(pid: 2, number: 2)], region: seam.strip)
        var tracking = NativeHintTracking()
        tracking.classify(start: original, frame: old)
        var grab = NativeGrabHistory()
        var arrival = SeamArrival(original: nil)
        grab.move(to: CGPoint(x: 43, y: 57), now: -0.004)
        grab.move(to: CGPoint(x: 40, y: 60), now: 0)
        XCTAssertFalse(grab.isEarlier(old, original: original, press: .zero, now: 0.001, freeMove: true))
        grab.recordContact(old, source: source, seams: [split])
        XCTAssertEqual(arrival.update(split, measured: true, now: 0.001), .celebrate)
        for i in 1...8 {
            let t = Double(i) * 0.008
            grab.move(to: CGPoint(x: 40 - 4 * i, y: 60 + 2 * i), now: t)
            XCTAssertTrue(grab.isEarlier(old, original: original, press: .zero, now: t + 0.001, freeMove: true))
            grab.recordContact(old, source: source, seams: [split])
            XCTAssertEqual(arrival.observe(split, use: .evidence, now: t + 0.001), .wait)
        }
        XCTAssertEqual(arrival.update(nil, measured: false, now: 0.066), .verify)
        let stale = grab.isEarlier(old, original: original, press: .zero, now: 0.072, freeMove: tracking.freeMove)
        if !stale { _ = arrival.update(split, measured: true, now: 0.072) }
        XCTAssertTrue(stale)
        XCTAssertEqual(grab.previewInput(at: 0.073), CGPoint(x: 8, y: 76))
        let current = original.offsetBy(dx: 8, dy: 76)
        XCTAssertFalse(grab.isEarlier(current, original: original, press: .zero, now: 0.142, freeMove: tracking.freeMove))
        XCTAssertEqual(arrival.update(nil, measured: true, now: 0.142), .hide)
    }

    @MainActor
    func testHeldAndStationaryContactsPlayOnce() throws {
        for gap: CGFloat in [0, 1, 10] {
            let frame = original.offsetBy(dx: 40, dy: 20)
            let seam = try XCTUnwrap(SplitSeam(frame, frame.offsetBy(dx: frame.width + gap, dy: 0)))
            let split = VisibleSplit(seam: seam, targets: [source, .init(pid: 2, number: 2)], region: seam.strip)
            var tracking = NativeHintTracking()
            tracking.classify(start: original, frame: frame)
            tracking.accept(frame, at: frame.origin, source: source, seams: [split], now: 0)
            var grab = NativeGrabHistory()
            grab.move(to: frame.origin, now: 0)
            grab.recordContact(frame, source: source, seams: [split])
            var arrival = SeamArrival(original: nil)
            XCTAssertEqual(arrival.update(split, measured: true, now: 0), .celebrate)
            if gap <= 1 { grab.move(to: CGPoint(x: 56, y: 20), now: 0.064) }
            XCTAssertFalse(grab.isEarlier(frame, original: original, press: .zero, now: 0.072, freeMove: tracking.freeMove))
            XCTAssertEqual(arrival.update(split, measured: true, now: 0.072), .show)
            XCTAssertEqual(arrival.update(split, measured: true, now: 0.08), .show)
        }
    }

    @MainActor
    func testExpiringOneAxisHoldsItsLastDrawnPositionOnly() {
        let old = original.offsetBy(dx: 74, dy: 82)
        var grab = NativeGrabHistory()
        // A reversal leaves two different input times for the same old frame.
        let samples: [(Double, Int, Int)] = [
            (3461.85, 74, 88), (3497.62, 69, 82), (3532.54, 64, 76),
            (3543.24, 62, 74), (3589.13, 56, 67), (3632.75, 50, 59), (3643.30, 48, 57)
        ]
        for (ms, x, y) in samples {
            let point = CGPoint(x: x, y: y)
            let t = ms / 1000
            grab.move(to: point, now: t)
            guard ms >= 3532 else { continue }
            _ = grab.isEarlier(old, original: original, press: .zero, now: t + 0.0005, freeMove: true)
            grab.recordContact(old, source: source, seams: [])
            if ms < 3540 { continue }
            let preview = grab.previewInput(at: t + 0.0005)
            if let preview { grab.recordPreview(preview) }
            XCTAssertEqual(preview, x == 48 ? CGPoint(x: 50, y: 57) : point)
        }
        grab.move(to: CGPoint(x: 42, y: 52), now: 3.68)
        XCTAssertNil(grab.previewInput(at: 3.68))
    }

    @MainActor
    func testPauseAfterDepartureStopsDrawingBeforeTrustingARepeatedContact() throws {
        let old = original.offsetBy(dx: 43, dy: 60)
        let seam = try XCTUnwrap(SplitSeam(old, old.offsetBy(dx: old.width + 10, dy: 0)))
        let split = VisibleSplit(seam: seam, targets: [source, .init(pid: 2, number: 2)], region: seam.strip)
        var tracking = NativeHintTracking()
        tracking.classify(start: original, frame: old)
        tracking.accept(old, at: CGPoint(x: 40, y: 60), source: source, seams: [split], now: 0.001)
        var grab = NativeGrabHistory()
        grab.move(to: CGPoint(x: 43, y: 57), now: -0.004)
        grab.move(to: CGPoint(x: 40, y: 60), now: 0)
        XCTAssertFalse(grab.isEarlier(old, original: original, press: .zero, now: 0.001, freeMove: true))
        grab.recordContact(old, source: source, seams: [split])
        let initial = grab
        for x: CGFloat in [20, 94] {
            var grab = initial
            var arrival = SeamArrival(original: nil)
            XCTAssertEqual(arrival.update(split, measured: true, now: 0.001), .celebrate)
            let point = CGPoint(x: x, y: 70)
            grab.move(to: point, now: 0.012)
            for t in [0.013, 0.021] {
                XCTAssertTrue(grab.isEarlier(old, original: original, press: .zero, now: t, freeMove: true))
                grab.recordContact(old, source: source, seams: [split])
                XCTAssertEqual(arrival.observe(split, use: .evidence, now: t), .wait)
            }
            XCTAssertEqual(grab.previewInput(at: 0.022), point)
            XCTAssertEqual(tracking.previewPoint(point), point)
            XCTAssertNil(SplitSeam(original.offsetBy(dx: x, dy: 70), old.offsetBy(dx: old.width + 10, dy: 0)))
            XCTAssertTrue(grab.isEarlier(old, original: original, press: .zero, now: 0.068, freeMove: true))
            XCTAssertNil(grab.previewInput(at: 0.072))
            let stale = grab.isEarlier(old, original: original, press: .zero, now: 0.072, freeMove: tracking.freeMove)
            XCTAssertTrue(stale)
            if !stale { _ = arrival.update(split, measured: true, now: 0.072) }
            XCTAssertFalse(grab.isEarlier(old, original: original, press: .zero, now: 0.153, freeMove: tracking.freeMove))
            XCTAssertEqual(arrival.update(split, measured: true, now: 0.153), .show)
        }
    }
}
