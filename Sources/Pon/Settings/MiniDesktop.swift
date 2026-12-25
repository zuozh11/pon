import PonLayout
import SwiftUI

private struct StudioVisibility: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var studioVisible: Bool {
        get { self[StudioVisibility.self] }
        set { self[StudioVisibility.self] = newValue }
    }
}

extension Preferences {
    var studioDragKeys: String {
        DragModifier.allCases.filter(dragModifiers.contains).map { $0.rawValue.capitalized }.joined(
            separator: " + ")
    }
}

struct MiniDesktop: View {
    let pane: Pane
    let options: Preferences
    var practice: OverviewLesson? = nil
    @Environment(\.studioVisible) private var visible
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var progress = 0.0
    @State private var manual: StudioScene?
    @State private var drag: StudioScene.Drag?
    @State private var dragPoint = CGPoint.zero
    @State private var ignoringPress = false
    @State private var lastHover: CGPoint?
    @State private var edgeHint = false

    private var still: Bool { reduced || !options.animate }
    private var interactive: Bool { visible && (practice != nil || still || progress >= 1) }
    private var running: Bool { visible && practice == nil && !still && progress < 1 }
    private var duration: Double { pane == .snap ? 7.5 : 4.5 }
    private var animation: Animation? { still ? nil : .easeInOut(duration: 0.24) }

    private var burstID: TimeInterval? { visible && manual?.ponElapsed != nil ? manual?.ponStarted : nil }

    private var scene: StudioScene {
        if let manual { return manual }
        if let practice { return practice.practice(options) }
        return StudioScene.playback(pane, at: progress, options: options)
    }

