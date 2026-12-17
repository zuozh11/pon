import Cocoa
@preconcurrency import ScreenCaptureKit

enum CandidateLabels {
    /// Reserve the ordinal fallback for every sibling. Prepending the app's
    /// name can turn otherwise distinct titles into the same displayed text.
    static func distinct(_ names: [WindowTarget: String], app: String, total: Int) -> [WindowTarget: String] {
        let values = names.filter { !$0.value.isEmpty && $0.value != app }.mapValues {
            $0.hasPrefix(app + " ") ? $0 : app + " · " + $0
        }
        let counts = Dictionary(grouping: values.values, by: { $0 }).mapValues(\.count)
        let reserved = Set((0..<total).map { app + " · " + String($0 + 1) })
        return values.filter { counts[$0.value] == 1 && !reserved.contains($0.value) }
    }
}

private struct Candidate {
    let owner: NSRunningApplication
    let target: WindowTarget
    let icon: NSImage?
}

private final class ChoicePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var dismiss: (() -> Void)?
    var selectionRetry: DispatchWorkItem?
    var reservedHeight: CGFloat = 0
    override func cancelOperation(_ sender: Any?) { dismiss?() }
    override func mouseDown(with event: NSEvent) { dismiss?() }
}
/// The hint stays legible over both bright and dark material, and never
/// competes with the preview cards for keyboard focus.
private final class ChoiceHint: NSView {
    init(several: Bool, dark: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        layer?.backgroundColor = NSColor(white: dark ? 0.08 : 0.98, alpha: solid ? 1 : 0.84).cgColor
        layer?.borderColor = NSColor(white: dark ? 1 : 0, alpha: 0.1).cgColor
        layer?.borderWidth = 0.5
        var parts = [("Tab", L10n.text("app.choice.window"))]
        if several { parts.append(("↑ ↓", L10n.text("app.choice.slot"))) }
        parts += [("↩", L10n.text("app.choice.place")), ("esc", L10n.text("app.choice.end"))]
        var x: CGFloat = 10
        let ink = NSColor(white: dark ? 0.96 : 0.12, alpha: 1)
        for (key, action) in parts {
            let cap = NSTextField(labelWithString: key)
            cap.font = .systemFont(ofSize: key == "↩" ? 13 : 11.5, weight: .semibold)
            cap.textColor = ink
            cap.alignment = .center
            cap.sizeToFit()
            let width = max(22, ceil(cap.frame.width) + 6)
            let plate = NSView(frame: .init(x: x, y: 5, width: width, height: 18))
            plate.wantsLayer = true
            plate.layer?.cornerRadius = 4.5
            plate.layer?.backgroundColor = NSColor(white: dark ? 1 : 0, alpha: dark ? 0.13 : 0.075).cgColor
            plate.layer?.borderColor = NSColor(white: dark ? 1 : 0, alpha: 0.16).cgColor
            plate.layer?.borderWidth = 0.5
            cap.frame = CGRect(x: 0, y: floor((18 - cap.frame.height) / 2), width: width, height: cap.frame.height)
            plate.addSubview(cap)
            addSubview(plate)
            x += width + 3
            let label = NSTextField(labelWithString: action)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = ink
            label.sizeToFit()
            label.setFrameOrigin(.init(x: x, y: floor((28 - label.frame.height) / 2)))
            addSubview(label)
            x += ceil(label.frame.width) + 11
        }
        setFrameSize(.init(width: x - 1, height: 28))
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var allowsVibrancy: Bool { false }
}

private final class Card: NSButton {
    override var isFlipped: Bool { false }
    private let picture = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private var hasPreview = false
    private var hovered = false
    var focused = false { didSet { if oldValue != focused { needsDisplay = true } } }
    var accent = NSColor.controlAccentColor
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // The label and preview are visual content. The entire tile is one button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
    override func draw(_ dirtyRect: NSRect) {
        let focusRing = isEnabled && focused
        let hover = isEnabled && hovered
        let inset: CGFloat = focusRing ? 1.5 : 1
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 15, yRadius: 15)
        if focusRing {
            accent.withAlphaComponent(0.19).setFill()
        } else {
            let opacity: CGFloat = isEnabled && isHighlighted ? 0.15 : (hover ? 0.10 : 0.045)
            NSColor.labelColor.withAlphaComponent(opacity).setFill()
        }
        path.fill()
        if focusRing {
            accent.setStroke()
            path.lineWidth = 3
        } else {
            (hover ? NSColor.tertiaryLabelColor : NSColor.separatorColor).setStroke()
            path.lineWidth = hover ? 1 : 0.5
        }
        path.stroke()
    }
    func configure(name: String, icon: NSImage?) {
        isBordered = false
        title = ""
        setAccessibilityLabel(name)
        caption.stringValue = name
        caption.font = .systemFont(ofSize: 14, weight: .medium)
        caption.textColor = .labelColor
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingTail
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.image = icon
        addSubview(picture)
        addSubview(caption)
    }
    func identify(_ label: String) {
        caption.stringValue = label
        caption.lineBreakMode = .byTruncatingMiddle
        toolTip = label
        setAccessibilityLabel(label)
    }
    func showPreview(_ image: NSImage) {
        hasPreview = true
        picture.image = image
        needsLayout = true
    }
    override func layout() {
        super.layout()
        caption.frame = CGRect(x: 6, y: 12, width: max(1, bounds.width - 12), height: 20)
        if hasPreview {
            picture.frame = CGRect(
                x: 12, y: 40, width: max(1, bounds.width - 24), height: max(1, bounds.height - 52))
        } else {
            let size = max(1, min(88, bounds.width - 24, bounds.height - 52))
            picture.frame = CGRect(
                x: bounds.midX - size / 2, y: 29 + (bounds.height - 29 - size) / 2, width: size,
                height: size)
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        )
    }
    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }
}
@MainActor
final class Companion {
    var options = Preferences()
    var recents: [WindowTarget] = []
    private var focus: (panel: Int, card: Int)?
    private var panels: [ChoicePanel] = []
    var active: Bool { !choices.isEmpty }
    private var choices: [Candidate] = []
    private var canPreview = false
    private var unresolvedSource: pid_t?
    typealias Selection = (Window, WindowTarget, CGRect, CGRect, @escaping (Bool) -> Void) -> Void
    private var select: Selection?
    var dismiss: (() -> Void)?
    // Lock one destination and one window at a time. Other slots remain usable
    // while a slow application acknowledges the previous selection.
    private var pending: [ObjectIdentifier: WindowTarget] = [:]
    private var availablePanels: [ChoicePanel] { panels.filter { pending[ObjectIdentifier($0)] == nil } }
    private var availableChoices: [Candidate] { choices.filter { !pending.values.contains($0.target) } }
    private func refreshAvailability() {
        setFocus(nil)
        let busy = Set(pending.values.map { Int($0.number) })
        for panel in panels {
            for case let card as Card in panel.contentView?.subviews ?? [] {
                let available = !busy.contains(card.tag)
                card.isEnabled = available
                card.alphaValue = available ? 1 : 0.35
            }
        }
    }

