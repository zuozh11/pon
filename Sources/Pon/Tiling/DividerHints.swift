import AppKit
import PonLayout
import os

@MainActor
private final class ContactHint {
    let hint = LiveGrip()
    var arrival = SeamArrival(original: nil)
    var connected: VisibleSplit?
    var source: WindowTarget?

    private var withdrawal: Timer?

    func cancelWithdrawal() {
        withdrawal?.invalidate()
        withdrawal = nil
    }

    // A single missed estimate must not make a held grip flash.
    func follow(_ split: VisibleSplit?, windows: [WindowSwap.Surface], measured: Bool) {
        if let split, arrival.canShowGrip(split, connected: connected) {
            hint.display(split, animated: true)
        } else if !measured, split == nil, connected?.toleratesMiss(in: windows) == true {
            guard withdrawal == nil else { return }
            withdrawal = MainLoop.timer(0.035) { [weak self] timer in
                guard let self, self.withdrawal === timer else { return }
                self.withdrawal = nil
                self.hint.withdraw()
            }
            withdrawal?.fireDate = Date(timeIntervalSinceNow: 0.035)
        } else {
            cancelWithdrawal()
            if measured { connected = nil }
            hint.withdraw()
        }
    }

    func connect(_ split: VisibleSplit) {
        cancelWithdrawal()
        let local = source.map { split.approachPair(for: $0) } ?? split
        connected = local
        hint.celebrate(split, from: local)
    }
}

/// Non-interactive previews sample native drags and show a seam after placement.
/// Only Divider owns the mouse hit area and can start a linked resize.
@MainActor
final class DividerHints {
    typealias HandleState = (dragging: Bool, split: VisibleSplit?)
    private let placement: Placement
    private let handleState: () -> HandleState
    private var options: Preferences { placement.settings.options }

    init(placement: Placement, handleState: @escaping () -> HandleState) {
        self.placement = placement
        self.handleState = handleState
    }

    func shouldProbe(at point: @autoclosure () -> CGPoint) -> Bool {
        guard !landedHints.isEmpty else { return false }
        let cursor = point()
        return landedHints.values.contains { $0.band.contains(cursor) }
    }

    func yieldToHandle(_ split: VisibleSplit) {
        if !landedHints.isEmpty { retireLanding(SeamArrival.Pair(split), animated: false) }
        if !candidates.isEmpty { stop(immediate: true) }
    }

    private var contacts: [SeamArrival.Edge: ContactHint] = [:]
    private var spareHints: [ContactHint] = []
    private var layout = LayoutArrival()
    private var landingCheck: Task<Void, Never>?
    private var landedHints: [SeamArrival.Pair: (channel: ContactHint, band: CGRect, expiry: Timer)] = [:]
    private var originalsRead = false
    private var releaseTimer: Timer?
    private var departure: Task<Void, Never>?
    private var hintTracking = NativeHintTracking()
    private var grab = NativeGrabHistory()
    private var candidates: [WindowSwap.Surface] = []
    private var hintConfirmed = false
    private var sampling: Timer?
    private var nextMotionTick = -Double.infinity
    private var revision = 0
    private var reading = false
    private var nativeHint: NativeHintSnapshot?
    private var hintPress = CGPoint.zero
    private var clock = NativeHintClock()
    private var hintPoint: CGPoint { clock.point }
    private var readTrackedHint: (@Sendable () -> [WindowSwap.Surface])?

    func prepare(
        _ surfaces: [WindowSwap.Surface], read: @escaping @Sendable () -> [WindowSwap.Surface]
    ) {
        candidates = surfaces
        hintConfirmed = false
        readTrackedHint = read
    }

    func prepareNative(at point: CGPoint, in stack: [WindowSwap.Surface]) {
        guard options.divider, let snapshot = NativeHintSnapshot(press: point, in: stack),
            !options.excludes(snapshot.source.target)
        else { return }
        hintPress = point
        nativeHint = snapshot
        // A resize can start outside the AX hit. Cache only the original
        // PID + window ID, and resolve it lazily on the sampling worker.
        let cached = OSAllocatedUnfairLock(uncheckedState: AXUIElement?.none)
        prepare([snapshot.source]) {
            if snapshot.source.target.pid == SettingsAccess.pid {
                return snapshot.updating(SettingsAccess.frame(snapshot.source.target))
            }
            let element = cached.withLockUnchecked { element in
                if element == nil { element = snapshot.source.target.axElement() }
                return element
            }
            return snapshot.updating(element?.frame)
        }
    }

