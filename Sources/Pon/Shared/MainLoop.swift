import AppKit

@MainActor
enum MainLoop {
    @discardableResult
    static func timer(
        _ interval: TimeInterval, repeats: Bool = false,
        _ fire: @escaping @MainActor (Timer) -> Void
    ) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats) { timer in
            nonisolated(unsafe) let source = timer
            MainActor.assumeIsolated { fire(source) }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    static var pointer: CGPoint {
        let p = NSEvent.mouseLocation
        return .init(x: p.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - p.y)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
    static func at(_ point: CGPoint) -> NSScreen? {
        screens.first { flip($0.frame).contains(point) }
    }
    static func owning(_ rect: CGRect) -> NSScreen? {
        let best = screens.map { screen -> (NSScreen, CGFloat) in
            let r = rect.intersection(flip(screen.frame))
            return (screen, r.isNull ? 0 : r.width * r.height)
        }.max { $0.1 < $1.1 }
        guard let best, best.1 > 0 else { return nil }
        return best.0
    }
}

// A nonactivating NSPanel cannot normally update the background app's cursor.
// Limit this optional WindowServer property to our own connection during a
// divider hover or native resize. If unavailable, keep AppKit cursor rects and never take focus.
@MainActor
func setBackgroundCursor(_ enabled: Bool) {
    typealias Connection = @convention(c) () -> Int32
    typealias Property = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    let process = UnsafeMutableRawPointer(bitPattern: -2)
    guard let main = dlsym(process, "CGSMainConnectionID"),
        let set = dlsym(process, "CGSSetConnectionProperty")
    else { return }
    let id = unsafeBitCast(main, to: Connection.self)()
    _ = unsafeBitCast(set, to: Property.self)(
        id, id, "SetsCursorInBackground" as CFString, enabled ? kCFBooleanTrue : kCFBooleanFalse)
}
