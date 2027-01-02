// The Mac's lid on its way down: the hidden display goes before it is shut.
import AppKit
import IOKit.hid

/// Is the lid being closed? Told by its angle, which the sensor of an Apple silicon MacBook renews 10 times a second.
/// Recorded on a real one: it is shut 0.4 s after the first drop when closed in a hurry, 1 to 1.5 s else.
struct LidFall {
    private var seen: [(at: Double, angle: Int)] = []
    /// A new angle, in degrees. True: it falls as only a closing lid does, 9 degrees in a tenth of a second, or at all
    /// below 70, where nobody works. And between 55 and 40, 3 degrees in a second and a half: a lid lowered by a slow
    /// hand has no speed to tell it by, and was seen only at its last snap, shut already. A lid that rests there, or
    /// rises, gives 2 at most (the sensor wavers by 1).
    mutating func take(_ angle: Int, at now: Double) -> Bool {
        let before = seen.last { now - $0.at > 0.08 } ?? seen.first
        let top = seen.map(\.angle).max() ?? angle
        seen = seen.filter { now - $0.at < 1.5 } + [(now, angle)]
        guard let before else { return false }
        let drop = before.angle - angle
        let dt = max(now - before.at, 0.08)
        let rate = Double(drop) / dt
        return (drop >= 9 && (angle < 85 || rate >= 70.0))
            || angle < 70 && drop >= 2 || (40..<55).contains(angle) && top - angle >= 3
    }
}

/// The lid's angle sensor, asked 20 times a second while there is a hidden display: its own reports come once a second,
/// also while the lid moves (measured), and a lid shut in a hurry takes 0.4 s. On a queue of its own, 0.6 ms each. nil on
/// a Mac that has none (desktops, some older MacBooks). It opens no permission dialog.
final class LidWatch {
    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private let device: IOHIDDevice
    private let queue = DispatchQueue(label: "chukki.lid", qos: .userInteractive)
    private var timer: DispatchSourceTimer?  // made last: one that never started may not be let go
    private var fall = LidFall()  // the timer's queue
    private var pollStep = 0.0  // the timer's queue: 1 s clamshell, 10 Hz wide open, 20 Hz below 80 deg or on a drop
    private var pollLeeway = 5  // the timer's queue, milliseconds
    private var prevAngle = 0  // the timer's queue
    private let lock = NSLock()
    private let ioLock = NSLock()
    private var last = 0
    private var paused = false
    /// Poll interval in seconds for the current lid angle, drop, and clamshell state:
    /// while shut in clamshell mode (`shut || angle == 0`), backs off to 1.0 s instead of polling at 20 Hz;
    /// while steady wide open (>= 80 deg) polls at 10 Hz; steps immediately to 20 Hz on drops or below 80 deg.
    static func pollInterval(angle: Int, prevAngle: Int, shut: Bool = false) -> Double {
        if shut || angle == 0 { return 1.0 }
        return angle < 80 || (prevAngle > 0 && prevAngle - angle >= 2) ? 0.05 : 0.10
    }
    /// Timer leeway in milliseconds for the lid sensor: 200 ms in clamshell, 20 ms while wide open (>= 100 deg),
    /// and tight 5 ms below 100 deg so rapid lid closures are still caught within 400 ms.
    static func pollLeewayMs(angle: Int, shut: Bool = false) -> Int {
        if shut || angle == 0 { return 200 }
        return angle >= 100 ? 20 : 5
    }
    private func scheduleTimer(step: Double, leewayMs: Int, immediate: Bool = false) {
        guard let timer else { return }
        pollStep = step
        pollLeeway = leewayMs
        timer.schedule(
            deadline: immediate ? .now() : .now() + step, repeating: step,
            leeway: .milliseconds(leewayMs))
    }
    /// In degrees, 0.05-0.1 s old at most; read anew while nobody watches. Any thread.
    var angle: Int {
        lock.lock()
        let isPaused = paused
        let cached = last
        lock.unlock()
        if isPaused, let fresh = read() {
            lock.lock()
            last = fresh
            lock.unlock()
            return fresh
        }
        return cached
    }
    /// Reads a fresh angle directly from IOKit (updating `last`), falling back to the cached angle on failure.
    func freshAngle() -> Int {
        guard let fresh = read() else { return angle }
        lock.lock()
        last = fresh
        lock.unlock()
        return fresh
    }
    /// Stops asking while no hidden display needs it (watchLid).
    func setPaused(_ pause: Bool) {
        lock.lock()
        let changed = paused != pause
        let cached = last
        paused = pause
        lock.unlock()
        guard changed else { return }
        queue.async { [weak self] in
            guard let self, let timer = self.timer else { return }
            if pause {
                timer.schedule(deadline: .distantFuture)
            } else {
                self.fall = LidFall()
                self.prevAngle = cached
                let shut = cached <= 3 ? (cached == 0 || lidClosed()) : false
                self.scheduleTimer(
                    step: LidWatch.pollInterval(angle: cached, prevAngle: cached, shut: shut),
                    leewayMs: LidWatch.pollLeewayMs(angle: cached, shut: shut), immediate: true)
            }
        }
    }
    /// falls: on the main thread, at each step down of a lid that closes, with the angle it was seen at and when.
    init?(_ falls: @escaping (Int, Double) -> Void) {
        // Apple's "las": page Sensors, usage Orientation
        IOHIDManagerSetDeviceMatching(
            manager, ["VendorID": 0x05AC, "PrimaryUsagePage": 0x20, "PrimaryUsage": 0x8A] as CFDictionary)
        guard let d = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>)?.first,
            IOHIDDeviceOpen(d, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess
        else { return nil }
        device = d
        guard let a = read() else {
            IOHIDDeviceClose(d, IOOptionBits(kIOHIDOptionsTypeNone))
            return nil
        }
        last = a
        prevAngle = a
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in
            guard let self, let a = self.read() else { return }
            self.lock.lock()
            let isPaused = self.paused
            self.last = a
            self.lock.unlock()
            let now = CACurrentMediaTime()
            if !isPaused {
                let shut = a <= 3 ? (a == 0 || lidClosed()) : false
                let step = LidWatch.pollInterval(angle: a, prevAngle: self.prevAngle, shut: shut)
                let leewayMs = LidWatch.pollLeewayMs(angle: a, shut: shut)
                self.prevAngle = a
                if step != self.pollStep || leewayMs != self.pollLeeway {
                    self.scheduleTimer(step: step, leewayMs: leewayMs)
                }
                if self.fall.take(a, at: now) { DispatchQueue.main.async { falls(a, now) } }
            }
        }
        self.timer = timer
        let shut = a <= 3 ? (a == 0 || lidClosed()) : false
        scheduleTimer(
            step: LidWatch.pollInterval(angle: a, prevAngle: a, shut: shut),
            leewayMs: LidWatch.pollLeewayMs(angle: a, shut: shut), immediate: true)
        timer.activate()
    }
    deinit {
        timer?.cancel()
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }
    private func read() -> Int? {
        ioLock.lock()
        defer { ioLock.unlock() }
        var b: [UInt8] = [1, 0, 0, 0, 0, 0, 0, 0]
        var n = b.count
        guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &b, &n) == kIOReturnSuccess, n >= 3 else {
            return nil
        }
        let a = Int(b[1]) | Int(b[2]) << 8
        return a <= 360 ? a : nil
    }
}

