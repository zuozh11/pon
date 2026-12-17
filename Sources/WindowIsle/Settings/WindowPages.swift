import SwiftUI

private struct DemoOption: View {
    @Environment(\.windowTint) private var tint
    let kind: DemoKind
    let options: Preferences
    let title: String
    let detail: String
    @Binding var value: Bool
    var enabled = true

    var body: some View {
        LineItem(title, detail) {
            FeatureDemoButton(kind: kind, options: options)
            Toggle(title, isOn: $value)
                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(tint.fill)
                .accessibilityHint(detail).disabled(!enabled)
        }
    }
}

struct MotionPage: View {
    @ObservedObject var settings: Settings

    var body: some View {
        VStack(spacing: 18) {
            ZoneDemo(fraction: settings.options.centerFraction, options: settings.options)
            GroupLabel(L10n.text("gestures.move.group")) {
                LineItem(L10n.text("gestures.move.enabled"), L10n.text("gestures.move.enabled.detail")) {
                    Picker(L10n.text("gestures.move.enabled"), selection: $settings.options.dragMode) {
                        Text(L10n.text("gestures.move.off")).tag(Preferences.DragMode.off)
                        Text(L10n.text("gestures.move.only")).tag(Preferences.DragMode.move)
                        Text(L10n.text("gestures.move.snap")).tag(Preferences.DragMode.tile)
                    }.labelsHidden().fixedSize()
                }
                Rule()
                DemoOption(kind: .grid, options: settings.options,
                    title: L10n.text("gestures.move.grid"), detail: L10n.text("gestures.move.grid.detail"),
                    value: $settings.options.grid, enabled: settings.options.controlDrag)
                Rule()
                LineItem(L10n.text("gestures.move.center"), L10n.text("gestures.move.center.detail")) {
                    ValueSlider(amount: $settings.options.centerFraction, range: 0.15...0.50, step: 0.05,
                        label: L10n.text("gestures.move.center"), unit: .percent)
                }.disabled(!settings.options.controlDrag)
            }
            Footnote(L10n.text("gestures.move.note", L10n.brand))
        }
    }
}

private struct ZoneDemo: View {
    @Environment(\.windowTint) private var tint
    let fraction: CGFloat
    let options: Preferences
    @State private var hover = ResizeTarget.move
    @Environment(\.colorScheme) var scheme
    private var zoneTitle: String {
        switch (hover.column, hover.row) {
        case (.middle, .middle): L10n.text("gestures.zone.center")
        case (.start, .middle): L10n.text("gestures.zone.left")
        case (.end, .middle): L10n.text("gestures.zone.right")
        case (.middle, .start): L10n.text("gestures.zone.top")
        case (.middle, .end): L10n.text("gestures.zone.bottom")
        case (.start, .start): L10n.text("gestures.zone.topLeft")
        case (.end, .start): L10n.text("gestures.zone.topRight")
        case (.start, .end): L10n.text("gestures.zone.bottomLeft")
        case (.end, .end): L10n.text("gestures.zone.bottomRight")
        }
    }

    private var zoneDetail: String {
        switch (hover.column, hover.row) {
        case (.middle, .middle):
            L10n.text("gestures.zone.center.detail")
        case (.middle, _), (_, .middle):
            L10n.text("gestures.zone.edge.detail")
        default:
            L10n.text("gestures.zone.corner.detail")
        }
    }

    private func arrow(_ target: ResizeTarget) -> String {
        switch (target.column, target.row) {
        case (.start, .start), (.end, .end): "arrow.up.left.and.arrow.down.right"
        case (.end, .start), (.start, .end): "arrow.up.right.and.arrow.down.left"
        case (.middle, .middle): "arrow.up.and.down.and.arrow.left.and.right"
        case (.middle, _): "arrow.up.and.down"
        default: "arrow.left.and.right"
        }
    }

