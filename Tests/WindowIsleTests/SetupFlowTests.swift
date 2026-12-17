import Foundation
import XCTest

@testable import Pull

final class SetupFlowTests: XCTestCase {
    private let fresh = SetupSnapshot(trusted: false, capture: false)
    private let controls = SetupSnapshot(trusted: true, capture: false)
    private let complete = SetupSnapshot(trusted: true, capture: true)
    private let missing = SetupSnapshot(trusted: true, service: .inputMissing, capture: false)
    private let reconnecting = SetupSnapshot(trusted: true, service: .reconnecting, capture: false)

    private func launch(
        _ snapshot: SetupSnapshot, background: Bool = false, setup: Bool = false,
        settings: Bool = false, welcomed: Bool = true
    ) -> SetupLaunch {
        SetupLaunch.destination(
            background: background, explicitSetup: setup, explicitSettings: settings,
            welcomed: welcomed, snapshot: snapshot)
    }

    func testExplicitRequestsOverrideSilentLaunchAndWelcome() {
        XCTAssertEqual(launch(fresh, background: true, welcomed: false), .none)
        XCTAssertEqual(launch(missing, background: true), .none)
        XCTAssertEqual(launch(complete, background: true, setup: true), .assistant)
        XCTAssertEqual(launch(fresh, background: true, settings: true, welcomed: false), .settings)
        XCTAssertEqual(launch(complete, setup: true, settings: true), .assistant)
    }

    func testForegroundLaunchDistinguishesFirstRunFromMissingRequiredAccess() {
        XCTAssertEqual(launch(fresh, welcomed: false), .assistant)
        XCTAssertEqual(launch(complete, welcomed: false), .assistant)
        XCTAssertEqual(launch(fresh), .assistant)
        XCTAssertEqual(launch(missing), .assistant)
        XCTAssertEqual(launch(reconnecting), .assistant)
        XCTAssertEqual(launch(controls), .none, "Optional thumbnails must not reopen setup")
        XCTAssertEqual(launch(complete), .none)
        XCTAssertEqual(launch(.init(trusted: true, service: .conflict, capture: false)), .settings)
    }

    func testOpeningSettingsAndReturningWithoutGrantDoesNotAdvance() {
        var flow = SetupFlow(snapshot: fresh)
        XCTAssertEqual(flow.steps, [.access, .previews, .ready])
        XCTAssertEqual(flow.step, .access)
        flow.wait()
        flow.update(fresh)
        flow.skipPreview()
        flow.advance()
        XCTAssertEqual(flow.phase, .waiting)
        XCTAssertEqual(flow.step, .access)
        XCTAssertFalse(flow.skippedPreviews)
        flow.back()
        XCTAssertEqual(flow.phase, .guide)
        flow.update(.init(trusted: false, capture: true))
        XCTAssertEqual(flow.step, .access)
        XCTAssertFalse(flow.granted(.access))
        XCTAssertEqual(flow.phase, .guide)
    }

    func testFirstRunWithWorkingListenersConfirmsEachGrantOnce() {
        var flow = SetupFlow(snapshot: fresh)
        flow.wait()
        flow.update(controls)
        XCTAssertEqual(flow.step, .access)
        XCTAssertEqual(flow.phase, .confirmed)
        flow.advance()
        XCTAssertEqual(flow.step, .previews)
        XCTAssertEqual(flow.phase, .guide)
        XCTAssertFalse(flow.steps.contains(.input))
        flow.wait()
        flow.update(complete)
        XCTAssertEqual(flow.phase, .confirmed)
        flow.update(complete)
        flow.advance()
        XCTAssertEqual(flow.step, .ready)
        XCTAssertTrue(flow.granted(.ready))
        XCTAssertTrue(flow.snapshot.previewReady)
        flow.wait()
        XCTAssertEqual(flow.phase, .guide)
    }

    func testInputGrantAloneDoesNotConfirmUntilListenersWork() {
        var flow = SetupFlow(snapshot: fresh)
        flow.update(missing)
        flow.advance()
        XCTAssertEqual(flow.step, .input)
        XCTAssertEqual(flow.steps, [.access, .input, .previews, .ready])
        flow.wait()
        flow.update(reconnecting)
        flow.advance()
        XCTAssertEqual(flow.step, .input)
        XCTAssertFalse(flow.granted(.input))
        XCTAssertFalse(flow.granted(.ready))
        flow.update(controls)
        XCTAssertEqual(flow.phase, .confirmed)
        XCTAssertTrue(flow.steps.contains(flow.step))
        flow.advance()
        XCTAssertEqual(flow.step, .previews)
        XCTAssertFalse(flow.steps.contains(.input))
    }

