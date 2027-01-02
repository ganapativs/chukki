// Quit: what the app took goes back. Your Chrome windows go back to the place and size they had before their first
// move to the hidden display, minimized ones to the Dock; every capture stream stops. Three steps. letGo, at the
// ask to quit: the streams and the sizes. homeFirst: the places, so that the windows come in with your desktop.
// takeHome, once the canvas is off your screen: a check of each one. Then the app is gone for you, and its hidden
// displays end one at a time behind that (windDown). Opened again before the last one ended, the same copy comes
// back with what it still has (comeBack). A place set while full screen still slides away lands a screen's width to
// the left (1769 points measured).
import AppKit

/// Explicit quit lifecycle (replaces 7 overlapping booleans on AppDelegate: 128 representable states -> 7 valid).
/// Every non-terminal state has a guaranteed exit: pagesOut callback, full-screen exit or 1.5 s timeout, takeHome
/// completion, windDown completion, or reopen revival.
enum QuitPhase: Equatable {
    case active
    case waitingPage(macWaits: Bool)
    case leavingFullScreen(macWaits: Bool, openedAgain: Bool)
    case vanished(openedAgain: Bool)
    case terminating

    var isGone: Bool {
        if case .vanished = self { return true }
        return false
    }
    var isLeaving: Bool {
        if case .leavingFullScreen = self { return true }
        return false
    }
    var isOver: Bool { self == .terminating }
    var macWaits: Bool {
        switch self {
        case .waitingPage(let m), .leavingFullScreen(let m, _): return m
        case .active, .vanished, .terminating: return false
        }
    }
    var openedAgain: Bool {
        switch self {
        case .leavingFullScreen(_, let r), .vanished(let r): return r
        case .active, .waitingPage, .terminating: return false
        }
    }
}

enum QuitEvent: Equatable {
    case askQuit(macEnds: Bool, pageUp: Bool, fullScreen: Bool)
    case pageOutFinished(ok: Bool, fullScreen: Bool)
    case fullScreenExited
    case reopen(windingDown: Bool, restarting: Bool)
    case takeHomeDone
    case windDownDone
}

enum QuitReply: Equatable { case none, now, later, cancel }

enum QuitAction: Equatable {
    case waitPages, leaveFullScreen, vanish, orderOutWithoutToggle, replyTerminate(Bool), requit, abortPageStays,
        startWindDown, revive, finishTerminate, scheduleRestart
}

/// Pure, exhaustive transition function for the app's quit lifecycle.
func quitStep(_ phase: QuitPhase, _ event: QuitEvent) -> (phase: QuitPhase, reply: QuitReply, actions: [QuitAction]) {
    switch (phase, event) {
    case (.terminating, .askQuit): return (.terminating, .now, [])
    case (.terminating, .reopen(_, let restarting)):
        return (.terminating, .none, restarting ? [] : [.scheduleRestart])
    case (.terminating, _): return (.terminating, .none, [])

    case (.active, .askQuit(let macEnds, let pageUp, let fullScreen)):
        if pageUp { return (.waitingPage(macWaits: macEnds), macEnds ? .later : .cancel, [.waitPages]) }
        if fullScreen {
            return (
                .leavingFullScreen(macWaits: macEnds, openedAgain: false), macEnds ? .later : .cancel,
                [.leaveFullScreen]
            )
        }
        return macEnds ? (.active, .now, []) : (.vanished(openedAgain: false), .cancel, [.vanish])

    case (.waitingPage(let m), .askQuit(let macEnds, _, _)):
        let next = m || macEnds
        return (.waitingPage(macWaits: next), next ? .later : .cancel, [])

    case (.waitingPage(let m), .pageOutFinished(let ok, let fullScreen)):
        if !ok { return (.active, .none, m ? [.replyTerminate(false), .abortPageStays] : [.abortPageStays]) }
        if m {
            return fullScreen
                ? (.leavingFullScreen(macWaits: true, openedAgain: false), .none, [.leaveFullScreen])
                : (.active, .none, [.replyTerminate(true)])
        }
        return (.active, .none, [.requit])

    case (.leavingFullScreen(let m, _), .askQuit(let macEnds, _, _)):
        let next = m || macEnds
        return (.leavingFullScreen(macWaits: next, openedAgain: false), next ? .later : .cancel, [])

    case (.leavingFullScreen(let m, _), .pageOutFinished(let ok, _)) where !ok:
        // Never bypass DisplayGate with toggleFullScreen while a browser page is still in native full screen:
        // on OS shutdown/logout orderOut and restore windows cleanly; on user quit abort cleanly.
        return m
            ? (.active, .none, [.orderOutWithoutToggle, .replyTerminate(true)])
            : (.active, .none, [.abortPageStays])

    case (.leavingFullScreen(let m, let reopen), .fullScreenExited):
        return m ? (.active, .none, [.replyTerminate(true)]) : (.vanished(openedAgain: reopen), .none, [.vanish])

    case (.leavingFullScreen(let m, _), .reopen(_, let restarting)):
        guard !m, !restarting else { return (phase, .none, []) }
        return (.leavingFullScreen(macWaits: false, openedAgain: true), .none, [])

    case (.vanished, .askQuit(let macEnds, _, _)):
        return (phase, macEnds ? .now : .cancel, [])

    case (.vanished, .reopen(let windingDown, let restarting)):
        guard !restarting else { return (phase, .none, []) }
        return windingDown ? (.active, .none, [.revive]) : (.vanished(openedAgain: true), .none, [])

    case (.vanished(let reopen), .takeHomeDone):
        return reopen ? (.active, .none, [.revive]) : (.vanished(openedAgain: false), .none, [.startWindDown])

    case (.vanished, .windDownDone):
        return (.terminating, .none, [.finishTerminate])

    case (.active, _), (.waitingPage, _), (.leavingFullScreen, _), (.vanished, _):
        return (phase, .none, [])
    }
}

