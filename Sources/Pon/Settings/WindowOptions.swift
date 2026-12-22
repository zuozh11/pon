extension Preferences {
    enum IslandMode { case off, single, assisted }

    // Leave dormant choices intact when a parent is switched off.
    var islandMode: IslandMode {
        get {
            guard quickIsland else { return .off }
            return companions ? .assisted : .single
        }
        set {
            quickIsland = newValue != .off
            guard quickIsland else { return }
            companions = newValue == .assisted
        }
    }
}
