#if DEBUG || ISLE_LAB
    import AppKit

    extension LiveChecks {
        func verifyMultiple(_ first: Window, _ second: Window) async {
            let others = WindowTarget.visible().compactMap { target, _ -> Window? in
                guard target.pid == first.pid, target != first.target, let ax = target.axElement() else {
                    return nil
                }
                return Window(element: ax)
            }
            guard others.count == 2, let a = first.target, let b = second.target, let c = others[0].target,
                let d = others[1].target
            else { return check(false, "need four fixture windows") }
            let all = [first, second] + others
            let originals = [start, other, start.offsetBy(dx: 105, dy: 126), other.offsetBy(dx: -145, dy: 177)]
            let frames = [Tile.tl, .tr, .bl, .br].map { $0.frame(area) }
            let controller = hub.tiling
            let placement = controller.placement
            let picker = controller.companion
            func matches(_ frames: [CGRect]) -> Bool {
                zip(all, frames).allSatisfy { window, frame in
                    window.frame == frame && window.target?.currentFrame == frame
                }
            }
            for (window, original) in zip(all, originals) { window.apply(original) }
            a.focus()
            check(await within { matches(originals) }, "four real windows ready")
            func prepare() {
                controller.interrupt()
                first.apply(frames[0])
                placement.record(first, before: start, after: frames[0], title: "分屏补位")
                picker.recents = [b, c, d]
                picker.prepare(Array(frames.dropFirst()), excluding: first, screen: full)
                picker.show(afterPlacingAt: frames[0]) { other, target, before, slot, done in
                    placement.placeSelection(other, target: target, original: before, at: slot, completion: done)
                }
            }
            prepare()
            let t = CACurrentMediaTime()
            let one = picker.handle(code: 36, shift: false)
            let two = picker.handle(code: 36, shift: false)
            let delta = (CACurrentMediaTime() - t) * 1000
            let placed = await within(1900) { matches(frames) }
            check(
                placed && one && two && !picker.active,
                "two selections in one turn plus final auto-fill, \(Int(delta))ms")
            check(placement.history.last?.changes.count == 4, "all four changes in one history step")
            let cancelledHidden = !controller.escape() && !placement.correcting
            second.apply(other)
            await pause(560)
            check(
                cancelledHidden && second.frame == other,
                "Esc cancels hidden corrections without stealing application Esc")
            second.apply(frames[1])
            _ = await within { matches(frames) }
            placement.undo()
            check(await within { matches(originals) }, "one undo restores all four")
            prepare()
            let disambiguated = await within(1200) {
                let titles = NSApp.windows.filter { $0.isVisible }.flatMap { window in
                    window.contentView?.subviews.compactMap { view -> String? in
                        guard let button = view as? NSButton,
                            [Int(c.number), Int(d.number)].contains(button.tag)
                        else { return nil }
                        return button.toolTip
                    } ?? []
                }
                return titles.count == 6 && Set(titles).count == 2 && titles.allSatisfy { $0.contains("IsleNotes") }
            }
            check(disambiguated, "two same-app titles remain distinct in all three slots without thumbnails")
            let reverse = picker.handle(code: 48, shift: true)
            let change = picker.handle(code: 125, shift: false)
            let submit = picker.handle(code: 36, shift: false)
            let filled = await within { others[1].frame == frames[2] }
            check(
                reverse && change && submit && filled && picker.visible,
                "Shift-Tab, down, return fills the requested quadrant only")
            let stop = controller.escape()
            others[1].apply(originals[3])
            await pause(560)
            check(
                stop && !picker.visible && !placement.correcting && others[1].frame == originals[3],
                "Esc cancels visible picker and all pending corrections")

            controller.interrupt()
            for (window, original) in zip(all, originals) { window.apply(original) }
            a.focus()
            check(
                await within {
                    matches(originals) && SystemWindow.frontmost() == a
                        && WindowTarget.visible().first(where: { $0.frame.contains(start.center) })?.target == a
                }, "drag source is frontmost at its center")
            let choices = zip([a, b, c, d], frames).compactMap { target, rect -> SavedLayout.Candidate? in
                guard let app = target.owner, let bundle = app.bundleIdentifier, let name = app.localizedName else {
                    return nil
                }
                return .init(id: target, name: name, bundle: bundle, rect: rect)
            }
            settings.library.save(name: "整理素材", choices: choices, area: area, spacing: 10)
            let point = CGPoint(x: start.midX + 48, y: start.midY + 28)
            let island = Island.near(point, in: area, favorites: 1)
            guard let cell = island.shelf.first else { return check(false, "no room for favorites") }
            let favorite = CGPoint(
                x: island.frame.minX + cell.midX * island.scale,
                y: island.frame.minY + cell.midY * island.scale)
            func preview() -> Bool {
                let began = !send(.leftMouseDown, start.center)
                send(.leftMouseDragged, point)
                shake(at: point)
                let opened = controller.previewing
                let ready = controller.hud.picker.favorites.count == 1 && controller.hud.picker.chosen == nil
                send(.leftMouseDragged, favorite)
                return began && opened && ready
                    && controller.hud.picker.chosen == settings.library.layouts.first?.id
            }
            let offered = preview()
            await pause(70)
            check(
                offered && second.frame == other && others[0].frame == originals[2]
                    && others[1].frame == originals[3],
                "favorite shelf matches without moving any candidate during hover")
            send(.leftMouseUp, favorite)
            check(
                await within { matches(frames) } && placement.history.last?.changes.count == 4,
                "dragging to a saved layout restores all exact members including same-app windows")
            placement.undo()
            check(await within { matches(originals) }, "favorite undo includes the source's pre-drag frame")
            a.focus()
            _ = await within { SystemWindow.frontmost() == a }
            let seen = preview()
            let altered = originals[2].offsetBy(dx: 35, dy: -20)
            others[0].apply(altered)
            _ = await within(180) { c.currentFrame == altered }
            send(.leftMouseUp, favorite)
            await pause(220)
            check(
                seen && matches([start, other, altered, originals[3]])
                    && settings.library.message == L10n.text("app.layout.canceled"),
                "a changed member cancels the drop without substituting its sibling")
            if let layout = settings.library.layouts.first { settings.library.remove(layout.id) }
            controller.interrupt()
            for window in others {
                AXUIElementSetAttributeValue(window.element, "AXMinimized" as CFString, kCFBooleanTrue)
            }
            let left = Tile.left.frame(area)
            let right = Tile.right.frame(area)
            first.apply(left)
            second.apply(right)
            placement.record(first, before: start, after: left, title: "分屏")
            placement.record(second, before: other, after: right, title: "分屏")
            a.focus()
            b.focus()
            _ = await within {
                a.currentFrame == left && b.currentFrame == right && c.currentFrame == nil && d.currentFrame == nil
            }
            await pause(350)
            settings.options.linkedControlResize = true
            controller.sync()
            let grip = CGPoint(x: left.maxX - 29, y: left.midY)
            let dragTo = CGPoint(x: grip.x + 70, y: grip.y)
            let began = !send(.leftMouseDown, grip)
            let held = !send(.leftMouseDragged, dragTo)
            let moved = await within(240) { first.frame != left && second.frame != right }
            hub.drag.end()
            let known = first.frame.flatMap { placement.slot(first, at: $0) }
            check(
                began && held && moved && known?.original == start && placement.history.last?.changes.count == 2,
                "interrupted linked resize retains original size and a single paired undo")
            _ = await within { first.frame == a.currentFrame && second.frame == b.currentFrame }
            placement.undo()
            check(await within { first.frame == left && second.frame == right }, "interrupted resize undo")
            _ = await within { a.currentFrame == left && b.currentFrame == right }
            send(.leftMouseDown, grip)
            send(.leftMouseDragged, dragTo)
            _ = await within(240) { first.frame != left }
            let escape = hub.drag.escape()
            send(.leftMouseUp, dragTo)
            check(
                escape && first.frame == left && second.frame == right && placement.history.last?.title == "分屏",
                "cancelled linked resize restores frames without an extra undo entry")
        }
    }
#endif
