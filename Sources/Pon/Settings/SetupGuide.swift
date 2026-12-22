import AppKit
import ServiceManagement
import SwiftUI

enum SetupPurpose: Equatable { case service, prepare, detached }

enum SetupAction {
    case openPane, back, skip, finish, check, reveal, preferences, resume, install
    case review(SetupStep)
}

@MainActor
final class SetupModel: ObservableObject {
    @Published var flow: SetupFlow
    @Published var help = false
    @Published var inFinder = false
    @Published var motion = true
    @Published var failedToOpen = false
    @Published var direction = "arrow.right"
    @Published var play = true

    let purpose: SetupPurpose
    init(_ flow: SetupFlow, purpose: SetupPurpose = .service) {
        self.flow = flow
        self.purpose = purpose
    }
}

struct SetupGuide: View {
    static let size = CGSize(width: 516, height: 528)
    @ObservedObject var model: SetupModel
    @ObservedObject var settings: Settings
    var still: Double? = nil
    let send: (SetupAction) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var identity = false
    @State private var reviewedDesktop = false
    @State private var seenConflicts: Set<DesktopSettings.Conflict> = []
    private var flow: SetupFlow { model.flow }
    private var step: SetupStep { flow.step }
    private var dragOptions: Preferences {
        settings.options.dragModifiers.isEmpty ? Preferences() : settings.options
    }

    private var motion: Bool { settings.options.animate && !reduced && still == nil }
    private var reconnect: Bool { step == .input && flow.snapshot.service == .reconnecting }
    private var confirmed: Bool { flow.phase == .confirmed }
    private var active: Bool { flow.snapshot.controlsReady }
    private var preparing: Bool { model.purpose != .service }
    private var canDemonstrate: Bool {
        !reconnect && !confirmed && (step != .ready || (!preparing && active && settings.options.canSnapFromCenter))
    }

    private var title: String {
        if flow.inspecting { return L10n.text("settings.setup.confirmed", step.label) }
        if preparing && step == .ready && active { return L10n.text("settings.setup.prepare.ready") }
        if preparing && step == .access { return L10n.text("settings.setup.prepare.title", L10n.brand) }
        switch step {
        case .access: return L10n.text("settings.setup.control.title", L10n.brand)
        case .input:
            return reconnect
                ? L10n.text("settings.setup.reconnect.title")
                : L10n.text("settings.setup.input.title")
        case .previews: return L10n.text("settings.setup.capture.title")
        case .ready:
            switch flow.snapshot.service {
            case .paused: return L10n.text("settings.setup.paused", L10n.brand)
            case .locked: return L10n.text("settings.setup.locked")
            case .conflict: return L10n.text("settings.setup.conflict")
            default: return L10n.text("settings.setup.ready", L10n.brand)
            }
        }
    }

