// External production smoke test, regular Swift executable with no app source imports.
import AppKit
import Carbon.HIToolbox
import Foundation

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}
func require(_ valid: Bool, _ message: String) throws { if !valid { throw Failure(message) } }
func now() -> Double { ProcessInfo.processInfo.systemUptime }
func run(_ duration: Double) { RunLoop.current.run(until: Date(timeIntervalSinceNow: duration)) }
@discardableResult func awaitState(_ label: String, timeout: Double = 0.9, _ predicate: () -> Bool) throws -> Double
{
    let start = now()
    while !predicate() {
        if now() - start > timeout { throw Failure("did not observe " + label) }
        run(0.0008)
    }
    return (now() - start) * 1000
}
func metric(_ label: String, _ samples: [Double]) {
    let a = samples.sorted()
    let n = samples.count
    guard !a.isEmpty else { return }
    let median = (a[n / 2] + a[(n - 1) / 2]) / 2
    print(
        String(
            format: "%@ n=%d median=%.2f p95=%.2f max=%.2f ms", label, n, median,
            a[Int(ceil(0.95 * Double(n))) - 1], a[n - 1]))
}
struct Client {
    let app: NSRunningApplication
    let window: AXUIElement
    let report: URL
    let number: CGWindowID
    var pid: pid_t { app.processIdentifier }
    var frame: CGRect? {
        var p = CGPoint.zero
        var s = CGSize.zero
        var pos: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &pos) == .success,
            let pos, CFGetTypeID(pos) == AXValueGetTypeID(),
            AXValueGetValue(pos as! AXValue, .cgPoint, &p),
            AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
            let size, CFGetTypeID(size) == AXValueGetTypeID(),
            AXValueGetValue(size as! AXValue, .cgSize, &s)
        else { return nil }
        return CGRect(origin: p, size: s)
    }
    var serverFrame: CGRect? {
        let items = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]]
        guard let info = items?.first(where: { $0[kCGWindowNumber as String] as? UInt32 == number }),
            info[kCGWindowOwnerPID as String] as? Int32 == pid,
            let bounds = info[kCGWindowBounds as String] as? NSDictionary
        else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }
    func focus() throws {
        try require(!app.isTerminated, "fixture closed")
        if #available(macOS 14, *) {
            _ = app.activate(options: [])
        } else {
            _ = app.activate(options: [.activateIgnoringOtherApps])
        }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        try awaitState("fixture focus") { app.isActive }
        run(0.15)
    }
    var clicks: Int { count("clicks") }
    var controlClicks: Int { count("controlClicks") }
    private func count(_ key: String) -> Int {
        guard let data = try? Data(contentsOf: report),
            let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return -1 }
        return arr.first?[key] as? Int ?? -1
    }
    func frontAt(_ point: CGPoint) -> Bool {
        guard !IsSecureEventInputEnabled(), app.isActive, !app.isTerminated,
            let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
                as? [[String: Any]]
        else { return false }
        var ax: AXUIElement?
        var owner: pid_t = 0
        guard
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &ax)
                == .success,
            let ax, AXUIElementGetPid(ax, &owner) == .success, owner == pid
        else { return false }
        for entry in visible {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer >= 0,
                layer != Int(CGWindowLevelForKey(.cursorWindow)),
                let alpha = entry[kCGWindowAlpha as String] as? Double, alpha > 0,
                let box = entry[kCGWindowBounds as String] as? NSDictionary,
                CGRect(dictionaryRepresentation: box)?.contains(point) == true
            else { continue }
            let match =
                entry[kCGWindowOwnerPID as String] as? Int32 == pid
                && entry[kCGWindowNumber as String] as? UInt32 == number
            return match
        }
        return false
    }
    static func start(_ name: String, _ id: String, in folder: URL) throws -> Client {
        let bundle = "local.windowisle.fixture." + id
        let appURL = folder.appendingPathComponent(name + ".app")
        try require(
            Bundle(url: appURL)?.bundleIdentifier == bundle
                && NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty,
            "bad or previously running fixture")
        let report = folder.appendingPathComponent(name + ".json")
        let starter = Process()
        starter.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        starter.arguments = ["-n", appURL.path, "--args", "--parent", String(getpid()), "--report", report.path]
        try starter.run()
        starter.waitUntilExit()
        try require(starter.terminationStatus == 0, "launch failure")
        try awaitState("fixture ready", timeout: 3) { FileManager.default.fileExists(atPath: report.path) }
        run(0.21)
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first,
            app.bundleURL?.resolvingSymlinksInPath().path == appURL.resolvingSymlinksInPath().path
        else { throw Failure("unverified launch path") }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value) == .success,
            let windows = value as? [AXUIElement], windows.count == 1,
            let reported = try JSONSerialization.jsonObject(with: Data(contentsOf: report)) as? [[String: Any]],
            let number = reported.first?["id"] as? UInt32
        else { throw Failure("unverified window") }
        let client = Client(app: app, window: windows[0], report: report, number: number)
        try awaitState("client identity") { client.frame != nil && client.frame == client.serverFrame }
        return client
    }
}

