import AppKit
import SwiftUI

enum Pane: String, Identifiable, CaseIterable {
    case home
    case motion
    case snap
    case mission
    case library
    case shortcuts
    case ignored
    case general
    case about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: L10n.text("settings.pane.home")
        case .motion: L10n.text("settings.pane.motion")
        case .snap: L10n.text("settings.pane.snap")
        case .mission: L10n.text("settings.pane.mission")
        case .library: L10n.text("settings.pane.library")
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
        case .library: "bookmark"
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
        case .library: "layouts"
        case .shortcuts: "shortcuts"
        case .ignored: "ignore"
        case .general: "general"
        case .about: "about"
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var pane: Pane = .home
    @Published var lesson: OverviewLesson = .partner
    @Published var creating = false
    @Published var visible = false
    @Published var guide = false
}

struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var navigation: SettingsNavigation
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint = settings.options.tint.control(scheme)
        HStack(alignment: .top, spacing: 0) {
            sidebar.frame(width: 207)
            Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 0.65)
            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    Text(navigation.pane == .home ? navigation.lesson.title : navigation.pane.title)
                        .font(.system(size: 22, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        navigation.guide = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "questionmark.circle").font(.system(size: 14))
                            Text(L10n.text("settings.guide.title")).font(.system(size: 12.5, weight: .medium))
                        }
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(L10n.text("settings.guide.open"))
                }.padding(.horizontal, 32).padding(.top, 30).padding(.bottom, 19)
                ScrollView {
                    Group {
                        switch navigation.pane {
                        case .home: OverviewPage(settings: settings, navigation: navigation)
                        case .motion: MotionPage(settings: settings)
                        case .snap: SnapPage(settings: settings)
                        case .mission: MissionPage(settings: settings)
                        case .library:
                            LibraryPage(
                                settings: settings, library: settings.library, creating: $navigation.creating)
                        case .shortcuts: ShortcutsPage(settings: settings)
                        case .ignored: IgnoredPage(settings: settings)
                        case .general: GeneralPage(settings: settings)
                        case .about: AboutPage(settings: settings)
                        }
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, 2)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 830)
                    .frame(maxWidth: .infinity)
                }
                .id(navigation.pane)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(scheme == .dark ? Color(white: 0.112) : Color(red: 0.972, green: 0.972, blue: 0.968))
        }
        .background(SidebarMaterial())
        .environment(\.windowTint, settings.options.tint)
        .tint(tint).accentColor(tint)
        .ignoresSafeArea()
        .sheet(isPresented: $navigation.guide) { HelpSheet() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: UI.icon).resizable().interpolation(.high).frame(width: 49, height: 49)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.brand).font(.system(size: 21, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.8)
                    Text(L10n.text("settings.sidebar.subtitle")).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }.padding(.leading, 4).padding(.bottom, 21)
            row(.home)
            sidebarTitle(L10n.text("settings.sidebar.windows"))
            ForEach([Pane.motion, .snap, .mission, .library]) { row($0) }
            sidebarTitle(L10n.text("settings.sidebar.preferences"))
            ForEach([Pane.shortcuts, .ignored, .general, .about]) { row($0) }
            Spacer(minLength: 14)
            DividerLine().padding(.horizontal, 5)
            HStack(spacing: 7) {
                StatusDot(on: settings.running && !settings.secure && !settings.waitingForTap)
                Text(settings.status).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                Spacer(minLength: 0)
                if settings.trusted {
                    let action =
                        settings.paused ? L10n.text("settings.resume") : L10n.text("settings.pause", L10n.brand)
                    Button {
                        settings.paused.toggle()
                    } label: {
                        Image(systemName: settings.paused ? "play.fill" : "pause.fill").imageScale(.small)
                    }.buttonStyle(PlainIcon(active: settings.paused))
                        .help(action)
                        .accessibilityLabel(action)
                } else {
                    Button(L10n.text("settings.sidebar.authorize")) { settings.beginSetup?(.access) }.buttonStyle(.link)
                        .controlSize(.small)
                }
            }.frame(minHeight: 41).padding(.horizontal, 9).padding(.top, 9)
        }
        .padding(.horizontal, 13)
        .padding(.top, 48).padding(.bottom, 13)
        .frame(maxHeight: .infinity)
    }

    private func sidebarTitle(_ label: String) -> some View {
        Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.leading, 12).padding(.top, 17).padding(.bottom, 6)
    }

    private func row(_ pane: Pane) -> some View {
        PaneButton(pane: pane, current: $navigation.pane)
    }
}

