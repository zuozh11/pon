import AppKit
import PonLayout
@preconcurrency import ScreenCaptureKit

/// A one-shot, target-only still. Never shown during tracking. The original
/// gaps stay transparent and the tiles never follow the requested resize.
@MainActor
final class SeamHandoff {
    struct Group: Sendable {
        let targets: [WindowTarget]
        let frames: [CGRect]
        let display: CGDirectDisplayID
        let bounds: CGRect
        let scale: CGFloat
        // Keep the original rectangles for AX / SCK identity. The display
        // capture and its overlay share the same clipped coordinate space.
        var visibleFrames: [CGRect] { frames.map { $0.intersection(bounds) } }
        var canvas: CGRect { frames.reduce(CGRect.null) { $0.union($1) }.intersection(bounds) }
        var source: CGRect { canvas.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }

        var valid: Bool {
            (2...3).contains(targets.count) && frames.count == targets.count
                && Set(targets).count == targets.count
                && targets.allSatisfy { $0.pid > 0 && $0.pid != getpid() && $0.number != 0 }
                && frames.enumerated().allSatisfy { i, frame in
                    frame.isUsable && frame.integral == frame && frame.intersection(bounds).isUsable
                        && !frames.prefix(i).contains(where: { $0.intersects(frame) })
                }
        }

        func exposed(_ rows: [[String: Any]], ignoring overlays: Set<CGWindowID>) -> Bool {
            guard valid else { return false }
            let visible = visibleFrames
            var remaining = Set(targets.indices)
            for row in rows {
                guard let layer = row["kCGWindowLayer"] as? Int, layer >= 0,
                    layer != Int(CGWindowLevelForKey(.cursorWindow)),
                    let id = row["kCGWindowNumber"] as? CGWindowID, !overlays.contains(id),
                    let rect = row["kCGWindowBounds"] as? NSDictionary,
                    let frame = CGRect(dictionaryRepresentation: rect),
                    (row["kCGWindowAlpha"] as? NSNumber)?.doubleValue != 0
                else { continue }
                guard let i = remaining.first(where: { visible[$0].intersects(frame) }) else { continue }
                guard layer == 0, targets[i].number == id, targets[i].pid == row["kCGWindowOwnerPID"] as? pid_t,
                    frames[i] == frame, (row["kCGWindowAlpha"] as? NSNumber)?.doubleValue == 1,
                    let sharing = row["kCGWindowSharingState"] as? Int, sharing != 0
                else { return false }
                remaining.remove(i)
                if remaining.isEmpty { return true }
            }
            return false
        }

        func pixels(_ frame: CGRect) -> CGRect {
            let rect = frame.intersection(bounds)
            return CGRect(
                x: (rect.minX - canvas.minX) * scale, y: (rect.minY - canvas.minY) * scale,
                width: rect.width * scale, height: rect.height * scale)
        }

        @available(macOS 14, *)
        func capture(ignoring overlays: Set<CGWindowID>) async -> [CGImage]? {
            guard !Task.isCancelled, CGPreflightScreenCaptureAccess(), visible(ignoring: overlays),
                let content = try? await SCShareableContent.excludingDesktopWindows(
                    true, onScreenWindowsOnly: true),
                let screen = content.displays.first(where: { $0.displayID == display && $0.frame == bounds })
            else { return nil }
            let selected = targets.enumerated().compactMap { i, target in
                content.windows.first {
                    $0.windowID == target.number && $0.owningApplication?.processID == target.pid
                        && $0.isOnScreen && $0.windowLayer == 0 && $0.frame == frames[i]
                }
            }
            guard selected.count == targets.count, !Task.isCancelled else { return nil }
            let filter = SCContentFilter(display: screen, including: selected)
            let config = SCStreamConfiguration()
            if #available(macOS 14.2, *) {
                filter.includeMenuBar = false
                config.includeChildWindows = false
            }
            config.sourceRect = source
            config.width = Int(canvas.width * scale)
            config.height = Int(canvas.height * scale)
            config.showsCursor = false
            config.ignoreShadowsDisplay = true
            config.scalesToFit = false
            // Keep the clear default: SCStreamConfiguration does not retain backgroundColor.
            guard
                let image = try? await SCScreenshotManager.captureImage(
                    contentFilter: filter, configuration: config),
                !Task.isCancelled, image.width == config.width, image.height == config.height,
                visible(ignoring: overlays)
            else { return nil }
            var images: [CGImage] = []
            for frame in frames {
                let rect = pixels(frame)
                guard let tile = image.cropping(to: rect), tile.width == Int(rect.width),
                    tile.height == Int(rect.height), Self.hasContent(tile)
                else { return nil }
                images.append(tile)
            }
            return images
        }