    private func cancel() {
        if let dismiss { dismiss() } else { close() }
    }
    private var thumbnails: Task<Void, Never>?
    private var titles: Task<Void, Never>?
    var visible: Bool { panels.contains { $0.isVisible } }
    func handle(code: UInt16, shift: Bool) -> Bool {
        if code == 53 && active {
            cancel()
            return true
        }
        let panels = availablePanels
        let choices = availableChoices
        guard visible, !choices.isEmpty, !panels.isEmpty else { return false }
        let previous = focus
        var current = previous ?? (panel: 0, card: 0)
        func wrap(_ n: Int, _ size: Int) -> Int { ((n % size) + size) % size }
        switch code {
        case 48, 123, 124:
            let step = (code == 123 || (code == 48 && shift)) ? -1 : 1
            current.card = wrap(previous == nil ? (step < 0 ? -1 : 0) : current.card + step, choices.count)
        case 125, 126:
            current.panel = wrap(current.panel + (code == 125 ? 1 : -1), panels.count)
        case 36, 76:
            panels[current.panel].selectionRetry?.cancel()
            choose(choices[current.card], in: panels[current.panel], attemptsLeft: 3)
            return true
        default: return false
        }
        setFocus(current)
        return true
    }

    private func setFocus(_ new: (panel: Int, card: Int)?) {
        focus = new
        let choices = availableChoices
        let panels = availablePanels
        for (i, panel) in panels.enumerated() {
            for case let card as Card in panel.contentView?.subviews ?? [] {
                card.focused =
                    new.map {
                        $0.panel == i && choices.indices.contains($0.card)
                            && card.tag == Int(choices[$0.card].target.number)
                    } ?? false
            }
        }
    }

