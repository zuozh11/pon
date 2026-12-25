import AppKit
import PonLayout

@MainActor
final class PonCanvas: NSView {
    var smokeOnly = false
    private(set) var elapsed: TimeInterval = 0
    private var vertical = true
    private(set) var sample = PonMotion(elapsed: 0)

    func display(_ elapsed: TimeInterval, vertical: Bool) {
        self.elapsed = elapsed
        sample = PonMotion(elapsed: elapsed)
        self.vertical = vertical
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        if !vertical { context.rotate(by: -.pi / 2) }
        context.scaleBy(x: 1, y: -1)
        PonDrawing.draw(in: context, sample: sample, elapsed: elapsed, smokeOnly: smokeOnly)
        context.restoreGState()
    }
}

extension VisibleSplit {
    /// A T shares one grip, but contact starts on the moving row.
    func approachPair(for source: WindowTarget) -> VisibleSplit {
        guard targets.count == 3, seam.frames.count == 3,
            let i = targets.firstIndex(of: source)
        else { return self }
        let peer = seam.split == 1 ? 0 : 2
        guard i != peer else { return self }
        let a = min(i, peer)
        let b = max(i, peer)
        guard
            let pair = SplitSeam(
                seam.frames[a], seam.frames[b], allowUnequal: true,
                previewLimit: PonApproach.range),
            pair.vertical == seam.vertical
        else { return self }
        let band = widerCovers.isEmpty ? nil : pair.bandBesideCover(widerCovers)
        return VisibleSplit(seam: pair, targets: [targets[a], targets[b]], region: band ?? pair.strip)
    }
}