/// Window number -> x, y, width, height (from the top left of your main screen), minimized, process. Also kept in
/// the settings, so after a crash the next quit still knows them. The process: macOS gives the numbers again after
/// a restart, and another window must not get them.
private let homes = "homes"
private let homesLock = NSLock()
private var kept: [String: [Double]] {
    homesLock.lock()
    defer { homesLock.unlock() }
    return UserDefaults.standard.dictionary(forKey: homes) as? [String: [Double]] ?? [:]
}
private func writeKept(_ value: [String: [Double]]) {
    homesLock.lock()
    UserDefaults.standard.set(value.isEmpty ? nil : value, forKey: homes)
    homesLock.unlock()
}
private let quitLock = NSLock()
private var _count = 0
private var _askedAt = 0.0
private var _streamsStopped: DispatchGroup?
private var count: Int {
    get {
        quitLock.lock()
        defer { quitLock.unlock() }
        return _count
    }
    set {
        quitLock.lock()
        _count = newValue
        quitLock.unlock()
    }
}
private var askedAt: Double {
    get {
        quitLock.lock()
        defer { quitLock.unlock() }
        return _askedAt
    }
    set {
        quitLock.lock()
        _askedAt = newValue
        quitLock.unlock()
    }
}
private var streamsStopped: DispatchGroup? {
    get {
        quitLock.lock()
        defer { quitLock.unlock() }
        return _streamsStopped
    }
    set {
        quitLock.lock()
        _streamsStopped = newValue
        quitLock.unlock()
    }
}

/// The window is home (MoveOut.swift): no later quit moves it.
func dropHome(_ id: CGWindowID) {
    homesLock.lock()
    let cur = UserDefaults.standard.dictionary(forKey: homes) as? [String: [Double]] ?? [:]
    let all = cur.filter { $0.key != String(id) }
    UserDefaults.standard.set(all.isEmpty ? nil : all, forKey: homes)
    homesLock.unlock()
}

/// Saves a window's first desktop frame off the stage (thread-safe, used before immediate auto-staging).
func recordDesktopHome(id: CGWindowID, pid: pid_t, frame f: CGRect, minimized: Bool, stageBounds: Area) {
    guard pid > 0, !Tile.quitting, !stageBounds.contains(CGPoint(x: f.midX, y: f.midY)) else { return }
    let live = Set(NSWorkspace.shared.runningApplications.map { Double($0.processIdentifier) })
    homesLock.lock()
    defer { homesLock.unlock() }
    var all = UserDefaults.standard.dictionary(forKey: homes) as? [String: [Double]] ?? [:]
    guard all[String(id)]?.last != Double(pid) else { return }
    all = all.filter { live.contains($0.value.last ?? 0) }
    all[String(id)] = [f.minX, f.minY, f.width, f.height, minimized ? 1 : 0, Double(pid)]
    UserDefaults.standard.set(all, forKey: homes)
}

