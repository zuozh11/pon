import SwiftUI

private struct ShelfExample: NSViewRepresentable {
    let shelf: DragShelf
    let animated: Bool
    let visualSize: CGSize?
    let selection: Int?
    func makeNSView(context: Context) -> PickerView { PickerView(frame: .zero) }
    func updateNSView(_ view: PickerView, context: Context) {
        view.animated = animated
        view.visualSize = visualSize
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

struct StudioLanding: View {
    let target: CGRect
    let area: CGRect

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        shape.fill(
            LinearGradient(
                colors: [
                    .white.opacity(0.34), UI.gold.opacity(0.12), UI.gold.opacity(0.045), .white.opacity(0.22),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .background(Color.clear.ponGlass(in: shape).opacity(0.4))
        .overlay(shape.strokeBorder(UI.gold, lineWidth: 2))
        .overlay(shape.inset(by: 2).strokeBorder(.white.opacity(0.85), lineWidth: 0.75))
        .overlay {
            if target.width >= 66, target.height >= 56 {
                Map(target: target, area: area)
                    .frame(width: 76, height: 54).scaleEffect(0.63)
            }
        }
        .allowsHitTesting(false)
    }

    private struct Map: NSViewRepresentable {
        let target: CGRect
        let area: CGRect
        func makeNSView(context: Context) -> LandingMap { LandingMap() }
        func updateNSView(_ view: LandingMap, context: Context) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.show(target, in: area)
            CATransaction.commit()
        }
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
    private var vertical: CGAffineTransform { .init(scaleX: 1, y: heightScale) }
    private var bounds: CGRect { StudioScene.screen.applying(vertical) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            PonLandscape(night: scheme == .dark)
            if pane == .mission { Color.black.opacity(0.19 * scene.overview) }
            if let pending = scene.pending {
                Color.clear.ponGlass(in: RoundedRectangle(cornerRadius: 16))
                    .box(
                        pending.frame(StudioScene.screen, gap: options.spacing, margin: options.margin).applying(
                            vertical))
            }
            ForEach(scene.windows) { item in
                miniWindow(.init(item.id, item.frame.applying(vertical)))
            }
            if pane == .motion, scene.handle == nil || scene.zone != nil,
                let item = scene.windows.first(where: { $0.id == scene.focused }) ?? scene.windows.first
            {
                grid(item.frame.applying(vertical))
            }
            if let highlight = scene.pairHighlight {
                RoundedRectangle(cornerRadius: 8).fill(UI.gold.opacity(MissionMarks.pairOpacity))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(UI.gold, lineWidth: 3))
                    .box(highlight.applying(vertical))
            }
            if let preview = scene.preview {
                StudioLanding(target: preview, area: StudioScene.screen)
                    .box(preview.applying(vertical))
            }
            if let shelf = scene.shelf {
                let size = shelf.visible ? shelf.frame.size : shelf.compact.size
                ShelfExample(
                    shelf: shelf, animated: options.animate && !reduced,
                    visualSize: scene.shelfSize, selection: scene.slot
                )
                .frame(width: size.width, height: size.height)
                .scaleEffect(0.5)
                .position(x: shelf.frame.midX / 2, y: size.height / 4)
                .allowsHitTesting(false)
            }
            if options.divider, let handle = scene.handle {
                if options.animate, !reduced, let elapsed = scene.ponElapsed {
                    StudioBurst(elapsed: elapsed).position(handle.applying(vertical))
                } else {
                    let pressed = grabbing || (scene.pressed && (!scene.floatingPair || scene.pointer == handle))
                    Capsule().fill(pressed ? UI.gold : Color(white: 241.0 / 255))
                        .frame(width: PonMotion.gripWidth, height: pressed ? 62 : 50)
                        .overlay(Capsule().fill(.black.opacity(0.42)).frame(width: 1.5, height: 16))
                        .shadow(color: .black.opacity(0.32), radius: 4)
                        .animation(
                            options.animate && !reduced ? .spring(response: 0.2, dampingFraction: 1) : nil,
                            value: pressed
                        )
                        .position(handle.applying(vertical))
                }
            } else if options.divider, options.animate, !reduced, let center = scene.smokeCenter,
                let elapsed = scene.ponElapsed
            {
                StudioBurst(elapsed: elapsed, smokeOnly: true).position(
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
                    shape.fill(UI.gold.opacity(highlight ? MissionMarks.selectionOpacity : 0))
                        .overlay(shape.stroke(highlight ? UI.gold : Color.accentColor, lineWidth: 3))
                        .opacity(overview)
                }
            }
            .overlay {
                if choice && hovered { shape.stroke(UI.gold, lineWidth: 3) }
            }
            .box(item.frame)
            .overlay {
                if choice {
                    HStack(spacing: 5) {
                        badge(item.id, 17)
                        Text(item.id.name).font(.system(size: 13, weight: .semibold))
                    }
                    .fixedSize()
                    .foregroundStyle(hovered ? UI.onGold : Color.primary)
                    .padding(.horizontal, 8).frame(height: 25)
                    .ponGlass(in: Capsule(), gold: hovered)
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
        if caption {
            HStack(spacing: 5) {
                if options.appIcons { badge(item.id, 17) }
                Text(item.id.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
            }
            .padding(.horizontal, 10).frame(height: 26).ponGlass(in: Capsule())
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
                    let cell = RoundedRectangle(cornerRadius: selected ? 6 : 0, style: .continuous)
                    cell.fill(selected ? UI.gold.opacity(0.12) : .white.opacity(0.045))
                        .overlay(
                            cell.strokeBorder(
                                selected ? UI.gold : .primary.opacity(0.18),
                                lineWidth: selected ? 2 : 0.5)
                        )
                        .overlay {
                            if selected {
                                let path = Path(zone.directionPath)
                                path.stroke(
                                    .white.opacity(0.88),
                                    style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
                                )
                                .overlay(
                                    path.stroke(
                                        UI.gold,
                                        style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round))
                                )
                                .frame(width: 24, height: 24)
                                .scaleEffect(min(1, min(frame.width, frame.height) / 40))
                            }
                        }
                        .padding(selected ? 2 : 0)
                        .box(frame)
                }
            }
        }
        .mask(shape.box(rect))
    }

    private func pointer(_ point: CGPoint) -> some View {
        ZStack {
            if scene.pressed {
                Circle().fill(UI.gold.opacity(0.45))
                    .overlay(Circle().stroke(UI.gold, lineWidth: 2)).frame(width: 25, height: 25)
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
