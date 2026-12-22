import AppKit
import CoreImage
import ImageIO
import PonLayout

/// Only the decoded wallpaper survives an overview. Never sample the desktop or application windows.
@MainActor
final class MissionBackdrop {
    struct Screen {
        let frame: CGRect
        let image: CGImage

        // A native tile may extend a few points past the display. Clip at
        // the canvas, not the tile: its corners, cuts and exit frame stay put.
        func localTile(_ live: CGRect) -> CGRect? {
            guard frame.contains(live.center) else { return nil }
            return live.offsetBy(dx: -frame.minX, dy: -frame.minY)
        }

        // The HUD's flipped layers use a top-left unit rectangle.
        func crop(_ tile: CGRect) -> CGRect {
            let scale = max(frame.width / CGFloat(image.width), frame.height / CGFloat(image.height))
            let w = CGFloat(image.width) * scale
            let h = CGFloat(image.height) * scale
            return CGRect(
                x: (tile.minX + (w - frame.width) / 2) / w,
                y: (tile.minY + (h - frame.height) / 2) / h,
                width: tile.width / w, height: tile.height / h)
        }
    }

    private struct Texture {
        let url: URL
        let size: CGSize
        let modified: Date
        let image: CGImage
    }

    private static var textures: [CGDirectDisplayID: Texture] = [:]
    private var originalFrames: [WindowTarget: CGRect]
    private let order: [WindowTarget]
    private let verifyFrames: Bool
    private var participants: [CGDirectDisplayID: Set<WindowTarget>] = [:]
    // Weights and images can finish after the last thumbnail moved.
    private(set) var revision = 0
    private(set) var blends: [CGDirectDisplayID: [WindowTarget: CGFloat]] = [:]
    private(set) var screens: [CGDirectDisplayID: Screen] = [:]

    func progress(for item: OverviewItem) -> CGFloat {
        guard !item.landed, let origin = originalFrames[item.target] else { return 1 }
        return MissionGeometry.wallpaperProgress(from: origin, live: item.live, to: item.frame)
    }

    // Read application-owned window bounds, not WindowServer's transformed
    // Mission Control thumbnails. Only exact PID/window-number matches qualify.
    nonisolated private static func ownerFrames(_ targets: Set<WindowTarget>) -> [WindowTarget: CGRect] {
        var frames: [WindowTarget: CGRect] = [:]
        for pid in Set(targets.map(\.pid)) where pid != getpid() {
            let root = SystemWindow.application(pid, timeout: 0.035)
            guard let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for window in windows {
                AXUIElementSetMessagingTimeout(window, 0.035)
                guard let target = WindowTarget(window), target.pid == pid, targets.contains(target),
                    let frame = window.frame, frame.isUsable
                else { continue }
                frames[target] = frame
            }
        }
        return frames
    }

    // The first native frame can contain just a subset of the thumbnails.
    // Closing a window or hovering must not rescale the other participants.
    func prepare(on id: CGDirectDisplayID, screen: CGRect, items: [OverviewItem], entry: ScreenHistory.Entry?) {
        guard let entry, !items.isEmpty else { return }
        let known = participants[id] ?? []
        guard items.contains(where: { !known.contains($0.target) }) else { return }
        let eligible = [entry.current] + entry.recent
        let targets = known.union(Set(eligible).intersection(items.map(\.target)))
        guard targets.count > 1, targets != known else { return }
        participants[id] = targets
        // Never query our SwiftUI hierarchy from the background AX worker.
        if let local = SettingsWindow.visibleTarget, targets.contains(local),
            let window = SettingsWindow.window(for: local)
        {
            originalFrames[local] = flip(window.frame)
        }
        let missing = targets.subtracting(order)
        let ordered = order.filter(targets.contains) + eligible.filter(missing.contains)
        Task { [weak self, originalFrames, verifyFrames] in
            let (frames, weights) = await Self.resolve(
                ordered: ordered, screen: screen, original: originalFrames, verify: verifyFrames
            ) { [weak self] requested in
                self == nil ? [:] : Self.ownerFrames(requested)
            }
            guard let self, participants[id] == targets else { return }
            for target in targets { self.originalFrames[target] = frames[target] }
            blends[id] = weights
            revision += 1
        }
    }

