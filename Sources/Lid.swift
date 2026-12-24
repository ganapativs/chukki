// The Mac's lid on its way down: the hidden display goes before it is shut.
import AppKit
import IOKit.hid

/// Is the lid being closed? Told by its angle, which the sensor of an Apple silicon MacBook renews 10 times a second.
/// Recorded on a real one: it is shut 0.4 s after the first drop when closed in a hurry, 1 to 1.5 s else.
struct LidFall {
    private var seen: [(at: Double, angle: Int)] = []
    /// A new angle, in degrees. True: it falls as only a closing lid does, 9 degrees in a tenth of a second, or at all
    /// below 70, where nobody works.
    mutating func take(_ angle: Int, at now: Double) -> Bool {
        let before = seen.last { now - $0.at > 0.08 } ?? seen.first
        seen = seen.filter { now - $0.at < 0.3 } + [(now, angle)]
        guard let drop = before.map({ $0.angle - angle }) else { return false }
        return drop >= 9 || angle < 70 && drop >= 2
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
    private let lock = NSLock()
    private let ioLock = NSLock()
    private var last = 0
    private var paused = false
    /// In degrees, 0.05 s old at most; read anew while nobody watches. Any thread.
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
    /// Stops asking while no hidden display needs it (watchLid).
    func setPaused(_ pause: Bool) {
        lock.lock()
        let changed = paused != pause
        paused = pause
        lock.unlock()
        guard changed else { return }
        queue.async { [weak self] in
            guard let self, let timer = self.timer else { return }
            if pause {
                timer.schedule(deadline: .distantFuture)
            } else {
                self.fall = LidFall()
                timer.schedule(deadline: .now(), repeating: 0.05, leeway: .milliseconds(5))
            }
        }
    }
    /// falls: on the main thread, at each step down of a lid that closes.
    init?(_ falls: @escaping () -> Void) {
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
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.05, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self, let a = self.read() else { return }
            self.lock.lock()
            let isPaused = self.paused
            self.last = a
            self.lock.unlock()
            if !isPaused, self.fall.take(a, at: CACurrentMediaTime()) { DispatchQueue.main.async(execute: falls) }
        }
        timer.activate()
        self.timer = timer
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

/// May the hidden display go now that the lid falls? In no other display change, and never late: a lid shut in a hurry
/// passes 40 degrees 0.2 s before it is shut, and once it is, macOS is in a display change of its own. With another
/// screen on too: that screen can go with the lid (its cable is pulled as the Mac is taken away), and the hidden display
/// was then the last one on, behind a shut lid.
func mayLeaveLid(angle: Int, shut: Bool, sinceChange: Double) -> Bool {
    angle >= 40 && !shut && sinceChange > 0.7
}
/// May a new one come? Your screen is up and the lid has stood still, or the lid is shut and you work on another screen.
/// Not as the lid falls, whatever other screen is on: nobody knows yet whether that one stays.
func mayComeBack(angle: Int, shut: Bool, outside: Bool, sinceFall: Double) -> Bool {
    shut ? outside : angle >= 40 && sinceFall > 2
}

extension CanvasView {
    /// macOS makes a hidden display that is left alone behind a shut lid the main one, moves every window to it and
    /// builds its menu bars, all inside one display change. In 3 of 22 lid closes the window server waited for itself
    /// in there for ever, and the Mac was gone (`Fence::resolve_batches` under `reconfigure_displays`). Shut with no
    /// hidden display, a lid makes no display change at all (6 of 6). So it goes as the lid falls: that takes the window
    /// server 0.16 s, and even a lid shut in a hurry leaves 0.4 s.
    func lidFalls() {
        fellAt = CACurrentMediaTime()
        guard !lidAway, let display = stages.first, let lid = lidWatch else { return }
        var why = ""
        let ready = {
            let (angle, shut) = (lid.angle, lidClosed())
            let (screens, since) = (
                realDisplays(not: self.hiddenIDs).count, CACurrentMediaTime() - DisplayGate.lastReal
            )
            why = String(
                format: "%d degrees, shut %d, %d screens, last change %.1f s ago", angle, shut ? 1 : 0, screens, since)
            return mayLeaveLid(angle: angle, shut: shut, sinceChange: since)
        }
        // two at once (setLive changes them) is a risk of its own
        guard dying.isEmpty, ready() else {
            return log(
                "lid: it falls, the hidden display stays (\(why)\(dying.isEmpty ? "" : ", another one is ending"))")
        }
        lidAway = true
        log("lid: it falls, the hidden display goes (\(why))")
        lidPage = page != nil
        tuckedOnce = false
        lidFront = window?.isOnActiveSpace == true && (NSApp.isActive || familyFront)
        let ts = Array(tiles.values) + (pip.map { [$0] } ?? [])
        if !Tile.quitting {
            leaveTile()
            // Tear down triple-buffered Metal drawables immediately before sleep while copying the newest frame
            // onto `t.layer.contents` so an aborted partial lid close also recovers seamlessly without flicker.
            endDirect(keep: true)
            // their last picture until the window is at its place again (reached)
            tiles.values.forEach { if $0.window != nil, $0.paused != .minimized { $0.hold(nil) } }
            picturesKept = true
            // Defer clearing `page`/`full` and restoring `p.was` until `go` confirms the hidden display actually
            // drops so an aborted partial lid close preserves active full-screen video cleanly.
            tiles.values.forEach { $0.rest() }
            pip?.rest()
        }
        clearStage()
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
                if !Tile.quitting, let p = self.page {  // its Space goes to your screen
                    // Skip `takeSize(t, p.was)` while Chrome is still in native full screen; restore cleanly
                    // on wake after `pagesOut` completes.
                    self.lidPageWas = (id: p.id, size: p.was)
                    self.page = nil
                    self.pageOutAt = CACurrentMediaTime()
                    if p.mine, self.full?.id == p.id { self.full = nil }
                }
            } else {
                // too late: it stays, and layoutStage goes on with it
                self.stages = [d]
                self.lidAway = false
                self.lidPage = false
                self.lidPageWas = nil
                self.whereStages()
                self.tiles.values.forEach { if $0.staged { $0.hold(0) } }
                self.picturesKept = false
                self.settled = false
                self.streamsCheckDue = true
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: go)
    }
    /// The lid is watched while there is a hidden display, also with your screen asleep: shut then, it is the same freeze.
    /// And while the display is away: a lid that goes on falling must not look as if it had stood still (mayComeBack).
    func watchLid() { lidWatch?.setPaused(!CanvasView.lidNeeded(stages: stages.count, away: lidAway)) }
    static func lidNeeded(stages: Int, away: Bool) -> Bool { stages > 0 || away }
    /// Wakes `lidBack()` immediately on system wake or display parameter changes instead of waiting for 1 s backoff.
    func nudgeLidBack() {
        // a page on its way out of full screen (outs) is a display change of its own: its end asks lidBack
        guard lidAway, lidWatch != nil, !Tile.quitting, outs.isEmpty else { return }
        lidBack(delay: 0.05)
    }
    /// The lid is open and you are back, or it never closed: a new hidden display, as at a launch. Asked until then,
    /// through a quit too: you can open the app again before it has ended.
    private func lidBack(delay: Double = 0.3) {
        lidBackGen &+= 1
        let gen = lidBackGen
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.lidAway, self.lidBackGen == gen, let lid = self.lidWatch else { return }
            self.tuckAway()
            let shut = lidClosed()
            let outside = outsideScreen()
            // behind the lock screen too: the windows are back before you are
            guard !Tile.quitting, !self.systemAsleep, hasRealDisplay(not: []),
                mayComeBack(
                    angle: lid.angle, shut: shut, outside: outside,
                    sinceFall: CACurrentMediaTime() - self.fellAt),
                // not isQuiet: the brightness fades and the unlock after a lid opens kept it waiting for 5 to 9 s
                CACurrentMediaTime() - DisplayGate.lastReal > DisplayGate.quietSeconds
            else {
                // Back off to 1 s while the lid stays shut with no external display (woken immediately by wake/display notices).
                let nextDelay: Double = (shut && !outside) || self.systemAsleep ? 1.0 : 0.3
                return self.lidBack(delay: nextDelay)
            }
            // a page still in full screen: out first, a change of its own
            if self.lidPage {
                self.lidPage = false
                let asked = CACurrentMediaTime()
                return self.pagesOut { [weak self] _ in
                    guard let self else { return }
                    if let saved = self.lidPageWas {
                        self.lidPageWas = nil
                        if let t = self.tiles[saved.id], self.page == nil, self.full?.id != saved.id {
                            self.takeSize(t, saved.size)
                        }
                    }
                    // out since the display went (its answer comes after 0.7 s then): no change now, so no wait for one
                    if CACurrentMediaTime() - asked > 1 { DisplayGate.markChanged() }
                    self.lidBack()
                }
            }
            if let saved = self.lidPageWas {
                self.lidPageWas = nil
                if let t = self.tiles[saved.id], self.page == nil, self.full?.id != saved.id {
                    self.takeSize(t, saved.size)
                }
            }
            self.lidAway = false
            log("lid: open, a new hidden display")
            self.makeStage()
            self.untuckLater()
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
        guard !lidAway, !places.isEmpty else { return }
        for t in tiles.values where !t.staged && t.window != nil && t.paused != .minimized { stageIt(t) }
        if picturesKept { untuckLater() }
    }
    /// All windows of the hidden browsers are at their places (reached), or it took too long, or the app quits.
    func untuck() {
        picturesKept = false
        // Release any lingering hold on staged/non-full-screen tiles so nothing stays frozen after lid-open timeout.
        for t in tiles.values where t.staged && page?.id != t.id { t.hold(0) }
        guard !tucked.isEmpty else { return }
        let pids = tucked
        tucked = []
        pids.forEach { NSRunningApplication(processIdentifier: $0)?.unhide() }
        log("lid: the browsers show again")
        // the window you worked in has the keyboard again, once its browser is back
        guard lidFront else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !Tile.quitting, NSApp.isActive, self.window?.isOnActiveSpace == true, self.modal == nil,
                let t = self.focus
            else { return }
            self.focusOn(t)
        }
    }
    /// No stream starts while the Mac sleeps, nor for a hidden display that goes.
    /// Nor while a hidden display is the main one: no screen is on then, a stream of it sends nothing, and the watch for
    /// streams that stopped made two more every 10 s for as long as the lid was shut.
    var streamsRest: Bool { systemAsleep || lidAway || stageMain }
    func untuckWhenPlaced() {
        guard picturesKept, !lidAway, !places.isEmpty else { return }
        if !tiles.values.contains(where: { t in
            !t.staged && t.window != nil && t.paused != .minimized && t.pid.map(tucked.contains) == true
        }) {
            untuck()
        }
    }
}
