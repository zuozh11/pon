import AppKit
import SwiftUI

enum Pane: String, Identifiable, CaseIterable {
    case home = "概览"
    case motion = "移动与缩放"
    case snap = "分屏与补位"
    case mission = "调度中心"
    case library = "布局收藏"
    case shortcuts = "快捷键"
    case ignored = "应用例外"
    case general = "通用"
    case about = "关于窗屿"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: "square.grid.2x2"
        case .motion: "cursorarrow.motionlines"
        case .snap: "rectangle.split.2x1"
        case .mission: "macwindow.on.rectangle"
        case .library: "bookmark"
        case .shortcuts: "keyboard"
        case .ignored: "minus.circle"
        case .general: "gearshape"
        case .about: "info.circle"
        }
    }
    var file: String {
        switch self {
        case .home: "home"
        case .motion: "move"
        case .snap: "snap"
        case .mission: "switch"
        case .library: "layouts"
        case .shortcuts: "shortcuts"
        case .ignored: "ignore"
        case .general: "general"
        case .about: "about"
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var pane: Pane = .home
    @Published var creating = false
    @Published var visible = false
    @Published var guide = false
}

struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var navigation: SettingsNavigation
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint = Color(nsColor: settings.options.tint.color)
        HStack(alignment: .top, spacing: 0) {
            sidebar.frame(width: 207)
            Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 0.65)
            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    Text(navigation.pane.rawValue).font(.system(size: 23.5, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        navigation.guide = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "questionmark.circle").font(.system(size: 14))
                            Text("操作指南").font(.system(size: 12.5, weight: .medium))
                        }
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("打开操作指南")
                }.padding(.horizontal, 32).padding(.top, 30).padding(.bottom, 19)
                ScrollView {
                    Group {
                        switch navigation.pane {
                        case .home: HomePage(settings: settings, navigation: navigation)
                        case .motion: MotionPage(settings: settings)
                        case .snap: SnapPage(settings: settings)
                        case .mission: MissionPage(settings: settings)
                        case .library:
                            LibraryPage(
                                settings: settings, library: settings.library, creating: $navigation.creating)
                        case .shortcuts: ShortcutsPage(settings: settings)
                        case .ignored: IgnoredPage(settings: settings)
                        case .general: GeneralPage(settings: settings)
                        case .about: AboutPage(settings: settings)
                        }
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, 2)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 830)
                    .frame(maxWidth: .infinity)
                }
                .id(navigation.pane)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(scheme == .dark ? Color(white: 0.115) : Color(red: 0.967, green: 0.97, blue: 0.98))
        }
        .background(SidebarMaterial())
        .tint(tint).accentColor(tint)
        .ignoresSafeArea()
        .sheet(isPresented: $navigation.guide) { HelpSheet() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: UI.icon).resizable().interpolation(.high).frame(width: 49, height: 49)
                VStack(alignment: .leading, spacing: 1) {
                    Text("窗屿").font(.system(size: 19, weight: .bold))
                    Text("WindowIsle").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
            }.padding(.leading, 4).padding(.bottom, 21)
            row(.home)
            sidebarTitle("窗口")
            ForEach([Pane.motion, .snap, .mission, .library]) { row($0) }
            sidebarTitle("偏好设置")
            ForEach([Pane.shortcuts, .ignored, .general, .about]) { row($0) }
            Spacer(minLength: 14)
            DividerLine().padding(.horizontal, 5)
            HStack(spacing: 7) {
                StatusDot(on: settings.running && !settings.secure && !settings.waitingForTap)
                Text(settings.status).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                Spacer(minLength: 0)
                if settings.trusted {
                    Button {
                        settings.paused.toggle()
                    } label: {
                        Image(systemName: settings.paused ? "play.fill" : "pause.fill").imageScale(.small)
                    }.buttonStyle(PlainIcon(active: settings.paused))
                        .help(settings.paused ? "恢复运行" : "暂停窗屿")
                        .accessibilityLabel(settings.paused ? "恢复运行" : "暂停窗屿")
                } else {
                    Button("授权") { settings.requestAccess?() }.buttonStyle(.link).controlSize(.small)
                }
            }.frame(minHeight: 41).padding(.horizontal, 9).padding(.top, 9)
        }
        .padding(.horizontal, 13)
        .padding(.top, 48).padding(.bottom, 13)
        .frame(maxHeight: .infinity)
    }

    private func sidebarTitle(_ label: String) -> some View {
        Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.leading, 12).padding(.top, 22).padding(.bottom, 6)
    }

    private func row(_ pane: Pane) -> some View {
        PaneButton(pane: pane, current: $navigation.pane)
    }
}

