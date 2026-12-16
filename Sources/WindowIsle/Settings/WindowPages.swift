import SwiftUI

struct MotionPage: View {
    @ObservedObject var settings: Settings
    var body: some View {
        VStack(spacing: 22) {
            ZoneDemo(fraction: settings.options.centerFraction)
            GroupLabel(L10n.text("gestures.move.group")) {
                OptionRow(
                    L10n.text("gestures.move.enabled"), L10n.text("gestures.move.enabled.detail"),
                    $settings.options.controlDrag)
                Rule()
                OptionRow(
                    L10n.text("gestures.move.grid"), L10n.text("gestures.move.grid.detail"),
                    $settings.options.grid)
                    .disabled(!settings.options.controlDrag)
                Rule()
                LineItem(L10n.text("gestures.move.center"), L10n.text("gestures.move.center.detail")) {
                    ValueSlider(
                        amount: $settings.options.centerFraction, range: 0.15...0.50, step: 0.05,
                        label: L10n.text("gestures.move.center"),
                        display: L10n.text(
                            "gestures.value.percent", Int((settings.options.centerFraction * 100).rounded())))
                }.disabled(!settings.options.controlDrag)
            }
            GroupLabel(L10n.text("gestures.move.tiling")) {
                OptionRow(
                    L10n.text("gestures.move.snap"), L10n.text("gestures.move.snap.detail"),
                    $settings.options.controlSnap)
                Rule()
                OptionRow(
                    L10n.text("gestures.move.quick"), L10n.text("gestures.move.quick.detail"),
                    $settings.options.quickIsland)
                    .disabled(!settings.options.controlSnap || !settings.options.island)
                Rule()
                OptionRow(
                    L10n.text("gestures.move.partner"), L10n.text("gestures.move.partner.detail"),
                    $settings.options.partnerTab)
                    .disabled(!settings.options.controlSnap || !settings.options.edge)
                Rule()
                OptionRow(
                    L10n.text("gestures.move.link"), L10n.text("gestures.move.link.detail"),
                    $settings.options.linkedControlResize)
            }.disabled(!settings.options.controlDrag)
            Footnote(L10n.text("gestures.move.note", L10n.brand))
        }
    }
}

private struct ZoneDemo: View {
    let fraction: CGFloat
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
                                    .foregroundStyle(current ? Color.white : Color.primary.opacity(0.6))
                                    .frame(width: max(1, region.width - 2), height: max(1, region.height - 2))
                                    .background(
                                        current ? Color.accentColor : UI.canvas.opacity(0.94),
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
                }
                Spacer(minLength: 0)
            }.padding(12)
        }
    }
}

