import Foundation
import IOKit
import IOKit.hid

/// Queried on demand from the report worker. Never open devices or listen for input.
/// HID collections describe capabilities, not physical device counts.
enum SupportInput {
    enum Connection: CaseIterable {
        case builtIn, usb, bluetooth

        static func classify(transport: String, builtIn: Bool, virtual: Bool, usbParent: Bool) -> Self? {
            guard !virtual else { return nil }
            switch transport {
            case "FIFO", "SPI", "I2C", "AID", "SPU": return builtIn ? .builtIn : nil
            case "USB" where usbParent: return builtIn ? .builtIn : .usb
            case "Bluetooth", "BluetoothLowEnergy", "Bluetooth Low Energy": return .bluetooth
            default: return nil
            }
        }

        func label(_ name: String) -> String {
            switch self {
            case .builtIn: L10n.text("app.support.input.builtIn", name)
            case .usb: L10n.text("app.support.input.usb", name)
            case .bluetooth: L10n.text("app.support.input.bluetooth", name)
            }
        }
    }

    enum Kind: CaseIterable {
        case keyboard, trackpad, mouse

        var label: String {
            switch self {
            case .keyboard: L10n.text("app.support.input.keyboard")
            case .trackpad: L10n.text("app.support.input.trackpad")
            case .mouse: L10n.text("app.support.input.mouse")
            }
        }

        static func classify(_ pairs: [[String: Int]]) -> Set<Self> {
            var kinds = Set<Self>()
            for pair in pairs {
                switch (pair[kIOHIDDeviceUsagePageKey], pair[kIOHIDDeviceUsageKey]) {
                case (kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard): kinds.insert(.keyboard)
                case (kHIDPage_GenericDesktop, kHIDUsage_GD_Mouse): kinds.insert(.mouse)
                case (kHIDPage_Digitizer, kHIDUsage_Dig_TouchPad): kinds.insert(.trackpad)
                default: break
                }
            }
            // Built-in trackpads also advertise a mouse compatibility collection.
            if kinds.contains(.trackpad) { kinds.remove(.mouse) }
            return kinds
        }
    }

    static var summary: String? {
        var iterator: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator)
                == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var groups: [Connection: Set<Kind>] = [:]
        while true {
            let device = IOIteratorNext(iterator)
            guard device != IO_OBJECT_NULL else { break }
            defer { IOObjectRelease(device) }

            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(device, key as CFString, nil, 0)?.takeRetainedValue()
            }
            guard let transport = property(kIOHIDTransportKey) as? String,
                let source = Connection.classify(
                    transport: transport, builtIn: property(kIOHIDBuiltInKey) as? Bool == true,
                    virtual: property("VirtualHIDevice") as? Bool == true
                        || property("VirtualHIDDevice") as? Bool == true,
                    usbParent: transport == "USB" && hasUSBParent(device)),
                let pairs = property(kIOHIDDeviceUsagePairsKey) as? [[String: Int]]
            else { continue }
            groups[source, default: []].formUnion(Kind.classify(pairs))
        }
        return describe(groups)
    }

    static func describe(_ groups: [Connection: Set<Kind>]) -> String? {
        let parts: [String] = Connection.allCases.compactMap { source in
            guard let kinds = groups[source], !kinds.isEmpty else { return nil }
            let names = Kind.allCases.filter(kinds.contains).map(\.label).joined(separator: "/")
            return source.label(names)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // A remapper can claim USB transport without a device on the physical USB bus.
    private static func hasUSBParent(_ node: io_registry_entry_t, remaining: Int = 12) -> Bool {
        var parent: io_registry_entry_t = 0
        guard remaining > 0, IORegistryEntryGetParentEntry(node, kIOServicePlane, &parent) == KERN_SUCCESS
        else { return false }
        defer { IOObjectRelease(parent) }
        return IOObjectConformsTo(parent, "IOUSBHostDevice") != 0 || hasUSBParent(parent, remaining: remaining - 1)
    }
}
