import AppKit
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

    func show(_ pane: Pane? = nil) {
        if let pane { navigation.pane = pane }
        if window == nil { makeWindow() }
        guard let window else { return }
        window.appearance = settings.options.appearance.value
        Self.bringToFront(window)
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

    private func makeWindow() {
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
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unified
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.backgroundColor = .clear
        window.isOpaque = false
        let view = NSHostingView(rootView: SettingsView(settings: settings, navigation: navigation))
        view.sizingOptions = []
        window.contentView = view
        window.contentMinSize = NSSize(width: 834, height: 640)
        window.contentMaxSize = NSSize(width: 1120, height: 1400)
        window.setFrame(rect, display: false)
        if !gallery { window.setFrameAutosaveName("Pull.settings") }
        window.delegate = self
        self.window = window
        if !gallery {
            Self.primary = self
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
        navigation.visible = false
        settings.recording = nil
        if let observer { NSEvent.removeMonitor(observer) }
        observer = nil
        window = nil
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateVisibility()
    }

    func windowWillMiniaturize(_ notification: Notification) {
        navigation.visible = false
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        updateVisibility()
    }

    private func updateVisibility() {
        guard !gallery, let window else { return }
        navigation.visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }
}