struct SnapPage: View {
    @ObservedObject var settings: Settings
    var body: some View {
        VStack(spacing: 22) {
            IslandDemo(
                spacing: settings.options.gap, tint: settings.options.tint, animated: settings.options.animate)
            GroupLabel(L10n.text("gestures.tile.group")) {
                OptionRow(
                    L10n.text("gestures.tile.edges"), L10n.text("gestures.tile.edges.detail"),
                    $settings.options.edge)
                Rule()
                LineItem(L10n.text("gestures.tile.range"), L10n.text("gestures.tile.range.detail")) {
                    Picker(L10n.text("gestures.tile.range.picker"), selection: $settings.options.sensitivity) {
                        ForEach(EdgeWidth.allCases, id: \.self) { width in Text(width.title).tag(width) }
                    }.labelsHidden().pickerStyle(.segmented).frame(minWidth: 165).fixedSize()
                }.disabled(!settings.options.edge)
                Rule()
                OptionRow(
                    L10n.text("gestures.tile.island"), L10n.text("gestures.tile.island.detail"),
                    $settings.options.island)
                Rule()
                LineItem(L10n.text("gestures.tile.gap"), L10n.text("gestures.tile.gap.detail")) {
                    ValueSlider(
                        amount: $settings.options.gap, range: 4...24, step: 2,
                        label: L10n.text("gestures.tile.gap"),
                        display: L10n.text("gestures.value.points", Int(settings.options.gap)))
                }
            }
            GroupLabel(L10n.text("gestures.tile.fill")) {
                OptionRow(
                    L10n.text("gestures.tile.candidates"), L10n.text("gestures.tile.candidates.detail"),
                    $settings.options.companions)
                    .disabled(!settings.options.island)
                Rule()
                OptionRow(L10n.text("gestures.tile.autoFill"), $settings.options.autoFill)
                    .disabled(!settings.options.island || !settings.options.companions)
                Rule()
                OptionRow(
                    L10n.text("gestures.tile.thumbnails"),
                    settings.capture ? L10n.text("gestures.tile.capture") : L10n.text("gestures.tile.noCapture"),
                    $settings.options.thumbnails)
                Rule()
                OptionRow(
                    L10n.text("gestures.tile.divider"), L10n.text("gestures.tile.divider.detail"),
                    $settings.options.divider)
                Rule()
                OptionRow(
                    L10n.text("gestures.tile.swap"), L10n.text("gestures.tile.swap.detail"),
                    $settings.options.swap)
                Rule()
                OptionRow(L10n.text("gestures.tile.restore"), $settings.options.restoreOnDrag)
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
    private let model = Island(screen: .init(x: 0, y: 0, width: 660, height: 440), notch: false)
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
        Surface {
            VStack(spacing: 12) {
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
                                    .fill(on ? Color.accentColor.opacity(0.92) : Color.white.opacity(0.63))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5).strokeBorder(
                                            .white.opacity(0.6), lineWidth: 0.7)
                                    )
                                    .overlay {
                                        if on {
                                            Image(systemName: "checkmark").foregroundStyle(.white).font(.headline)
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
            }.padding(12)
        }
    }
}

struct MissionPage: View {
    @ObservedObject var settings: Settings
    @State private var more = false
    @State private var direction: Direction? = .right
    @Environment(\.colorScheme) var scheme

    var body: some View {
        VStack(spacing: 22) {
            Surface {
                HStack(spacing: 20) {
                    ZStack {
                        IsleLandscape(night: scheme == .dark)
                        GeometryReader { proxy in
                            let area = CGRect(origin: .zero, size: proxy.size)
                            let a =
                                direction?.tiles.source.frame(area, gap: 5)
                                ?? CGRect(x: 8, y: 9, width: area.width * 0.47, height: area.height * 0.60)
                            let b =
                                direction?.tiles.selected.frame(area, gap: 5)
                                ?? CGRect(
                                    x: area.width * 0.44, y: area.height * 0.36, width: area.width * 0.51,
                                    height: area.height * 0.57)
                            block(L10n.text("gestures.mission.original"), rect: a, selected: false)
                            block(L10n.text("gestures.mission.selected"), rect: b, selected: true)
                        }.padding(12)
                    }.frame(width: 229, height: 133).clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 10) {
                        Text(
                            direction == nil ? L10n.text("gestures.mission.switch")
                                : L10n.text("gestures.mission.tile"))
                            .font(.system(size: 15.5, weight: .semibold))
                        Text(L10n.text("gestures.mission.preview"))
                            .lineSpacing(2).font(.system(size: 12.5)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            ForEach([Direction.left, .up, .down, .right], id: \.self) { d in
                                Button {
                                    withAnimation(
                                        settings.options.motion
                                            ? .spring(response: 0.29, dampingFraction: 0.87) : nil
                                    ) {
                                        direction = direction == d ? nil : d
                                    }
                                } label: {
                                    Text(d.arrow).font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(direction == d ? Color.white : Color.primary)
                                        .frame(width: 33, height: 25)
                                        .background(
                                            direction == d ? Color.accentColor : Color.primary.opacity(0.065),
                                            in: RoundedRectangle(cornerRadius: 6))
                                }.buttonStyle(.plain)
                                    .help(L10n.text("gestures.mission.direction", d.arrow))
                                    .accessibilityLabel(L10n.text("gestures.mission.direction", d.arrow))
                            }
                        }
                    }.padding(.trailing, 6)
                    Spacer(minLength: 0)
                }.padding(12)
            }
            GroupLabel(L10n.text("gestures.mission.group")) {
                OptionRow(
                    L10n.text("gestures.mission.commandTab"), L10n.text("gestures.mission.commandTab.detail"),
                    $settings.options.commandTab)
                Rule()
                LineItem(
                    L10n.text("gestures.mission.hold"),
                    settings.options.holdDelay == 0
                        ? L10n.text("gestures.mission.immediate") : L10n.text("gestures.mission.hold.detail")
                ) {
                    ValueSlider(
                        amount: $settings.options.holdDelay, range: 0...0.6, step: 0.01,
                        label: L10n.text("gestures.mission.hold"),
                        display: L10n.text(
                            "gestures.value.milliseconds", Int((settings.options.holdDelay * 1000).rounded())))
                }.disabled(!settings.options.commandTab)
                Rule()
                OptionRow(
                    L10n.text("gestures.mission.arrowPair"), L10n.text("gestures.mission.arrowPair.detail"),
                    $settings.options.arrowPair)
                    .disabled(!settings.options.commandTab)
            }
            GroupLabel(L10n.text("gestures.mission.appearance")) {
                OptionRow(L10n.text("gestures.mission.glow"), $settings.options.originGlow)
                    .disabled(!settings.options.commandTab)
                Rule()
                OptionRow(L10n.text("gestures.mission.highlight"), $settings.options.blueSelection)
                    .disabled(!settings.options.commandTab)
                Rule()
                OptionRow(
                    L10n.text("gestures.mission.icons"), L10n.text("gestures.mission.icons.detail"),
                    $settings.options.appIcons)
                Rule()
                OptionRow(
                    L10n.text("gestures.mission.close"), L10n.text("gestures.mission.close.detail"),
                    $settings.options.closeControls)
                Rule()
                OptionRow(
                    L10n.text("gestures.mission.quit"), L10n.text("gestures.mission.quit.detail"),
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
                                display: L10n.text(
                                    "gestures.value.seconds", String(format: "%.2f", settings.options.hoverDelay)))
                        }
                        Rule()
                        LineItem(L10n.text("gestures.mission.openTimeout")) {
                            ValueSlider(
                                amount: $settings.options.openTimeout, range: 0.5...5, step: 0.25,
                                label: L10n.text("gestures.mission.openTimeout"),
                                display: L10n.text(
                                    "gestures.value.seconds", String(format: "%.2f", settings.options.openTimeout)))
                        }
                        Rule()
                        LineItem(L10n.text("gestures.mission.closeTimeout")) {
                            ValueSlider(
                                amount: $settings.options.closeTimeout, range: 0.5...5, step: 0.25,
                                label: L10n.text("gestures.mission.closeTimeout"),
                                display: L10n.text(
                                    "gestures.value.seconds", String(format: "%.2f", settings.options.closeTimeout)))
                        }
                    }
                }.padding(.top, 10)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Footnote(L10n.text("gestures.mission.note"))
        }
    }

    private func block(_ label: String, rect: CGRect, selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 7)
            .fill(selected ? Color.accentColor : Color(white: 0.98).opacity(0.95))
            .overlay {
                Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(
                    selected ? .white : Color(white: 0.15))
            }
            .shadow(color: selected ? Color.clear : Color.yellow.opacity(0.8), radius: 5)
            .frame(width: rect.width, height: rect.height).position(rect.center)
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
            screen: .init(x: 0, y: 0, width: 660, height: 440), notch: false,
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
