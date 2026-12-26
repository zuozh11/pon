import Cocoa
import PonLayout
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
}

private final class ChoicePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var dismiss: (() -> Void)?
    var reservedHeight: CGFloat = 0
    override func cancelOperation(_ sender: Any?) { dismiss?() }
    override func mouseDown(with event: NSEvent) { dismiss?() }
}

private final class Card: NSButton {
    override var isFlipped: Bool { false }
    private let picture = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private var hasPreview = false
    private var hovered = false
    var focused = false { didSet { if oldValue != focused { updateFocus() } } }
    override var isEnabled: Bool { didSet { updateFocus() } }

    private func updateFocus() {
        caption.textColor = isEnabled && focused ? .black : .labelColor
        needsDisplay = true
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // The label and preview are visual content. The entire tile is one button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
    override func draw(_ dirtyRect: NSRect) {
        let focusRing = isEnabled && focused
        let hover = isEnabled && hovered
        let inset: CGFloat = focusRing ? 1.5 : 1
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 22, yRadius: 22)
        if focusRing {
            NSColor.ponYellow.setFill()
            NSBezierPath(roundedRect: caption.frame.insetBy(dx: 0, dy: -3), xRadius: 12, yRadius: 12).fill()
            NSColor.ponYellow.withAlphaComponent(0.12).setFill()
        } else {
            let opacity: CGFloat = isEnabled && isHighlighted ? 0.15 : (hover ? 0.10 : 0.045)
            NSColor.labelColor.withAlphaComponent(opacity).setFill()
        }
        path.fill()
        if focusRing {
            NSColor.ponYellow.setStroke()
            path.lineWidth = 3
        } else {
            guard hover || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast else { return }
            NSColor.secondaryLabelColor.setStroke()
            path.lineWidth = 1
        }
        path.stroke()
    }
    func configure(name: String, icon: NSImage?) {
        isBordered = false
        title = ""
        setAccessibilityLabel(name)
        caption.stringValue = name
        caption.font = .systemFont(ofSize: 13, weight: .semibold)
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
        needsLayout = true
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
        let width = min(max(1, bounds.width - 20), ceil(caption.intrinsicContentSize.width) + 24)
        caption.frame = CGRect(x: floor((bounds.width - width) / 2), y: 12, width: width, height: 18)
        if focused { needsDisplay = true }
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
// Inspect the original stack before any exclusions. Filtering out a source
// or an ignored app first can make unrelated windows look adjacent.
extension WindowTarget {
    @MainActor static func checkHelpers(
        in stack: [WindowSwap.Surface], candidates: Set<WindowTarget>,
        filter: @escaping @Sendable ([WindowSwap.Surface]) -> [WindowSwap.Surface] = withoutFixedHelpers,
        then deliver: @escaping @MainActor @Sendable (Set<WindowTarget>) -> Void
    ) -> Task<Void, Never>? {
        guard
            stack.indices.contains(where: {
                candidates.contains(stack[$0].target) && FixedHelpers.Pair.candidate(in: stack, at: $0) != nil
            })
        else {
            deliver(candidates)
            return nil
        }
        return Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            let verified = candidates.intersection(filter(stack).map(\.target))
            await MainActor.run {
                if !Task.isCancelled { deliver(verified) }
            }
        }
    }
}

@MainActor
final class Companion {
    var options = Preferences()
    var recents: [WindowTarget] = []
    private var focus: (panel: Int, card: Int)?
    // One slot owns its selection until completion. A one-window drop
    // normally finishes without allocating an AppKit panel at all.
    private final class Slot {
        let frame: CGRect
        var destination: CGRect
        var panel: ChoicePanel?
        var pending: WindowTarget?
        var lookup: Task<Void, Never>?
        init(_ frame: CGRect) {
            self.frame = frame
            destination = frame
        }
    }
    private var slots: [Slot] = []
    private var selection = 0
    var active: Bool { !choices.isEmpty }
    private var choices: [Candidate] = []
    private var canPreview = false
    private var unresolvedSource: pid_t?
    typealias Selection = (Window, WindowTarget, CGRect, CGRect, @escaping (Bool) -> Void) -> Void
    private var select: Selection?
    var dismiss: (() -> Void)?
    // Lock one destination and one window at a time. Other slots remain usable
    // while a slow application acknowledges the previous selection.
    private var availableSlots: [Slot] { slots.filter { $0.pending == nil } }
    private var availableChoices: [Candidate] {
        choices.filter { candidate in !slots.contains { $0.pending == candidate.target } }
    }
    private func refreshAvailability() {
        setFocus(nil)
        for slot in slots {
            for case let card as Card in slot.panel?.contentView?.subviews ?? [] {
                let available =
                    slot.pending == nil && !slots.contains { $0.pending?.number == CGWindowID(card.tag) }
                card.isEnabled = available
                card.alphaValue = available ? 1 : 0.35
            }
        }
    }