    func trackNative(_ source: WindowTarget, window: Window, in stack: [WindowSwap.Surface]) {
        guard options.divider, let prior = nativeHint, window.target == source,
            prior.source.target == source || prior.source.frame.contains(hintPress),
            let snapshot = NativeHintSnapshot(source: source, in: stack)
        else { return }
        if sampling != nil || prior.source.target != source {
            stop(immediate: true)
            hintConfirmed = false
        }
        nativeHint = snapshot
        // A background CGWindowList call can synchronize with the same
        // SkyLight transaction used by our main-thread overlay commit.
        // Use the verified AX handle for movement and release.
        nonisolated(unsafe) let tracked = window
        candidates = [snapshot.source]
        readTrackedHint = { snapshot.updating(tracked.frame) }
    }

    func noteNativeMotion(_ target: WindowTarget?, frame: CGRect?) {
        guard let nativeHint, let frame, nativeHint.changed(target, frame: frame) else { return }
        hintConfirmed = true
        hintTracking.classify(start: nativeHint.source.frame, frame: frame)
    }

    func start(at point: CGPoint) {
        if hintPoint != point {
            revision &+= 1
            // Wake the existing timer after event delivery. More input before
            // it fires replaces the point without scheduling additional work.
            let now = CACurrentMediaTime()
            if nativeHint != nil { grab.move(to: point, now: now) }
            if let sampling, !clock.hasPendingMove, let snapshot = nativeHint,
                (hintTracking.freeMove && grab.follows(at: now))
                    || hintTracking.canDrawGrab(
                        snapshot.source.frame, press: grab.adjustedPress(hintPress), point: point, now: now)
            {
                let delay = max(0, nextMotionTick - now)
                if sampling.fireDate.timeIntervalSinceNow > delay {
                    sampling.fireDate = Date(timeIntervalSinceNow: delay)
                }
            }
            let direction = clock.reversal
            clock.move(to: point)
            if clock.reversal != direction { grab.invalidatePreview(at: now) }
        }
        guard options.divider, let snapshot = nativeHint, sampling == nil, !handleState().dragging,
            let tracked = readTrackedHint
        else { return }
        nextMotionTick = -Double.infinity
        var nextProbe = -Double.infinity
        let screen = NSScreen.screens.first { flip($0.frame).contains(point) }
        var bounds = screen.map { flip($0.frame) } ?? .infinite
        let frequency = min(120, max(60, screen?.maximumFramesPerSecond ?? 60))
        let interval = 1.0 / Double(frequency)
        sampling = MainLoop.timer(interval, repeats: true) { [weak self] timer in
            guard let self, self.sampling === timer else { return timer.invalidate() }
            guard CGEventSource.buttonState(.combinedSessionState, button: .left) else { return self.finish() }
            let current = self.hintPoint
            if !self.reading, !bounds.contains(current),
                let display = NSScreen.screens.first(where: { flip($0.frame).contains(current) })
            {
                bounds = flip(display.frame)
                if min(120, max(60, display.maximumFramesPerSecond)) != frequency {
                    timer.invalidate()
                    self.sampling = nil
                    return self.start(at: current)
                }
            }
            let now = CACurrentMediaTime()
            let available = !self.reading && self.clock.canRead(at: now)
            let step = self.clock.advance(canCheck: available, now: now)
            var canPredict = false
            switch step {
            case .idle: return
            case .follow:
                self.nextMotionTick = now + interval
                if !self.hintConfirmed {
                    guard now >= nextProbe, available,
                        hypot(current.x - self.hintPress.x, current.y - self.hintPress.y) > 2
                    else { return }
                }
                if !available { return self.predict(snapshot) }
                let press = self.grab.adjustedPress(self.hintPress)
                canPredict = self.hintTracking.followsGrab(
                    snapshot.source.frame, press: press, point: current, now: now)
            case .check: break
            }
            let eligible =
                self.hintConfirmed && self.hintTracking.freeMove && self.contacts.isEmpty
                && !self.clock.sampledEntry && self.options.motion
            let entering =
                (canPredict || eligible)
                && snapshot.entersRange(
                    from: self.hintTracking.sample?.frame ?? snapshot.source.frame,
                    press: self.grab.adjustedPress(self.hintPress), point: current, spacing: self.options.spacing)
            let checkEntry = self.clock.sampleEntry(entering: eligible && entering)
            if canPredict && !entering { return self.predict(snapshot) }
            nextProbe = now + 0.08
            let request = self.clock
            // Draw the crossing now. Only the asynchronous result can start
            // the separation clock; it must not move the overlay backwards.
            let predicted =
                step == .follow && self.hintConfirmed
                && self.hintTracking.previewPoint(current) == current
                && (request.slow
                    || (self.hintTracking.freeMove && self.grab.previewInput(at: now) != nil)
                    || self.hintTracking.canDrawGrab(
                        snapshot.source.frame, press: self.grab.adjustedPress(self.hintPress), point: current,
                        now: now))
            if predicted { self.predict(snapshot) }
            self.reading = true
            Task { @MainActor [weak self] in
                let windows = await Task.detached(priority: .userInitiated) {
                    checkEntry ? snapshot.updating(snapshot.entryFrame()) : tracked()
                }.value
                guard let self, self.sampling === timer else { return }
                self.reading = false
                let end = CACurrentMediaTime()
                let elapsed = end - now
                if request.reversal == self.clock.reversal {
                    // A missing description says nothing about AX availability.
                    self.clock.completed(
                        at: end, elapsed: elapsed, interval: interval, empty: !checkEntry && windows.isEmpty)
                }
                guard !windows.isEmpty else {
                    // A later tick already predicted if this read missed its frame.
                    if !predicted, step == .follow, elapsed < interval { self.predict(snapshot) }
                    return
                }
                let frame = windows[snapshot.index].frame
                self.noteNativeMotion(snapshot.source.target, frame: frame)
                let seams = self.hintConfirmed ? self.matches(windows, at: snapshot.index) : nil
                // A newer event may already be reflected in this AX read.
                // The actual rectangle, never the projected one, drives contact.
                var use = self.clock.contactUse(
                    request: request, elapsed: elapsed, interval: interval,
                    matchesLatest: snapshot.confirmsContact(
                        frame: frame, from: self.grab.adjustedPress(self.hintPress),
                        request: request.point, latest: self.hintPoint, moving: self.hintTracking.moving,
                        observed: seams ?? [], matches: { self.matches($0, at: snapshot.index, projectHeld: false) }
                    ))
                let validRead = use != .evidence
                let free = validRead && self.hintTracking.freeMove && self.options.motion
                let limit = SplitSeam.maximumGap(self.options.spacing)
                var arrivals: [VisibleSplit] = []
                if self.hintTracking.moving,
                    self.grab.isEarlier(
                        frame, original: snapshot.source.frame, press: self.hintPress, now: end, freeMove: free,
                        allowTravel: free
                            && seams?.allSatisfy { split in
                                guard let i = split.targets.firstIndex(of: snapshot.source.target) else {
                                    return false
                                }
                                return split.seam.contactGap(at: i) > limit
                            } == true
                    )
                {
                    if use == .present, let seams {
                        arrivals = self.grab.arrivingContacts(
                            frame, snapshot: snapshot, press: self.hintPress,
                            now: end, observed: seams, limit: limit,
                            matches: { self.matches($0, at: snapshot.index, projectHeld: false) })
                    }
                    use = .evidence
                }
                if !validRead { self.grab.invalidatePreview(at: end) }
                // A later pointer doesn't invalidate the fact of separation.
                // One match pass drives both axes and the contact state.
                let paired =
                    self.hintTracking.freeMove && self.grab.follows(at: end) && use != .evidence
                    ? self.hintPoint : request.point
                self.refresh(
                    windows, samplePoint: paired, use: use, validRead: validRead,
                    resolved: seams, arrivals: arrivals)
                if step == .follow, !predicted, use == .evidence, elapsed < interval,
                    !self.clock.hasPendingMove, self.grab.previewInput(at: end) != nil
                {
                    self.predict(snapshot)
                }
            }
        }
    }

