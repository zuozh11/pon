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

    private var screen: NSScreen? {
        NSScreen.screens.first(where: { $0.displayID == display }) ?? NSScreen.at(MainLoop.pointer) ?? NSScreen.main
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(L10n.text("settings.library.empty")).font(.headline)
                    FeatureDemoButton(kind: .layout, options: settings.options)
                }
                if library.layouts.isEmpty {
                    Text(L10n.text("settings.library.empty.detail"))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Surface {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Picker(L10n.text("settings.library.display"), selection: $display) {
                            ForEach(NSScreen.screens, id: \.displayID) { s in
                                Text(s.localizedName).tag(s.displayID)
                            }
                        }.frame(maxWidth: 302, alignment: .leading)
                        Spacer()
                        Button {
                            creating = true
                        } label: {
                            Label(
                                library.layouts.isEmpty
                                    ? L10n.text("settings.library.choose") : L10n.text("settings.library.create"),
                                systemImage: "plus")
                        }.buttonStyle(.borderedProminent).fixedSize().disabled(!settings.running)
                    }.padding(15)
                    ForEach(library.layouts) { layout in
                        Rule()
                        HStack(spacing: 17) {
                            MiniLayout(frames: layout.slots.map(\.unit), active: 0)
                                .frame(width: 92, height: 57).padding(6)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 6) {
                                Text(layout.name).font(.headline).fixedSize(horizontal: false, vertical: true).help(
                                    layout.name)
                                Text(layout.slots.map(\.name).joined(separator: " · ")).lineLimit(2)
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(L10n.text("settings.library.apply")) {
                                if let screen { library.recall?(layout, screen.displayID) }
                            }.fixedSize().disabled(!settings.running)
                            Menu {
                                Button(L10n.text("settings.library.rename")) {
                                    label = layout.name
                                    editing = layout
                                }
                                Button(L10n.text("settings.library.remove"), role: .destructive) {
                                    removing = layout
                                    confirmRemoval = true
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(
                                L10n.text("settings.library.more"))
                        }.padding(15)
                    }
                }
            }
            if !settings.running { Footnote(L10n.text("settings.library.access")) }
            if let message = library.message { Footnote(message, symbol: "rectangle.3.group") }
            Surface {
                LineItem(
                    L10n.text("settings.library.shelf"),
                    settings.options.quickIsland
                        ? L10n.text("settings.library.shelf.detail") : L10n.text("settings.library.shelf.off")
                ) {
                    FeatureDemoButton(kind: .shake, options: settings.options)
                    Toggle(L10n.text("settings.library.shelf"), isOn: $settings.options.favoriteShelf)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(settings.options.tint.fill)
                        .disabled(!settings.options.quickIsland)
                }
            }
            DisclosureGroup(L10n.text("settings.library.matching")) {
                Footnote(L10n.text("settings.library.storage"))
            }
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
                Text(L10n.text("settings.library.rename.title")).font(.title2.bold())
                TextField(L10n.text("settings.library.name"), text: $label).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button(L10n.text("settings.cancel")) { editing = nil }.keyboardShortcut(.cancelAction)
                    Button(L10n.text("settings.library.save")) {
                        library.rename(layout, name: label)
                        editing = nil
                    }
                    .keyboardShortcut(.defaultAction).disabled(
                        label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.frame(width: 320).padding(24)
        }
        .alert(L10n.text("settings.library.remove.confirm", removing?.name ?? ""), isPresented: $confirmRemoval) {
            Button(L10n.text("settings.cancel"), role: .cancel) {}
            Button(L10n.text("settings.library.delete"), role: .destructive) {
                if let removing { library.remove(removing.id) }
            }
        } message: {
            Text(L10n.text("settings.library.remove.detail"))
        }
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
            Text(L10n.text("settings.library.create")).font(.title2.weight(.semibold))
            TextField(L10n.text("settings.library.placeholder"), text: $name).textFieldStyle(.roundedBorder)
            if loading {
                ProgressView(L10n.text("settings.library.loading")).frame(maxWidth: .infinity, minHeight: 120)
            } else if choices.isEmpty {
                Text(L10n.text("settings.library.unavailable")).foregroundStyle(.secondary).frame(minHeight: 70)
            } else {
                HStack {
                    Text(L10n.text("settings.library.select")).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button(
                        selected.count == choices.count
                            ? L10n.text("settings.library.deselectAll") : L10n.text("settings.library.selectAll")
                    ) {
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
                                        Text(item.name).fontWeight(.medium).lineLimit(1).help(item.name)
                                        if !item.title.isEmpty {
                                            Text(item.title).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Text(
                                        L10n.text(
                                            "settings.library.size", Int(item.rect.width), Int(item.rect.height))
                                    ).monospacedDigit().fixedSize()
                                        .font(.caption).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.toggleStyle(.checkbox).padding(.vertical, 5)
                        }
                    }
                }.frame(height: min(292, CGFloat(choices.count) * 54))
            }
            Text(L10n.text("settings.library.privacy")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.text("settings.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(
                    selected.count == 1
                        ? L10n.text("settings.library.saveOne", selected.count)
                        : L10n.text("settings.library.saveCount", selected.count)
                ) {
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
