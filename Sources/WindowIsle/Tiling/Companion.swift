import Cocoa
@preconcurrency import ScreenCaptureKit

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
private final class Card: NSButton {
  override var isFlipped: Bool { false }
  private let picture = NSImageView()
  private let caption = NSTextField(labelWithString: "")
  private var hasPreview = false
  private var hovered = false
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  // The label and preview are visual content. The entire tile is one button.
  override func hitTest(_ point: NSPoint) -> NSView? {
    super.hitTest(point) == nil ? nil : self
  }
  override func draw(_ dirtyRect: NSRect) {
    let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 15, yRadius: 15)
    NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.15 : (hovered ? 0.10 : 0.045)).setFill()
    path.fill()
    (hovered ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
    path.lineWidth = hovered ? 2 : 0.5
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
  private var panels: [ChoicePanel] = []
  var active: Bool { !choices.isEmpty }
  private var choices: [Candidate] = []
  private var canPreview = false
  private var unresolvedSource: pid_t?
  private var select: ((Window, WindowTarget, CGRect, CGRect) -> Void)?
  private var thumbnails: Task<Void, Never>?
  func close() {
    thumbnails?.cancel()
    thumbnails = nil
    for panel in panels { panel.orderOut(nil) }
    panels = []
    choices = []
    unresolvedSource = nil
    select = nil
  }
  @objc func requestPreviews() {
    close()
    if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    {
      NSWorkspace.shared.open(url)
    }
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
    guard panels.count == 1, choices.count == 1, let candidate = choices.first,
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
    guard panels.contains(panel), choices.contains(where: { $0.target == candidate.target })
    else { return }
    if candidate.owner.isTerminated { return removeChoice(candidate.target) }
    guard let frame = candidate.target.currentFrame,
      let window = candidate.target.resolve(at: frame)
    else {
      guard attemptsLeft > 1 else {
        if panel.isVisible { NSSound.beep() } else { close() }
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
    let action = select
    let destination = flip(panel.frame)
    panels.removeAll { $0 === panel }
    panel.orderOut(nil)
    removeChoice(candidate.target)
    candidate.owner.activate(options: [])
    AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
    action?(window, candidate.target, frame, destination)
    fillLastSlot()
  }

  private func removeChoice(_ target: WindowTarget) {
    guard let index = choices.firstIndex(where: { $0.target == target }) else { return }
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
  func prepare(_ slots: [CGRect], excluding w: Window, screen: CGRect, testing: Bool) {
    close()
    var pid: pid_t = 0
    guard AXUIElementGetPid(w.element, &pid) == .success else { return }
    let current = w.frame
    unresolvedSource = pid
    for (target, f) in WindowTarget.visible() {
      if target.pid == pid, let current, f.matchesPlacement(current, tolerance: 2) {
        unresolvedSource = nil
        continue
      }
      guard f.width > 100, f.height > 70, screen.contains(CGPoint(x: f.midX, y: f.midY)),
        let owner = NSRunningApplication(processIdentifier: target.pid),
        owner.activationPolicy == .regular, !testing || owner.localizedName == "Partner"
      else { continue }
      choices.append(Candidate(owner: owner, target: target, icon: owner.icon))
    }
    guard !choices.isEmpty else { return }
    panels = slots.map {
      ChoicePanel(
        contentRect: flip($0), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
        defer: false)
    }
    // The hidden panel holds the destination and any retry until placement is confirmed.
    guard automaticChoice == nil else { return }
    canPreview = CGPreflightScreenCaptureAccess()
    if #available(macOS 14, *), canPreview { loadPreviews() }
    for p in panels {
      let rect = p.frame
      p.dismiss = { [weak self] in self?.close() }
      p.isOpaque = false
      p.backgroundColor = .clear
      p.level = .floating
      p.hidesOnDeactivate = false
      p.animationBehavior = .none
      let bg = NSVisualEffectView(frame: CGRect(origin: .zero, size: rect.size))
      bg.material = .hudWindow
      bg.state = .active
      bg.blendingMode = .behindWindow
      bg.wantsLayer = true
      bg.layer?.cornerRadius = 18
      bg.layer?.masksToBounds = true
      p.contentView = bg
      if #available(macOS 14, *), !canPreview, rect.width > 252, rect.height > 197 {
        let button = NSButton(title: "开启窗口缩略图…", target: self, action: #selector(requestPreviews))
        button.bezelStyle = .rounded
        button.toolTip = "允许屏幕录制后，候选区域将显示窗口预览。"
        button.sizeToFit()
        button.setFrameOrigin(CGPoint(x: (rect.width - button.frame.width) / 2, y: 18))
        bg.addSubview(button)
        p.reservedHeight = 80
      }
      for c in choices {
        let card = Card(frame: .zero)
        card.target = self
        card.action = #selector(choose(_:))
        card.tag = Int(c.target.number)
        card.configure(name: c.owner.localizedName ?? "窗口", icon: c.icon)
        bg.addSubview(card)
      }
      layoutCards(in: p)
    }
  }

  func show(
    afterPlacingAt destination: CGRect,
    action: @escaping (Window, WindowTarget, CGRect, CGRect) -> Void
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
    let width = rect.width - 32
    let height = rect.height - 32 - panel.reservedHeight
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
  nonisolated private static func capture(_ window: SCWindow) async -> CGImage? {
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