    private var detail: String {
        if model.failedToOpen { return L10n.text("settings.setup.path", step.pane) }
        if flow.inspecting {
            return step == .access
                ? L10n.text("settings.setup.control.allowed", L10n.brand)
                : L10n.text("settings.setup.capture.allowed", L10n.brand)
        }
        if preparing && step == .ready && active {
            return model.purpose == .prepare
                ? L10n.text("settings.setup.prepare.continue") : L10n.text("settings.setup.prepare.detached")
        }
        if preparing && step == .access { return L10n.text("settings.setup.prepare.note", L10n.brand) }
        if reconnect && model.help { return L10n.text("settings.setup.reconnect.again", L10n.brand) }
        switch step {
        case .access: return L10n.text("settings.setup.control.note", L10n.brand)
        case .input:
            return reconnect
                ? L10n.text("settings.setup.reconnect.note", L10n.brand)
                : L10n.text("settings.setup.input.note", L10n.brand)
        case .previews: return L10n.text("settings.setup.capture.note", L10n.brand)
        case .ready:
            switch flow.snapshot.service {
            case .paused: return L10n.text("settings.home.paused")
            case .locked: return L10n.text("settings.setup.locked.note")
            case .conflict: return L10n.text("settings.setup.conflict.note")
            default:
                return settings.options.canSnapFromCenter
                    ? L10n.text("settings.setup.ready.tip", dragOptions.studioDragKeys)
                    : L10n.text("settings.setup.ready.note", L10n.brand)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: 47)
            let conflicts = settings.desktop.relevant(to: settings.options)
            if step == .ready && active && !preparing && !reviewedDesktop
                && (!conflicts.isEmpty || !seenConflicts.isEmpty)
            {
                VStack(spacing: 16) {
                    Text(L10n.text("settings.desktop.title"))
                        .font(.system(size: 25, weight: .bold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    ScrollView {
                        Surface { DesktopCompatibility(settings: settings, reviewed: seenConflicts) }
                            .padding(1)
                    }
                    Button {
                        reviewedDesktop = true
                    } label: {
                        Text(L10n.text("settings.desktop.continue"))
                            .frame(maxWidth: .infinity).frame(height: 42).contentShape(Rectangle())
                    }
                    .buttonStyle(SetupButton(primary: true))
                    .keyboardShortcut(.defaultAction)
                }
                .frame(width: 456)
                .padding(.bottom, 25)
                .onAppear { seenConflicts.formUnion(conflicts) }
                .onChange(of: conflicts) { seenConflicts.formUnion($0) }
            } else {
                guideContent
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color(white: scheme == .dark ? 0.138 : 0.985))
        .ignoresSafeArea()
        .animation(motion ? .easeOut(duration: 0.21) : nil, value: step)
        .tint(Tint.pon.control(scheme))
    }

    @ViewBuilder private var guideContent: some View {
        SetupIllustration(
            step: step, play: model.play && motion && canDemonstrate,
            still: still, enabled: settings.options.animate && !reduced && canDemonstrate,
            keycaps: dragOptions.studioKeycaps
        ).frame(width: 456, height: 202)
        VStack(spacing: 0) {
            Text(title).font(.system(size: 25, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader).padding(.top, 19)
            Text(detail).font(.system(size: 13.5)).foregroundStyle(.primary.opacity(0.78))
                .multilineTextAlignment(.center).lineSpacing(3)
                .frame(width: 438, height: 44).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)
            Spacer(minLength: 6)
            if step == .ready {
                summary
            } else {
                permission
            }
            Spacer(minLength: 12)
            footer
        }
        .frame(width: 456)
        .id(step)
        .transition(motion ? .opacity.combined(with: .offset(y: 5)) : .identity)
        .padding(.bottom, 25)
    }

    private var header: some View {
        ZStack {
            HStack(spacing: 5) {
                Image(nsImage: UI.smallIcon).frame(width: 25, height: 25)
                Text(L10n.brand).font(.system(size: 15, weight: .bold, design: .rounded))
            }.accessibilityElement(children: .combine)
            HStack(spacing: 11) {
                Spacer()
                HStack(spacing: 4) {
                    ForEach(flow.steps, id: \.self) { page in
                        Capsule().fill(progressColor(page))
                            .frame(width: step == page ? 19 : 6, height: 6)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    L10n.text(
                        "settings.setup.progress", (flow.steps.firstIndex(of: step) ?? 0) + 1,
                        flow.steps.count, step.label))
                Button {
                    identity.toggle()
                } label: {
                    Image(systemName: "info.circle").font(.system(size: 14))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel(L10n.text("settings.setup.identity.title"))
                .help(L10n.text("settings.setup.identity.title"))
                .popover(isPresented: $identity, arrowEdge: .bottom) {
                    SetupIdentityView()
                }
            }.padding(.trailing, 24)
        }
    }

    private func progressColor(_ page: SetupStep) -> Color {
        if page == step { return scheme == .dark ? Tint.pon.fill : Tint.graphite }
        let earlier = flow.steps.prefix { $0 != step }.contains(page)
        return earlier && flow.granted(page) ? Tint.pon.fill : .secondary.opacity(0.25)
    }

    private var permission: some View {
        let granted = flow.granted(step)
        return HStack(spacing: 13) {
            Image(nsImage: UI.guideIcon).frame(width: 42, height: 42)
                .overlay(SetupDragSource(activity: { _ in }))
                .accessibilityLabel(L10n.text("settings.setup.dragTitle", L10n.brand))
                .accessibilityHidden(granted || reconnect)
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.text("settings.setup.privacy")).font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(step.pane).font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.9)
            }
            Spacer(minLength: 4)
            if granted {
                Label(L10n.text("settings.permissions.granted"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.green)
            } else if reconnect {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary).accessibilityHidden(
                    true)
            } else {
                Button {
                    send(.openPane)
                } label: {
                    Image(systemName: "arrow.up.right").font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 30).background(Color.primary.opacity(0.05), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel(L10n.text("settings.setup.openSystem"))
            }
        }
        .padding(.horizontal, 15).frame(height: 68)
        .background(Color.primary.opacity(0.042), in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.055)))
        .accessibilityElement(children: .combine)
    }

    private var summary: some View {
        VStack(spacing: 13) {
            HStack(spacing: 10) {
                status(.access)
                if flow.snapshot.thumbnails && flow.snapshot.supportsCapture && active {
                    status(.previews)
                }
            }
            if preparing {
                Text(SetupIdentity.signer ?? Bundle.main.bundleIdentifier ?? L10n.brand)
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 9) {
                    Toggle(
                        L10n.text("settings.general.login"),
                        isOn: .init(get: { settings.login }, set: { settings.setLogin($0) })
                    ).toggleStyle(.switch).controlSize(.small).font(.system(size: 12.5))
                    if settings.loginPending || settings.loginError != nil {
                        Button(L10n.text("settings.general.login.open")) {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                        .buttonStyle(.link)
                        .help(settings.loginError ?? L10n.text("settings.general.login.pending"))
                    }
                }
            }
        }
    }

    private func status(_ page: SetupStep) -> some View {
        let available = flow.granted(page)
        let name = available ? page.label : L10n.text("settings.setup.icons")
        return Button {
            send(.review(page))
        } label: {
            HStack(spacing: 5) {
                Image(systemName: available ? "checkmark.circle.fill" : "square.grid.2x2")
                    .foregroundStyle(available ? Color.green : .secondary)
                Text(name)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 12).frame(height: 30)
            .background(Color.primary.opacity(0.055), in: Capsule())
            .contentShape(Capsule())
        }.buttonStyle(.plain)
            .accessibilityLabel(available ? "\(name), \(L10n.text("settings.permissions.granted"))" : name)
            .help(page.pane)
    }

    @ViewBuilder private var footer: some View {
        if confirmed {
            Label(L10n.text("settings.setup.confirmed", step.label), systemImage: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.green)
                .frame(height: 42)
        } else if preparing && step == .ready {
            HStack(spacing: 12) {
                if model.purpose == .prepare && active {
                    action(L10n.text("settings.setup.prepare.cancel"), .finish, primary: false)
                    action(L10n.text("settings.setup.prepare.install"), .install)
                } else {
                    action(L10n.text("settings.guide.done"), .finish)
                }
            }
        } else if step == .ready && active {
            action(L10n.text("settings.setup.start"), .preferences)
        } else if step == .ready {
            HStack(spacing: 12) {
                if flow.snapshot.service == .conflict {
                    action(L10n.text("settings.setup.later"), .finish, primary: false)
                } else {
                    action(L10n.text("settings.setup.preferences", L10n.brand), .preferences, primary: false)
                }
                if flow.snapshot.service == .paused {
                    action(L10n.text("settings.resume"), .resume)
                } else if flow.snapshot.service == .conflict {
                    action(L10n.text("settings.home.review"), .preferences)
                } else {
                    action(L10n.text("settings.guide.done"), .finish)
                }
            }
        } else if flow.inspecting {
            HStack(spacing: 12) {
                action(L10n.text("settings.setup.view"), .openPane, primary: false)
                action(L10n.text("settings.setup.back"), .back)
            }
        } else {
            HStack(spacing: 12) {
                if step == .previews {
                    action(L10n.text("settings.setup.skip"), .skip, primary: false)
                } else {
                    action(L10n.text("settings.setup.later"), .finish, primary: false)
                }
                if reconnect {
                    action(L10n.text("settings.setup.check"), .check)
                } else {
                    action(L10n.text("settings.setup.openSystem"), .openPane, external: true)
                }
            }
        }
    }

    private func action(_ text: String, _ action: SetupAction, primary: Bool = true, external: Bool = false)
        -> some View
    {
        let stepAtDisplay = step
        return Button {
            guard model.flow.step == stepAtDisplay else { return }
            send(action)
        } label: {
            HStack(spacing: 7) {
                Text(text)
                if external { Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold)) }
            }
            .frame(maxWidth: .infinity).frame(height: 42).contentShape(Rectangle())
        }
        .buttonStyle(SetupButton(primary: primary))
        .keyboardShortcut(primary ? .defaultAction : nil)
    }
}

