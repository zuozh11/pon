import SwiftUI

struct UpdateSettingsSection: View {
    @ObservedObject private var updates = PullUpdates.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(L10n.text("app.update.check")) { updates.check() }
                    .disabled(!updates.canCheck)
                if updates.enabled && !updates.canCheck {
                    ProgressView().controlSize(.small)
                }
                if !updates.status.isEmpty {
                    Text(updates.status).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Rule()
            OptionRow(
                L10n.text("app.update.checks"), L10n.text("settings.about.checks.detail"),
                Binding(get: { updates.checks }, set: { updates.setChecks($0) })
            ).disabled(!updates.enabled)
            Rule()
            OptionRow(
                L10n.text("app.update.installs"), L10n.text("app.update.installs.detail"),
                Binding(get: { updates.installs }, set: { updates.setInstalls($0) })
            )
            .disabled(!updates.checks)
        }
    }
}
