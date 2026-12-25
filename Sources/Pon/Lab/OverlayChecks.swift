#if DEBUG || PON_LAB
    import AppKit
    import PonLayout

    extension LiveChecks {
        /// This mode saves only Pon! NSViews. Both candidate sets are limited
        /// to our purpose-built fixture bundles. Never capture an entire display.
        func verifyOverlays(_ first: Window, _ second: Window, root: URL) async throws {
            guard let a = first.target, let b = second.target else { return check(false, "missing fixture IDs") }
            settings.options.grid = true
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
            let trials = CommandLine.arguments.contains("--stress-resize") ? 36 : 1
            for i in 0..<trials {
                if trials > 1 { print("Reversal round", i + 1) }
                send(.leftMouseDown, center)
                send(.leftMouseDragged, point)
                await pause(96)
                try await save("grid") { $0.contentView is ResizeRegionPreviewView && $0.ignoresMouseEvents }
                _ = hub.drag.escape()
                send(.leftMouseUp, point)
                check(
                    await within { first.frame == start && a.currentFrame == start },
                    "Escape restores move before resize")
                let corner = CGPoint(x: start.minX + 56, y: start.minY + 64)
                let expanded = CGPoint(x: corner.x - 37, y: corner.y - 45)
                let contracted = CGPoint(x: corner.x + 72, y: corner.y + 62)
                let expected = CGRect(
                    x: start.minX + 72, y: start.minY + 62, width: start.width - 72, height: start.height - 62)
                let outward = CGRect(
                    x: start.minX - 37, y: start.minY - 45, width: start.width + 37, height: start.height + 45)
                let accepted = !send(.leftMouseDown, corner)
                // A direct event has no tap proxy to deliver the native down.
                // Check the handoff here, as in mouseChecks. The system-input
                // fixture exercises the actual AppKit resize.
                var nativeDown: CGPoint?
                let forwarded = send(.leftMouseDragged, expanded) { event in
                    if event.type == .leftMouseDown && !event.flags.contains(.maskControl) {
                        nativeDown = event.location
                    }
                }
                if trials == 1, let nativeDown {
                    let released = send(.leftMouseUp, expanded)
                    check(
                        accepted && forwarded && released && start.contains(nativeDown)
                            && nativeDown.x <= start.minX + 6 && nativeDown.y <= start.minY + 6,
                        "top-left resize handed to native grip")
                    continue
                }
                let firstLeg = await within(125) { first.frame == outward }
                if !firstLeg {
                    print("first resize leg", String(describing: first.frame), String(describing: a.currentFrame))
                }
                check(accepted && firstLeg, "start top-left resize before reversing")
                send(.leftMouseDragged, contracted)
                func aligned(_ window: NSWindow) -> Bool {
                    guard let v = window.contentView as? ResizeRegionPreviewView, let region = v.windowRegion else {
                        return false
                    }
                    let canvas = flip(window.frame)
                    return window.ignoresMouseEvents && first.frame == expected
                        && region.offsetBy(dx: canvas.minX, dy: canvas.minY) == expected
                        && v.target.column == .start
                        && v.target.row == .start
                }
                let alignedNow = await within(140) { NSApp.windows.contains(where: aligned) }
                if !alignedNow {
                    print(
                        "GRID accepted=\(accepted) expanded=\(firstLeg) active=\(hub.drag.active) measured=\(String(describing:first.frame)) expected=\(expected)"
                    )
                    for window in NSApp.windows {
                        if let grid = window.contentView as? ResizeRegionPreviewView {
                            print(
                                "GRID canvas=\(flip(window.frame)) region=\(String(describing:grid.windowRegion)) target=\(grid.target)"
                            )
                        }
                    }
                }
                await pause(38)
                try await save("grid-reversal", filter: aligned)
                _ = hub.drag.escape()
                send(.leftMouseUp, contracted)
                check(
                    await within { first.frame == start && a.currentFrame == start },
                    "Escape restores reversed corner")
            }
            if trials > 1 {
                let app = SystemWindow.application(first.pid)
                check(
                    attribute(app, "AXEnhancedUserInterface") as? Bool == true,
                    "enhanced accessibility restored after repeated cancellations")
                return
            }
            if #available(macOS 14, *), CommandLine.arguments.contains("--preview-fixtures") {
                settings.options.thumbnails = CGPreflightScreenCaptureAccess()
            }
            hub.tiling.sync()
            let edge = CGPoint(x: full.minX + 1, y: full.midY)
            send(.leftMouseDown, center)
            send(.leftMouseDragged, edge)
            // Simulated presses have no physical button state. Check after
            // the 220 ms dwell but before lost-release recovery.
            await pause(265)
            try await save("edge") { $0 === self.hub.tiling.hud.preview && $0.ignoresMouseEvents }
            check(
                SystemWindow.frontmost() == a && second.frame == other,
                "edge preview did not activate another window")
            _ = hub.drag.escape()
            send(.leftMouseUp, edge)
            check(
                await within { first.frame == start && a.currentFrame == start },
                "edge cancellation restores fixture")
            await pause(180)
            send(.leftMouseDown, center)
            send(.leftMouseDragged, point)
            guard let model = await openPresets() else { return check(false, "missing preset trigger") }
            let cell = model.cells[5].rect.applying(.init(scaleX: model.scale, y: model.scale))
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
            for appearance in [Appearance.light, .dark] {
                let picker = hub.tiling.companion
                picker.options.appearance = appearance
                picker.options.thumbnails = false
                picker.prepare([Tile.tr.frame(area), Tile.br.frame(area)], excluding: first, screen: full)
                picker.show(afterPlacingAt: left) { _, _, _, _, done in done(false) }
                _ = picker.handle(code: 48, shift: false)
                await pause(215)
                try await save(appearance == .light ? "dayChoice" : "nightChoice") {
                    String(describing: type(of: $0)) == "ChoicePanel" && !$0.ignoresMouseEvents
                }
                picker.close()
            }
            first.apply(left)
            second.apply(right)
            a.focus()
            _ = await within { a.currentFrame == left && b.currentFrame == right }
            CGWarpMouseCursorPosition(CGPoint(x: right.minX + 18, y: right.midY))
            hub.tiling.divider.moved()
            await pause(235)
            let grip = hub.tiling.divider.gripPanel
            check(grip.isVisible && grip.ignoresMouseEvents, "approach shows grip without taking clicks")
            let inside = CGPoint(x: right.minX - 1, y: right.midY)
            CGWarpMouseCursorPosition(inside)
            hub.tiling.divider.moved()
            await pause(235)
            try await save("grip") {
                $0 === self.hub.tiling.divider.gripPanel && !$0.ignoresMouseEvents
            }
            // Both sides are outside the painted 7 pt bar. Verify WindowServer
            // routing before delivering a local press to the fixture panel only.
            for x in [left.maxX + 1, inside.x] {
                let point = NSPoint(x: x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - inside.y)
                check(
                    NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == grip.windowNumber,
                    "gap edge belongs to linked grip")
            }
            if let down = CGEvent(
                mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: inside, mouseButton: .left),
                let event = NSEvent(cgEvent: down)
            {
                grip.contentView?.mouseDown(with: event)
                check(hub.tiling.divider.cancelHandleDrag(), "gap press starts linked resize")
            }
            hub.tiling.divider.hide()
            CGWarpMouseCursorPosition(left.center)
            send(.leftMouseDown, left.center)
            send(.leftMouseDragged, right.center)
            await pause(285)
            try await save("swap") {
                $0.ignoresMouseEvents && $0.contentView is ExchangeBadge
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
