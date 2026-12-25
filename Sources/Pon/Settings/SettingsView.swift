import AppKit
import SwiftUI

enum Pane: String, Identifiable, CaseIterable {
    case general
    case home
    case snap
    case mission
    case motion
    case shortcuts
    case ignored
    case about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: L10n.text("settings.pane.home")
        case .motion: L10n.text("settings.pane.motion")
        case .snap: L10n.text("settings.pane.snap")
        case .mission: L10n.text("settings.pane.mission")
        case .shortcuts: L10n.text("settings.pane.shortcuts")
        case .ignored: L10n.text("settings.pane.ignored")
        case .general: L10n.text("settings.pane.general")
        case .about: L10n.text("settings.pane.about", L10n.brand)
        }
    }
    var icon: String {
        switch self {
        case .home: "square.grid.2x2"
        case .motion: "cursorarrow.motionlines"
        case .snap: "rectangle.split.2x1"
        case .mission: "macwindow.on.rectangle"
        case .shortcuts: "keyboard"
        case .ignored: "minus.circle"
        case .general: "gearshape"
        case .about: "info.circle"
        }
    }
    var file: String {
        switch self {
        case .home: "home"
        case .motion: "move"
        case .snap: "snap"
        case .mission: "switch"
        case .shortcuts: "shortcuts"
        case .ignored: "ignore"
        case .general: "general"
        case .about: "about"
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var pane: Pane = .general
    @Published var lesson: OverviewLesson = .handle
    @Published var visible = false
}

struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var navigation: SettingsNavigation
    @Environment(\.colorScheme) private var scheme

    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let tint = UI.control(scheme)
        return HStack(alignment: .top, spacing: 0) {
            sidebar
                .frame(width: 200)
                .ponGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .background(alignment: .bottom) {
                    PonLandscape(night: scheme == .dark)
                        .frame(height: 148)
                        .mask(
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .allowsHitTesting(false)
                }
                .padding(8)
            VStack(spacing: 0) {
                Text(navigation.pane.title)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 32).padding(.top, 24).padding(.bottom, 16)
                    .frame(maxWidth: 830)
                content.id(navigation.pane)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: SettingsAccess.minimum.width, minHeight: SettingsAccess.minimum.height)
        .background(scheme == .dark ? Color(white: 0.125) : Color(white: 0.958))
        .tint(tint).accentColor(tint)
        .ignoresSafeArea()
        .environment(\.studioVisible, navigation.visible && settings.recording == nil)
    }

    @ViewBuilder private var content: some View {
        switch navigation.pane {
        case .motion, .snap, .mission:
            WindowPage(settings: settings, pane: navigation.pane)
        case .home:
            GeometryReader { proxy in
                let width = min(830, proxy.size.width) - 64
                let overview = OverviewPage(settings: settings, navigation: navigation, filmWidth: width)
                    .padding(.horizontal, 32)
                    .padding(.top, 2)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 830)
                    .frame(maxWidth: .infinity)
                // Only a recovery message may need extra space. Keep the film
                // independent of the scrollbar to avoid a layout feedback loop.
                ViewThatFits(in: .vertical) {
                    overview
                    ScrollView { overview }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        default:
            ScrollView {
                Group {
                    switch navigation.pane {
                    case .shortcuts: ShortcutsPage(settings: settings)
                    case .ignored: IgnoredPage(settings: settings)
                    case .general: GeneralPage(settings: settings)
                    case .about: AboutPage(settings: settings)
                    default: EmptyView()
                    }
                }
                .padding(.horizontal, 32)
                .padding(.top, 2)
                .padding(.bottom, 32)
                .frame(maxWidth: 830)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: UI.sidebarIcon).frame(width: 49, height: 49)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.brand).font(.system(size: 21, weight: .bold, design: .rounded)).lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(L10n.text("settings.sidebar.subtitle")).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }.padding(.leading, 4).padding(.bottom, 20)
            row(.general)
            row(.home)
            sidebarTitle(L10n.text("settings.sidebar.windows"))
            ForEach(OverviewLesson.chapters) { row($0) }
            sidebarTitle(L10n.text("settings.sidebar.preferences"))
            ForEach([Pane.shortcuts, .ignored, .about]) { row($0) }
            Spacer(minLength: 14)
            SidebarButton(icon: "power", title: L10n.text("app.menu.quit", L10n.brand), action: confirmPonQuit)
                .padding(.top, 9)
        }
        .background {
            Capsule().fill(UI.gold)
                .matchedGeometryEffect(id: navigation.pane, in: selection, isSource: false)
                .animation(
                    reduced || !settings.options.animate ? nil : .spring(response: 0.3, dampingFraction: 0.86),
                    value: navigation.pane
                )
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 8)
        .padding(.top, 40).padding(.bottom, 8)
        .frame(maxHeight: .infinity)
    }

    private func sidebarTitle(_ label: String) -> some View {
        Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.leading, 12).padding(.top, 17).padding(.bottom, 6)
    }

    private func row(_ pane: Pane) -> some View {
        SidebarButton(
            icon: pane.icon, title: pane.title, selected: navigation.pane == pane, updates: pane == .about
        ) {
            navigation.pane = pane
        }
        .matchedGeometryEffect(id: pane, in: selection)
    }
}

