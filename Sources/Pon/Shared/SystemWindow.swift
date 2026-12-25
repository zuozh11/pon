import AppKit
import Carbon.HIToolbox
import os

// Isolate the two optional, private symbols. Identity is never inferred from
// an app name, a title or a near-by thumbnail for a focus / close request.
enum SystemWindow {
    typealias ReadNumber = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> Int32
    typealias NotifyDock = @convention(c) (CFString, Int32) -> Int32

    private static let readNumber: ReadNumber? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow"
    )
    .map { unsafeBitCast($0, to: ReadNumber.self) }
    private static let notifyDock: NotifyDock? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification"
    )
    .map { unsafeBitCast($0, to: NotifyDock.self) }

    // Swift no longer imports this legacy Process Manager call. Keep it optional
    // and use it only for an explicit user switch after AppKit activation failed.
    @MainActor
    static func activateCurrentProcessForSwitch() {
        typealias Activate = @convention(c) (UnsafePointer<ProcessSerialNumber>, OptionBits) -> OSStatus
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SetFrontProcessWithOptions") else {
            return
        }
        var current = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: UInt32(kCurrentProcess))
        let options = OptionBits(kSetFrontProcessFrontWindowOnly | kSetFrontProcessCausedByUser)
        _ = unsafeBitCast(symbol, to: Activate.self)(&current, options)
    }

    static var supportsNumbers: Bool { readNumber != nil }
    static var supportsDock: Bool { notifyDock != nil }
    static var secureInput: Bool { IsSecureEventInputEnabled() }

    static func number(of window: AXUIElement) -> CGWindowID? {
        var number: CGWindowID = 0
        guard readNumber?(window, &number) == 0, number > 0 else { return nil }
        return number
    }

    // WindowServer can present intermediate frames for up to ~500 ms after AX
    // has accepted the destination. Share the interval across both AX lanes.
    static let presentationDuration = 0.54
    private static let presentingUntil = OSAllocatedUnfairLock(initialState: CFTimeInterval.zero)
    static var presentationDelay: TimeInterval {
        presentingUntil.withLock { max(0, $0 - CACurrentMediaTime()) }
    }

    // Undocumented, non-atomic App Exposé toggle. Never retry or synthesize
    // Escape. The caller has already prepared every AX value for this layout.
    static func beginPlacement(active: () -> Bool) -> Bool {
        guard let notifyDock, presentationDelay == 0, !OverviewSnapshot.isPresent(),
            active(), !secureInput, NSEvent.pressedMouseButtons == 0
        else { return false }
        return presentingUntil.withLock { until in
            let now = CACurrentMediaTime()
            guard now >= until else { return false }
            let action = "com.apple.expose.front.awake" as CFString
            until = now + presentationDuration
            _ = notifyDock(action, 0)
            _ = notifyDock(action, 0)
            return true
        }
    }

    @MainActor
    static func toggleOverview() {
        if let notifyDock {
            _ = notifyDock("com.apple.expose.awake" as CFString, 0)
        } else {
            let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    static func application(_ pid: pid_t, timeout: Float = 0.05) -> AXUIElement {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, timeout)
        return root
    }

    static func frontmost(_ app: NSRunningApplication? = nil) -> WindowTarget? {
        guard let app = app ?? NSWorkspace.shared.frontmostApplication, app.processIdentifier != SettingsAccess.pid,
            let element = application(app.processIdentifier).element(kAXFocusedWindowAttribute)
        else { return nil }
        return WindowTarget(element)
    }
}

extension WindowTarget {
    init?(_ element: AXUIElement) {
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner > 0,
            let id = SystemWindow.number(of: element)
        else { return nil }
        self.init(pid: owner, number: id)
    }

    var owner: NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }

    func axElement() -> AXUIElement? {
        guard pid != SettingsAccess.pid else { return nil }
        let root = SystemWindow.application(pid)
        guard let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        for item in windows {
            AXUIElementSetMessagingTimeout(item, 0.05)
            if SystemWindow.number(of: item) == number { return item }
        }
        return nil
    }

    @MainActor @discardableResult
    func focus(_ element: AXUIElement? = nil, verifyOnFailure: Bool = true) -> Bool {
        if pid == SettingsAccess.pid {
            guard isSettings, let local = SettingsWindow.window(for: self) else { return false }
            SettingsWindow.bringToFront(local)
            return true
        }
        guard let app = owner, !app.isTerminated, let window = element ?? axElement(),
            WindowTarget(window) == self
        else { return false }
        if !app.isActive { app.activate(options: []) }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        let raised = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        return raised == .success || (verifyOnFailure && SystemWindow.frontmost() == self)
    }
}

extension Window {
    var pid: pid_t {
        guard let element else { return SettingsAccess.pid }
        var owner: pid_t = -1
        AXUIElementGetPid(element, &owner)
        return owner
    }
}
