import AppKit
import PonLayout
import SwiftUI
import os

// Workers can match a captured identity, but only the main actor may read
// or change the AppKit window. A reused WindowServer number is not a lease.
enum SettingsAccess {
    static let pid = getpid()
    static let minimum = CGSize(width: 834, height: 640)
    private static let state = OSAllocatedUnfairLock(initialState: (epoch: UInt64(0), target: WindowTarget?.none))
    static var lifetime: UInt64 { state.withLock { $0.epoch } }
    @MainActor static func open() {
        state.withLock {
            $0.epoch &+= 1
            $0.target = nil
        }
    }
    @MainActor static func publish(_ target: WindowTarget?) { state.withLock { $0.target = target } }
    @MainActor static func hide() { publish(nil) }
    static var current: WindowTarget? {
        if Thread.isMainThread { return MainActor.assumeIsolated { SettingsWindow.layoutTarget } }
        return state.withLock { $0.target }
    }

    static func frame(_ target: WindowTarget) -> CGRect? {
        guard target.isSettings else { return nil }
        if !Thread.isMainThread { return target.presentedFrame }
        return MainActor.assumeIsolated { SettingsWindow.window(for: target).map { flip($0.frame) } }
    }

    static func clamped(_ size: CGSize) -> CGSize {
        CGSize(width: max(minimum.width, size.width), height: max(minimum.height, size.height))
    }

    static func apply(_ rect: CGRect, to target: WindowTarget) {
        guard Thread.isMainThread, rect.isUsable else { return }
        MainActor.assumeIsolated {
            guard target.isSettings, let window = SettingsWindow.window(for: target) else { return }
            let size = clamped(rect.size)
            window.setFrame(flip(CGRect(origin: rect.origin, size: size)), display: true)
        }
    }

    @MainActor static func accepts(_ point: CGPoint, target: WindowTarget) -> Bool {
        guard target.isSettings, let window = SettingsWindow.window(for: target) else { return false }
        return WindowStack.top(at: point) == window.windowNumber && !PracticeArea.contains(point, in: window)
    }
}

struct PracticeArea: NSViewRepresentable {
    static func contains(_ point: CGPoint, in window: NSWindow) -> Bool {
        let p = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
        let local = window.convertPoint(fromScreen: p)
        return views.allObjects.contains { view in
            view.window === window && !view.isHiddenOrHasHiddenAncestor
                && view.visibleRect.contains(view.convert(local, from: nil))
        }
    }

    static let views = NSHashTable<NSView>.weakObjects()
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        Self.views.add(view)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

extension Preferences {
    func excludes(_ target: WindowTarget) -> Bool {
        target.pid == SettingsAccess.pid ? !target.isSettings : excludes(target.pid)
    }
}