/// May the hidden display go now that the lid falls? In no other display change, never while the display/system is
/// already asleep (tearing down a virtual display while `displayState == OFF` deadlocks WindowServer), and never late:
/// a lid shut in a hurry passes 40 degrees 0.2 s before it is shut, and once it is, macOS is in a display change of its
/// own. With another screen on too: that screen can go with the lid (its cable is pulled as the Mac is taken away), and
/// the hidden display was then the last one on, behind a shut lid.
func mayLeaveLid(angle: Int, shut: Bool, sinceChange: Double, asleep: Bool = false) -> Bool {
    !asleep && angle >= 40 && !shut && sinceChange > 0.7
}
/// Hiding browsers sends synchronous AppKit/WindowServer IPCs; keep them outside the 2.6 s virtual-display
/// teardown window and never fire them while displays are asleep or the lid is shut.
func mayTuckAway(sinceChange: Double, asleep: Bool, shut: Bool) -> Bool {
    !asleep && !shut && sinceChange >= DisplayGate.quietSeconds
}
/// Calmly removes the hidden display after sustained screen lock (3.0 s, right past DisplayGate 2.6 s)
/// while hardware displays are still awake, open, and quiet, so later display sleep and clamshell lid close
/// happen with zero virtual displays alive.
func shouldTearDownStageOnLock(
    isLocked: Bool, systemAsleep: Bool, mainDisplayAsleep: Bool, lidAway: Bool, hasStage: Bool,
    dyingEmpty: Bool, lidShut: Bool, displayQuiet: Bool, sinceSpaceChange: Double
) -> Bool {
    isLocked && !systemAsleep && !mainDisplayAsleep && !lidAway && hasStage && dyingEmpty
        && !lidShut && displayQuiet && sinceSpaceChange >= 0.5
}
/// Decides whether `lidBack()` may recreate the hidden display once hardware is quiet and the lid is open.
/// Unlocked: always true. Locked: restore only on genuine human wake (`idleSeconds < 2.0` or freshly opened lid),
/// never on NotificationCenter ghost display wakes.
func mayRestoreStage(
    locked: Bool, lockStageAway: Bool, idleSeconds: Double, lidRecentlyOpened: Bool
) -> Bool {
    if locked {
        return lidRecentlyOpened || idleSeconds < 2.0
    }
    return true
}

enum CalmDrainOutcome: Equatable {
    case releaseNow
    case keepDisplay
}

/// Pure decision for finalizing a calm lock teardown when either its 1.5 s stream drain completes or a falling lid
/// preempts the drain. When preempted by a falling lid (`urgentLid == true`), releases immediately if `lidReady`
/// holds so the virtual display is never left behind a closing lid.
func resolveCalmDrainOutcome(urgentLid: Bool, lidReady: Bool, stillSafe: Bool) -> CalmDrainOutcome {
    if urgentLid { return lidReady ? .releaseNow : .keepDisplay }
    return stillSafe ? .releaseNow : .keepDisplay
}
/// Computes the exact retry delay for `lidBack()`: 1.0 s backoff while shut/asleep/inactive/waiting on a human wake,
/// else exact remaining wait across `mayComeBack` (2.0 s), `DisplayGate` (`quietSeconds`), Space change (0.5 s),
/// and swipe (`1.5 s`) plus 0.02 s margin, clamped to `>= 0.05` s (eliminating 300 ms polling overshoot).
func lidBackDelay(
    shut: Bool, asleep: Bool, sessionInactive: Bool, lockedWaitingHuman: Bool,
    sinceFall: Double, sinceRealChange: Double, sinceSpaceChange: Double, sinceFingers: Double,
    quietSeconds: Double = DisplayGate.quietSeconds
) -> Double {
    if shut || asleep || sessionInactive || lockedWaitingHuman { return 1.0 }
    let need = max(
        2.0 - sinceFall,
        quietSeconds - sinceRealChange,
        0.5 - sinceSpaceChange,
        1.5 - sinceFingers)
    return need > 0 ? max(0.05, need + 0.02) : 0.3
}
/// May a new one come? Your screen is up and has stood still, at 50 degrees or more: from there a slow hand is still
/// seen in time (LidFall). Never behind a shut lid, whatever other screen is on: macOS made one that came there the
/// main display, with the canvas on it, and that screen's cable can be pulled, which leaves it alone behind the lid.
func mayComeBack(angle: Int, shut: Bool, sinceFall: Double) -> Bool {
    !shut && angle >= 50 && sinceFall > 2
}

