import SwiftUI

/// A chapter plays through; a chosen detail stops for hands-on practice.
struct TourPlayback {
    private(set) var playing = true
    private(set) var single = false
    private(set) var practicing = false
    private(set) var generation = 0

    mutating func start(single: Bool = false) {
        generation += 1
        self.single = single
        practicing = false
        playing = true
    }

    mutating func togglePause() { playing.toggle() }

    mutating func finish(_ lesson: OverviewLesson) -> OverviewLesson {
        if !single, let next = lesson.next {
            start()
            return next
        }
        practicing = true
        playing = false
        return lesson
    }
}

/// A new selection has its own clock even if it was the current scene.
/// A stale sample from a longer scene cannot end a shorter one.
struct TourPosition {
    var generation: Int = 0
    var seconds: Double = 0

    func elapsed(in state: TourPlayback) -> Double {
        generation == state.generation ? seconds : 0
    }
}

@MainActor
private final class TourClock: ObservableObject {
    @Published var position = TourPosition()
}

/// Observe the frame clock only where elapsed time changes the output.
/// Transport controls, labels and the caption stay outside the frame loop.
private struct TourTick<Content: View>: View {
    @ObservedObject var clock: TourClock
    let state: TourPlayback
    let content: (TimeInterval) -> Content

    var body: some View { content(clock.position.elapsed(in: state)) }
}

struct TourPlayer: View {
    @Binding var lesson: OverviewLesson
    @Binding var state: TourPlayback
    let options: Preferences
    let still: Bool
    let filmWidth: CGFloat
    @Environment(\.studioVisible) private var visible
    @State private var ticker = TourClock()

    private var elapsed: Double { ticker.position.elapsed(in: state) }
    private var running: Bool { state.playing && visible && !still }

    var body: some View {
        let configuration = lesson.example(options)
        Surface(radius: 20) {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if state.practicing {
                        MiniDesktop(pane: lesson.destination, options: configuration, practice: lesson)
                    } else {
                        TourTick(clock: ticker, state: state) { time in
                            artwork(configuration, fraction: min(1, time / lesson.seconds))
                        }
                    }
                }
                .id(lesson)
                .frame(minHeight: 212, idealHeight: 212, maxHeight: max(212, filmWidth * 10 / 16))
                transport
                Text(lesson.detail)
                    .font(.system(size: 14.5, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.bottom, 18)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .task(id: running ? state.generation : nil) {
            guard running else { return }
            let generation = state.generation
            let start = ProcessInfo.processInfo.systemUptime - elapsed
            let duration = lesson.seconds
            while elapsed < duration {
                do { try await Task.sleep(for: .milliseconds(17)) } catch { return }
                guard !Task.isCancelled, generation == state.generation, state.playing else { return }
                ticker.position = TourPosition(
                    generation: generation, seconds: ProcessInfo.processInfo.systemUptime - start)
            }
            guard !Task.isCancelled, generation == state.generation, state.playing else { return }
            lesson = state.finish(lesson)
        }
    }

    private func artwork(_ configuration: Preferences, fraction: Double) -> some View {
        GeometryReader { proxy in
            let viewport = StudioViewport(proxy.size)
            let frame = lesson.frame(
                at: still ? lesson.stillFrame : fraction, options: configuration,
                heightScale: viewport.heightScale)
            StudioArtwork(
                pane: lesson.destination, scene: frame, options: configuration, grabbing: false,
                heightScale: viewport.heightScale
            )
            .scaleEffect(viewport.scale, anchor: .topLeading)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .overlay(alignment: .bottom) { StudioKeystrokes(keys: frame.keys) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var transport: some View {
        HStack(spacing: 9) {
            tool("backward.end.fill", L10n.text("settings.tour.previous")) {
                show(OverviewLesson(rawValue: lesson.rawValue - 1) ?? .handle)
            }
            if !still {
                Button(action: play) {
                    Image(
                        systemName: state.practicing
                            ? "arrow.counterclockwise" : state.playing ? "pause.fill" : "play.fill"
                    )
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 28, height: 28)
                    .foregroundStyle(UI.onGold)
                    .background(UI.gold, in: Circle())
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(controlTitle)
                .accessibilityLabel(controlTitle)
            }
            tool("forward.end.fill", L10n.text("settings.tour.next")) { show(lesson.next ?? .handle) }
            HStack(spacing: 3) {
                ForEach(OverviewLesson.allCases, id: \.self) { item in
                    Button {
                        show(item)
                    } label: {
                        Capsule().fill(.primary.opacity(0.28))
                            .overlay(alignment: .leading) {
                                GeometryReader { proxy in
                                    if item == lesson && !still {
                                        TourTick(clock: ticker, state: state) { time in
                                            Capsule().fill(UI.gold)
                                                .frame(
                                                    width: proxy.size.width * min(1, max(0.06, time / item.seconds))
                                                )
                                        }
                                    } else if item.rawValue <= lesson.rawValue {
                                        Capsule().fill(UI.gold)
                                    }
                                }
                            }
                            .frame(height: 4).frame(height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, item.next.map { $0.destination != item.destination ? 6 : 0 } ?? 0)
                    .help(item.name)
                    .accessibilityLabel(item.name)
                    .accessibilityAddTraits(item == lesson ? .isSelected : [])
                }
            }
            .padding(.horizontal, 5)
            if !still {
                TourTick(clock: ticker, state: state) { time in
                    Text(clock(at: time)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12).frame(height: 40)
        .ponGlass(in: Capsule())
        .padding(.horizontal, 12).padding(.top, -10).padding(.bottom, 12)
    }

    private func clock(at elapsed: TimeInterval) -> String {
        let value = lesson.offset + min(lesson.seconds, elapsed)
        return String(format: "0:%02d / 0:%02d", Int(value), Int(OverviewLesson.duration))
    }

    private var controlTitle: String {
        if state.practicing { return L10n.text("gestures.film.replay") }
        return state.playing ? L10n.text("gestures.film.pause") : L10n.text("gestures.film.play")
    }

    private func tool(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 22, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).help(title)
    }

    private func play() {
        if state.practicing {
            if !state.single { lesson = .handle }
            state.start(single: state.single)
        } else {
            state.togglePause()
        }
    }

    private func show(_ item: OverviewLesson) {
        lesson = item
        state.start()
    }
}