private struct PaneButton: View {
    @Environment(\.windowTint) private var tint
    let pane: Pane
    @Binding var current: Pane
    @State private var hovering = false
    var body: some View {
        let selected = current == pane
        Button {
            current = pane
        } label: {
            HStack(spacing: 0) {
                Image(systemName: pane.icon).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? tint.onFill : Color.primary.opacity(0.72))
                    .frame(width: 20).padding(.trailing, 11)
                Text(pane.title).font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.9)
                Spacer(minLength: 0)
                if pane == .about { UpdateBadge() }
            }
            .padding(.horizontal, 12).frame(height: 35)
            .foregroundStyle(selected ? tint.onFill : Color.primary)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? tint.fill : Color.primary.opacity(hovering ? 0.065 : 0))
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
    @ObservedObject private var updates = PullUpdates.shared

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
    @ObservedObject var settings: Settings
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: UI.icon).resizable().interpolation(.high).frame(width: 82, height: 82)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.brand).font(.system(size: 21, weight: .bold, design: .rounded))
                    Text(L10n.text("settings.about.version", UI.version)).foregroundStyle(.secondary)
                    Link(L10n.text("settings.about.author", "zuozh11"), destination: URL(string: "https://github.com/zuozh11")!)
                }
                Spacer()
                Link("GitHub", destination: URL(string: "https://github.com/zuozh11/pull")!)
                Link(L10n.text("settings.about.feedback"), destination: URL(string: "https://github.com/zuozh11/pull/issues")!)
            }
            GroupLabel(L10n.text("settings.about.updates")) {
                UpdateSettingsSection().frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            GroupLabel(L10n.text("settings.about.mac")) {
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
                    DiagnosticsButton(settings: settings)
                }
            }
            Button(L10n.text("settings.about.licenses")) {
                let urls = ["Pull-LICENSE", "MissionTab-LICENSE", "CursorResize-LICENSE", "Sparkle-LICENSE"].compactMap {
                    Bundle.main.url(forResource: $0, withExtension: "txt")
                }
                if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            }.buttonStyle(.link).font(.system(size: 12.5))
        }
    }
}

private struct DiagnosticsButton: View {
    @ObservedObject var settings: Settings
    @State private var copied = false

    private func answer(_ value: Bool) -> String {
        value ? L10n.text("settings.diagnostics.yes") : L10n.text("settings.diagnostics.no")
    }

    var body: some View {
        Button(copied ? L10n.text("settings.diagnostics.copied") : L10n.text("settings.diagnostics.copy")) {
            let text = [
                L10n.text("settings.diagnostics.version", L10n.brand, UI.version),
                ProcessInfo.processInfo.operatingSystemVersionString,
                L10n.text("settings.diagnostics.displays", NSScreen.screens.count),
                L10n.text("settings.diagnostics.access", answer(settings.trusted), answer(settings.capture)),
                L10n.text(
                    "settings.diagnostics.input", answer(settings.keysReady), answer(settings.mouseReady),
                    answer(settings.secure)),
                L10n.text(
                    "settings.diagnostics.windows", answer(SystemWindow.supportsNumbers),
                    answer(SystemWindow.supportsDock)),
                L10n.text("settings.diagnostics.status", settings.status),
            ].joined(separator: "\n")
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(text, forType: .string)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
        }
    }
}

struct HelpSheet: View {
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.text("settings.guide.title")).font(.system(size: 22, weight: .bold))
                Spacer()
                Button(L10n.text("settings.guide.done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                VStack(spacing: 18) {
                    GroupLabel(L10n.text("settings.guide.dragging")) {
                        row(L10n.text("settings.guide.drag.keys"), L10n.text("settings.guide.drag"))
                        Rule()
                        row(L10n.text("settings.guide.shake.keys"), L10n.text("settings.guide.shake"))
                        Rule()
                        row(L10n.text("settings.guide.partner.keys"), L10n.text("settings.guide.partner"))
                        Rule()
                        row("⌥ / Esc", L10n.text("settings.guide.cancel"))
                    }
                    GroupLabel(L10n.text("settings.guide.tiling")) {
                        row(L10n.text("settings.guide.sides.keys"), L10n.text("settings.guide.sides"))
                        Rule()
                        row(L10n.text("settings.guide.edges.keys"), L10n.text("settings.guide.edges"))
                        Rule()
                        row("Tab · ↑ ↓ · ↩", L10n.text("settings.guide.fill"))
                        Rule()
                        row(L10n.text("settings.guide.swap.keys"), L10n.text("settings.guide.swap"))
                        Rule()
                        row(L10n.text("settings.guide.divider.keys"), L10n.text("settings.guide.divider"))
                    }
                    GroupLabel(L10n.text("settings.pane.mission")) {
                        row("⌘ Tab", L10n.text("settings.guide.switch"))
                        Rule()
                        row(L10n.text("settings.guide.focus.keys"), L10n.text("settings.guide.focus"))
                        Rule()
                        row("← ↑ ↓ →", L10n.text("settings.guide.arrows"))
                        Rule()
                        row("⌘ W / ⌘ Q", L10n.text("settings.guide.close"))
                    }
                    Footnote(L10n.text("settings.guide.undo", Action.solo.title))
                }.padding(.vertical, 3).padding(.horizontal, 2)
            }
        }.padding(24).frame(width: 595, height: 592)
    }

    private func row(_ keys: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Keycap(keys).frame(width: 128, alignment: .leading)
            Text(text).font(.system(size: 12.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(.horizontal, 14).padding(.vertical, 9)
    }
}