struct SetupButton: ButtonStyle {
    var primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13.5, weight: primary ? .semibold : .medium))
            .foregroundStyle(primary ? Tint.graphite : Color.primary)
            .background(
                primary ? Tint.pon.fill : Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(primary ? 0.06 : 0.04)))
            .brightness(configuration.isPressed ? -0.07 : 0)
    }
}

private struct SetupIdentityView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("settings.setup.identity.title")).font(.headline)
            Text(SetupIdentity.explanation).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            SwiftUI.Divider()
            if let signer = SetupIdentity.signer {
                Text(L10n.text("settings.setup.identity.signer")).foregroundStyle(.secondary)
                Text(signer).textSelection(.enabled)
            }
            if let id = Bundle.main.bundleIdentifier {
                Text(L10n.text("settings.setup.identity.bundle")).foregroundStyle(.secondary)
                Text(id).textSelection(.enabled)
            }
        }.font(.system(size: 12.5)).padding(18).frame(width: 302)
    }
}

struct SetupIllustration: View {
    let step: SetupStep
    let play: Bool
    let still: Double?
    let enabled: Bool
    var keycaps = Preferences().studioKeycaps
    @State private var phase = 0.0
    @State private var replay = 0

    var scene: SetupArtwork.Scene {
        switch step {
        case .access: .access
        case .input: .input
        case .previews: .previews
        case .ready: .ready
        }
    }

    var body: some View {
        ZStack(alignment: step == .ready ? .topTrailing : .bottomTrailing) {
            SetupArtwork(scene: scene, phase: still ?? (play ? phase : 1), title: step.pane, keycaps: keycaps)
            HStack(spacing: 4) {
                Text(L10n.text("settings.setup.demo"))
                    .font(.system(size: 10.5, weight: .medium))
                if enabled {
                    Button {
                        replay += 1
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 20, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!play)
                    .accessibilityLabel(L10n.text("settings.setup.replay"))
                    .help(L10n.text("settings.setup.replay"))
                }
            }
            .foregroundStyle(.white).padding(.horizontal, 8).frame(height: 24)
            .background(.black.opacity(0.62), in: Capsule()).padding(9)
        }
        .id(step)
        .task(id: "\(step.rawValue)-\(play)-\(replay)") {
            guard play else { return }
            var reset = Transaction(animation: nil)
            reset.disablesAnimations = true
            withTransaction(reset) { phase = 0 }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            withAnimation(.linear(duration: step == .previews ? 2.1 : 3.2)) { phase = 1 }
        }
    }
}