    var body: some View {
        Surface {
            HStack(spacing: 23) {
                ZStack {
                    IsleLandscape(night: scheme == .dark)
                    GeometryReader { geo in
                        let bounds = CGRect(origin: .zero, size: geo.size)
                        ForEach(0..<9, id: \.self) { i in
                            let t = ResizeTarget(
                                column: .init(rawValue: i % 3 - 1)!, row: .init(rawValue: i / 3 - 1)!)
                            let region = t.region(in: bounds, center: fraction)
                            let current = hover == t
                            Button {
                                hover = t
                            } label: {
                                Image(systemName: arrow(t))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(current ? tint.onFill : Color.primary.opacity(0.6))
                                    .frame(width: max(1, region.width - 2), height: max(1, region.height - 2))
                                    .background(
                                        current ? tint.fill : UI.canvas.opacity(0.94),
                                        in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(
                                t == .move ? L10n.text("gestures.zone.center")
                                    : L10n.text("gestures.zone.resize", i + 1))
                            .position(region.center)
                        }
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            hover = ResizeTarget.from(
                                point: point, frame: CGRect(x: 0, y: 0, width: 215, height: 126),
                                center: fraction)
                        case .ended: hover = .move
                        }
                    }
                    .frame(width: 215, height: 126)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .shadow(color: Color.black.opacity(0.2), radius: 9, y: 4)
                }.frame(width: 280, height: 160).clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 11) {
                    Text(L10n.text("gestures.zone.hint")).font(.system(size: 12)).foregroundStyle(.secondary)
                    Label(zoneTitle, systemImage: arrow(hover)).foregroundStyle(Color.accentColor)
                        .font(.system(size: 17, weight: .semibold))
                    Text(zoneDetail).font(.system(size: 13)).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        HStack(spacing: 3) {
                            FeatureDemoButton(kind: .move, options: options)
                            Text(L10n.text("gestures.move.move"))
                        }
                        HStack(spacing: 3) {
                            FeatureDemoButton(kind: .resize, options: options)
                            Text(L10n.text("gestures.move.resize"))
                        }
                    }.font(.callout)
                }
                Spacer(minLength: 0)
            }.padding(12)
        }
    }
}

struct SnapPage: View {
    @ObservedObject var settings: Settings
    private var options: Preferences { settings.options }

    private var fillDetail: String {
        switch options.islandMode {
        case .off: L10n.text("gestures.tile.fill.off")
        case .single: L10n.text("gestures.tile.fill.single")
        case .choose: L10n.text("gestures.tile.fill.choose")
        case .automatic: L10n.text("gestures.tile.fill.detail")
        }
    }