    func testDeepLinksCannotBypassMissingRequiredGrants() {
        for request in [SetupStep.input, .previews, .ready] {
            let flow = SetupFlow(snapshot: .init(trusted: false, capture: true), requested: request)
            XCTAssertEqual(flow.step, .access, request.rawValue)
            XCTAssertFalse(flow.inspecting)
        }
        for snapshot in [missing, reconnecting] {
            var flow = SetupFlow(snapshot: snapshot, requested: .previews)
            XCTAssertEqual(flow.step, .input)
            flow.visit(.ready)
            XCTAssertEqual(flow.step, .input)
            flow.skipPreview()
            XCTAssertFalse(flow.skippedPreviews)
        }
    }

    func testRevokingEachGrantInvalidatesPendingAdvance() {
        for (before, granted) in [(fresh, controls), (missing, controls), (controls, complete)] {
            var flow = SetupFlow(snapshot: before)
            let original = flow.step
            flow.wait()
            flow.update(granted)
            XCTAssertEqual(flow.phase, .confirmed, original.rawValue)
            flow.update(before)
            flow.advance()
            XCTAssertEqual(flow.phase, .guide, original.rawValue)
            XCTAssertEqual(flow.step, original)
            XCTAssertFalse(flow.granted(original))
        }
    }

    func testRequiredAccessLostWhileConfirmingPreviewsOrAfterFinishing() {
        var flow = SetupFlow(snapshot: controls)
        flow.update(complete)
        XCTAssertEqual(flow.phase, .confirmed)
        flow.update(.init(trusted: false, capture: true))
        flow.advance()
        XCTAssertEqual(flow.step, .access)
        XCTAssertEqual(flow.phase, .guide)
        flow.update(complete)
        flow.advance()
        XCTAssertEqual(flow.step, .ready)
        flow.update(reconnecting)
        XCTAssertEqual(flow.step, .input)
        flow.update(fresh)
        XCTAssertEqual(flow.step, .access)
    }

    func testGrantingBothPermissionsTogetherSkipsPreviewRequestUntilCaptureIsRevoked() {
        var flow = SetupFlow(snapshot: fresh)
        flow.update(complete)
        flow.advance()
        XCTAssertEqual(flow.step, .ready)
        flow.update(controls)
        XCTAssertEqual(flow.step, .previews)
        XCTAssertFalse(flow.snapshot.previewReady)
        flow.wait()
        flow.update(missing)
        XCTAssertEqual(flow.step, .input)
        XCTAssertEqual(flow.phase, .guide)
    }

    func testSkipOnlyAppliesToThisVisitAndNeverGrantsCapture() {
        var flow = SetupFlow(snapshot: controls)
        flow.wait()
        flow.skipPreview()
        XCTAssertEqual(flow.step, .ready)
        XCTAssertTrue(flow.skippedPreviews)
        XCTAssertTrue(flow.granted(.ready))
        XCTAssertFalse(flow.granted(.previews))
        XCTAssertFalse(flow.snapshot.previewReady)
        flow.update(fresh)
        XCTAssertEqual(flow.step, .access)
        flow.update(controls)
        flow.advance()
        XCTAssertEqual(flow.step, .ready)
        XCTAssertEqual(SetupFlow(snapshot: flow.snapshot).step, .previews)
    }

    func testReviewingGrantedAccessDoesNotStartANewRequest() {
        for page in [SetupStep.access, .previews] {
            var flow = SetupFlow(snapshot: complete, requested: page)
            XCTAssertEqual(flow.step, page)
            XCTAssertTrue(flow.inspecting)
            flow.wait()
            flow.advance()
            XCTAssertEqual(flow.phase, .guide)
            XCTAssertEqual(flow.step, page)
            flow.back()
            XCTAssertFalse(flow.inspecting)
            XCTAssertEqual(flow.step, .ready)
        }
        var flow = SetupFlow(snapshot: complete, requested: .previews)
        flow.update(controls)
        XCTAssertFalse(flow.inspecting)
        XCTAssertFalse(flow.granted(.previews))
        XCTAssertEqual(flow.step, .previews)
    }