/// Legacy single-sample high-angle check preserved for existing off-screen tests.
func shouldConfirmHighAngleLidFall(seen: Int, nowAngle: Int) -> Bool {
    seen < 85 || nowAngle < seen || nowAngle < 85
}

/// Immediate zero-delay teardown for `< 70°` (leaves > 350 ms margin even on a fast 400 ms lid slam).
/// For `70°..95°` (and above), requires a 100 ms 2-sample confirmation proving continued downward velocity:
/// `nowAngle <= seen - 4` AND (`nowAngle < 82` || sustained downward rate `>= 90°/s` across 2 samples),
/// eliminating false-positive virtual display churn from normal ergonomic screen tilts at 84°–86°.
func shouldConfirmLidFallVelocity(
    seen: Int, midAngle: Int, nowAngle: Int, dt: Double = 0.10
) -> Bool {
    if seen < 70 { return true }
    guard nowAngle <= seen - 4 else { return false }
    if nowAngle < 82 { return true }
    let half = max(dt * 0.5, 0.04)
    let r1 = Double(seen - midAngle) / half
    let r2 = Double(midAngle - nowAngle) / half
    return min(r1, r2) >= 90.0
}

private var lidConfirmGenByCanvas: [ObjectIdentifier: Int] = [:]
private var pendingCalmTeardownByCanvas: [ObjectIdentifier: (_ urgentLid: Bool, _ lidReady: Bool) -> Void] = [:]

extension CanvasView {
    /// Wait 3.0 s after lock/screensaver before calmly removing the hidden display (past DisplayGate 2.6 s, well
    /// before macOS's display-off). Fast User Switching and sensor-less laptops use `DisplayGate.quietSeconds + 0.1`.
    static let lockStageTeardownDelay: Double = 3.0
    /// Calm teardown drains `Tile.ending` up to 1.5 s so `replayd` finishes stopping every `SCStream` before
    /// `CGVirtualDisplay` is released. Urgent fast lid-slam keeps 60 ms (`urgentLidDrainTimeout`).
    static let calmStageDrainTimeout: Double = 1.5
    static let urgentLidDrainTimeout: Double = 0.06
    /// 100 ms 2-sample confirmation window for 70°–95° lid-fall triggers.
    static let highAngleLidConfirmDelay: Double = 0.10

    private var needsPreventiveTeardown: Bool {
        isScreenLocked || isScreenSaverActive || sessionInactive
    }

    func cancelLockStageTeardown() {
        lockStageWork?.cancel()
        lockStageWork = nil
    }

