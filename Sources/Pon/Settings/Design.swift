import AppKit
import ImageIO
import SwiftUI

enum UI {
    // Pre-filter the large mark before SwiftUI composites the small icon.
    @MainActor private static func mark(_ points: Int) -> NSImage {
        guard let url = Bundle.main.url(forResource: "BrandMark", withExtension: "png"),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return NSApp.applicationIconImage }
        let image = NSImage(size: NSSize(width: points, height: points))
        for scale in 1...2 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: points * scale,
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { return NSApp.applicationIconImage }
            let rep = NSBitmapImageRep(cgImage: thumb)
            rep.size = image.size
            image.addRepresentation(rep)
        }
        return image
    }

    @MainActor static let sidebarIcon = mark(49)
    @MainActor static let aboutIcon = mark(64)
    @MainActor static let icon = mark(79)
    @MainActor static let smallIcon = mark(25)
    @MainActor static let guideIcon = mark(42)
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.2"
    static let canvas = Color(nsColor: .windowBackgroundColor)
}

struct PonWordmark: View {
    @Environment(\.colorScheme) private var scheme
    let height: CGFloat

    private static let light = load("Wordmark")
    private static let dark = load("WordmarkDark")

    private static func load(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "svg").flatMap { NSImage(contentsOf: $0) }
    }

    var body: some View {
        if let image = scheme == .dark ? Self.dark : Self.light {
            Image(nsImage: image).resizable().scaledToFit().frame(height: height)
                .accessibilityLabel(Text(L10n.brand))
        } else {
            Text(L10n.brand).font(.system(size: height, weight: .bold, design: .rounded))
        }
    }
}

extension NSColor {
    static let ponYellow = NSColor(srgbRed: 1, green: 0.82, blue: 0.17, alpha: 1)
}

extension UI {
    static let gold = Color(nsColor: .ponYellow)
    static let onGold = Color(white: 0.06)
    static let graphite = Color(red: 0.10, green: 0.105, blue: 0.13)

    // Yellow works as a surface, but small controls need contrast on white.
    static func control(_ appearance: ColorScheme) -> Color {
        appearance == .dark ? Color(white: 0.84) : graphite
    }
}

extension View {
    @ViewBuilder func settingsButtons(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                buttonStyle(.glassProminent).buttonBorderShape(.capsule)
            } else {
                buttonStyle(.glass).buttonBorderShape(.capsule)
            }
        } else if prominent {
            buttonStyle(.borderedProminent)
        } else {
            self
        }
    }

    @ViewBuilder func ponGlassGroup() -> some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 0) { self }
        } else {
            self
        }
    }

    // Glass belongs to controls floating above content. Keep text groups on a quiet surface.
    @ViewBuilder func ponGlass<S: Shape>(in shape: S, gold: Bool = false, interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular.tint(gold ? UI.gold : nil).interactive(interactive), in: shape)
        } else if gold {
            background(UI.gold, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false))
        }
    }
}

struct Surface<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var radius: CGFloat = 18
    @ViewBuilder let content: Content
    var body: some View {
        content
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.white.opacity(scheme == .dark ? 0.065 : 0.88))
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.45 : 0.045), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

struct GroupLabel<Content: View>: View {
    let name: String
    @ViewBuilder var content: Content
    init(_ name: String, @ViewBuilder content: () -> Content) {
        self.name = name
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary).padding(.leading, 8)
            Surface { VStack(alignment: .leading, spacing: 0) { content } }
        }
    }
}

struct Rule: View {
    var body: some View { DividerLine().padding(.horizontal, 16) }
}

struct DividerLine: View {
    var body: some View { Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 0.65) }
}

struct LineItem<Accessory: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let detail: String
    let symbol: String?
    var glyph: Color?
    let titleSymbol: String?
    let demo: WindowDemo?
    @ViewBuilder let accessory: Accessory
    init(
        _ title: String, _ detail: String = "", symbol: String? = nil, color: Color? = nil,
        titleSymbol: String? = nil, demo: WindowDemo? = nil,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.glyph = color
        self.titleSymbol = titleSymbol
        self.demo = demo
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).symbolRenderingMode(.hierarchical)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(glyph ?? UI.control(scheme))
                    .frame(width: 30, height: 30)
                    .background((glyph ?? UI.control(scheme)).opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 13.5, weight: .medium))
                    if let titleSymbol {
                        Image(systemName: titleSymbol)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color(white: 0.11))
                            .font(.system(size: 16, weight: .medium))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                            .accessibilityHidden(true)
                    }
                    if let demo { DemoButton(title: title, demo: demo) }
                }
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .frame(minHeight: 24)
        .padding(.horizontal, 16)
        .padding(.vertical, detail.isEmpty ? 10 : 12)
    }
}

