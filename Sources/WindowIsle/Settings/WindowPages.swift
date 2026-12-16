import SwiftUI

struct MotionPage: View {
    @ObservedObject var settings: Settings
    var body: some View {
        VStack(spacing: 22) {
            ZoneDemo(fraction: settings.options.centerFraction)
            GroupLabel("按住 Control 拖动") {
                OptionRow("移动与缩放", "只按 ⌃ 再拖动。原地点击仍交给应用。", $settings.options.controlDrag)
                Rule()
                OptionRow("显示九宫格", "起拖时锁定区域，途中越过格线不会改变操作。", $settings.options.grid)
                    .disabled(!settings.options.controlDrag)
                Rule()
                LineItem("中央移动区", "按窗口宽度和高度的相同比例计算") {
                    ValueSlider(
                        amount: $settings.options.centerFraction, range: 0.15...0.50, step: 0.05,
                        label: "中央移动区", display: "\(Int((settings.options.centerFraction * 100).rounded()))%")
                }.disabled(!settings.options.controlDrag)
            }
            GroupLabel("和分屏配合") {
                OptionRow("中央拖动时允许分屏", "途中按住 ⌥ 可临时跳过吸附，按 Esc 还原。", $settings.options.controlSnap)
                Rule()
                OptionRow("空格呼出随手岛", "按一下空格，把布局带到指针旁。", $settings.options.quickIsland)
                    .disabled(!settings.options.controlSnap || !settings.options.island)
                Rule()
                OptionRow("拖到边缘后按 Tab 找搭档", "预览同屏最近窗口，按 ⇧Tab 反向挑选。", $settings.options.partnerTab)
                    .disabled(!settings.options.controlSnap || !settings.options.edge)
                Rule()
                OptionRow("缩放接缝时联动相邻窗口", "只影响靠近接缝的一边，四个角仍独立缩放。", $settings.options.linkedControlResize)
            }.disabled(!settings.options.controlDrag)
            Footnote("窗口处于原生全屏、正在显示对话框，或应用不支持调整时，窗屿会把手势交还给原应用。")
        }
    }
}

