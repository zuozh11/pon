import AppKit
import SwiftUI

/// A drag exports a file URL for this exact bundle. A drop is never treated
/// as a grant. Only the service check can advance the guide.
struct SetupDragSource: NSViewRepresentable {
    var activity: (Bool) -> Void

    func makeNSView(context: Context) -> Source { Source() }
    func updateNSView(_ view: Source, context: Context) { view.activity = activity }

    final class Source: NSView, NSDraggingSource {
        var activity: ((Bool) -> Void)?
        private var pressed: NSPoint?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) { pressed = event.locationInWindow }
        override func mouseUp(with event: NSEvent) { pressed = nil }

        static func item(for url: URL, bounds: CGRect) -> NSDraggingItem? {
            guard url.isFileURL, url.pathExtension == "app" else { return nil }
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(bounds, contents: UI.icon)
            return item
        }

        override func mouseDragged(with event: NSEvent) {
            let location = event.locationInWindow
            guard let pressed, hypot(location.x - pressed.x, location.y - pressed.y) >= 3,
                let item = Self.item(for: Bundle.main.bundleURL, bounds: bounds)
            else { return }
            self.pressed = nil
            activity?(true)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(
            _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
        ) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }

        func draggingSession(
            _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
        ) {
            activity?(false)
        }
    }
}

struct SetupHint: View {
    static let size = CGSize(width: 216, height: 256)
    @ObservedObject var model: SetupModel
    var dragging: (Bool) -> Void = { _ in }
    let send: (SetupAction) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false
    private var step: SetupStep { model.flow.step }
    private var confirmed: Bool { model.flow.phase == .confirmed }
    private var reconnect: Bool { step == .input && model.flow.snapshot.service == .reconnecting }
    private var title: String {
        if confirmed { return L10n.text("settings.setup.confirmed", step.label) }
        if reconnect { return L10n.text("settings.setup.reconnect.title") }
        return L10n.text("settings.setup.dragTitle", L10n.brand)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: confirmed ? "checkmark.circle.fill" : "hand.raised.fill")
                    .foregroundStyle(confirmed ? Color.green : .secondary)
                Text(step.pane)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.84)
            }
            .frame(height: 26)
            .padding(.top, 9)
            Spacer(minLength: 6)
            if confirmed {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 66)).foregroundStyle(.green)
                    .accessibilityHidden(true)
                    .frame(height: 86)
            } else if reconnect {
                Image(systemName: "keyboard").font(.system(size: 46)).frame(height: 86)
            } else {
                dragIcon
            }
            Spacer(minLength: 6)
            Text(title)
                .font(.system(size: 16.5, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.88).lineLimit(1).accessibilityAddTraits(.isHeader)
            Text(note)
                .font(.system(size: 12.5)).lineSpacing(2.5)
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 7)
            if model.inFinder && !confirmed && !reconnect {
                Button(model.inFinder ? L10n.text("settings.setup.toSystem") : L10n.text("settings.setup.finder")) {
                    send(model.inFinder ? .openPane : .reveal)
                }
                .buttonStyle(.link).font(.system(size: 12.5))
                .padding(.top, 7)
            }
            Spacer(minLength: 9)
            HStack(spacing: 9) {
                Button {
                    send(.back)
                } label: {
                    Text(L10n.text("settings.setup.back")).frame(maxWidth: .infinity).frame(height: 36)
                        .contentShape(Rectangle())
                }.buttonStyle(SetupButton(primary: false)).keyboardShortcut(.cancelAction)
                Button {
                    send(.check)
                } label: {
                    Text(L10n.text("settings.setup.check")).frame(maxWidth: .infinity).frame(height: 36)
                        .contentShape(Rectangle())
                }.buttonStyle(SetupButton(primary: true)).keyboardShortcut(.defaultAction)
            }
            .opacity(confirmed ? 0 : 1).disabled(confirmed).accessibilityHidden(confirmed)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 12)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color(white: scheme == .dark ? 0.155 : 0.988))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.primary.opacity(0.13)))
    }

    private var note: String {
        if confirmed { return L10n.text("settings.setup.continuing") }
        if reconnect { return L10n.text("settings.setup.reconnect.note", L10n.brand) }
        if model.inFinder { return L10n.text("settings.setup.finder.drag", L10n.brand) }
        if model.help { return L10n.text("settings.setup.restart", L10n.brand) }
        if step == .previews { return L10n.text("settings.setup.dropScreen") }
        return L10n.text("settings.setup.drag", L10n.brand)
    }

    private var dragIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 23, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(hovered ? 0.55 : 0.22),
                    style: StrokeStyle(lineWidth: 1.2, dash: [4, 4])
                )
                .frame(width: 86, height: 86)
            Image(systemName: model.direction)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Tint.graphite).frame(width: 29, height: 29)
                .background(Tint.pull.fill, in: Circle())
                .offset(x: model.direction == "arrow.left" ? -69 : 69)
                .accessibilityHidden(true)
            Image(nsImage: UI.icon).resizable().interpolation(.high)
                .frame(width: 79, height: 79)
                .shadow(color: .black.opacity(hovered ? 0.18 : 0.1), radius: 5, y: 4)
                .scaleEffect(hovered && !reduced && model.motion ? 1.055 : 1)
                .overlay(SetupDragSource(activity: dragging))
                .help(L10n.text("settings.setup.dragTitle", L10n.brand))
                .onHover { hovered = $0 }
                .animation(reduced || !model.motion ? nil : .easeOut(duration: 0.13), value: hovered)
                .accessibilityLabel(L10n.text("settings.setup.drag", L10n.brand))
                .accessibilityAction(named: L10n.text("settings.setup.finder")) { send(.reveal) }
        }
    }
}