    func close() {
        focus = nil
        thumbnails?.cancel()
        thumbnails = nil
        titles?.cancel()
        titles = nil
        for panel in panels {
            panel.selectionRetry?.cancel()
            panel.orderOut(nil)
        }
        panels = []
        choices = []
        unresolvedSource = nil
        select = nil
        pending.removeAll(keepingCapacity: true)
    }
    var requestPreviewSetup: (() -> Void)?
    @objc private func requestPreviews() {
        close()
        requestPreviewSetup?()
    }
    @objc private func choose(_ sender: NSButton) {
        guard let panel = sender.window as? ChoicePanel,
            let candidate = choices.first(where: { $0.target.number == sender.tag })
        else { return }
        panel.selectionRetry?.cancel()
        choose(candidate, in: panel, attemptsLeft: 3)
    }
    // With more than one empty slot the user still needs to choose a position.
    private var automaticChoice: Candidate? {
        guard pending.isEmpty, options.autoFill, panels.count == 1, choices.count == 1,
            let candidate = choices.first,
            candidate.target.pid != unresolvedSource
        else { return nil }
        return candidate
    }
    @discardableResult
    private func fillLastSlot() -> Bool {
        guard let candidate = automaticChoice, let panel = panels.first else { return false }
        panel.orderOut(nil)
        panel.selectionRetry?.cancel()
        choose(candidate, in: panel, attemptsLeft: 3)
        return true
    }
    private func choose(_ candidate: Candidate, in panel: ChoicePanel, attemptsLeft: Int) {
        // A thumbnail can outlive the geometry it was captured at. Match the
        // same on-screen window again and allow AX to catch up before dismissing.
        let key = ObjectIdentifier(panel)
        guard pending[key] == nil, !pending.values.contains(candidate.target),
            panels.contains(panel), choices.contains(where: { $0.target == candidate.target })
        else { return }
        if candidate.owner.isTerminated { return removeChoice(candidate.target) }
        guard let frame = candidate.target.currentFrame,
            let window = candidate.target.resolve(at: frame)
        else {
            guard attemptsLeft > 1 else {
                if panel.isVisible { NSSound.beep() } else { panel.orderFrontRegardless() }
                return
            }
            let retry = DispatchWorkItem { [weak self, weak panel] in
                guard let self, let panel else { return }
                self.choose(candidate, in: panel, attemptsLeft: attemptsLeft - 1)
            }
            panel.selectionRetry = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: retry)
            return
        }
        setFocus(nil)
        guard let select else { return }
        let destination = flip(panel.frame)
        panel.orderOut(nil)
        pending[key] = candidate.target
        refreshAvailability()
        candidate.owner.activate(options: [])
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        select(window, candidate.target, frame, destination) { [weak self, weak panel] success in
            guard let self, let panel, self.panels.contains(panel),
                self.pending[key] == candidate.target
            else { return }
            self.pending[key] = nil
            self.refreshAvailability()
            guard success else {
                panel.orderFrontRegardless()
                return
            }
            self.panels.removeAll { $0 === panel }
            self.removeChoice(candidate.target)
            self.fillLastSlot()
        }
    }

    private func removeChoice(_ target: WindowTarget) {
        guard let index = choices.firstIndex(where: { $0.target == target }) else { return }
        setFocus(nil)
        choices.remove(at: index)
        if panels.isEmpty || choices.isEmpty {
            close()
        } else {
            for remaining in panels {
                remaining.contentView?.viewWithTag(Int(target.number))?.removeFromSuperview()
                layoutCards(in: remaining)
            }
        }
    }
    // Start only after a drop. Keep the panels hidden until placement is confirmed.
    func prepare(_ slots: [CGRect], excluding w: Window, screen: CGRect) {
        close()
        var pid: pid_t = 0
        guard AXUIElementGetPid(w.element, &pid) == .success else { return }
        let current = w.frame
        let original = w.target
        unresolvedSource = original == nil ? pid : nil
        for (target, f) in WindowTarget.visible() {
            if target == original { continue }
            if original == nil, target.pid == pid, let current, f.matchesPlacement(current, tolerance: 2) {
                unresolvedSource = nil
                continue
            }
            guard f.width > 100, f.height > 70, screen.contains(CGPoint(x: f.midX, y: f.midY)),
                let owner = NSRunningApplication(processIdentifier: target.pid),
                owner.activationPolicy == .regular, !options.excludes(target.pid)
            else { continue }
            choices.append(Candidate(owner: owner, target: target, icon: owner.icon))
        }
        guard !choices.isEmpty else { return }
        choices.sort {
            (recents.firstIndex(of: $0.target) ?? Int.max) < (recents.firstIndex(of: $1.target) ?? Int.max)
        }
        panels = slots.map {
            ChoicePanel(
                contentRect: flip($0), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
                defer: false)
        }
        // The hidden panel holds the destination and any retry until placement is confirmed.
        let authorized = CGPreflightScreenCaptureAccess()
        canPreview = authorized && options.thumbnails
        if #available(macOS 14, *), canPreview && automaticChoice == nil { loadPreviews() }
        let groups = Dictionary(grouping: choices.map(\.target), by: \.pid)
        for p in panels {
            p.appearance = options.appearance.value
            let rect = p.frame
            p.dismiss = { [weak self] in self?.cancel() }
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .floating
            p.hidesOnDeactivate = false
            p.animationBehavior = .none
            let bg = NSVisualEffectView(frame: CGRect(origin: .zero, size: rect.size))
            let dark = p.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            bg.material = dark ? .hudWindow : .popover
            bg.state = .active
            bg.blendingMode = .behindWindow
            bg.wantsLayer = true
            bg.layer?.cornerRadius = 18
            bg.layer?.masksToBounds = true
            p.contentView = bg
            if #available(macOS 14, *), options.thumbnails, !authorized, rect.width > 252, rect.height > 197 {
                let button = NSButton(
                    title: L10n.text("app.choice.previews"), target: self, action: #selector(requestPreviews))
                button.bezelStyle = .rounded
                button.toolTip = L10n.text("app.choice.permission")
                button.sizeToFit()
                button.setFrameOrigin(CGPoint(x: (rect.width - button.frame.width) / 2, y: 18))
                bg.addSubview(button)
                p.reservedHeight = 80
            }
            let hint = ChoiceHint(several: panels.count > 1, dark: dark)
            if rect.width > hint.frame.width + 24, rect.height > 250 {
                let bottom: CGFloat = p.reservedHeight > 0 ? 55 : 14
                hint.setFrameOrigin(.init(x: floor((rect.width - hint.frame.width) / 2), y: bottom))
                bg.addSubview(hint)
                p.reservedHeight = bottom + hint.frame.height + 4
            }
            var counters: [pid_t: Int] = [:]
            for c in choices {
                let card = Card(frame: .zero)
                card.target = self
                card.action = #selector(choose(_:))
                card.tag = Int(c.target.number)
                card.accent = options.tint.color
                var label = c.owner.localizedName ?? L10n.text("app.window.fallback")
                if (groups[c.target.pid]?.count ?? 0) > 1 {
                    counters[c.target.pid, default: 0] += 1
                    label += " · " + String(counters[c.target.pid] ?? 1)
                }
                card.configure(name: label, icon: c.icon)
                bg.addSubview(card)
            }
            layoutCards(in: p)
        }
        loadTitles(for: groups)
    }

    /// Only disambiguate multiple windows of the same app. Query each owner
    /// once, away from the event tap. The ordinal stays when titles coincide.
    private func loadTitles(for groups: [pid_t: [WindowTarget]]) {
        let duplicates = groups.filter { $0.value.count > 1 }
        guard !duplicates.isEmpty, SystemWindow.supportsNumbers else { return }
        titles = Task.detached(priority: .userInitiated) { [weak self] in
            for (pid, targets) in duplicates {
                guard !Task.isCancelled else { return }
                let app = SystemWindow.application(pid, timeout: 0.035)
                guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { continue }
                var labels: [WindowTarget: String] = [:]
                let allowed = Set(targets)
                for window in windows {
                    guard !Task.isCancelled else { return }
                    guard let target = WindowTarget(window), allowed.contains(target) else { continue }
                    AXUIElementSetMessagingTimeout(window, 0.035)
                    guard let title = attribute(window, kAXTitleAttribute) as? String else { continue }
                    let clean = title.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { labels[target] = clean }
                }
                await self?.applyTitles(labels, groupSize: targets.count)
            }
        }
    }

    private func applyTitles(_ names: [WindowTarget: String], groupSize: Int) {
        guard !Task.isCancelled, let pid = names.keys.first?.pid,
            let app = choices.first(where: { $0.target.pid == pid })?.owner.localizedName
        else { return }
        for (target, caption) in CandidateLabels.distinct(names, app: app, total: groupSize)
        where choices.contains(where: { $0.target == target }) {
            for panel in panels {
                let card = panel.contentView?.viewWithTag(Int(target.number)) as? Card
                card?.identify(caption)
            }
        }
    }

    func show(
        afterPlacingAt destination: CGRect,
        action: @escaping Selection
    ) {
        // AX may still report the previous position at mouse-up. Only in that case,
        // use the confirmed destination to exclude the dragged window.
        if let pid = unresolvedSource {
            for (target, frame) in WindowTarget.visible()
            where target.pid == pid && frame.matchesPlacement(destination) {
                removeChoice(target)
                unresolvedSource = nil
            }
        }
        guard !panels.isEmpty else { return }
        select = action
        if fillLastSlot() { return }
        for p in panels { p.orderFrontRegardless() }
        panels.first?.makeKey()
    }

    private func layoutCards(in panel: ChoicePanel) {
        guard let bg = panel.contentView else { return }
        let cards = bg.subviews.compactMap { $0 as? Card }
        let rect = bg.bounds
        let width = max(1, rect.width - 32)
        let height = max(1, rect.height - 32 - panel.reservedHeight)
        let columns = max(
            1, min(cards.count, Int(ceil(sqrt(Double(cards.count) * width / height * 0.76)))))
        let rows = (cards.count + columns - 1) / columns
        let cellW = min(canPreview ? 320 : 210, width / CGFloat(columns))
        let cellH = min(canPreview ? 250 : 164, height / CGFloat(rows))
        for (i, card) in cards.enumerated() {
            let count = min(columns, cards.count - (i / columns) * columns)
            let x = (rect.width - CGFloat(count) * cellW) / 2 + CGFloat(i % columns) * cellW
            let y =
                (rect.height + panel.reservedHeight + CGFloat(rows) * cellH) / 2 - CGFloat(i / columns + 1)
                * cellH
            card.frame = CGRect(x: x, y: y, width: cellW, height: cellH).insetBy(dx: 4, dy: 4)
        }
    }

    // Capture once per window even when several slots offer the same choices.
    @available(macOS 14, *)
    private func loadPreviews() {
        let numbers = Set(choices.map { $0.target.number })
        thumbnails = Task(priority: .userInitiated) { [weak self] in
            guard
                let content = try? await SCShareableContent.excludingDesktopWindows(
                    true, onScreenWindowsOnly: true)
            else { return }
            // Bound concurrent captures on crowded desktops. A slow app should not
            // hold up every other thumbnail or the first click.
            let windows = content.windows.filter { numbers.contains($0.windowID) }
            await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
                var pending = windows.makeIterator()
                func enqueue(_ window: SCWindow) {
                    group.addTask { (window.windowID, await Self.capture(window)) }
                }
                for _ in 0..<min(3, windows.count) {
                    if let window = pending.next() { enqueue(window) }
                }
                while let (number, cg) = await group.next() {
                    if Task.isCancelled { return }
                    if let next = pending.next() { enqueue(next) }
                    guard let cg else { continue }
                    self?.display(cg, for: number)
                }
            }
        }
    }

    @MainActor private func display(_ cg: CGImage, for number: CGWindowID) {
        guard !Task.isCancelled else { return }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        for panel in panels {
            let card = panel.contentView?.viewWithTag(Int(number)) as? Card
            card?.showPreview(image)
        }
    }

    @available(macOS 14, *)
    nonisolated static func capture(_ window: SCWindow) async -> CGImage? {
        guard !Task.isCancelled, window.frame.width > 0, window.frame.height > 0 else { return nil }
        let config = SCStreamConfiguration()
        let scale = min(600 / window.frame.width, 420 / window.frame.height)
        config.width = max(1, Int(window.frame.width * scale))
        config.height = max(1, Int(window.frame.height * scale))
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        let filter = SCContentFilter(desktopIndependentWindow: window)
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
