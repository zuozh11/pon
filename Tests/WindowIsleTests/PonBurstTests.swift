import XCTest

@testable import Pull

final class PonBurstTests: XCTestCase {
    func testBurstNeverDrawsAConnectingBand() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 220, height: 220, bitsPerComponent: 8, bytesPerRow: 880,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: 220, height: 220))
        context.translateBy(x: 110, y: 110)
        PonDrawing.draw(in: context, elapsed: 0, tint: .systemYellow)
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        // Smoke must already be visible outside the grip on the first frame.
        let solid = (0..<(220 * 220)).filter { pixels[$0 * 4 + 3] >= 128 }
        XCTAssertTrue(solid.contains { abs($0 % 220 - 110) > 8 })
        XCTAssertTrue((86...133).allSatisfy { pixels[$0 * 880 + 110 * 4 + 3] > 200 })
        XCTAssertEqual(PonMotion(elapsed: 0.024).bar, PonMotion(elapsed: PonMotion.duration).bar)
        let impact = PonMotion(elapsed: 0.1)
        XCTAssertEqual(impact.smoke.filter { !$0.streak }.count, 14)
        XCTAssertEqual(impact.smoke.filter(\.streak).count, 6)
        XCTAssertGreaterThan(impact.dot.midY, impact.bar.maxY)
        XCTAssertTrue(PonMotion(elapsed: PonMotion.duration).smoke.isEmpty)
    }

    func testShortPassLeavesPuffsWithoutTheGrip() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 220, height: 220, bitsPerComponent: 8, bytesPerRow: 880,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 110, y: 110)
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for time in [0.008, 0.016, PonMotion.smokeTailEnd] {
            context.clear(CGRect(x: -110, y: -110, width: 220, height: 220))
            PonDrawing.draw(in: context, elapsed: time, tint: .systemYellow, smokeOnly: true)
            let visible = (0..<(220 * 220)).filter { pixels[$0 * 4 + 3] >= 100 }
            XCTAssertEqual(visible.isEmpty, time == PonMotion.smokeTailEnd)
            XCTAssertFalse((86...133).allSatisfy { pixels[$0 * 880 + 110 * 4 + 3] > 200 })
        }
    }
}
