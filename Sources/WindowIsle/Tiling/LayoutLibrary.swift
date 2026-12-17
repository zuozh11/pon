import AppKit
import Combine

/// A saved layout contains only application identifiers, display names and
/// relative positions. Window titles, previews and process IDs never hit disk.
struct SavedLayout: Identifiable, Equatable, Codable {
    struct Slot: Equatable, Codable {
        let bundle: String
        let name: String
        let unit: CGRect
        let inset: Bool

        init(bundle: String, name: String, rect: CGRect, area: CGRect, spacing: CGFloat) {
            self.bundle = bundle
            self.name = name
            inset =
                rect.isSplitSlot(in: area, gap: spacing)
                || rect.matchesPlacement(Tile.full.frame(area, gap: spacing))
            let base = inset ? area.insetBy(dx: spacing / 2, dy: spacing / 2) : area
            let box = inset ? rect.insetBy(dx: -spacing / 2, dy: -spacing / 2) : rect
            unit = CGRect(
                x: (box.minX - base.minX) / base.width, y: (box.minY - base.minY) / base.height,
                width: box.width / base.width, height: box.height / base.height)
        }

        func frame(on area: CGRect, spacing: CGFloat) -> CGRect {
            let pad = inset ? spacing / 2 : 0
            let rect = area.insetBy(dx: pad, dy: pad)
            let x = (rect.minX + rect.width * unit.minX).rounded()
            let y = (rect.minY + rect.height * unit.minY).rounded()
            let w = (rect.minX + rect.width * unit.maxX).rounded() - x
            let h = (rect.minY + rect.height * unit.maxY).rounded() - y
            return CGRect(x: x, y: y, width: w, height: h).insetBy(dx: pad, dy: pad)
        }
    }

    var id = UUID()
    var name: String
    let slots: [Slot]

    struct Candidate: Identifiable {
        let id: WindowTarget
        let name: String
        let bundle: String
        let rect: CGRect
        var title: String = ""
    }

    func matches(_ candidates: [Candidate], preferred: [WindowTarget], dragging: WindowTarget? = nil)
        -> [Candidate]?
    {
        // Reserve any surviving exact match for its own slot. A dragged window
        // from the same app can replace one slot, never an unrelated app.
        var wanted: [WindowTarget?] = slots.indices.map { preferred.indices.contains($0) ? preferred[$0] : nil }
        if let dragging {
            guard let source = candidates.first(where: { $0.id == dragging }) else { return nil }
            let own = slots.indices.filter { slots[$0].bundle == source.bundle }
            guard
                let index = own.first(where: { wanted[$0] == dragging })
                    ?? own.first(where: { i in !candidates.contains { $0.id == wanted[i] } })
                    ?? own.first
            else { return nil }
            wanted[index] = dragging
        }
        var remaining = candidates
        var result: [Candidate] = []
        for (index, slot) in slots.enumerated() {
            let found =
                remaining.firstIndex(where: { $0.id == wanted[index] && $0.bundle == slot.bundle })
                ?? remaining.firstIndex(where: {
                    $0.bundle == slot.bundle && !wanted.dropFirst(index + 1).contains($0.id)
                })
            guard let found else { return nil }
            result.append(remaining.remove(at: found))
        }
        return result
    }

    struct Match: Identifiable {
        let layout: SavedLayout
        let windows: [Candidate]
        let source: Int
        var id: UUID { layout.id }
    }

    func match(_ candidates: [Candidate], preferred: [WindowTarget], dragging source: WindowTarget) -> Match? {
        guard let windows = matches(candidates, preferred: preferred, dragging: source),
            let i = windows.firstIndex(where: { $0.id == source })
        else { return nil }
        return Match(layout: self, windows: windows, source: i)
    }

}

