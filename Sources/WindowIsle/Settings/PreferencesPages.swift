import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct GeneralPage: View {
    @ObservedObject var settings: Settings
    @State private var resets = false
    var body: some View {
        VStack(spacing: 22) {
            if let error = settings.takeoverError {
                Surface {
                    LineItem(
                        L10n.text("settings.general.waiting"), error, symbol: "hand.raised.fill", color: .orange
                    ) {
                        Button(
                            settings.trusted
                                ? L10n.text("settings.general.takeover") : L10n.text("settings.general.check")
                        ) {
                            if settings.trusted { settings.retryTakeover?() } else { settings.beginSetup?(.access) }
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }
            GroupLabel(L10n.text("settings.general.startup")) {
                LineItem(
                    L10n.text("settings.general.management"),
                    settings.recentAction ?? L10n.text("settings.general.displays", NSScreen.screens.count)
                ) {
                    StatusDot(on: settings.running && !settings.waitingForTap && !settings.secure)
                    Text(settings.status).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Rule()
                LineItem(
                    L10n.text("settings.general.login"), L10n.text("settings.general.login.detail", L10n.brand)
                ) {
                    Toggle(
                        L10n.text("settings.general.login"),
                        isOn: .init(get: { settings.login }, set: settings.setLogin)
                    )
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                if settings.loginPending || settings.loginError != nil {
                    Rule()
                    LineItem(settings.loginError ?? L10n.text("settings.general.login.pending")) {
                        Button(L10n.text("settings.general.login.open")) {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    }
                }
                if settings.manageLegacy || settings.willHandBack {
                    Rule()
                    OptionRow(
                        L10n.text("settings.general.legacy"),
                        settings.willHandBack
                            ? L10n.text("settings.general.legacy.restore")
                            : L10n.text("settings.general.legacy.detail"),
                        $settings.manageLegacy)
                }
            }
            GroupLabel(L10n.text("settings.general.appearance")) {
                LineItem(L10n.text("settings.general.theme")) {
                    Picker(L10n.text("settings.general.appearance"), selection: $settings.options.appearance) {
                        ForEach(Appearance.allCases, id: \.self) { item in Text(item.title).tag(item) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 226)
                }
                Rule()
                LineItem(L10n.text("settings.general.accent"), L10n.text("settings.general.accent.detail")) {
                    HStack(spacing: 9) {
                        ForEach(Tint.allCases, id: \.self) { tint in
                            let picked = settings.options.tint == tint
                            Button {
                                settings.options.tint = tint
                            } label: {
                                Circle().fill(Color(nsColor: tint.color).gradient)
                                    .overlay {
                                        if tint == .system {
                                            Circle().fill(
                                                AngularGradient(
                                                    colors: [
                                                        .pink, .purple, .blue, .cyan, .green, .yellow, .orange,
                                                        .pink,
                                                    ],
                                                    center: .center))
                                        }
                                    }
                                    .overlay {
                                        if picked {
                                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(tint.onFill)
                                        }
                                    }.frame(width: 21, height: 21).padding(2.5)
                                    .overlay {
                                        Circle().strokeBorder(
                                            picked ? Color(nsColor: tint.color) : Color.clear, lineWidth: 1.5)
                                    }
                            }
                            .buttonStyle(.plain).help(tint.title).accessibilityLabel(tint.title)
                            .accessibilityAddTraits(picked ? .isSelected : [])
                        }
                    }
                }
                Rule()
                OptionRow(
                    L10n.text("settings.general.animations"),
                    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                        ? L10n.text("settings.general.animations.reduced")
                        : L10n.text("settings.general.animations.detail"),
                    $settings.options.animate)
            }
            GroupLabel(L10n.text("settings.permissions.title")) {
                LineItem(
                    L10n.text("settings.setup.title"), SetupIdentity.explanation,
                    symbol: "sparkles.rectangle.stack"
                ) {
                    Button(L10n.text("settings.setup.open")) { settings.beginSetup?(nil) }
                }
                Rule()
                LineItem(
                    SetupStep.access.pane,
                    L10n.text("settings.permissions.accessibility.detail"), symbol: "accessibility"
                ) {
                    if settings.trusted {
                        permissionOK(.access)
                    } else {
                        Button(L10n.text("settings.permissions.allow")) { settings.beginSetup?(.access) }
                    }
                }
                if #available(macOS 14, *), settings.options.usesThumbnails {
                    Rule()
                    LineItem(
                        SetupStep.previews.pane, L10n.text("settings.permissions.capture.detail"),
                        symbol: "rectangle.on.rectangle"
                    ) {
                        if settings.capture {
                            permissionOK(.previews)
                        } else {
                            Button(L10n.text("settings.permissions.thumbnails")) { settings.beginSetup?(.previews) }
                        }
                    }
                }
                if settings.waitingForTap && !settings.secure {
                    Rule()
                    LineItem(
                        L10n.text("settings.permissions.input"), L10n.text("settings.permissions.input.detail"),
                        symbol: "keyboard"
                    ) {
                        Button(L10n.text("settings.general.check")) { settings.beginSetup?(.input) }
                    }
                }
            }
            DisclosureGroup(L10n.text("settings.general.status")) {
                Surface {
                    LineItem(L10n.text("settings.general.defaults"), L10n.text("settings.general.defaults.detail"))
                    {
                        Button(L10n.text("settings.general.defaults.open")) { resets = true }
                    }
                }
                Footnote(L10n.text("settings.general.conflict"))
            }
        }
        .onAppear { settings.syncLogin() }
        .alert(L10n.text("settings.general.defaults.confirm"), isPresented: $resets) {
            Button(L10n.text("settings.cancel"), role: .cancel) {}
            Button(L10n.text("settings.general.defaults.restore"), role: .destructive) {
                var defaults = Preferences()
                defaults.ignored = settings.options.ignored
                defaults.hotkeys = settings.options.hotkeys
                settings.options = defaults
            }
        } message: {
            Text(L10n.text("settings.general.defaults.message"))
        }
    }

    private func permissionOK(_ step: SetupStep) -> some View {
        Button {
            settings.beginSetup?(step)
        } label: {
            Label(L10n.text("settings.permissions.granted"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color.green).font(.system(size: 12.5, weight: .medium))
        }.buttonStyle(.plain).help(L10n.text("settings.setup.open"))
    }
}

struct IgnoredPage: View {
    @ObservedObject var settings: Settings
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Surface {
                VStack(spacing: 0) {
                    LineItem(
                        settings.options.ignored.isEmpty
                            ? L10n.text("settings.exceptions.empty") : L10n.text("settings.exceptions.title"),
                        L10n.text("settings.exceptions.detail")
                    ) {
                        Button {
                            chooseApp()
                        } label: {
                            Label(L10n.text("settings.exceptions.add"), systemImage: "plus")
                        }.fixedSize()
                    }
                    ForEach(settings.options.ignored, id: \.self) { id in
                        Rule()
                        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                        HStack(spacing: 12) {
                            if let url {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                    .resizable().frame(width: 34, height: 34)
                            } else {
                                Image(systemName: "app.dashed").frame(width: 34)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(url?.deletingPathExtension().lastPathComponent ?? id).fontWeight(.medium)
                                if url != nil { Text(id).foregroundStyle(.secondary).font(.caption) }
                            }
                            .lineLimit(2).truncationMode(.middle).help(id)
                            Spacer()
                            Button {
                                settings.options.ignored.removeAll { $0 == id }
                            } label: {
                                Image(systemName: "minus")
                            }.buttonStyle(PlainIcon()).help(L10n.text("settings.exceptions.remove"))
                                .accessibilityLabel(L10n.text("settings.exceptions.remove.label", id))
                        }.padding(.horizontal, 15).padding(.vertical, 12)
                    }
                }
            }
            if let error { Footnote(error, symbol: "exclamationmark.triangle") }
            Footnote(L10n.text("settings.exceptions.mission", L10n.brand))
        }
    }
    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L10n.text("settings.exceptions.prompt")
        guard panel.runModal() == .OK else { return }
        error = nil
        var ids = settings.options.ignored
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier else {
                error = L10n.text("settings.exceptions.invalid")
                continue
            }
            if !ids.contains(id) { ids.append(id) }
        }
        settings.options.ignored = ids
    }
}

struct ShortcutsPage: View {
    @ObservedObject var settings: Settings
    @State private var notification: String?
    @State private var invalidAction: Action?
    @State private var monitor: Any?
    @State private var confirmClear = false
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("settings.shortcuts.detail"))
                    .foregroundStyle(.secondary).lineSpacing(2)
                Spacer()
                Button(L10n.text("settings.shortcuts.clearAll")) { confirmClear = true }
                    .fixedSize().disabled(settings.options.hotkeys.isEmpty)
            }
            group(L10n.text("settings.shortcuts.tools"), [.maximize, .center, .nextDisplay, .restore, .undo])
            group(L10n.text("settings.shortcuts.together"), [.pair, .solo])
            group(L10n.text("settings.shortcuts.halves"), Action.halves)
            group(L10n.text("settings.shortcuts.corners"), Action.corners)
            group(L10n.text("settings.shortcuts.thirds"), Action.thirds)
            Footnote(L10n.text("settings.shortcuts.hint", L10n.brand))
        }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            if settings.recording != nil { stopRecording() }
        }
        .alert(L10n.text("settings.shortcuts.confirm"), isPresented: $confirmClear) {
            Button(L10n.text("settings.cancel"), role: .cancel) {}
            Button(L10n.text("settings.shortcuts.clear"), role: .destructive) {
                stopRecording()
                settings.options.hotkeys = [:]
            }
        }
    }
    private func group(_ title: String, _ actions: [Action]) -> some View {
        GroupLabel(title) {
            ForEach(actions) { action in
                if action != actions.first { Rule() }
                HStack(spacing: 11) {
                    Image(systemName: action.icon).font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.accentColor).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title)
                        if action == .restore {
                            HStack(spacing: 3) {
                                Text(L10n.text("settings.shortcuts.drag")).font(.caption).foregroundStyle(
                                    .secondary)
                                FeatureDemoButton(kind: .restore, options: settings.options)
                            }
                        } else if action == .solo {
                            Text(L10n.text("settings.shortcuts.solo")).foregroundStyle(.secondary).font(.caption)
                        }
                    }
                    Spacer()
                    let saved = settings.options.hotkeys[action.rawValue]
                    let active = settings.recording == action
                    if saved != nil && !active {
                        Button {
                            settings.options.hotkeys[action.rawValue] = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).help(L10n.text("settings.shortcuts.remove")).accessibilityLabel(
                            L10n.text("settings.shortcuts.remove.label", action.title))
                    }
                    Button {
                        if active { stopRecording() } else { startRecording(action) }
                    } label: {
                        Text(
                            active
                                ? L10n.text("settings.shortcuts.recording")
                                : saved?.title ?? L10n.text("settings.shortcuts.record")
                        ).font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 9).frame(minWidth: 92, minHeight: 25)
                            .foregroundStyle(
                                active
                                    ? settings.options.tint.onFill
                                    : (saved == nil ? Color.secondary : Color.primary)
                            )
                            .background(
                                active ? settings.options.tint.fill : Color.primary.opacity(0.055),
                                in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).fixedSize()
                        .accessibilityLabel(L10n.text("settings.shortcuts.record.label", action.title))
                        .accessibilityValue(active ? L10n.text("settings.shortcuts.recording") : saved?.title ?? "")
                }.padding(.horizontal, 16).padding(.vertical, 8)
                if invalidAction == action, let notification {
                    Label(notification, systemImage: "exclamationmark.circle")
                        .font(.system(size: 12)).foregroundStyle(Color.orange)
                        .padding(.horizontal, 17).padding(.bottom, 10)
                }
            }
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        settings.recording = nil
    }

    private func startRecording(_ action: Action) {
        stopRecording()
        notification = nil
        invalidAction = action
        settings.recording = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard settings.recording == action else { return event }
            guard !event.isARepeat else { return nil }
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            if event.keyCode == 51 || event.keyCode == 117 {
                settings.options.hotkeys[action.rawValue] = nil
                stopRecording()
                return nil
            }
            let shortcut = Shortcut(code: event.keyCode, flags: event.cgEvent?.flags ?? [])
            if !shortcut.isAllowed {
                notification = L10n.text("settings.shortcuts.invalid")
            } else if let duplicate = settings.options.hotkeys.first(where: {
                $0.value == shortcut && $0.key != action.rawValue
            }),
                let owner = Action(rawValue: duplicate.key)
            {
                notification = L10n.text("settings.shortcuts.duplicate", owner.title)
            } else {
                settings.options.hotkeys[action.rawValue] = shortcut
                notification = nil
            }
            stopRecording()
            return nil
        }
    }
}