    func scheduleLockStageTeardown(delay: Double = CanvasView.lockStageTeardownDelay) {
        cancelLockStageTeardown()
        guard !Tile.quitting, needsPreventiveTeardown, !systemAsleep, !lidAway, !stages.isEmpty else { return }
        let sensorlessLaptop = lidWatch == nil && hasBuiltInLid()
        let effectiveDelay =
            (sessionInactive || sensorlessLaptop) ? min(delay, DisplayGate.quietSeconds + 0.1) : delay
        let item = DispatchWorkItem { [weak self] in
            self?.performLockStageTeardown()
        }
        lockStageWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, effectiveDelay), execute: item)
    }

    private func performLockStageTeardown() {
        lockStageWork = nil
        guard !Tile.quitting, needsPreventiveTeardown, !systemAsleep, !lidAway, !stages.isEmpty else {
            return
        }
        let now = CACurrentMediaTime()
        let mainAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let shut = lidClosed()
        let sinceReal = now - DisplayGate.lastReal
        let sinceSpace = now - Tile.lastSpaceChangeAt
        let quiet = sinceReal > DisplayGate.quietSeconds
        guard
            shouldTearDownStageOnLock(
                isLocked: needsPreventiveTeardown, systemAsleep: systemAsleep, mainDisplayAsleep: mainAsleep,
                lidAway: lidAway, hasStage: !stages.isEmpty, dyingEmpty: dying.isEmpty,
                lidShut: shut, displayQuiet: quiet, sinceSpaceChange: sinceSpace)
        else {
            if needsPreventiveTeardown, !systemAsleep, !mainAsleep, !shut, !lidAway, !stages.isEmpty {
                let wait = max(
                    0.5, DisplayGate.remaining(at: now) + 0.1,
                    sinceSpace < 0.5 ? 0.5 - sinceSpace + 0.1 : 0)
                scheduleLockStageTeardown(delay: wait)
            }
            return
        }
        let whyLabel = sessionInactive ? "session" : (isScreenSaverActive && !isScreenLocked ? "screensaver" : "lock")
        performCalmStageTeardown(whyLabel: whyLabel)
    }

    private func performCalmStageTeardown(whyLabel: String) {
        guard !Tile.quitting, !systemAsleep, !lidAway, let display = stages.first else { return }
        let now = CACurrentMediaTime()
        fellAt = now
        lidAway = true
        lockStageAway = true
        syncPerfOutOfSight()
        log("\(whyLabel): calm hidden display teardown while display is on")
        lidPage = page != nil
        tuckedOnce = false
        lidFront = Self.resolveLidFront(
            onActiveSpace: window?.isOnActiveSpace == true,
            appActive: NSApp.isActive,
            familyFront: familyFront,
            wasFrontBeforeLock: wasFrontBeforeLock,
            isLockedOrAsleep: true)
        let ts = Array(tiles.values) + (pip.map { [$0] } ?? [])
        if !Tile.quitting {
            stopWindowRecording()
            leaveTile(why: "no stage", yours: true)
            leavePip()
            endDirect(keep: true)
            tiles.values.forEach { if $0.window != nil, $0.paused != .minimized { $0.hold(nil) } }
            picturesKept = true
            playBar?.eq.end()
            tiles.values.forEach { $0.rest() }
            pip?.rest()
        }
        pipAt = nil
        stages = []
        places = []
        stageBounds = Area()
        Tile.stages = []
        Tile.areas = [:]
        var gone: CGVirtualDisplay? = display
        let canvasKey = ObjectIdentifier(self)
        let finish: (_ urgentLid: Bool, _ lidReady: Bool) -> Void = { [weak self] urgentLid, lidReady in
            pendingCalmTeardownByCanvas.removeValue(forKey: canvasKey)
            guard let self, let d = gone else { return }
            gone = nil
            let stillSafe =
                !Tile.quitting && self.needsPreventiveTeardown && !self.systemAsleep && !lidClosed()
                && CGDisplayIsAsleep(CGMainDisplayID()) == 0
            switch resolveCalmDrainOutcome(urgentLid: urgentLid, lidReady: lidReady, stillSafe: stillSafe) {
            case .releaseNow:
                log(
                    urgentLid
                        ? "lid: preempted \(whyLabel) calm drain, hidden display removed immediately"
                        : "\(whyLabel): hidden display removed cleanly before display sleep")
                self.stageLayoutNeeded = false
                self.stageMoveDeferred = false
                self.clearStage()
                for t in self.tiles.values {
                    t.staged = false
                    t.region = nil
                }
                self.pip?.staged = false
                self.pip?.region = nil
                self.pipStageFrame = nil
                if !Tile.quitting, let p = self.page {
                    self.lidPageWas = (id: p.id, size: p.was)
                    self.cleanupInterruptedPageFull(self.tiles[p.id], clearFocusFull: p.mine)
                }
                DisplayGate.markChanged()
                self.stageAt = CACurrentMediaTime()
                self.watchLid()
                self.lidBack(delay: DisplayGate.quietSeconds + 0.1)
            case .keepDisplay:
                self.stages = [d]
                self.lidAway = false
                self.lockStageAway = false
                self.syncPerfOutOfSight()
                self.lidPage = false
                self.lidPageWas = nil
                self.lidFront = false
                self.whereStages()
                self.ensureStagePlaces()
                self.tiles.values.forEach { if $0.staged { $0.hold(0) } }
                self.picturesKept = false
                self.settled = false
                self.streamsCheckDue = true
                self.restoreFocusAnchorIfNeeded(reactivate: true)
                self.wake()
                log("\(whyLabel): teardown aborted (active or display slept mid-drain), hidden display stays")
            }
        }
        // Register so `performLidFall` can preempt the 1.5 s calm drain immediately if the lid starts closing.
        pendingCalmTeardownByCanvas[canvasKey] = finish
        // Calm teardown drains both in-flight stream setups and async SCStream.stopCapture (`Tile.ending`)
        // up to 1.5 s off-main so `replayd` never holds a live stream on a vanishing CGDirectDisplayID.
        let stopGroup = DispatchGroup()
        Tile.drainAllSetups(tiles: ts, in: stopGroup)
        let drainTimeout = Self.calmStageDrainTimeout
        DispatchQueue.global(qos: .userInitiated).async {
            let deadline = DispatchTime.now() + drainTimeout
            _ = stopGroup.wait(timeout: deadline)
            _ = Tile.ending.wait(timeout: deadline)
            DispatchQueue.main.async { finish(false, false) }
        }
    }

    /// Captures whether Chukki or one of its tiled browsers owned the active Space when locking or sleeping.
    /// If `loginwindow` already took frontmost before the distributed lock notification arrived, falls back to
    /// the last non-`loginwindow` frontmost app recorded while unlocked and awake.
    static func shouldCaptureFrontBeforeLock(
        onActiveSpace: Bool, appActive: Bool, familyFront: Bool,
        frontIsLoginWindow: Bool, lastNonLoginFrontWasOurs: Bool
    ) -> Bool {
        guard onActiveSpace else { return false }
        if appActive || familyFront { return true }
        return frontIsLoginWindow && lastNonLoginFrontWasOurs
    }

    /// Resolves whether the canvas should reclaim focus after a lid cycle. While locked or asleep, `loginwindow`
    /// owns frontmost app status, so fall back to `wasFrontBeforeLock` captured before lock or sleep began.
    static func resolveLidFront(
        onActiveSpace: Bool, appActive: Bool, familyFront: Bool,
        wasFrontBeforeLock: Bool, isLockedOrAsleep: Bool
    ) -> Bool {
        if isLockedOrAsleep { return wasFrontBeforeLock }
        return onActiveSpace && (appActive || familyFront)
    }

    /// True when macOS pushed Chukki off-Space at unlock after a lid close where Chukki was frontmost and the user
    /// has not swiped, clicked, or typed since unlocking.
    static func shouldReturnAfterLidUnlock(
        lidFront: Bool, onActiveSpace: Bool, lockedOrAsleep: Bool,
        fingersAt: Double, lastClickAt: Double, unlockAt: Double,
        now: Double = 0, maxAge: Double? = nil,
        handsOffSinceUnlock: Bool, isModalOpen: Bool
    ) -> Bool {
        guard lidFront, !onActiveSpace, !lockedOrAsleep, !isModalOpen, unlockAt > 0 else { return false }
        if let maxAge, now > 0, now - unlockAt > maxAge { return false }
        return fingersAt < unlockAt && lastClickAt < unlockAt && handsOffSinceUnlock
    }

    /// Snapshots `wasFrontBeforeLock` and `lockedAt` on the first lock, screensaver, or sleep notification only,
    /// so a follow-up notification (such as `screensDidSleep` after `screenIsLocked`) cannot clobber `true` with `false`.
    func captureFrontBeforeLock(now: Double = CACurrentMediaTime()) {
        guard !isLockedOrSaver, !systemAsleep else { return }
        let frontIsLogin = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
        wasFrontBeforeLock = Self.shouldCaptureFrontBeforeLock(
            onActiveSpace: window?.isOnActiveSpace == true,
            appActive: NSApp.isActive,
            familyFront: familyFront,
            frontIsLoginWindow: frontIsLogin,
            lastNonLoginFrontWasOurs: lastNonLoginFrontWasOurs)
        lockedAt = now
    }

    #if HOOKS
        func testRegisterPendingCalmTeardown(_ block: @escaping (_ urgentLid: Bool, _ lidReady: Bool) -> Void) {
            pendingCalmTeardownByCanvas[ObjectIdentifier(self)] = block
        }
        func testClearPendingCalmTeardown() {
            pendingCalmTeardownByCanvas.removeValue(forKey: ObjectIdentifier(self))
        }
    #endif

    /// macOS makes a hidden display that is left alone behind a shut lid the main one, moves every window to it and
    /// builds its menu bars, all inside one display change. In 3 of 22 lid closes the window server waited for itself
    /// in there for ever, and the Mac was gone (`Fence::resolve_batches` under `reconfigure_displays`). Shut with no
    /// hidden display, a lid makes no display change at all (6 of 6). So it goes as the lid falls: that takes the window
    /// server 0.16 s, and even a lid shut in a hurry leaves 0.4 s.
    func lidFalls(seen: Int, at seenAt: Double) {
        fellAt = CACurrentMediaTime()
        let key = ObjectIdentifier(self)
        // If a calm lock teardown is currently draining streams (up to 1.5 s), preempt it immediately on a falling lid
        // so the virtual display is released before the lid closes.
        if lidAway, pendingCalmTeardownByCanvas[key] != nil {
            lidConfirmGenByCanvas.removeValue(forKey: key)
            return performLidFall(seen: seen, at: seenAt)
        }
        guard !lidAway, !stages.isEmpty, let lid = lidWatch else { return }
        guard seen >= 70 else {
            lidConfirmGenByCanvas.removeValue(forKey: key)
            return performLidFall(seen: seen, at: seenAt)
        }
        if lidConfirmGenByCanvas[key] != nil { return }
        let gen = (lidConfirmGenByCanvas[key] ?? 0) &+ 1
        lidConfirmGenByCanvas[key] = gen
        let confirmDelay = Self.highAngleLidConfirmDelay
        let halfDelay = confirmDelay * 0.5
        DispatchQueue.main.asyncAfter(deadline: .now() + halfDelay) { [weak self, weak lid] in
            guard let self, let lid, lidConfirmGenByCanvas[key] == gen else { return }
            DispatchQueue.global(qos: .userInteractive).async { [weak self, weak lid] in
                guard let lid else {
                    DispatchQueue.main.async {
                        if lidConfirmGenByCanvas[key] == gen { lidConfirmGenByCanvas.removeValue(forKey: key) }
                    }
                    return
                }
                let midAngle = lid.freshAngle()
                if midAngle < 70 {
                    DispatchQueue.main.async {
                        guard let self, lidConfirmGenByCanvas[key] == gen else { return }
                        lidConfirmGenByCanvas.removeValue(forKey: key)
                        guard
                            (self.lidAway && pendingCalmTeardownByCanvas[key] != nil)
                                || (!self.lidAway && !self.stages.isEmpty)
                        else { return }
                        self.performLidFall(seen: midAngle, at: seenAt)
                    }
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + halfDelay) { [weak self, weak lid] in
                    guard let self, lidConfirmGenByCanvas[key] == gen else { return }
                    DispatchQueue.global(qos: .userInteractive).async { [weak self, weak lid] in
                        guard let lid else {
                            DispatchQueue.main.async {
                                if lidConfirmGenByCanvas[key] == gen { lidConfirmGenByCanvas.removeValue(forKey: key) }
                            }
                            return
                        }
                        let confirmed = lid.freshAngle()
                        DispatchQueue.main.async {
                            guard let self, lidConfirmGenByCanvas[key] == gen else { return }
                            lidConfirmGenByCanvas.removeValue(forKey: key)
                            guard
                                (self.lidAway && pendingCalmTeardownByCanvas[key] != nil)
                                    || (!self.lidAway && !self.stages.isEmpty)
                            else { return }
                            guard
                                shouldConfirmLidFallVelocity(
                                    seen: seen, midAngle: midAngle, nowAngle: confirmed, dt: confirmDelay)
                            else {
                                log(
                                    "lid: adjusted to \(confirmed) degrees (stopped from \(seen)), hidden display stays"
                                )
                                return
                            }
                            self.performLidFall(seen: confirmed, at: seenAt)
                        }
                    }
                }
            }
        }
    }

    private func performLidFall(seen: Int, at seenAt: Double) {
        fellAt = CACurrentMediaTime()
        if lidAway, let pendingCalm = pendingCalmTeardownByCanvas[ObjectIdentifier(self)] {
            let now = CACurrentMediaTime()
            let angle = lidWatch?.angle ?? seen
            let asleep = systemAsleep || CGDisplayIsAsleep(CGMainDisplayID()) != 0
            let since = min(now - DisplayGate.lastReal, now - Tile.lastSpaceChangeAt)
            let lidReady = mayLeaveLid(angle: angle, shut: lidClosed(), sinceChange: since, asleep: asleep)
            if lidReady {
                pendingCalm(true, true)
            }
            return
        }
        guard !lidAway, let display = stages.first, let lid = lidWatch else { return }
        var why = ""
        let ready = {
            let (angle, shut, now) = (lid.angle, lidClosed(), CACurrentMediaTime())
            let asleep = self.systemAsleep || CGDisplayIsAsleep(CGMainDisplayID()) != 0
            let since = min(now - DisplayGate.lastReal, now - Tile.lastSpaceChangeAt)
            let screens = realDisplays(not: self.hiddenIDs).count
            // how late this thread was: a lid shut in a hurry leaves 0.4 s in all
            why = String(
                format:
                    "seen at %d degrees %.0f ms ago, now %d degrees, shut %d, asleep %d, %d screens, last change %.1f s ago",
                seen, (now - seenAt) * 1000, angle, shut ? 1 : 0, asleep ? 1 : 0, screens, since)
            return mayLeaveLid(angle: angle, shut: shut, sinceChange: since, asleep: asleep)
        }
        // two at once (setLive changes them) is a risk of its own
        guard dying.isEmpty, ready() else {
            // asked again at each angle the sensor gives: said once a second
            guard fellAt - lidStaySaid > 1 else { return }
            lidStaySaid = fellAt
            return log(
                "lid: it falls, the hidden display stays (\(why)\(dying.isEmpty ? "" : ", another one is ending"))")
        }
        cancelLockStageTeardown()
        lockStageAway = false
        lidAway = true
        syncPerfOutOfSight()
        log("lid: it falls, the hidden display goes (\(why))")
        lidPage = page != nil
        tuckedOnce = false
        lidFront = Self.resolveLidFront(
            onActiveSpace: window?.isOnActiveSpace == true,
            appActive: NSApp.isActive,
            familyFront: familyFront,
            wasFrontBeforeLock: wasFrontBeforeLock,
            isLockedOrAsleep: isLockedOrSaver || systemAsleep || screenLocked())
        let ts = Array(tiles.values) + (pip.map { [$0] } ?? [])
        if !Tile.quitting {
            stopWindowRecording()
            leaveTile(why: "no stage", yours: true)
            leavePip()
            // Tear down triple-buffered Metal drawables immediately before sleep while copying the newest frame
            // onto `t.layer.contents` so an aborted partial lid close also recovers seamlessly without flicker.
            endDirect(keep: true)
            // their last picture until the window is at its place again (reached)
            tiles.values.forEach { if $0.window != nil, $0.paused != .minimized { $0.hold(nil) } }
            picturesKept = true
            // Defer clearing `page`/`full` and restoring `p.was` until `go` confirms the hidden display actually
            // drops so an aborted partial lid close preserves active full-screen video cleanly.
            playBar?.eq.end()
            tiles.values.forEach { $0.rest() }
            pip?.rest()
        }
        pipAt = nil
        stages = []
        places = []
        stageBounds = Area()
        Tile.stages = []
        Tile.areas = [:]
        var gone: CGVirtualDisplay? = display
        let go = { [weak self] in
            guard let self, let d = gone else { return }
            gone = nil
            if ready() {
                log("lid: the hidden display goes now, at \(lid.angle) degrees")
                self.stageLayoutNeeded = false
                self.stageMoveDeferred = false
                self.clearStage()
                for t in self.tiles.values {
                    t.staged = false
                    t.region = nil
                }
                self.pip?.staged = false
                self.pip?.region = nil
                self.pipStageFrame = nil
                if !Tile.quitting, let p = self.page {  // its Space goes to your screen
                    // Skip `takeSize(t, p.was)` while Chrome is still in native full screen; restore cleanly
                    // on wake after `pagesOut` completes.
                    self.lidPageWas = (id: p.id, size: p.was)
                    self.cleanupInterruptedPageFull(self.tiles[p.id], clearFocusFull: p.mine)
                }
            } else {
                // too late: it stays, and layoutStage goes on with it
                self.stages = [d]
                self.lidAway = false
                self.syncPerfOutOfSight()
                self.lidPage = false
                self.lidPageWas = nil
                self.lidFront = false
                self.whereStages()
                self.tiles.values.forEach { if $0.staged { $0.hold(0) } }
                self.picturesKept = false
                self.settled = false
                self.streamsCheckDue = true
                self.restoreFocusAnchorIfNeeded(reactivate: true)
                self.wake()
                log("lid: too late, the hidden display stays (\(why))")
                // a lid that stops halfway changes no display, and nothing else lays out the places again
                return DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self, !self.lidAway else { return }
                    self.layoutStage()
                    self.settled = false
                    self.wake()
                }
            }
            DisplayGate.markChanged()
            self.stageAt = CACurrentMediaTime()
            self.lidBack()
        }
        // Behind the stops of every tile's stream (including PiP and Tile.setup), bounded by 0.06 s in case a
        // startCapture in front of them takes longer.
        let stopGroup = DispatchGroup()
        Tile.drainAllSetups(tiles: ts, in: stopGroup)
        stopGroup.notify(queue: .main, execute: go)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.urgentLidDrainTimeout, execute: go)
    }
    /// The lid is watched while there is a hidden display, also with your screen asleep or during fast user
    /// switching until the calm teardown removes the hidden display: shut then, it is the same freeze.
    /// And while the display is away: a lid that goes on falling must not look as if it had stood still (mayComeBack).
    func watchLid() {
        lidWatch?.setPaused(
            !CanvasView.lidNeeded(stages: stages.count, away: lidAway, sessionInactive: sessionInactive))
    }
    static func lidNeeded(stages: Int, away: Bool, sessionInactive: Bool = false) -> Bool {
        stages > 0 || (away && !sessionInactive)
    }
    /// Wakes `lidBack()` immediately on system wake or display parameter changes instead of waiting for 1 s backoff.
    func nudgeLidBack() {
        // a page on its way out of full screen (outs) is a display change of its own: its end asks lidBack
        guard lidAway, !Tile.quitting, outs.isEmpty else { return }
        lidBack(delay: 0.05)
    }
    /// What lidBack asked before it queued the hidden display, asked again when the queue runs it.
    static func lidBackStillSafe(
        quitting: Bool, asleep: Bool, mainAsleep: Bool, sessionInactive: Bool, lidAway: Bool, shut: Bool, angle: Int,
        sinceFall: Double, sinceSpace: Double, sinceFingers: Double, noStage: Bool
    ) -> Bool {
        !quitting && !asleep && !mainAsleep && !sessionInactive && lidAway && noStage
            && mayComeBack(angle: angle, shut: shut, sinceFall: sinceFall) && sinceSpace >= 0.5 && sinceFingers >= 1.5
    }
    /// lidBackStillSafe with the live values, as the display queue asks it just before it runs.
    func lidBackSafeNow() -> Bool {
        let now = CACurrentMediaTime()
        return Self.lidBackStillSafe(
            quitting: Tile.quitting, asleep: systemAsleep, mainAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0,
            sessionInactive: sessionInactive, lidAway: lidAway, shut: lidClosed(), angle: lidWatch?.angle ?? 110,
            sinceFall: now - fellAt, sinceSpace: now - Tile.lastSpaceChangeAt, sinceFingers: now - fingersAt,
            noStage: stages.isEmpty && dying.isEmpty)
    }
    /// The lid is open and you are back, or it never closed: a new hidden display, as at a launch. Asked until then,
    /// through a quit too: you can open the app again before it has ended.
    private func lidBack(delay: Double = 0.3) {
        lidBackGen &+= 1
        let gen = lidBackGen
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.lidAway, self.lidBackGen == gen else { return }
            let now = CACurrentMediaTime()
            let shut = lidClosed()
            let angle = self.lidWatch?.angle ?? 110
            if shut || angle < 50 {
                self.lidSawClosed = true
            } else if self.lidSawClosed {
                self.lidSawClosed = false
                self.lidOpenedAt = now
            }
            let mainAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
            let locked = self.isLockedOrSaver || screenLocked()
            self.lidRest(shut: shut, outside: outsideScreen(), locked: locked)
            if !self.lidRests,
                mayTuckAway(
                    sinceChange: now - DisplayGate.lastReal, asleep: self.systemAsleep || mainAsleep, shut: shut)
            {
                self.tuckAway()
            }
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Tile.anyInput)
            let restoreAllowed = mayRestoreStage(
                locked: locked, lockStageAway: self.lockStageAway, idleSeconds: idle,
                lidRecentlyOpened: now - self.lidOpenedAt < 10.0)
            let sinceFall = now - self.fellAt
            let sinceReal = now - DisplayGate.lastReal
            let sinceSpace = now - Tile.lastSpaceChangeAt
            let sinceFingers = now - fingersAt
            // Behind the lock screen only pre-warm on a genuine human wake (recent input or lid open), never on
            // ghost NotificationCenter display wakes, and never while another Fast User Switch session owns the console.
            guard !Tile.quitting, !self.systemAsleep, !mainAsleep, !self.sessionInactive, hasRealDisplay(not: []),
                restoreAllowed,
                mayComeBack(angle: angle, shut: shut, sinceFall: sinceFall),
                // not isQuiet: the brightness fades and the unlock after a lid opens kept it waiting for 5 to 9 s
                sinceReal > DisplayGate.quietSeconds,
                sinceSpace >= 0.5, sinceFingers >= 1.5
            else {
                let nextDelay = lidBackDelay(
                    shut: shut, asleep: self.systemAsleep || mainAsleep, sessionInactive: self.sessionInactive,
                    lockedWaitingHuman: locked && !restoreAllowed,
                    sinceFall: sinceFall, sinceRealChange: sinceReal,
                    sinceSpaceChange: sinceSpace, sinceFingers: sinceFingers)
                return self.lidBack(delay: nextDelay)
            }
            // a page still in full screen: out first, a change of its own
            if self.lidPage {
                self.lidPage = false
                let asked = CACurrentMediaTime()
                return self.pagesOut { [weak self] _ in
                    guard let self else { return }
                    self.restoreLidPageWas()
                    // out since the display went (its answer comes after 0.7 s then): no change now, so no wait for one
                    if CACurrentMediaTime() - asked > 1 { DisplayGate.markChanged() }
                    self.lidBack()
                }
            }
            let wantScale = currentStagePixelScale(slotWidth: CanvasView.tileSize.width)
            if wantScale != currentStageScale {
                log("lid: stage scale promoted from \(currentStageScale)x to \(wantScale)x on lid open")
            }
            DisplayGate.enqueue(
                kind: .stageCreate,
                coalesceKey: "makeStage",
                shouldRun: { [weak self] in
                    // The queue can hold this up to a quiet window: the lid, a swipe or fingers may have moved since
                    // lidBack looked, so the same checks again before a hidden display is made.
                    self?.lidBackSafeNow() ?? false
                },
                onDrop: { [weak self] in
                    guard let self, !Tile.quitting, self.lidAway, self.stages.isEmpty else { return }
                    self.lidBack(delay: DisplayGate.quietSeconds)
                }
            ) { [weak self] in
                guard let self else { return }
                self.restoreLidPageWas()
                self.lidAway = false
                self.lockStageAway = false
                self.syncPerfOutOfSight()
                let lockedNow = self.isLockedOrSaver || screenLocked()
                log(lockedNow ? "lock: pre-warming hidden display for unlock" : "lid: open, a new hidden display")
                self.makeStage()
                self.untuckLater()
                // If pre-warmed behind the lock screen or screensaver and nobody unlocks, calmly tear it back down before display sleep.
                if self.isScreenLocked || self.isScreenSaverActive {
                    self.scheduleLockStageTeardown()
                }
            }
        }
    }
    /// Restores a window that was in page full screen when the lid closed: resizes to `focusSize` when Focus Mode
    /// remained active on that tile, else restores its pre-page-full size.
    func restoreLidPageWas() {
        guard let saved = lidPageWas else { return }
        lidPageWas = nil
        guard let t = tiles[saved.id], page == nil else { return }
        if full?.id == saved.id {
            sizeLanded(t, focusSize, immediate: true)
            cam = tileView(t)
            fly = nil
            steering = nil
            apply()
        } else {
            takeSize(t, saved.size)
        }
    }

    /// The lid is shut and you work on another screen. No hidden display comes there (mayComeBack), so the browsers show
    /// on that screen as plain windows until the lid opens; then they hide once more, until their windows have their
    /// places. The tiles keep their last pictures all the while.
    func lidRest(shut: Bool, outside: Bool, locked: Bool) {
        if lidRests {
            guard !shut else { return }
            lidRests = false
            tuckedOnce = false
            log("lid: it opens, the browsers wait for their places")
        } else if shut, outside, !locked {
            lidRests = true
            lidFront = false  // hours can pass: the canvas does not come to the front for what was before
            wasFrontBeforeLock = false
            lockedAt = 0
            let pids = tucked
            tucked = []
            pids.forEach { NSRunningApplication(processIdentifier: $0)?.unhide() }
            log("lid: shut with another screen on, \(pids.count) browsers show there until it opens")
        }
    }
    /// macOS puts the windows of a display that is gone on your desktop, and at the unlock it goes to that desktop when
    /// their browser is the active app. So the browsers are hidden until their windows are back at their places, and
    /// the canvas is active when it was in front. Not at the removal itself: that moment is for the display alone.
    private func tuckAway() {
        guard !tuckedOnce, !Tile.quitting else { return }
        tuckedOnce = true  // once a fall: asked again and again, it would take the keyboard from you
        let pids = Set(tiles.values.filter { $0.window != nil }.compactMap(\.pid))
        guard !pids.isEmpty else { return }
        if lidFront { NSApp.activate(ignoringOtherApps: true) }
        // hide() answers false and hides them all the same (macOS 27), so its answer counts for nothing
        let apps = pids.compactMap { NSRunningApplication(processIdentifier: $0) }.filter { !$0.isHidden }
        tucked.formUnion(apps.map(\.processIdentifier))  // some can still be hidden from a lid close a moment ago
        apps.forEach { $0.hide() }
        log("lid: \(apps.count) browsers hidden until their windows have their places")
    }
    /// A window that does not come back to its place keeps no browser hidden for long. Behind the lock screen macOS moves
    /// no window, however long you are away: shown there, the browsers lay on your desktop at the unlock.
    func untuckLater(_ wait: Double = 5) {
        untuckGen &+= 1
        let gen = untuckGen
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, !self.lidAway, self.untuckGen == gen else { return }
            screenLocked() ? self.untuckLater(wait) : self.untuck()
        }
    }
    /// You unlocked the Mac: the windows that wait go to their places now, not at their next look seconds later, and only
    /// now does the time run for their browsers.
    func unlocked() {
        guard !lidAway else { return }
        ensureStagePlaces()
        if !places.isEmpty {
            for t in tiles.values where !t.staged && t.window != nil && t.paused != .minimized { stageIt(t) }
        }
        if picturesKept {
            untuckLater()
        } else if tucked.isEmpty {
            wasFrontBeforeLock = false
            lockedAt = 0
            lidFront = false
        }
    }
    /// All windows of the hidden browsers are at their places (reached), or it took too long, or the app quits.
    func untuck() {
        picturesKept = false
        // Release any lingering hold on staged/non-full-screen tiles so nothing stays frozen after lid-open timeout.
        for t in tiles.values where t.staged && page?.id != t.id { t.hold(0) }
        restoreFocusAnchorIfNeeded(reactivate: false)
        let restoreFront = lidFront
        let hadTucked = !tucked.isEmpty
        if hadTucked {
            let pids = tucked
            tucked = []
            pids.forEach { NSRunningApplication(processIdentifier: $0)?.unhide() }
            log("lid: the browsers show again")
        }
        guard restoreFront else {
            wasFrontBeforeLock = false
            lockedAt = 0
            return
        }
        wasFrontBeforeLock = false
        lockedAt = 0
        guard !Tile.quitting else {
            lidFront = false
            return
        }
        let now = CACurrentMediaTime()
        let onSpace = window?.isOnActiveSpace == true
        let returning = Self.shouldReturnAfterLidUnlock(
            lidFront: restoreFront,
            onActiveSpace: onSpace,
            lockedOrAsleep: isLockedOrSaver || systemAsleep || screenLocked(),
            fingersAt: fingersAt,
            lastClickAt: lastHand.click,
            unlockAt: unlockAt,
            now: now,
            handsOffSinceUnlock: unlockAt > 0 && handsOff(since: unlockAt),
            isModalOpen: modal != nil)
        if returning {
            log("lid: returning to canvas after unlock pushed it off-Space")
            (NSApp.delegate as? AppDelegate)?.back()
        } else {
            // Clear lidFront immediately when no Space return is pending so later events never act on stale state.
            lidFront = false
        }
        guard hadTucked || returning else { return }
        let untuckAt = now
        let delays: [Double] = returning ? [0.3, 0.7, 1.2] : [0.3]
        var finished = false
        for (idx, delay) in delays.enumerated() {
            let isLast = idx == delays.count - 1
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !finished else { return }
                let cancelled =
                    Tile.quitting || self.isLockedOrSaver || screenLocked() || self.modal != nil
                    || (returning
                        && (fingersAt >= untuckAt || self.lastHand.click >= untuckAt || !handsOff(since: untuckAt)))
                if cancelled {
                    finished = true
                    self.lidFront = false
                    return
                }
                guard (NSApp.isActive || self.familyFront), self.window?.isOnActiveSpace == true else {
                    if isLast {
                        finished = true
                        self.lidFront = false
                    }
                    return
                }
                finished = true
                self.lidFront = false
                guard let t = self.focus else { return }
                self.focusOn(t)
                self.restoreFocusAnchorIfNeeded(reactivate: false)
            }
        }
    }
    /// No stream starts while the Mac sleeps, nor for a hidden display that goes.
    /// Nor while a hidden display is the main one: no screen is on then, a stream of it sends nothing, and the watch for
    /// streams that stopped made two more every 10 s for as long as the lid was shut.
    var streamsRest: Bool { systemAsleep || lidAway || stageMain || sessionInactive || isLockedOrSaver }
    func untuckWhenPlaced() {
        guard picturesKept, !lidAway, !places.isEmpty else { return }
        if !tiles.values.contains(where: { t in
            !t.staged && t.window != nil && t.paused != .minimized && t.pid.map(tucked.contains) == true
        }) {
            untuck()
        }
    }
}
