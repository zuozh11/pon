#if DEBUG
    import AppKit

    /// Integration harness. Window mutations are restricted to the fixture bundle
    /// identifiers both here and in Preferences.excludes. No screen contents saved.
    @MainActor
    final class LiveChecks {
        private let settings = Settings(defaults: nil)
        private lazy var hub = EventHub(settings: settings)
        private var launched: [NSRunningApplication] = []
        private var failures = 0
        private var checks = 0
        private var area: CGRect = .zero
        private var full: CGRect = .zero
        private var start: CGRect = .zero
        private var other: CGRect = .zero
        private var now: CFTimeInterval { CACurrentMediaTime() }

        private func check(_ result: Bool, _ label: String) {
            checks += 1
            if !result { failures += 1 }
            print((result ? "OK " : "FAIL ") + label)
            fflush(stdout)
        }

        private func pause(_ ms: Int) async {
            try? await Task.sleep(for: .milliseconds(ms))
        }

        private func within(_ ms: Int = 1000, _ condition: () -> Bool) async -> Bool {
            let deadline = now + Double(ms) / 1000
            repeat {
                if condition() { return true }
                await pause(8)
            } while now < deadline
            return condition()
        }

        private func launch(_ name: String, from root: URL, count: Int = 1, enhanced: Bool = false) async throws
            -> NSRunningApplication
        {
            let app = root.appendingPathComponent(name + ".app")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.arguments =
                ["--count", String(count), "--report", root.appendingPathComponent(name + ".json").path]
                + (enhanced ? ["--enhanced"] : [])
            let instance = try await NSWorkspace.shared.openApplication(at: app, configuration: config)
            launched.append(instance)
            return instance
        }

        func run() async -> Bool {
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep],
                reason: "WindowIsle integration checks")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            Diagnostics.preflight()
            let argv = CommandLine.arguments
            guard let index = argv.firstIndex(of: "--verify-windows"), argv.indices.contains(index + 1),
                AXIsProcessTrusted(), !SystemWindow.secureInput, !OverviewSnapshot.isPresent(),
                let screen = NSScreen.screens.first
            else { return false }
            let root = URL(fileURLWithPath: argv[index + 1])
            let ids = ["local.windowisle.fixture.notes", "local.windowisle.fixture.canvas"]
            for (name, id) in zip(["IsleNotes", "IsleCanvas"], ids) {
                guard Bundle(url: root.appendingPathComponent(name + ".app"))?.bundleIdentifier == id,
                    NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
                else {
                    print("Please close earlier fixture processes before running.")
                    return false
                }
            }
            let initialFocus = SystemWindow.frontmost()
            let initialPoint = MainLoop.pointer
            area = flip(screen.visibleFrame)
            full = flip(screen.frame)
            start = CGRect(x: area.minX + 60, y: area.minY + 92, width: 510, height: 398)
            other = CGRect(x: area.maxX - 575, y: area.minY + 115, width: 515, height: 370)
            settings.trusted = true
            settings.options.thumbnails = false
            hub.tiling.placement.notify = { value in print("Notice \(value)") }
            do {
                let notes = try await launch("IsleNotes", from: root, enhanced: true)
                await pause(250)
                let canvas = try await launch("IsleCanvas", from: root)
                await pause(330)
                let surfaces = WindowTarget.visible()
                guard let a = surfaces.first(where: { $0.target.pid == notes.processIdentifier })?.target,
                    let b = surfaces.first(where: { $0.target.pid == canvas.processIdentifier })?.target,
                    let first = a.axElement().flatMap({ Window(element: $0) }),
                    let second = b.axElement().flatMap({ Window(element: $0) })
                else {
                    throw NSError(domain: "Test windows unavailable", code: 1)
                }
                first.apply(start)
                second.apply(other)
                await pause(100)
                check(first.frame == start && second.frame == other, "two live windows at requested frames")
                hub.mission.start()
                await mouseChecks(first, second)
                await missionChecks(a, b)
            } catch {
                check(false, "launch: \(error)")
            }
            hub.drag.end()
            hub.tiling.interrupt(immediate: true)
            hub.mission.stop()
            AXFrameApplier.finishPendingUpdates()
            if OverviewSnapshot.isPresent() {
                SystemWindow.toggleOverview()
                await pause(450)
            }
            for app in launched where !app.isTerminated { app.terminate() }
            _ = await within { launched.allSatisfy(\.isTerminated) }
            CGWarpMouseCursorPosition(initialPoint)
            initialFocus?.focus()
            await pause(150)
            print("RESULT \(failures == 0 ? "PASS" : "FAIL") checks=\(checks) failures=\(failures)")
            fflush(stdout)
            return failures == 0
        }

        @discardableResult
        private func send(
            _ type: CGEventType, _ point: CGPoint, _ flags: CGEventFlags = .maskControl,
            post: (CGEvent) -> Void = { _ in }
        ) -> Bool {
            guard
                let event = CGEvent(
                    mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            else { return true }
            event.flags = flags
            return hub.drag.handle(type, event, post: post)
        }

        private func mouseChecks(_ first: Window, _ second: Window) async {
            let center = start.center
            let active = SystemWindow.frontmost()
            check(!hub.tiling.choosePartner(reverse: false), "no partner shortcut outside a drag")
            let enhanced = attribute(SystemWindow.application(first.pid), "AXEnhancedUserInterface") as? Bool
            check(send(.leftMouseDown, center, []), "ordinary click passes")
            var click = 0
            let held = !send(.leftMouseDown, center)
            let up = send(.leftMouseUp, center) { event in
                if event.location == center && event.flags.contains(.maskControl) { click += 1 }
            }
            check(held && up && click == 1, "Control-click returned unchanged once")
            let change = CGPoint(x: center.x + 46, y: center.y + 33)
            let elapsed = now
            let began = !send(.leftMouseDown, center)
            send(.leftMouseDragged, change)
            send(.leftMouseUp, change)
            let moved = await within { first.frame == start.offsetBy(dx: 46, dy: 33) }
            check(
                began && moved && SystemWindow.frontmost() == active,
                "background move with no activation, \(Int((now-elapsed)*1000))ms actual=\(String(describing: first.frame))"
            )
            first.apply(start)
            let corner = CGPoint(x: start.maxX - 24, y: start.maxY - 24)
            send(.leftMouseDown, corner)
            let edge = CGPoint(x: full.maxX - 1, y: full.maxY - 1)
            send(.leftMouseDragged, edge)
            check(!hub.tiling.previewing, "corner resize never offers snapping")
            send(.leftMouseUp, edge)
            _ = await within { first.frame != start }
            check(
                first.frame?.origin == start.origin && (first.frame?.width ?? 0) > start.width,
                "corner locks the opposite point")
            first.apply(start)
            await pause(65)
            send(.leftMouseDown, center)
            let leftEdge = CGPoint(x: full.minX + 1, y: full.midY)
            send(.leftMouseDragged, leftEdge)
            check(hub.tiling.previewing, "Control-center at edge offers snap")
            let t = now
            send(.leftMouseUp, leftEdge)
            let left = Tile.left.frame(area)
            let right = Tile.right.frame(area)
            let snapped = await within { first.frame == left }
            check(
                snapped && !hub.tiling.companion.active,
                "edge lands single \(Int((now-t)*1000))ms actual=\(String(describing: first.frame))")
            print(
                "First edge: CG=\(String(describing: first.target?.currentFrame)) AX=\(String(describing: first.frame))"
            )
            send(.leftMouseDown, left.center)
            let pulled = CGPoint(x: left.midX + 50, y: left.midY + 30)
            send(.leftMouseDragged, pulled)
            send(.leftMouseUp, pulled)
            let restored = await within { first.frame?.size == start.size }
            check(restored, "unsnap restores original size")
            AXFrameApplier.finishPendingUpdates()
            first.apply(start)
            await pause(50)
            send(.leftMouseDown, center)
            send(.leftMouseDragged, change)
            let toggled = hub.tiling.toggleNearby()
            let near = Island.near(change, in: area)
            let cell = near.cells[0].rect
            let quick = CGPoint(x: near.frame.minX + cell.midX, y: near.frame.minY + cell.midY)
            send(.leftMouseDragged, quick)
            check(toggled && hub.tiling.previewing, "space brings up a nearby island")
            send(.leftMouseUp, quick)
            let both = await within(1800) { first.frame == left && second.frame == right }
            check(both, "one remaining candidate fills the last slot")
            await pause(70)
            hub.tiling.placement.undo()
            await pause(100)
            check(first.frame == start && second.frame == other, "undo restores the full group")
            first.apply(start)
            second.apply(other)
            await pause(60)
            send(.leftMouseDown, center)
            let model = Island(screen: full, notch: NSScreen.screens.first?.safeAreaInsets.top ?? 0 > 0)
            send(.leftMouseDragged, CGPoint(x: full.midX, y: full.minY + 2))
            let slot = model.cells[4].rect
            let location = CGPoint(x: model.frame.minX + slot.midX, y: model.frame.minY + slot.midY)
            send(.leftMouseDragged, location)
            send(.leftMouseUp, location)
            let panel = await within(1200) { hub.tiling.companion.visible }
            check(
                panel && first.frame == left && second.frame == other,
                "island with two slots does not auto-fill one choice")
            let tab = hub.tiling.companion.handle(code: 48, shift: false)
            let enter = hub.tiling.companion.handle(code: 36, shift: false)
            let chosen = await within { second.frame == Tile.tr.frame(area) }
            check(tab && enter && chosen, "keyboard chooses remaining candidate")
            hub.tiling.interrupt(immediate: true)
            first.apply(start)
            second.apply(other)
            await pause(70)
            send(.leftMouseDown, center)
            send(.leftMouseDragged, change)
            let escape = hub.drag.escape()
            send(.leftMouseUp, change)
            await pause(100)
            check(escape && first.frame == start, "Escape cancels in-flight Control movement")
            send(.leftMouseDown, center)
            send(.leftMouseDragged, change)
            check(!hub.tiling.choosePartner(reverse: false), "Tab stays native away from edge")
            send(.leftMouseDragged, leftEdge)
            let focus = SystemWindow.frontmost()
            let canPreview = hub.tiling.choosePartner(reverse: false)
            await pause(95)
            check(
                canPreview && second.frame == other && SystemWindow.frontmost() == focus,
                "Tab previews a partner without activation")
            send(.leftMouseUp, leftEdge)
            check(await within { first.frame == left && second.frame == right }, "paired drop lays out both")
            let ready = await within { first.target?.currentFrame == left && second.target?.currentFrame == right }
            check(ready, "server reached paired target")
            settings.options.linkedControlResize = true
            hub.tiling.sync()
            let grip = CGPoint(x: left.maxX - 45, y: left.midY)
            let to = CGPoint(x: grip.x + 86, y: grip.y)
            send(.leftMouseDown, grip)
            send(.leftMouseDragged, to)
            let linked = hub.tiling.divider.controlled
            send(.leftMouseUp, to)
            let resized = SplitSeam(left, right)!.moved(by: 86)
            let joined = await within { first.frame == resized.first && second.frame == resized.second }
            check(linked && joined, "Control-edge linked two actual windows and preserved the gap")
            if linked && joined {
                let placement = hub.tiling.placement
                if let target = first.target {
                    await pause(140)
                    placement.perform(.solo, on: target)
                    let full = Tile.full.frame(area)
                    let filled = await within { first.frame == full && target.currentFrame == full }
                    placement.perform(.solo, on: target)
                    let restored = await within {
                        first.frame == resized.first && target.currentFrame == resized.first
                    }
                    check(filled && restored, "solo toggle restores adjusted ratio")
                    if filled && restored {
                        placement.undo()
                        _ = await within { first.frame == full && target.currentFrame == full }
                        placement.undo()
                        _ = await within { first.frame == resized.first && target.currentFrame == resized.first }
                    }
                }
                placement.undo()
                _ = await within { first.target?.currentFrame == left && second.target?.currentFrame == right }
            }
            hub.tiling.placement.undo()
            await pause(120)
            check(first.frame == start && second.frame == other, "paired drop group undo")
            first.apply(left)
            second.apply(right)
            _ = await within { first.target?.currentFrame == left && second.target?.currentFrame == right }
            send(.leftMouseDown, left.center)
            send(.leftMouseDragged, right.center)
            let offered = hub.tiling.previewing
            send(.leftMouseUp, right.center)
            let exchanged = await within { first.frame == right && second.frame == left }
            check(offered && exchanged, "Control-center swap preserves each slot")
            first.apply(start)
            second.apply(other)
            await pause(180)
            let after = attribute(SystemWindow.application(first.pid), "AXEnhancedUserInterface") as? Bool
            check(
                enhanced == true && after == enhanced,
                "enhanced AX restored before=\(String(describing: enhanced)) after=\(String(describing: after))")
        }

        private func missionChecks(_ notes: WindowTarget, _ canvas: WindowTarget) async {
            let switcher = hub.mission
            func key(_ code: UInt16, flags: CGEventFlags = .maskCommand) -> Bool {
                switcher.key(code, flags: flags, repeated: false, now: now)
            }
            func startWithNotes() async {
                canvas.focus()
                await pause(130)
                notes.focus()
                await pause(140)
                CGWarpMouseCursorPosition(start.center)
            }
            await startWithNotes()
            let startTime = now
            let took = key(48)
            switcher.released([], now: now)
            let quick = await within { !switcher.switching }
            check(
                took && quick && SystemWindow.frontmost() == canvas && !OverviewSnapshot.isPresent(),
                "short Command-Tab \(Int((now-startTime)*1000))ms \(settings.recentAction ?? "")")
            await startWithNotes()
            let entered = now
            _ = key(48)
            let opened = await within(2400) { switcher.navigating }
            check(opened, "hold opens native overview in \(Int((now-entered)*1000))ms including delay")
            await pause(440)
            if opened {
                _ = key(48)
                await pause(120)
                _ = key(48, flags: [.maskCommand, .maskShift])
                await pause(100)
                _ = key(53, flags: [])
            }
            let cancelled = await within(2200) { !switcher.switching }
            await pause(330)
            check(
                cancelled && !OverviewSnapshot.isPresent() && SystemWindow.frontmost() == notes,
                "Escape returns to original window \(settings.recentAction ?? "")")
            await startWithNotes()
            _ = key(48)
            let ready = await within(2400) { switcher.navigating }
            await pause(350)
            let pair = key(Direction.right.rawValue, flags: [.maskCommand, .maskNumericPad, .maskSecondaryFn])
            await pause(125)
            switcher.released([], now: now)
            let mark = now
            let confirmed = await within(2500) { !switcher.switching }
            print(
                "After exit: \(Int((now-mark)*1000))ms geometry=\(String(describing: NSScreen.screens.first.map { flip($0.visibleFrame) })) before=\(area) AX=\(String(describing: canvas.axElement()?.frame))"
            )
            await pause(260)
            let exact = await within(1200) {
                notes.currentFrame == Tile.left.frame(area) && canvas.currentFrame == Tile.right.frame(area)
                    && notes.axElement()?.frame == Tile.left.frame(area)
                    && canvas.axElement()?.frame == Tile.right.frame(area)
            }
            check(
                ready && pair && confirmed && exact,
                "Mission Control → pair \(settings.recentAction ?? "") actual=\(String(describing: notes.currentFrame)), \(String(describing: canvas.currentFrame))"
            )
            check(SystemWindow.frontmost() == canvas, "selected partner has focus")
        }
    }
#endif
