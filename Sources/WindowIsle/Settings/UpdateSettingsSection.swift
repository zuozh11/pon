import SwiftUI

struct UpdateSettingsSection: View {
    @ObservedObject private var updates = PullUpdates.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(L10n.text("app.update.check")) { updates.check() }
                    .disabled(!updates.canCheck)
                if updates.enabled && !updates.canCheck {
                    ProgressView().controlSize(.small)
                }
                if !updates.status.isEmpty {
                    Text(updates.status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle(L10n.text("app.update.checks"), isOn: Binding(get: { updates.checks }, set: updates.setChecks))
                .disabled(!updates.enabled)
            Toggle(L10n.text("app.update.installs"), isOn: Binding(get: { updates.installs }, set: updates.setInstalls))
                .disabled(!updates.checks)
        }
    }
}
