import AppKit
import SwiftUI

@MainActor
final class StatusController: NSObject, NSPopoverDelegate {
    let settings: Settings
    private let host: SettingsWindow
    private let hub: EventHub
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let toast = Toast()
    private var previous: WindowTarget?
    private var screen: CGDirectDisplayID = 0

    init(settings: Settings, host: SettingsWindow, hub: EventHub) {
        self.settings = settings
        self.host = host
        self.hub = hub
        super.init()
        item.button?.target = self
        item.button?.action = #selector(clicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.setAccessibilityLabel(L10n.brand)
        popover.behavior = .transient
        popover.delegate = self
        hub.tiling.placement.notify = { [weak self] text in
            guard let self else { return }
            self.toast.show(text, motion: self.settings.options.motion)
        }
        settings.library.recall = { [weak self] layout, id in
            guard let self else { return }
            let ticket = self.hub.tiling.placement.token
            AXFrameApplier.afterUpdates { [weak self] in
                guard let self, self.settings.running, self.hub.tiling.placement.token == ticket else { return }
                self.hub.tiling.interrupt()
                self.hub.tiling.placement.recall(layout, display: id)
            }
        }
        sync()
    }

    private static let glyph: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            let pane = NSBezierPath(
                roundedRect: CGRect(x: 1.5, y: 6.5, width: 10, height: 10),
                xRadius: 2.4, yRadius: 2.4)
            pane.fill()
            let corner = NSBezierPath()
            corner.lineCapStyle = .round
            corner.lineWidth = 2.5
            corner.move(to: NSPoint(x: 4.25, y: 2.25))
            corner.line(to: NSPoint(x: 11.75, y: 2.25))
            corner.curve(
                to: NSPoint(x: 15.75, y: 6.25),
                controlPoint1: NSPoint(x: 14.25, y: 2.25),
                controlPoint2: NSPoint(x: 15.75, y: 3.75))
            corner.line(to: NSPoint(x: 15.75, y: 13.75))
            corner.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()

    func sync() {
        let warning = !settings.trusted || settings.waitingForTap || settings.takeoverError != nil
        let name = warning ? "exclamationmark.triangle" : "pause.circle"
        item.button?.image =
            warning || settings.paused
            ? NSImage(systemSymbolName: name, accessibilityDescription: L10n.brand)
            : Self.glyph
        item.button?.toolTip = L10n.text("app.popover.status", L10n.brand, settings.status)
    }

    #if DEBUG || ISLE_LAB
        var testPopover: NSPopover { popover }
        var testTarget: WindowTarget? { previous }
        func testShow() {
            if let button = item.button {
                clicked(button)
            }
        }
    #endif

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if popover.isShown {
            dismiss()
            return
        }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true
        {
            return showMenu(sender)
        }
        let target = settings.running ? SystemWindow.frontmost() : nil
        previous = target.flatMap { settings.options.excludes($0.pid) ? nil : $0 }
        screen = (NSScreen.at(MainLoop.pointer) ?? NSScreen.main)?.displayID ?? 0
        popover.animates = settings.options.motion
        popover.appearance = settings.options.appearance.value
        let view = StatusPopover(
            settings: settings, library: settings.library, focused: previous?.owner?.localizedName,
            run: { [weak self] action in self?.perform(action) },
            show: { [weak self] pane in self?.open(pane) },
            setup: { [weak self] in
                self?.dismiss()
                self?.settings.beginSetup?(nil)
            },
            recall: { [weak self] layout in
                guard let self else { return }
                self.dismiss()
                self.settings.library.recall?(layout, self.screen)
            })
        popover.contentViewController = NSHostingController(rootView: view)
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    private func dismiss() {
        // Complete this action synchronously before a new layout or settings
        // window takes focus. The next presentation opts back into animation.
        popover.animates = false
        popover.close()
    }

    func popoverDidClose(_ notification: Notification) {
        // A delayed close can arrive after the user has opened a second popover.
        if !popover.isShown { popover.contentViewController = nil }
    }

    private func open(_ pane: Pane) {
        dismiss()
        host.show(pane)
    }

    private func perform(_ action: Action) {
        let target = previous
        dismiss()
        AXFrameApplier.afterUpdates { [weak self] in
            guard let self, self.settings.running else { return }
            self.hub.tiling.interrupt()
            self.hub.tiling.placement.perform(action, on: target)
        }
    }

