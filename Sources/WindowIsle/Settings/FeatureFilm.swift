import SwiftUI

/// A fixed stage keeps pointer hotspots and window geometry in the same space at any export size.
struct FeatureFilm: View {
    let kind: DemoKind
    let progress: Double
    let options: Preferences
    @Environment(\.colorScheme) private var scheme

    private var night: Bool { scheme == .dark }
    private var accent: Color { Color(nsColor: options.tint.color) }
    private let note = CGRect(x: 105, y: 48, width: 246, height: 154)
    private let photos = CGRect(x: 240, y: 26, width: 232, height: 170)
    private var left: CGRect { half(252, true) }
    private var right: CGRect { half(252, false) }

    private func half(_ seam: CGFloat, _ leading: Bool) -> CGRect {
        let gap = 4 + options.gap * 0.4
        let x = leading ? gap : seam + gap / 2
        return CGRect(x: x, y: gap, width: (leading ? seam - gap / 2 : 504 - gap) - x, height: 240 - gap * 2)
    }

    private func ramp(_ start: Double, _ end: Double) -> Double {
        let x = min(1, max(0, (progress - start) / (end - start)))
        return x * x * (3 - 2 * x)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                IsleLandscape(night: night)
                switch kind {
                case .partner, .snap: edge
                case .move, .resize, .grid: zones
                case .shake, .fill: island
                case .divider, .linked, .focus: adjacent
                case .swap, .restore: detach
                case .layout: favorite
                case .switcher, .overview, .pair, .visuals, .close: mission
                }
                if let keys {
                    Text(verbatim: keys)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.45)))
                        .position(x: 252, y: 216).zIndex(5)
                }
            }
            .frame(width: 504, height: 240)
            .environment(\.windowTint, options.tint)
            .scaleEffect(x: proxy.size.width / 504, y: proxy.size.height / 240, anchor: .topLeading)
        }
        .aspectRatio(2.1, contentMode: .fit)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(kind.detail))
    }

    private var keys: String? {
        switch kind {
        case .partner: return progress < 0.48 ? "⌃ Control" : progress < 0.76 ? "⌃  Tab" : nil
        case .move, .resize, .grid, .linked: return progress < 0.86 ? "⌃ Control" : nil
        case .switcher: return (0.25..<0.46).contains(progress) ? "⌘ Tab" : nil
        case .overview, .pair, .visuals:
            if progress < 0.32 { return "⌘ Tab" }
            if kind == .pair && (0.45..<0.73).contains(progress) { return "⌘  →" }
            if kind == .visuals {
                return (0.55..<0.68).contains(progress) || (0.83..<0.95).contains(progress) ? "⌘ Tab" : "⌘"
            }
            return progress < 0.74 ? "⌘" : nil
        default: return nil
        }
    }

    private func window(_ type: MiniWindow.Kind, _ rect: CGRect) -> some View {
        MiniWindow(kind: type, night: night)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }

    private func target(_ rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(accent.opacity(0.24))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(accent, lineWidth: 3))
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }

    private func pointer(_ x: CGFloat, _ y: CGFloat, down: Bool = false) -> some View {
        ZStack {
            if down {
                Circle().fill(accent.opacity(0.42))
                    .overlay(Circle().stroke(accent, lineWidth: 2))
                    .frame(width: 26, height: 26)
            }
            Image(systemName: "cursorarrow")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(.black)
                .shadow(color: .white, radius: 0.6)
                .shadow(color: .white, radius: 0.6)
                .scaleEffect(x: x > 483 ? -1 : 1, y: 1)
                .offset(x: x > 483 ? -7 : 7, y: 10)
        }
        .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
        .position(x: x, y: y)
    }

    @ViewBuilder private var edge: some View {
        let pair = kind == .partner
        let travel = ramp(0.1, 0.41)
        let drop = ramp(0.76, 0.93)
        let dx = (pair ? 13 - note.midX : 491 - note.midX) * travel
        let dy = pair ? 0 : 33 * travel
        let drag = note.offsetBy(dx: dx, dy: dy)
        let preview = ramp(0.39, 0.45) - ramp(0.76, 0.84)
        if pair { window(.gallery, photos.toward(right, drop)) }
        window(.writing, drag.toward(pair ? left : right, drop))
        target(pair ? left : right).opacity(preview)
        if pair {
            let tab = ramp(0.5, 0.57) - ramp(0.76, 0.86)
            target(right).opacity(tab)
            VStack(spacing: 5) {
                MiniWindow(kind: .gallery, night: night)
                    .frame(width: 232, height: 170)
                    .scaleEffect(0.6)
                    .frame(width: 140, height: 102)
                Text(L10n.text("gestures.film.photos")).font(.system(size: 14, weight: .semibold))
                Text(L10n.text("app.partner.cycle"))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.8))
            }
            .foregroundStyle(.white)
            .padding(12)
            .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.4), radius: 9, y: 5)
            .scaleEffect(0.92 + 0.08 * tab)
            .offset(y: 8 * (1 - tab))
            .position(x: right.midX, y: right.midY)
            .opacity(tab)
        }
        pointer(drag.midX, pair ? drag.midY : drag.minY + 11, down: progress >= 0.07 && progress < 0.76)
            .opacity(1 - drop)
    }

    @ViewBuilder private var zones: some View {
        let move = kind == .move
        let grid = kind == .grid
        let drag = ramp(grid ? 0.66 : 0.3, 0.86)
        let rect = CGRect(x: note.minX + (move ? 115 * drag : 0), y: note.minY - (move ? 28 * drag : 0),
                          width: note.width + (move ? 0 : 100 * drag), height: note.height + (kind == .resize ? 26 * drag : 0))
        let x = rect.midX + (rect.width / 2 - 9) * (grid ? ramp(0.42, 0.61) : move ? 0 : 1)
        let y = kind == .resize ? rect.maxY - 8 : rect.midY
        let selected = ResizeTarget.from(point: CGPoint(x: x, y: y), frame: rect, center: options.centerFraction)
        window(.writing, rect)
        if grid || options.grid {
            ForEach(0..<9) { index in
                let zone = ResizeTarget(column: .init(rawValue: index % 3 - 1)!, row: .init(rawValue: index / 3 - 1)!)
                let box = zone.region(in: rect, center: options.centerFraction)
                Rectangle()
                    .fill(zone == selected ? accent.opacity(0.38) : Color.black.opacity(0.07))
                    .overlay(Rectangle().stroke(zone == selected ? accent : .secondary, lineWidth: 1))
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                    .opacity(1 - ramp(0.83, 0.89))
            }
        }
        pointer(x, y, down: progress >= (grid ? 0.62 : 0.18) && progress < 0.86)
    }

    @ViewBuilder private var island: some View {
        let fill = kind == .fill
        let shake = 32 * ramp(0.1, 0.26) - 59 * ramp(0.26, 0.35) + 54 * ramp(0.35, 0.44) - 27 * ramp(0.44, 0.51)
        let slide = fill ? ramp(0.06, 0.3) : ramp(0.55, 0.71)
        let drop = fill ? ramp(0.39, 0.56) : ramp(0.79, 0.95)
        let x = 252 + (fill ? 0 : shake) - 146 * slide
        let y = 138 - 59 * slide
        let drag = CGRect(x: x - 116, y: y - 11, width: 232, height: 106)
        let reveal = fill ? 1 : ramp(0.41, 0.5)
        if fill { window(.gallery, photos.toward(right, ramp(0.65, 0.87))) }
        window(.writing, drag.toward(left, drop))
        if slide > 0.9 { target(left).opacity(1 - drop) }
        DemoIsland(active: slide > 0.9 ? 0 : nil)
            .frame(width: 340, height: 70)
            .scaleEffect(0.9 + reveal * 0.1).opacity(reveal * (1 - drop))
            .position(x: 252, y: 79)
        pointer(x, y, down: drop == 0).opacity(1 - drop)
    }

    @ViewBuilder private var adjacent: some View {
        let focus = kind == .focus
        let bar = kind == .divider
        let approach = focus ? ramp(0.23, 0.59) : ramp(0.03, 0.27)
        let seam = 252 + (focus ? 0 : 78 * ramp(0.45, 0.86))
        let x = 140 + (focus ? 233 : bar ? 112 : 121 + options.gap * 0.2) * approach + seam - 252
        let first = half(seam, true)
        let second = half(seam, false)
        window(.writing, first)
        window(.gallery, second)
        if focus {
            let active = x > second.minX
            Color.black.opacity(0.22).mask(
                RoundedRectangle(cornerRadius: 10).frame(width: first.width, height: first.height)
                    .position(x: active ? first.midX : second.midX, y: 120))
            target(active ? second : first).opacity(0.55)
        } else {
            if bar || options.divider {
                Capsule().fill(.white).frame(width: 6, height: 54)
                    .shadow(color: .black, radius: 3)
                    .position(x: seam, y: 104)
                    .opacity(ramp(0.23, 0.29) - ramp(0.91, 0.98))
            }
            if !bar {
                Rectangle().fill(accent).frame(width: 3, height: 84)
                    .position(x: second.minX, y: 104).opacity(approach - ramp(0.86, 0.93))
            }
        }
        pointer(x, 134 - 30 * approach, down: !focus && progress >= 0.38 && progress < 0.86)
    }

    @ViewBuilder private var detach: some View {
        let swap = kind == .swap
        let drag = ramp(0.11, 0.52)
        let drop = ramp(0.72, 0.91)
        let x = left.midX + (swap ? 250 : 108) * drag
        let y = left.minY + 12 + (swap ? 100 : 56) * drag
        let width = left.width - 30 * drag
        let moving = CGRect(x: x - width / 2, y: y - 12, width: width, height: left.height - 92 * drag)
        window(.gallery, right.toward(left, swap ? drop : 0))
        window(.writing, moving.toward(right, swap ? drop : 0))
        if swap {
            Image(systemName: "arrow.left.arrow.right").font(.title2.bold())
                .foregroundStyle(accent).padding(10).background(.black, in: Circle())
                .position(x: 374, y: 84).opacity(ramp(0.58, 0.62) - drop)
        }
        pointer(x, y, down: progress < 0.72).opacity(1 - drop)
    }

    @ViewBuilder private var favorite: some View {
        let spread = ramp(0.28, 0.48) - ramp(0.74, 0.92)
        let saved = progress >= 0.2
        let press = (0.14..<0.2).contains(progress) || (0.68..<0.74).contains(progress)
        window(.gallery, right.toward(photos, spread))
        window(.writing, left.toward(note, spread))
        Label(saved ? L10n.text("gestures.film.work") : L10n.text("gestures.film.save"),
              systemImage: saved ? "rectangle.split.2x1.fill" : "star")
            .font(.headline).foregroundStyle(saved ? accent : .white)
            .padding(.horizontal, 17).padding(.vertical, 9)
            .background(.black.opacity(0.88), in: Capsule())
            .scaleEffect(press ? 0.94 : 1)
            .position(x: 252, y: 40).opacity(1 - ramp(0.77, 0.9))
        let away = ramp(0.24, 0.4) - ramp(0.52, 0.67)
        pointer(284 + away * 49, 49 + away * 100, down: press).opacity(1 - ramp(0.74, 0.83))
    }

    private func badge(writing: Bool, size: CGFloat) -> some View {
        Image(systemName: writing ? "note.text" : "photo.fill")
            .font(.system(size: size * 0.62, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background((writing ? Color.orange : Color.blue).gradient,
                        in: RoundedRectangle(cornerRadius: size * 0.24))
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
    }

    @ViewBuilder private func marks(_ rect: CGRect, writing: Bool, labeled: Bool) -> some View {
        if options.originGlow {
            let frames = MissionMarks.origin(on: rect, in: CGRect(x: 0, y: 0, width: 504, height: 240), avoiding: [])
            ForEach(MissionMarks.Corner.allCases, id: \.self) { corner in
                if let frame = frames[corner] {
                    Path(corner.path(in: frame))
                        .stroke(writing ? accent : Color(nsColor: MissionMarks.previousColor),
                                lineWidth: MissionMarks.Corner.stroke)
                }
            }
        }
        if options.appIcons && !labeled {
            badge(writing: writing, size: 27).position(x: rect.midX, y: rect.maxY - 4)
        }
    }

    @ViewBuilder private var mission: some View {
        let quick = kind == .switcher
        let close = kind == .close
        let pair = kind == .pair
        let visuals = kind == .visuals
        let enter = quick ? 0 : ramp(0.14, 0.32)
        let exit = visuals || close ? 0 : ramp(0.74, 0.94)
        let overview = enter * (1 - exit)
        // The front note is the only fully visible window before entry. The obscured
        // gallery stays clear, even when Tab cycles back to the note.
        let selected = visuals && (0.58..<0.86).contains(progress)
        let fade = visuals ? 0.6 * options.depthStrength : 0.55
        let front = quick ? progress >= 0.39 : !close && progress >= 0.72
        let a = note.toward(CGRect(x: 24, y: 55, width: 211, height: 132), enter).toward(pair ? left : note, exit)
        let b = photos.toward(CGRect(x: 271, y: 41, width: 208, height: 152), enter).toward(pair ? right : photos, exit)
        let hide = close ? ramp(0.76, 0.9) : 0
        let preview = pair ? ramp(0.49, 0.57) - exit : 0
        Color.black.opacity(0.24 * overview)
        target(left).opacity(preview)
        target(right).opacity(preview)
        window(.writing, a).opacity(1 - (selected || close ? 0 : fade * overview))
            .zIndex(front ? 0 : 1)
        window(.gallery, b)
            .opacity(1 - hide)
            .scaleEffect(1 - 0.18 * hide, anchor: UnitPoint(x: b.midX / 504, y: b.midY / 240))
            .zIndex(front ? 1 : 0)
            .offset(y: quick ? -6 * (ramp(0.31, 0.39) - ramp(0.39, 0.51)) : 0)
        if !quick {
            let box = selected ? a : b
            let caption = !visuals || options.blueSelection
            Group {
                RoundedRectangle(cornerRadius: 11)
                    .fill(Color.blue.opacity(caption ? 0.23 : 0))
                    .overlay(RoundedRectangle(cornerRadius: 11).stroke(.blue, lineWidth: 3))
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                if visuals {
                    marks(a, writing: true, labeled: selected && caption)
                    marks(b, writing: false, labeled: !selected && caption)
                }
                if caption {
                    HStack(spacing: 5) {
                        if visuals && options.appIcons { badge(writing: selected, size: 18) }
                        Text(selected ? L10n.text("gestures.film.notes") : L10n.text("gestures.film.photos"))
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 4).background(.black, in: Capsule())
                    .position(x: box.midX, y: box.maxY)
                }
            }
            .opacity(overview * (1 - hide) * (close ? ramp(0.38, 0.46) : 1))
            .zIndex(2)
        }
        if close {
            Image(systemName: "xmark.circle.fill").font(.title2)
                .zIndex(3)
                .symbolRenderingMode(.palette).foregroundStyle(.white, .black)
                .position(x: b.minX, y: b.minY).opacity(ramp(0.4, 0.46) - hide)
            let approach = ramp(0.19, 0.44) - ramp(0.49, 0.68)
            pointer(271 + 94 * approach, 41 + 81 * (1 - ramp(0.49, 0.68)), down: (0.7..<0.76).contains(progress))
                .zIndex(4)
        }
    }
}

private extension CGRect {
    func toward(_ other: CGRect, _ fraction: Double) -> CGRect {
        CGRect(x: minX + (other.minX - minX) * fraction, y: minY + (other.minY - minY) * fraction,
               width: width + (other.width - width) * fraction, height: height + (other.height - height) * fraction)
    }
}
