import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The public route is a constant. It never receives user input, a report or a log.
struct FeedbackDraft {
    static let issue = URL(string: "https://github.com/zuozh11/pon/issues/new?template=bug_report.yml")!
    static let recipient = "zuozhi22@outlook.com"
    let subject: String
    let body: String

    init(version: String = UI.version, summary: String, language: Bundle = L10n.resources) {
        let version = version.components(separatedBy: .newlines).joined(separator: " ")
        subject = L10n.text("settings.feedback.subject", language: language, L10n.brand, version)
        body = [
            L10n.text("settings.feedback.problem", language: language),
            L10n.text("settings.feedback.steps", language: language),
            L10n.text("settings.feedback.actual", language: language),
            L10n.text("settings.feedback.expected", language: language),
            L10n.text("settings.feedback.context", language: language),
            L10n.text("settings.feedback.summary", language: language),
            summary,
        ].joined(separator: "\n\n")
    }

    var mailURL: URL? {
        // In particular, '+' is not a space and '&' must not start another header.
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let crlf = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        guard let title = subject.addingPercentEncoding(withAllowedCharacters: safe),
            let message = crlf.addingPercentEncoding(withAllowedCharacters: safe)
        else { return nil }
        return URL(string: "mailto:\(Self.recipient)?subject=\(title)&body=\(message)")
    }
}

extension L10n {
    fileprivate static func text(_ key: String, language: Bundle, _ args: CVarArg...) -> String {
        string(key, in: language, arguments: args)
    }
}

/// Hold the file only while the system composer consumes the attachment.
final class FeedbackAttachment {
    let url: URL

    init(events: String) throws {
        let fs = FileManager.default
        let directory = fs.temporaryDirectory.appendingPathComponent("Pull-\(UUID().uuidString)", isDirectory: true)
        try fs.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        url = directory.appendingPathComponent("\(L10n.brand)-events.txt")
        do {
            try events.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            try? fs.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

@MainActor
final class FeedbackComposer: NSObject, ObservableObject, NSSharingServiceDelegate {
    struct Recovery: Identifiable {
        let id = UUID()
        let draft: FeedbackDraft
        let events: String?
    }

    @Published var recovery: Recovery?
    private var pending: (service: NSSharingService, file: FeedbackAttachment?, recovery: Recovery)?

    func compose(summary: String, events: String?) {
        let draft = FeedbackDraft(summary: summary)
        let request = Recovery(draft: draft, events: events?.isEmpty == false ? events : nil)
        // Use the same default app for both languages. An encoded Chinese report
        // can run well over 2 KB. Never truncate it or put a log in the URL.
        if request.events == nil, let url = draft.mailURL, NSWorkspace.shared.open(url) {
            return
        }
        guard let service = NSSharingService(named: .composeEmail) else {
            recovery = request
            return
        }
        let file: FeedbackAttachment?
        do {
            file = try request.events.map { try FeedbackAttachment(events: $0) }
        } catch {
            recovery = request
            return
        }
        var items: [Any] = [draft.body]
        if let file { items.append(file.url) }
        guard service.canPerform(withItems: items) else {
            recovery = request
            return
        }
        pending = (service, file, request)
        service.delegate = self
        service.recipients = [FeedbackDraft.recipient]
        service.subject = draft.subject
        service.perform(withItems: items)
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        if pending?.service === sharingService { pending = nil }
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        guard pending?.service === sharingService else { return }
        if (error as? CocoaError)?.code != .userCancelled { recovery = pending?.recovery }
        pending = nil
    }
}

struct FeedbackChoices: View {
    let events: String
    var language: Bundle = L10n.resources
    let compose: (String?) -> Void
    @State private var includeEvents = false
    @State private var choseMail = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.windowTint) private var tint

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 7) {
                Button {
                    choseMail = true
                    dismiss()
                } label: {
                    Label(L10n.text("settings.feedback.email", language: language), systemImage: "envelope.fill")
                }
                .buttonStyle(FeedbackAction(primary: true))
                .keyboardShortcut(.defaultAction)
                detail(L10n.text("settings.feedback.email.detail", language: language))
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("settings.feedback.attach", language: language))
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(.primary)
                    detail(
                        events.isEmpty
                            ? L10n.text("settings.feedback.empty", language: language)
                            : L10n.text("settings.feedback.attach.detail", language: language))
                }
                Spacer(minLength: 0)
                Toggle(L10n.text("settings.feedback.attach", language: language), isOn: $includeEvents)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(tint.fill)
                    .disabled(events.isEmpty)
            }
            .padding(.horizontal, 2)

            SwiftUI.Divider()

            VStack(spacing: 7) {
                Button {
                    dismiss()
                    NSWorkspace.shared.open(FeedbackDraft.issue)
                } label: {
                    HStack(spacing: 6) {
                        Text(L10n.text("settings.feedback.issue", language: language))
                        Image(systemName: "arrow.up.right").imageScale(.small)
                    }
                }
                .buttonStyle(FeedbackAction(primary: false))
                detail(L10n.text("settings.feedback.issue.detail", language: language))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 286)
        .padding(16)
        .onDisappear {
            let attach = includeEvents
            includeEvents = false
            guard choseMail else { return }
            choseMail = false
            compose(attach ? events : nil)
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.system(size: 12))
            .foregroundStyle(Color.primary.opacity(0.76))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FeedbackAction: ButtonStyle {
    var primary: Bool
    @Environment(\.windowTint) private var tint
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let state = configuration.isPressed ? 0.15 : hovering ? 0.08 : 0
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(primary ? tint.onFill : .primary)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(primary ? tint.fill : Color.primary.opacity(0.045), in: shape)
            .overlay(shape.fill((primary ? tint.onFill : Color.primary).opacity(state)))
            .overlay(
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.55 : primary ? 0.08 : 0.22))
            )
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

struct FeedbackRecovery: View {
    let failure: FeedbackComposer.Recovery
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var saveFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("settings.feedback.unavailable")).font(.headline)
            Text(L10n.text("settings.feedback.manual")).fixedSize(horizontal: false, vertical: true)
            if let events = failure.events {
                Button(L10n.text("settings.feedback.save")) {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "\(L10n.brand)-events.txt"
                    panel.allowedContentTypes = [.plainText]
                    panel.begin { response in
                        guard response == .OK, let url = panel.url else { return }
                        do { try events.write(to: url, atomically: true, encoding: .utf8) } catch {
                            saveFailed = true
                        }
                    }
                }.buttonStyle(.link)
                if saveFailed { Text(L10n.text("settings.feedback.saveFailed")).foregroundStyle(.secondary) }
            }
            HStack {
                Button(copied ? L10n.text("settings.diagnostics.copied") : L10n.text("settings.feedback.copy")) {
                    let text = [FeedbackDraft.recipient, failure.draft.subject, failure.draft.body].joined(
                        separator: "\n\n")
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(text, forType: .string)
                }
                Spacer()
                Button(L10n.text("settings.guide.done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 400)
    }
}