/// A home that lies on none of your screens (one was unplugged) starts at the corner of the first one.
func onScreen(_ f: CGRect, _ screens: [CGRect]) -> CGRect {
    guard let s = screens.first, !screens.contains(where: { $0.intersects(f) }) else { return f }
    return CGRect(origin: s.origin, size: f.size)
}

/// The home of a window the app never saw on your screen: Chrome opened it on the hidden display, or the last run
/// left it there. Its own size, in the middle of your main screen.
func newHome(_ size: CGSize, _ screen: CGRect) -> CGRect {
    let w = min(size.width, screen.width)
    let h = min(size.height, screen.height)
    return CGRect(
        x: (screen.midX - w / 2).rounded(), y: (screen.midY - h / 2).rounded(), width: w, height: h)
}

/// Pure hardware guard for `Quit.endStage()`: never block-sleep or destroy `CGVirtualDisplay` while the lid is
/// closed, the system is asleep, or the main hardware display is already asleep.
func canRunBlockingEndStage(lidClosed: Bool, systemAsleep: Bool, mainDisplayAsleep: Bool) -> Bool {
    !lidClosed && !systemAsleep && !mainDisplayAsleep
}

extension CanvasView {
    /// Main thread, at each look of stageIt with the window's frame: only the first one off the stage counts. A
    /// home kept by a run that crashed stays: the frame of now is macOS's, from the moment the hidden display
    /// went.
    func keepHome(_ t: Tile, _ f: CGRect, minimized: Bool) {
        guard let pid = t.pid else { return }
        recordDesktopHome(id: t.id, pid: pid, frame: f, minimized: minimized, stageBounds: stageBounds)
    }
    func home(_ t: Tile) -> CGRect? {
        kept[String(t.id)].flatMap {
            $0.count == 6 && $0[5] == Double(t.pid ?? 0) ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil
        }
    }
    /// Every window the app moved, and its home. One without a home waited on the hidden display until that ended,
    /// 3 to 9 s after the quit, and the next start found it there again and kept no home for it either.
    var wayBack: [(id: String, ax: AXUIElement, to: CGRect, minimized: Bool)] {
        let all = kept
        // Frames and height from one source: NSScreen keeps the old frames for a moment after a display change, and
        // with the new height the windows went back to the wrong place.
        let screens = realDisplays(not: hiddenIDs)
        return
            (tiles.values.compactMap { t in t.ax.map { (t.id, $0, t.staged ? t.size : nil) } }
            + (pip.flatMap { p in p.staged ? p.ax.map { (p.id, $0, p.size) } : nil }.map { [$0] } ?? [])
            + movedOut.map { ($0.key, $0.value, nil) })
            .compactMap { id, ax, staged in  // moved out with a home still kept: on its way (putOut)
                var pid: pid_t = 0
                AXUIElementGetPid(ax, &pid)
                if let h = all[String(id)], h.count == 6, h[5] == Double(pid) {
                    return (
                        String(id), ax, onScreen(CGRect(x: h[0], y: h[1], width: h[2], height: h[3]), screens),
                        h[4] == 1
                    )
                }
                guard let staged, let yours = screens.first else { return nil }
                return (String(id), ax, newHome(staged, yours), false)
            }
    }
    /// Main thread, once: at the ask to quit.
    func letGo() {
        guard !Tile.quitting else { return }
        askedAt = CACurrentMediaTime()
        stopShotCornerGuard()
        stopWindowRecording()
        untuck()
        leavePip()
        leaveTile()  // the pointer is not left on a display that goes away
        cancelCloseProbes()
        saveView()
        savePlaces()
        savePlacesIfChanged(force: true)
        playBar?.eq.end()
        soundWatch?.stop()
        NowPlayingBridge.shared.stop()
        NativeMeter.shared.stop()  // before quitting: its stop goes on Tile.setup, in front of the block below
        Tile.lock.lock()
        Tile.quitting = true
        Tile.lock.unlock()
        let ts = Array(tiles.values) + (pip.map { [$0] } ?? [])
        let back = wayBack
        // Drain every tile's setupQueue, Ears.setupQueue, and Tile.setup before collecting and stopping active
        // streams so an in-flight startCapture (28 to 64 ms) or Ears.stop() cannot leak an SCStream in replayd.
        let setupBarrier = DispatchGroup()
        Tile.drainAllSetups(tiles: ts, includeEars: true, in: setupBarrier)
        let stopGroup = DispatchGroup()
        stopGroup.enter()
        streamsStopped = stopGroup
        DispatchQueue.global(qos: .userInitiated).async {
            if setupBarrier.wait(timeout: .now() + 1) != .success {
                log("quit: a stream start did not end in 1 s")
            }
            Tile.lock.lock()
            let all = ts.flatMap { t in
                [t.stream, t.retiring].compactMap { s in s.map { ($0, t) } }
            }
            ts.forEach {
                $0.stream = nil
                $0.retiring = nil
            }
            Tile.activeStreams = 0
            Tile.lock.unlock()
            count = all.count
            for (s, t) in all { Tile.end(s, output: t) }
            stopGroup.leave()
        }
        DispatchQueue.global(qos: .userInitiated).async { closeKeys() }  // Song.swift
        // each order waits for Chrome, about 65 ms: all at the same time
        axQueue.async {
            _ = CanvasView.drainPIDAXQueues(timeout: 0.5)
            DispatchQueue.concurrentPerform(iterations: back.count) { axSet(back[$0].ax, size: back[$0].to.size) }
        }
    }
    /// Main thread, right before the canvas leaves full screen: Chrome's windows are on your desktop when it slides
    /// in. During the slide it is too late, see the top. At most 0.25 s for a Chrome that hangs; takeHome looks at
    /// each window again.
    func homeFirst() {
        let back = wayBack
        let g = DispatchGroup()
        DispatchQueue.global(qos: .userInteractive).async(group: g) {
            DispatchQueue.concurrentPerform(iterations: back.count) { axSet(back[$0].ax, at: back[$0].to.origin) }
        }
        let all = g.wait(timeout: .now() + 0.25) == .success
        log("quit: \(back.count) Chrome windows sent home in front of the slide\(all ? "" : ", not all in 0.25 s")")
    }
    /// Main thread, with the canvas off your screen. then: on the main thread when all is done; nil: waits here
    /// for it (the Mac shuts down).
    func takeHome(then: (() -> Void)? = nil) {
        let back = wayBack
        let here = Set((Array(tiles.keys) + movedOut.keys).map(String.init))
        axQueue.async {  // after every move to the stage that was still in it (including per-PID queues)
            _ = CanvasView.drainPIDAXQueues(timeout: 1)
            var left = kept.filter { here.contains($0.key) }  // not those of windows you closed
            // all on your screen at the same time, then each one is checked
            DispatchQueue.concurrentPerform(iterations: back.count) { axSet(back[$0].ax, at: back[$0].to.origin) }
            let shown = Int((CACurrentMediaTime() - askedAt) * 1000)
            for w in back {
                if !(axFrame(w.ax).map { near($0, w.to) } ?? false) {
                    axSet(w.ax, size: w.to.size)
                    axSet(w.ax, at: w.to.origin)
                }  // Chrome moved or cut it: once more
                if w.minimized { AXUIElementSetAttributeValue(w.ax, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
                // one that Chrome did not take keeps its home for the next quit
                if let f = axFrame(w.ax), abs(f.minX - w.to.minX) < 3, abs(f.minY - w.to.minY) < 3 { left[w.id] = nil }
            }
            writeKept(left)
            log(
                "quit: \(back.count) Chrome windows back where they were, \(shown) ms after the ask\(left.isEmpty ? "" : ", \(left.count) kept for the next quit")"
            )
        }
        guard let then else { return waitForLetGo(back.count) }
        DispatchQueue.global(qos: .userInitiated).async {
            waitForLetGo(back.count)
            DispatchQueue.main.async(execute: then)
        }
    }
    /// The app's own windows on the hidden displays. One that was still open when its display ended came to
    /// your screen as a grey window.
    func clearStage() {
        var seen = Set<ObjectIdentifier>()
        for w in floors + Array(lids.values) + lidPool where seen.insert(ObjectIdentifier(w)).inserted {
            w.close()
        }
        floors = []
        lids = [:]
        lidPool = []
        tiles.values.forEach { $0.setLidded(false) }
    }
    /// The next hidden display ends, your main one last. The pool: it ends here, not with the process.
    private func endOne() {
        guard !dying.isEmpty || !stages.isEmpty else { return }
        autoreleasepool {
            if !dying.isEmpty {
                _ = dying.removeFirst()
            } else if !stages.isEmpty {
                _ = stages.remove(at: stages.lastIndex { $0.displayID != CGMainDisplayID() } ?? 0)
            }
        }
        DisplayGate.markChanged()
        log("quit: one hidden display removed, \(stages.count + dying.count) to go")
    }
    /// The very last step, the canvas off your screen and Chrome's windows home: the hidden displays end one at
    /// a time, each after 2.6 s with no display or full-screen change, as dropStage does while the app runs.
    /// Ending all of them 0.3 s after the way out of full screen once stopped the window server and made macOS
    /// close the login session. ponytail: the overlap as the cause is inferred, the fault is inside macOS. It
    /// costs 2.6 s for each live window and 2.6 s more before the process ends, with nothing of the app on the
    /// screen. No layout of the stage may answer these changes (screenChanged, layoutStage and the others look
    /// at quitting). Here the main thread sleeps through it: the Mac shuts down and waits for this app.
    func endStage() {
        guard !stages.isEmpty || !dying.isEmpty else { return }
        clearStage()
        guard
            canRunBlockingEndStage(
                lidClosed: lidClosed(), systemAsleep: systemAsleep,
                mainDisplayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0)
        else {
            log("quit: skipping blocking endStage while lid is closed or display is asleep")
            return
        }
        while !stages.isEmpty || !dying.isEmpty {
            guard
                canRunBlockingEndStage(
                    lidClosed: lidClosed(), systemAsleep: systemAsleep,
                    mainDisplayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0)
            else {
                log("quit: stopping blocking endStage loop (lid closed or display slept)")
                return
            }
            Thread.sleep(forTimeInterval: DisplayGate.quietSeconds)
            guard
                canRunBlockingEndStage(
                    lidClosed: lidClosed(), systemAsleep: systemAsleep,
                    mainDisplayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0)
            else {
                log("quit: skipping virtual display drop (lid closed or display slept during wait)")
                return
            }
            endOne()
        }
        if canRunBlockingEndStage(
            lidClosed: lidClosed(), systemAsleep: systemAsleep,
            mainDisplayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0)
        {
            Thread.sleep(forTimeInterval: DisplayGate.quietSeconds)
        }
    }
    /// The same while the app still runs, unseen, so that it can come back at any moment. over: the last one
    /// ended 2.6 s ago, or the app came back.
    func windDown(_ over: @escaping () -> Void) {
        windClock?.invalidate()
        DisplayGate.markChanged()
        let clock = Timer(timeInterval: 0.2, repeats: true) { [weak self] c in
            guard let self else { return c.invalidate() }
            if self.stages.isEmpty, self.dying.isEmpty {
                guard DisplayGate.isQuiet() else { return }
                c.invalidate()
                self.windClock = nil
                return over()
            }
            if lidClosed() || self.systemAsleep || screenLocked() || self.lidAway
                || (self.lidWatch.map { $0.angle < 50 } ?? false)
            {
                DisplayGate.markChanged()
                return
            }  // none ends behind a closed or closing lid, sleep, or lock screen (dropStage)
            guard DisplayGate.isQuiet(), CACurrentMediaTime() - Tile.lastSpaceChangeAt >= 0.5 else {
                return
            }
            let nextID: CGDirectDisplayID? =
                self.dying.first?.displayID
                ?? self.stages[self.stages.lastIndex { $0.displayID != CGMainDisplayID() } ?? 0].displayID
            if nextID == CGMainDisplayID() {
                let allowed = mayDropMainStage(
                    lidClosed: lidClosed(), hasReal: hasRealDisplay(not: self.hiddenIDs),
                    sinceWake: CACurrentMediaTime() - self.wokeAt)
                if !allowed {
                    DisplayGate.markChanged()
                    return
                }
            }
            self.endOne()
        }
        windClock = clock
        RunLoop.main.add(clock, forMode: .common)
    }
    /// Opened again before the end: the windows go back to the hidden displays that are still there, with new
    /// streams. When `deferStageResume` is true, layout/restreaming waits until revive's full-screen transition and
    /// DisplayGate quiet window finish so they never collide. false: no display is left, makeStage follows.
    func comeBack(deferStageResume: Bool = false) -> Bool {
        windClock?.invalidate()
        windClock = nil
        Tile.lock.lock()
        Tile.quitting = false
        Tile.lock.unlock()
        refreshing = false
        watchSound()  // letGo stopped both
        ensureFingersAlive(reason: "revive")
        _ = syncVisibilityState()
        if mediaState.musicHeard {
            NowPlayingBridge.shared.start { [weak self] snap in self?.applyNowPlaying(snap) }
        }
        lookDue = true
        places = []
        settled = false
        for t in tiles.values {
            t.staged = false
            t.region = nil
        }
        if !deferStageResume {
            resumeStageAfterRevive()
        }
        // some were on their way out when the quit began, and dropStage stopped for it
        if !dying.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, !Tile.quitting else { return }
                self.dropStage()
            }
        }
        guard !stages.isEmpty else { return false }  // each window waits for its place (stageIt)
        return true
    }

