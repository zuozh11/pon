#if DEBUG || ISLE_LAB
    import AppKit

    @MainActor
    enum Trace {
        static var enabled = false
        static var notes: [String] = []
        static func event(_ what: String, _ event: CGEvent) {
            if enabled { note(what + " ts=\(event.timestamp)") }
        }
        static func note(_ what: @autoclosure () -> String) {
            if enabled { notes.append(String(format: "%.3f", CACurrentMediaTime()) + " " + what()) }
        }
    }

    /// Integration harness. Window mutations are restricted to the fixture bundle
    /// identifiers both here and in Preferences.excludes. No screen contents saved.
    @MainActor
    final class LiveChecks {
        let settings = Settings(defaults: nil)
        lazy var hub = EventHub(settings: settings)
        private var launched: [NSRunningApplication] = []
        private var failures = 0
        private var checks = 0
        var area: CGRect = .zero
        var full: CGRect = .zero
        var start: CGRect = .zero
        var other: CGRect = .zero
        private var now: CFTimeInterval { CACurrentMediaTime() }

        func check(_ result: Bool, _ label: String) {
            checks += 1
            if !result { failures += 1 }
            print((result ? "OK " : "FAIL ") + label)
            fflush(stdout)
        }

        func pause(_ ms: Int) async {
            try? await Task.sleep(for: .milliseconds(ms))
        }

        func within(_ ms: Int = 1000, _ condition: () -> Bool) async -> Bool {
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
                [
                    "--parent", String(getpid()), "--count", String(count), "--report",
                    root.appendingPathComponent(name + ".json").path,
                ]
                + (enhanced ? ["--enhanced"] : [])
            let instance = try await NSWorkspace.shared.openApplication(at: app, configuration: config)
            launched.append(instance)
            return instance
        }

        func run() async -> Bool {
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep],
                reason: "Pull integration checks")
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
            let peers = NSRunningApplication.runningApplications(
                withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.zuozhi.Pull")
            guard
                !peers.contains(where: {
                    $0.processIdentifier != getpid() && $0.executableURL?.lastPathComponent == "Pull"
                        && !$0.isTerminated
                })
            else {
                print("Please quit the installed Pull before testing global input.")
                return false
            }
            let isolated = argv.contains("--isolate") ? LegacySession() : nil
            if let isolated {
                let originals = LegacySession.edgeInstances
                guard originals.count <= 1, isolated.begin(edge: originals.first) else {
                    isolated.restore()
                    print("Could not isolate the fixtures from legacy shortcuts.")
                    return false
                }
            } else if argv.contains("--system-input")
                && (!LegacySession.edgeInstances.isEmpty || LegacySession.cursorRunning
                    || LegacySession.missionRunning() == true)
            {
                print("Use --isolate to temporarily pause the detected legacy tools during the run.")
                return false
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
                let notes = try await launch(
                    "IsleNotes", from: root,
                    count: argv.contains("--overview-actions") || argv.contains("--multi") ? 3 : 1, enhanced: true)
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
                if argv.contains("--visuals") {
                    try await verifyOverlays(first, second, root: root)
                } else if argv.contains("--multi") {
                    await verifyMultiple(first, second)
                } else if argv.contains("--interface") {
                    await verifyInterface(first, second, display: screen.displayID)
                } else if argv.contains("--overview-actions") {
                    await verifyOverviewActions(notes, canvas)
                } else if argv.contains("--system-input") {
                    await systemInput(first, second, root: root)
                } else {
                    await mouseChecks(first, second)
                    await missionChecks(a, b)
                }
            } catch {
                check(false, "launch: \(error)")
            }
            hub.stop()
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
            if let isolated { check(isolated.restore(), "restore any paused legacy tools") }
            print("RESULT \(failures == 0 ? "PASS" : "FAIL") checks=\(checks) failures=\(failures)")
            fflush(stdout)
            return failures == 0
        }

        @discardableResult
        func send(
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

        func shake(at point: CGPoint) {
            for dx: CGFloat in [24, -24, 0] {
                send(.leftMouseDragged, CGPoint(x: point.x + dx, y: point.y))
            }
        }

        private func mouseChecks(_ first: Window, _ second: Window) async {
            let center = start.center
            guard let clicked = first.target, let otherTarget = second.target else {
                return check(false, "fixture window identity")
            }
            otherTarget.focus(second.element)
            check(await within { SystemWindow.frontmost() == otherTarget }, "Control-click starts in background")
            check(!hub.tiling.choosePartner(reverse: false), "no partner shortcut outside a drag")
            let enhanced = attribute(SystemWindow.application(first.pid), "AXEnhancedUserInterface") as? Bool
            check(send(.leftMouseDown, center, []), "ordinary click passes")
            var click = 0
            let held = !send(.leftMouseDown, center)
            check(
                await within(200) { SystemWindow.frontmost() == clicked && first.frame == start },
                "Control press focuses the clicked window before drag or release")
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
                began && moved && SystemWindow.frontmost() == clicked,
                "Control move keeps the pressed window focused, \(Int((now-elapsed)*1000))ms actual=\(String(describing: first.frame))"
            )
            first.apply(start)
            let corner = CGPoint(x: start.maxX - 24, y: start.maxY - 24)
            send(.leftMouseDown, corner)
            let edge = CGPoint(x: full.maxX - 1, y: full.maxY - 1)
            // This direct harness has no event-tap proxy to deliver a native
            // press. Verify the handoff here. System input exercises actual resizing.
            var down: CGPoint?
            let forwarded = send(.leftMouseDragged, edge) { event in
                if event.type == .leftMouseDown && !event.flags.contains(.maskControl) { down = event.location }
            }
            check(!hub.tiling.previewing, "corner resize never offers snapping")
            let released = send(.leftMouseUp, edge)
            if let down {
                check(
                    forwarded && released && down == CGPoint(x: start.maxX - 5, y: start.maxY - 5),
                    "native corner receives the redirected press, drag and release")
            } else {
                _ = await within { first.frame != start }
                check(
                    first.frame?.origin == start.origin && (first.frame?.width ?? 0) > start.width,
                    "AX corner locks the opposite point")
            }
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
            shake(at: change)
            let near = Island.near(change, in: area)
            let cell = near.cells[0].rect
            let quick = CGPoint(x: near.frame.minX + cell.midX, y: near.frame.minY + cell.midY)
            send(.leftMouseDragged, quick)
            check(hub.tiling.previewing, "shake brings up a nearby island")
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
            send(.leftMouseDragged, change)
            shake(at: change)
            let model = Island.near(change, in: area)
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
            check(!hub.tiling.previewing, "swap waits for a dwell")
            let offered = await within { hub.tiling.previewing && hub.tiling.hud.preview.alphaValue > 0 }
            send(.leftMouseUp, right.center)
            let exchanged = await within { first.frame == right && second.frame == left }
            check(offered && exchanged, "Control-center swap preserves each slot")
            first.apply(start)
            second.apply(other)
            await pause(180)
            if let a = first.target, let b = second.target {
                func observed(_ kind: CGEventType, _ point: CGPoint) {
                    guard
                        let click = CGEvent(
                            mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point, mouseButton: .left)
                    else { return }
                    click.flags = []
                    if let event = NSEvent(cgEvent: click) { hub.tiling.ordinary(event) }
                }
                a.focus()
                first.apply(left)
                second.apply(right)
                _ = await within { a.currentFrame == left && b.currentFrame == right }
                let bar = CGPoint(x: left.midX, y: left.minY + 15)
                let over = right.center
                observed(.leftMouseDown, bar)
                first.apply(left.offsetBy(dx: over.x - bar.x, dy: over.y - bar.y))
                observed(.leftMouseDragged, over)
                // A listen-only move can outrun the AppKit monitor's queued up.
                // The system button is already up when these callbacks arrive.
                hub.tiling.pointerMoved()
                observed(.leftMouseUp, over)
                observed(.mouseMoved, over)
                await pause(360)
                check(
                    !hub.tiling.previewing && second.frame == right && b.currentFrame == right,
                    "fast passive release leaves the destination untouched")
                first.apply(start)
                second.apply(other)
                await pause(100)
            }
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
#if DEBUG || ISLE_LAB
    extension LiveChecks {
        // Only suspend our own disposable client. Dispatching a synthetic NSEvent
        // locally avoids sending a new click to a process while it is suspended.
        private func stalledInput(_ notes: WindowTarget, at point: CGPoint, source: CGEventSource) async {
            guard notes.owner?.bundleIdentifier == "local.windowisle.fixture.notes",
                launched.contains(where: { $0.processIdentifier == notes.pid }),
                let down = CGEvent(
                    mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point,
                    mouseButton: .left),
                let up = CGEvent(
                    mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point,
                    mouseButton: .left),
                let press = NSEvent(cgEvent: down), let release = NSEvent(cgEvent: up)
            else {
                return check(false, "fixture stall setup unavailable")
            }
            guard kill(notes.pid, SIGSTOP) == 0 else { return check(false, "fixture suspension unavailable") }
            defer {
                kill(notes.pid, SIGCONT)
                hub.drag.end()
                hub.tiling.interrupt(immediate: true)
            }
            let t = now
            hub.tiling.ordinary(press)
            let passive = (now - t) * 1000
            await pause(4)
            let hop = (now - t) * 1000
            hub.tiling.ordinary(release)
            check(
                passive < 8 && hop < 50 && !hub.tiling.previewing,
                String(format: "stalled fixture ordinary down %.3f ms, 4ms main-loop probe %.2f ms", passive, hop))
            down.flags = .maskControl
            let t0 = now
            let pass = hub.drag.handle(.leftMouseDown, down) { _ in }
            let ms = (now - t0) * 1000
            check(pass && ms < 65, String(format: "stalled fixture Control bypass %.2f ms", ms))
        }

        private func systemInput(_ first: Window, _ second: Window, root: URL) async {
            guard let notes = first.target, let canvas = second.target,
                launched.contains(where: { $0.processIdentifier == first.pid }),
                launched.contains(where: { $0.processIdentifier == second.pid }),
                let source = CGEventSource(stateID: .combinedSessionState)
            else {
                check(false, "trusted fixture sessions unavailable")
                return
            }
            func noteCounts() -> (Int, Int) {
                guard let bytes = try? Data(contentsOf: root.appendingPathComponent("IsleNotes.json")),
                    let entries = try? JSONSerialization.jsonObject(with: bytes) as? [[String: Any]],
                    let entry = entries.first
                else { return (-1, -1) }
                return (entry["clicks"] as? Int ?? -2, entry["controlClicks"] as? Int ?? -2)
            }
            func key(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags = []) {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else {
                    return
                }
                if code == 59 || code == 55 || code == 58 { event.type = .flagsChanged }
                event.flags = flags
                event.post(tap: .cghidEventTap)
            }
            func pointer(_ kind: CGEventType, _ location: CGPoint, _ flags: CGEventFlags = []) {
                guard
                    let event = CGEvent(
                        mouseEventSource: source, mouseType: kind,
                        mouseCursorPosition: location, mouseButton: .left)
                else { return }
                event.setIntegerValueField(.mouseEventClickState, value: 1)
                event.flags = flags
                event.post(tap: .cghidEventTap)
            }

            func verified(_ point: CGPoint) -> Bool {
                !SystemWindow.secureInput && !OverviewSnapshot.isPresent() && SystemWindow.frontmost() == notes
                    && WindowTarget.visible().first(where: { $0.frame.contains(point) })?.target == notes
            }

            func reset() async -> Bool {
                hub.tiling.interrupt(immediate: true)
                first.apply(start)
                second.apply(other)
                notes.focus()
                await pause(130)
                CGWarpMouseCursorPosition(start.center)
                let ready = await within(1500) {
                    verified(start.center) && notes.currentFrame == start && canvas.currentFrame == other
                }
                if !ready {
                    let focus = SystemWindow.frontmost()
                    print(
                        "RESET focusNotes=\(focus == notes) focusCanvas=\(focus == canvas) overview=\(OverviewSnapshot.isPresent()) secure=\(SystemWindow.secureInput) notesAX=\(String(describing:first.frame)) notesWS=\(String(describing:notes.currentFrame)) canvasAX=\(String(describing:second.frame)) canvasWS=\(String(describing:canvas.currentFrame))"
                    )
                }
                return ready
            }

            func control(_ down: Bool) async {
                key(59, down, down ? .maskControl : [])
                await pause(36)
            }

            func postShake(at point: CGPoint) async {
                for dx: CGFloat in [24, -24, 0] {
                    pointer(.leftMouseDragged, CGPoint(x: point.x + dx, y: point.y), .maskControl)
                    await pause(35)
                }
            }
            func beginDrag(_ point: CGPoint) async -> Bool {
                guard verified(point) else { return false }
                await control(true)
                pointer(.leftMouseDown, point, .maskControl)
                await pause(55)
                if hub.drag.active { return true }
                pointer(.leftMouseUp, point, .maskControl)
                await control(false)
                return false
            }

            func endDrag(_ point: CGPoint) async {
                pointer(.leftMouseUp, point, .maskControl)
                await pause(30)
                await control(false)
            }

            settings.options.thumbnails = false
            hub.configure()
            let pulse = MainLoop.timer(0.5, repeats: true) { [weak self] _ in self?.hub.health() }
            defer { pulse.invalidate() }
            guard await reset() else {
                check(false, "fixture could not be brought to foreground")
                return
            }
            check(settings.keysReady && settings.mouseReady, "global taps installed")
            if CommandLine.arguments.contains("--stalls") {
                await stalledInput(notes, at: start.center, source: source)
                return
            }
            if CommandLine.arguments.contains("--benchmark") {
                func metrics(_ name: String, _ data: [Double]) {
                    guard !data.isEmpty else { return }
                    let sorted = data.sorted()
                    let median = (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
                    let p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
                    print(
                        String(
                            format: "METRIC %@ samples=%d median=%.2f p95=%.2f max=%.2f ms",
                            name as NSString, sorted.count, median, p95, sorted.last!))
                    fflush(stdout)
                }
                func delay(_ condition: () -> Bool) async -> Double {
                    let begin = now
                    while !condition() && now - begin < 0.75 { await pause(1) }
                    return (now - begin) * 1000
                }
                func footprint() -> UInt64 {
                    var info = task_vm_info_data_t()
                    var count = mach_msg_type_number_t(
                        MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
                    let result = withUnsafeMutablePointer(to: &info) {
                        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                        }
                    }
                    if result == KERN_SUCCESS {
                        let mib = 1_048_576.0
                        print(
                            String(
                                format:
                                    "LEDGER peak=%.1f graphics=%.1f internal=%.1f device=%.1f compressed=%.1f MiB",
                                Double(info.ledger_phys_footprint_peak) / mib,
                                Double(info.ledger_tag_graphics_footprint) / mib,
                                Double(info.internal) / mib, Double(info.device) / mib,
                                Double(info.compressed) / mib))
                    }
                    return result == KERN_SUCCESS ? info.phys_footprint : 0
                }
                func memory(_ i: Int) {
                    print(
                        String(
                            format: "MEMORY iterations=%d footprint=%.2f MiB panels=%d visible=%d",
                            i, Double(footprint()) / 1_048_576, NSApp.windows.count,
                            NSApp.windows.filter(\.isVisible).count))
                    fflush(stdout)
                }
                let p = start.center
                if !CommandLine.arguments.contains("--cancels-only") {
                    let left = Tile.left.frame(area)
                    let edge = CGPoint(x: full.minX + 1, y: full.midY)
                    var latency: [Double] = []
                    var resize: [Double] = []
                    var visible: [Double] = []
                    var firstPreview: [Double] = []
                    var snap: [Double] = []
                    var short: [Double] = []
                    var holds: [Double] = []
                    var long: [Double] = []
                    guard await beginDrag(p) else {
                        check(false, "benchmark press")
                        return
                    }
                    var last = p
                    for index in 0..<32 {
                        let dx: CGFloat = index.isMultiple(of: 2) ? 82 : 11
                        last = CGPoint(x: p.x + dx, y: p.y + 10)
                        pointer(.leftMouseDragged, last, .maskControl)
                        let expected = start.offsetBy(dx: dx, dy: 10)
                        let ax = await delay { first.frame == expected }
                        latency.append(ax)
                        let server = await delay { notes.currentFrame == expected }
                        visible.append(ax + server)
                        if !hub.drag.active { break }
                        await pause(12)
                    }
                    await endDrag(last)
                    metrics("moveAX", latency)
                    metrics("moveWindowServer", visible)
                    check(latency.count == 32 && (latency.max() ?? 1000) < 600, "32 alternating moves arrive")
                    let corner = CGPoint(x: start.maxX - 30, y: start.maxY - 30)
                    guard await reset(), await beginDrag(corner) else {
                        check(false, "resize press")
                        return
                    }
                    for i in 0..<24 {
                        let change: CGFloat = i.isMultiple(of: 2) ? 55 : -35
                        last = CGPoint(x: corner.x + change, y: corner.y + change)
                        pointer(.leftMouseDragged, last, .maskControl)
                        let expected = CGRect(
                            x: start.minX, y: start.minY, width: start.width + change, height: start.height + change
                        )
                        resize.append(await delay { first.frame == expected })
                        await pause(13)
                    }
                    await endDrag(last)
                    metrics("reverseResizeAX", resize)
                    check((resize.max() ?? 1000) < 600, "24 reversal resizes arrive")
                    guard await reset(), await beginDrag(p) else {
                        check(false, "flick press")
                        return
                    }
                    let burst = now
                    for i in 0..<300 {
                        last = CGPoint(x: p.x + CGFloat(i % 130), y: p.y + CGFloat(i % 43))
                        pointer(.leftMouseDragged, last, .maskControl)
                        await pause(3)
                    }
                    let final = CGPoint(x: p.x + 105, y: p.y - 42)
                    pointer(.leftMouseDragged, final, .maskControl)
                    pointer(.leftMouseUp, final, .maskControl)
                    let finalTime = await delay { first.frame == start.offsetBy(dx: 105, dy: -42) }
                    await control(false)
                    print(
                        String(
                            format: "METRIC burst samples=300 actualHz=%.1f releaseToAX=%.2f ms",
                            300 / (now - burst),
                            finalTime))
                    check(
                        first.frame == start.offsetBy(dx: 105, dy: -42),
                        "300 rapid move samples end at latest release")
                    for _ in 0..<12 {
                        guard await reset(), await beginDrag(p) else {
                            check(false, "snap press")
                            return
                        }
                        pointer(.leftMouseDragged, edge, .maskControl)
                        firstPreview.append(await delay { hub.tiling.hud.preview.alphaValue > 0.03 })
                        await pause(65)
                        pointer(.leftMouseUp, edge, .maskControl)
                        snap.append(await delay { first.frame == left })
                        await control(false)
                    }
                    metrics("previewAlpha", firstPreview)
                    metrics("snapAX", snap)
                    check((snap.max() ?? 1000) < 600, "12 edge snaps")
                    guard await reset() else {
                        check(false, "focus reset")
                        return
                    }
                    canvas.focus()
                    await pause(140)
                    notes.focus()
                    await pause(150)
                    for i in 0..<18 {
                        let expected = i.isMultiple(of: 2) ? canvas : notes
                        let current = i.isMultiple(of: 2) ? notes : canvas
                        guard SystemWindow.frontmost() == current else {
                            check(false, "short switch starting focus")
                            return
                        }
                        key(55, true, .maskCommand)
                        key(48, true, .maskCommand)
                        await pause(35)
                        key(48, false, .maskCommand)
                        key(55, false)
                        short.append(await delay { SystemWindow.frontmost() == expected })
                        _ = await within(800) { !hub.mission.switching }
                        await pause(65)
                    }
                    metrics("shortTabFocus", short)
                    check((short.max() ?? 1000) < 600, "18 short switches without a mismatch")
                    for _ in 0..<5 {
                        guard await reset() else {
                            check(false, "long-hold focus reset")
                            return
                        }
                        key(55, true, .maskCommand)
                        key(48, true, .maskCommand)
                        let pressed = now
                        await pause(45)
                        key(48, false, .maskCommand)
                        _ = await within(1400) { hub.mission.showing }
                        holds.append((now - pressed) * 1000)
                        _ = await within(1500) {
                            hub.mission.navigating
                                && (OverviewSnapshot.read()?.items.first { $0.target == canvas })?.landed == true
                        }
                        long.append((now - pressed) * 1000)
                        key(53, true, .maskCommand)
                        key(53, false, .maskCommand)
                        key(55, false)
                        _ = await within(1600) { !hub.mission.switching && !OverviewSnapshot.isPresent() }
                        await pause(300)
                    }
                    metrics("holdToOverview", holds)
                    metrics("holdToLanded", long)
                    check((long.max() ?? 2000) < 1600, "5 native overview entries and cancels")
                }
                guard await reset() else {
                    check(false, "repeat phase setup")
                    return
                }
                await pause(360)
                memory(0)
                var stable = 0
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                let userTime = Double(usage.ru_utime.tv_sec) + 1e-6 * Double(usage.ru_utime.tv_usec)
                let systemTime = Double(usage.ru_stime.tv_sec) + 1e-6 * Double(usage.ru_stime.tv_usec)
                let began = now
                Trace.enabled = true
                defer { Trace.enabled = false }
                for i in 1...80 {
                    Trace.notes = []
                    guard await beginDrag(p) else {
                        print("TRACE failed start " + Trace.notes.joined(separator: " | "))
                        print(
                            "focus=\(SystemWindow.frontmost() == notes) verified=\(verified(p)) keys=\(settings.keysReady) mouse=\(settings.mouseReady)"
                        )
                        check(false, "repeat press #\(i)")
                        return
                    }
                    let next = CGPoint(x: p.x + 55, y: p.y + 25)
                    pointer(.leftMouseDragged, next, .maskControl)
                    await pause(28)
                    await postShake(at: next)
                    pointer(.leftMouseDragged, CGPoint(x: p.x - 125, y: p.y + 92), .maskControl)
                    await pause(24)
                    let active = hub.drag.active
                    let seen = hub.tiling.previewing
                    let ticket = hub.tiling.placement.token
                    key(53, true, .maskControl)
                    key(53, false, .maskControl)
                    if CommandLine.arguments.contains("--queued-release") {
                        pointer(.leftMouseUp, next, .maskControl)
                        usleep(9_000)
                        await pause(21)
                        await control(false)
                    } else {
                        await endDrag(next)
                    }
                    if i == 1 { print("FIRST " + Trace.notes.joined(separator: " | ")) }
                    if await within(
                        700, { first.frame == start && notes.currentFrame == start && !hub.drag.active })
                    {
                        stable += 1
                    } else {
                        print("TRACE " + Trace.notes.joined(separator: " | "))
                        print(
                            "MISS escape #\(i) begin=\(active) preview=\(seen) active=\(hub.drag.active) token=\(ticket) -> \(hub.tiling.placement.token) expected=\(start) AX=\(String(describing:first.frame)) server=\(String(describing:notes.currentFrame))"
                        )
                        fflush(stdout)
                        guard await reset() else {
                            check(false, "repeat reset failed")
                            return
                        }
                    }
                    if i.isMultiple(of: 20) {
                        await pause(650)
                        memory(i)
                    } else if i == 1 || i == 4 || i == 10 || i == 30 {
                        memory(i)
                    }
                }
                getrusage(RUSAGE_SELF, &usage)
                let userDelta = Double(usage.ru_utime.tv_sec) + 1e-6 * Double(usage.ru_utime.tv_usec) - userTime
                let systemDelta = Double(usage.ru_stime.tv_sec) + 1e-6 * Double(usage.ru_stime.tv_usec) - systemTime
                print(
                    String(
                        format: "CYCLES elapsed=%.2fs user=%.2f sys=%.2f msCPUperCycle=%.2f",
                        now - began, userDelta, systemDelta, (userDelta + systemDelta) * 1000 / 80))
                check(stable == 80, "\(stable)/80 repeated island/preview/cancel cycles")
                await pause(2600)
                memory(81)
                if verified(p) {
                    await stalledInput(notes, at: p, source: source)
                } else {
                    check(false, "stall test target verification")
                }
                return
            }
            let p = start.center
            let q = CGPoint(x: p.x + 55, y: p.y + 35)
            let originalClicks = noteCounts()
            pointer(.leftMouseDown, p)
            await pause(30)
            pointer(.leftMouseDragged, q)
            await pause(30)
            pointer(.leftMouseUp, q)
            await pause(70)
            check(
                noteCounts().0 == originalClicks.0 + 1 && first.frame == start && !hub.tiling.previewing,
                "posted ordinary text drag passes to window")
            guard await beginDrag(p) else {
                check(false, "posted Control press not captured")
                return
            }
            await endDrag(p)
            await pause(110)
            check(
                noteCounts().1 == originalClicks.1 + 1 && first.frame == start,
                "posted Control-click delivered exactly once (\(noteCounts()))")
            guard await beginDrag(p) else {
                check(false, "posted move press")
                return
            }
            let t = now
            pointer(.leftMouseDragged, q, .maskControl)
            let moved = await within { first.frame == start.offsetBy(dx: 55, dy: 35) }
            check(moved && hub.drag.active, "posted Control move reached AX in \(Int((now - t)*1000))ms")
            await pause(340)
            check(hub.drag.active, "control drag survives 300ms pause")
            await endDrag(q)
            check(!hub.drag.active && noteCounts().1 == originalClicks.1 + 1, "no stray click after movement")
            guard await reset(), await beginDrag(p) else {
                check(false, "posted pair press")
                return
            }
            let edge = CGPoint(x: full.minX + 1, y: full.midY)
            pointer(.leftMouseDragged, edge, .maskControl)
            await pause(140)
            check(hub.tiling.previewing, "posted center drag has active edge preview")
            if hub.drag.active {
                key(48, true, .maskControl)
                key(48, false, .maskControl)
                await pause(130)
            }
            await endDrag(edge)
            let both = await within(1300) {
                first.frame == Tile.left.frame(area) && second.frame == Tile.right.frame(area)
            }
            check(
                both,
                "real event tap Control drag, Tab, paired release a=\(String(describing: first.frame)) b=\(String(describing: second.frame))"
            )
            guard await reset(), await beginDrag(p) else {
                check(false, "posted shake press")
                return
            }
            pointer(.leftMouseDragged, q, .maskControl)
            await pause(60)
            await postShake(at: q)
            await pause(110)
            check(hub.tiling.previewing, "posted shake opens the local island")
            let model = Island.near(q, in: area)
            let c = model.cells[0].rect.center
            let islandPoint = CGPoint(x: model.frame.minX + c.x, y: model.frame.minY + c.y)
            pointer(.leftMouseDragged, islandPoint, .maskControl)
            await pause(60)
            await endDrag(islandPoint)
            let islandPlaced = await within(1200) {
                first.frame == Tile.left.frame(area) && second.frame == Tile.right.frame(area)
            }
            check(
                islandPlaced,
                "posted shake drop and auto-fill a=\(String(describing: first.frame)) b=\(String(describing: second.frame)) companion=\(hub.tiling.companion.active)"
            )
            if CommandLine.arguments.contains("--stress-chords") {
                // Queue drag, key and release within a single paint interval. The
                // gesture key must not arrive after the mouse-up it preceded.
                var matched = 0
                for i in 0..<24 {
                    guard await reset(), await beginDrag(p) else {
                        check(false, "chord setup \(i)")
                        return
                    }
                    pointer(.leftMouseDragged, edge, .maskControl)
                    key(48, true, .maskControl)
                    key(48, false, .maskControl)
                    pointer(.leftMouseUp, edge, .maskControl)
                    usleep(7000)
                    await pause(48)
                    await control(false)
                    if await within(
                        1100, { first.frame == Tile.left.frame(area) && second.frame == Tile.right.frame(area) })
                    {
                        matched += 1
                    } else {
                        print(
                            "MISS overlapping chord \(i), first=\(String(describing: first.frame)) second=\(String(describing: second.frame))"
                        )
                    }
                }
                check(matched == 24, "\(matched)/24 back-to-back drag + Tab + release")
                return
            }
            if CommandLine.arguments.contains("--stress-shake") {
                for i in 0..<30 {
                    guard await reset(), await beginDrag(p) else {
                        check(false, "cycle start")
                        return
                    }
                    pointer(.leftMouseDragged, q, .maskControl)
                    await pause(60)
                    await postShake(at: q)
                    await pause(110)
                    pointer(.leftMouseDragged, islandPoint, .maskControl)
                    await pause(56 + (i % 13))
                    await endDrag(islandPoint)
                    let placed = await within(870) {
                        first.frame == Tile.left.frame(area) && second.frame == Tile.right.frame(area)
                    }
                    check(placed, "island release cycle \(i) a=\(String(describing: first.frame))")
                }
                return
            }
            guard await reset(), await beginDrag(p) else {
                check(false, "posted cancellation press")
                return
            }
            pointer(.leftMouseDragged, q, .maskControl)
            await pause(60)
            key(53, true, .maskControl)
            key(53, false, .maskControl)
            await pause(120)
            await endDrag(q)
            check(first.frame == start, "real event Escape restores original geometry")

            guard await reset() else {
                check(false, "ordinary title drag setup")
                return
            }
            let bar = CGPoint(x: p.x, y: start.minY + 13)
            guard verified(bar) else {
                check(false, "fixture title out of reach")
                return
            }
            pointer(.mouseMoved, bar)
            await pause(60)
            pointer(.leftMouseDown, bar)
            await pause(62)
            for i in 1...12 {
                let x = bar.x + (edge.x - bar.x) * CGFloat(i) / 12
                let y = bar.y + (edge.y - bar.y) * CGFloat(i) / 12
                pointer(.leftMouseDragged, CGPoint(x: x, y: y))
                await pause(18)
            }
            await pause(90)
            let observed = hub.tiling.previewing
            pointer(.leftMouseUp, edge)
            let nativePlaced = await within(1400) { first.frame == Tile.left.frame(area) }
            check(
                observed && nativePlaced,
                "passive title-bar drag and snap observed=\(observed) \(String(describing: first.frame))")

            guard await reset() else {
                check(false, "Command-Tab setup")
                return
            }
            canvas.focus()
            await pause(180)
            notes.focus()
            await pause(180)
            guard verified(p) else {
                check(false, "Command-Tab requires test focus")
                return
            }
            key(55, true, .maskCommand)
            key(48, true, .maskCommand)
            await pause(36)
            key(48, false, .maskCommand)
            let released = now
            key(55, false)
            let quick = await within(850) { SystemWindow.frontmost() == canvas }
            let quickMS = Int((now - released) * 1000)
            check(
                quick && !OverviewSnapshot.isPresent(), "posted short Command-Tab focus \(quickMS)ms after release")
            if quick && !OverviewSnapshot.isPresent() {
                // Hold Control *during* focus confirmation and use it immediately
                // after the switch, without waiting for the health timer.
                key(59, true, .maskControl)
                let switched = await within(320) { !hub.mission.switching }
                let point = other.center
                if switched && SystemWindow.frontmost() == canvas && !SystemWindow.secureInput
                    && WindowTarget.visible().first(where: { $0.frame.contains(point) })?.target == canvas
                {
                    pointer(.leftMouseDown, point, .maskControl)
                    let captured = await within(100) { hub.drag.active }
                    if captured {
                        pointer(.leftMouseDragged, CGPoint(x: point.x + 20, y: point.y + 16), .maskControl)
                        await pause(50)
                        key(53, true, .maskControl)
                        key(53, false, .maskControl)
                        await pause(35)
                    }
                    pointer(.leftMouseUp, point, .maskControl)
                    await pause(60)
                    check(
                        captured && second.frame == other && !hub.drag.active,
                        "Control held across short switch is usable on the first press")
                } else {
                    check(false, "control after short switch requires verified Canvas")
                }
                await control(false)
            }
            await pause(120)
            guard await reset() else {
                check(false, "long Command-Tab setup")
                return
            }
            key(55, true, .maskCommand)
            key(48, true, .maskCommand)
            await pause(60)
            key(48, false, .maskCommand)
            let held = await within(1300) { hub.mission.navigating && OverviewSnapshot.isPresent() }
            await pause(420)
            check(held && hub.mission.navigating, "Tab-up keeps real Command hold in native overview")
            if held {
                key(124, true, [.maskCommand, .maskNumericPad, .maskSecondaryFn])
                key(124, false, [.maskCommand, .maskNumericPad, .maskSecondaryFn])
                await pause(190)
            }
            key(55, false)
            let paired = await within(2400) {
                !hub.mission.switching && notes.currentFrame == Tile.left.frame(area)
                    && canvas.currentFrame == Tile.right.frame(area)
            }
            check(paired, "posted Command-Tab right arrow and release \(settings.recentAction ?? "")")
            if !OverviewSnapshot.isPresent() { _ = await reset() }

            // The divider normally samples only the first pointer movement.
            // Both a pending sample and a disabled divider must leave real
            // mouse takeover available immediately on entering the overview.
            for enabled in [true, false] {
                settings.options.divider = enabled
                hub.configure()
                guard await reset() else {
                    check(false, "mouse takeover setup")
                    break
                }
                canvas.focus()
                await pause(145)
                notes.focus()
                await pause(145)
                guard verified(p) else {
                    check(false, "mouse takeover requires fixture focus")
                    break
                }
                if enabled {
                    pointer(.mouseMoved, p)
                    check(await within(60) { hub.tiling.divider.tracking }, "ordinary motion arms divider probe")
                }
                key(55, true, .maskCommand)
                key(48, true, .maskCommand)
                await pause(55)
                key(48, false, .maskCommand)
                let ready = await within(1600) { hub.mission.navigating && OverviewSnapshot.isPresent() }
                await pause(425)
                var sent = false
                if ready, let snapshot = OverviewSnapshot.read(), let item = snapshot.item(notes),
                    item.matches(snapshot.hovered(item.frame.center, exact: true)),
                    let event = CGEvent(
                        mouseEventSource: source, mouseType: .mouseMoved,
                        mouseCursorPosition: item.frame.center, mouseButton: .left)
                {
                    event.flags = .maskCommand
                    event.setIntegerValueField(.mouseEventDeltaX, value: 15)
                    event.post(tap: .cghidEventTap)
                    sent = true
                    await pause(150)
                }
                key(55, false)
                let back = await within(2200) {
                    !hub.mission.switching && !OverviewSnapshot.isPresent() && SystemWindow.frontmost() == notes
                }
                check(sent && back, "posted mouse takeover with divider " + (enabled ? "sampling" : "disabled"))
                if !back { break }
            }
            hub.stop()
            check(
                !settings.keysReady && !settings.mouseReady && !hub.drag.active,
                "disabled hub released all global filters")
        }
    }
#endif
#if DEBUG || ISLE_LAB
    extension LiveChecks {
        private func verifyOverviewActions(_ notes: NSRunningApplication, _ canvas: NSRunningApplication) async {
            func targets(_ app: NSRunningApplication) -> [WindowTarget] {
                WindowTarget.visible().filter { $0.target.pid == app.processIdentifier }.map(\.target)
            }
            let allNotes = targets(notes)
            guard allNotes.count == 3, let other = targets(canvas).first else {
                return check(false, "expected 4 fixture windows")
            }
            let a = allNotes[0]
            let b = allNotes[1]
            let c = allNotes[2]
            let switcher = hub.mission
            let tick = MainLoop.timer(0.15, repeats: true) { [weak self] _ in self?.hub.mission.health() }
            defer { tick.invalidate() }
            func press(_ code: UInt16, _ flags: CGEventFlags = .maskCommand, repeatKey: Bool = false) -> Bool {
                switcher.key(code, flags: flags, repeated: repeatKey, now: now)
            }
            func waitForItem(_ item: WindowTarget) async -> OverviewItem? {
                var resolved: OverviewItem?
                _ = await within(2500) {
                    guard let snap = OverviewSnapshot.read(), let tested = snap.item(item),
                        tested.matches(snap.hovered(tested.frame.center, exact: true))
                    else { return false }
                    resolved = tested
                    return true
                }
                return resolved
            }
            func point(_ p: CGPoint) async {
                CGWarpMouseCursorPosition(p)
                if let event = CGEvent(
                    mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
                {
                    event.setIntegerValueField(.mouseEventDeltaX, value: 8)
                    event.post(tap: .cgSessionEventTap)
                    switcher.moved(event)
                }
                await pause(125)
            }
            func external() async -> Bool {
                if !OverviewSnapshot.isPresent() {
                    SystemWindow.toggleOverview()
                    guard await within(1600, { OverviewSnapshot.isPresent() }) else { return false }
                }
                await pause(520)
                return true
            }
            func exit() async {
                if OverviewSnapshot.isPresent() {
                    SystemWindow.toggleOverview()
                    _ = await within(1700) { !OverviewSnapshot.isPresent() }
                }
                await pause(420)
            }
            other.focus()
            await pause(110)
            b.focus()
            await pause(120)
            a.focus()
            await pause(145)
            CGWarpMouseCursorPosition(start.center)
            _ = press(48)
            switcher.released([], now: now)
            _ = await within { !switcher.switching }
            check(SystemWindow.frontmost() == b, "short tap between two windows of the same application")
            _ = press(48)
            switcher.released([], now: now)
            _ = press(48)
            switcher.released([], now: now)
            _ = await within(1700) { !switcher.switching }
            check(SystemWindow.frontmost() == b, "queued quick switches preserve order")
            _ = press(48)
            await pause(205)
            switcher.released([], now: now)
            let exited = await within(2000) { !switcher.switching && !OverviewSnapshot.isPresent() }
            await pause(400)
            check(exited && SystemWindow.frontmost() == a, "early release during system entrance")
            _ = press(48)
            _ = await within(1800) { switcher.navigating }
            await pause(330)
            if let to = await waitForItem(other) {
                await point(to.frame.center)
                switcher.released([], now: now)
                let done = await within(2000) { !switcher.switching }
                await pause(200)
                check(done && SystemWindow.frontmost() == other, "mouse takeover commits exact hovered fixture")
            } else {
                check(false, "unable to resolve mouse takeover")
                switcher.cancelAll()
            }
            await exit()
            guard await external() else { return check(false, "external overview failed") }
            _ = press(48)
            switcher.released([], now: now)
            let dismissed = await within(2100) { !switcher.switching && !OverviewSnapshot.isPresent() }
            check(dismissed, "Command-Tab dismisses an existing system overview")
            await pause(350)
            guard await external() else { return check(false, "external overview for close test") }
            await point(CGPoint(x: full.minX + 3, y: full.maxY - 3))
            let consumedW = press(13)
            let consumedQ = press(12)
            await pause(170)
            check(
                consumedW && consumedQ && targets(notes).count == 3 && !canvas.isTerminated,
                "blank space consumes Command-W and Command-Q without acting")
            check(!press(12, []), "unmodified Q never consumed")
            if let item = await waitForItem(c) {
                await point(item.frame.center)
                let consumed = press(13)
                _ = press(13, .maskCommand, repeatKey: true)
                let removed = await within(2000) { targets(notes).count == 2 }
                check(
                    consumed && removed && c.axElement() == nil && a.axElement() != nil && b.axElement() != nil,
                    "one Command-W closes only the hovered test window, repeat suppressed")
            } else {
                check(false, "Command-W test target unavailable")
            }
            guard await external(), let target = await waitForItem(b) else {
                return check(false, "cross test unavailable")
            }
            await point(target.frame.center)
            let crossPoint = CGPoint(x: target.frame.minX - 3, y: target.frame.minY - 3)
            await point(crossPoint)
            let down = switcher.actions.mouse(.leftMouseDown, at: crossPoint)
            await point(target.frame.center)
            let up = switcher.actions.mouse(.leftMouseUp, at: target.frame.center)
            await pause(100)
            check(down && up && b.axElement() != nil, "dragging out of corner close button cancels")
            await point(crossPoint)
            let chosen = switcher.actions.mouse(.leftMouseDown, at: crossPoint)
            let released = switcher.actions.mouse(.leftMouseUp, at: crossPoint)
            let closed = await within(1550) { b.axElement() == nil && a.axElement() != nil }
            check(chosen && released && closed, "corner close verifies the exposed corner outside the thumbnail")
            guard await external(), let item = await waitForItem(other) else {
                return check(false, "quit test unavailable")
            }
            await point(item.frame.center)
            let quit = press(12)
            _ = press(12, .maskCommand, repeatKey: true)
            let terminated = await within(2300) { canvas.isTerminated }
            check(
                quit && terminated && !notes.isTerminated,
                "Command-Q requests termination of only the hovered fixture app")
            await exit()
            check(!press(13) && !press(12), "outside overview Command-W and Command-Q stay with applications")
        }
    }
#endif
