import XCTest
@testable import Pull

final class NativeResizeReleaseTests: XCTestCase {
    func testInterruptedResizePassesOneBalancingUpAndNeverEndsARegrab() throws {
        var release = NativeResizeRelease()
        let up = try XCTUnwrap(CGEvent(source: nil))
        let physical = try XCTUnwrap(CGEvent(source: nil))
        release.tag(up)
        XCTAssertNil(release.route(.leftMouseUp, physical))
        XCTAssertEqual(release.route(.leftMouseUp, up), true)
        XCTAssertEqual(release.route(.leftMouseUp, up), false)
        release.tag(up)
        XCTAssertNil(release.route(.leftMouseDown, physical))
        let next = try XCTUnwrap(CGEvent(source: nil))
        release.tag(next)
        XCTAssertEqual(release.route(.leftMouseUp, up), false)
        XCTAssertEqual(release.route(.leftMouseUp, next), true)
        XCTAssertNil(release.route(.leftMouseUp, physical))
    }
}