        func visible(ignoring overlays: Set<CGWindowID>) -> Bool {
            guard
                let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
                    as? [[String: Any]]
            else { return false }
            return exposed(rows, ignoring: overlays)
        }

        static func hasContent(_ image: CGImage) -> Bool {
            let n = 32
            guard
                let context = CGContext(
                    data: nil, width: n, height: n, bitsPerComponent: 8,
                    bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                let bytes = context.data?.assumingMemoryBound(to: UInt8.self)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            var low = 765
            var high = 0
            for i in 1..<(n - 1) {
                for j in 1..<(n - 1) {
                    let p = (i * n + j) * 4
                    guard bytes[p + 3] >= 224 else { return false }
                    let value = Int(bytes[p]) + Int(bytes[p + 1]) + Int(bytes[p + 2])
                    low = min(low, value)
                    high = max(high, value)
                }
            }
            return high - low > 12
        }
    }

    private let group: Group
    private var task: Task<Void, Never>?
    private var images: [CGImage]?
    private(set) var panel: Overlay?

    init?(split: VisibleSplit, grip: NSPanel, guide: NSPanel) {
        guard #available(macOS 14, *), let screen = NSScreen.at(split.region.center) else { return nil }
        let group = Group(
            targets: split.targets, frames: split.seam.frames, display: screen.displayID,
            bounds: flip(screen.frame), scale: screen.backingScaleFactor)
        guard group.valid else { return nil }
        self.group = group
        let overlays = Self.overlays(grip, guide)
        task = Task { [weak self] in
            let images = await group.capture(ignoring: overlays)
            guard !Task.isCancelled else { return }
            self?.images = images
        }
    }

    private static func overlays(_ grip: NSPanel, _ guide: NSPanel) -> Set<CGWindowID> {
        Set(
            NSApp.windows.compactMap {
                guard $0 === grip || $0 === guide || ($0.isVisible && $0.ignoresMouseEvents) else { return nil }
                return CGWindowID(exactly: $0.windowNumber)
            })
    }

    func present(grip: NSPanel, guide: NSPanel) {
        task?.cancel()
        task = nil
        defer { images = nil }
        guard let images, CGPreflightScreenCaptureAccess(),
            NSScreen.screens.contains(where: {
                $0.displayID == group.display && flip($0.frame) == group.bounds
                    && $0.backingScaleFactor == group.scale
            }),
            group.visible(ignoring: Self.overlays(grip, guide))
        else { return }
        let view = NSView(frame: CGRect(origin: .zero, size: group.canvas.size))
        view.wantsLayer = true
        let cover = Overlay(view, level: NSWindow.Level.normal.rawValue)
        cover.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        cover.sharingType = .none
        cover.setFrame(flip(group.canvas), display: false)
        guard flip(cover.frame) == group.canvas, let root = view.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (frame, image) in zip(group.visibleFrames, images) {
            let tile = CALayer()
            tile.frame = CGRect(
                x: frame.minX - group.canvas.minX, y: group.canvas.maxY - frame.maxY,
                width: frame.width, height: frame.height)
            tile.contentsScale = group.scale
            tile.contentsGravity = .center
            tile.contents = image
            root.addSublayer(tile)
        }
        CATransaction.commit()
        cover.orderFrontRegardless()
        cover.displayIfNeeded()
        CATransaction.flush()
        panel = cover
    }

    func hide() {
        task?.cancel()
        task = nil
        images = nil
        panel?.orderOut(nil)
        panel?.contentView?.layer?.sublayers = nil
        panel = nil
    }
}
