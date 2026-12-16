import AppKit

struct WindowReport: Encodable {
    let id: Int
    let title: String
    let key: Bool
    let x, y, width, height: CGFloat
    let clicks, controlClicks: Int
}

final class TestWindow: NSWindow {
    private var clicks = 0
    private var controlClicks = 0
    private let counter = NSTextField(labelWithString: "")
    var onPress: (() -> Void)?

    func configure(name: String, number: Int) {
        title = "\(name) \(number)"
        isReleasedWhenClosed = false
        isRestorable = false
        tabbingMode = .disallowed
        minSize = NSSize(width: 280, height: 200)

        let notes = name == "IsleNotes"
        let accent: NSColor = notes ? .systemBlue : .systemOrange
        backgroundColor = NSColor.windowBackgroundColor.blended(withFraction: 0.10, of: accent)
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 17, weight: .bold)
        heading.textColor = accent

        let text = NSTextView()
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.font = .systemFont(ofSize: 16)
        text.textColor = .labelColor
        text.string =
            notes
            ? "云影掠过蓝色海面。\n在这里拖动，选中一段文字。\n潮水漫过了第一行脚印。"
            : "橙色夕阳落在画布上。\n在这里拖动，选中一段文字。\n远处的岛屿只剩下轮廓。"
        text.alignment = .center
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = false
        text.isHorizontallyResizable = false

        counter.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        counter.textColor = .secondaryLabelColor
        updateCounter()
        guard let view = contentView else { return }
        for item in [heading, text, counter] as [NSView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
            item.centerXAnchor.constraint(equalTo: view.centerXAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            text.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            text.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -24),
            text.heightAnchor.constraint(equalToConstant: 68),
            counter.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
        ])
    }

    private func updateCounter() {
        counter.stringValue = "按下 \(clicks)     ⌃ 点击 \(controlClicks)"
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            clicks += 1
            let control = event.modifierFlags.contains(.control)
            if control { controlClicks += 1 }
            updateCounter()
            onPress?()
            // Keep contextual menus out of the test while preserving native drag and selection.
            if control || event.type == .rightMouseDown { return }
        default:
            break
        }
        super.sendEvent(event)
    }

    func report(primaryTop: CGFloat) -> WindowReport {
        WindowReport(
            id: windowNumber, title: title, key: isKeyWindow,
            x: frame.minX, y: primaryTop - frame.maxY,
            width: frame.width, height: frame.height,
            clicks: clicks, controlClicks: controlClicks)
    }
}

@MainActor
final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var windows: [TestWindow] = []
    private var reportURL: URL?
    private var parent: DispatchSourceProcess?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments
        func option(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag) else { return nil }
            return arguments.dropFirst(index + 1).first
        }
        guard let count = Int(option("--count") ?? "1"), count > 0,
            let screen = NSScreen.main
        else {
            fputs("Expected a positive window count and an available screen.\n", stderr)
            exit(2)
        }
        if let raw = option("--parent"), let pid = pid_t(raw), pid > 0 {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            parent = source
            if kill(pid, 0) != 0 { exit(1) }
        }
        if let path = option("--report") {
            reportURL = URL(fileURLWithPath: path)
        }
        if arguments.contains("--enhanced") {
            let app = AXUIElementCreateApplication(getpid())
            let key = "AXEnhancedUserInterface" as CFString
            AXUIElementSetAttributeValue(app, key, kCFBooleanTrue)
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(app, key, &value)
            if value as? Bool != true {
                fputs("Could not enable AXEnhancedUserInterface.\n", stderr)
            }
        }

        let name = ProcessInfo.processInfo.processName
        let area = screen.visibleFrame
        let offset: CGFloat = name == "IsleNotes" ? -100 : 100
        for number in 1...count {
            let delta = (CGFloat(number) - (CGFloat(count) + 1) / 2) * 44
            let frame = NSRect(
                x: (area.midX - 240 + offset + delta).rounded(),
                y: (area.midY - 160 - offset / 3 - delta).rounded(),
                width: 480, height: 320)
            let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
            let window = TestWindow(
                contentRect: NSWindow.contentRect(forFrameRect: frame, styleMask: style),
                styleMask: style, backing: .buffered, defer: false)
            window.configure(name: name, number: number)
            window.setFrame(window.constrainFrameRect(frame, to: screen), display: false)
            windows.append(window)
        }
        for window in windows {
            window.delegate = self
            window.onPress = { [weak self] in self?.publish() }
            window.makeKeyAndOrderFront(nil)
        }
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        publish()
    }

    private func publish() {
        guard let reportURL, let primaryTop = NSScreen.screens.first?.frame.maxY else { return }
        do {
            let data = try JSONEncoder().encode(windows.map { $0.report(primaryTop: primaryTop) })
            try data.write(to: reportURL, options: .atomic)
        } catch {
            fputs("Cannot write \(reportURL.path): \(error)\n", stderr)
        }
    }

    func windowDidMove(_ notification: Notification) { publish() }
    func windowDidResize(_ notification: Notification) { publish() }
    func windowDidBecomeKey(_ notification: Notification) { publish() }
    func windowDidResignKey(_ notification: Notification) { publish() }
    func applicationDidChangeScreenParameters(_ notification: Notification) { publish() }

    func windowWillClose(_ notification: Notification) {
        windows.removeAll { $0 === notification.object as? NSWindow }
        publish()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let fixture = Fixture()
    app.setActivationPolicy(.regular)
    app.delegate = fixture
    withExtendedLifetime(fixture) { app.run() }
}