    func testBlockedServiceDoesNotAskForInputOrClaimControlsAreReady() {
        for service in [SetupSnapshot.Service.paused, .locked, .conflict] {
            let blocked = SetupSnapshot(trusted: true, service: service, capture: false)
            XCTAssertFalse(blocked.needsInput)
            for start in [missing, controls, complete] {
                var flow = SetupFlow(snapshot: start)
                flow.wait()
                flow.update(blocked)
                XCTAssertEqual(flow.step, .ready, "\(start.service) → \(service)")
                XCTAssertEqual(flow.phase, .guide)
                XCTAssertFalse(flow.granted(.ready))
                XCTAssertFalse(flow.steps.contains(.input))
                flow.update(controls)
                XCTAssertEqual(flow.step, .previews)
            }
        }
    }

    func testUnavailableOrDisabledThumbnailsSkipTheOptionalPage() {
        for snapshot in [
            SetupSnapshot(trusted: true, capture: false, thumbnails: false),
            SetupSnapshot(trusted: true, capture: false, supportsCapture: false),
            SetupSnapshot(trusted: true, capture: true, thumbnails: false),
            SetupSnapshot(trusted: true, capture: true, supportsCapture: false),
        ] {
            XCTAssertFalse(snapshot.previewReady)
            var flow = SetupFlow(snapshot: controls)
            flow.wait()
            flow.update(snapshot)
            XCTAssertEqual(flow.step, .ready)
            XCTAssertEqual(flow.phase, .guide)
            XCTAssertTrue(flow.granted(.ready))
            XCTAssertEqual(flow.steps, [.access, .ready])
            flow.visit(.previews)
            XCTAssertEqual(flow.step, .ready)
            XCTAssertFalse(flow.inspecting)
            flow.update(controls)
            XCTAssertEqual(flow.step, .previews)
        }
    }

    @MainActor
    func testMissingOptionalMouseListenerDoesNotRequireInputPermission() {
        let settings = Settings(defaults: nil)
        settings.trusted = true
        settings.keysReady = true
        settings.options.controlDrag = false
        settings.options.closeControls = false
        XCTAssertFalse(settings.mouseReady)
        XCTAssertFalse(settings.waitingForTap)
        let snapshot = SetupSnapshot.read(settings)
        XCTAssertTrue(snapshot.controlsReady)
        XCTAssertFalse(SetupFlow(snapshot: snapshot).steps.contains(.input))
    }

    @MainActor
    func testReadDistinguishesSecureInputSuspensionPauseAndConflict() {
        let settings = Settings(defaults: nil)
        settings.trusted = true
        settings.mouseReady = true
        settings.keysReady = true
        settings.capture = true
        settings.options.thumbnails = false
        let initial = SetupSnapshot.read(settings)
        XCTAssertTrue(initial.controlsReady)
        XCTAssertTrue(initial.capture)
        XCTAssertFalse(initial.previewReady)
        settings.takeoverError = "fixture"
        XCTAssertEqual(SetupSnapshot.read(settings).service, .conflict)
        settings.takeoverError = nil
        settings.secure = true
        XCTAssertEqual(SetupSnapshot.read(settings).service, .locked)
        settings.secure = false
        settings.suspended = true
        XCTAssertEqual(SetupSnapshot.read(settings).service, .locked)
        settings.suspended = false
        settings.paused = true
        XCTAssertEqual(SetupSnapshot.read(settings).service, .paused)
        settings.paused = false
        XCTAssertEqual(SetupSnapshot.read(settings), initial)
    }

    func testOnlyOfferPreviewsWhenAtLeastOneEntryIsAvailable() {
        var options = Preferences()
        XCTAssertTrue(options.usesThumbnails)
        options.quickIsland = false
        XCTAssertTrue(options.usesThumbnails)
        options.controlSnap = false
        XCTAssertFalse(options.usesThumbnails)
        options.controlSnap = true
        options.controlDrag = false
        XCTAssertFalse(options.usesThumbnails)
        options.controlDrag = true
        options.edge = false
        XCTAssertFalse(options.usesThumbnails)
        options.quickIsland = true
        XCTAssertTrue(options.usesThumbnails)
        options.companions = false
        options.partnerTab = false
        XCTAssertFalse(options.usesThumbnails)
        options.companions = true
        options.thumbnails = false
        XCTAssertFalse(options.usesThumbnails)
    }

