import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if CommandLine.arguments.contains("--check-access") {
    print("AX=\(AXIsProcessTrusted()) previews=\(CGPreflightScreenCaptureAccess())")
    exit(0)
}