    private func cancel() {
        if let dismiss { dismiss() } else { close() }
    }
    private var checking: Task<Void, Never>?
    private var thumbnails: Task<Void, Never>?
    private var titles: Task<Void, Never>?
    var visible: Bool { slots.contains { $0.panel?.isVisible == true } }
    var reservedSlots: [CGRect] { slots.map(\.destination) }
    func handle(code: UInt16, shift: Bool) -> Bool {
        if code == 53 && active {
            cancel()
            return true
        }
        if code == 36 || code == 76, focus == nil, slots.contains(where: { $0.lookup != nil }) {
            return true
        }
        let available = availableSlots
        let choices = availableChoices
        guard visible, !choices.isEmpty, !available.isEmpty else { return false }
        let previous = focus
        var current = previous ?? (panel: 0, card: 0)
        func wrap(_ n: Int, _ size: Int) -> Int { ((n % size) + size) % size }
        switch code {
        case 48, 123, 124:
            let step = (code == 123 || (code == 48 && shift)) ? -1 : 1
            current.card = wrap(previous == nil ? (step < 0 ? -1 : 0) : current.card + step, choices.count)
        case 125, 126:
            current.panel = wrap(current.panel + (code == 125 ? 1 : -1), available.count)
        case 36, 76:
            choose(choices[current.card], in: available[current.panel])
            return true
        default: return false
        }
        setFocus(current)
        return true
    }