@MainActor
final class LayoutLibrary: ObservableObject {
    private let defaults: UserDefaults?
    nonisolated static let key = "Pull.layouts.v1"
    private var liveIDs: [UUID: [WindowTarget]] = [:]
    @Published private(set) var layouts: [SavedLayout] = []
    @Published var message: String?
    var recall: ((SavedLayout, CGDirectDisplayID) -> Void)?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.key),
            let saved = try? JSONDecoder().decode([SavedLayout].self, from: data)
        {
            layouts = saved.filter {
                !$0.name.isEmpty && !$0.slots.isEmpty && $0.slots.allSatisfy { $0.unit.isUsable }
            }
        }
    }

    func preferred(_ layout: SavedLayout) -> [WindowTarget] { liveIDs[layout.id] ?? [] }

    func remember(_ layout: SavedLayout, ids: [WindowTarget]) { liveIDs[layout.id] = ids }

    func save(name: String, choices: [SavedLayout.Candidate], area: CGRect, spacing: CGFloat) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !choices.isEmpty, area.isUsable else { return }
        let layout = SavedLayout(
            name: String(clean.prefix(42)),
            slots: choices.map {
                SavedLayout.Slot(bundle: $0.bundle, name: $0.name, rect: $0.rect, area: area, spacing: spacing)
            })
        layouts.insert(layout, at: 0)
        remember(layout, ids: choices.map(\.id))
        persist()
    }

    func remove(_ id: UUID) {
        layouts.removeAll { $0.id == id }
        liveIDs[id] = nil
        persist()
    }

    func rename(_ layout: SavedLayout, name: String) {
        let cleaned = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(42))
        guard !cleaned.isEmpty, let i = layouts.firstIndex(where: { $0.id == layout.id }) else { return }
        layouts[i].name = cleaned
        persist()
    }

    private func persist() {
        message = nil
        if let data = try? JSONEncoder().encode(layouts) { defaults?.set(data, forKey: Self.key) }
    }

    func suggestions(
        for source: WindowTarget, on display: CGDirectDisplayID, options: Preferences,
        recents: [WindowTarget]
    ) -> [SavedLayout.Match] {
        guard options.favoriteShelf, !layouts.isEmpty, let bundle = source.owner?.bundleIdentifier,
            layouts.contains(where: { $0.slots.contains { $0.bundle == bundle } })
        else { return [] }
        let candidates = Self.candidates(on: display, options: options, titles: false).sorted {
            (recents.firstIndex(of: $0.id) ?? Int.max) < (recents.firstIndex(of: $1.id) ?? Int.max)
        }
        var result: [SavedLayout.Match] = []
        for layout in layouts {
            if let match = layout.match(candidates, preferred: preferred(layout), dragging: source) {
                result.append(match)
                if result.count == 3 { break }
            }
        }
        return result
    }

    nonisolated static func candidates(on display: CGDirectDisplayID, options: Preferences, titles: Bool)
        -> [SavedLayout.Candidate]
    {
        let rows = WindowTarget.visible()
        return rows.compactMap { t, f in
            guard f.width >= 100, f.height >= 70, NSScreen.owning(f)?.displayID == display,
                !options.excludes(t.pid), let app = t.owner, app.activationPolicy == .regular,
                let bundle = app.bundleIdentifier, let name = app.localizedName
            else { return nil }
            var title = ""
            if titles {
                guard let element = t.axElement(), Window(element: element) != nil else { return nil }
                title = attribute(element, kAXTitleAttribute) as? String ?? ""
            }
            return SavedLayout.Candidate(id: t, name: name, bundle: bundle, rect: f, title: title)
        }
    }
}

extension Placement {
    func recall(_ layout: SavedLayout, display: CGDirectDisplayID) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == display }), settings.running else {
            return
        }
        let library = settings.library
        let live = LayoutLibrary.candidates(on: display, options: settings.options, titles: false)
        let ranked = recents()
        let sorted = live.sorted {
            (ranked.firstIndex(of: $0.id) ?? Int.max) < (ranked.firstIndex(of: $1.id) ?? Int.max)
        }
        guard let matches = layout.matches(sorted, preferred: library.preferred(layout)) else {
            let missing = layout.slots.filter { slot in
                live.filter { $0.bundle == slot.bundle }.count
                    < layout.slots.filter { $0.bundle == slot.bundle }.count
            }
            let names = Array(Set(missing.map(\.name))).sorted().joined(separator: L10n.text("app.list.separator"))
            let reason = names.isEmpty ? L10n.text("app.layout.unmatched") : L10n.text("app.layout.missing", names)
            library.message = reason
            return notify(reason)
        }
        let area = flip(screen.visibleFrame)
        var group: [(Window, CGRect, CGRect)] = []
        for (slot, item) in zip(layout.slots, matches) {
            guard let w = item.id.resolve(at: item.rect) else {
                library.message = L10n.text("app.layout.unavailable", item.name)
                return notify(library.message ?? "")
            }
            group.append((w, item.rect, slot.frame(on: area, spacing: settings.options.spacing)))
        }
        applyLayout(layout, ids: matches.map(\.id), group: group)
    }

    func drop(_ match: SavedLayout.Match, source: Window, original: CGRect, on display: CGDirectDisplayID) {
        let library = settings.library
        guard settings.running, AXIsProcessTrusted(), match.windows.indices.contains(match.source),
            WindowTarget(source.element) == match.windows[match.source].id, !settings.options.excludes(source.pid)
        else { return }
        func cancel() {
            if source.frame != original { source.apply(original) }
            library.message = L10n.text("app.layout.canceled")
            notify(library.message ?? "")
        }
        guard let screen = NSScreen.screens.first(where: { $0.displayID == display }),
            library.layouts.contains(match.layout)
        else { return cancel() }
        let area = flip(screen.visibleFrame)
        let ids = match.windows.map(\.id)
        let current = WindowTarget.visible()
        let spacing = settings.options.spacing
        var group = [(source, original, match.layout.slots[match.source].frame(on: area, spacing: spacing))]
        // Never substitute a window after showing the preview. Resolve the whole
        // group before writing. The source goes first so failure restores it too.
        for (i, item) in match.windows.enumerated() where i != match.source {
            guard !settings.options.excludes(item.id.pid),
                let rect = current.first(where: { $0.target == item.id })?.frame,
                rect.matchesPlacement(item.rect, tolerance: 2),
                NSScreen.owning(rect)?.displayID == display,
                let window = item.id.resolve(at: rect)
            else { return cancel() }
            group.append((window, rect, match.layout.slots[i].frame(on: area, spacing: spacing)))
        }
        applyLayout(match.layout, ids: ids, group: group)
    }

    private func applyLayout(_ layout: SavedLayout, ids: [WindowTarget], group: [(Window, CGRect, CGRect)]) {
        let library = settings.library
        advance()
        guard applyTogether(group) else {
            library.message = L10n.text("app.layout.failed")
            return
        }
        for (window, before, after) in group {
            record(window, before: before, after: after, title: layout.name)
        }
        for (window, _, _) in group.reversed() {
            AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        }
        library.remember(layout, ids: ids)
        library.message = L10n.text("app.layout.applied", layout.name)
        notify(library.message ?? "")
    }
}
