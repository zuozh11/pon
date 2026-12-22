import SwiftUI

/// Chapters drive both the table of contents and the film, so picking a
/// particular demonstration lands on precisely its portion of the timeline.
enum OverviewLesson: Int, CaseIterable {
    case handle, edges, island
    case focus, quick, depth
    case move, resize, grid

    static let chapters: [Pane] = [.snap, .mission, .motion]

    var destination: Pane {
        switch self {
        case .move, .resize, .grid: .motion
        case .handle, .edges, .island: .snap
        case .focus, .quick, .depth: .mission
        }
    }

    var seconds: TimeInterval {
        switch self {
        case .move, .resize, .grid: 3.25
        case .focus, .quick: 4
        case .handle, .edges, .island: demoTopic.seconds
        case .depth: 4.5
        }
    }

    var stillFrame: Double {
        switch self {
        case .handle: 0.8
        case .edges: 1
        case .island: 0.46
        default: 0.55
        }
    }

    var offset: TimeInterval { Self.allCases.prefix(rawValue).reduce(0) { $0 + $1.seconds } }
    static let duration = allCases.reduce(0) { $0 + $1.seconds }
    var next: Self? { .init(rawValue: rawValue + 1) }

    var name: String {
        switch self {
        case .move: L10n.text("settings.tour.move")
        case .resize: L10n.text("settings.tour.resize")
        case .grid: L10n.text("settings.tour.grid")
        case .handle: L10n.text("settings.tour.handle")
        case .edges: L10n.text("settings.tour.edges")
        case .island: L10n.text("settings.tour.island")
        case .focus: L10n.text("settings.tour.focus")
        case .quick: L10n.text("settings.tour.quick")
        case .depth: L10n.text("settings.tour.depth")
        }
    }

    var detail: String {
        switch self {
        case .move: L10n.text("settings.tour.move.detail")
        case .resize: L10n.text("settings.tour.resize.detail")
        case .grid: L10n.text("settings.tour.grid.detail")
        case .handle: L10n.text("settings.tour.handle.detail")
        case .edges: L10n.text("settings.tour.edges.detail")
        case .island: L10n.text("settings.tour.island.detail")
        case .focus: L10n.text("settings.tour.focus.detail")
        case .quick: L10n.text("settings.tour.quick.detail")
        case .depth: L10n.text("settings.tour.depth.detail")
        }
    }

    /// All changes apply to the example only. The user's modifier, tint, split
    /// gap and zone size still drive the film.
    func example(_ preferences: Preferences) -> Preferences {
        var options = preferences
        options.grid = true
        options.edge = true
        options.divider = true
        options.islandMode = .assisted
        options.smartFocus = true
        options.commandTab = true
        options.smartQuickSwitch = true
        options.appIcons = true
        options.blueSelection = true
        options.depthStrength = 1
        return options
    }

    private var demoTopic: WindowDemo.Topic {
        switch self {
        case .move, .resize: .keys
        case .grid: .grid
        case .handle: .handle
        case .edges: .edges
        case .island: .island
        case .focus: .focus
        case .quick: .quick
        case .depth: .depth
        }
    }

    func frame(at fraction: Double, options: Preferences, heightScale: CGFloat = 1) -> StudioScene {
        let t = min(1, max(0, fraction))
        if self == .resize {
            return .playback(.motion, at: 0.42 + t * 0.58, options: options)
        }
        // Only show the covered-window path in the tour.
        let time = self == .quick ? 0.5 + min(1, t * 1.25) * 0.5 : t
        let demo = WindowDemo(topic: demoTopic, options: options)
        var scene = demo.frame(time, heightScale: heightScale).scene
        scene.keys = demo.keys(at: time, scene: scene)
        return scene
    }

    /// Leave the last frame in place when the user takes over.
    func practice(_ options: Preferences) -> StudioScene {
        var result = frame(at: 1, options: options)
        result.pointer = nil
        result.zone = nil
        result.pressed = false
        result.keys = []
        return result
    }
}
