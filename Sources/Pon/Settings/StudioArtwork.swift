import SwiftUI

private struct ShelfExample: NSViewRepresentable {
    let shelf: DragShelf
    let tint: NSColor
    let animated: Bool
    let visualSize: CGSize?
    let selection: Int?
    func makeNSView(context: Context) -> PickerView { PickerView(frame: .zero) }
    func updateNSView(_ view: PickerView, context: Context) {
        view.animated = animated
        view.visualSize = visualSize
        view.tint = tint
        view.shelf = shelf
        view.model = shelf.visible ? shelf.island : nil
        view.selection = selection
    }
}

/// Keep the drawing scale uniform. Taller desktops give the example windows
/// more content space without stretching text, icons or pointer artwork.
struct StudioViewport {
    let scale: CGFloat
    let heightScale: CGFloat

    init(_ size: CGSize) {
        scale = max(1, size.width) / StudioScene.screen.width
        heightScale = max(1, size.height) / (StudioScene.screen.height * scale)
    }

    func point(_ location: CGPoint) -> CGPoint {
        CGPoint(x: location.x / scale, y: location.y / (scale * heightScale))
    }
}

struct StudioArtwork: View {
    let pane: Pane
    let scene: StudioScene
    let options: Preferences
    let grabbing: Bool
    var heightScale: CGFloat = 1
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var accent: Color { options.tint.fill }
    private var vertical: CGAffineTransform { .init(scaleX: 1, y: heightScale) }
    private var bounds: CGRect { StudioScene.screen.applying(vertical) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            PonLandscape(night: scheme == .dark)
            if pane == .mission { Color.black.opacity(0.19 * scene.overview) }
            if let pending = scene.pending {
                RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.28))
                    .box(pending.frame(StudioScene.screen, gap: options.spacing).applying(vertical))
            }
            ForEach(scene.windows) { item in
                miniWindow(.init(item.id, item.frame.applying(vertical)))
            }
            if pane == .motion, scene.handle == nil || scene.zone != nil,
                let item = scene.windows.first(where: { $0.id == scene.focused }) ?? scene.windows.first
            {
                grid(item.frame.applying(vertical))
            }
            if let preview = scene.preview {
                RoundedRectangle(cornerRadius: 10)
                    .fill(accent.opacity(0.24))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(accent, lineWidth: 2))
                    .box(preview.applying(vertical))
            }
            if let shelf = scene.shelf {
                let size = shelf.visible ? shelf.frame.size : shelf.compact.size
                ShelfExample(
                    shelf: shelf, tint: options.tint.color, animated: options.animate && !reduced,
                    visualSize: scene.shelfSize, selection: scene.slot
                )
                .frame(width: size.width, height: size.height)
                .scaleEffect(0.5)
                .position(x: shelf.frame.midX / 2, y: size.height / 4)
                .allowsHitTesting(false)
            }
            if options.divider, let handle = scene.handle {
                if options.animate, !reduced, let elapsed = scene.ponElapsed {
                    StudioBurst(elapsed: elapsed, tint: options.tint.color).position(handle.applying(vertical))
                } else {
                    let pressed = grabbing || (scene.pressed && (!scene.floatingPair || scene.pointer == handle))
                    Capsule().fill(Color(white: 241.0 / 255))
                        .frame(width: pressed ? 6 : 5, height: pressed ? 59 : 50)
                        .shadow(color: .black.opacity(0.9), radius: 2)
                        .position(handle.applying(vertical))
                }
            } else if options.divider, options.animate, !reduced, let center = scene.smokeCenter,
                let elapsed = scene.ponElapsed
            {
                StudioBurst(elapsed: elapsed, tint: options.tint.color, smokeOnly: true).position(
                    center.applying(vertical))
            }
            if let point = scene.pointer { pointer(point.applying(vertical)) }
        }
        .frame(width: bounds.width, height: bounds.height)
        .clipped()
    }

    private func miniWindow(_ item: StudioScene.Window) -> some View {
        let overview = scene.overview
        let selected = scene.selected == item.id
        let active = scene.focused == item.id
        let marks = pane == .mission && options.commandTab
        let shade = marks ? scene.dimming(item.id) * options.depthStrength : 0
        let highlight = marks && selected && options.blueSelection
        let choice = scene.pending != nil && item.id != scene.windows.last?.id
        let hovered = scene.hoveredCandidate == item.id
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return MiniWindow(kind: item.id, night: scheme == .dark)
            .overlay {
                if pane == .mission && !active { shape.fill(.black.opacity(0.17 * (1 - overview))) }
            }
            .opacity(1 - shade)
            .overlay {
                if selected && pane == .mission {
                    shape.fill(Color.blue.opacity(highlight ? 0.23 : 0))
                        .overlay(shape.stroke(.blue, lineWidth: 3))
                        .opacity(overview)
                }
            }
            .overlay {
                if choice && hovered { shape.stroke(accent, lineWidth: 3) }
            }
            .box(item.frame)
            .overlay {
                if choice {
                    HStack(spacing: 5) {
                        badge(item.id, 17)
                        Text(item.id.name).font(.system(size: 13, weight: .semibold))
                    }
                    .fixedSize()
                    .foregroundStyle(hovered ? options.tint.onFill : Color.white)
                    .padding(.horizontal, 8).frame(height: 25)
                    .background(hovered ? accent : Color.black.opacity(0.84), in: Capsule())
                    .position(x: item.frame.midX, y: item.frame.maxY)
                }
                if marks {
                    decorations(item, caption: highlight)
                        .opacity(overview)
                }
            }
    }

    @ViewBuilder private func decorations(_ item: StudioScene.Window, caption: Bool) -> some View {
        let rect = item.frame
        let current = scene.focused == item.id
        let previous: MiniWindow.Kind = scene.focused == .gallery ? .writing : .gallery
        if options.originGlow && (current || item.id == previous) {
            let frames = MissionMarks.origin(on: rect, in: bounds, avoiding: [])
            ForEach(MissionMarks.Corner.allCases, id: \.self) { corner in
                if let frame = frames[corner] {
                    Path(corner.path(in: frame))
                        .stroke(
                            current ? accent : Color(nsColor: MissionMarks.previousColor),
                            lineWidth: MissionMarks.Corner.stroke)
                }
            }
        }
        if caption {
            HStack(spacing: 5) {
                if options.appIcons { badge(item.id, 17) }
                Text(item.id.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            }
            .padding(.horizontal, 10).frame(height: 26).background(.black.opacity(0.9), in: Capsule())
            .position(x: rect.midX, y: rect.maxY)
        } else if options.appIcons {
            badge(item.id, 27).position(x: rect.midX, y: rect.maxY - 4)
        }
    }

    private func badge(_ id: MiniWindow.Kind, _ size: CGFloat) -> some View {
        Image(systemName: id == .writing ? "note.text" : id == .gallery ? "photo.fill" : "calendar")
            .font(.system(size: size * 0.62, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                (id == .writing ? Color.orange : id == .gallery ? Color.blue : Color.pink).gradient,
                in: RoundedRectangle(cornerRadius: size * 0.24)
            )
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
    }

    @ViewBuilder private func grid(_ rect: CGRect) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack(alignment: .topLeading) {
            ForEach(0..<9) { i in
                let zone = ResizeTarget(column: .init(rawValue: i % 3 - 1)!, row: .init(rawValue: i / 3 - 1)!)
                let selected = zone == scene.zone
                let frame = zone.region(in: rect, center: options.centerFraction)
                if selected || options.grid {
                    Rectangle()
                        .fill(selected ? accent.opacity(0.36) : .black.opacity(0.04))
                        .overlay(
                            Rectangle().strokeBorder(
                                selected ? accent : .primary.opacity(0.18),
                                lineWidth: selected ? 2 : 0.5)
                        )
                        .box(frame)
                }
            }
        }
        .mask(shape.box(rect))
        .overlay {
            if scene.pointer == nil && !grabbing, let zone = scene.zone {
                let selected = zone.region(in: rect, center: options.centerFraction)
                Image(systemName: zone.symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(options.tint.onFill)
                    .padding(5).background(accent, in: Circle())
                    .position(x: selected.midX, y: selected.midY)
            }
        }
    }

    private func pointer(_ point: CGPoint) -> some View {
        ZStack {
            if scene.pressed {
                Circle().fill(accent.opacity(0.45))
                    .overlay(Circle().stroke(accent, lineWidth: 2)).frame(width: 25, height: 25)
            }
            Image(systemName: "cursorarrow")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(.black)
                .shadow(color: .white, radius: 0.6)
                .shadow(color: .white, radius: 0.6)
                .offset(x: 7, y: 10)
        }
        .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
        .position(point)
    }
}

extension View {
    fileprivate func box(_ rect: CGRect) -> some View {
        frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
    }
}

extension MiniWindow.Kind {
    fileprivate var name: String {
        switch self {
        case .writing: L10n.text("gestures.film.notes")
        case .gallery: L10n.text("gestures.film.photos")
        case .calendar: L10n.text("settings.studio.calendar")
        }
    }
}

extension ResizeTarget {
    fileprivate var symbol: String {
        switch (column, row) {
        case (.middle, .middle): "arrow.up.and.down.and.arrow.left.and.right"
        case (.middle, _): "arrow.up.and.down"
        case (_, .middle): "arrow.left.and.right"
        case (.start, .start), (.end, .end): "arrow.up.left.and.arrow.down.right"
        default: "arrow.up.right.and.arrow.down.left"
        }
    }
}