    var body: some View {
        let frame = scene
        GeometryReader { proxy in
            let viewport = StudioViewport(proxy.size)
            StudioArtwork(
                pane: pane, scene: frame, options: options,
                grabbing: frame.floatingPair ? drag?.divider != nil : drag != nil,
                heightScale: viewport.heightScale
            )
            .scaleEffect(viewport.scale, anchor: .topLeading)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase {
                    track(viewport.point(point))
                } else {
                    lastHover = nil
                    clearZone()
                    if pane == .snap && scene.pending != nil {
                        var result = scene
                        if result.hoverCandidate(at: nil) { takeOver(result) }
                    }
                }
            }
            .background(PracticeArea().allowsHitTesting(false))
            .gesture(interaction(viewport: viewport))
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pane.title)
        .overlay(alignment: .topTrailing) { controls(frame) }
        .overlay(alignment: .bottom) {
            StudioKeystrokes(keys: progress > 0 ? frame.keys : [])
        }
        .task(id: manual?.dwellDeadline) {
            guard let deadline = manual?.dwellDeadline, drag != nil else { return }
            let wait = max(0, deadline - CACurrentMediaTime())
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard !Task.isCancelled, interactive, drag != nil,
                var result = manual, result.dwellDeadline == deadline
            else { return }
            drag?.update(&result, to: dragPoint, options: options, time: deadline)
            takeOver(result)
        }
        .task(id: burstID) {
            guard let id = burstID else { return }
            if still {
                manual?.ponElapsed = nil
                return
            }
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled, burstID == id {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                guard !Task.isCancelled, burstID == id else { return }
                let age = ProcessInfo.processInfo.systemUptime - start
                let duration = manual?.handle == nil ? PonMotion.smokeTailEnd : PonMotion.duration
                manual?.ponElapsed = age < duration ? age : nil
            }
        }
        .background {
            if interactive, pane == .mission, frame.overview == 1 {
                StudioTabTarget(windows: frame.windows) {
                    var result = scene
                    result.cycleSelection(backward: false)
                    takeOver(result)
                }
            }
        }
        .onChange(of: [options.gap, options.margin]) { _ in
            guard pane == .snap, interactive, manual != nil else { return }
            var result = scene
            if let handle = result.handle {
                result.pair(
                    at: handle.x, gap: options.spacing, margin: options.margin, leading: result.windows[0].id)
            } else {
                result.showFillMode(options)
            }
            takeOver(result)
        }
        .onChange(of: [options.quickIsland, options.companions]) { _ in
            guard pane == .snap, interactive, drag == nil else { return }
            var result = scene
            result.showFillMode(options)
            withAnimation(animation) { takeOver(result) }
        }
        .onChange(of: options.edge) { enabled in
            guard pane == .snap, interactive, drag == nil else { return }
            var result = scene
            result.preview =
                enabled ? Tile.left.frame(StudioScene.screen, gap: options.spacing, margin: options.margin) : nil
            edgeHint = enabled
            withAnimation(animation) { takeOver(result) }
        }
        .task(id: edgeHint) {
            guard edgeHint else { return }
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard !Task.isCancelled, drag == nil else { return }
            withAnimation(animation) { manual?.preview = nil }
            edgeHint = false
        }
        .onChange(of: options.smartFocus) { _ in
            if pane == .mission && interactive { showOverview(false) }
        }
        .onChange(of: [options.commandTab, options.appIcons, options.tabCorners, options.blueSelection]) { _ in
            if pane == .mission && interactive { showOverview(true) }
        }
        .onChange(of: options.depthStrength) { _ in
            if pane == .mission && interactive && scene.overview < 1 { showOverview(true) }
        }
        .onChange(of: visible) { visible in
            guard !visible else { return }
            drag = nil
            manual?.ponElapsed = nil
            ignoringPress = false
            clearZone()
        }
        .task(id: running) {
            guard running else { return }
            let start = ProcessInfo.processInfo.systemUptime
            let initial = progress
            while progress < 1 {
                do { try await Task.sleep(for: .milliseconds(17)) } catch { return }
                guard !Task.isCancelled else { return }
                progress = min(1, initial + (ProcessInfo.processInfo.systemUptime - start) / duration)
            }
        }
    }

    @ViewBuilder private func controls(_ frame: StudioScene) -> some View {
        if interactive {
            HStack(spacing: 6) {
                if practice == .quick {
                    Button {
                        showOverview(false, select: frame.focused == .gallery ? .writing : .gallery)
                    } label: {
                        Text("⌘ Tab").font(.system(size: 14, weight: .semibold)).padding(.horizontal, 12)
                            .frame(height: 30)
                    }.buttonStyle(.plain)
                } else if pane == .mission {
                    let open = frame.overview > 0
                    tool(
                        open ? "macwindow" : "rectangle.3.group",
                        open
                            ? L10n.text("settings.studio.desktop") : L10n.text("settings.studio.show")
                    ) {
                        showOverview(!open)
                    }
                }
                if practice == nil {
                    let step = still && progress < 1 && manual == nil
                    tool(
                        step ? "forward.frame.fill" : "arrow.counterclockwise",
                        step
                            ? L10n.text("gestures.film.next") : L10n.text("gestures.film.replay")
                    ) {
                        if step {
                            let steps = pane == .snap ? [0.1, 0.28, 0.46, 0.66, 0.76, 1] : [0.4, 0.57, 1]
                            progress = steps.first { $0 > progress } ?? 1
                        } else {
                            manual = nil
                            progress = 0
                        }
                    }
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .ponGlass(in: Capsule())
            .padding(pane == .snap ? 35 : 10)
        }
    }

    private func tool(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private func takeOver(_ frame: StudioScene) {
        var result = frame
        result.pointer = nil
        result.keys = []
        result.pressed = false
        manual = result
    }

    private func showOverview(_ present: Bool, select: MiniWindow.Kind? = nil) {
        var result = scene
        if let select { result.focused = select }
        result.selected = result.focused == .gallery ? .writing : .gallery
        result.presentOverview(present ? 1 : 0)
        withAnimation(animation) { takeOver(result) }
    }

    private func clearZone() {
        guard pane == .motion, drag == nil, manual?.zone != nil else { return }
        manual?.zone = nil
    }

    private func track(_ point: CGPoint) {
        guard interactive, drag == nil else { return }
        var result = scene
        switch pane {
        case .motion:
            guard let hit = result.hit(point) else {
                clearZone()
                return
            }
            let zone = ResizeTarget.from(point: point, frame: hit.frame, center: options.centerFraction)
            guard zone != result.zone || result.focused != hit.id else { return }
            result.focused = hit.id
            result.zone = zone
        case .snap:
            if result.pending != nil {
                guard result.hoverCandidate(at: point) else { return }
            } else {
                guard options.divider, let grip = result.handlePosition(at: point) else { return }
                if result.ponElapsed == nil { result.handle = grip }
            }
        default:
            guard lastHover != point else { return }
            lastHover = point
            result.focus(at: point, automatic: options.smartFocus)
            guard result.focused != scene.focused || result.selected != scene.selected else { return }
        }
        takeOver(result)
    }

    private func interaction(viewport: StudioViewport) -> some Gesture {
        SwiftUI.DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard interactive else {
                    ignoringPress = true
                    return
                }
                guard !ignoringPress, pane != .mission, scene.pending == nil else { return }
                var result = scene
                let time = CACurrentMediaTime()
                if drag == nil {
                    edgeHint = false
                    result.preview = nil
                    result.shelf = nil
                    result.island = nil
                    let flags = CGEventFlags(rawValue: UInt64(NSEvent.modifierFlags.rawValue))
                    drag = .init(
                        pane: pane, at: viewport.point(value.startLocation), scene: result, options: options,
                        time: time, modified: options.matchesDrag(flags), heightScale: viewport.heightScale)
                }
                guard drag != nil else { return }
                dragPoint = viewport.point(value.location)
                drag?.update(&result, to: dragPoint, options: options, time: time)
                takeOver(result)
            }
            .onEnded { value in
                defer { ignoringPress = false }
                guard interactive, !ignoringPress else { return }
                let point = viewport.point(value.location)
                if pane == .mission {
                    let target = scene.hit(point)
                    if scene.overview > 0.5 || target != nil {
                        showOverview(false, select: target?.id)
                    } else if practice != .quick {
                        showOverview(true)
                    }
                } else if scene.pending != nil, drag == nil {
                    var result = scene
                    result.acceptCandidate(at: point, gap: options.spacing, margin: options.margin)
                    withAnimation(animation) { takeOver(result) }
                } else if let active = drag {
                    var result = scene
                    active.finish(&result, options: options)
                    drag = nil
                    withAnimation(animation) { takeOver(result) }
                    if pane == .motion { track(point) }
                }
            }
    }
}

/// Only the visible thumbnails inside this settings window consume an unmodified
/// Tab. Do not install an event tap or change the window's first responder.
private struct StudioTabTarget: NSViewRepresentable {
    let windows: [StudioScene.Window]
    let next: () -> Void

    final class Target: NSView {
        var monitor: Any?
        var advance: ((CGPoint) -> Bool)?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Target {
        let target = Target()
        target.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak target] event in
            guard event.keyCode == 48, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                let target, let window = target.window, event.window === window, window.isKeyWindow,
                window.attachedSheet == nil, !(window.firstResponder is NSText), target.bounds.width > 0
            else { return event }
            let point = target.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard target.visibleRect.contains(point) else { return event }
            return target.advance?(StudioViewport(target.bounds.size).point(point)) == true ? nil : event
        }
        return target
    }

    func updateNSView(_ target: Target, context: Context) {
        target.advance = { point in
            guard windows.contains(where: { $0.frame.contains(point) }) else { return false }
            next()
            return true
        }
    }

    static func dismantleNSView(_ target: Target, coordinator: ()) {
        if let monitor = target.monitor { NSEvent.removeMonitor(monitor) }
        target.monitor = nil
        target.advance = nil
    }
}