private struct PaneButton: View {
    let pane: Pane
    @Binding var current: Pane
    @State private var hovering = false
    var body: some View {
        let selected = current == pane
        Button {
            current = pane
        } label: {
            HStack(spacing: 11) {
                Image(systemName: pane.icon).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.72))
                    .frame(width: 20)
                Text(pane.rawValue).font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                Spacer()
            }
            .padding(.horizontal, 12).frame(height: 35)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color.accentColor : Color.primary.opacity(hovering ? 0.065 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .padding(.vertical, 1)
    }
}

private struct HomePage: View {
    @ObservedObject var settings: Settings
    @ObservedObject var navigation: SettingsNavigation
    var body: some View {
        VStack(alignment: .leading, spacing: 21) {
            if !settings.trusted || settings.paused || settings.waitingForTap || settings.takeoverError != nil {
                Surface {
                    LineItem(
                        settings.status,
                        settings.takeoverError ?? (settings.paused ? "所有手势与快捷键已交还给系统。" : "允许后，窗屿才能控制其他应用的窗口。"),
                        symbol: "hand.raised", color: .orange
                    ) {
                        Button(
                            settings.takeoverError != nil && settings.trusted
                                ? "查看设置" : settings.paused ? "恢复运行" : "检查权限"
                        ) {
                            if settings.paused {
                                settings.paused = false
                            } else if !settings.trusted {
                                settings.requestAccess?()
                            } else {
                                navigation.pane = .general
                            }
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }
            GestureStudio(animate: settings.options.animate, active: navigation.visible)
            GroupLabel("常用功能") {
                jump(.motion, "按住 ⌃ 从中央移动，从边角缩放", .blue, $settings.options.controlDrag)
                Rule()
                jump(.snap, "拖到顶部中央，选布局再补齐窗口", .teal, $settings.options.island, title: "分屏岛")
                Rule()
                jump(.mission, "轻按 ⌘Tab 切换，按住选窗", .indigo, $settings.options.commandTab, title: "⌘Tab 窗口切换")
            }
        }
    }

    private func jump(
        _ pane: Pane, _ detail: String, _ color: Color, _ value: Binding<Bool>,
        title: String? = nil
    ) -> some View {
        HStack(spacing: 14) {
            Button {
                navigation.pane = pane
            } label: {
                HStack(spacing: 13) {
                    Image(systemName: pane.icon)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white).frame(width: 32, height: 32)
                        .background(color.gradient, in: RoundedRectangle(cornerRadius: 8.3, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title ?? pane.rawValue).font(.system(size: 13.5, weight: .medium))
                        Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("打开\(pane.rawValue)")
            Toggle(pane.rawValue, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel(title ?? pane.rawValue)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

private struct AboutPage: View {
    @ObservedObject var settings: Settings
    var body: some View {
        VStack(spacing: 21) {
            VStack(spacing: 8) {
                Image(nsImage: UI.icon).resizable().interpolation(.high).frame(width: 120, height: 120)
                Text("窗屿  WindowIsle").font(.system(size: 23, weight: .bold))
                Text("版本 \(UI.version)  ·  Apple silicon").foregroundStyle(.secondary).font(.system(size: 12))
            }.padding(.vertical, 13).frame(maxWidth: .infinity)
            GroupLabel("在这台 Mac 上") {
                LineItem(
                    "三个工具，一套手势", "融合 EdgeIsland、MissionTab 与 cursor-resize-window。",
                    symbol: "macwindow.on.rectangle"
                ) {
                    Button("许可信息") {
                        let urls = ["MissionTab-LICENSE", "CursorResize-LICENSE"].compactMap {
                            Bundle.main.url(forResource: $0, withExtension: "txt")
                        }
                        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                    }
                }
                Rule()
                LineItem("本地处理", "不联网，不记录键入的文字。窗口预览只在内存中使用。", symbol: "lock.shield") {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Rule()
                LineItem("诊断信息", "只包含版本、屏幕数量、授权和功能状态。", symbol: "stethoscope") {
                    DiagnosticsButton(settings: settings)
                }
            }
            Footnote("原生调度中心和部分光标效果依赖 macOS 内部接口。系统大版本更新后，可能需要重新适配。")
        }
    }
}

private struct DiagnosticsButton: View {
    @ObservedObject var settings: Settings
    @State private var copied = false
    var body: some View {
        Button(copied ? "已复制" : "复制诊断") {
            let text = [
                "WindowIsle \(UI.version)",
                ProcessInfo.processInfo.operatingSystemVersionString,
                "屏幕数量 \(NSScreen.screens.count)",
                "辅助功能 \(settings.trusted)   缩略图 \(settings.capture)",
                "键盘 \(settings.keysReady)   鼠标 \(settings.mouseReady)   安全输入 \(settings.secure)",
                "窗口编号 \(SystemWindow.supportsNumbers)   原生调度中心 \(SystemWindow.supportsDock)",
                "状态 \(settings.status)",
            ].joined(separator: "\n")
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(text, forType: .string)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
        }
    }
}

private struct HelpSheet: View {
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("操作指南").font(.system(size: 22, weight: .bold))
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                VStack(spacing: 18) {
                    GroupLabel("拖动窗口") {
                        row("⌃ + 拖动", "中央移动，四边单向缩放，四角同时调整宽高。")
                        Rule()
                        row("⌃ 拖动中 · 空格", "在手边打开分屏岛。拖到下方的收藏可恢复整组位置，再按空格收起。")
                        Rule()
                        row("⌃ 拖到边缘 · Tab", "预览同屏搭档，⇧Tab 反向选择，松开鼠标并排。")
                        Rule()
                        row("⌥ / Esc", "⌃ 拖动中按住 ⌥ 略过吸附，按 Esc 取消。")
                    }
                    GroupLabel("吸附与补位") {
                        row("两侧与四角", "左右半屏、角落四分屏，侧边靠上或靠下可上下分屏。")
                        Rule()
                        row("顶部与底部", "顶部铺满，中央是分屏岛。底边三等分，从外侧滑到中间选三分之二。")
                        Rule()
                        row("Tab · ↑ ↓ · ↩", "在分屏岛的候选区，用 Tab 选窗，上下键换格，回车放入。")
                        Rule()
                        row("双向箭头", "把一扇分屏窗口拖到另一格，松手交换。拖中缝调整比例。")
                    }
                    GroupLabel("调度中心") {
                        row("⌘ Tab", "短按回到上一扇窗，长按后用 Tab、⇧Tab 或鼠标挑选。")
                        Rule()
                        row("← ↑ ↓ →", "按住 ⌘ 选好窗口后，再按方向键决定它的位置。重复一次取消并排。")
                        Rule()
                        row("⌘ W / ⌘ Q", "调度中心内关闭悬停窗口或请求退出它所属的应用。")
                    }
                    Footnote("从菜单栏可以撤销整组布局。用「临时独享」铺满一扇窗口，再执行一次恢复之前的比例。")
                }.padding(.vertical, 3).padding(.horizontal, 2)
            }
        }.padding(24).frame(width: 595, height: 592)
    }

    private func row(_ keys: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Keycap(keys).frame(width: 128, alignment: .leading)
            Text(text).font(.system(size: 12.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(.horizontal, 14).padding(.vertical, 9)
    }
}