    nonisolated static func resolve(
        ordered: [WindowTarget], screen: CGRect, original: [WindowTarget: CGRect], verify: Bool,
        read: @Sendable (Set<WindowTarget>) -> [WindowTarget: CGRect]
    ) async -> ([WindowTarget: CGRect], [WindowTarget: CGFloat]) {
        var frames = original
        func weights() -> [WindowTarget: CGFloat] {
            let stack = ordered.compactMap { target in frames[target].map { (target, $0) } }
            return MissionGeometry.wallpaperWeights(stack: stack, screen: screen)
        }
        // A pre-entry poll can capture non-overlapping thumbnails during reversal.
        let targets = Set(ordered)
        if !verify, targets.isSubset(of: frames.keys) {
            let initial = weights()
            if !initial.isEmpty { return (frames, initial) }
        }
        let actual = read(targets)
        frames.merge(actual) { _, new in new }
        let result = weights()
        // One AX timeout must not freeze an apparent tie for the whole session.
        // Only retry missing owners, never a confirmed tie or our own settings.
        let missing = targets.subtracting(actual.keys).filter { $0.pid != getpid() }
        guard result.isEmpty, !missing.isEmpty else { return (frames, result) }
        try? await Task.sleep(for: .milliseconds(60))
        frames.merge(read(missing)) { _, new in new }
        return (frames, weights())
    }

    init(
        stack: [(target: WindowTarget, frame: CGRect)], liveOrder: [WindowTarget], front: WindowTarget?,
        verifyFrames: Bool
    ) {
        self.verifyFrames = verifyFrames
        originalFrames = Dictionary(stack.map { ($0.target, $0.frame) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<WindowTarget>()
        order = ([front].compactMap { $0 } + stack.map(\.target) + liveOrder).filter { seen.insert($0).inserted }
        let displays = NSScreen.screens
        Self.textures = Self.textures.filter { id, _ in displays.contains { $0.displayID == id } }
        for screen in displays {
            let workspace = NSWorkspace.shared
            guard let url = workspace.desktopImageURL(for: screen), url.isFileURL,
                let options = workspace.desktopImageOptions(for: screen),
                options[.imageScaling] as? UInt == NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                options[.allowClipping] as? Bool == true
            else { continue }
            let frame = flip(screen.frame)
            let id = screen.displayID
            let cached = Self.textures[id]
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard self != nil else { return }
                let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate
                let image: CGImage
                if let cached, cached.url == url, cached.size == frame.size, cached.modified == modified {
                    image = cached.image
                } else {
                    guard let decoded = Self.load(url, size: frame.size) else { return }
                    image = decoded
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let modified {
                        Self.textures[id] = Texture(url: url, size: frame.size, modified: modified, image: image)
                    }
                    screens[id] = Screen(frame: frame, image: image)
                    revision += 1
                }
            }
        }
    }

    nonisolated private static let filters = CIContext(options: [.cacheIntermediates: false])

    nonisolated private static func load(_ url: URL, size: CGSize) -> CGImage? {
        // Dynamic wallpaper frames and unknown scale modes cannot be aligned reliably.
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            CGImageSourceGetCount(source) == 1,
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(max(size.width, size.height)),
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
        else { return nil }
        // Filter the full wallpaper once, with clamped edges so adjacent crops have no seams.
        let input = CIImage(cgImage: image)
        let softened = input.clampedToExtent()
            .applyingGaussianBlur(sigma: 2.5)
            .cropped(to: input.extent)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.86])
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.7])
        return filters.createCGImage(softened, from: input.extent)
    }
}
