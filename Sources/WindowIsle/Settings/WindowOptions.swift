extension Preferences {
    enum DragMode { case off, move, tile }
    enum SwitchMode { case system, recent, covered }
    enum IslandMode { case off, single, choose, automatic }

    // Leave dormant choices intact when a parent is switched off.
    var dragMode: DragMode {
        get { controlDrag ? (controlSnap ? .tile : .move) : .off }
        set {
            controlDrag = newValue != .off
            if controlDrag { controlSnap = newValue == .tile }
        }
    }

    var switchMode: SwitchMode {
        get { commandTab ? (smartQuickSwitch ? .covered : .recent) : .system }
        set {
            commandTab = newValue != .system
            if commandTab { smartQuickSwitch = newValue == .covered }
        }
    }

    var islandMode: IslandMode {
        get {
            guard quickIsland else { return .off }
            guard companions else { return .single }
            return autoFill ? .automatic : .choose
        }
        set {
            quickIsland = newValue != .off
            guard quickIsland else { return }
            companions = newValue != .single
            if companions { autoFill = newValue == .automatic }
        }
    }
}
