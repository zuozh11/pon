import AppKit
import SwiftUI

enum UI {
    @MainActor static let icon: NSImage = {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
            let image = NSImage(contentsOf: url)
        {
            return image
        }
        return NSApp.applicationIconImage
    }()
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
    static let canvas = Color(nsColor: .windowBackgroundColor)
}

// The icon uses bright yellow as a surface, never as small type on white.
extension Tint {
    static let graphite = Color(red: 0.10, green: 0.105, blue: 0.13)
    var fill: Color { Color(nsColor: color) }
    var onFill: Color {
        guard let rgb = color.usingColorSpace(.sRGB) else { return .primary }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.19 ? Color(white: 0.06) : .white
    }

    func control(_ appearance: ColorScheme) -> Color {
        if self == .pull {
            return appearance == .dark ? Color(white: 0.84) : Self.graphite
        }
        return fill
    }
}
private struct WindowTintKey: EnvironmentKey {
    static let defaultValue = Tint.pull
}
extension EnvironmentValues {
    var windowTint: Tint {
        get { self[WindowTintKey.self] }
        set { self[WindowTintKey.self] = newValue }
    }
}

struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct Surface<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var radius: CGFloat = 13
    @ViewBuilder let content: Content
    var body: some View {
        content
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.white.opacity(scheme == .dark ? 0.053 : 0.76))
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.095), lineWidth: 0.75)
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
                .foregroundStyle(.primary).padding(.leading, 3)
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
    let title: String
    let detail: String
    let symbol: String?
    var glyph: Color?
    @ViewBuilder let accessory: Accessory
    init(
        _ title: String, _ detail: String = "", symbol: String? = nil, color: Color? = nil,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.glyph = color
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 13) {
            if let symbol {
                Image(systemName: symbol).symbolRenderingMode(.hierarchical)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(glyph ?? .accentColor)
                    .frame(width: 30, height: 30)
                    .background((glyph ?? .accentColor).opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13.5, weight: .medium))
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
        .padding(.vertical, detail.isEmpty ? 9 : 12)
    }
}

struct OptionRow: View {
    @Environment(\.windowTint) private var tint
    var title: String
    var detail: String
    var symbol: String?
    @Binding var isOn: Bool
    init(_ title: String, _ value: Binding<Bool>) { self.init(title, "", value) }
    init(_ title: String, _ detail: String, symbol: String? = nil, _ value: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self._isOn = value
    }
    var body: some View {
        LineItem(title, detail, symbol: symbol) {
            Toggle(title, isOn: $isOn)
                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(tint.fill)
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
    @State private var draft: Double?
    @State private var editing = false

    private var value: Binding<Double> {
        Binding(
            get: { draft ?? amount },
            set: { value in
                if editing { draft = value } else { amount = value }
            })
    }
    private var current: String { unit.label(draft ?? amount) }

    var body: some View {
        HStack(spacing: 10) {
            Slider(value: value, in: range, step: step) { changed in
                editing = changed
                if !changed {
                    if let draft { amount = draft }
                    draft = nil
                }
            }
            .controlSize(.small).frame(width: 144)
            .accessibilityLabel(label).accessibilityValue(current)
            Text(current).monospacedDigit().font(.system(size: 12, weight: .medium))
                .frame(minWidth: 51, alignment: .trailing).foregroundStyle(.secondary)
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
    @Environment(\.windowTint) private var tint
    @Environment(\.isEnabled) private var enabled
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .medium))
            .foregroundStyle(active ? tint.onFill : Color.secondary)
            .frame(width: 27, height: 27)
            .background(active ? tint.fill : Color.primary.opacity(0.055), in: Circle())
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

struct MiniLayout: View {
    @Environment(\.windowTint) private var tint
    var frames: [CGRect]
    var active: Int? = nil
    var dark = false

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ForEach(frames.indices, id: \.self) { i in
                let item = frames[i]
                let color =
                    active == i
                    ? tint.fill : (dark ? Color.white.opacity(0.32) : Color.primary.opacity(0.18))
                RoundedRectangle(cornerRadius: min(4, size.width / 11), style: .continuous)
                    .fill(color)
                    .frame(
                        width: max(1, item.width * size.width - 2), height: max(1, item.height * size.height - 2)
                    )
                    .position(x: item.midX * size.width, y: item.midY * size.height)
            }
        }
    }

    static func units(_ tiles: [Tile]) -> [CGRect] {
        tiles.map {
            let rect = $0.frame(CGRect(x: 0, y: 0, width: 600, height: 300), gap: 0)
            return CGRect(
                x: rect.minX / 600, y: rect.minY / 300, width: rect.width / 600, height: rect.height / 300)
        }
    }
}