    var body: some View {
        VStack(spacing: 18) {
            GroupLabel(L10n.text("gestures.tile.group")) {
                DemoOption(kind: .snap, options: options,
                    title: L10n.text("gestures.tile.edges"), detail: L10n.text("gestures.tile.edges.detail"),
                    value: $settings.options.edge)
                Rule()
                DemoOption(kind: .partner, options: options,
                    title: L10n.text("gestures.tile.partner"),
                    detail: options.canSnapFromCenter ? L10n.text("gestures.tile.partner.detail")
                        : L10n.text("gestures.tile.requires"),
                    value: $settings.options.partnerTab, enabled: options.canSnapFromCenter)
            }
            GroupLabel(L10n.text("gestures.tile.island")) {
                LineItem(L10n.text("gestures.tile.shake"), options.dragMode == .tile
                    ? L10n.text("gestures.tile.shake.control") : L10n.text("gestures.tile.shake.detail")) {
                    FeatureDemoButton(kind: .shake, options: options)
                    Picker(L10n.text("gestures.tile.shake"), selection: $settings.options.islandMode) {
                        Text(L10n.text("gestures.tile.off")).tag(Preferences.IslandMode.off)
                        Text(L10n.text("gestures.tile.single")).tag(Preferences.IslandMode.single)
                        Text(L10n.text("gestures.tile.choose")).tag(Preferences.IslandMode.choose)
                        Text(L10n.text("gestures.tile.auto")).tag(Preferences.IslandMode.automatic)
                    }.labelsHidden().fixedSize()
                }
                Rule()
                IslandDemo(spacing: options.gap, tint: options.tint, animated: options.animate)
                LineItem(L10n.text("gestures.tile.fill"), fillDetail) {
                    FeatureDemoButton(kind: .fill, options: options)
                }
            }
            GroupLabel(L10n.text("gestures.tile.adjust")) {
                LineItem(L10n.text("gestures.tile.link"), options.controlDrag
                    ? L10n.text("gestures.tile.link.detail") : L10n.text("gestures.tile.link.requires")) {
                    HStack(spacing: 16) {
                        HStack(spacing: 4) {
                            Toggle(L10n.text("gestures.tile.divider"), isOn: $settings.options.divider)
                            FeatureDemoButton(kind: .divider, options: options)
                        }
                        HStack(spacing: 4) {
                            Toggle(L10n.text("gestures.tile.linked"), isOn: $settings.options.linkedControlResize)
                                .disabled(!options.controlDrag)
                            FeatureDemoButton(kind: .linked, options: options)
                        }
                    }.toggleStyle(.checkbox).fixedSize()
                }
                Rule()
                DemoOption(kind: .swap, options: options,
                    title: L10n.text("gestures.tile.swap"), detail: L10n.text("gestures.tile.swap.detail"),
                    value: $settings.options.swap)
                Rule()
                DemoOption(kind: .restore, options: options,
                    title: L10n.text("gestures.tile.restore"), detail: "", value: $settings.options.restoreOnDrag)
            }
            GroupLabel(L10n.text("gestures.tile.display")) {
                OptionRow(L10n.text("gestures.tile.thumbnails"),
                    settings.capture ? L10n.text("gestures.tile.capture") : L10n.text("gestures.tile.noCapture"),
                    $settings.options.thumbnails)
                Rule()
                LineItem(L10n.text("gestures.tile.gap"), L10n.text("gestures.tile.gap.detail")) {
                    ValueSlider(amount: $settings.options.gap, range: 4...24, step: 2,
                        label: L10n.text("gestures.tile.gap"), unit: .points)
                }
                Rule()
                LineItem(L10n.text("gestures.tile.range"), options.edge
                    ? L10n.text("gestures.tile.range.detail") : L10n.text("gestures.tile.range.requires")) {
                    Picker(L10n.text("gestures.tile.range"), selection: $settings.options.sensitivity) {
                        ForEach(EdgeWidth.allCases, id: \.self) { width in Text(width.title).tag(width) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(!options.edge)
                }
            }
            Footnote(L10n.text("gestures.tile.note"))
        }
    }
}

private struct IslandDemo: View {
    let spacing: Double
    let tint: Tint
    let animated: Bool
    @State private var current = 4
    @Environment(\.colorScheme) private var scheme
    private let model = Island(screen: .init(x: 0, y: 0, width: 660, height: 440))
    private var group: Int { [0, 0, 1, 1, 2, 2, 2, 3, 3, 3, 3][current] }
    private var title: String {
        switch group {
        case 0: L10n.text("gestures.layout.halves")
        case 1: L10n.text("gestures.layout.wide")
        case 2: L10n.text("gestures.layout.stack")
        default: L10n.text("gestures.layout.grid")
        }
    }
    var body: some View {
        HStack(spacing: 20) {
            ZStack {
                IsleLandscape(night: scheme == .dark)
                GeometryReader { geo in
                    let window = CGRect(origin: .zero, size: geo.size)
                    ForEach(model.cells[current].layout, id: \.self) { tile in
                        let layout = tile.frame(
                            CGRect(x: 0, y: 0, width: window.width * 4, height: window.height * 4),
                            gap: max(7, spacing))
                        let on = tile == model.cells[current].tile
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(on ? tint.fill : Color.white.opacity(0.63))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5).strokeBorder(
                                    .white.opacity(0.6), lineWidth: 0.7)
                            )
                            .overlay {
                                if on {
                                    Image(systemName: "checkmark").foregroundStyle(tint.onFill).font(.headline)
                                }
                            }
                            .frame(width: layout.width / 4, height: layout.height / 4)
                            .position(x: layout.midX / 4, y: layout.midY / 4)
                    }
                }.padding(9)
            }
            .frame(width: 204, height: 122)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(L10n.text("gestures.layout.preview")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    ZStack {
                        NativePickerSample(selection: current, tint: tint, animated: animated)
                            .allowsHitTesting(false)
                        ForEach(model.cells.indices, id: \.self) { i in
                            let r = model.cells[i].rect
                            Button {
                                current = i
                            } label: {
                                Color.clear.frame(width: r.width / 594 * w, height: r.height / 128 * h)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in if inside { current = i } }
                            .accessibilityLabel(L10n.text("gestures.layout.tile", i + 1))
                            .position(x: (r.midX - 33) / 594 * w, y: (r.midY - 16) / 128 * h)
                        }
                    }
                }.frame(height: 79)
            }
            .padding(.trailing, 6)
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
    }
}

struct MissionPage: View {
    @ObservedObject var settings: Settings
    @State private var more = false
    private var options: Preferences { settings.options }

    private var switchDetail: String {
        guard options.commandTab else { return L10n.text("gestures.mission.system.detail") }
        return options.holdDelay == 0
            ? L10n.text("gestures.mission.immediate") : L10n.text("gestures.mission.commandTab.detail")
    }

