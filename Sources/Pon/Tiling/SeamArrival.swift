import AppKit
import PonLayout

extension SplitSeam {
    // The shared strip uses the narrowest gap. Only a short arm of a T
    // can be farther from its peer than that strip indicates.
    func contactGap(at index: Int) -> CGFloat {
        guard frames.count == 3 else { return gap }
        let long = split == 1 ? 0 : 2
        guard index != long else { return gap }
        let a = frames[min(index, long)], b = frames[max(index, long)]
        return vertical ? b.minX - a.maxX : b.minY - a.maxY
    }
}

/// Keep a contact through small changes to the gap. Separating and rejoining
/// the same pair during one drag can start a new animation.
@MainActor
struct SeamArrival {
    nonisolated static let disconnectDelay: TimeInterval = 0.06

    struct Pair: Hashable {
        let targets: [WindowTarget]
        let vertical: Bool
        let split: Int

        @MainActor init(_ match: VisibleSplit) {
            targets = match.targets
            vertical = match.seam.vertical
            split = match.seam.split
        }
    }

    // A T can gain or lose a row while the two windows facing each
    // other stay in contact. Preserve state only if both sides still share a peer.
    static func continuous(_ a: Pair, _ b: Pair) -> Bool {
        a.vertical == b.vertical &&
            a.targets.prefix(a.split).contains(where: b.targets.prefix(b.split).contains) &&
            a.targets.dropFirst(a.split).contains(where: b.targets.dropFirst(b.split).contains)
    }

    func canShowGrip(_ split: VisibleSplit, connected: VisibleSplit?) -> Bool {
        // An estimate may move an existing grip, never start a new one.
        guard let contact, apartSince == nil, let connected else { return false }
        let next = Pair(split)
        return Self.continuous(contact, next) && Self.continuous(Pair(connected), next)
    }

    enum Edge: Hashable {
        case left, right, top, bottom

        @MainActor init(_ split: VisibleSplit, source: WindowTarget) {
            let first = split.targets.prefix(split.seam.split).contains(source)
            self = split.seam.vertical ? (first ? .right : .left) : (first ? .bottom : .top)
        }
    }

    enum Action { case hide, wait, verify, show, celebrate }
    private var contact: Pair?
    private var apartSince: TimeInterval?
    private var checkingDeparture = false

    init(original: VisibleSplit?) {
        contact = original.map(Pair.init)
    }

    mutating func update(
        _ split: VisibleSplit?, measured: Bool, now: TimeInterval = CACurrentMediaTime()
    ) -> Action {
        // macOS can hold a flush edge while the pointer travels past it.
        // An estimate may request one measurement. It can neither break a
        // measured contact nor re-arm a burst, even across many samples.
        if !measured, let contact, apartSince == nil {
            if let split, Self.continuous(contact, Pair(split)) {
                checkingDeparture = false
                return .wait
            }
            guard !checkingDeparture else { return .wait }
            checkingDeparture = true
            return .verify
        }
        guard measured else { return .hide }
        checkingDeparture = false
        guard let split else {
            if contact != nil, apartSince == nil { apartSince = now }
            return .hide
        }
        if let apartSince, now - apartSince >= Self.disconnectDelay { contact = nil }
        apartSince = nil
        let pair = Pair(split)
        defer { contact = pair }
        if let previous = contact, Self.continuous(previous, pair) { return .show }
        return .celebrate
    }

    // A superseded anchor can prove departure. Known historical frames
    // cannot rearm a contact, even when their geometry is still useful.
    mutating func observe(_ split: VisibleSplit?, use: NativeHintClock.Use, now: TimeInterval) -> Action {
        guard use == .anchor, split == nil else { return .wait }
        return update(nil, measured: true, now: now)
    }

    mutating func confirmDeparture() {
        guard checkingDeparture else { return }
        checkingDeparture = false
        apartSince = CACurrentMediaTime()
    }

    mutating func retryDeparture() { checkingDeparture = false }
}
