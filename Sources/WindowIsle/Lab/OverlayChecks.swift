#if DEBUG || ISLE_LAB
    import AppKit

    extension LiveChecks {
        /// This mode saves only WindowIsle NSViews. Both candidate sets are limited
        /// to our purpose-built fixture bundles. Never capture an entire display.
        func verifyOverlays(_ first: Window, _ second: Window, root: URL) async throws {
            guard let a = first.target, let b = second.target else { return check(false, "missing fixture IDs") }
            let folder = root.appendingPathComponent("overlays")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let left = Tile.left.frame(area)
            let right = Tile.right.frame(area)
            func save(_ id: String, filter: (NSWindow) -> Bool) async throws {
                let panels = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0.02 && filter($0) }
                check(!panels.isEmpty, id + " rendered")
                for (i, window) in panels.enumerated() {
                    print(
                        "panel \(id) \(type(of: window)) size=\(window.frame.size) clickThrough=\(window.ignoresMouseEvents)"
                    )
                    try await Gallery.save(window, as: folder.appendingPathComponent("\(id)-\(i).png"))
                }
            }
            a.focus()
            _ = await within { SystemWindow.frontmost() == a }
            let center = start.center
            let point = CGPoint(x: center.x + 41, y: center.y + 22)
            send(.leftMouseDown, center)
            send(.leftMouseDragged, point)
            await pause(96)
            try await save("grid") { $0.contentView is ResizeRegionPreviewView && $0.ignoresMouseEvents }
            _ = hub.drag.escape()
            send(.leftMouseUp, point)
            _ = await within { first.frame == start && a.currentFrame == start }
            let corner = CGPoint(x: start.minX + 26, y: start.minY + 26)
            let expanded = CGPoint(x: corner.x - 37, y: corner.y - 45)
            let contracted = CGPoint(x: corner.x + 72, y: corner.y + 62)
            send(.leftMouseDown, corner)
            send(.leftMouseDragged, expanded)
            await pause(105)
            send(.leftMouseDragged, contracted)
            await pause(145)
            let expected = CGRect(
                x: start.minX + 72, y: start.minY + 62, width: start.width - 72, height: start.height - 62)
            try await save("grid-reversal") { window in
                guard let v = window.contentView as? ResizeRegionPreviewView, let region = v.windowRegion else {
                    return false
                }
                let canvas = flip(window.frame)
                return window.ignoresMouseEvents && first.frame == expected
                    && region.offsetBy(dx: canvas.minX, dy: canvas.minY) == expected && v.target.column == .start
                    && v.target.row == .start
            }
            _ = hub.drag.escape()
            send(.leftMouseUp, contracted)
            check(
                await within { first.frame == start && a.currentFrame == start }, "Escape restores reversed corner")
            if #available(macOS 14, *), CommandLine.arguments.contains("--preview-fixtures") {
                settings.options.thumbnails = CGPreflightScreenCaptureAccess()
            }
            settings.options.autoFill = false
            hub.tiling.sync()
            let edge = CGPoint(x: full.minX + 1, y: full.midY)
            send(.leftMouseDown, center)
            send(.leftMouseDragged, edge)
            check(hub.tiling.choosePartner(reverse: false), "partner picked")
            await pause(192)
            try await save("partner") {
                $0 is Overlay && $0.level.rawValue == NSWindow.Level.floating.rawValue + 1 && $0.ignoresMouseEvents
            }
            try await save("edge") { $0 === self.hub.tiling.hud.preview && $0.ignoresMouseEvents }
            check(SystemWindow.frontmost() == a && second.frame == other, "partner did not activate")
            _ = hub.drag.escape()
            send(.leftMouseUp, edge)
            _ = await within { first.frame == start && a.currentFrame == start }
            await pause(180)
            send(.leftMouseDown, center)
            send(.leftMouseDragged, point)
            _ = hub.tiling.toggleNearby()
            let model = Island.near(point, in: area)
            let cell = model.cells[0].rect
            let site = CGPoint(x: model.frame.minX + cell.midX, y: model.frame.minY + cell.midY)
            send(.leftMouseDragged, site)
            await pause(182)
            try await save("quick") { $0.contentView is PickerView && $0.ignoresMouseEvents }
            send(.leftMouseUp, site)
            let open = await within(1200) { hub.tiling.companion.visible }
            check(open, "candidate panel visible")
            await pause(720)
            try await save("candidate") {
                String(describing: type(of: $0)) == "ChoicePanel" && !$0.ignoresMouseEvents
            }
            if open {
                _ = hub.tiling.companion.handle(code: 48, shift: false)
                try await save("focused") { String(describing: type(of: $0)) == "ChoicePanel" }
            }
            hub.tiling.interrupt(immediate: true)
            first.apply(left)
            second.apply(right)
            a.focus()
            _ = await within { a.currentFrame == left && b.currentFrame == right }
            CGWarpMouseCursorPosition(CGPoint(x: (left.maxX + right.minX) / 2, y: left.midY))
            hub.tiling.divider.moved()
            await pause(235)
            try await save("grip") {
                $0.frame.width == 28 && $0.frame.height == 84 && !$0.ignoresMouseEvents
            }
            hub.tiling.divider.hide()
            CGWarpMouseCursorPosition(left.center)
            send(.leftMouseDown, left.center)
            send(.leftMouseDragged, right.center)
            await pause(275)
            try await save("swap") {
                $0 === self.hub.tiling.hud.preview && $0.ignoresMouseEvents
                    && $0.contentView?.subviews.contains(where: { $0 is ExchangeBadge && !$0.isHidden }) == true
            }
            _ = hub.drag.escape()
            send(.leftMouseUp, right.center)
            await pause(135)
            first.apply(start)
            second.apply(other)
            b.focus()
            await pause(110)
            a.focus()
            await pause(140)
            CGWarpMouseCursorPosition(center)
            let mission = hub.mission
            settings.options.appIcons = false
            _ = mission.key(48, flags: .maskCommand, repeated: false, now: CACurrentMediaTime())
            guard await within(1300, { mission.navigating && OverviewSnapshot.isPresent() }) else {
                return check(false, "overview unavailable")
            }
            _ = mission.key(124, flags: .maskCommand, repeated: false, now: CACurrentMediaTime())
            await pause(440)
            try await save("overview") {
                String(describing: type(of: $0)) == "OverviewPanel" && $0.ignoresMouseEvents
            }
            _ = mission.key(53, flags: .maskCommand, repeated: false, now: CACurrentMediaTime())
            mission.released([], now: CACurrentMediaTime())
            check(await within(1600) { !mission.switching && !OverviewSnapshot.isPresent() }, "overview dismissed")
        }
    }
#endif
