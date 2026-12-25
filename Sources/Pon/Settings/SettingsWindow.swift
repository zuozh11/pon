import AppKit
import PonLayout
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private static weak var primary: SettingsWindow?

    static var visibleTarget: WindowTarget? {
        guard let window = primary?.window, window.isVisible, !window.isMiniaturized,
            let number = CGWindowID(exactly: window.windowNumber), number > 0
        else { return nil }
        return WindowTarget(pid: getpid(), number: number)
    }

    static var layoutTarget: WindowTarget? {
        guard let target = visibleTarget, let primary, let window = primary.window,
            window.attachedSheet == nil, NSApp.modalWindow == nil, primary.settings.recording == nil,
            !window.styleMask.contains(.fullScreen), window.isOnActiveSpace,
            window.level == .normal, !window.ignoresMouseEvents
        else { return nil }
        return target
    }

    static var focusedTarget: WindowTarget? {
        primary?.window?.isKeyWindow == true ? visibleTarget : nil
    }

    static func window(for target: WindowTarget) -> NSWindow? {
        target == visibleTarget ? primary?.window : nil
    }

    let settings: Settings
    let navigation = SettingsNavigation()
    private(set) var window: NSWindow?
    private var observer: Any?
    private let gallery: Bool

    init(_ settings: Settings, gallery: Bool = false) {
        self.settings = settings
        self.gallery = gallery
    }

    func show(_ pane: Pane = .general) {
        // Request activation while the menu action still has user intent, before building the SwiftUI view.
        if !NSApp.isActive { _ = NSRunningApplication.current.activate(options: []) }
        settings.refreshDesktop()
        navigation.pane = pane
        if window == nil { makeWindow() }
        guard let window else { return }
        window.appearance = settings.options.appearance.value
        window.makeKeyAndOrderFront(nil)
        if !NSApp.isActive { window.orderFrontRegardless() }
        updateVisibility()
        settings.syncLogin()
    }

    static func bringToFront(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        if !NSApp.isActive {
            _ = NSRunningApplication.current.activate(options: [.activateAllWindows])
        }
        window.makeKey()
    }

    func makeWindow() {
        let size = CGSize(width: 936, height: 720)
        let screen = NSScreen.at(MainLoop.pointer) ?? NSScreen.main
        let area = screen?.visibleFrame ?? .init(origin: .zero, size: size)
        let rect = CGRect(origin: .zero, size: size).centered(in: area)
        let window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = L10n.text("settings.window.title", L10n.brand)
        window.titleVisibility = .hidden
        // With a clear background, Liquid Glass already shows the content beneath the toolbar.
        // Forcing transparency can shift the native drag anchor when crossing displays.
        if #unavailable(macOS 26) { window.titlebarAppearsTransparent = true }
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        // Let AppKit inset the window controls inside the floating sidebar.
        window.toolbar = NSToolbar(identifier: "Pon.Settings")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.backgroundColor = .clear
        window.isOpaque = false
        let view = NSHostingView(rootView: SettingsView(settings: settings, navigation: navigation))
        // The full-size content already includes the title bar.
        // Let SwiftUI publish its minimum instead of clearing the window's limit.
        if #available(macOS 13.3, *) { view.safeAreaRegions = [] }
        view.sizingOptions = [.minSize]
        window.contentView = view
        window.contentMinSize = SettingsAccess.minimum
        window.setFrame(rect, display: false)
        if !gallery { window.setFrameAutosaveName("Pull.settings") }
        window.delegate = self
        self.window = window
        if !gallery {
            Self.primary = self
            SettingsAccess.open()
            observer = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self, weak window] event in
                guard let self, let window, window.isKeyWindow, event.window === window,
                    self.settings.recording == nil,
                    window.attachedSheet == nil
                else { return event }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if mods == .command && event.keyCode == 13 {
                    window.performClose(nil)
                    return nil
                }
                if mods == .command && event.keyCode == 43 {
                    self.navigation.pane = .general
                    return nil
                }
                if mods.isEmpty && event.keyCode == 53 {
                    window.performClose(nil)
                    return nil
                }
                return event
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        if self === Self.primary { SettingsAccess.hide() }
        navigation.visible = false
        settings.recording = nil
        if let observer { NSEvent.removeMonitor(observer) }
        observer = nil
        window = nil
    }

    func windowDidBecomeKey(_ notification: Notification) {
        updateVisibility()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateVisibility()
    }

    func windowWillBeginSheet(_ notification: Notification) {
        if self === Self.primary { SettingsAccess.hide() }
    }

    func windowDidEndSheet(_ notification: Notification) {
        updateVisibility()
    }

    func windowWillMiniaturize(_ notification: Notification) {
        if self === Self.primary { SettingsAccess.hide() }
        navigation.visible = false
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        updateVisibility()
    }

    private func updateVisibility() {
        guard !gallery, let window else { return }
        if self === Self.primary { SettingsAccess.publish(Self.layoutTarget) }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        if navigation.visible != visible { navigation.visible = visible }
    }
}