final class Inputs {
    private let src = CGEventSource(stateID: .combinedSessionState)!
    private var held = false, mouseDown = false
    private var p = CGPoint.zero
    func postKey(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
        let event = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!
        if code == 59 || code == 55 { event.type = .flagsChanged }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
    func key(_ code: CGKeyCode) {
        postKey(code, down: true, flags: held ? .maskControl : [])
        postKey(code, down: false, flags: held ? .maskControl : [])
    }
    func mouse(_ type: CGEventType, _ point: CGPoint) {
        p = point
        if type == .leftMouseDown { mouseDown = true }
        if type == .leftMouseUp { mouseDown = false }
        let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        e.flags = held ? .maskControl : []
        e.post(tap: .cghidEventTap)
    }
    func begin(_ client: Client, _ point: CGPoint, ctrl: Bool = true) throws {
        CGWarpMouseCursorPosition(point)
        run(0.08)
        try require(client.frontAt(point), "point not exclusively owned by fixture")
        if ctrl {
            held = true
            postKey(59, down: true, flags: .maskControl)
            run(0.045)
        }
        try require(client.frontAt(point), "fixture covered before mouse down")
        mouse(.leftMouseDown, point)
        run(0.055)
    }
    func end() {
        if mouseDown {
            mouse(.leftMouseUp, p)
            run(0.025)
        }
        if held {
            postKey(59, down: false, flags: [])
            held = false
            run(0.045)
        }
    }
}

struct Usage {
    let t: Double
    let cpu: Double
    let physical: Double
    let footprintPeak: Double
    init(_ app: NSRunningApplication) throws {
        var info = rusage_info_v4()
        var base = mach_timebase_info_data_t()
        let code = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(app.processIdentifier, RUSAGE_INFO_V4, $0)
            }
        }
        guard code == 0, mach_timebase_info(&base) == KERN_SUCCESS else {
            throw Failure("cannot sample installed process")
        }
        t = now()
        cpu = Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom) * 1e-9
        physical = Double(info.ri_phys_footprint) / 1_048_576
        footprintPeak = Double(info.ri_lifetime_max_phys_footprint) / 1_048_576
    }
    func report(_ label: String, since start: Self) {
        print(
            String(
                format: "%@ %.2f seconds CPU %.2f%% physical %.2f -> %.2f MiB (process peak %.2f)", label,
                t - start.t,
                100 * (cpu - start.cpu) / (t - start.t), start.physical, physical, footprintPeak))
    }
}

