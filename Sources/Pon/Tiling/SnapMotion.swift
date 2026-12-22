import Foundation

// The highlighted destination should clear as the real window reaches it.
enum SnapMotion {
    static let steps: [Double] = [0.12, 0.46, 0.79, 0.96, 1]
    static let interval = 1.0 / 60
    static let duration = Double(steps.count - 1) * interval
}
