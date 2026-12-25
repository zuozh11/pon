import PonLayout
import SwiftUI

struct DemoPresentation: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct DemoButton: View {
    let title: String
    let demo: WindowDemo
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Image(systemName: "play.circle.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(L10n.text("gestures.demo.open", title))
        .help(L10n.text("gestures.demo.open", title))
        .preference(key: DemoPresentation.self, value: showing)
        .popover(isPresented: $showing, arrowEdge: .top) {
            DemoPlayer(title: title, demo: demo)
        }
    }
}

private struct DemoPlayer: View {
    let title: String
    let demo: WindowDemo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.studioVisible) private var visible
    @State private var playing = true
    @State private var progress = 0.0
    private var manual: Bool { reduceMotion || !demo.options.animate }
    private var running: Bool { visible && !manual && playing && progress < 1 }
    private var control: (icon: String, title: String) {
        if progress >= 1 { return ("arrow.counterclockwise", L10n.text("gestures.film.replay")) }
        if manual { return ("forward.frame.fill", L10n.text("gestures.film.next")) }
        if playing { return ("pause.fill", L10n.text("gestures.film.pause")) }
        return ("play.fill", L10n.text("gestures.film.play"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title).font(.headline)
                Spacer()
                Button {
                    if progress >= 1 {
                        progress = 0
                        playing = true
                    } else if manual {
                        progress = min(1, progress + 0.125)
                    } else {
                        playing.toggle()
                    }
                } label: {
                    Image(systemName: control.icon)
                }.buttonStyle(PlainIcon()).help(control.title).accessibilityLabel(control.title)
            }
            let sample = demo.frame(progress)
            StudioArtwork(pane: demo.pane, scene: sample.scene, options: sample.options, grabbing: false)
                .overlay {
                    if let cross = sample.cross {
                        Image(systemName: "xmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black)
                            .font(.system(size: 30))
                            .position(cross)
                    }
                }
                .scaleEffect(0.65)
                .frame(width: 416, height: 156)
                .overlay(alignment: .top) {
                    if demo.topic == .quick {
                        Text(
                            demo.showCovered(at: progress)
                                ? L10n.text("gestures.mission.covered") : L10n.text("gestures.mission.recent")
                        )
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .foregroundStyle(.primary).ponGlass(in: Capsule())
                        .padding(.top, 6)
                    }
                }
                .overlay(alignment: .bottom) {
                    StudioKeystrokes(keys: demo.keys(at: progress, scene: sample.scene))
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityHidden(true)
            Text(demo.hint).font(.callout).foregroundStyle(.secondary)
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 416)
        .padding(14)
        .task(id: running) {
            guard running else { return }
            let initial = progress
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled && progress < 1 {
                progress = min(1, initial + (ProcessInfo.processInfo.systemUptime - start) / demo.topic.seconds)
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }
}

/// Each example is a short, isolated animation. All preference changes affect
/// the sample only, including when previewing a mode before selecting it.
struct WindowDemo {
    enum Topic: Equatable {
        case keys, grid, center
        case handle, gap, margin, edges, island
        case fill(Preferences.IslandMode)
        case commandTab, quick, focus, pair, icons, highlight, depth, cross, close, quit

        var seconds: TimeInterval {
            switch self {
            case .handle: 4.75
            case .edges: 6
            case .island: 6.5
            default: 3
            }
        }
    }

    let topic: Topic
    let options: Preferences
    var pane: Pane {
        switch topic {
        case .keys, .grid, .center: .motion
        case .handle, .gap, .margin, .edges, .island, .fill: .snap
        default: .mission
        }
    }

    var hint: String {
        switch topic {
        case .keys: L10n.text("gestures.demo.keys", options.studioDragKeys)
        case .grid: L10n.text("gestures.demo.grid")
        case .center: L10n.text("gestures.demo.center", SliderUnit.percent.label(options.centerFraction))
        case .handle: L10n.text("gestures.tile.divider.detail")
        case .margin: L10n.text("gestures.demo.margin", SliderUnit.points.label(options.margin))
        case .gap: L10n.text("gestures.demo.gap", SliderUnit.points.label(options.gap))
        case .edges: L10n.text("settings.tour.edges.detail")
        case .island: L10n.text("settings.tour.island.detail")
        case .fill(.single), .fill(.off): L10n.text("gestures.demo.single")
        case .fill(.assisted): L10n.text("gestures.demo.auto")
        case .commandTab: L10n.text("gestures.mission.commandTab.detail")
        case .quick: L10n.text("gestures.demo.quick")
        case .focus: L10n.text("gestures.demo.focus")
        case .pair: L10n.text("gestures.demo.pair")
        case .icons: L10n.text("gestures.demo.icons")
        case .highlight: L10n.text("gestures.demo.highlight")
        case .depth: L10n.text("gestures.demo.depth", SliderUnit.percent.label(options.depthStrength))
        case .cross: L10n.text("gestures.demo.cross")
        case .close: L10n.text("gestures.demo.close")
        case .quit: L10n.text("gestures.demo.quit")
        }
    }

    // Show both outcomes against the same desktop, ending on the active preference.
    func showCovered(at t: Double) -> Bool {
        t < 0.5 ? !options.smartQuickSwitch : options.smartQuickSwitch
    }

    func keys(at t: Double, scene: StudioScene) -> [String] {
        guard t > 0 else { return [] }
        return switch topic {
        case .edges, .island: scene.keys
        case .keys, .grid, .center: t < 0.94 ? options.studioKeycaps : []
        case .quick: (0.08...0.21).contains(t) || (0.58...0.71).contains(t) ? ["⌘", "Tab"] : []
        case .icons, .highlight, .depth: t < 0.22 ? ["F3"] : []
        case .commandTab: t < 0.18 ? ["⌘", "Tab"] : t < 0.85 ? ["⌘"] : []
        case .close, .quit: (0.49...0.68).contains(t) ? ["⌘", topic == .close ? "W" : "Q"] : []
        default: []
        }
    }

    func frame(_ t: Double, heightScale: CGFloat = 1) -> (scene: StudioScene, options: Preferences, cross: CGPoint?)
    {
        var state = StudioScene()
        var sample = options
        var cross: CGPoint?
        func ease(_ start: Double, _ end: Double) -> Double {
            let p = max(0, min(1, (t - start) / (end - start)))
            return p * p * (3 - 2 * p)
        }
        switch topic {
        case .keys:
            state = .playback(.motion, at: t * 0.42, options: sample)
        case .grid, .center:
            sample.grid = true
            if topic == .center {
                let from = options.centerFraction < 0.35 ? 0.5 : 0.15
                sample.centerFraction = from + (options.centerFraction - from) * ease(0, 0.83)
            }
            let window = CGRect(x: 140, y: 22, width: 360, height: 196)
            state.windows = [.init(.writing, window)]
            let x = topic == .grid ? 175 + ease(0, 0.45) * 145 + ease(0.53, 0.9) * 137 : 320
            let y = topic == .grid ? 120 + ease(0.53, 0.9) * 80 : 120
            let point = CGPoint(x: x, y: y)
            state.pointer = point
            state.zone = ResizeTarget.from(point: point, frame: window, center: sample.centerFraction)
        case .handle:
            sample.divider = true
            state = .pon(at: t * topic.seconds, gap: sample.spacing)
        case .gap, .margin:
            let end = topic == .gap ? options.gap : options.margin
            let start = end < 14 ? 24.0 : 4.0
            let value = start + (end - start) * ease(0, 0.82)
            state.windows = StudioScene.halves(
                at: 320, gap: topic == .gap ? value : options.gap,
                margin: topic == .margin ? value : options.margin)
        case .edges:
            sample.edge = true
            sample.divider = true
            state = .edgePair(at: t, options: sample)
        case .island:
            sample.edge = false
            sample.islandMode = .assisted
            sample.divider = true
            state = .playback(.snap, at: t, options: sample, heightScale: heightScale, candidateCount: 2)
        case .fill(let mode):
            let left = Tile.left.frame(StudioScene.screen, gap: sample.spacing, margin: sample.margin)
            let right = Tile.right.frame(StudioScene.screen, gap: sample.spacing, margin: sample.margin)
            let origin = CGRect(x: 128, y: 52, width: 246, height: 144)
            let gallery = CGRect(x: 393, y: 37, width: 216, height: 145)
            let drop = ease(0, 0.27)
            let placed = origin.blend(to: left, at: drop)
            var other = gallery
            if mode == .assisted {
                let fill = ease(0.28, 0.68)
                other = gallery.blend(to: StudioScene.candidate(in: right), at: drop).blend(to: right, at: fill)
                if drop > 0.8 && fill == 0 { state.pending = .right }
            }
            state.windows = [.init(.gallery, other), .init(.writing, placed)]
        case .focus:
            state.windows = StudioScene.desktop
            let point = CGPoint(x: 328 - 260 * ease(0, 0.32) + 470 * ease(0.45, 0.88), y: 126)
            state.pointer = point
            state.focus(at: point, automatic: true)
        case .quick:
            state.windows = StudioScene.desktop
            if (0.21..<0.5).contains(t) || t >= 0.71 {
                state.focused = showCovered(at: t) ? .gallery : .calendar
                if state.focused == .gallery { state.windows.swapAt(0, 2) }
            }

        case .pair:
            let area = StudioScene.screen
            let left = Tile.left.frame(area, gap: sample.spacing, margin: sample.margin)
            let right = Tile.right.frame(area, gap: sample.spacing, margin: sample.margin)
            let target = StudioScene.spread[0].frame
            let drag = ease(0.12, 0.50)
            let land = ease(0.68, 0.90)
            let pointer = CGPoint(x: 325 - 166 * drag, y: 115)
            let source = StudioScene.spread[2].frame.offsetBy(dx: -166 * drag, dy: 0)
            state.overview = 1 - land
            state.selected = .calendar
            state.windows = [
                .init(.gallery, target.blend(to: left, at: land)),
                .init(.writing, source.blend(to: right, at: land)),
            ]
            state.pointer = pointer
            state.pressed = (0.12..<0.68).contains(t)
            if state.pressed && target.contains(pointer) {
                state.pairHighlight = target.divided(atDistance: target.width / 2, from: .maxXEdge).slice
            }
            if land == 1 { state.handle = CGPoint(x: area.midX, y: area.midY) }
        case .commandTab, .icons, .highlight, .depth:
            sample.commandTab = true
            if topic == .icons { sample.appIcons = true }
            if topic == .highlight { sample.blueSelection = true }
            if topic == .depth {
                sample.depthStrength = ease(0.2, 0.5) - (1 - options.depthStrength) * ease(0.66, 0.94)
            }
            state.presentOverview(ease(0, 0.42))
            if topic == .highlight || topic == .commandTab {
                let x = 110 + 418 * ease(0.38, 0.85)
                state.pointer = CGPoint(x: x, y: 110)
                state.selected = x < 225 ? .gallery : x < 451 ? .writing : .calendar
                if topic == .commandTab && t > 0.85 {
                    state.focused = .calendar
                    state.presentOverview(1 - ease(0.85, 1))
                }
            }
        case .cross, .close, .quit:
            state.presentOverview(1)
            let x = topic == .cross ? 125 - 104 * ease(0, 0.46) : 237 - 119 * ease(0, 0.42)
            let y = topic == .cross ? 110 - 63 * ease(0, 0.46) : 110
            if t < 0.67 {
                if topic == .cross { cross = CGPoint(x: 21, y: 47) }
                state.pointer = CGPoint(x: x, y: y)
                state.pressed = topic == .cross && t > 0.54
            } else {
                state.windows.removeAll { $0.id == .gallery }
                state.selected = .writing
            }
        }
        return (state, sample, cross)
    }
}
