import SwiftUI

extension DesktopSettings.Conflict {
    fileprivate var label: String {
        switch self {
        case .edges: L10n.text("settings.desktop.edges")
        case .top: L10n.text("settings.desktop.top")
        case .option: L10n.text("settings.desktop.option")
        case .grouping: L10n.text("settings.desktop.grouping")
        }
    }
}

struct DesktopCompatibility: View {
    @ObservedObject var settings: Settings
    var reviewed: Set<DesktopSettings.Conflict> = []
    private var pending: Set<DesktopSettings.Conflict> { settings.desktop.relevant(to: settings.options) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let listed = pending.union(reviewed)
            let tiling = DesktopSettings.Conflict.allCases.filter { $0 != .grouping && listed.contains($0) }
            if !tiling.isEmpty {
                section(L10n.text("settings.desktop.tiling"), tiling)
            }
            if listed.contains(.grouping) {
                section(L10n.text("settings.desktop.mission"), [.grouping])
            }
            if settings.desktop.stageManager && settings.options.commandTab {
                Label(L10n.text("settings.desktop.stage"), systemImage: "info.circle")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if pending.isEmpty && !(settings.desktop.stageManager && settings.options.commandTab) {
                Label(L10n.text("settings.desktop.clear"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            DesktopSettingsLink()
        }
        .font(.system(size: 13))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private func section(_ title: String, _ issues: [DesktopSettings.Conflict]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            ForEach(issues, id: \.self) { issue in
                let active = pending.contains(issue)
                Label {
                    Text(issue.label).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: active ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(active ? Color.orange : .green)
                }
            }
        }
    }
}

struct DesktopChecklist: View {
    let desktop: DesktopSettings
    let options: Preferences

    private var checks: [DesktopSettings.Conflict] {
        if #available(macOS 15, *) { return DesktopSettings.Conflict.allCases }
        return [.grouping]
    }

    var body: some View {
        let conflicts = desktop.relevant(to: options)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(checks, id: \.self) { issue in
                row(issue.label, enabled: desktop.enabled[issue], conflict: conflicts.contains(issue))
            }
            let limited = desktop.stageManager && options.commandTab
            row(
                L10n.text("settings.desktop.stageTitle"), enabled: desktop.stageManagerState,
                conflict: limited, detail: limited ? L10n.text("settings.desktop.stage") : "")
            SwiftUI.Divider()
            DesktopSettingsLink()
        }
        .font(.system(size: 13))
        .padding(16)
    }

    private func row(_ title: String, enabled: Bool?, conflict: Bool, detail: String = "") -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                    if let enabled {
                        Text(enabled ? L10n.text("settings.desktop.on") : L10n.text("settings.desktop.off"))
                            .font(.callout).foregroundStyle(.secondary).fixedSize()
                    }
                }
                if !detail.isEmpty {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if enabled != nil {
                Label {
                    Text(
                        conflict ? L10n.text("settings.desktop.disable") : L10n.text("settings.desktop.compatible"))
                } icon: {
                    Image(systemName: conflict ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .accessibilityHidden(true)
                }
                .foregroundStyle(conflict ? Color.red : .green)
                .fixedSize()
            } else {
                Label(L10n.text("settings.desktop.unknown"), systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DesktopSettingsLink: View {
    var body: some View {
        Button {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        } label: {
            Label(L10n.text("settings.desktop.open"), systemImage: "arrow.up.right.square")
        }
        .buttonStyle(.link)
    }
}