    private func predict(_ snapshot: NativeHintSnapshot) {
        guard hintConfirmed, !options.motion || !contacts.isEmpty else { return }
        let now = CACurrentMediaTime()
        let input = hintTracking.freeMove ? grab.previewInput(at: now) : nil
        let fixedGrab = input != nil
        if !fixedGrab { _ = hintTracking.advance(to: hintPoint) }
        let point = input.map(hintTracking.previewPoint) ?? hintPoint
        if fixedGrab { grab.recordPreview(point) }
        let windows = snapshot.preview(
            from: fixedGrab ? grab.adjustedPress(hintPress) : hintPress, to: point,
            measured: fixedGrab ? nil : hintTracking.sample, moving: hintTracking.moving)
        refresh(windows, measured: false)
    }

    private func matches(
        _ windows: [WindowSwap.Surface], at i: Int, projectHeld: Bool = true
    ) -> [VisibleSplit] {
        let screens = NSScreen.screens
        for screen in screens where flip(screen.frame).intersects(windows[i].frame) {
            let splits = VisibleSplit.liveAll(
                for: i, windows: windows, screen: flip(screen.frame), options: options,
                workArea: options.tilingArea(on: screen),
                otherScreens: screens.filter { $0 != screen }.map { flip($0.frame) },
                held: projectHeld ? contacts.values.compactMap { $0.connected } : [])
            if !splits.isEmpty { return splits }
        }
        return []
    }