    @MainActor
    func testExistingCaptureDoesNotEnableDisabledPreviews() {
        let settings = Settings(defaults: nil)
        settings.trusted = true
        settings.keysReady = true
        settings.mouseReady = true
        settings.capture = true
        settings.options.companions = false
        settings.options.partnerTab = false
        let flow = SetupFlow(snapshot: .read(settings))
        XCTAssertTrue(flow.snapshot.capture)
        XCTAssertFalse(flow.snapshot.previewReady)
        XCTAssertEqual(flow.steps, [.access, .ready])
        XCTAssertEqual(flow.step, .ready)
    }

    @MainActor
    func testStagingRelaunchDoesNotStartASecondManager() {
        let candidate = URL(fileURLWithPath: "/out/signature-preflight/release/Pull.app")
        let normal = URL(fileURLWithPath: "/out/release/Pull.app")
        let installed = URL(fileURLWithPath: "/Applications/Pull.app")
        XCTAssertEqual(SignaturePreparation.purpose(for: candidate, requested: true), .prepare)
        XCTAssertEqual(SignaturePreparation.purpose(for: candidate, requested: false), .detached)
        XCTAssertEqual(SignaturePreparation.purpose(for: installed, requested: false), .service)
        XCTAssertEqual(SignaturePreparation.purpose(for: normal, requested: false), .service)
    }

    @MainActor
    func testOnlyActiveServiceCopiesCountAsManagers() {
        let app = URL(fileURLWithPath: "/Applications/Pull.app")
        let exe = app.appendingPathComponent("Contents/MacOS/Pull")
        let staging = URL(fileURLWithPath: "/out/signature-preflight/release/Pull.app")
        XCTAssertTrue(ServiceInstance.isManager(id: Upgrade.oldDomain, executable: exe, bundle: app))
        XCTAssertTrue(ServiceInstance.isManager(id: "local.zuozhi.Pull", executable: exe, bundle: app))
        XCTAssertFalse(ServiceInstance.isManager(id: "local.zuozhi.Pull", executable: exe, bundle: staging))
        XCTAssertFalse(ServiceInstance.isManager(id: "other", executable: exe, bundle: app))
        let legacy = URL(fileURLWithPath: "/Applications/EdgeIsland.app/Contents/MacOS/EdgeIsland")
        XCTAssertFalse(ServiceInstance.isManager(id: Upgrade.oldDomain, executable: legacy, bundle: app))
    }

    func testConcurrentServiceStartsAndRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try XCTUnwrap(ServiceInstance.claim(in: directory))
        XCTAssertNil(try ServiceInstance.claim(in: directory))
        try first.close()
        let next = try XCTUnwrap(ServiceInstance.claim(in: directory))
        try next.close()
    }

    func testPrivacyLinksAndPaneNamesAtSystemVersionBoundaries() {
        let base = "x-apple.systempreferences:com.apple.preference.security?Privacy_"
        XCTAssertEqual(SetupStep.access.privacyURL?.absoluteString, base + "Accessibility")
        XCTAssertEqual(SetupStep.input.privacyURL?.absoluteString, base + "ListenEvent")
        XCTAssertEqual(SetupStep.previews.privacyURL?.absoluteString, base + "ScreenCapture")
        XCTAssertNil(SetupStep.ready.privacyURL)
        XCTAssertEqual(SetupStep.access.paneName(major: 26), L10n.text("settings.permissions.accessibility"))
        XCTAssertEqual(SetupStep.access.paneName(major: 27), L10n.text("settings.setup.control.modern"))
        XCTAssertEqual(SetupStep.previews.paneName(major: 13), L10n.text("settings.permissions.capture"))
        XCTAssertEqual(SetupStep.previews.paneName(major: 14), L10n.text("settings.setup.capture.modern"))
        XCTAssertEqual(SetupStep.input.paneName(major: 27), L10n.text("settings.permissions.input"))
        XCTAssertEqual(SetupStep.ready.pane, "")
    }
}
