import SwiftUI

extension Preferences {
    var studioKeycaps: [String] {
        DragModifier.allCases.filter(dragModifiers.contains).map(\.symbol)
    }
}

/// Keys have stable identities. For example, Command stays held while Tab is
/// tapped several times. No keyboard observer is attached to a demonstration.
struct StudioKeystrokes: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 4) {
            // Inserting animated keycaps while the enclosing scroll view relayouts
            // can restart AppKit's drag-region calculation in the same display cycle.
            ForEach(keys, id: \.self) { key in
                let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                Text(verbatim: key)
                    .font(.system(size: key.count == 1 ? 17 : 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .frame(minWidth: 32, minHeight: 30)
                    .background(
                        LinearGradient(
                            colors: [Color(white: 0.20), Color(white: 0.07)],
                            startPoint: .top, endPoint: .bottom), in: shape
                    )
                    .overlay(shape.strokeBorder(.white.opacity(0.32), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.50), radius: 0, y: 1.5)
                    .shadow(color: .black.opacity(0.32), radius: 4, y: 2)
            }
        }
        .padding(.bottom, 10)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
