import AppKit
import SwiftUI

struct LibraryPage: View {
    @ObservedObject var settings: Settings
    @ObservedObject var library: LayoutLibrary
    @Binding var creating: Bool
    @State private var display: CGDirectDisplayID = 0
    @State private var editing: SavedLayout?
    @State private var label = ""
    @State private var removing: SavedLayout?
    @State private var confirmRemoval = false
    @Environment(\.colorScheme) private var scheme

    private var screen: NSScreen? {
        NSScreen.screens.first(where: { $0.displayID == display }) ?? NSScreen.at(MainLoop.pointer) ?? NSScreen.main
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Picker("目标屏幕", selection: $display) {
                    ForEach(NSScreen.screens, id: \.displayID) { s in
                        Text(s.localizedName).tag(s.displayID)
                    }
                }.frame(maxWidth: 302)
                Spacer()
                Button {
                    creating = true
                } label: {
                    Label("收藏当前布局", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent).disabled(!settings.running)
            }
            if library.layouts.isEmpty {
                Surface {
                    VStack(spacing: 14) {
                        ZStack {
                            IsleLandscape(night: scheme == .dark)
                            HStack(spacing: 4) {
                                panel("doc.text", .orange)
                                VStack(spacing: 4) {
                                    panel("photo", .blue)
                                    panel("terminal", .teal)
                                }
                            }.padding(16)
                        }.frame(width: 220, height: 134)
                            .clipShape(RoundedRectangle(cornerRadius: 11))
                            .shadow(color: .black.opacity(0.12), radius: 5, y: 3)
                        Text("把常用的窗口组合存下来").font(.system(size: 17, weight: .semibold)).padding(.top, 5)
                        Text("先将窗口摆好，再选择想要记住的几扇。\n以后从菜单栏点一下，就能恢复它们的位置和比例。")
                            .lineSpacing(4).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        Button("选择窗口…") { creating = true }.disabled(!settings.running).padding(.top, 4)
                    }.frame(maxWidth: .infinity).padding(.vertical, 36)
                }
            } else {
                ForEach(library.layouts) { layout in
                    Surface {
                        HStack(spacing: 17) {
                            MiniLayout(frames: layout.slots.map(\.unit), active: 0)
                                .frame(width: 92, height: 57).padding(6)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 6) {
                                Text(layout.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                Text(layout.slots.map(\.name).joined(separator: " · ")).lineLimit(2)
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("应用") {
                                if let screen { library.recall?(layout, screen.displayID) }
                            }.disabled(!settings.running)
                            Menu {
                                Button("重命名…") {
                                    label = layout.name
                                    editing = layout
                                }
                                Button("删除…", role: .destructive) {
                                    removing = layout
                                    confirmRemoval = true
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(
                                "更多操作")
                        }.padding(15)
                    }
                }
            }
            Surface {
                OptionRow("在随手岛显示收藏", "按住 ⌃ 从中央起拖，按空格。拖到收藏名称上预览，松手一起摆好。", $settings.options.favoriteShelf)
                    .disabled(
                        !settings.options.quickIsland || !settings.options.controlDrag
                            || !settings.options.controlSnap || !settings.options.island)
            }
            if let message = library.message { Footnote(message, symbol: "rectangle.3.group") }
            Footnote("只保存在本机。随手岛最多显示三个包含拖动窗口、且当前屏幕能凑齐的收藏。不会自动启动应用。一个应用有多扇窗口时，优先使用原窗口，其次按最近使用顺序匹配。")
            if !settings.running { Footnote("恢复运行并允许辅助功能后，即可使用布局收藏。") }
        }
        .onAppear { display = screen?.displayID ?? 0 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) {
            _ in
            display = screen?.displayID ?? 0
        }
        .sheet(isPresented: $creating) {
            if let screen {
                SaveLayoutSheet(
                    settings: settings, library: library, display: screen.displayID, area: flip(screen.visibleFrame)
                )
            }
        }
        .sheet(item: $editing) { layout in
            VStack(alignment: .leading, spacing: 16) {
                Text("重命名布局").font(.title2.bold())
                TextField("布局名称", text: $label).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { editing = nil }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        library.rename(layout, name: label)
                        editing = nil
                    }
                    .keyboardShortcut(.defaultAction).disabled(
                        label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.frame(width: 320).padding(24)
        }
        .alert("删除「\(removing?.name ?? "")」？", isPresented: $confirmRemoval) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { if let removing { library.remove(removing.id) } }
        } message: {
            Text("只删除这份布局收藏，当前窗口保持原位。")
        }
    }

    private func panel(_ image: String, _ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.9))
            .overlay { Image(systemName: image).font(.system(size: 17, weight: .semibold)).foregroundStyle(color) }
    }
}

private struct SaveLayoutSheet: View {
    @ObservedObject var settings: Settings
    @ObservedObject var library: LayoutLibrary
    let display: CGDirectDisplayID
    let area: CGRect
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var choices: [SavedLayout.Candidate] = []
    @State private var selected: Set<WindowTarget> = []
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("收藏当前布局").font(.title2.weight(.semibold))
            TextField("布局名称，例如「双窗阅读」", text: $name).textFieldStyle(.roundedBorder)
            if loading {
                ProgressView("正在读取当前屏幕…").frame(maxWidth: .infinity, minHeight: 120)
            } else if choices.isEmpty {
                Text("当前屏幕没有可调整的窗口。").foregroundStyle(.secondary).frame(minHeight: 70)
            } else {
                HStack {
                    Text("选择要保存位置的窗口").font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button(selected.count == choices.count ? "全不选" : "全选") {
                        selected = selected.count == choices.count ? [] : Set(choices.map(\.id))
                    }.buttonStyle(.link)
                }
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(choices) { item in
                            Toggle(
                                isOn: Binding(
                                    get: { selected.contains(item.id) },
                                    set: { enabled in
                                        if enabled { selected.insert(item.id) } else { selected.remove(item.id) }
                                    })
                            ) {
                                HStack(spacing: 9) {
                                    if let icon = item.id.owner?.icon {
                                        Image(nsImage: icon).resizable().frame(width: 27, height: 27)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).fontWeight(.medium)
                                        if !item.title.isEmpty {
                                            Text(item.title).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Text("\(Int(item.rect.width)) × \(Int(item.rect.height))").monospacedDigit()
                                        .font(.caption).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.toggleStyle(.checkbox).padding(.vertical, 5)
                        }
                    }
                }.frame(height: min(292, CGFloat(choices.count) * 54))
            }
            Text("窗口标题只用于此处辨认。收藏中不保存标题和画面。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存 \(selected.count) 扇窗口") {
                    library.save(
                        name: name, choices: choices.filter { selected.contains($0.id) }, area: area,
                        spacing: settings.options.spacing)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(
                    selected.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: 447).padding(24)
        .task {
            let options = settings.options
            choices = await Task.detached {
                LayoutLibrary.candidates(on: display, options: options, titles: true)
            }.value
            for item in choices where item.rect.isSplitSlot(in: area, gap: options.spacing) {
                if !choices.filter({ selected.contains($0.id) }).contains(where: { $0.rect.intersects(item.rect) })
                {
                    selected.insert(item.id)
                }
            }
            loading = false
        }
    }
}