private struct SidebarButton: View {
    let icon: String
    let title: String
    var selected = false
    var updates = false
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Image(systemName: icon).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? UI.onGold : Color.primary.opacity(0.72))
                    .frame(width: 20).padding(.trailing, 11)
                Text(title).font(.system(size: 13.5, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.9)
                Spacer(minLength: 0)
                if updates { UpdateBadge() }
            }
            .padding(.horizontal, 12).frame(height: 35)
            .foregroundStyle(selected ? UI.onGold : Color.primary)
            .background {
                Capsule().fill(Color.primary.opacity(hovering && !selected ? 0.075 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .padding(.vertical, 1)
    }
}

private struct UpdateBadge: View {
    @ObservedObject private var updates = PonUpdates.shared

    var body: some View {
        if updates.hasUpdate {
            Text(L10n.text("settings.sidebar.update"))
                .font(.system(size: 11, weight: .semibold))
                .fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(.foreground.opacity(0.12), in: Capsule())
                .accessibilityLabel(L10n.text("settings.sidebar.update.accessibility"))
        }
    }
}

private struct AboutPage: View {
    private enum Request: Equatable {
        case mail(String?)
        case copy(changeCount: Int)
    }

    @Environment(\.studioVisible) private var visible
    @State private var request: Request?
    @State private var copied = false
    @StateObject private var composer = FeedbackComposer()
    @State private var showFeedback = false
    @ObservedObject var settings: Settings
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Surface {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Image(nsImage: UI.aboutIcon)
                            .frame(width: 64, height: 64).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                Text(L10n.brand).font(.system(size: 21, weight: .bold, design: .rounded))
                                Text(L10n.text("settings.about.version", UI.version))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Button {
                                request = .mail(nil)
                            } label: {
                                Label(L10n.text("settings.about.author"), systemImage: "envelope")
                            }
                            .buttonStyle(.link).font(.callout)
                            .disabled(request != nil)
                            .help(L10n.text("settings.feedback.email.detail"))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    Rule()
                    actions
                }
            }
            GroupLabel(L10n.text("settings.about.updates")) {
                UpdateSettingsSection()
            }
            Surface {
                VStack(spacing: 0) {
                    LineItem(
                        L10n.text("settings.about.privacy"), L10n.text("settings.about.privacy.detail"),
                        symbol: "lock.shield"
                    ) {
                        EmptyView()
                    }
                    Rule()
                    LineItem(
                        L10n.text("settings.about.diagnostics"), L10n.text("settings.about.diagnostics.detail"),
                        symbol: "stethoscope"
                    ) {
                        Button {
                            request = .copy(changeCount: NSPasteboard.general.changeCount)
                        } label: {
                            ZStack {
                                Text(L10n.text("settings.diagnostics.copy")).opacity(copied ? 0 : 1)
                                Label(L10n.text("settings.diagnostics.copied"), systemImage: "checkmark")
                                    .opacity(copied ? 1 : 0)
                            }
                            .animation(settings.options.motion ? .easeOut(duration: 0.15) : nil, value: copied)
                        }
                        .accessibilityLabel(
                            L10n.text(copied ? "settings.diagnostics.copied" : "settings.diagnostics.copy")
                        )
                        .disabled(request != nil)
                        .task(id: copied) {
                            guard copied else { return }
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            copied = false
                        }
                    }
                }
            }
        }
        .onDisappear { request = nil }
        .onChange(of: visible) { if !$0 { request = nil } }
        .task(id: request) {
            // SwiftUI cancels collection on navigation or when the window closes.
            guard let active = request else { return }
            let report = await SupportReport.collect(settings: settings)
            guard !Task.isCancelled, request == active else { return }
            request = nil
            switch active {
            case .mail(let events):
                composer.compose(summary: report.summary, events: events)
            case .copy(let changeCount):
                let pasteboard = NSPasteboard.general
                guard pasteboard.changeCount == changeCount else { return }
                pasteboard.clearContents()
                copied = pasteboard.setString(report.summary, forType: .string)
            }
        }
        .sheet(item: $composer.recovery) { FeedbackRecovery(failure: $0) }
    }

    private var actions: some View {
        HStack(spacing: 5) {
            Link(destination: URL(string: "https://github.com/zuozh11/pon")!) {
                Label {
                    Text(L10n.text("settings.about.repo"))
                } icon: {
                    if let icon = Self.github {
                        Image(nsImage: icon).renderingMode(.template).resizable().scaledToFit()
                            .frame(width: 16, height: 16)
                    } else {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                    }
                }
            }
            SwiftUI.Divider().frame(height: 16)
            Button {
                showFeedback = true
            } label: {
                Label(L10n.text("settings.about.feedback"), systemImage: "bubble.left")
            }
            .disabled(request != nil)
            .popover(isPresented: $showFeedback) {
                FeedbackChoices(events: settings.supportEvents.text) { events in
                    if request == nil { request = .mail(events) }
                }
            }
            SwiftUI.Divider().frame(height: 16)
            Button {
                let urls = [L10n.brand, "MissionTab", "CursorResize", "Sparkle", "Octicons"].compactMap {
                    Bundle.main.url(forResource: $0 + "-LICENSE", withExtension: "txt")
                }
                if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            } label: {
                Label(L10n.text("settings.about.licenses"), systemImage: "doc.text")
            }
        }
        .buttonStyle(AboutActionStyle(animated: settings.options.motion))
        .padding(6)
    }

    // GitHub Primer Octicons, mark-github-16. See Octicons-LICENSE.txt.
    private static let github = Bundle.main.url(forResource: "GitHub", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }
}

private struct AboutActionStyle: ButtonStyle {
    let animated: Bool

    func makeBody(configuration: Configuration) -> some View {
        Item(label: configuration.label, pressed: configuration.isPressed, animated: animated)
    }

    private struct Item: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let animated: Bool
        @State private var hovering = false

        var body: some View {
            label
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.88)
                .foregroundStyle(.primary)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 32)
                .background(
                    Color.primary.opacity(pressed ? 0.13 : hovering ? 0.065 : 0),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(animated ? .easeOut(duration: 0.1) : nil, value: hovering)
        }
    }
}
