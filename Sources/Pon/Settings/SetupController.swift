import AppKit
import PonLayout
import SwiftUI

/// One session owns both windows. Permission reads ride on the existing health
/// check. No observer, animation or polling loop survives dismissal.
@MainActor
final class SetupController: NSObject, NSWindowDelegate {
    static let pending = "Pull.setup.inProgress"
    nonisolated static let welcomed = "Pull.welcome"
    private let settings: Settings
    private let defaults: UserDefaults
    private let recheck: () -> Void
    private let finish: (Bool) -> Void
    var proceed: (() -> Void)?
    let model: SetupModel
    private(set) var guide: NSWindow?
    private(set) var hint: NSPanel?
    private var advance: Timer?
    private var observer: Any?
    private var tracking = false
    private var movingCard = false
    private var dragging = false
    private var revealing = false
    private var closed = false
    private var nextAnchor: CFTimeInterval = 0
    private var openedAt: CFTimeInterval = 0
    private var animation: Bool { settings.options.motion }
    private let desktop: SetupDesktop
    private var inSystemSettings: Bool { desktop.front() == .settings }
    private var inPon: Bool { desktop.front() == .pon }
    private var protected: Bool { settings.secure || settings.suspended }
    var awaitingPermission: Bool { !closed && tracking && !protected && (inSystemSettings || inPon) }

