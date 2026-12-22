import AppKit
import Darwin

/// Local upgrades may use either bundle identifier. The migration guide and
/// short checks never take the service lock or count as a running manager.
enum ServiceInstance {
    @MainActor static func isManager(id: String?, executable: URL?, bundle: URL?) -> Bool {
        guard let id, [Bundle.main.bundleIdentifier, Upgrade.oldDomain, "local.zuozhi.Pull"].contains(id),
            executable?.lastPathComponent == "Pull", let bundle
        else { return false }
        return SignaturePreparation.purpose(for: bundle, requested: false) == .service
    }

    @MainActor static var hasOlderCopy: Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            app.processIdentifier != getpid() && !app.isTerminated && app.isFinishedLaunching
                && isManager(id: app.bundleIdentifier, executable: app.executableURL, bundle: app.bundleURL)
        }
    }

    static func claim(in folder: URL = FileManager.default.temporaryDirectory) throws -> FileHandle? {
        let file = folder.appendingPathComponent("local.zuozhi.Pull.service.lock")
        let fd = Darwin.open(file.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return FileHandle(fileDescriptor: fd, closeOnDealloc: true) }
        let error = errno
        Darwin.close(fd)
        if error == EWOULDBLOCK { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
    }
}