    /// Re-stages tiles, restreams surviving hidden displays, and restores live display count once revive's
    /// full-screen transition and DisplayGate quiet window have settled.
    func resumeStageAfterRevive() {
        let resumeStage = { [weak self] in
            guard let self, !Tile.quitting else { return }
            self.layoutStage()
            self.tiles.values.forEach { self.stageIt($0) }
            self.lookMedia()
            self.wake()
            if !self.stages.isEmpty {
                self.restreamStage()
                self.setLive()
            }
        }
        if DisplayGate.isQuiet() {
            resumeStage()
        } else {
            DisplayGate.whenQuiet(resumeStage)
        }
    }
}
@discardableResult func axSet(_ e: AXUIElement, at p: CGPoint) -> Bool {
    guard p.x.isFinite, p.y.isFinite else { return false }
    var p = p
    guard let v = AXValueCreate(.cgPoint, &p) else { return false }
    return AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, v) == .success
}
@discardableResult func axSet(_ e: AXUIElement, size s: CGSize) -> Bool {
    guard s.width.isFinite, s.height.isFinite, s.width > 0, s.height > 0 else { return false }
    var s = s
    guard let v = AXValueCreate(.cgSize, &s) else { return false }
    return AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, v) == .success
}
/// Waits until everything letGo and takeHome asked for is done. Windows: 6 orders of 65 ms each at most; a Chrome
/// that hangs does not hold the quit for ever.
private func waitForLetGo(_ windows: Int) {
    func drain(_ q: DispatchQueue, _ s: Double) -> Bool {
        let g = DispatchGroup()
        q.async(group: g) {}
        return g.wait(timeout: .now() + s) == .success
    }
    if let stopGroup = streamsStopped {
        if stopGroup.wait(timeout: .now() + 1.5) != .success {
            log("quit: stream teardown did not finish in 1.5 s")
        }
    }
    let finalSetup = DispatchGroup()
    Tile.setup.async(group: finalSetup) {}
    Ears.drainSetup(in: finalSetup)
    if finalSetup.wait(timeout: .now() + 1) != .success { log("quit: a stream setup queue did not end in 1 s") }
    log(
        "quit: \(count) streams \(Tile.ending.wait(timeout: .now() + 2) == .success ? "stopped" : "asked to stop, no answer in 2 s")"
    )  // A timeout is not "stopped".
    if !CanvasView.drainPIDAXQueues(timeout: 1) { log("quit: a per-browser AX queue did not end in 1 s") }
    let s = max(5, 0.4 * Double(windows))
    if !drain(axQueue, s) { log("quit: Chrome did not take its windows back in \(Int(s)) s") }
    // Then endStage. Before, every hidden display went with this process, at the same moment. Out of full
    // screen that is 0.7 s or more after the ask, with the streams long gone and Chrome's windows at rest:
    // about 130 quits in one night, no harm. From a normal window it was 0.5 s, and once the window server
    // stopped 0.35 s after our end and macOS closed the whole login session. The same 0.7 s here; the canvas is
    // off your screen already. ponytail: a distance that worked, the fault inside macOS is not known.
    Thread.sleep(forTimeInterval: max(0, 0.7 - (CACurrentMediaTime() - askedAt)))
}
