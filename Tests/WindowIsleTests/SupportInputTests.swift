import XCTest
@testable import Pull

final class SupportInputTests: XCTestCase {
    func testSkipVirtualAndUnverifiedBuses() {
        func source(_ transport: String, builtIn: Bool = false, virtual: Bool = false, usb: Bool = false)
            -> SupportInput.Connection? {
            .classify(transport: transport, builtIn: builtIn, virtual: virtual, usbParent: usb)
        }
        XCTAssertNil(source("Virtual"))
        XCTAssertNil(source("USB"))
        XCTAssertNil(source("USB", virtual: true, usb: true))
        XCTAssertNil(source("Unknown", builtIn: true))
        XCTAssertNil(source("Bluetooth", virtual: true))
        XCTAssertEqual(source("FIFO", builtIn: true), .builtIn)
        XCTAssertEqual(source("Bluetooth Low Energy"), .bluetooth)
        XCTAssertEqual(source("USB", usb: true), .usb)
    }

    func testOnlyKnownCategoriesWithoutCountsOrDuplicateTrackpadMouse() {
        let mouse = ["DeviceUsagePage": 1, "DeviceUsage": 2]
        let touchpad = ["DeviceUsagePage": 13, "DeviceUsage": 5]
        let keyboard = ["DeviceUsagePage": 1, "DeviceUsage": 6]
        let unknown = ["DeviceUsagePage": 65535, "DeviceUsage": 7]
        XCTAssertEqual(SupportInput.Kind.classify([mouse, touchpad]), [.trackpad])
        let combined = SupportInput.Kind.classify([keyboard, keyboard, mouse, unknown])
        XCTAssertEqual(combined, [.keyboard, .mouse])
        XCTAssertNil(SupportInput.describe([.usb: SupportInput.Kind.classify([unknown])]))
        let text = SupportInput.describe([.bluetooth: combined, .builtIn: [.trackpad]])
        XCTAssertEqual(text, SupportInput.Connection.builtIn.label(SupportInput.Kind.trackpad.label) +
                       " · " + SupportInput.Connection.bluetooth.label(
                        SupportInput.Kind.keyboard.label + "/" + SupportInput.Kind.mouse.label))
    }
}