    private func addContact(_ split: VisibleSplit, source: WindowTarget, original: Bool) {
        let key = SeamArrival.Edge(split, source: source)
        guard contacts[key] == nil else { return }
        let channel = spareHints.popLast() ?? ContactHint()
        channel.arrival = SeamArrival(original: original ? split : nil)
        channel.source = source
        channel.connected = original ? split.approachPair(for: source) : nil
        contacts[key] = channel
    }

    func refresh(
        _ windows: [WindowSwap.Surface], measured: Bool = true, released: Bool = false,
        samplePoint: CGPoint? = nil, use: NativeHintClock.Use = .present, validRead: Bool = true,
        resolved: [VisibleSplit]? = nil, arrivals: [VisibleSplit] = []
    ) {
        guard !windows.isEmpty, let sourceTarget = candidates.first?.target else { return }
        revision &+= 1
        if measured, let departure {
            departure.cancel()
            self.departure = nil
            reading = false
        }
        var nearby: [VisibleSplit] = []
        for source in candidates {
            guard let i = windows.firstIndex(where: { $0.target == source.target }),
                hintConfirmed || windows[i].frame != source.frame
            else { continue }
            if !hintConfirmed {
                candidates = [source]
                hintConfirmed = true
            }
            nearby = resolved ?? matches(windows, at: i)
            if !originalsRead {
                var original = windows
                original[i].frame = source.frame
                for split in matches(original, at: i) {
                    addContact(split, source: source.target, original: true)
                }
                originalsRead = true
            }
            if measured, nativeHint != nil, validRead, !released {
                grab.recordContact(
                    windows[i].frame, source: source.target, seams: nearby,
                    limit: SplitSeam.maximumGap(options.spacing))
                if use == .evidence, grab.previewInput(at: CACurrentMediaTime()) != nil {
                    let down = grab.adjustedPress(hintPress)
                    let p = CGPoint(
                        x: down.x + windows[i].frame.minX - source.frame.minX,
                        y: down.y + windows[i].frame.minY - source.frame.minY)
                    hintTracking.recordBoundary(at: p, source: source.target, seams: nearby)
                }
            }
            if measured, nativeHint != nil, use != .evidence {
                hintTracking.classify(start: source.frame, frame: windows[i].frame)
                hintTracking.accept(
                    windows[i].frame, at: samplePoint ?? hintPoint, source: source.target,
                    seams: nearby, limit: SplitSeam.maximumGap(options.spacing), flushAnchor: grab.flushAnchor)
            }
            break
        }
        var byEdge: [SeamArrival.Edge: VisibleSplit] = [:]
        for split in nearby {
            let key = SeamArrival.Edge(split, source: sourceTarget)
            addContact(split, source: sourceTarget, original: false)
            byEdge[key] = split
        }
        let now = CACurrentMediaTime()
        var verify = false
        for (key, channel) in contacts {
            let near = byEdge[key]
            let limit = SplitSeam.maximumGap(options.spacing)
            let split = near.flatMap { !$0.previewOnly && $0.seam.gap <= limit ? $0 : nil }
            if use != .present {
                guard let split, arrivals.contains(where: { SeamArrival.Pair($0) == SeamArrival.Pair(split) })
                else {
                    if options.motion { _ = channel.arrival.observe(split, use: use, now: now) }
                    continue
                }
            }
            if measured || near != nil || !options.motion { channel.cancelWithdrawal() }
            guard options.motion else {
                channel.hint.display(split, animated: false)
                continue
            }
            let action = channel.arrival.update(split, measured: measured, now: now)
            switch action {
            case .wait, .verify, .hide:
                if action == .verify { verify = true }
                channel.follow(split, windows: windows, measured: measured)
            case .show:
                if let split {
                    channel.connected = split.approachPair(for: sourceTarget)
                    channel.hint.display(split, animated: true)
                }
            case .celebrate:
                if let split {
                    layout.remember(split, token: placement.token)
                    channel.connect(split)
                }
            }
        }
        // The native frame loop already checks the next tick and the pause.
        if verify, nativeHint == nil { verifyDeparture() }
    }