func observe(folder: URL) throws {
    guard let bundleID = Bundle(path: "/Applications/Pull.app")?.bundleIdentifier,
        ["local.zuozhi.Pull", "local.zuozhi.EdgeIsland"].contains(bundleID)
    else { throw Failure("requires installed Pull") }
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        .filter {
            !$0.isTerminated && $0.executableURL?.path == "/Applications/Pull.app/Contents/MacOS/Pull"
        }
    guard apps.count == 1, let app = apps.first,
        AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled(),
        !CGEventSource.buttonState(.hidSystemState, button: .left), NSEvent.pressedMouseButtons == 0,
        CGEventSource.flagsState(.hidSystemState).intersection([
            .maskCommand, .maskControl, .maskAlternate, .maskShift,
        ]).isEmpty,
        NSScreen.screens.count == 1, let main = NSScreen.screens.first, main.frame.width > 1320,
        main.frame.height > 850,
        let pointer = CGEvent(source: nil)?.location
    else { throw Failure("requires production instance and idle single local display") }
    if let prefs = UserDefaults(suiteName: bundleID)?.dictionary(
        forKey: "Pull.preferences.v1")
    {
        try require(
            ["controlDrag", "controlSnap", "quickIsland", "edge", "divider", "commandTab", "partnerTab"]
                .allSatisfy {
                    prefs[$0] as? Bool != false
                } && (prefs["gap"] as? Double ?? 10) == 10 && (prefs["holdDelay"] as? Double ?? 0.18) > 0.09,
            "requires default drag, island, snap, gap and Command-Tab settings")
    }
    print("installed app pid=\(app.processIdentifier) release observer")
    let home = NSWorkspace.shared.frontmostApplication
    let input = Inputs()
    let canvas = try Client.start("IsleCanvas", "canvas", in: folder)
    defer { canvas.app.terminate() }
    let notes = try Client.start("IsleNotes", "notes", in: folder)
    defer {
        input.end()
        if notes.app.isActive || canvas.app.isActive {
            CGWarpMouseCursorPosition(pointer)
            home?.activate(options: [])
        }
        notes.app.terminate()
    }
    try notes.focus()
    guard let initial = notes.frame, let original = canvas.frame else { throw Failure("initial frames unknown") }
    let c = CGPoint(x: initial.midX, y: initial.midY)
    let clicks = notes.clicks
    let controlClicks = notes.controlClicks
    try require(clicks == 0 && controlClicks == 0, "unexpected input before test")
    try input.begin(notes, c, ctrl: false)
    input.end()
    try awaitState("normal click") { notes.clicks == clicks + 1 && notes.controlClicks == controlClicks }
    try input.begin(notes, c)
    input.end()
    try awaitState("ctrl click") { notes.clicks == clicks + 2 && notes.controlClicks == controlClicks + 1 }
    run(0.14)
    try require(notes.frame == initial && notes.clicks == clicks + 2, "click interfered with target")
    print("OK plain and Control click each delivered exactly once")
    func checkActive() throws {
        try require(notes.app.isActive && !app.isTerminated && !IsSecureEventInputEnabled(), "lost fixture focus")
    }
    let beforeMotion = try Usage(app)
    for i in 0..<1200 {
        if i % 30 == 0 { try checkActive() }
        input.mouse(
            .mouseMoved,
            CGPoint(x: c.x + round(103 * sin(CGFloat(i) / 20)), y: c.y + round(47 * sin(CGFloat(i) / 9))))
        run(0.003)
    }
    try Usage(app).report("ordinary mouse n=1200", since: beforeMotion)
    try require(
        notes.frame == initial && canvas.frame == original && notes.clicks == clicks + 2,
        "unexpected change after pointer motion")
    run(0.27)
    var ax: [Double] = []
    var server: [Double] = []
    var resize: [Double] = []
    try input.begin(notes, c)
    for i in 0..<40 {
        try checkActive()
        let dx: CGFloat = i.isMultiple(of: 2) ? 96 : 0
        let dy: CGFloat = i.isMultiple(of: 2) ? 19 : 0
        let point = CGPoint(x: c.x + dx, y: c.y + dy)
        let destination = initial.offsetBy(dx: dx, dy: dy)
        let t = now()
        input.mouse(.leftMouseDragged, point)
        try awaitState("alternating move AX \(i)") { notes.frame == destination }
        ax.append((now() - t) * 1000)
        try awaitState("alternating move WS \(i)") { notes.serverFrame == destination }
        server.append((now() - t) * 1000)
        run(0.013)
    }
    input.end()
    metric("moveAX", ax)
    metric("moveWindowServer", server)
    run(0.2)
    let corner = CGPoint(x: initial.minX + 31, y: initial.minY + 31)
    try input.begin(notes, corner)
    let beforeResize = try Usage(app)
    var resizePeak = beforeResize.physical
    for i in 0..<36 {
        try checkActive()
        let k: CGFloat = i % 3 == 0 ? 41 : i % 3 == 1 ? -53 : 0
        let destination = CGRect(
            x: initial.minX + k, y: initial.minY + k, width: initial.width - k, height: initial.height - k)
        let t = now()
        input.mouse(.leftMouseDragged, CGPoint(x: corner.x + k, y: corner.y + k))
        try awaitState("top-left reverse resize AX \(i)") { notes.frame == destination }
        resize.append((now() - t) * 1000)
        run(0.012)
        resizePeak = max(resizePeak, try Usage(app).physical)
    }
    input.end()
    metric("reverseTopLeftAX", resize)
    try Usage(app).report("reverse resize", since: beforeResize)
    print(String(format: "reverse sampled peak %.2f MiB", resizePeak))
    try require(
        notes.frame == initial && canvas.frame == original && notes.clicks == clicks + 2,
        "side effect after repeated moves")
    run(0.23)
    try input.begin(notes, c)
    let beforeBurst = try Usage(app)
    let burst = now()
    for i in 0..<600 {
        if i % 30 == 0 { try checkActive() }
        input.mouse(
            .leftMouseDragged,
            CGPoint(x: c.x + round(104 * sin(CGFloat(i) / 20)), y: c.y + round(53 * sin(CGFloat(i) / 9))))
        run(0.003)
    }
    let dt = now() - burst
    try Usage(app).report("moving window", since: beforeBurst)
    let q = CGPoint(x: c.x + 69, y: c.y + 44)
    input.mouse(.leftMouseDragged, q)
    let release = now()
    input.mouse(.leftMouseUp, q)
    try awaitState("settled last frame") { notes.frame == initial.offsetBy(dx: 69, dy: 44) }
    let tail = (now() - release) * 1000
    input.end()
    print(String(format: "burst n=600 %.1f events/s releaseToAX=%.2f ms", 600 / dt, tail))
    run(0.18)
    let b = initial.offsetBy(dx: 69, dy: 44)
    try input.begin(notes, q)
    input.mouse(.leftMouseDragged, c)
    try awaitState("confirmed drag before presets") { notes.frame == initial }
    try checkActive()
    let beforeIsland = try Usage(app)
    func overlays(minWidth: CGFloat = 100) -> [CGRect] {
        let rows =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard (row[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier,
                let d = row[kCGWindowBounds as String] as? NSDictionary,
                let box = CGRect(dictionaryRepresentation: d), box.width > minWidth
            else { return nil }
            return box
        }
    }
    input.mouse(.leftMouseDragged, CGPoint(x: main.frame.midX, y: 6))
    run(0.12)
    guard let row = overlays().first(where: { $0.width == 252 && $0.height == 32 }) else {
        throw Failure("missing drag actions")
    }
    input.mouse(.leftMouseDragged, CGPoint(x: row.minX + 17, y: row.minY + 16))
    run(0.49)
    try Usage(app).report("quick island", since: beforeIsland)
    let picker = overlays()
    print("Presets overlay", picker)
    try require(
        picker.contains { $0.width > 580 && $0.height < 270 && $0.minY >= 0 }, "Presets did not show a nearby island")
    try checkActive()
    let escStart = now()
    input.key(53)
    try awaitState("Esc reverted exact frame") { notes.frame == b }
    input.end()
    try awaitState("island dismissal") { overlays().isEmpty }
    print(String(format: "island offscreen %.2f ms", (now() - escStart) * 1000))
    try require(canvas.frame == original, "peer moved")
    print("OK Presets near pointer, Esc restores exact source without moving peer")
    let edge = CGPoint(x: 1, y: q.y)
    // Make the peer the most recently focused candidate. Preview only. Pull
    // back to the safe interior before releasing even if cancellation failed.
    try canvas.focus()
    try notes.focus()
    try input.begin(notes, q)
    input.mouse(.leftMouseDragged, edge)
    run(0.40)
    try checkActive()
    let single = overlays().filter { $0.width > 400 && $0.height > 320 }
    let beforePartner = try Usage(app)
    input.key(48)
    run(0.55)
    let double = overlays().filter { $0.width > 400 && $0.height > 320 }
    let stayed = notes.app.isActive && canvas.frame == original
    if notes.app.isActive && !IsSecureEventInputEnabled() { input.key(53) }
    input.mouse(.leftMouseDragged, q)
    input.end()
    try Usage(app).report("Tab preview and cancel", since: beforePartner)
    try require(single.count == 1 && double.count == 2 && stayed, "preview or focus changed before drop")
    try awaitState("partner cancellation") { notes.frame == b && canvas.frame == original && overlays().isEmpty }
    print("OK two preview surfaces, focus and candidate geometry preserved, cancellation restored source")
    try input.begin(notes, q)
    let beforePreview = try Usage(app)
    input.mouse(.leftMouseDragged, edge)
    run(0.50)
    try checkActive()
    let area = CGRect(
        x: main.visibleFrame.minX, y: main.frame.maxY - main.visibleFrame.maxY, width: main.visibleFrame.width,
        height: main.visibleFrame.height)
    let left = CGRect(
        x: area.minX + 10, y: area.minY + 10, width: floor(area.width / 2) - 15, height: area.height - 20)
    try Usage(app).report("snap preview", since: beforePreview)
    try require(overlays().contains { $0.width > 650 && $0.height > 650 }, "edge preview missing")
    let beforeRelease = try Usage(app)
    input.mouse(.leftMouseUp, edge)
    let snap = try awaitState("solo edge snap") { notes.frame == left }
    input.end()
    try awaitState("solo overlay dismissal") { overlays().isEmpty }
    try require(canvas.frame == original && notes.frame == left, "unexpected companion on solo snap")
    print(String(format: "OK edge solo releaseToAX=%.2f ms", snap))
    try Usage(app).report("snap release", since: beforeRelease)
    try canvas.focus()
    try notes.focus()
    let beforeFocus = try Usage(app)
    var times: [Double] = []
    for i in 0..<18 {
        let active = i % 2 == 0 ? notes : canvas
        let target = i % 2 == 0 ? canvas : notes
        try require(active.app.isActive && !IsSecureEventInputEnabled(), "unexpected application before switch")
        input.postKey(55, down: true, flags: .maskCommand)
        run(0.023)
        input.postKey(48, down: true, flags: .maskCommand)
        run(0.026)
        input.postKey(48, down: false, flags: .maskCommand)
        let t = now()
        input.postKey(55, down: false, flags: [])
        try awaitState("short switch \(i)") { target.app.isActive }
        times.append((now() - t) * 1000)
        run(0.12)
    }
    try Usage(app).report("tab exercise", since: beforeFocus)
    metric("shortTabAppActive", times)
    try require(!app.isTerminated && canvas.frame == original && notes.frame == left, "unexpected release or frame")
    // Test a manually aligned seam. Write only the fixture's own AX window.
    // The system must report the real, visible handle before we click on it.
    let right = CGRect(x: left.maxX + 10, y: left.minY, width: area.maxX - left.maxX - 20, height: left.height)
    var size = right.size
    var position = right.origin
    try require(!canvas.app.isTerminated && !IsSecureEventInputEnabled(), "canvas unavailable")
    guard let p = AXValueCreate(.cgPoint, &position), let s = AXValueCreate(.cgSize, &size) else {
        throw Failure("AX point")
    }
    AXUIElementSetAttributeValue(canvas.window, kAXSizeAttribute as CFString, s)
    AXUIElementSetAttributeValue(canvas.window, kAXPositionAttribute as CFString, p)
    AXUIElementSetAttributeValue(canvas.window, kAXSizeAttribute as CFString, s)
    try awaitState("adjacent fixtures") {
        canvas.frame == right && canvas.serverFrame == right && notes.serverFrame == left
    }
    let joint = CGPoint(x: left.maxX + 5, y: floor(left.midY))
    let away = CGPoint(x: left.midX, y: left.midY)
    func gripPresent() -> Bool {
        overlays(minWidth: 10).contains { $0.width == 28 && $0.height == 84 && $0.contains(joint) }
    }
    let beforeSeam = try Usage(app)
    var grips: [Double] = []
    for idx in 0..<8 {
        try checkActive()
        input.mouse(.mouseMoved, away)
        try awaitState("handle withdrawal") { !gripPresent() }
        run(0.103)
        let t = now()
        input.mouse(.mouseMoved, joint)
        try awaitState("handle appearance \(idx)") { gripPresent() }
        grips.append((now() - t) * 1000)
    }
    metric("seamHover", grips)
    try checkActive()
    let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]]
    let top = entries?.first { row in
        guard let layer = row[kCGWindowLayer as String] as? Int, layer >= 0,
            layer != Int(CGWindowLevelForKey(.cursorWindow)),
            let a = row[kCGWindowAlpha as String] as? Double, a > 0,
            let d = row[kCGWindowBounds as String] as? NSDictionary,
            let r = CGRect(dictionaryRepresentation: d)
        else { return false }
        return r.contains(joint)
    }
    guard top?[kCGWindowOwnerPID as String] as? Int32 == app.processIdentifier, gripPresent(),
        notes.frame == left && canvas.frame == right
    else { throw Failure("no verified seam") }
    let shift: CGFloat = 72
    let shifted = CGPoint(x: joint.x + shift, y: joint.y)
    input.mouse(.leftMouseDown, joint)
    run(0.07)
    input.mouse(.leftMouseDragged, shifted)
    run(0.09)
    input.mouse(.leftMouseUp, shifted)
    let expanded = CGRect(x: left.minX, y: left.minY, width: left.width + shift, height: left.height)
    let narrowed = CGRect(x: right.minX + shift, y: right.minY, width: right.width - shift, height: right.height)
    try awaitState("drag divider") { notes.frame == expanded && canvas.frame == narrowed }
    input.mouse(.mouseMoved, away)
    try awaitState("grip release") { overlays(minWidth: 10).isEmpty }
    run(0.15)
    try require(notes.frame == expanded && canvas.frame == narrowed, "release followed later pointer motion")
    print("OK 8 handle hover cycles, linked resize by 72 points and immediate pointer departure")
    try Usage(app).report("seam exercise", since: beforeSeam)
    try Usage(app).report("all measured activity", since: beforeMotion)
    print("PASS signed app external checks")
}

guard CommandLine.arguments.count == 2 else {
    print("Run Scripts/verify-installed.sh --live")
    exit(2)
}
_ = NSApplication.shared
do { try observe(folder: URL(fileURLWithPath: CommandLine.arguments[1])) } catch {
    print("FAILED", error)
    exit(1)
}
