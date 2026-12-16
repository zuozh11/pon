import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct GeneralPage: View {
    @ObservedObject var settings: Settings
    @State private var resets = false
    var body: some View {
        VStack(spacing: 22) {
            if let error = settings.takeoverError {
                Surface {
                    LineItem("等待接管", error, symbol: "hand.raised.fill", color: .orange) {
                        Button(settings.trusted ? "临时接管" : "检查权限…") {
                            if settings.trusted { settings.retryTakeover?() } else { settings.requestAccess?() }
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }
            GroupLabel("启动与外观") {
                LineItem("登录时启动", "登录 Mac 后在菜单栏运行窗屿。") {
                    Toggle("登录时启动", isOn: .init(get: { settings.login }, set: settings.setLogin))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                if settings.loginPending || settings.loginError != nil {
                    Rule()
                    LineItem(settings.loginError ?? "需要在系统设置中允许登录项") {
                        Button("打开登录项") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if settings.manageLegacy || settings.willHandBack || LegacySession.available {
                    Rule()
                    OptionRow(
                        "启动时临时接管旧工具",
                        settings.willHandBack
                            ? "退出时恢复 " + settings.legacySummary + "。更改将在下次启动时生效。"
                            : "下次启动时暂停正在运行的三个旧工具，退出时恢复。保留原有登录配置。",
                        $settings.manageLegacy)
                }
                Rule()
                LineItem("外观") {
                    Picker("外观", selection: $settings.options.appearance) {
                        ForEach(Appearance.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 226)
                }
                Rule()
                LineItem("强调色", "用于分屏预览、九宫格和调度中心高亮。") {
                    HStack(spacing: 9) {
                        ForEach(Tint.allCases, id: \.self) { tint in
                            let picked = settings.options.tint == tint
                            Button {
                                settings.options.tint = tint
                            } label: {
                                Circle().fill(Color(nsColor: tint.color).gradient)
                                    .overlay {
                                        if tint == .system {
                                            Circle().fill(
                                                AngularGradient(
                                                    colors: [
                                                        .pink, .purple, .blue, .cyan, .green, .yellow, .orange,
                                                        .pink,
                                                    ],
                                                    center: .center))
                                        }
                                    }
                                    .overlay {
                                        if picked {
                                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(.white)
                                        }
                                    }.frame(width: 21, height: 21).padding(2.5)
                                    .overlay {
                                        Circle().strokeBorder(
                                            picked ? Color(nsColor: tint.color) : Color.clear, lineWidth: 1.5)
                                    }
                            }
                            .buttonStyle(.plain).help(tint.rawValue).accessibilityLabel(tint.rawValue)
                            .accessibilityAddTraits(picked ? .isSelected : [])
                        }
                    }
                }
                Rule()
                OptionRow(
                    "界面动效",
                    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                        ? "系统已开启「减少动态效果」，当前只显示静态反馈。" : "关闭后，分屏与高亮直接显示在目标位置。",
                    $settings.options.animate)
            }
            GroupLabel("系统权限") {
                LineItem("辅助功能", "用于移动、缩放和切换窗口。", symbol: "accessibility") {
                    if settings.trusted { permissionOK } else { Button("去授权…") { settings.requestAccess?() } }
                }
                Rule()
                LineItem("屏幕录制", "可选。允许后可显示候选窗口的单张预览。", symbol: "rectangle.on.rectangle") {
                    if settings.capture { permissionOK } else { Button("允许缩略图…") { settings.requestCapture?() } }
                }
                if settings.waitingForTap {
                    Rule()
                    LineItem("输入监听", "未能建立鼠标或键盘监听。", symbol: "keyboard") {
                        Button("检查权限…") { Settings.privacyPanel("ListenEvent") }
                    }
                }
            }
            GroupLabel("本机状态") {
                LineItem("窗口管理", settings.recentAction ?? "当前连接 \(NSScreen.screens.count) 块屏幕") {
                    StatusDot(on: settings.running && !settings.waitingForTap && !settings.secure)
                    Text(settings.status).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Rule()
                LineItem("恢复默认设置", "保留已收藏布局、应用例外和自定快捷键。") {
                    Button("恢复默认…") { resets = true }
                }
            }
            Footnote("如出现重复吸附，请检查「系统设置 → 桌面与程序坞」中的平铺选项，或暂停其他窗口管理工具的同类功能。")
        }
        .onAppear { settings.syncLogin() }
        .alert("恢复默认设置？", isPresented: $resets) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive) {
                var defaults = Preferences()
                defaults.ignored = settings.options.ignored
                defaults.hotkeys = settings.options.hotkeys
                settings.options = defaults
            }
        } message: {
            Text("这会重置手势、界面和调度中心选项，保留布局收藏、应用例外、快捷键和登录状态。")
        }
    }

    private var permissionOK: some View {
        Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(Color.green)
            .font(.system(size: 12.5, weight: .medium))
    }
}

extension Settings {
    static func privacyPanel(_ target: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + target)
        else { return }
        NSWorkspace.shared.open(url)
    }
}

struct IgnoredPage: View {
    @ObservedObject var settings: Settings
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("这些应用沿用自己的拖动和快捷键，也不会出现在补位候选中。")
                    .foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 18)
                Button {
                    chooseApp()
                } label: {
                    Label("添加应用…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
            if settings.options.ignored.isEmpty {
                Surface {
                    VStack(spacing: 10) {
                        Image(systemName: "macwindow.badge.plus").font(.system(size: 34, weight: .light))
                            .foregroundStyle(Color.accentColor).padding(.bottom, 4)
                        Text("目前没有例外").font(.system(size: 16, weight: .semibold))
                        Text("如果某个应用有自己的窗口手势，可以单独排除它。")
                            .foregroundStyle(.secondary)
                        Button("选择应用…") { chooseApp() }.padding(.top, 6)
                    }
                    .frame(maxWidth: .infinity, minHeight: 235)
                }
            } else {
                Surface {
                    VStack(spacing: 0) {
                        ForEach(settings.options.ignored, id: \.self) { id in
                            if id != settings.options.ignored.first { Rule() }
                            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                            HStack(spacing: 12) {
                                if let url {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                        .resizable().frame(width: 34, height: 34)
                                } else {
                                    Image(systemName: "app.dashed").frame(width: 34)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(url?.deletingPathExtension().lastPathComponent ?? id).fontWeight(.medium)
                                    Text(id).foregroundStyle(.secondary).font(.caption)
                                }
                                Spacer()
                                Button {
                                    settings.options.ignored.removeAll { $0 == id }
                                } label: {
                                    Image(systemName: "minus")
                                }.buttonStyle(PlainIcon()).help("移出例外").accessibilityLabel("移出例外 \(id)")
                            }.padding(.horizontal, 15).padding(.vertical, 12)
                        }
                    }
                }
            }
            if let error { Footnote(error, symbol: "exclamationmark.triangle") }
            Footnote("系统调度中心仍会显示这些窗口，窗屿不会为它们执行关闭或退出动作。")
        }
    }
    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "添加"
        guard panel.runModal() == .OK else { return }
        error = nil
        var ids = settings.options.ignored
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier else {
                error = "请选取其他具有应用标识的 Mac 应用。"
                continue
            }
            if !ids.contains(id) { ids.append(id) }
        }
        settings.options.ignored = ids
    }
}

struct ShortcutsPage: View {
    @ObservedObject var settings: Settings
    @State private var notification: String?
    @State private var invalidAction: Action?
    @State private var monitor: Any?
    @State private var confirmClear = false
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                Text("点按「录制」后按下组合键。按 Esc 取消，按删除键清除。")
                    .foregroundStyle(.secondary).lineSpacing(2)
                Spacer()
                Button("全部清除…") { confirmClear = true }
                    .disabled(settings.options.hotkeys.isEmpty)
            }
            group("窗口操作", Action.tools)
            group("半屏", Action.halves)
            group("四角", Action.corners)
            group("三等分", Action.thirds)
            Footnote("建议为常用动作设置包含两个修饰键的组合。窗屿保留系统常用快捷键，未配置的动作仍可从菜单栏执行。")
        }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            if settings.recording != nil { stopRecording() }
        }
        .alert("清除所有自定快捷键？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                stopRecording()
                settings.options.hotkeys = [:]
            }
        }
    }
    private func group(_ title: String, _ actions: [Action]) -> some View {
        GroupLabel(title) {
            ForEach(actions) { action in
                if action != actions.first { Rule() }
                HStack(spacing: 11) {
                    Image(systemName: action.icon).font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.accentColor).frame(width: 22)
                    Text(action.title)
                    if action == .solo { Text("再按一次回到原比例").foregroundStyle(.secondary).font(.caption) }
                    Spacer()
                    let saved = settings.options.hotkeys[action.rawValue]
                    let active = settings.recording == action
                    if saved != nil && !active {
                        Button {
                            settings.options.hotkeys[action.rawValue] = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).help("清除快捷键").accessibilityLabel("清除\(action.title)快捷键")
                    }
                    Button {
                        if active { stopRecording() } else { startRecording(action) }
                    } label: {
                        Text(active ? "请按组合键" : saved?.title ?? "录制").font(.system(size: 12.5, weight: .medium))
                            .frame(minWidth: 92, minHeight: 25)
                            .foregroundStyle(
                                active ? Color.white : (saved == nil ? Color.secondary : Color.primary)
                            )
                            .background(active ? Color.accentColor : Color.primary.opacity(0.055), in: Capsule())
                    }.buttonStyle(.plain).accessibilityLabel("录制\(action.title)快捷键")
                }.padding(.horizontal, 16).padding(.vertical, 8)
                if invalidAction == action, let notification {
                    Label(notification, systemImage: "exclamationmark.circle")
                        .font(.system(size: 12)).foregroundStyle(Color.orange)
                        .padding(.horizontal, 17).padding(.bottom, 10)
                }
            }
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        settings.recording = nil
    }

    private func startRecording(_ action: Action) {
        stopRecording()
        notification = nil
        invalidAction = action
        settings.recording = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard settings.recording == action else { return event }
            guard !event.isARepeat else { return nil }
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            if event.keyCode == 51 || event.keyCode == 117 {
                settings.options.hotkeys[action.rawValue] = nil
                stopRecording()
                return nil
            }
            let shortcut = Shortcut(code: event.keyCode, flags: event.cgEvent?.flags ?? [])
            if !shortcut.isAllowed {
                notification = "请选择带 ⌃、⌥ 或 ⌘ 的其他组合，避开系统常用快捷键。"
            } else if let duplicate = settings.options.hotkeys.first(where: {
                $0.value == shortcut && $0.key != action.rawValue
            }),
                let owner = Action(rawValue: duplicate.key)
            {
                notification = "这个组合已用于「\(owner.title)」。请换一组，或先清除原来的快捷键。"
            } else {
                settings.options.hotkeys[action.rawValue] = shortcut
                notification = nil
            }
            stopRecording()
            return nil
        }
    }
}
