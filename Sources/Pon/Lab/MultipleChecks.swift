#if DEBUG || PON_LAB
    import AppKit
    import PonLayout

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
                return titles.count == 6 && Set(titles).count == 2 && titles.allSatisfy { $0.contains("PonNotes") }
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
            controller.interrupt()
            for window in others {
                if let element = window.element {
                    AXUIElementSetAttributeValue(element, "AXMinimized" as CFString, kCFBooleanTrue)
                }
            }
        }
    }
#endif
