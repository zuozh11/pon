import AppKit

// Only the explicit Quit commands ask. macOS logout and Sparkle must remain unattended.
@MainActor
func confirmPullQuit() {
    guard NSApp.modalWindow == nil else { return }
    let alert = NSAlert()
    alert.messageText = L10n.text("app.menu.quit.confirm", L10n.brand)
    alert.informativeText = L10n.text("app.menu.quit.detail", L10n.brand)
    alert.addButton(withTitle: L10n.text("app.menu.quit", L10n.brand))
    alert.addButton(withTitle: L10n.text("app.menu.cancel")).keyEquivalent = "\u{1b}"
    if !NSApp.isActive {
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }
    if alert.runModal() == .alertFirstButtonReturn { NSApp.terminate(nil) }
}

@MainActor
final class StatusController: NSObject, NSMenuDelegate {
    private let settings: Settings
    private let host: SettingsWindow
    private let hub: EventHub
    private var item: NSStatusItem?
    private let toast = Toast()

    private struct Command {
        let action: Action
        let target: WindowTarget?
    }

    init(settings: Settings, host: SettingsWindow, hub: EventHub) {
        self.settings = settings
        self.host = host
        self.hub = hub
        super.init()
        hub.tiling.placement.notify = { [weak self] text in
            guard let self else { return }
            self.toast.show(text, motion: self.settings.options.motion)
        }
        sync()
    }

    // Keep the original 29:24 proportions. AppKit tints the transparent
    // template for the current menu bar appearance, including when selected.
    private static let glyph: NSImage? = {
        guard let url = Bundle.main.url(forResource: "MenuBar", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 21.75, height: 18)
        image.isTemplate = true
        return image
    }()

    func sync() {
        // Don't allocate a visible item on a hidden launch. Keep the placement
        // feedback callback above alive independently of the menu.
        guard settings.options.showMenuBarIcon else {
            item?.isVisible = false
            return
        }
        if item == nil {
            let entry = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            entry.button?.setAccessibilityLabel(L10n.brand)
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.delegate = self
            entry.menu = menu
            item = entry
        }
        guard let item else { return }
        if !item.isVisible { item.isVisible = true }
        let warning = !settings.trusted || settings.waitingForTap || settings.takeoverError != nil
        item.button?.image = warning || Self.glyph == nil
            ? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: L10n.brand)
            : Self.glyph
        item.button?.toolTip = L10n.brand
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let target: WindowTarget?
        if settings.running, let local = SettingsWindow.focusedTarget, local.isSettings {
            target = local
        } else if settings.running, let app = NSWorkspace.shared.frontmostApplication,
            !settings.options.excludes(app.processIdentifier) {
            target = SystemWindow.frontmost(app)
        } else {
            target = nil
        }
        Self.populate(menu, settings: settings, target: target, hasUpdate: PullUpdates.shared.hasUpdate, receiver: self)
    }

    // Bind each command to the window that was active when this menu opened.
    static func populate(
        _ menu: NSMenu, settings: Settings, target: WindowTarget?, hasUpdate: Bool, receiver: StatusController?
    ) {
        menu.removeAllItems()
        @discardableResult
        func add(_ title: String, _ symbol: String, _ selector: Selector, key: String = "") -> NSMenuItem {
            let entry = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            entry.target = receiver
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return entry
        }
        if hasUpdate {
            add(L10n.text("app.menu.update", L10n.brand), "arrow.down.circle", #selector(update))
            menu.addItem(.separator())
        }
        if !settings.trusted || settings.waitingForTap {
            add(L10n.text("settings.setup.menu"), "hand.raised", #selector(setup))
            menu.addItem(.separator())
        }
        if settings.running {
            let multipleDisplays = NSScreen.screens.count > 1
            let shortcuts = settings.options.activeHotkeys
            for action in Action.tools where action != .nextDisplay || multipleDisplays {
                if action == .undo { menu.addItem(.separator()) }
                let entry = add(action.title, action.icon, #selector(performCommand(_:)))
                // This status menu is rebuilt on opening. EventHub owns global shortcut handling.
                if let shortcut = shortcuts[action.rawValue], let key = shortcut.menuKeyEquivalent {
                    entry.allowsAutomaticKeyEquivalentLocalization = false
                    entry.allowsAutomaticKeyEquivalentMirroring = false
                    entry.keyEquivalent = key
                    entry.keyEquivalentModifierMask = shortcut.menuModifiers
                }
                entry.representedObject = Command(action: action, target: target)
                entry.isEnabled = action == .undo ? settings.undoTitle != nil : target != nil
            }
            menu.addItem(.separator())
        }
        add(L10n.text("app.menu.settings"), "gearshape", #selector(openSettings), key: ",")
        add(L10n.text("app.menu.quit", L10n.brand), "power", #selector(quit), key: "q")
    }

    @objc private func update() {
        if PullUpdates.shared.canCheck { PullUpdates.shared.check() } else { host.show(.about) }
    }

    @objc private func setup() { settings.beginSetup?(nil) }
    @objc private func openSettings() { host.show() }
    @objc private func quit() { confirmPullQuit() }

    @objc private func performCommand(_ sender: NSMenuItem) {
        guard sender.isEnabled, let command = sender.representedObject as? Command,
            command.action == .undo || command.target != nil
        else { return }
        let ticket = hub.tiling.placement.token
        AXFrameApplier.afterUpdates { [weak self] in
            guard let self, self.settings.running, self.hub.tiling.placement.token == ticket else { return }
            self.hub.tiling.interrupt()
            self.hub.tiling.placement.perform(command.action, on: command.target)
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