    var body: some View {
        VStack(spacing: 18) {
            GroupLabel(L10n.text("gestures.mission.group")) {
                DemoOption(kind: .focus, options: options,
                    title: L10n.text("gestures.mission.smartFocus"), detail: L10n.text("gestures.mission.smartFocus.detail"),
                    value: $settings.options.smartFocus)
                Rule()
                LineItem(L10n.text("gestures.mission.commandTab"), switchDetail) {
                    FeatureDemoButton(kind: .switcher, options: options)
                    Picker(L10n.text("gestures.mission.commandTab"), selection: $settings.options.switchMode) {
                        Text(L10n.text("gestures.mission.system")).tag(Preferences.SwitchMode.system)
                        Text(L10n.text("gestures.mission.recent")).tag(Preferences.SwitchMode.recent)
                        Text(L10n.text("gestures.mission.covered")).tag(Preferences.SwitchMode.covered)
                    }.labelsHidden().fixedSize()
                }
                Rule()
                LineItem(L10n.text("gestures.mission.hold"), options.commandTab
                    ? L10n.text("gestures.mission.hold.detail") : L10n.text("gestures.mission.hold.requires")) {
                    FeatureDemoButton(kind: .overview, options: options)
                    ValueSlider(amount: $settings.options.holdDelay, range: 0...0.6, step: 0.01,
                        label: L10n.text("gestures.mission.hold"), unit: .milliseconds)
                        .disabled(!options.commandTab)
                }
            }
            GroupLabel(L10n.text("gestures.mission.appearance")) {
                DemoOption(kind: .pair, options: options,
                    title: L10n.text("gestures.mission.arrowPair"), detail: L10n.text("gestures.mission.arrowPair.detail"),
                    value: $settings.options.arrowPair)
                Rule()
                LineItem(L10n.text("gestures.mission.marks")) {
                    HStack(spacing: 14) {
                        Toggle(L10n.text("gestures.mission.icons"), isOn: $settings.options.appIcons)
                        Toggle(L10n.text("gestures.mission.glow"), isOn: $settings.options.originGlow)
                        Toggle(L10n.text("gestures.mission.highlight"), isOn: $settings.options.blueSelection)
                    }.toggleStyle(.checkbox).fixedSize()
                }
                Rule()
                LineItem(L10n.text("gestures.mission.depth"), L10n.text("gestures.mission.depth.detail")) {
                    FeatureDemoButton(kind: .visuals, options: options)
                    ValueSlider(amount: $settings.options.depthStrength, range: 0...1, step: 0.05,
                        label: L10n.text("gestures.mission.depth"), unit: .percent)
                }
            }
            GroupLabel(L10n.text("gestures.mission.actions")) {
                DemoOption(kind: .close, options: options,
                    title: L10n.text("gestures.mission.close"), detail: L10n.text("gestures.mission.close.detail"),
                    value: $settings.options.closeControls)
                Rule()
                OptionRow(L10n.text("gestures.mission.quit"), L10n.text("gestures.mission.quit.detail"),
                    $settings.options.quitShortcut)
            }
            DisclosureGroup(L10n.text("gestures.mission.more"), isExpanded: $more) {
                Surface {
                    VStack(spacing: 0) {
                        LineItem(L10n.text("gestures.mission.reverse"), L10n.text("gestures.mission.reverse.detail")) {
                            Picker(L10n.text("gestures.mission.reverse"), selection: $settings.options.reverseKeyCode) {
                                Text(L10n.text("gestures.mission.grave")).tag(UInt16(50))
                                Text(L10n.text("gestures.mission.comma")).tag(UInt16(43))
                                Text(L10n.text("gestures.mission.period")).tag(UInt16(47))
                            }.labelsHidden().frame(width: 144)
                        }
                        Rule()
                        LineItem(L10n.text("gestures.mission.hoverDelay")) {
                            ValueSlider(
                                amount: $settings.options.hoverDelay, range: 0...0.6, step: 0.05,
                                label: L10n.text("gestures.mission.hoverDelay"),
                                unit: .seconds)
                        }
                        Rule()
                        LineItem(L10n.text("gestures.mission.openTimeout")) {
                            ValueSlider(
                                amount: $settings.options.openTimeout, range: 0.5...5, step: 0.25,
                                label: L10n.text("gestures.mission.openTimeout"),
                                unit: .seconds)
                        }
                        Rule()
                        LineItem(L10n.text("gestures.mission.closeTimeout")) {
                            ValueSlider(
                                amount: $settings.options.closeTimeout, range: 0.5...5, step: 0.25,
                                label: L10n.text("gestures.mission.closeTimeout"),
                                unit: .seconds)
                        }
                    }
                }.padding(.top, 10)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Footnote(L10n.text("gestures.mission.note"))
        }
    }
}

/// The mini island uses exactly the production view and its actual hit boxes.
private struct NativePickerSample: NSViewRepresentable {
    let selection: Int
    let tint: Tint
    let animated: Bool
    func makeNSView(context: Context) -> PickerView {
        let view = PickerView()
        view.sampleMode = true
        view.animated = animated
        view.model = Island(
            screen: .init(x: 0, y: 0, width: 660, height: 440),
            nearby: .init(x: 0, y: 0, width: 660, height: 158))
        return view
    }
    func updateNSView(_ view: PickerView, context: Context) {
        view.tint = tint.color
        view.animated = animated
        view.selection = selection
        view.needsDisplay = true
    }
    static func dismantleNSView(_ view: PickerView, coordinator: ()) { view.stopFlight() }
}