    private func showMenu(_ button: NSStatusBarButton) {
        let menu = NSMenu()
        func add(_ title: String, _ tag: Int, on: Bool? = nil, key: String = "") {
            let item = menu.addItem(withTitle: title, action: #selector(menuCommand(_:)), keyEquivalent: key)
            item.target = self
            item.tag = tag
            if let on { item.state = on ? .on : .off }
        }
        add(L10n.text("app.menu.preferences", L10n.brand), 0, key: ",")
        add(L10n.text("settings.setup.menu"), 7)
        add(settings.paused ? L10n.text("app.menu.resume") : L10n.text("app.menu.pause", L10n.brand), 1)
        menu.addItem(.separator())
        add(L10n.text("app.menu.controlDrag"), 2, on: settings.options.controlDrag)
        add(L10n.text("app.menu.edge"), 3, on: settings.options.edge)
        add(L10n.text("app.menu.island"), 4, on: settings.options.quickIsland)
        add(L10n.text("app.menu.switcher"), 5, on: settings.options.commandTab)
        menu.addItem(.separator())
        add(
            settings.willHandBack
                ? L10n.text("app.menu.quitRestore", L10n.brand) : L10n.text("app.menu.quit", L10n.brand),
            6, key: "q")
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 4), in: button)
    }

    @objc private func menuCommand(_ sender: NSMenuItem) {
        switch sender.tag {
        case 0: host.show()
        case 1: settings.paused.toggle()
        case 2: settings.options.controlDrag.toggle()
        case 3: settings.options.edge.toggle()
        case 4: settings.options.quickIsland.toggle()
        case 5: settings.options.commandTab.toggle()
        case 6: NSApp.terminate(nil)
        case 7: settings.beginSetup?(nil)
        default: break
        }
    }
}

struct StatusPopover: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var settings: Settings
    @ObservedObject var library: LayoutLibrary
    let focused: String?
    let run: (Action) -> Void
    let show: (Pane) -> Void
    var setup: (() -> Void)? = nil
    let recall: (SavedLayout) -> Void

    var body: some View {
        let reconnecting = settings.waitingForTap && !settings.secure
        let status = reconnecting ? L10n.text("app.popover.reconnecting") : settings.status
        let pauseTitle = settings.paused ? L10n.text("app.popover.resume") : L10n.text("app.popover.pause")
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(nsImage: UI.icon).resizable().interpolation(.high).frame(width: 39, height: 39)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.brand).font(.system(size: 16, weight: .bold, design: .rounded))
                    Button { setup?() } label: {
                        HStack(spacing: 4) {
                            StatusDot(on: settings.running && !reconnecting && !settings.secure)
                            Text(status).font(.system(size: 12))
                            Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold))
                        }.frame(minHeight: 20).foregroundStyle(.primary.opacity(0.78)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(L10n.text("settings.setup.menu"))
                    .accessibilityLabel(L10n.text("settings.setup.title"))
                    .accessibilityValue(settings.status)
                }
                Spacer()
                Button {
                    settings.paused.toggle()
                } label: {
                    Image(systemName: settings.paused ? "play.fill" : "pause.fill").imageScale(.small)
                }.buttonStyle(PlainIcon())
                    .accessibilityLabel(pauseTitle).help(pauseTitle)
                Button {
                    show(.home)
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(PlainIcon())
                .accessibilityLabel(L10n.text("app.popover.settings"))
                .help(L10n.text("app.popover.settings")).keyboardShortcut(",", modifiers: .command)
            }
            if !settings.trusted || reconnecting {
                Button(reconnecting ? L10n.text("app.popover.checkInput") : L10n.text("app.popover.access")) {
                    setup?()
                }.buttonStyle(.borderedProminent)
            } else if settings.running {
                DividerLine()
                HStack {
                    Text(focused ?? L10n.text("app.popover.select"))
                        .font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Spacer()
                    Button {
                        run(.undo)
                    } label: {
                        Label(L10n.text("app.menu.undo"), systemImage: "arrow.uturn.backward")
                            .font(.system(size: 12)).frame(minHeight: 22).contentShape(Rectangle())
                    }.buttonStyle(.plain).fixedSize()
                        .disabled(settings.undoTitle == nil)
                        .help(
                            settings.undoTitle.map { L10n.text("app.popover.undo", $0) }
                                ?? L10n.text("app.history.empty"))
                }
                VStack(spacing: 6) {
                    tileRow(Action.halves)
                    tileRow(Action.corners)
                    tileRow(Action.thirds)
                }.disabled(focused == nil)
                VStack(spacing: 1) {
                    command(.pair)
                    command(.solo)
                    command(.restore)
                    if NSScreen.screens.count > 1 { command(.nextDisplay) }
                    HStack(spacing: 6) {
                        command(.maximize)
                        command(.center)
                    }
                }.disabled(focused == nil)
                if !library.layouts.isEmpty {
                    DividerLine()
                    ForEach(library.layouts.prefix(3)) { layout in
                        Button {
                            recall(layout)
                        } label: {
                            HStack {
                                MiniLayout(frames: layout.slots.map(\.unit), active: 0)
                                    .frame(width: 22, height: 15)
                                Text(layout.name).lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(PopoverRow())
                    }
                }
            } else if settings.takeoverError != nil {
                Button(L10n.text("app.popover.takeover")) { show(.general) }.buttonStyle(.borderedProminent)
            }
            DividerLine()
            HStack(spacing: 8) {
                Button {
                    show(.library)
                } label: {
                    Label(L10n.text("app.popover.layouts"), systemImage: "bookmark")
                }.buttonStyle(.plain)
                Spacer()
                Button(settings.willHandBack ? L10n.text("app.popover.quitRestore") : L10n.text("app.popover.quit")) {
                    NSApp.terminate(nil)
                }.buttonStyle(.plain)
                    .keyboardShortcut("q")
            }.font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.72)).padding(.horizontal, 4)
        }.padding(16).frame(width: settings.willHandBack ? 345 : 314).fixedSize(horizontal: false, vertical: true)
            .environment(\.windowTint, settings.options.tint)
            .tint(settings.options.tint.control(scheme)).accentColor(settings.options.tint.control(scheme))
    }

    private func tileRow(_ actions: [Action]) -> some View {
        HStack(spacing: 6) {
            ForEach(actions) { action in
                Button {
                    run(action)
                } label: {
                    GeometryReader { g in
                        let area = CGRect(origin: .zero, size: g.size)
                        let slot = action.tile?.frame(area, gap: 0) ?? area
                        RoundedRectangle(cornerRadius: 4)
                            .fill(settings.options.tint == .pull ? Tint.graphite : Color.clear)
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1))
                        RoundedRectangle(cornerRadius: 2.5).fill(settings.options.tint.fill)
                            .frame(width: max(2, slot.width - 4), height: max(2, slot.height - 4))
                            .position(slot.center)
                    }.frame(width: 29, height: 19).frame(maxWidth: .infinity)
                }.buttonStyle(PopoverRow(tile: true)).help(action.title).accessibilityLabel(action.title)
            }
        }
    }
    private func command(_ action: Action) -> some View {
        Button {
            run(action)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: action.icon).frame(width: 17).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(action.title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 2)
                if let hotkey = settings.options.hotkeys[action.rawValue] {
                    Text(hotkey.title).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                }
            }
        }.buttonStyle(PopoverRow())
    }
}