    private func setFocus(_ new: (panel: Int, card: Int)?) {
        focus = new
        let choices = availableChoices
        let available = availableSlots
        for (i, slot) in available.enumerated() {
            for case let card as Card in slot.panel?.contentView?.subviews ?? [] {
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
        checking?.cancel()
        checking = nil
        thumbnails?.cancel()
        thumbnails = nil
        titles?.cancel()
        titles = nil
        for slot in slots {
            slot.lookup?.cancel()
            slot.panel?.orderOut(nil)
        }
        slots = []
        choices = []
        unresolvedSource = nil
        select = nil
    }
    var requestPreviewSetup: (() -> Void)?
    @objc private func requestPreviews() {
        close()
        requestPreviewSetup?()
    }
    @objc private func choose(_ sender: NSButton) {
        guard let panel = sender.window, let slot = slots.first(where: { $0.panel === panel }),
            let candidate = choices.first(where: { $0.target.number == sender.tag })
        else { return }
        choose(candidate, in: slot)
    }

    private var automaticChoice: Candidate? {
        guard slots.count == 1, slots[0].pending == nil, choices.count == 1,
            let candidate = choices.first, candidate.target.pid != unresolvedSource
        else { return nil }
        return candidate
    }

    private func fillLastSlot() -> Bool {
        guard let candidate = automaticChoice else { return false }
        slots[0].panel?.orderOut(nil)
        choose(candidate, in: slots[0], automatic: true)
        return true
    }

    private func choose(_ candidate: Candidate, in slot: Slot, automatic: Bool = false) {
        let target = candidate.target
        guard slot.pending == nil, !slots.contains(where: { $0.pending == target }) else { return }
        if candidate.owner.isTerminated { return removeChoice(target) }
        if focus != nil { setFocus(nil) }
        if !automatic { selection &+= 1 }
        let request = selection
        let front = automatic ? nil : SettingsWindow.focusedTarget ?? SystemWindow.frontmost()
        slot.pending = target
        if slot.panel != nil { refreshAvailability() }
        // Only an explicit selection follows the same window through an animation.
        let follow = !automatic && SystemWindow.supportsNumbers
        slot.lookup = PlacementLookup.run(
            attempts: 3, frame: { target.currentFrame }, followSelection: follow,
            read: {
                frame in
                PlacementLookup.resolve(target, at: frame)
            },
            completion: { [weak self, weak slot] result in
                guard let self, let slot, slot.pending == target else { return }
                slot.lookup = nil
                guard let result, !candidate.owner.isTerminated, !self.options.excludes(target),
                    follow ? result.window.identity == target : result.isCurrent(target), AXIsProcessTrusted()
                else {
                    return self.retryManually(candidate, in: slot)
                }
                self.commit(
                    candidate, in: slot, result: result, automatic: automatic, request: request, front: front)
            })
    }

    // A rejected auto-fill must not start the same auto-fill again.
    private func retryManually(_ candidate: Candidate, in slot: Slot) {
        slot.pending = nil
        if candidate.owner.isTerminated {
            removeChoice(candidate.target)
            refreshAvailability()
            return
        }
        if slot.panel == nil { buildCards() }
        refreshAvailability()
        if slot.panel?.isVisible == true { NSSound.beep() } else { slot.panel?.orderFrontRegardless() }
    }

    private func commit(
        _ candidate: Candidate, in slot: Slot, result: PlacementLookup,
        automatic: Bool, request: Int, front: WindowTarget?
    ) {
        guard let select else { return }
        slot.panel?.orderOut(nil)
        let window = result.window
        if automatic {
            candidate.owner.activate(options: [])
            window.raise()
        }
        select(window, candidate.target, result.frame, slot.destination) { [weak self, weak slot] success in
            guard let self, let slot, slot.pending == candidate.target else { return }
            guard success else { return self.retryManually(candidate, in: slot) }
            // Several slots may finish out of order. Only the latest explicit
            // choice can take focus, and only if the user hasn't switched away.
            if !automatic, self.selection == request, let front,
                !candidate.owner.isTerminated, !self.options.excludes(candidate.target),
                window.identity == candidate.target, candidate.target.currentFrame != nil,
                (SettingsWindow.focusedTarget ?? SystemWindow.frontmost()) == front,
                NSEvent.pressedMouseButtons == 0
            {
                candidate.owner.activate(options: [])
                window.raise()
            }
            self.slots.removeAll { $0 === slot }
            self.removeChoice(candidate.target)
            if !self.slots.isEmpty {
                self.refreshAvailability()
                _ = self.fillLastSlot()
            }
        }
    }

    private func removeChoice(_ target: WindowTarget) {
        guard let index = choices.firstIndex(where: { $0.target == target }) else { return }
        setFocus(nil)
        choices.remove(at: index)
        if slots.isEmpty || choices.isEmpty {
            close()
        } else {
            for slot in slots {
                guard let remaining = slot.panel else { continue }
                remaining.contentView?.viewWithTag(Int(target.number))?.removeFromSuperview()
                layoutCards(in: remaining)
            }
        }
    }
    // Start only after a drop. Keep the panels hidden until placement is confirmed.
    func prepare(_ slots: [CGRect], excluding w: Window, screen: CGRect) {
        close()
        let pid = w.pid
        guard pid > 0 else { return }
        let original = w.target
        let current = original == nil ? w.frame : nil
        unresolvedSource = original == nil ? pid : nil
        let stack = WindowTarget.visible(including: SettingsAccess.current)
        for (target, f) in stack {
            if target == original { continue }
            if original == nil, target.pid == pid, let current, f.matchesPlacement(current, tolerance: 2) {
                unresolvedSource = nil
                continue
            }
            guard f.width > 100, f.height > 70, screen.contains(CGPoint(x: f.midX, y: f.midY)),
                let owner = NSRunningApplication(processIdentifier: target.pid),
                target.isSettings || owner.activationPolicy == .regular, !options.excludes(target)
            else { continue }
            choices.append(Candidate(owner: owner, target: target))
        }
        guard !choices.isEmpty else { return }
        choices.sort {
            (recents.firstIndex(of: $0.target) ?? Int.max) < (recents.firstIndex(of: $1.target) ?? Int.max)
        }
        self.slots = slots.map(Slot.init)
        checking = WindowTarget.checkHelpers(in: stack, candidates: Set(choices.map(\.target))) { [weak self] ids in
            guard let self else { return }
            self.checking = nil
            self.choices.removeAll { !ids.contains($0.target) }
            guard !self.choices.isEmpty else { return self.close() }
            if self.select != nil { self.presentChoices() }
        }
    }

    private func buildCards() {
        guard !slots.isEmpty, slots[0].panel == nil else { return }
        let authorized = CGPreflightScreenCaptureAccess()
        canPreview = authorized && options.thumbnails
        if #available(macOS 14, *), canPreview { loadPreviews() }
        let groups = Dictionary(grouping: choices.map(\.target), by: \.pid)
        let icons = choices.map { $0.owner.icon }
        for slot in slots {
            // A very wide first window can leave only a sliver of free
            // space. Keep the original card area usable in that case.
            let frame =
                slot.destination.width >= 210 && slot.destination.height >= 164 ? slot.destination : slot.frame
            let p = ChoicePanel(
                contentRect: flip(frame), styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered, defer: false)
            slot.panel = p
            p.appearance = options.appearance.value
            let rect = p.frame
            p.dismiss = { [weak self] in self?.cancel() }
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .floating
            p.hidesOnDeactivate = false
            p.animationBehavior = .none
            let bg = NSView(frame: CGRect(origin: .zero, size: rect.size))
            let dark = p.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            PanelMaterial.install(in: bg, radius: 24, legacy: dark ? .hudWindow : .popover)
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
            let hint = ShortcutHint(several: slots.count > 1, dark: dark)
            if rect.width > hint.frame.width + 24, rect.height > 250 {
                let bottom: CGFloat = p.reservedHeight > 0 ? 55 : 14
                hint.setFrameOrigin(.init(x: floor((rect.width - hint.frame.width) / 2), y: bottom))
                bg.addSubview(hint)
                p.reservedHeight = bottom + hint.frame.height + 4
            }
            var counters: [pid_t: Int] = [:]
            for (c, icon) in zip(choices, icons) {
                let card = Card(frame: .zero)
                card.target = self
                card.action = #selector(choose(_:))
                card.tag = Int(c.target.number)
                var label = c.owner.localizedName ?? L10n.text("app.window.fallback")
                if (groups[c.target.pid]?.count ?? 0) > 1 {
                    counters[c.target.pid, default: 0] += 1
                    label += " · " + String(counters[c.target.pid] ?? 1)
                }
                card.configure(name: label, icon: icon)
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
            for slot in slots {
                let card = slot.panel?.contentView?.viewWithTag(Int(target.number)) as? Card
                card?.identify(caption)
            }
        }
    }

    func show(
        afterPlacingAt destination: CGRect, planned: CGRect? = nil,
        action: @escaping Selection
    ) {
        // AX may still report the previous position at mouse-up. Only in that case,
        // use the confirmed destination to exclude the dragged window.
        if let pid = unresolvedSource {
            for (target, frame) in WindowTarget.visible(including: SettingsAccess.current)
            where target.pid == pid && frame.matchesPlacement(destination) {
                removeChoice(target)
                unresolvedSource = nil
            }
        }
        guard !slots.isEmpty else { return }
        if let planned, planned.size != destination.size {
            for slot in slots {
                slot.destination = slot.frame.makingRoom(for: destination, insteadOf: planned, gap: options.spacing)
            }
        }
        select = action
        if checking == nil { presentChoices() }
    }

    private func presentChoices() {
        if fillLastSlot() { return }
        buildCards()
        for slot in slots { slot.panel?.orderFrontRegardless() }
        slots.first?.panel?.makeKey()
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
        for slot in slots {
            let card = slot.panel?.contentView?.viewWithTag(Int(number)) as? Card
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