    // One async measurement for all seams. Never enumerate windows on each side.
    private func verifyDeparture() {
        guard !reading, let read = readTrackedHint else {
            for channel in contacts.values { channel.arrival.retryDeparture() }
            return
        }
        reading = true
        let revision = self.revision
        let point = hintPoint
        departure = Task { @MainActor [weak self] in
            let frames = await Task.detached(priority: .userInitiated) { read() }.value
            guard let self, !Task.isCancelled else { return }
            self.reading = false
            self.departure = nil
            guard !frames.isEmpty else {
                for channel in self.contacts.values { channel.arrival.retryDeparture() }
                return
            }
            if self.revision != revision || self.hintPoint != point {
                // Preserve evidence of a real separation without moving any
                // decorations back to the stale position.
                self.noteSeparation(frames)
                return
            }
            self.refresh(frames)
        }
    }

    private func noteSeparation(_ windows: [WindowSwap.Surface]) {
        guard let target = candidates.first?.target,
            let index = windows.firstIndex(where: { $0.target == target })
        else { return }
        let held = Set(
            matches(windows, at: index)
                .filter { !$0.previewOnly && $0.seam.gap <= SplitSeam.maximumGap(options.spacing) }
                .map { SeamArrival.Edge($0, source: target) })
        for (edge, channel) in contacts where !held.contains(edge) {
            channel.arrival.confirmDeparture()
        }
    }

    // Mouse-up can precede the application's last frame, especially for native
    // resizing. Recheck once away from the event tap. A new press, cancellation
    // or an interactive grip taking over invalidates the whole release.
    func finish(control: Bool = false) {
        departure?.cancel()
        departure = nil
        guard !candidates.isEmpty, options.divider, options.motion,
            control || hintConfirmed || sampling != nil
        else { return stop() }
        sampling?.invalidate()
        sampling = nil
        reading = false
        clock = NativeHintClock()
        grab.reset()
        releaseTimer?.invalidate()
        releaseTimer = MainLoop.timer(0.045) { [weak self] timer in
            guard let self, self.releaseTimer === timer else { return }
            guard let tracked = self.readTrackedHint else { return self.stop() }
            Task { @MainActor [weak self] in
                let windows = await Task.detached(priority: .userInitiated) { tracked() }.value
                guard let self, self.releaseTimer === timer else { return }
                guard !self.handleState().dragging, self.handleState().split == nil, self.options.divider,
                    self.options.motion,
                    !CGEventSource.buttonState(.hidSystemState, button: .left)
                else { return self.stop() }
                self.refresh(windows, released: true)
                guard self.contacts.values.contains(where: { $0.hint.celebrating })
                else { return self.stop() }
                self.releaseTimer = MainLoop.timer(PonMotion.duration + 0.06) { [weak self] timer in
                    guard let self, self.releaseTimer === timer else { return }
                    self.stop()
                }
                self.releaseTimer?.fireDate = Date(timeIntervalSinceNow: PonMotion.duration + 0.06)
            }
        }
        releaseTimer?.fireDate = Date(timeIntervalSinceNow: 0.045)
    }

