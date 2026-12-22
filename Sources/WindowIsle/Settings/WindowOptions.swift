extension Preferences {
    enum IslandMode { case off, single, choose, automatic }

    // Leave dormant choices intact when a parent is switched off.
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