    init(
        settings: Settings, requested: SetupStep?, defaults: UserDefaults = .standard,
        desktop: SetupDesktop = .live, purpose: SetupPurpose = .service,
        recheck: @escaping () -> Void, finish: @escaping (Bool) -> Void
    ) {
        self.settings = settings
        self.desktop = desktop
        self.defaults = defaults
        self.recheck = recheck
        self.finish = finish
        model = SetupModel(SetupFlow(snapshot: .read(settings), requested: requested), purpose: purpose)
        super.init()
        model.motion = settings.options.animate
        if desktop.interactive {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(frontChanged), name: NSWorkspace.didActivateApplicationNotification,
                object: nil)
        }
    }

    func show(_ requested: SetupStep? = nil) {
        guard !closed else { return }
        if let requested {
            cancelAdvance()
            model.flow.visit(requested)
        } else if tracking && model.flow.phase == .waiting {
            model.flow.back()
        }
        tracking = false
        expand(activate: true)
    }

    func refresh() {
        guard !closed, !dragging else { return }
        // A system authentication sheet can turn on secure input in the middle
        // of a grant. Do not navigate, raise a panel or steal focus from it.
        if tracking && protected {
            cancelAdvance()
            if hint?.isVisible == true { hint?.orderOut(nil) }
            return
        }
        let current = SetupSnapshot.read(settings)
        if current != model.flow.snapshot {
            var flow = model.flow
            flow.update(current)
            model.flow = flow
            if flow.phase == .guide {
                cancelAdvance()
                if tracking { endTracking() }
            }
        }
        if model.flow.phase == .confirmed { confirm() }
        if !tracking && !protected && model.flow.step == .previews && !model.flow.inspecting
            && model.flow.phase == .guide && desktop.interactive && inSystemSettings
            && CACurrentMediaTime() >= nextAnchor
        {
            nextAnchor = CACurrentMediaTime() + 1
            if SetupAnchor.showsRecordingPane() { beginTracking() }
        }
        if tracking && model.flow.phase == .waiting && inPon && guide?.isVisible == true
            && CACurrentMediaTime() - openedAt > 2.5
        {
            // LaunchServices accepting a URL doesn't guarantee it opened a pane.
            model.flow.back()
            tracking = false
            model.failedToOpen = true
        }
        if tracking && (!movingCard || hint?.isVisible != true) && inSystemSettings
            && CACurrentMediaTime() >= nextAnchor
        {
            placeHint()
        }
    }

    func appearanceChanged() {
        model.motion = settings.options.animate
        guide?.appearance = settings.options.appearance.value
        hint?.appearance = settings.options.appearance.value
    }

    func send(_ action: SetupAction) {
        guard !closed, model.flow.phase != .confirmed else { return }
        model.failedToOpen = false
        switch action {
        case .review(let page):
            model.flow.visit(page)
        case .openPane:
            guard !tracking || model.inFinder else { return }
            let requested = model.flow.step
            recheck()
            guard requested == model.flow.step, model.flow.phase != .confirmed,
                !protected, let url = requested.privacyURL
            else { return }
            guard desktop.open(url) else {
                model.failedToOpen = true
                return
            }
            if model.flow.inspecting { return }
            beginTracking()
        case .back:
            model.flow.back()
            tracking = false
            expand(activate: true)
        case .skip:
            model.flow.skipPreview()
        case .check:
            recheck()
            if model.flow.phase != .confirmed { model.help = true }
        case .reveal:
            revealing = true
            desktop.reveal()
        case .resume:
            settings.paused = false
            recheck()
        case .install:
            guard model.purpose == .prepare, model.flow.step == .ready else { return }
            recheck()
            if model.flow.snapshot.controlsReady && model.flow.step == .ready { proceed?() }
        case .finish, .preferences:
            let open: Bool
            if case .preferences = action { open = true } else { open = false }
            dismiss(openSettings: open)
        }
    }

    func stop() {
        guard !closed else { return }
        closed = true
        cancelAdvance()
        if let observer { NSEvent.removeMonitor(observer) }
        observer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        for window in [guide, hint] {
            window?.delegate = nil
            window?.orderOut(nil)
            window?.contentView = nil
        }
        hint = nil
        guide = nil
    }

    private func dismiss(openSettings: Bool) {
        guard !closed else { return }
        if model.purpose == .service {
            defaults.removeObject(forKey: Self.pending)
            defaults.set(true, forKey: Self.welcomed)
        }
        stop()
        finish(openSettings)
    }

    func windowWillClose(_ notification: Notification) {
        // A macOS Quit & Reopen while granting access must preserve the session.
        if !closed { dismiss(openSettings: false) }
    }

    func windowWillMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === hint,
            let event = NSApp.currentEvent, event.window === window,
            event.type == .leftMouseDragged || event.type == .leftMouseDown
        else { return }
        movingCard = true
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === guide else { return }
        let visible = window.occlusionState.contains(.visible)
        if visible != model.play { model.play = visible }
    }

    private func beginTracking() {
        revealing = false
        model.inFinder = false
        model.flow.wait()
        guard model.flow.phase == .waiting else { return }
        if model.purpose == .service { defaults.set(true, forKey: Self.pending) }
        tracking = true
        openedAt = CACurrentMediaTime()
        movingCard = false
        model.help = false
        nextAnchor = 0
        if inSystemSettings { placeHint() }
    }

    @objc func frontChanged() {
        guard !closed, !dragging, !protected else { return }
        if !tracking {
            if model.flow.step == .previews && inSystemSettings {
                nextAnchor = 0
                refresh()
            }
            return
        }
        if inSystemSettings {
            revealing = false
            model.inFinder = false
            recheck()
            placeHint()
        } else if revealing && desktop.front() == .finder {
            model.inFinder = true
            if desktop.interactive { hint?.orderFrontRegardless() }
        } else if inPon {
            recheck()
            // Ordering a nonactivating panel or starting a file drag can briefly
            // activate us. Only an explicit Back action should dismiss the card.
            if tracking && hint?.isVisible == true && desktop.interactive { hint?.orderFrontRegardless() }
        } else {
            revealing = false
            model.inFinder = false
            hint?.orderOut(nil)
        }
    }

    private func cancelAdvance() {
        advance?.invalidate()
        advance = nil
    }

    private func confirm() {
        guard advance == nil else { return }
        advance = MainLoop.timer(0.72) { [weak self] _ in
            guard let self, !self.closed else { return }
            self.recheck()
            guard self.model.flow.phase == .confirmed, self.advance != nil else { return }
            self.advance = nil
            self.model.flow.advance()
            if self.tracking { self.endTracking() }
        }
    }

    private func endTracking() {
        let returnFocus = inSystemSettings || inPon
        tracking = false
        expand(activate: returnFocus)
    }

    private func expand(activate: Bool) {
        hint?.orderOut(nil)
        revealing = false
        model.inFinder = false
        model.help = false
        if guide == nil { makeGuide() }
        guard let guide, desktop.interactive else { return }
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(guide.frame) }) {
            guide.center()
        }
        if activate {
            if !guide.isVisible { appear(guide) }
            guide.makeKeyAndOrderFront(nil)
            if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
            if !NSApp.isActive { _ = NSRunningApplication.current.activate(options: []) }
            guide.makeKey()
        } else if !guide.isVisible {
            guide.orderBack(nil)
        }
    }

    private func makeGuide() {
        let size = SetupGuide.size
        let screen = NSScreen.at(MainLoop.pointer) ?? NSScreen.main
        let area = screen?.visibleFrame ?? CGRect(origin: .zero, size: size)
        let rect = CGRect(origin: .zero, size: size).centered(in: area)
        let window = NSWindow(
            contentRect: rect, styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = L10n.text("settings.setup.window", L10n.brand)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.animationBehavior = .none
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.appearance = settings.options.appearance.value
        let content = NSHostingView(
            rootView: SetupGuide(model: model, settings: settings) { [weak self] in
                self?.send($0)
            })
        content.sizingOptions = []
        window.contentView = content
        window.setFrame(rect, display: false)
        window.delegate = self
        guide = window
        guard desktop.interactive else { return }
        observer = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let host = event.window, host === self.guide || host === self.hint,
                host.isKeyWindow, host.attachedSheet == nil
            else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods == .command && event.keyCode == 13 {
                self.dismiss(openSettings: false)
                return nil
            }
            if mods.isEmpty && event.keyCode == 53 {
                if self.tracking || self.model.flow.inspecting {
                    self.send(.back)
                } else {
                    self.dismiss(openSettings: false)
                }
                return nil
            }
            return event
        }
    }

    private func makeHint() {
        let panel = NSPanel(
            contentRect: CGRect(origin: .zero, size: SetupHint.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.appearance = settings.options.appearance.value
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        let view = NSHostingView(
            rootView: SetupHint(
                model: model,
                dragging: { [weak self] active in
                    self?.dragging = active
                    if !active {
                        self?.recheck()
                        self?.frontChanged()
                    }
                },
                send: { [weak self] in self?.send($0) }))
        view.sizingOptions = []
        panel.contentView = view
        panel.delegate = self
        hint = panel
    }

    private func placeHint() {
        guard tracking, !dragging, !protected, inSystemSettings else { return }
        if hint == nil { makeHint() }
        guard let hint else { return }
        let target = desktop.settingsFrame()
        let screen = target.flatMap { NSScreen.owning(flip($0)) } ?? guide?.screen ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        nextAnchor = CACurrentMediaTime() + (target == nil ? 0.35 : 1.2)
        let rect = SetupAnchor.guideFrame(for: SetupHint.size, beside: target, within: area, step: model.flow.step)
        if !movingCard || !area.intersects(hint.frame) {
            if rect != hint.frame { hint.setFrame(rect, display: false) }
        }
        if let target {
            let direction: String
            if hint.frame.maxY <= target.minY {
                direction = "arrow.up"
            } else if hint.frame.minY >= target.maxY {
                direction = "arrow.down"
            } else {
                direction = hint.frame.midX > target.midX ? "arrow.left" : "arrow.right"
            }
            if model.direction != direction { model.direction = direction }
        }
        if !hint.isVisible && desktop.interactive {
            appear(hint)
            hint.orderFrontRegardless()
        }
        if guide?.isVisible == true { guide?.orderOut(nil) }
    }

    private func appear(_ window: NSWindow) {
        guard animation else {
            window.alphaValue = 1
            return
        }
        window.alphaValue = 0.1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
    }
}
