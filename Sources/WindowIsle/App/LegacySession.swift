import AppKit
import Darwin

/// Optional, local migration aid. Only entered through --take-over or the
/// explicit preference on this Mac. No LaunchAgent, login item, Hammerspoon
/// configuration, permission, or installed application is rewritten.
@MainActor
final class LegacySession {
    static let setting = "WindowIsle.manageLegacy"
    private static let receipt = "WindowIsle.legacySession.v1"
    private static let service = "sh.brew.cursor-resize-window"
    private static let edge = "/Applications/EdgeIsland.app"
    nonisolated private static let spoon = "/Applications/Hammerspoon.app"
    private static let agent = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/\(service).plist").path
    private static let domain = "gui/\(getuid())"
    nonisolated private static let hs = spoon + "/Contents/Frameworks/hs/hs"
    private let defaults: UserDefaults
    private let session: String
    private var held: Set<String>
    var count: Int { held.count }
    var summary: String { held.sorted().joined(separator: L10n.text("app.list.separator")) }
    private var closed = false
    private static var boot: String {
        var value = [CChar](repeating: 0, count: 64)
        var bytes = value.count
        guard sysctlbyname("kern.bootsessionuuid", &value, &bytes, nil, 0) == 0 else { return "" }
        return value.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        session = Self.boot
        let record = defaults.dictionary(forKey: Self.receipt)
        if !session.isEmpty && record?["boot"] as? String == session {
            held = Set((record?["items"] as? [String]) ?? [])
        } else {
            held = []
        }
    }

    private func persist() {
        if held.isEmpty || session.isEmpty {
            defaults.removeObject(forKey: Self.receipt)
        } else {
            defaults.set(["boot": session, "items": held.sorted()], forKey: Self.receipt)
        }
        defaults.synchronize()
    }

    // A bounded launch/exit operation only, never called from a gesture or tap.
    // Use exact executable paths and literal arguments, never a shell.
    nonisolated private static func call(_ path: String, _ args: [String], output: Bool = false) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = output ? pipe : FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return nil }
        guard finished.wait(timeout: .now() + 1.6) == .success else {
            if process.isRunning { process.terminate() }
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        guard output else { return "" }
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    nonisolated private static func mission(_ code: String) -> String? {
        guard
            NSRunningApplication.runningApplications(withBundleIdentifier: "org.hammerspoon.Hammerspoon")
                .contains(where: { !$0.isTerminated && $0.bundleURL?.path == spoon })
        else { return "absent" }
        return call(hs, ["-c", code], output: true)
    }

    private static var cursorLoaded: Bool {
        call("/bin/launchctl", ["print", domain + "/" + service]) != nil
    }

    private static var validAgent: Bool {
        guard let plist = NSDictionary(contentsOfFile: agent),
            plist["Label"] as? String == service,
            let entries = plist["ProgramArguments"] as? [String],
            entries.count == 1,
            ["/opt/homebrew", "/usr/local"].contains(where: {
                entries[0] == $0 + "/opt/cursor-resize-window/libexec/run-service.sh"
            })
        else { return false }
        return true
    }

    static let available =
        FileManager.default.fileExists(atPath: edge) || validAgent || FileManager.default.fileExists(atPath: hs)

    static var edgeInstances: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: "local.zuozhi.EdgeIsland").filter {
            $0.processIdentifier != getpid() && !$0.isTerminated
                && $0.executableURL?.lastPathComponent == "EdgeIsland"
        }
    }

    // Probe the original tool's single-instance lock without changing the file
    // or terminating a manually started process.
    nonisolated static var cursorRunning: Bool {
        let fd = open("/tmp/cursor-resize-window-\(getuid()).lock", O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG else { return false }
        guard flock(fd, LOCK_SH | LOCK_NB) == 0 else { return errno == EWOULDBLOCK }
        flock(fd, LOCK_UN)
        return false
    }

    nonisolated static func missionRunning() -> Bool? {
        let output = Self.mission(
            "if spoon and spoon.MissionTab and spoon.MissionTab:status().running then print('isle-enabled') else print('isle-disabled') end"
        )
        if output?.contains("isle-enabled") == true { return true }
        if output == "absent" || output?.contains("isle-disabled") == true { return false }
        return nil
    }

    func begin(edge: NSRunningApplication?) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        if let edge, edge.executableURL?.path != Self.edge + "/Contents/MacOS/EdgeIsland" { return false }
        guard let current = Self.missionRunning() else { return false }
        if current {
            held.insert("MissionTab")
            persist()
            let stop = Self.mission(
                "if spoon and spoon.MissionTab then spoon.MissionTab:stop(); if not spoon.MissionTab:status().running then print('isle-stopped') end end"
            )
            guard stop?.contains("isle-stopped") == true else { return false }
        }
        if Self.validAgent && Self.cursorLoaded {
            held.insert("cursor-resize-window")
            persist()
            guard Self.call("/bin/launchctl", ["bootout", Self.domain + "/" + Self.service]) != nil else {
                return false
            }
        }
        for _ in 0..<30 {
            if !Self.cursorRunning { break }
            usleep(10_000)
        }
        guard !Self.cursorRunning else { return false }
        if let edge, !edge.isTerminated {
            held.insert("EdgeIsland")
            persist()
            guard edge.processIdentifier > 1, kill(edge.processIdentifier, SIGTERM) == 0 else { return false }
            for _ in 0..<50 {
                if edge.isTerminated || kill(edge.processIdentifier, 0) != 0 { break }
                usleep(15_000)
            }
            guard edge.isTerminated || kill(edge.processIdentifier, 0) != 0 else { return false }
        }
        return true
    }

    @discardableResult
    func restore(logout: Bool = false) -> Bool {
        guard !closed else { return held.isEmpty }
        closed = true
        if logout { held.removeAll() }
        if held.contains("cursor-resize-window"), Self.validAgent,
            Self.cursorLoaded || Self.call("/bin/launchctl", ["bootstrap", Self.domain, Self.agent]) != nil
        {
            held.remove("cursor-resize-window")
        }
        if held.contains("MissionTab") {
            let result = Self.mission(
                "if spoon and spoon.MissionTab then if not spoon.MissionTab:status().running then spoon.MissionTab:start() end; if spoon.MissionTab:status().running then print('isle-restored') end end"
            )
            if result == "absent" || result?.contains("isle-restored") == true { held.remove("MissionTab") }
        }
        if held.contains("EdgeIsland") {
            let open = NSRunningApplication.runningApplications(withBundleIdentifier: "local.zuozhi.EdgeIsland")
                .contains(where: { !$0.isTerminated && $0.bundleURL?.path == Self.edge })
            if open || Self.call("/usr/bin/open", ["-g", "-n", Self.edge]) != nil { held.remove("EdgeIsland") }
        }
        persist()
        return held.isEmpty
    }
}
