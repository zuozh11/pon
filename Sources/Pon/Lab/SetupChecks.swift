#if DEBUG || PON_LAB
    import AppKit
    import PonLayout

    /// In-process button presses on unpresented native windows. The explicit
    /// --live-guide check also opens System Settings, but never acts on its controls.
    @MainActor
    final class SetupChecks {
        private let settings = Settings(defaults: nil)
        private var controller: SetupController!
        private var front: SetupDesktop.Front = .pon
        private var openResult = true
        private var requests: [URL] = []
        private var revealed = 0
        private var result: [Bool] = []
        private var checks = 0

        private struct Failure: Error { let detail: String }
        private func check(_ value: Bool, _ message: String) throws {
            guard value else { throw Failure(detail: message) }
            checks += 1
        }

        private func press(_ label: String, on window: NSWindow?) async throws {
            try await Task.sleep(for: .milliseconds(80))
            guard let host = window?.contentView else { throw Failure(detail: "No host for \(label)") }
            host.layoutSubtreeIfNeeded()
            var seen = Set<ObjectIdentifier>()
            var names: [String] = []
            func visit(_ element: Any) -> Bool {
                let item = element as AnyObject
                guard seen.insert(ObjectIdentifier(item)).inserted else { return false }
                let role = item.accessibilityRole?()
                if role == .button || role == .link {
                    let labels = [
                        item.accessibilityLabel?(), item.accessibilityTitle?(), item.accessibilityHelp?(),
                    ]
                    .compactMap { $0 }
                    names.append(contentsOf: labels)
                    if labels.contains(label) { return item.accessibilityPerformPress?() ?? false }
                }
                for child in item.accessibilityChildren?() ?? [] where visit(child) { return true }
                return false
            }
            let pressed = visit(host)
            try check(pressed, "Missing control: \(label), buttons: \(names)")
            try await Task.sleep(for: .milliseconds(25))
        }

        private func verifyDrag() throws {
            let frame = CGRect(x: 0, y: 0, width: 79, height: 79)
            try check(
                SetupDragSource.Source.item(for: URL(fileURLWithPath: "/icon.png"), bounds: frame) == nil,
                "Reject icon images")
            let bundle = Bundle.main.bundleURL
            guard let item = SetupDragSource.Source.item(for: bundle, bounds: frame),
                let writer = item.item as? NSPasteboardWriting
            else { throw Failure(detail: "No bundle dragged") }
            try check(writer.writableTypes(for: NSPasteboard(name: .drag)).contains(.fileURL), "Write file URL")
            let url = (writer.pasteboardPropertyList(forType: .fileURL) as? String).flatMap(URL.init(string:))
            try check(url?.standardizedFileURL == bundle.standardizedFileURL, "Dragged the wrong application")
            try check(item.draggingFrame == frame, "Drag hotspot")
        }

        private func checkDragTarget(_ hint: NSWindow) throws {
            func source(_ view: NSView) -> SetupDragSource.Source? {
                if let found = view as? SetupDragSource.Source { return found }
                for subview in view.subviews {
                    if let child = source(subview) { return child }
                }
                return nil
            }
            guard let root = hint.contentView, let icon = source(root) else {
                throw Failure(detail: "No drag source")
            }
            let center = icon.convert(icon.bounds.center, to: root.superview)
            try check(icon.bounds.size == CGSize(width: 79, height: 79), "Drag area has wrong size")
            let hit = root.hitTest(center)
            if hit !== icon { print("Drag area", center, "hit", String(describing: hit.map { type(of: $0) })) }
            try check(hit === icon, "Drag area covered by another view")
        }

        private func live(_ directory: URL, _ defaults: UserDefaults) async throws {
            let workspace = NSWorkspace.shared
            let prior = workspace.frontmostApplication
            let apps = {
                NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            }
            func idle() -> Bool {
                let types: [CGEventType] = [
                    .mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown, .flagsChanged, .scrollWheel,
                ]
                return !SystemWindow.secureInput
                    && types.allSatisfy {
                        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) > 120
                    }
            }
            guard apps().isEmpty, idle() else { throw Failure(detail: "Desktop or System Settings is busy") }
            defer {
                controller?.stop()
                if idle() {
                    if let app = apps().first, app.isActive || NSApp.isActive {
                        app.hide()
                        app.terminate()
                    }
                    _ = prior?.activate(options: [])
                }
            }
            settings.login = false
            settings.loginPending = false
            settings.mouseReady = true
            settings.keysReady = true
            controller = SetupController(
                settings: settings, requested: nil, defaults: defaults,
                recheck: { [weak self] in self?.controller.refresh() },
                finish: { [weak self] preferences in self?.result.append(preferences) })
            controller.show()
            try await Task.sleep(for: .milliseconds(940))
            guard let guide = controller.guide, idle() else { throw Failure(detail: "Guide unavailable") }
            try check(guide.isVisible && guide.alphaValue > 0.98, "Visible guide")
            try await Gallery.save(guide, as: directory.appendingPathComponent("guide.png"), viewOnly: true)
            let start = CACurrentMediaTime()
            try await press(L10n.text("settings.setup.openSystem"), on: guide)
            var seen: CFTimeInterval?
            for _ in 0..<48 {
                try await Task.sleep(for: .milliseconds(85))
                guard idle() else { throw Failure(detail: "Interrupted") }
                controller.refresh()
                if controller.hint?.isVisible == true && seen == nil { seen = CACurrentMediaTime() }
                if let seen, CACurrentMediaTime() - seen > 1.5 { break }
            }
            guard let hint = controller.hint, let seen, let frame = SetupAnchor.settingsFrame() else {
                throw Failure(detail: "No settings frame or hint")
            }
            try check(SetupDesktop.live.front() == .settings && !guide.isVisible, "Settings must own focus")
            try check(hint.alphaValue > 0.98 && hint.isVisible && !hint.isKeyWindow, "Visible non-key hint")
            try check(
                hint.frame.maxX <= frame.midX || !hint.frame.intersects(frame), "Hint covers authorization controls"
            )
            try check(hint.screen?.visibleFrame.contains(hint.frame) == true, "Hint off screen")
            if let screen = NSScreen.owning(flip(frame)) {
                let expected = SetupAnchor.placement(
                    for: SetupHint.size, beside: frame, within: screen.visibleFrame)
                try check(
                    hint.frame.matchesPlacement(expected, tolerance: 2), "Hint did not follow System Settings")
            }
            try checkDragTarget(hint)
            try await Gallery.save(hint, as: directory.appendingPathComponent("hint.png"), viewOnly: true)
            try await press(L10n.text("settings.setup.check"), on: hint)
            try check(controller.model.help && SetupDesktop.live.front() == .settings, "Check stole focus")
            guard idle() else { throw Failure(detail: "Interrupted") }
            // These properties live only in the fixture. No permission is requested.
            settings.trusted = true
            controller.refresh()
            try check(controller.model.flow.phase == .confirmed, "Confirm sample")
            let confirmed = CACurrentMediaTime()
            for _ in 0..<17 where controller.model.flow.step != .previews {
                try await Task.sleep(for: .milliseconds(75))
                guard idle() else { throw Failure(detail: "Interrupted") }
            }
            let elapsed = Int((CACurrentMediaTime() - confirmed) * 1000)
            try await Task.sleep(for: .milliseconds(290))
            try check(
                guide.isVisible && !hint.isVisible && controller.model.flow.step == .previews, "Return to next step"
            )
            try check(NSApp.isActive && guide.isKeyWindow, "Next step did not return to the foreground")
            try await press(L10n.text("settings.setup.skip"), on: guide)
            try await Task.sleep(for: .milliseconds(350))
            try check(controller.model.flow.step == .ready && !settings.capture, "Use icons")
            try await press(L10n.text("settings.setup.start"), on: guide)
            try check(!guide.isVisible && !hint.isVisible, "No residual guide")
            print(
                "RESULT PASS \(checks) live guide checks. First hint \(Int((seen - start) * 1000)) ms, advance \(elapsed) ms"
            )
        }

        private func verifyPreparation(_ desktop: SetupDesktop, defaults: UserDefaults) async throws {
            defaults.removeObject(forKey: SetupController.welcomed)
            defaults.removeObject(forKey: SetupController.pending)
            settings.options.thumbnails = false
            settings.trusted = true
            var approvals = 0
            func open(_ purpose: SetupPurpose) throws {
                controller = SetupController(
                    settings: settings, requested: nil, defaults: defaults, desktop: desktop, purpose: purpose,
                    recheck: { [weak self] in self?.controller.refresh() },
                    finish: { _ in })
                controller.proceed = { approvals += 1 }
                controller.show()
                try check(controller.model.flow.step == .ready, "Preparation should not require thumbnails")
            }

            try open(.prepare)
            try await press(L10n.text("settings.setup.prepare.cancel"), on: controller.guide)
            try check(approvals == 0 && controller.guide == nil, "Cancellation did not stop handoff")
            try open(.detached)
            controller.send(.install)
            try check(approvals == 0, "Detached launch cannot install")
            try await press(L10n.text("settings.guide.done"), on: controller.guide)

            try open(.prepare)
            settings.trusted = false
            try await press(L10n.text("settings.setup.prepare.install"), on: controller.guide)
            try check(
                approvals == 0 && controller.model.flow.step == .access, "Authorization changed before handoff")
            front = .settings
            try await press(L10n.text("settings.setup.openSystem"), on: controller.guide)
            try check(controller.model.flow.phase == .waiting, "Candidate did not enter setup")
            settings.trusted = true
            controller.refresh()
            try await Task.sleep(for: .milliseconds(810))
            try await press(L10n.text("settings.setup.prepare.install"), on: controller.guide)
            try check(approvals == 1, "A prepared candidate needs one explicit approval")
            try check(
                defaults.object(forKey: SetupController.welcomed) == nil
                    && defaults.object(forKey: SetupController.pending) == nil,
                "Preparation wrote regular app preferences")
        }

        private func verifyDismissal(_ desktop: SetupDesktop, defaults: UserDefaults) async throws {
            controller.stop()
            controller = nil
            var resets = 0
            var retained = 0
            var dismissed = 0
            settings.options.thumbnails = true
            front = .settings
            for _ in 0..<16 {
                settings.trusted = false
                weak var previous: SetupController?
                autoreleasepool {
                    let next = SetupController(
                        settings: settings, requested: nil, defaults: defaults, desktop: desktop,
                        recheck: { resets += 1 }, finish: { _ in dismissed += 1 })
                    previous = next
                    next.show()
                    next.send(.openPane)
                    next.send(.openPane)
                    settings.trusted = true
                    next.refresh()
                    next.guide?.performClose(nil)
                    if previous?.guide != nil { next.guide?.close() }
                }
                if previous != nil { retained += 1 }
            }
            try check(retained == 0 && dismissed == 16, "A dismissed session was retained")
            try await Task.sleep(for: .milliseconds(810))
            try check(resets == 16, "Repeated click or canceled timer triggered a check")
        }

        func run(_ directory: URL) async throws {
            try verifyDrag()
            print("Identity label", SetupIdentity.signer != nil, "legacy bundle", SetupIdentity.usesLegacyID)
            let suite = "local.pon.guide.checks." + UUID().uuidString
            guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(detail: "No test suite") }
            defer {
                controller?.stop()
                defaults.removePersistentDomain(forName: suite)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if CommandLine.arguments.contains("--live-guide") {
                try await live(directory, defaults)
                return
            }
            let desktop = SetupDesktop(
                front: { [unowned self] in self.front },
                settingsFrame: { nil },
                open: { [unowned self] url in
                    self.requests.append(url)
                    return self.openResult
                },
                reveal: { [unowned self] in self.revealed += 1 },
                interactive: false)
            settings.options.animate = false
            settings.login = false
            settings.loginPending = false
            settings.keysReady = true
            settings.mouseReady = true
            controller = SetupController(
                settings: settings, requested: nil, defaults: defaults, desktop: desktop,
                recheck: { [weak self] in self?.controller.refresh() },
                finish: { [weak self] preferences in self?.result.append(preferences) })
            controller.show()
            try await Task.sleep(for: .milliseconds(120))
            guard let guide = controller.guide else { throw Failure(detail: "No window") }
            try check(!guide.isVisible, "Window was ordered on screen")
            try await Gallery.save(guide, as: directory.appendingPathComponent("native.png"), viewOnly: true)
            try check(controller.model.flow.step == .access, "Initial step")
            let open = L10n.text("settings.setup.openSystem")
            openResult = false
            try await press(open, on: guide)
            try check(
                controller.model.failedToOpen && !defaults.bool(forKey: SetupController.pending), "Open failure")
            openResult = true
            try await press(open, on: guide)
            front = .settings
            controller.frontChanged()
            try check(requests == [SetupStep.access.privacyURL!, SetupStep.access.privacyURL!], "Privacy route")
            try check(
                controller.awaitingPermission && defaults.bool(forKey: SetupController.pending), "Resume flag")
            guard let hint = controller.hint else { throw Failure(detail: "No helper") }
            try check(!hint.isVisible, "Hint was ordered on screen")
            controller.send(.reveal)
            try checkDragTarget(hint)
            front = .finder
            controller.frontChanged()
            try check(revealed == 1 && controller.model.inFinder, "Finder guidance")
            try await press(L10n.text("settings.setup.toSystem"), on: hint)
            front = .settings
            controller.frontChanged()
            try check(requests.count == 3 && !controller.model.inFinder, "Return to settings")
            try await press(L10n.text("settings.setup.check"), on: hint)
            try check(
                controller.model.help && controller.model.flow.phase == .waiting, "Only macOS can grant access")
            settings.secure = true
            settings.trusted = true
            controller.refresh()
            try check(!controller.awaitingPermission && controller.model.flow.phase == .waiting, "Security sheet")
            settings.secure = false
            controller.refresh()
            try check(controller.model.flow.phase == .confirmed, "Grant feedback")
            settings.trusted = false
            controller.refresh()
            try await Task.sleep(for: .milliseconds(780))
            try check(
                controller.model.flow.step == .access && controller.model.flow.phase == .guide, "Stale confirmation"
            )
            settings.trusted = true
            controller.refresh()
            try await Task.sleep(for: .milliseconds(800))
            try check(controller.model.flow.step == .previews, "Advance to previews")
            try await press(open, on: guide)
            try check(requests.last == SetupStep.previews.privacyURL, "Preview route")
            try await press(L10n.text("settings.setup.back"), on: hint)
            try check(controller.model.flow.phase == .guide, "Back from helper")
            try await press(L10n.text("settings.setup.skip"), on: guide)
            try check(controller.model.flow.step == .ready && !settings.capture, "Skip optional capture")
            try await press(SetupStep.access.pane, on: guide)
            try check(controller.model.flow.inspecting && requests.count == 4, "Review without prompting")
            try await press(L10n.text("settings.setup.back"), on: guide)
            try check(controller.model.flow.step == .ready, "Return from review")
            try await press(L10n.text("settings.setup.start"), on: guide)
            try check(
                result == [true] && controller.guide == nil && controller.hint == nil, "Finish opens settings")
            try check(
                defaults.bool(forKey: SetupController.welcomed) && !defaults.bool(forKey: SetupController.pending),
                "Completion")
            try check(!settings.login, "Login was not changed")
            try check(!settings.options.animate, "Reduced motion preference changed")
            try check(requests.count == 4, "Unexpected external navigation")
            try await verifyPreparation(desktop, defaults: defaults)
            try await verifyDismissal(desktop, defaults: defaults)
            print("RESULT PASS \(checks) setup checks, \(Pane.home.title)")
        }
    }
#endif