struct OptionRow: View {
    var title: String
    var detail: String
    var symbol: String?
    let titleSymbol: String?
    let demo: WindowDemo?
    @Binding var isOn: Bool
    init(_ title: String, _ value: Binding<Bool>) { self.init(title, "", value) }
    init(
        _ title: String, _ detail: String, symbol: String? = nil, titleSymbol: String? = nil,
        demo: WindowDemo? = nil, _ value: Binding<Bool>
    ) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self._isOn = value
        self.titleSymbol = titleSymbol
        self.demo = demo
    }
    var body: some View {
        LineItem(title, detail, symbol: symbol, titleSymbol: titleSymbol, demo: demo) {
            Toggle(title, isOn: $isOn)
                .labelsHidden().toggleStyle(.switch).tint(UI.gold)
                .accessibilityLabel(title).accessibilityHint(detail)
        }
    }
}

enum SliderUnit {
    case percent, milliseconds, seconds, points

    func label(_ value: Double) -> String {
        switch self {
        case .percent: L10n.text("settings.slider.percent", Int((value * 100).rounded()))
        case .milliseconds: L10n.text("settings.slider.milliseconds", Int((value * 1000).rounded()))
        case .seconds: L10n.text("settings.slider.seconds", String(format: "%.2f", locale: Locale.current, value))
        case .points: L10n.text("settings.slider.points", Int(value.rounded()))
        }
    }
}

struct ValueSlider: View {
    @Binding var amount: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: String
    let unit: SliderUnit
    let initial: Double
    @Binding var draft: Double?
    @State private var editing = false

    private var value: Binding<Double> {
        Binding(
            get: { draft ?? amount },
            set: { value in
                let rounded = range.lowerBound + ((value - range.lowerBound) / step).rounded() * step
                let snapped = min(range.upperBound, max(range.lowerBound, rounded))
                if editing { draft = snapped } else { amount = snapped }
            })
    }
    private var current: String { unit.label(draft ?? amount) }

    var body: some View {
        HStack(spacing: 10) {
            // macOS uses a neutral ticked track for stepped sliders.
            Slider(value: value, in: range) { changed in
                editing = changed
                if !changed {
                    if let draft { amount = draft }
                    draft = nil
                }
            }
            .tint(UI.gold)
            .frame(width: 144)
            .accessibilityAdjustableAction { direction in
                value.wrappedValue += direction == .increment ? step : -step
            }
            .accessibilityLabel(label).accessibilityValue(current)
            Text(current).monospacedDigit().font(.system(size: 12, weight: .medium))
                .frame(minWidth: 44, alignment: .trailing).foregroundStyle(.secondary)
            Button {
                amount = initial
            } label: {
                Image(systemName: "arrow.counterclockwise").imageScale(.small)
            }
            .buttonStyle(PlainIcon())
            .help(L10n.text("settings.slider.reset", label, unit.label(initial)))
            .accessibilityLabel(L10n.text("settings.slider.reset", label, unit.label(initial)))
            .disabled(editing || abs(amount - initial) < 0.0001)
        }
    }
}

struct Keycap: View {
    @Environment(\.colorScheme) private var scheme
    let value: String
    var surface: Bool = false
    init(_ value: String, surface: Bool = false) {
        self.value = value
        self.surface = surface
    }
    var body: some View {
        Text(value).font(.system(size: surface ? 13 : 12, weight: .medium, design: .rounded))
            .foregroundStyle(surface ? .white : .primary)
            .padding(.horizontal, surface ? 9 : 7).frame(minWidth: 25, minHeight: surface ? 27 : 22)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        surface
                            ? Color(white: 0.11).opacity(0.87)
                            : (scheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.90))
                    )
                    .shadow(color: .black.opacity(surface ? 0.16 : 0.07), radius: 1, y: 1)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(
                    surface ? Color.white.opacity(0.25) : Color.primary.opacity(0.13), lineWidth: 0.8)
            }
            .fixedSize()
    }
}

struct Footnote: View {
    var text: String
    var symbol: String
    init(_ text: String, symbol: String = "info.circle") {
        self.text = text
        self.symbol = symbol
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 3)
    }
}

struct PlainIcon: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .medium))
            .foregroundStyle(active ? UI.onGold : Color.secondary)
            .frame(width: 27, height: 27)
            .ponGlass(in: Circle(), gold: active, interactive: enabled)
            .opacity(configuration.isPressed ? 0.68 : 1)
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Circle())
    }
}

struct StatusDot: View {
    let on: Bool
    var body: some View {
        let color = on ? Color(red: 0.13, green: 0.72, blue: 0.43) : Color.orange
        Circle().fill(color).frame(width: 7, height: 7).padding(3)
            .background(color.opacity(0.13), in: Circle()).accessibilityHidden(true)
    }
}