    func stop(immediate: Bool = false) {
        departure?.cancel()
        departure = nil
        hintTracking = NativeHintTracking()
        releaseTimer?.invalidate()
        releaseTimer = nil
        for channel in contacts.values {
            channel.cancelWithdrawal()
            channel.hint.hide(animated: !immediate && options.motion)
            if spareHints.count < 4 { spareHints.append(channel) }
        }
        contacts.removeAll()
        originalsRead = false
        sampling?.invalidate()
        sampling = nil
        reading = false
        clock = NativeHintClock()
        grab.reset()
        candidates = []
        nativeHint = nil
        readTrackedHint = nil
    }
}

extension DividerHints {
    func landed(_ target: WindowTarget, at frame: CGRect, token: Int, reserved: @escaping () -> [CGRect]) {
        guard options.divider, options.motion, placement.token == token,
            layout.landed(target, at: frame, token: token)
        else { return }
        landingCheck?.cancel()
        landingCheck = Task { @MainActor [weak self] in
            // Pair and exchange report both windows synchronously. Share a
            // single snapshot, retrying once only if the compositor trails AX.
            try? await Task.sleep(for: .seconds(SystemWindow.presentationDelay))
            for delay in [32, 55] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, self.placement.token == token,
                    self.placement.settings.running, !self.handleState().dragging,
                    self.options.divider, self.options.motion
                else { return }
                let own = SettingsWindow.visibleTarget
                let (windows, raw, layers) = await Task.detached(priority: .userInitiated) {
                    var layers: [WindowTarget.Floating] = []
                    let raw = WindowTarget.stack(including: own) { layers.append($0) }
                    return (WindowTarget.withoutFixedHelpers(raw), raw, layers)
                }.value
                guard !Task.isCancelled, self.placement.token == token, self.placement.settings.running,
                    self.options.divider, self.options.motion, !self.handleState().dragging
                else { return }
                if delay == 32, !self.layout.presented(in: windows) { continue }
                let displays = NSScreen.screens.map {
                    DragDisplay(frame: flip($0.frame), workArea: self.options.tilingArea(on: $0))
                }
                let covers = WindowStack.blockingFrames(layers, windows: raw)
                let matches = self.layout.consume(
                    token: token, windows: windows, screens: displays,
                    options: self.options, covers: covers, reserved: reserved())
                for split in matches { self.celebrateLanding(split) }
                self.landingCheck = nil
                return
            }
        }
    }

    private func celebrateLanding(_ split: VisibleSplit) {
        let key = SeamArrival.Pair(split)
        guard handleState().split.map(SeamArrival.Pair.init) != key else { return }
        let channel = spareHints.popLast() ?? ContactHint()
        channel.hint.celebrate(split, from: split)
        // A channel can be reused for the same pair before its first expiry.
        let hold = PonMotion.duration + 0.06
        let expiry = MainLoop.timer(hold) { [weak self] timer in
            guard let self, self.landedHints[key]?.expiry === timer else { return }
            self.retireLanding(key, animated: self.options.motion)
        }
        expiry.fireDate = Date(timeIntervalSinceNow: hold)
        landedHints[key] = (channel, split.hoverFrame, expiry)
    }

    private func retireLanding(_ key: SeamArrival.Pair, animated: Bool) {
        guard let (channel, _, expiry) = landedHints.removeValue(forKey: key) else { return }
        expiry.invalidate()
        let keep = spareHints.count < 4
        channel.hint.hide(animated: animated && keep)
        if keep { spareHints.append(channel) }
    }

    func cancelLanding() {
        landingCheck?.cancel()
        landingCheck = nil
        layout.cancel(placement.token)
        for key in landedHints.keys { retireLanding(key, animated: false) }
    }
}
