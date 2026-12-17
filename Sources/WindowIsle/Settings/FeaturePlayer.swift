import SwiftUI

struct FeaturePlayer: View {
    let kind: DemoKind
    let options: Preferences
    let active: Bool

    var body: some View {
        FilmPlayback(kind: kind, options: options, active: active)
            .id(kind)
    }
}

private struct FilmPlayback: View {
    let kind: DemoKind
    let options: Preferences
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var progress = 0.0
    @State private var playing = true

    private var manual: Bool { reduced || !options.animate }
    private var running: Bool { active && playing && !manual && progress < 1 }
    private var step: String {
        let cues: (action: Double, finish: Double)
        switch kind {
        case .partner: cues = (0.42, 0.70)
        case .shake: cues = (0.20, 0.51)
        case .divider, .linked: cues = (0.27, 0.45)
        case .overview, .pair: cues = (0.32, 0.70)
        case .visuals:
            if progress >= 0.55 { return kind.finish }
            return progress >= 0.32 && options.blueSelection ? kind.action : kind.start
        case .move, .resize: cues = (0.19, 0.81)
        case .layout: cues = (0.28, 0.55)
        case .switcher: cues = (0.24, 0.46)
        default: cues = (0.24, 0.64)
        }
        if progress < cues.action { return kind.start }
        return progress < cues.finish ? kind.action : kind.finish
    }

    // Stop on completed actions so a single press never lands mid-transition.
    private var frames: [Double] {
        switch kind {
        case .partner: [0.10, 0.46, 0.60, 1]
        case .shake: [0.26, 0.35, 0.51, 0.74, 1]
        case .divider, .linked: [0.30, 0.41, 0.80, 1]
        case .layout: [0.16, 0.49, 0.71, 1]
        case .overview: [0.36, 1]
        case .pair, .visuals: [0.36, 0.62, 1]
        case .switcher: [0.30, 1]
        case .close: [0.33, 0.47, 0.72, 1]
        case .swap: [0.53, 0.66, 1]
        case .fill: [0.34, 0.59, 1]
        default: [0.21, 0.45, 0.74, 1]
        }
    }

    private var control: (name: String, icon: String) {
        if progress >= 1 { return (L10n.text("gestures.film.replay"), "arrow.counterclockwise") }
        if manual { return (L10n.text("gestures.film.next"), "forward.frame.fill") }
        if running { return (L10n.text("gestures.film.pause"), "pause.fill") }
        return (L10n.text("gestures.film.play"), "play.fill")
    }

    private func toggle() {
        if progress >= 1 {
            progress = 0
            playing = true
        } else if manual {
            progress = frames.first { $0 > progress } ?? 1
        } else {
            playing.toggle()
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            FeatureFilm(kind: kind, progress: progress, options: options)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            HStack(spacing: 8) {
                Button(action: toggle) {
                    Image(systemName: control.icon).frame(width: 23, height: 23).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(control.name)
                .accessibilityLabel(Text(control.name))
                Text(step).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Slider(value: Binding(get: { progress }, set: {
                    playing = false
                    progress = $0
                }), in: 0...1) {
                    Text(L10n.text("gestures.film.progress"))
                }
                .labelsHidden().controlSize(.small)
                .tint(Color(nsColor: options.tint.color))
                .frame(minWidth: 58, maxWidth: 142)
            }
        }
        .task(id: running) {
            guard running else { return }
            let initial = progress
            let clock = ContinuousClock()
            let start = clock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard !Task.isCancelled else { return }
                let elapsed = start.duration(to: clock.now).components
                progress = min(1, initial + (Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18) / 5)
                if progress >= 1 { return }
            }
        }
    }
}

struct FeatureDemoButton: View {
    let kind: DemoKind
    let options: Preferences
    @State private var presented = false

    var body: some View {
        let label = L10n.text("gestures.film.demo") + " · " + kind.title
        Button { presented = true } label: {
            Image(systemName: "play.circle").font(.system(size: 16)).frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(Text(label))
        .popover(isPresented: $presented) {
            VStack(alignment: .leading, spacing: 10) {
                Text(kind.title).font(.headline)
                Text(kind.detail).foregroundStyle(.secondary)
                FeaturePlayer(kind: kind, options: options, active: presented)
            }
            .frame(width: 378).padding(16)
        }
    }
}
