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
    private var timer: DispatchSourceTimer?  // made last: one that never started may not be let go
    private var fall = LidFall()  // the timer's queue
    private let lock = NSLock()
    private var last = 0
    /// In degrees, 0.05 s old at most. Any thread.
    var angle: Int {
        lock.lock()
        defer { lock.unlock() }
        return last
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
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "chukki.lid", qos: .userInteractive))
        timer.schedule(deadline: .now(), repeating: 0.05, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self, let a = self.read() else { return }
            self.lock.lock()
            self.last = a
            self.lock.unlock()
            if self.fall.take(a, at: CACurrentMediaTime()) { DispatchQueue.main.async(execute: falls) }
        }
        timer.activate()
        self.timer = timer
    }
    deinit {
        timer?.cancel()
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }
    private func read() -> Int? {
        var b: [UInt8] = [1, 0, 0, 0, 0, 0, 0, 0]
        var n = b.count
        guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &b, &n) == kIOReturnSuccess, n >= 3 else {
            return nil
        }
        let a = Int(b[1]) | Int(b[2]) << 8
        return a <= 360 ? a : nil
    }
}

/// May the hidden display go now that the lid falls? Only when it would be the last display on (outside: another screen
/// stays), and in no other display change. Never late: a lid shut in a hurry passes 40 degrees 0.2 s before it is shut,
/// and once it is, macOS is in a display change of its own.
func mayLeaveLid(angle: Int, shut: Bool, outside: Bool, sinceChange: Double) -> Bool {
    angle >= 40 && !shut && !outside && sinceChange > 0.7
}
/// May a new one come? Your screen is up and the lid has stood still, or you work on another screen with the lid shut.
func mayComeBack(angle: Int, shut: Bool, outside: Bool, sinceFall: Double) -> Bool {
    outside || !shut && angle >= 40 && sinceFall > 2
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
            return mayLeaveLid(angle: angle, shut: shut, outside: screens > 1, sinceChange: since)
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
        if !Tile.quitting {
            leaveTile()
            // their last picture until the window is at its place again (reached)
            tiles.values.forEach { if $0.window != nil, $0.paused != .minimized { $0.hold(nil) } }
            picturesKept = true
            if let p = page {  // its Space goes to your screen
                page = nil
                pageOutAt = CACurrentMediaTime()
                if p.mine, full?.id == p.id { full = nil }
                if let t = tiles[p.id] { takeSize(t, p.was) }
            }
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
            } else {
                // too late, or another screen came: it stays, and layoutStage goes on with it
                self.stages = [d]
                self.lidAway = false
                self.whereStages()
                self.tiles.values.forEach { if $0.staged { $0.hold(0) } }
                self.picturesKept = false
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
        // Behind the stops of the streams, but a start in front of them can take a second: 0.06 s at most.
        Tile.setup.async { DispatchQueue.main.async(execute: go) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: go)
    }
    /// The lid is open and you are back, or it never closed: a new hidden display, as at a launch. Asked until then,
    /// through a quit too: you can open the app again before it has ended.
    private func lidBack() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, let lid = self.lidWatch else { return }
            self.tuckAway()
            // behind the lock screen too: the windows are back before you are
            guard !Tile.quitting, !self.systemAsleep, hasRealDisplay(not: []),
                mayComeBack(
                    angle: lid.angle, shut: lidClosed(), outside: outsideScreen(),
                    sinceFall: CACurrentMediaTime() - self.fellAt),
                // not isQuiet: the brightness fades and the unlock after a lid opens kept it waiting for 5 to 9 s
                CACurrentMediaTime() - DisplayGate.lastReal > DisplayGate.quietSeconds
            else { return self.lidBack() }
            // a page still in full screen: out first, a change of its own
            if self.lidPage {
                self.lidPage = false
                let asked = CACurrentMediaTime()
                return self.pagesOut { [weak self] _ in
                    // out since the display went (its answer comes after 0.7 s then): no change now, so no wait for one
                    if CACurrentMediaTime() - asked > 1 { DisplayGate.markChanged() }
                    self?.lidBack()
                }
            }
            self.lidAway = false
            log("lid: open, a new hidden display")
            self.makeStage()
            // a window that does not come back to its place keeps no browser hidden
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                if let self, !self.lidAway { self.untuck() }
            }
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
    /// All windows of the hidden browsers are at their places (reached), or it took too long, or the app quits.
    func untuck() {
        picturesKept = false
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
    var streamsRest: Bool { systemAsleep || lidAway }
    func untuckWhenPlaced() {
        guard picturesKept, !lidAway, !places.isEmpty else { return }
        if !tiles.values.contains(where: { t in
            !t.staged && t.window != nil && t.paused != .minimized && t.pid.map(tucked.contains) == true
        }) {
            untuck()
        }
    }
}
