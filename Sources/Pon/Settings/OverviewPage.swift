import SwiftUI

struct OverviewPage: View {
    @ObservedObject var settings: Settings
    @ObservedObject var navigation: SettingsNavigation
    let filmWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var state = TourPlayback()
    private var lesson: OverviewLesson { navigation.lesson }
    private var options: Preferences { settings.options }
    private var still: Bool { reduced || !options.animate }

    var body: some View {
        VStack(alignment: .leading, spacing: 23) {
            TourPlayer(
                lesson: $navigation.lesson, state: $state, options: options, still: still, filmWidth: filmWidth)
            HStack(alignment: .top, spacing: 12) {
                ForEach(OverviewLesson.chapters) { chapter in
                    if chapter != OverviewLesson.chapters.first {
                        SwiftUI.Divider().padding(.vertical, 6)
                    }
                    let items = OverviewLesson.allCases.filter { $0.destination == chapter }
                    VStack(alignment: .leading, spacing: 5) {
                        Button {
                            if let first = items.first { start(first, single: false) }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: chapter.icon).frame(width: 17)
                                Text(chapter.title).lineLimit(1).minimumScaleFactor(0.84)
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 13.5, weight: .semibold))
                            .padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.text("settings.tour.chapter", chapter.title))
                        ForEach(items, id: \.self) { item in
                            TourRow(item: item, selected: lesson == item, playing: state.playing && !still) {
                                start(item, single: true)
                            }
                            .help(item.detail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if !settings.running || settings.waitingForTap || settings.secure {
                recovery
            }
        }
    }

    private func start(_ item: OverviewLesson, single: Bool) {
        navigation.lesson = item
        state.start(single: single)
    }

    private var recovery: some View {
        Surface {
            LineItem(settings.status, reason, symbol: "hand.raised", color: .orange) {
                if settings.paused {
                    Button(L10n.text("settings.resume")) { settings.paused = false }
                } else if !settings.trusted || settings.waitingForTap {
                    Button(L10n.text("settings.home.permissions")) {
                        settings.beginSetup?(settings.trusted ? .input : .access)
                    }
                } else if settings.takeoverError != nil {
                    Button(L10n.text("settings.home.review")) { navigation.pane = .general }
                }
            }
        }
    }

    private var reason: String {
        if settings.paused { return L10n.text("settings.home.paused") }
        if !settings.trusted { return L10n.text("settings.home.access", L10n.brand) }
        if let error = settings.takeoverError { return error }
        if settings.waitingForTap { return L10n.text("settings.permissions.input.detail") }
        return settings.secure ? L10n.text("settings.home.secure") : L10n.text("settings.home.suspended")
    }
}

private struct TourRow: View {
    let item: OverviewLesson
    let selected: Bool
    let playing: Bool
    let action: () -> Void
    @Environment(\.windowTint) private var tint
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Group {
                    if selected || hover {
                        Image(systemName: selected && playing ? "waveform" : "play.fill")
                            .font(.system(size: 10, weight: .bold))
                    } else {
                        Text(String(format: "%02d", item.rawValue + 1))
                            .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }.frame(width: 17)
                Text(item.name)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? tint.onFill : .primary.opacity(0.87))
            .padding(.horizontal, 10).frame(height: 34)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(selected ? tint.fill : Color.primary.opacity(hover ? 0.07 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
