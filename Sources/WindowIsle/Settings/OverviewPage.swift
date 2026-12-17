import SwiftUI

enum OverviewLesson: CaseIterable {
    case partner, move, resize, shake, divider, quick, overview, layout

    var film: DemoKind {
        switch self {
        case .partner: .partner
        case .move: .move
        case .resize: .resize
        case .shake: .shake
        case .divider: .divider
        case .quick: .switcher
        case .overview: .overview
        case .layout: .layout
        }
    }

    var title: String {
        self == .partner ? L10n.text("settings.home.title") : film.title
    }

    var label: String {
        switch self {
        case .partner: L10n.text("settings.home.pair")
        case .move: L10n.text("settings.home.move")
        case .resize: L10n.text("settings.home.resize")
        case .shake: L10n.text("settings.home.shake")
        case .divider: L10n.text("settings.home.divider")
        case .quick: L10n.text("settings.home.quick")
        case .overview: L10n.text("settings.home.overview")
        case .layout: L10n.text("settings.home.layout")
        }
    }

    var symbol: String {
        switch self {
        case .partner: "rectangle.split.2x1"
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .resize: "arrow.up.left.and.arrow.down.right"
        case .shake: "waveform.path"
        case .divider: "rectangle.split.3x1"
        case .quick: "arrow.left.arrow.right"
        case .overview: "rectangle.3.group"
        case .layout: "bookmark"
        }
    }

    func destination(_ options: Preferences) -> Pane {
        switch self {
        case .partner: options.controlDrag && options.controlSnap ? .snap : .motion
        case .move, .resize: .motion
        case .shake, .divider: .snap
        case .quick, .overview: .mission
        case .layout: .library
        }
    }

    func hint(_ options: Preferences) -> String? {
        let enabled: Bool
        switch self {
        case .partner: enabled = options.canSnapFromCenter && options.partnerTab
        case .move, .resize: enabled = options.controlDrag
        case .shake: enabled = options.quickIsland
        case .divider: enabled = options.divider
        case .quick:
            if options.commandTab && options.holdDelay == 0 { return L10n.text("settings.home.immediate") }
            if options.commandTab && !options.smartQuickSwitch { return L10n.text("settings.home.recent") }
            enabled = options.commandTab
        case .overview: enabled = options.commandTab
        case .layout: enabled = true
        }
        return enabled ? nil : L10n.text("settings.home.off")
    }
}

struct OverviewPage: View {
    @ObservedObject var settings: Settings
    @ObservedObject var navigation: SettingsNavigation
    @State private var hovered: OverviewLesson?
    private var lesson: OverviewLesson { navigation.lesson }
    private var options: Preferences { settings.options }

    var body: some View {
        let destination = lesson.destination(options)
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 3) {
                ForEach(OverviewLesson.allCases, id: \.self) { item in
                    let selected = item == lesson
                    Button {
                        navigation.lesson = item
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: item.symbol).font(.system(size: 16)).frame(height: 19)
                            Text(item.label).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .foregroundStyle(selected ? options.tint.onFill : Color.primary.opacity(0.82))
                        .background {
                            RoundedRectangle(cornerRadius: 9)
                                .fill(selected ? options.tint.fill : Color.primary.opacity(hovered == item ? 0.065 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        if inside { hovered = item } else if hovered == item { hovered = nil }
                    }
                    .help(item.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            FeaturePlayer(kind: lesson.film, options: options, active: navigation.visible && !navigation.guide)
            DividerLine()
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    if lesson == .partner {
                        Text(L10n.text("settings.home.start"))
                        Text(L10n.text("settings.home.tab")).bold() + Text(L10n.text("settings.home.finish"))
                    } else {
                        Text(lesson.film.detail)
                    }
                    if let hint = lesson.hint(options) {
                        Text(hint).font(.callout).foregroundStyle(.secondary)
                    }
                }.font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { navigation.pane = destination } label: {
                    HStack {
                        Text(destination.title)
                        Image(systemName: "chevron.right").imageScale(.small)
                    }
                }.fixedSize().accessibilityLabel(L10n.text("settings.home.open", destination.title))
            }
            if !settings.running || settings.waitingForTap || settings.secure {
                recovery
            }
        }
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
