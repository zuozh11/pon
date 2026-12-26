import SwiftUI

/// Keep the desktop visible when the controls scroll. Only the preview receives
/// intermediate slider values, so dragging never reconfigures the event taps.
struct WindowPage: View {
    @ObservedObject var settings: Settings
    let pane: Pane
    @State private var draft: Double?
    @State private var marginDraft: Double?
    @State private var demoPresented = false
    @Environment(\.studioVisible) private var visible

    private func demo(_ topic: WindowDemo.Topic) -> WindowDemo {
        WindowDemo(topic: topic, options: settings.options)
    }

    private var preview: Preferences {
        var options = settings.options
        if let draft {
            switch pane {
            case .motion: options.centerFraction = draft
            case .snap: options.gap = draft
            case .mission: options.depthStrength = draft
            default: break
            }
        }
        if let marginDraft { options.margin = marginDraft }
        return options
    }

    var body: some View {
        VStack(spacing: 0) {
            MiniDesktop(pane: pane, options: preview)
                .aspectRatio(640 / 240, contentMode: .fit)
                .environment(\.studioVisible, visible && !demoPresented)
                .padding(.horizontal, 32)
                .frame(maxWidth: 830)
                .padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch pane {
                    case .motion: motion
                    case .snap: tiling
                    case .mission: overview
                    default: EmptyView()
                    }
                }
                .padding(.horizontal, 32)
                .padding(.top, 1)
                .padding(.bottom, 26)
                .frame(maxWidth: 830)
                .frame(maxWidth: .infinity)
            }
        }
        .onPreferenceChange(DemoPresentation.self) { [isVisible = $demoPresented] in
            isVisible.wrappedValue = $0
        }
    }

    private var motion: some View {
        Surface {
            VStack(alignment: .leading, spacing: 0) {
                LineItem(L10n.text("gestures.move.keys"), L10n.text("gestures.move.keys.detail"), demo: demo(.keys))
                {
                    ModifierButtons(selection: $settings.options.dragModifiers)
                }
                if let warning = modifierWarning {
                    Footnote(warning, symbol: "exclamationmark.triangle")
                        .padding(.horizontal, 13).padding(.bottom, 12)
                }
                Rule()
                OptionRow(
                    L10n.text("gestures.move.grid"), L10n.text("gestures.move.grid.detail"),
                    demo: demo(.grid), $settings.options.grid)
                Rule()
                LineItem(
                    L10n.text("gestures.move.center"), L10n.text("gestures.move.center.detail"), demo: demo(.center)
                ) {
                    ValueSlider(
                        amount: $settings.options.centerFraction, range: 0.15...0.50, step: 0.05,
                        label: L10n.text("gestures.move.center"), unit: .percent,
                        initial: Preferences().centerFraction, draft: $draft)
                }
            }
        }
    }

    private var modifierWarning: String? {
        let keys = settings.options.dragModifiers
        if keys.contains(.fn) { return L10n.text("gestures.move.fn") }
        if keys.contains(.option) { return L10n.text("gestures.move.option") }
        if keys.contains(.command) { return L10n.text("gestures.move.command") }
        return nil
    }

    @ViewBuilder private var tiling: some View {
        Surface {
            VStack(alignment: .leading, spacing: 0) {
                OptionRow(
                    L10n.text("gestures.tile.divider"), L10n.text("gestures.tile.divider.detail"),
                    demo: demo(.handle), $settings.options.divider)
                Rule()
                OptionRow(
                    L10n.text("gestures.tile.edges"), L10n.text("gestures.tile.edges.detail"),
                    demo: demo(.edges), $settings.options.edge)
                Rule()
                LineItem(L10n.text("gestures.tile.gap"), L10n.text("gestures.tile.gap.detail"), demo: demo(.gap)) {
                    ValueSlider(
                        amount: $settings.options.gap, range: 4...24, step: 2,
                        label: L10n.text("gestures.tile.gap"), unit: .points,
                        initial: Preferences().gap, draft: $draft)
                }
                Rule()
                LineItem(
                    L10n.text("gestures.tile.margin"), L10n.text("gestures.tile.margin.detail"), demo: demo(.margin)
                ) {
                    ValueSlider(
                        amount: $settings.options.margin, range: 4...24, step: 2,
                        label: L10n.text("gestures.tile.margin"), unit: .points,
                        initial: Preferences().margin, draft: $marginDraft)
                }
            }
        }
        Surface {
            VStack(alignment: .leading, spacing: 0) {
                OptionRow(
                    L10n.text("gestures.tile.island"), L10n.text("gestures.tile.island.detail"),
                    demo: demo(.island), $settings.options.quickIsland)
                if settings.options.quickIsland {
                    Rule()
                    ChoiceCards(title: L10n.text("gestures.tile.fill")) {
                        fill(
                            .single, "macwindow", L10n.text("gestures.tile.single"),
                            L10n.text("gestures.tile.fill.single"))
                        fill(
                            .assisted, "sparkles", L10n.text("gestures.tile.auto"),
                            L10n.text("gestures.tile.fill.detail"))
                    }
                }
            }
        }
        Surface {
            OptionRow(
                L10n.text("gestures.tile.stage"), L10n.text("gestures.tile.stage.detail"),
                $settings.options.avoidStageManager)
        }
    }

    @ViewBuilder private var overview: some View {
        Surface {
            if settings.desktop.stageManager {
                LineItem(L10n.text("gestures.mission.commandTab"), L10n.text("settings.desktop.stage")) {
                    Toggle(L10n.text("gestures.mission.commandTab"), isOn: .constant(false))
                        .labelsHidden().toggleStyle(.switch).disabled(true)
                }
            } else {
                OptionRow(
                    L10n.text("gestures.mission.commandTab"),
                    settings.options.commandTab
                        ? L10n.text("gestures.mission.commandTab.detail")
                        : L10n.text("gestures.mission.system.detail"),
                    demo: demo(.commandTab), $settings.options.commandTab)
            }
        }
        Surface {
            VStack(spacing: 0) {
                if settings.options.commandTab && !settings.desktop.stageManager {
                    ChoiceCards(title: L10n.text("gestures.mission.quick")) {
                        quickSwitch(
                            false, "clock", L10n.text("gestures.mission.recent"),
                            L10n.text("gestures.mission.quick.recent"))
                        quickSwitch(
                            true, "rectangle.on.rectangle", L10n.text("gestures.mission.covered"),
                            L10n.text("gestures.mission.quick.covered"))
                    }
                    if settings.options.smartFocus && !settings.options.smartQuickSwitch {
                        Footnote(L10n.text("gestures.mission.quick.recommend"), symbol: "lightbulb")
                            .padding(.horizontal, 13).padding(.bottom, 12)
                    }
                    Rule()
                }
                OptionRow(
                    L10n.text("gestures.mission.smartFocus"), L10n.text("gestures.mission.smartFocus.detail"),
                    demo: demo(.focus), $settings.options.smartFocus)
            }
        }
        if settings.options.commandTab {
            GroupLabel(L10n.text("gestures.mission.marks")) {
                OptionRow(
                    L10n.text("gestures.mission.pair"), L10n.text("gestures.demo.pair"),
                    demo: demo(.pair), $settings.options.missionPairing)
                Rule()
                OptionRow(
                    L10n.text("gestures.mission.icons"), L10n.text("gestures.demo.icons"),
                    demo: demo(.icons), $settings.options.appIcons)
                Rule()
                OptionRow(
                    L10n.text("gestures.mission.highlight"), L10n.text("gestures.demo.highlight"),
                    demo: demo(.highlight), $settings.options.blueSelection)
                Rule()
                LineItem(
                    L10n.text("gestures.mission.depth"), L10n.text("gestures.mission.depth.detail"),
                    demo: demo(.depth)
                ) {
                    ValueSlider(
                        amount: $settings.options.depthStrength, range: 0...1, step: 0.05,
                        label: L10n.text("gestures.mission.depth"), unit: .percent,
                        initial: Preferences().depthStrength, draft: $draft)
                }
            }
            GroupLabel(L10n.text("gestures.mission.actions")) {
                OptionRow(
                    L10n.text("gestures.mission.cross"), L10n.text("gestures.demo.cross"),
                    titleSymbol: "xmark.circle.fill", demo: demo(.cross), $settings.options.closeControls)
                Rule()
                OptionRow(L10n.text("gestures.mission.shortcuts"), $settings.options.windowShortcuts)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) { shortcutLabels }.fixedSize()
                    VStack(alignment: .leading, spacing: 8) { shortcutLabels }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder private var shortcutLabels: some View {
        shortcutLabel("M", L10n.text("gestures.mission.minimize"))
        shortcutLabel("⌘W", L10n.text("gestures.mission.close"), demo: demo(.close))
        shortcutLabel("⌘Q", L10n.text("gestures.mission.quit"), demo: demo(.quit))
    }

    private func shortcutLabel(_ key: String, _ title: String, demo: WindowDemo? = nil) -> some View {
        HStack(spacing: 5) {
            Keycap(key)
            Text(title).font(.system(size: 12))
            if let demo { DemoButton(title: title, demo: demo) }
        }
    }

    private func fill(_ mode: Preferences.IslandMode, _ icon: String, _ title: String, _ detail: String)
        -> some View
    {
        ChoiceCard(
            title: title, detail: detail, symbol: icon, demo: demo(.fill(mode)),
            selected: settings.options.islandMode == mode
        ) {
            settings.options.islandMode = mode
        }
    }

    private func quickSwitch(_ covered: Bool, _ icon: String, _ title: String, _ detail: String) -> some View {
        // Preview both outcomes, ending on this card without changing the user's choice.
        var sample = settings.options
        sample.smartQuickSwitch = covered
        return ChoiceCard(
            title: title, detail: detail, symbol: icon, demo: WindowDemo(topic: .quick, options: sample),
            selected: settings.options.smartQuickSwitch == covered
        ) {
            settings.options.smartQuickSwitch = covered
        }
    }
}

private struct ModifierButtons: View {
    @Binding var selection: Set<DragModifier>

    private func name(_ key: DragModifier) -> String {
        switch key {
        case .control: "Control"
        case .fn: "Fn"
        case .option: "Option"
        case .command: "Command"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach([DragModifier.fn, .control, .option, .command], id: \.self) { key in
                let selected = selection.contains(key)
                Button {
                    if selected {
                        if selection.count > 1 { selection.remove(key) }
                    } else {
                        selection.insert(key)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if key != .fn {
                            Text(verbatim: key.symbol).font(.system(size: 15, weight: .medium))
                        }
                        Text(verbatim: name(key)).font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(selected ? UI.onGold : .primary)
                    .padding(.horizontal, 9)
                    .frame(minWidth: 42, minHeight: 29)
                    .ponGlass(in: Capsule(), gold: selected, interactive: true)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name(key))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.fixedSize().ponGlassGroup()
    }
}

private struct ChoiceCards<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) { content }
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)
    }
}

private struct ChoiceCard: View {
    let title: String
    let detail: String
    let symbol: String
    let demo: WindowDemo
    let selected: Bool
    let select: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: select) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).accessibilityHidden(true)
                    Text(title).font(.system(size: 12.5, weight: .semibold))
                    Spacer(minLength: 19)
                }
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(11)
            .background(selected ? UI.gold.opacity(0.12) : Color.primary.opacity(0.045), in: shape)
            .overlay(shape.strokeBorder(selected ? UI.gold : Color.clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityHint(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            DemoButton(title: title, demo: demo)
                .padding(6)
        }
    }
}