private struct PopoverRow: ButtonStyle {
    var tile = false
    func makeBody(configuration: Configuration) -> some View {
        Row(label: configuration.label, pressed: configuration.isPressed, tile: tile)
    }
    private struct Row: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let tile: Bool
        @State private var hover = false
        @Environment(\.windowTint) private var tint
        @Environment(\.isEnabled) var enabled
        var body: some View {
            label.padding(.horizontal, 7).frame(height: tile ? 33 : 29)
                .background(
                    (hover || pressed) && enabled
                        ? tint.fill.opacity(pressed ? 0.32 : 0.19)
                        : Color.primary.opacity(tile ? 0.055 : 0), in: RoundedRectangle(cornerRadius: 7)
                )
                .opacity(enabled ? 1 : 0.45).contentShape(Rectangle()).onHover { hover = $0 }
        }
    }
}

@MainActor
private final class Toast {
    private let label = NSTextField(labelWithString: "")
    private lazy var panel: Overlay = {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.state = .active
        view.blendingMode = .behindWindow
        view.wantsLayer = true
        view.layer?.cornerRadius = 15
        view.layer?.masksToBounds = true
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        view.addSubview(label)
        return Overlay(view, level: NSWindow.Level.statusBar.rawValue)
    }()
    private var timer: Timer?
    func show(_ text: String, motion: Bool) {
        guard let screen = NSScreen.at(MainLoop.pointer) ?? NSScreen.main else { return }
        timer?.invalidate()
        timer = nil
        let rect = screen.visibleFrame
        label.stringValue = text
        label.sizeToFit()
        let width = min(430, label.frame.width + 38)
        label.frame = NSRect(x: 12, y: 11, width: width - 24, height: 18)
        panel.setFrame(
            CGRect(x: (rect.midX - width / 2).rounded(), y: rect.minY + 62, width: width, height: 40), display: true
        )
        // Replace any in-flight fade on the same animator before presenting new text.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.orderFrontRegardless()
        let fade: TimeInterval = motion ? 0.12 : 0
        timer = MainLoop.timer(1.55 - fade) { [weak self] source in
            guard let self, self.timer === source else { return }
            let finish: @MainActor @Sendable () -> Void = { [weak self, weak source] in
                guard let self, let source, self.timer === source else { return }
                self.timer = nil
                self.panel.orderOut(nil)
            }
            guard motion else { return finish() }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = fade
                self.panel.animator().alphaValue = 0
            } completionHandler: {
                DispatchQueue.main.async(execute: finish)
            }
        }
    }
}