private struct ZoneDemo: View {
    let fraction: CGFloat
    @State private var hover = ResizeTarget.move
    @Environment(\.colorScheme) var scheme
    private var description: (String, String) {
        let x = hover.column.rawValue
        let y = hover.row.rawValue
        if x == 0 && y == 0 { return ("中央移动", "按住 ⌃ 拖动，不用先找到标题栏。") }
        let edge = (x < 0 ? "左" : (x > 0 ? "右" : "")) + (y < 0 ? "上" : (y > 0 ? "下" : ""))
        return (edge + (x * y == 0 ? "边缩放" : "角缩放"), x * y == 0 ? "只改变这条边，对边保持原位。" : "同时调整宽高，对角保持原位。")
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
                            .accessibilityLabel(t == .move ? "中央移动" : "缩放区域 \(i + 1)")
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
                    Text("移到九宫格上试试").font(.system(size: 12)).foregroundStyle(.secondary)
                    Label(description.0, systemImage: arrow(hover)).foregroundStyle(Color.accentColor)
                        .font(.system(size: 17, weight: .semibold))
                    Text(description.1).font(.system(size: 13)).lineSpacing(3)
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
            GroupLabel("分屏入口") {
                OptionRow("屏幕边缘吸附", "两侧半屏，四角四分屏，顶部铺满。", $settings.options.edge)
                Rule()
                LineItem("边缘触发范围", "底边支持三等分，从两侧滑到中间可选三分之二。") {
                    Picker("边缘范围", selection: $settings.options.sensitivity) {
                        ForEach(EdgeWidth.allCases, id: \.self) { width in Text(width.title).tag(width) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 165)
                }.disabled(!settings.options.edge)
                Rule()
                OptionRow("顶部中央的分屏岛", "拖入顶部短条，选中布局里的任一格。", $settings.options.island)
                Rule()
                LineItem("分屏间距", "同时调整新布局的外边距和窗口间隔。") {
                    ValueSlider(
                        amount: $settings.options.gap, range: 4...24, step: 2,
                        label: "分屏间距", display: "\(Int(settings.options.gap)) 点")
                }
            }
            GroupLabel("补位与调整") {
                OptionRow("从岛选好布局后显示候选窗口", "边缘吸附默认只移动当前窗口。", $settings.options.companions)
                    .disabled(!settings.options.island)
                Rule()
                OptionRow("只剩一个位置和一扇窗口时自动补齐", $settings.options.autoFill)
                    .disabled(!settings.options.island || !settings.options.companions)
                Rule()
                OptionRow(
                    "显示候选窗口缩略图", settings.capture ? "只在选窗时临时读取，不写入磁盘。" : "尚无屏幕录制权限，当前显示应用图标。",
                    $settings.options.thumbnails)
                Rule()
                OptionRow("用分隔条联动调整", "拖动接缝中的白条，整行或整列一起调整。", $settings.options.divider)
                Rule()
                OptionRow("在分屏窗口之间拖动换位", "看到双向箭头后松手，保留各格原有尺寸。", $settings.options.swap)
                Rule()
                OptionRow("拖离分屏时恢复原大小", $settings.options.restoreOnDrag)
            }
            Footnote("拖动标题栏时按住 ⌃ 可以取消分屏。用 ⌃ 从窗口中央开始拖动时，改按 ⌥ 暂时绕过吸附。")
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
    private var title: String { ["左右均分", "一宽一窄", "左一右二", "四宫格"][group] }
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
                            Text("滑过任一格预览").font(.system(size: 12)).foregroundStyle(.secondary)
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
                                    .accessibilityLabel("分屏岛第 \(i + 1) 格")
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
                            block("出发", rect: a, selected: false)
                            block("选中", rect: b, selected: true)
                        }.padding(12)
                    }.frame(width: 229, height: 133).clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 10) {
                        Text(direction == nil ? "松开 ⌘，只切换窗口" : "松开 ⌘，两窗并排").font(
                            .system(size: 15.5, weight: .semibold))
                        Text("在调度中心按方向键，决定选中窗口放在哪一边。再按同一键取消并排。")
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
                                }.buttonStyle(.plain).help("预览方向 \(d.arrow)")
                            }
                        }
                    }.padding(.trailing, 6)
                    Spacer(minLength: 0)
                }.padding(12)
            }
            GroupLabel("切换窗口") {
                OptionRow("接管 ⌘Tab", "短按回到最近的另一扇窗口，长按打开原生调度中心。", $settings.options.commandTab)
                Rule()
                LineItem("长按时间", settings.options.holdDelay == 0 ? "按下后立刻进入调度中心" : "可以先松开 Tab，继续按住 ⌘。") {
                    ValueSlider(
                        amount: $settings.options.holdDelay, range: 0...0.6, step: 0.01, label: "长按时间",
                        display: "\(Int((settings.options.holdDelay * 1000).rounded())) ms")
                }.disabled(!settings.options.commandTab)
                Rule()
                OptionRow("用方向键并排", "按住 ⌘ 时，把选中窗口和出发窗口放在同一块屏幕。", $settings.options.arrowPair)
                    .disabled(!settings.options.commandTab)
            }
            GroupLabel("显示与操作") {
                OptionRow("暖光标记出发窗口", $settings.options.originGlow).disabled(!settings.options.commandTab)
                Rule()
                OptionRow("高亮选中窗口", $settings.options.blueSelection).disabled(!settings.options.commandTab)
                Rule()
                OptionRow("显示应用图标", "系统已按应用分组时，沿用系统图标。", $settings.options.appIcons)
                Rule()
                OptionRow("悬停后用 × 或 ⌘W 关闭窗口", "只关闭鼠标实际指向的那扇窗口。", $settings.options.closeControls)
                Rule()
                OptionRow("用 ⌘Q 退出指向的应用", "会影响该应用的所有窗口，应用可提示保存。", $settings.options.quitShortcut)
            }
            DisclosureGroup("更多切换设置", isExpanded: $more) {
                Surface {
                    VStack(spacing: 0) {
                        LineItem("反向选择键", "按住 ⌘ 时，⇧Tab 也可反向选择。") {
                            Picker("反向选择键", selection: $settings.options.reverseKeyCode) {
                                Text("反引号  ｀").tag(UInt16(50))
                                Text("逗号  ,").tag(UInt16(43))
                                Text("句号  .").tag(UInt16(47))
                            }.labelsHidden().frame(width: 144)
                        }
                        Rule()
                        LineItem("悬停刷新延迟") {
                            ValueSlider(
                                amount: $settings.options.hoverDelay, range: 0...0.6, step: 0.05,
                                label: "悬停刷新延迟", display: String(format: "%.2f 秒", settings.options.hoverDelay))
                        }
                        Rule()
                        LineItem("打开超时") {
                            ValueSlider(
                                amount: $settings.options.openTimeout, range: 0.5...5, step: 0.25,
                                label: "打开超时", display: String(format: "%.2f 秒", settings.options.openTimeout))
                        }
                        Rule()
                        LineItem("关闭超时") {
                            ValueSlider(
                                amount: $settings.options.closeTimeout, range: 0.5...5, step: 0.25,
                                label: "关闭超时", display: String(format: "%.2f 秒", settings.options.closeTimeout))
                        }
                    }
                }.padding(.top, 10)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Footnote("按 Tab 逐列前进，按 ⇧Tab 后退。移动鼠标可以随时接管，按 Esc 回到出发窗口。")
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
