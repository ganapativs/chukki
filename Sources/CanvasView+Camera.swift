// CanvasView camera: apply, steer, glide, fly to views, the display-link tick and its report.
import AppKit
import Carbon.HIToolbox

func linkHolds(
    visible: Bool, idleFor: Double, proMotion: Bool = true, hold: Double = Tokens.linkHold
) -> Bool {
    visible && proMotion && idleFor <= hold
}

extension CanvasView {
    private static var pendingSwap: [CGWindowID: Tile.PendingFrame] = [:]
    private static var onesSwap: [CGWindowID: (Tile.PendingFrame, UInt64)] = [:]
    private static var emptyPacedIDs: [CGWindowID] = []

    /// Fixed-capacity ring buffer for scroll/pinch velocity trail (zero array shifting per 120 Hz event).
    struct TrailRing {
        private var buf: [(t: Double, cam: Camera)] = []
        private var head = 0
        private var count = 0
        private static let cap = 16

        mutating func clear() {
            head = 0
            count = 0
        }
        mutating func push(t: Double, cam: Camera, cutoff: Double) {
            while count > 0, t - buf[head].t >= cutoff {
                head = (head + 1) % Self.cap
                count -= 1
            }
            if buf.count < Self.cap {
                let tail = (head + count) % Self.cap
                if tail == buf.count {
                    buf.append((t, cam))
                } else {
                    buf[tail] = (t, cam)
                }
                count += 1
            } else {
                let tail = (head + count) % Self.cap
                buf[tail] = (t, cam)
                if count == Self.cap {
                    head = (head + 1) % Self.cap
                } else {
                    count += 1
                }
            }
        }
        var endpoints: (first: (t: Double, cam: Camera), last: (t: Double, cam: Camera))? {
            guard count >= 2 else { return nil }
            let lastIdx = (head + count - 1) % Self.cap
            return (buf[head], buf[lastIdx])
        }
    }

    /// Runs `go` on the exact frame the current flight/steering lands, unified with `landed(_:)` so off-Space
    /// swipes or occluded windows still drain callbacks cleanly without stranding `namingSoon` or split layout.
    func enqueueOnLanded(_ go: @escaping () -> Void) {
        if (fly == nil && steering == nil) || window?.occlusionState.contains(.visible) != true {
            DispatchQueue.main.async(execute: go)
            return
        }
        let wasEmpty = landingCallbacks.isEmpty
        landingCallbacks.append(go)
        if wasEmpty { scheduleLandingDrainFallback() }
    }
    private struct CursorCacheEntry {
        let img: Any
        let size: CGSize
        let anchor: CGPoint
        let scale: CGFloat
        let isTransparent: Bool
    }
    private static let cursorQueue = DispatchQueue(label: "chukki.cursor", qos: .userInteractive)
    private static var cursorCache: [Int32: CursorCacheEntry] = [:]
    private static var cursorCacheScale: CGFloat = 0
    private static var cursorAppliedSeed: Int32 = -1
    private static var cursorAppliedScale: CGFloat = 0
    private static var cursorRetryAt: Double = 0
    private static var cursorLastReadAt: Double = 0
    private static var cursorLastReadSeed: Int32 = -1

    /// Returns true when every pixel in `cg` has alpha == 0 (for example a browser's CSS `cursor: none` bitmap).
    static func isTransparentCGImage(_ cg: CGImage) -> Bool {
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }
        let w = min(max(cg.width, 1), 64)
        let h = min(max(cg.height, 1), 64)
        var alpha = [UInt8](repeating: 0, count: w * h)
        guard
            let ctx = CGContext(
                data: &alpha, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return !alpha.contains { $0 > 0 }
    }

    /// Immediately paints the standard arrow cursor on frame 0 when the last applied cursor was a transparent
    /// bitmap (without polluting `cursorCache[seed]`), keeping `cursorAppliedSeed` pinned to the current seed so
    /// `refreshCursorShape()` never repaints the cached transparent bitmap before WindowServer advances the seed.
    func resetTransparentCursorToArrow() {
        guard lastCursorTransparent else { return }
        lastCursorTransparent = false
        let scale = max(window?.backingScaleFactor ?? 2, 1)
        let c = NSCursor.arrow
        let image = c.image
        let size = image.size
        let img = image.layerContents(forContentsScale: scale)
        let anchor = CGPoint(x: c.hotSpot.x / max(size.width, 1), y: 1 - c.hotSpot.y / max(size.height, 1))
        applyCursor(img: img, size: size, anchor: anchor, scale: scale, transparent: false)
        let curSeed = cursorSeed?() ?? 0
        cursorSeen = curSeed
        Self.cursorAppliedSeed = curSeed
        Self.cursorAppliedScale = scale
    }

    #if HOOKS
        func testSeedTransparentCursorCache(seed: Int32, scale: CGFloat) {
            guard
                let clearCtx = CGContext(
                    data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                let clearImg = clearCtx.makeImage()
            else { return }
            Self.cursorCacheScale = scale
            Self.cursorCache[seed] = CursorCacheEntry(
                img: clearImg, size: CGSize(width: 16, height: 16), anchor: CGPoint(x: 0.5, y: 0.5),
                scale: scale, isTransparent: true)
            Self.cursorAppliedSeed = seed
            Self.cursorAppliedScale = scale
            cursorSeen = seed
            applyCursor(
                img: clearImg, size: CGSize(width: 16, height: 16), anchor: CGPoint(x: 0.5, y: 0.5),
                scale: scale, transparent: true)
        }
        static func testAppliedCursorSeed() -> Int32 { cursorAppliedSeed }
    #endif

    func invalidateCursorShapeCache() {
        Self.cursorCache.removeAll(keepingCapacity: true)
        Self.cursorAppliedSeed = -1
        Self.cursorAppliedScale = 0
        Self.cursorCacheScale = 0
        lastCursorTransparent = false
    }

    func steer(_ stamp: Double, _ change: (inout Camera) -> Void) {
        guard modal == nil else { return }  // a modal panel shows: the camera is locked under the blur
        var to = steering?.to ?? cam
        change(&to)
        guard to != (steering?.to ?? cam) else { return }
        if directTile != nil { endDirect(keep: true) }
        userTouchedCamera = true
        if nearShaded != nil { hideNearShade() }
        lookout = nil  // your hand chose another view
        checkWorkingScopeRelease(for: to)
        drag?.snapCache = nil  // the view moves under a tile in your hand: other windows are near now
        // Whole frames between two events: 1 at 120 events a second, 2 at 60. The first one of a gesture shows at once.
        // By the time alone, not by whether the last step is over: it always is, and at 60 a second the view then stood
        // still in every second frame.
        let gap = stamp - steerStamp
        let n = gap > 0.05 ? 1 : max(1, min(3, (gap / frameDur).rounded()))
        // from what the screen shows now, counted from the frame that showed it
        steering = (cam, to, max(shownAt, CACurrentMediaTime() - frameDur), n * frameDur)
        trailRing.push(t: stamp, cam: to, cutoff: 0.08)
        steerStamp = stamp
        panEvents += 1
        panFresh = true
        wake()
    }
    /// Your hand lets go: the view it was at and the one it is at now, and the seconds between, from its last
    /// 80 ms; nil: it had stopped. Not from the steering: that is over one frame after an event, so a coast
    /// came only sometimes.
    func flung() -> (from: Camera, to: Camera, dt: Double)? {
        guard !calm, let pair = trailRing.endpoints,
            pair.last.t - pair.first.t > 0.004, CACurrentMediaTime() - pair.last.t < 0.05
        else { return nil }
        return (pair.first.cam, pair.last.cam, pair.last.t - pair.first.t)
    }
    /// Flies the view to camera `c` (Fly, Tokens.Flight) from its current position and speed, so a jump during
    /// a jump bends the path. A scroll, pinch or drag takes over at once (apply() ends the flight); a click
    /// only catches a coast. Reduce Motion: a cut under a 120 ms crossfade (Tokens.calmFade).
    /// `deferLOD`: true when caller immediately runs `focusOn(t)`, avoiding duplicate `fadeBars()` + `updateLOD(force: true)` on frame 0.
    func glide(
        to c: Camera, about: CGPoint? = nil, response: CGFloat? = nil, coast: CGFloat? = nil, deferLOD: Bool = false
    ) {
        guard modal == nil, !viewHeld(c) else { return }  // Lock.swift: pan and zoom locked, the view stays
        if isCutoutCropActive { cancelCutoutCrop() }
        pageGlidePending = nil
        // a new window, one that comes back, a page's full screen: the view goes elsewhere, so the split is over
        if splitPair != nil { endSplitPair(stay: true) }
        var isTileView = false
        for t in tiles.values where c.near(tileView(t)) {
            isTileView = true
            break
        }
        if !isTileView {
            for t in loaders where c.near(tileView(t)) {
                isTileView = true
                break
            }
        }
        lookout = isTileView ? lookout ?? fly?.to ?? steering?.to ?? cam : nil
        let moving = fly != nil || steering != nil || thrown != nil
        let now = CACurrentMediaTime()
        // cam is the view of the frame shown at shownAt; a flight set after the last frame has not moved
        // yet, so it starts at its own t0.
        let t0 = moving ? max(shownAt, fly?.t0 ?? steering?.t0 ?? 0) : now
        let around =
            thrown.map { s in
                (s.from.mixed(s.to, CGFloat(1 - 0.001 / s.dt)), s.from.mixed(s.to, CGFloat(1 + 0.001 / s.dt)))
            } ?? (moving ? viewMoving(at: t0 - 0.001).flatMap { a in viewMoving(at: t0 + 0.001).map { (a, $0) } } : nil)
        steering = nil
        rawL = nil
        trailRing.clear()
        flightClick = nil  // goIn sets it after this
        guard c != cam else {
            fly = nil
            if !deferLOD { updateNearShade() }
            return
        }
        if directTile != nil { endDirect(keep: true) }
        if calm || bounds.isEmpty {
            if calm, !bounds.isEmpty {
                let f = CATransition()
                f.type = .fade
                f.duration = Tokens.calmFade
                f.timingFunction = easeOut
                lens.add(f, forKey: "cut")
            }
            cam = c
            apply()
            if !deferLOD { updateNearShade() }
            return
        }
        // Unlid tiles entering the flight destination once before frame 1 so `apply(flying: true)` never mutates
        // `NSWindow` lids or queries `w.frame` mid-flight.
        uncoverForCamera(c)
        fly = Fly(
            from: cam, around: around, to: c, view: bounds.size, at: t0, about: about, response: response, coast: coast)
        fly?.fresh = !moving
        landingLODDue = false
        wake()  // always start the 120 Hz link for a flight, even when no stream needs changing
        flightLog = nil  // focusOn names the window it flies into
        if !deferLOD {
            fadeBars()  // the toolbar and the map go or come with the flight, not after it
            // Start Near-Full backdrop fade immediately with the flight instead of popping at landing.
            updateNearShade()
            updateLOD(force: true)
        }
    }
    /// The view the running flight or steering gives at time t: for the speed a new flight starts with.
    func viewMoving(at t: Double) -> Camera? {
        if let f = fly { return f.camera(at: t) ?? f.to }
        if let s = steering { return s.from.mixed(s.to, CGFloat(min(max((t - s.t0) / s.dur, 0), 1))) }
        return nil
    }

    func stopHandWatch() {
        handWatchTimer?.cancel()
        handWatchTimer = nil
        handWatchStill = 0
    }

    static let handWatchIntervalMs = 16
    static let handWatchLeewayMs = 4
    static let handWatchStillLimit = 16

    /// Runs lightweight edge/bar/cursor-shape checks (~60 Hz, 16 ms) without main-thread `CATransaction`s while
    /// `Hand` draws the 120 Hz cursor off-main and `CADisplayLink` is paused; cancels itself after ~256 ms idle.
    func armHandWatch() {
        handWatchStill = 0
        guard handWatchTimer == nil else { return }
        if inside != nil { refreshCursorShape() }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(
            deadline: .now() + .milliseconds(Self.handWatchIntervalMs),
            repeating: .milliseconds(Self.handWatchIntervalMs),
            leeway: .milliseconds(Self.handWatchLeewayMs))
        var moveTick = 0
        t.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.inside != nil, hand != nil, !self.outOfSight, !self.systemAsleep, !self.isLockedOrSaver,
                self.link?.isPaused != false
            else {
                self.stopHandWatch()
                return
            }
            if let p = CGEvent(source: nil)?.location {
                if p != self.handWas {
                    self.handWatchStill = 0
                    moveTick &+= 1
                    Tile.noteDirectInput(scroll: false)
                    self.snapFocusReadingRateOnInput()
                    self.followHand(stagePoint: p)
                    if self.inside != nil, moveTick & 1 == 1 { self.refreshCursorShape() }
                } else {
                    self.handWatchStill += 1
                    if self.handWatchStill >= Self.handWatchStillLimit { self.stopHandWatch() }
                }
            } else {
                self.stopHandWatch()
            }
        }
        handWatchTimer = t
        t.resume()
    }

    /// True when `Hand` owns 120 Hz cursor drawing inside a tile and nothing else needs the main-thread `CADisplayLink`,
    /// so pointer movement can stay on the lightweight 20 Hz edge/bar watcher instead of spinning 120 CA commits/s.
    func shouldDeferLinkToHand(now: Double) -> Bool {
        guard inside != nil, hand?.isAimed == true, !pipInside, fly == nil, steering == nil, !landingLODDue,
            splitState.glide == nil, !splitState.draggingSeam, splitState.join == nil,
            !streamsCheckDue, drag == nil, mini?.held != true, mapPart == mapWant, playBar?.moving != true,
            now - lastMove > 0.15, !Backgrounds.isParallaxSpringRunning, afterFlight == nil, !afterFlightPending,
            !dipped, cursorHasArtwork, !cursor.isHidden, now - inAt >= 0.05,
            NSEvent.modifierFlags.intersection([.command, .control]).isEmpty
        else { return false }
        Tile.lock.lock()
        let pacing = !Tile.paced.isEmpty || now - Tile.pacedAt < 0.05
        Tile.lock.unlock()
        return !pacing
    }

    /// The display link sleeps when nothing moves (tick, idle). A camera move, the pointer in a tile or a
    /// level-of-detail change wakes it; a picture does not. Suppressed while a Space-swipe freeze is active.
    /// When `Hand` already draws the 120 Hz cursor inside a tile and nothing else needs main-thread ticks, keeps the
    /// main `CADisplayLink` paused and runs the lightweight self-stopping 20 Hz edge/bar/cursor-shape watcher instead.
    func wake(force: Bool = false) {
        let now = CACurrentMediaTime()
        guard !systemAsleep, now >= swipeFreezeUntil else { return }
        if !force, link?.isPaused != false, shouldDeferLinkToHand(now: now) {
            armHandWatch()
            return
        }
        stopHandWatch()
        idle = 0
        Tile.lock.lock()
        Tile.asleep = false
        Tile.lock.unlock()
        link?.isPaused = false
    }
    /// Wakes the 120 Hz display link for paced frames only when a backlog exists, frames arrive at >= ~36 fps
    /// (< 28 ms apart), or direct user input occurred recently. Leaves 15-35 fps animations/video on the zero-tick
    /// single-hop path instead of spinning 80-90 empty `pacedRepeats` commits per second.
    static func shouldWakePacedLink(more: Bool, sinceLastPaced: Double, recentInput: Bool) -> Bool {
        more || sinceLastPaced < 0.028 || recentInput
    }
    /// Keeps Overview at rest on zero-tick single-hop delivery and keeps static battery reading off the 120 Hz link
    /// when there is no camera motion, recent input, frame backlog, active Focus/Split, or live video.
    static func allowPacedLinkWake(
        inside: Bool, activeStage: Bool, hasLiveVideo: Bool, moving: Bool, onBattery: Bool, more: Bool,
        recentInput: Bool
    ) -> Bool {
        if hasLiveVideo { return true }
        if !inside && !activeStage && !moving { return false }
        if onBattery && !moving && !recentInput && !more { return false }
        return true
    }
    /// New pictures of the tiles, all in one commit: per tick while the link runs, and by one hop to the main
    /// thread when it sleeps (Tile.present). Reuses double-buffered static dictionaries with zero per-tick heap allocations.
    /// Returns whether paced fast-tile delivery is still active so `stepIdle` avoids a second `Tile.lock` acquisition.
    @discardableResult
    func showPictures(tick: Bool = false) -> Bool {
        // Keep `Tile.hopping = true` during Space-swipe freezes so Tile.stream skips dispatching 120 wakeups/s
        // onto main; clearSwipeFreeze() drains or clears `Tile.hopping` once the freeze lifts.
        if !tick, CACurrentMediaTime() < swipeFreezeUntil { return false }
        Tile.lock.lock()
        swap(&Tile.pending, &Self.pendingSwap)
        Tile.hopping = false
        Self.emptyPacedIDs.removeAll(keepingCapacity: true)
        var more = false  // one paced picture per fast tile per frame of your screen
        var idx = Tile.paced.startIndex
        while idx != Tile.paced.endIndex {
            let id = Tile.paced.keys[idx]
            if tick {
                Self.onesSwap[id] = Tile.paced.values[idx].removeFirst()
                if Tile.paced.values[idx].isEmpty {
                    Self.emptyPacedIDs.append(id)
                } else {
                    more = true
                }
            } else {
                // Waking from sleep (for example on a keystroke while the mouse is still): show the newest frame at
                // once instead of sitting behind an older pre-wake entry.
                if Tile.paced.values[idx].count > 1 { more = true }
                Self.onesSwap[id] = Tile.paced.values[idx].removeLast()
                Self.emptyPacedIDs.append(id)
            }
            Tile.paced.formIndex(after: &idx)
        }
        for id in Self.emptyPacedIDs {
            Tile.paced.removeValue(forKey: id)
        }
        let atRestOverview =
            fly == nil && steering == nil && drag == nil && inside == nil && !immersed && splitPair == nil
        let pacing =
            !Tile.paced.isEmpty
            || (!atRestOverview && CACurrentMediaTime() - Tile.pacedAt < 0.05)
        Tile.lock.unlock()
        defer {
            Self.pendingSwap.removeAll(keepingCapacity: true)
            Self.onesSwap.removeAll(keepingCapacity: true)
        }
        // a pending picture is newer (setLOD empties the queue when the rate changes)
        for (id, (s, _)) in Self.onesSwap where Self.pendingSwap[id] == nil { Self.pendingSwap[id] = s }
        // the report's screen and lag counters: tests, Debug Mode and the frame-rate box only, not every frame of a
        // normal run
        if hooks || fpsBox != nil || Perf.on, tick, let f = focus, f.lod.fps >= effectiveMaxHz {
            let one = Self.onesSwap[f.id]
            pacedTicks += 1
            if one == nil { pacedRepeats += 1 }
            if let (_, at) = one, at > 0 {  // lag: from the stage frame to the frame of your screen that shows it
                let ms = (shownAt - Double(at) / Double(Tile.second)) * 1000
                if ms > -50, ms < 500 {
                    lagSum += ms
                    lagN += 1
                    lagMax = max(lagMax, ms)
                }
            }
        }
        // Wake the display link when paced frames arrive continuously (< 80 ms apart, e.g. video/scroll), a backlog
        // remains, or direct scroll/input just occurred so scroll frame 0 gets 120 Hz pacing immediately while
        // isolated blinking carets stay asleep.
        if !tick, !Self.onesSwap.isEmpty || more {
            let now = CACurrentMediaTime()
            let recentInput = Tile.recentDirectInput(within: 0.5, now: now)
            let liveVideoPaced =
                ((focus?.videoAt ?? 0) > 0 && focus?.media == .audio)
                || Self.onesSwap.keys.contains { id in
                    tiles[id].map { ($0.videoAt > 0 && $0.media == .audio) || ($0.lod.fps >= 60 && moving($0)) }
                        ?? false
                }
            if Self.shouldWakePacedLink(
                more: more, sinceLastPaced: now - lastPacedWakeAt, recentInput: recentInput),
                Self.allowPacedLinkWake(
                    inside: inside != nil, activeStage: immersed || splitPair != nil,
                    hasLiveVideo: liveVideoPaced,
                    moving: fly != nil || steering != nil || drag != nil,
                    onBattery: lastBatteryOn == true, more: more, recentInput: recentInput)
            {
                wake(force: true)
            }
            if !Self.onesSwap.isEmpty { lastPacedWakeAt = now }
        }
        guard !Self.pendingSwap.isEmpty else { return pacing }
        // While a fullscreen modal backdrop blur is up, skip applying new surfaces to occluded background tiles so
        // WindowServer keeps the 4K modal blur static from frame 0; cache fresh frames for Switcher previews so
        // arrowing Down -> Up never jumps backwards in time, and update only the active Switcher preview.
        if modal != nil {
            if let s = switcher {
                for (id, frame) in Self.pendingSwap {
                    guard let t = tiles[id], t.paused != .concealed, t.sizing == nil, t.morphHold == nil else {
                        continue
                    }
                    s.modalPreviewCache[id] = (frame.surface, surfaceContentsRect(for: t, surface: frame.surface))
                }
                if let t = s.current, let hit = s.modalPreviewCache[t.id] {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    s.preview.contents = hit.surface
                    if s.preview.contentsRect != hit.rect { s.preview.contentsRect = hit.rect }
                    CATransaction.commit()
                }
            }
            return pacing
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, frame) in Self.pendingSwap {
            let surface = frame.surface
            if id == pip?.id {
                let rect =
                    (surface as? IOSurface).flatMap { s in Tile.marked(s).map { Tile.unit($0, s) } }
                    ?? CGRect(x: 0, y: 0, width: 1, height: 1)
                pip?.setDisplayedContents(surface, sampleBuffer: frame.sampleBuffer, rect: rect)
                if mini?.tile === pip {
                    mini?.picture.contents = surface
                    if mini?.picture.contentsRect != rect { mini?.picture.contentsRect = rect }
                }
                continue
            }
            guard let t = tiles[id] else { continue }
            show(t, surface, sampleBuffer: frame.sampleBuffer)
            if t.unveil || isWaking(t) || t.paused == .stale || t.frostSpot != nil { firstPicture(t) }
            t.pickFilter(cam.scale * (window?.backingScaleFactor ?? 2))
            if armedPageWatchCount > 0 { evaluatePageWatchFrame(tile: t, digest: nil) }
        }  // Loader.swift: once per tile
        syncPageCutouts()
        syncWipeCompare()
        syncQuickPeek()
        CATransaction.commit()
        if Perf.on, directTile == nil {
            // in a frame its own commit comes later (Perf.frame)
            if tick { Perf.shared.layerDue = true } else { Perf.shared.shown(at: CACurrentMediaTime(), via: "layer") }
        }
        return pacing
    }

    /// Rubber band: a pinch or Command-scroll past 6% or 100% gives softly (band), from
    /// the raw zoom your hand asked for since the gesture began.
    func bandZoom(_ c: inout Camera, about p: CGPoint, by f: CGFloat) {
        bandAt = p
        guard !calm else { return c.zoom(about: p, by: f) }  // Reduce Motion: a hard stop, nothing springs back
        let raw = (rawL ?? unband(log(c.scale))) + log(f)
        // the limit, once a gesture and only when your hand clearly goes past it: at 100% the small unrest of two
        // fingers crosses the limit again and again
        if rawL == nil { limitFelt = false }
        if !limitFelt, raw > log(Camera.maxScale) + 0.03 || raw < log(Camera.minScale) - 0.03 {
            limitFelt = true
            haptic(.limit)
        }
        rawL = raw
        c.zoom(about: p, to: exp(band(raw)))
    }
    /// Past a zoom limit and no finger on the trackpad: the zoom springs back to the limit about the point it
    /// was pinched at, from the speed it has (critically damped, 0.3 s).
    func settleBand() {
        var c = steering?.to ?? cam
        guard c.scale > Camera.maxScale || c.scale < Camera.minScale else { return }
        c.zoom(about: bandAt, to: min(Camera.maxScale, max(Camera.minScale, c.scale)))
        glide(to: c, about: bandAt, response: Tokens.Flight.settle)
    }
    /// Fingers off after a pinch: back from past a limit, or a fast pinch coasts on a little. New
    /// input takes over at any frame.
    func pinchEnded(_ p: CGPoint) {
        held = false
        rawL = nil
        thrown = flung()
        defer { thrown = nil }
        let target = steering?.to ?? cam
        if catchPinch(target, at: p) { return }
        if target.scale > Camera.maxScale || target.scale < Camera.minScale { return settleBand() }
        guard let s = thrown else { return }
        let v = log(s.to.scale / s.from.scale) / CGFloat(s.dt)
        let F = Tokens.Flight.self
        guard abs(v) > F.flickZoom else { return }
        var c = s.to
        c.zoom(about: p, to: min(Camera.maxScale, max(Camera.minScale, s.to.scale * exp(F.zoomCoast * v))))
        glide(to: c, about: p, coast: 1 / F.zoomCoast)
    }
    /// A drag of the empty canvas let go while still moving (over 150 points a second): the view coasts on and
    /// slows down, as a scroll view does.
    func panEnded() {
        thrown = flung()
        defer { thrown = nil }
        guard let s = thrown else { return }
        let F = Tokens.Flight.self
        let v = CGPoint(
            x: (s.to.offset.x - s.from.offset.x) / CGFloat(s.dt), y: (s.to.offset.y - s.from.offset.y) / CGFloat(s.dt))
        guard hypot(v.x, v.y) > F.flickPan else { return }
        var c = s.to
        // it comes to rest on whole points
        c.offset = CGPoint(x: (c.offset.x + v.x / F.panDecay).rounded(), y: (c.offset.y + v.y / F.panDecay).rounded())
        glide(to: c, coast: F.panDecay)
        if hooks { log("coast: \(Int(hypot(v.x, v.y))) points a second") }
    }

    func zoom(by f: CGFloat) {
        guard free(.zoom) else { return }  // Lock.swift: the menu's Zoom In and Zoom Out
        var c = fly?.to ?? steering?.to ?? cam
        c.zoom(about: CGPoint(x: bounds.midX, y: bounds.midY), by: f)
        checkWorkingScopeRelease(for: c)
        glide(to: c)
    }  // Two Command-= in a row give 1.96x
    func fitFocus() {
        if let t = pointed() { return jump(to: t) }
        endFull()
        if let t = focus ?? ordered.max(by: { $0.used < $1.used }) { glide(to: tileView(t)) }
    }
    /// Pure visibility check for `uncoverForCamera`: keeps a tile lidded unless it intersects `bounds` (or the
    /// `-bounds/2` pre-wake halo during a flight) at either the current or target camera.
    static func shouldKeepLid(
        tileFrame: CGRect, cam: Camera, target: Camera, bounds: CGRect, expandHalo: Bool
    ) -> Bool {
        let near = expandHalo ? bounds.insetBy(dx: -bounds.width / 2, dy: -bounds.height / 2) : bounds
        return !cam.toView(tileFrame).intersects(near) && !target.toView(tileFrame).intersects(near)
    }

    /// Unlids any covered tile intersecting the viewport (expanded by half the viewport when `expandHalo` is true
    /// for flight pre-wake) at `target` and current `cam`. Flights call this once before frame 1 so
    /// `apply(flying: true)` never mutates `NSWindow` lids mid-flight; resting `apply(flying: false)` uses exact
    /// `bounds` to match `updateLOD` and avoid 1 ms `lids: 0 -> N` churn.
    func uncoverForCamera(_ target: Camera, expandHalo: Bool = true) {
        guard !lids.isEmpty else { return }
        let real = Self.realScreenFrames()
        let realFrames = real.isEmpty ? [window?.screen?.frame ?? NSScreen.main?.frame ?? .zero] : real
        var anyUncover = false
        for (id, w) in lids {
            if CanvasView.lidOverlapsAnyRealScreen(w.frame, realFrames: realFrames) {
                anyUncover = true
                break
            }
            guard let t = tiles[id] else {
                anyUncover = true
                break
            }
            if !Self.shouldKeepLid(
                tileFrame: t.layer.frame, cam: cam, target: target, bounds: bounds, expandHalo: expandHalo)
            {
                anyUncover = true
                break
            }
        }
        guard anyUncover else { return }
        var keep = Set<CGWindowID>(minimumCapacity: lids.count)
        for id in lids.keys {
            guard let t = tiles[id] else { continue }
            if Self.shouldKeepLid(
                tileFrame: t.layer.frame, cam: cam, target: target, bounds: bounds, expandHalo: expandHalo)
            {
                keep.insert(id)
            }
        }
        lid(keep)
    }

    func apply(flying: Bool = false) {
        // Never mutate NSWindow lids or read `w.frame` during active flight frames; `glide(to:)` handles destination
        // unlidding once before frame 1. Resting applies match `updateLOD`'s exact `bounds` visibility test.
        if !flying, !lids.isEmpty {
            uncoverForCamera(fly?.to ?? cam, expandHalo: false)
        }
        // its rings are fixed to the window and the mesh is not. One compare a frame
        if rippleHost != nil, cam != rippleCam { endRipple() }
        // the view moves under a still pointer: the peek closes. One compare a frame
        if peekFor != nil { peekAt(nil) }
        // the view moves: the name field and any cutout crop overlay belong to the previous view
        endRename(commit: true)
        if isCutoutCropActive { cancelCutoutCrop() }
        if !flying { motion = .rest }
        lastMove = max(lastMove, CACurrentMediaTime())
        settled = false  // max: a spring that still settles (settleFor) keeps its later time
        wake()
        let scaleChanged = cam.scale != stripScale
        layoutClock(zooming: flying && scaleChanged)  // it grows and fades with the zoom (Clock.swift)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutGrid()
        // Strips and rings are in the world layer, so a pan moves them with it. Only a change of zoom lays
        // them out again, viewport-culled so offscreen tiles pay zero Core Animation commits at 120 fps.
        let vis = viewWorld.insetBy(dx: -200 / max(cam.scale, 0.01), dy: -200 / max(cam.scale, 0.01))
        if scaleChanged {
            stripScale = cam.scale
            let backing = window?.backingScaleFactor ?? 2
            for t in tiles.values where t.window != nil {
                if t.layer.frame.intersects(vis) {
                    layoutLabel(t, moving: true)
                    t.pickFilter(cam.scale * backing)
                } else {
                    t.stripDirty = true
                    hasDirtyStrips = true
                }
            }
            for t in loaders { layoutLabel(t, moving: true) }  // placeholders wear the same strip
            layoutHover()
            // the focus ring: 1.5 points on the screen at any zoom (2.5 with Increase Contrast)
            layoutRing(moving: flying)
            // Zones morph continuously at 120 Hz during zoom/flight instead of snapping 150 ms after landing.
            if !zoneStore.zones.isEmpty { layoutZones(moving: true) }
        } else if hasDirtyStrips {
            var remaining = false
            for t in tiles.values where t.stripDirty && t.window != nil {
                if t.layer.frame.intersects(vis) {
                    layoutLabel(t, moving: true)
                } else {
                    remaining = true
                }
            }
            hasDirtyStrips = remaining
        }
        world.position = cam.offset
        let near = nearReach
        let nextMaxScale = max(near, (full == nil && splitPair == nil ? near : reach) / (focus?.zoom ?? 1))
        // under your fingers the limit does not come down: the view would jump to it
        if Camera.maxScale != nextMaxScale, !held || nextMaxScale > Camera.maxScale { Camera.maxScale = nextMaxScale }
        world.setAffineTransform(CGAffineTransform(scaleX: cam.scale, y: cam.scale))
        layoutDepth()
        // Per frame the map's view ring only; the blocks and the zoom readout at rest
        // (updateLOD). In this commit: one a frame, not two
        layoutMap(ringOnly: true)
        if armedPageWatchCount > 0 { syncPageWatchBadges() }
        if !flying { layoutZonesIfScaleChanged() }
        if filterLensBar != nil || activeFilterLens != .all { layoutFilterLensBar() }
        if quickPeekOverlay != nil { syncQuickPeek() }
        if wipeCompareOverlay != nil { syncWipeCompare() }
        if isTabDrawerOpen { syncTabDrawer() }
        CATransaction.commit()
        if scaleChanged {
            let nextZoomHid = topBarHiddenByZoom(camera: fly?.to ?? cam)
            if nextZoomHid != lastZoomHidToolbar {
                lastZoomHidToolbar = nextZoomHid
                fadeBars()
            }
        }
        if !flying { updateNearShade() }
    }

    /// How much larger than it is a window is shown where it fills your screen. A window is never larger than its place on
    /// the hidden display, which has the size of your fastest screen (tileSize): 1 there, 2.2 on a 4K screen beside a
    /// MacBook. No more than 2.5, nor so much that a screen that stands upright leaves a page too narrow for two halves
    /// (browsers stop at 500 points).
    var reach: CGFloat {
        let s = clearScreen
        let k = max(s.width / CanvasView.tileSize.width, s.height / CanvasView.tileSize.height)
        // 1.05: a notch is 3% of the height, and its screen is not known for a moment
        return k > 1.05 ? min(k, 2.5, max(1, s.width / 1006)) : 1
    }
    /// The same for near full and your pinch, where text stays sharp: a window's picture has 2 pixels a point, enough for
    /// that on a plain screen, and on a Retina one for 100%.
    var nearReach: CGFloat { (window?.backingScaleFactor ?? 2) < 2 ? reach : 1 }
    /// Pure capture pixel-scale rule shared by `report()` blurry-heal and `snapMatches()`: capped by the active hidden
    /// display's `stageScale` (`currentStageScale`) while raising to `ceil(max(backingScale, reach))` so 4K Focus
    /// stays sharp and clamshell/1x transitions never trigger blurry-heal loops.
    static func capturePixelScale(stageScale: Int, backingScale: CGFloat, reach: CGFloat) -> CGFloat {
        let cap = CGFloat(max(stageScale, 1))
        let needed = ceil(max(backingScale, reach))
        return max(1, min(cap, needed))
    }
    /// Target capture pixel scale on the current display. Headless offscreen canvases (`window == nil`) keep 2x so
    /// snapshot checks stay deterministic regardless of the host runner's backing scale.
    var tileCaptureScale: CGFloat {
        guard let win = window else { return 2 }
        return Self.capturePixelScale(
            stageScale: currentStageScale, backingScale: win.backingScaleFactor, reach: reach)
    }
    /// Pure overlap between `CanvasView`'s actual screen top and the screen's hardware notch band.
    /// Returns `0` whenever macOS has already constrained the full-screen window below the notch or on notchless displays.
    static func computeNotchOverlap(
        contentScreenMaxY: CGFloat, screenMaxY: CGFloat, safeAreaTop: CGFloat
    ) -> CGFloat {
        guard safeAreaTop > 0 else { return 0 }
        return min(safeAreaTop, max(0, contentScreenMaxY - (screenMaxY - safeAreaTop)))
    }

    /// Exact overlap between `CanvasView`'s top edge and the screen's camera-notch inset (0 in below-notch
    /// full-screen spaces, windowed mode below the menu bar, or notchless displays).
    var notchOverlap: CGFloat {
        guard let win = window, let scr = win.screen, scr.safeAreaInsets.top > 0 else { return 0 }
        let contentTop =
            bounds.height > 0 ? win.convertToScreen(convert(bounds, to: nil)).maxY : win.frame.maxY
        return Self.computeNotchOverlap(
            contentScreenMaxY: contentTop, screenMaxY: scr.frame.maxY, safeAreaTop: scr.safeAreaInsets.top)
    }
    /// Pure Focus Mode target window size: always clears `notchOverlap` (even when `reach == 1`, such as a 4K
    /// launch moved onto a notched MacBook) and clamps to `tileSize`.
    static func focusSize(bounds: CGSize, tileSize: CGSize, notchOverlap: CGFloat) -> CGSize {
        let clearH = bounds.height > 0 ? max(200, bounds.height - max(0, notchOverlap)) : 0
        let s = CGSize(width: bounds.width, height: clearH)
        let rawK = max(s.width / max(tileSize.width, 1), s.height / max(tileSize.height, 1))
        let k: CGFloat = rawK > 1.05 ? min(rawK, 2.5, max(1, s.width / 1006)) : 1
        return CGSize(
            width: min((s.width / k).rounded(), tileSize.width),
            height: min((s.height / k).rounded(), tileSize.height))
    }
    /// A window in focus: your screen's shape below any notch overlap, at `reach` as large as the screen.
    var focusSize: CGSize {
        Self.focusSize(bounds: bounds.size, tileSize: CanvasView.tileSize, notchOverlap: notchOverlap)
    }
    /// The canvas without any camera-notch overlap at the top edge.
    private var clearScreen: CGSize {
        CGSize(width: bounds.width, height: bounds.height > 0 ? max(200, bounds.height - notchOverlap) : 0)
    }

    /// The view of one window, always the same two. Focus: the window from edge to edge. Else near full: its
    /// title above it and 12 points of canvas around, at `nearReach` at most, so its text is sharp.
    func tileView(_ t: Tile) -> Camera {
        tileView(t, size: t.want ?? t.size)
    }
    /// Computes `tileView` for an explicit logical window size `s` (used by `Sizes.sized` to test pre-resize framing).
    func tileView(_ t: Tile, size s: CGSize) -> Camera {
        var c = cam
        let mid = t.layer.position
        let w = s.width * t.zoom
        let h = s.height * t.zoom
        let f = CGRect(x: mid.x - w / 2, y: mid.y - h / 2, width: w, height: h)
        let m = CanvasView.margin
        if fills(t) {
            c.scale = page?.id == t.id ? min(bounds.width / w, bounds.height / h) : reach / t.zoom
            c.look(at: CGPoint(x: f.midX, y: f.midY), in: bounds.size)
        } else {
            let room = CGRect(
                x: m, y: m, width: bounds.width - 2 * m,
                height: max(120, bounds.height - notchOverlap - CanvasView.header - CanvasView.titleAir - m))
            let k = min(room.width / w, room.height / h)
            // Chrome gives a window a point or two more than asked: 100%, not a soft 99.9%
            let most = nearReach / t.zoom
            c.scale = k > 0.99 * most ? most : k
            c.offset = CGPoint(x: room.midX - f.midX * c.scale, y: room.midY - f.midY * c.scale)
        }
        if t === inside, menuOverflow.isNonZero {  // setAside
            let shift = menuAsideShift(
                tileViewRect: c.toView(f), overflow: menuOverflow, scale: c.scale * t.zoom, bounds: bounds.size)
            c.offset.x += shift.x
            c.offset.y += shift.y
        }
        c.pin(f)  // The tile's edge on a whole point
        return c
    }

    /// A click on a window's block in the map: the view flies to that window and it gets the keyboard (a hidden
    /// card of a pile comes on top first, Stacks.swift). If the jump is not taken within 1 s it is asked once
    /// more, then a toast says so. Only the newest jump is checked.
    func jump(to t: Tile, felt: Bool = true) {  // felt: false, a window closed by itself
        // a window that closed while the switcher showed its row: no flight to where it was (row 10 of
        // review code-3)
        guard tiles[t.id] === t else { return }
        // Exiting activeWorkingScope when explicitly jumping to a tile outside the scope prevents trapping the user.
        if activeWorkingScope != nil, !workingScopeContains(t.id) {
            clearWorkingScope(animated: true)
        }
        if selectedZoneID != nil { selectedZoneID = nil }
        // Lock.swift: pan lock keeps jumps within the locked view.
        guard inLockedView(t) else { return lockedTry(.pan) }
        // a split is one place to go to; in it, only the keyboard goes to the other half
        if let p = split(of: t) { return openSplit(p, on: t) }
        // Exiting Split Focus before jumping prevents flying to a tile hidden by solid(true). From the picture you see.
        if splitPair != nil { endSplitPair(stay: true) }
        if let p = page, p.id != t.id, let pt = tiles[p.id] {
            closeFilm(pt)
            pt.hold(nil)
            pagesOut(quick: true) { [weak self, weak pt, weak t] ok in
                guard let self, let pt, self.page?.id == pt.id else { return }
                if ok {
                    self.pageEnd(pt) { [weak self, weak t] in
                        guard let self, let t, self.tiles[t.id] === t else { return }
                        self.jump(to: t, felt: felt)
                    }
                } else {
                    pt.hold(0)
                    self.uncoverPage()
                }
            }
            return
        }
        // focus is a mode: it stays while you go from window to window, and ends when you leave it
        if full != nil, full?.id != t.id { enterFull(t) }
        fullBefore = nil
        if felt { haptic(.change) }
        if isUnder(t) { bringTop(t) }
        let willFocus = t.staged && t.ax != nil && t.app != nil && place(t) != nil
        glide(to: tileView(t), deferLOD: willFocus)
        if fly != nil { depthDip(except: t) }
        focusOn(t)  // depthDip: long flights only
        if willFocus { updateNearShade() }
        coachStep("coachJumped")
        if focus === t {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.checkKeyboard(t) }
        }
    }
    func checkKeyboard(_ t: Tile, flying: Bool = false, again: Bool = false) {
        guard focus === t, t.paused != .concealed, centred === t || inside === t,
            // Only while you are still in the window: after a tap it may be one you just left.
            mayFront(t),
            tiles[t.id] === t, renaming == nil, modal == nil, let pid = t.pid
        else { return }
        // A flight longer than 1 s: the activation waits for the landing, so the 1 s counts from there.
        if afterFlight != nil || afterFlightPending {
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.checkKeyboard(t, flying: true)
            }
        }
        if flying {
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.checkKeyboard(t) }
        }
        focusQueue.async { [weak self] in
            let focusedElem = chromeFocusedElement(pid)
            let focusedID = focusedElem.flatMap(axWindowID)
            let focusedSubrole = focusedElem.flatMap { axString($0, kAXSubroleAttribute) }
            let mainID = chromeMainWindowID(pid)
            DispatchQueue.main.async {
                guard let self else { return }
                // A popover focusOn kept open holds the focus for this tile: the keyboard is fine, no toast.
                let ok = Self.isFocusedOrHoldingTilePopover(
                    focusedWindowID: focusedID, focusedSubrole: focusedSubrole, mainWindowID: mainID, tileID: t.id,
                    frontMatchesTilePID: true,
                    hasActivePopups: !self.popups.isEmpty || !self.activeOverlayPopupFrames(for: t.id).isEmpty,
                    trackedTileIDs: Set(self.tiles.keys))
                guard self.focus === t, self.modal == nil,
                    !ok || NSWorkspace.shared.frontmostApplication?.processIdentifier != pid
                else { return }
                let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
                if !again {
                    log(
                        "jump: window \(t.id) has no keyboard yet (its app's focused window: \(ok), front app \(front)), asked again"
                    )
                    self.focusOn(t)
                    return DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        self.checkKeyboard(t, again: true)
                    }
                }
                log(
                    "jump: window \(t.id) did not take the keyboard in 0.9 s (its app's focused window: \(ok), front app \(front))"
                )
                self.showToast(Copy.Toast.noKeyboard)
            }
        }
    }

    /// Four-finger tap: pure `Focus ↔ Zoomed Canvas View` toggle. Never escalates or resets zoom out to
    /// `All Windows` (explicit `All Windows` / `all` shortcut / `"All ↗"` chip / pinch-out handle full-canvas exit).
    func toggleFocusOverview() {
        func activateAfterToggle() {
            if Self.shouldDeferOverviewActivation(flying: fly != nil) {
                enqueueOnLanded { [weak self] in
                    guard let self, self.fly == nil, self.full == nil, self.inside == nil else { return }
                    self.activateCanvasIfFamilyFront()
                }
            } else {
                activateCanvasIfFamilyFront()
            }
        }
        if isCutoutCropActive { cancelCutoutCrop() }
        if selectedZoneID != nil { selectedZoneID = nil }
        if pipInside { leavePip() }
        if splitPair != nil {
            haptic(.change)
            hover(nil)
            leaveTile(why: "overview")
            fullBefore = nil
            endSplitPair()
            activateAfterToggle()
            return
        }
        if let p = page, let pt = tiles[p.id] {
            if pageExitToOverview { return }
            haptic(.change)
            hover(nil)
            leaveTile(why: "overview")
            fullBefore = full?.id ?? fullBefore ?? p.id
            exitPageToOverview(pt)
            activateAfterToggle()
            return
        }
        let now = fly?.to ?? cam
        let wasFull = full != nil
        let activeSingleTile: Tile? =
            full.flatMap { tiles[$0.id] }
            ?? [inside, focus].compactMap({ $0 }).first { !$0.closing && now.near(tileView($0)) }
            ?? tiles.values.first { !$0.closing && !isHiddenCard($0) && now.near(tileView($0)) }
        if wasFull || activeSingleTile != nil {
            // Leaving Focus or Near-Full: return to the user's zoomed canvas view (WorkingScope or saved lookout),
            // preserving both so the next 4-finger tap toggles right back into the focused tile.
            if focus == nil, let t = activeSingleTile { focus = t }
            let was = full?.id ?? fullBefore
            haptic(.change)
            hover(nil)
            leaveTile(why: "overview")
            endFull(skipNearShade: true)
            guard let target = overviewTargetCamera(from: now) else { return }
            if let sc = adaptedWorkingScopeCamera(), now.near(sc), !target.near(sc) {
                clearWorkingScope(animated: true)
            }
            fullBefore = was
            let keepLookout = lookout
            glide(to: target)
            if activeWorkingScope == nil, let keepLookout, !keepLookout.near(now) {
                lookout = keepLookout
            }
            activateAfterToggle()
            return
        }
        // Currently on the canvas (zoomed view, WorkingScope, or Overview): toggle straight into the pointed or
        // focused tile, saving the current canvas framing so the next 4-finger tap returns to this exact view.
        guard
            let t = pointed()
                ?? fan.flatMap({ f in focus.flatMap { fanned($0.id) ? $0 : nil } ?? tiles[f.pile[f.pick]] })
                ?? focus
                ?? tiles.values.filter({ !$0.closing }).max(by: { $0.used < $1.used })
        else { return }
        if activeWorkingScope == nil {
            lookout = now
        }
        log("go: 4-finger tap toggle into window \(t.id)")
        let wantFull = fullBefore != nil || HotSettings.shared.clickFocus
        leaveTile(why: "overview")
        if wantFull && t.staged && !places.isEmpty { focusWindow(t) } else { jump(to: t) }
    }

    /// Option-Tab and two-finger double-tap, one rule: to the window with the ring, in
    /// focus when you came out of focus to look around; with none, all windows, and again: back to the window
    /// you worked in.
    func goPointed() {
        guard splitPair == nil, let t = pointed() else { return overview() }
        log("go: to window \(t.id), under the pointer")
        let wantFull = fullBefore != nil || HotSettings.shared.clickFocus
        leaveTile(why: "overview")
        if pipInside { leavePip() }
        if wantFull { focusWindow(t) } else { jump(to: t) }
    }
    /// All your windows at once. Again: back to the window you worked in.
    func overview() {
        guard window?.isVisible == true, window?.isOnActiveSpace == true else { return }
        performOverview()
    }
    /// True when at least one non-closing tile (excluding hidden stack under-cards) or moved-out mark intersects
    /// the current viewport at camera `c`. Works even while `solid(true)` has temporarily hidden non-focused layers.
    func showsVisibleTile(at c: Camera) -> Bool {
        guard !bounds.isEmpty else { return true }
        let tileFrames = tiles.values.compactMap { !$0.closing && !isHiddenCard($0) ? c.toView($0.layer.frame) : nil }
        let markFrames = outMarks.map { c.toView(place(of: $0)) }
        return hasVisibleTile(frames: tileFrames + markFrames, view: bounds)
    }
    /// Clamps `c`'s scale into `[Camera.minScale, limit]` around the viewport center, optionally preserving a scale
    /// above `limit` when `c` already matches an active tile's view.
    func clampCameraScale(_ c: Camera, maxScale: CGFloat? = nil, allowTileView: Bool = false) -> Camera {
        guard !bounds.isEmpty else { return c }
        let limit = maxScale ?? nearReach
        var out = c
        if out.scale > limit {
            let matchesCurrentTileView = allowTileView && tiles.values.contains { !$0.closing && c.near(tileView($0)) }
            if !matchesCurrentTileView {
                out.zoom(about: CGPoint(x: bounds.midX, y: bounds.midY), to: limit)
            }
        } else if out.scale < Camera.minScale {
            out.zoom(about: CGPoint(x: bounds.midX, y: bounds.midY), to: Camera.minScale)
        }
        return out
    }
    /// Adapts a saved camera (`pageOrigin`, `splitState.from`, `lookout`, `lockHome`) for the current display/bounds:
    /// clamps `scale` within `[Camera.minScale, maxScale]` (default `nearReach`) unless it already matches an active
    /// tile view, preserves framing when any tile stays visible, and falls back to `allView()` only if empty.
    func adaptCamera(_ c: Camera, maxScale: CGFloat? = nil) -> Camera {
        let out = clampCameraScale(c, maxScale: maxScale, allowTileView: true)
        if showsVisibleTile(at: out) { return out }
        return allView() ?? out
    }

    func overviewTargetCamera(from now: Camera, allowLookout: Bool = true) -> Camera? {
        let scopeCamera: Camera? = {
            guard fan == nil, viewHome == nil, let sc = adaptedWorkingScopeCamera() else { return nil }
            guard !now.near(sc) else { return nil }
            return sc
        }()
        let savedLookout: Camera? = {
            guard allowLookout, fan == nil, viewHome == nil, scopeCamera == nil, let saved = lookout else {
                return nil
            }
            let clamped = clampCameraScale(saved)
            if tiles.count == 1, let only = tiles.values.first, clamped.near(tileView(only)) { return nil }
            guard !now.near(clamped), showsVisibleTile(at: clamped) else { return nil }
            return clamped
        }()
        return fanView() ?? viewHome ?? scopeCamera ?? savedLookout ?? allWindows()
    }

    func activateCanvasIfFamilyFront() {
        if window?.isOnActiveSpace == true, !NSApp.isActive, familyFront {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    static func shouldDeferOverviewActivation(flying: Bool) -> Bool { flying }

    /// Pure overview transition (separated from window visibility check so offscreen tests can exercise it).
    func performOverview() {
        if isCutoutCropActive { cancelCutoutCrop() }
        if selectedZoneID != nil { selectedZoneID = nil }
        if pipInside { leavePip() }
        // Deferring activation until landing prevents frame-1/2 stalls on zoom-out flights.
        func activateAfterOverview() {
            guard Self.shouldDeferOverviewActivation(flying: fly != nil) else {
                activateCanvasIfFamilyFront()
                return
            }
            enqueueOnLanded { [weak self] in
                guard let self, self.fly == nil, self.full == nil, self.inside == nil else { return }
                self.activateCanvasIfFamilyFront()
            }
        }
        // Exiting Split Focus returns straight to the pre-split camera (or locked `viewHome`) without overwriting
        // the flight with `allWindows()`; a second tap once back in Overview then fits all windows.
        if splitPair != nil {
            haptic(.change)
            hover(nil)
            leaveTile(why: "overview")
            fullBefore = nil
            endSplitPair()
            activateAfterOverview()
            return
        }
        guard fan != nil || viewHome != nil || allPlaces != nil else { return }
        if let p = page, let pt = tiles[p.id] {
            if pageExitToOverview { return }
            haptic(.change)
            hover(nil)
            leaveTile(why: "overview")
            fullBefore = full?.id ?? fullBefore ?? p.id
            exitPageToOverview(pt)
            activateAfterOverview()
            return
        }
        let now = fly?.to ?? cam
        // Already resting on the locked overview with nothing pointed at: pulse the lock softly.
        if let home = viewHome, full == nil, now.near(home) {
            return lockedTry(lock.contains(.pan) ? .pan : .zoom)
        }
        haptic(.change)
        hover(nil)
        // focus ends at the overview: no hover goes back into the window you crossed out of, no resume
        // takes you back (at 60% zoom backIn still went in)
        leaveTile(why: "overview")
        let wasFull = full != nil
        let was = full?.id ?? fullBefore
        endFull(skipNearShade: true)
        // Two-step exit from Retained Working View: when already resting at the active Working Scope camera,
        // a second overview tap steps cleanly out to the full canvas and clears `activeWorkingScope`.
        if !wasFull, fan == nil, viewHome == nil, let scopeCam = adaptedWorkingScopeCamera(), now.near(scopeCam) {
            clearWorkingScope(animated: true)
            lookout = nil
            fullBefore = was
            if let fullCanvas = allView() ?? allWindows() {
                glide(to: fullCanvas)
                activateAfterOverview()
                if fly != nil { flightLog = (0, CACurrentMediaTime(), 0, "") }
            }
            return
        }
        // Return directly to `activeWorkingScope.camera` or saved `lookout` when leaving Focus Mode or Near-Full;
        // a second tap from Overview then falls through to `allWindows()`.
        guard let all = overviewTargetCamera(from: now) else {
            return
        }  // an open stack, or locked overview camera, else working scope, else saved lookout, else all windows
        // Judged by where the view is going, so Option-Tab twice quickly turns the flight back
        // instead of starting it again. Never immediately re-enter focus on the tap that just exited it.
        if !wasFull, now.near(all),
            let t = fan.flatMap({ f in focus.flatMap { fanned($0.id) ? $0 : nil } ?? tiles[f.pile[f.pick]] }) ?? focus
                ?? tiles.values.max(by: { $0.used < $1.used })
        {
            if was == t.id { focusWindow(t) } else { jump(to: t) }
        } else {
            fullBefore = was
            glide(to: all)
            activateAfterOverview()
            if fly != nil { flightLog = (0, CACurrentMediaTime(), 0, "") }
        }
    }

    /// Every window's place, with moved-out marks and visible zone rects so overview never clips zone headers.
    var allPlaces: CGRect? {
        let base = (tiles.values.filter { !$0.closing }.map(\.layer.frame) + outMarks.map(place)).reduce(
            nil as CGRect?
        ) { $0?.union($1) ?? $1 }
        guard let b = base else { return visibleZonesUnionRect() }
        return visibleZonesUnionRect().map { b.union($0) } ?? b
    }
    /// All windows at the zoom you had, so going into a window and out again does not change scale; only a
    /// manual zoom should. This is the view you went in from, moved only as far as a window is cut. Another
    /// zoom is used only when they do not fit at that one.
    func allWindows() -> Camera? {
        guard let r = allPlaces else { return nil }
        var c = lookout ?? fly?.to ?? steering?.to ?? cam
        // one window, near full: the same view again would be a tap that does nothing
        if tiles.count == 1, let t = tiles.values.first, c.near(tileView(t)) { return allView(r) }
        let v = c.toView(r)
        let w = bounds.width
        let isTop = HotSettings.shared.toolbarPlace != "Left"
        let filterH: CGFloat =
            filterLensBar.map { !$0.isHidden && $0.alphaValue > 0.05 ? $0.frame.height + 6 : 0 } ?? 0
        let topReserve: CGFloat =
            (isTop
                ? (toolbar.map { !$0.isHidden ? max(0, bounds.height - $0.frame.minY + 8) : 0 } ?? 0)
                : 0) + filterH
        let h = bounds.height - topReserve - CanvasView.header  // top toolbar + filter bar + title over top row
        guard v.width <= w, v.height <= h else { return allView(r) }
        c.offset.x += (max(0, -v.minX) - max(0, v.maxX - w)).rounded(.awayFromZero)
        c.offset.y += (max(0, -v.minY) - max(0, v.maxY - h)).rounded(.awayFromZero)
        return c
    }
    /// The view of every window, with 80 points of air, at 60% zoom at most; windows that Magic Fit made small
    /// may come as near as 60% of their real size, at 100% at most.
    func allView() -> Camera? {
        allPlaces.map { r in
            allView(visibleZonesUnionRect().map { r.union($0) } ?? r)
        }
    }
    func allView(_ r: CGRect) -> Camera {
        let isTop = HotSettings.shared.toolbarPlace != "Left"
        // Before full-screen entry finishes (window == nil in CanvasView.init), bounds still include the
        // notch inset on notched displays; add it here so Frame 0 matches post-fullscreen setFrameSize.
        let notchFallback: CGFloat =
            (window == nil && Settings.shared.bool(.fullScreen)
                && canvasScreen().map { abs(bounds.height - $0.frame.height) < 2 } == true)
            ? (canvasScreen()?.safeAreaInsets.top ?? 0) : 0
        let filterH: CGFloat =
            filterLensBar.map { !$0.isHidden && $0.alphaValue > 0.05 ? $0.frame.height + 6 : 0 } ?? 0
        let topBarClear: CGFloat =
            (isTop
                ? max(
                    centeredTopSafeInset() + max(toolbar?.frame.height ?? 34, 34) + 14,
                    toolbar.map { !$0.isHidden ? bounds.height - $0.frame.minY + 14 : 0 } ?? 0)
                : 48) + filterH
        let topClear = topBarClear + notchFallback
        let bottomClear = !isTop ? CanvasView.aboveBar + 8 : 52
        let room = CGRect(
            x: 48, y: bottomClear, width: max(bounds.width - 96, 120),
            height: max(bounds.height - topClear - bottomClear, 120))
        let padded = r.insetBy(dx: -40, dy: -40)
        let stripRoom = CanvasView.header + 4
        let framed = tiles.values.filter { !$0.closing && !isHiddenCard($0) && r.intersects($0.layer.frame) }
        let zooms =
            (tiles.isEmpty ? loaders.map(\.zoom) : (framed.isEmpty ? Array(tiles.values) : framed).map(\.zoom))
        // Keep the classic 60% overview cap on laptop screens while allowing larger 4K/ultrawide displays to breathe.
        let baseCap: CGFloat = bounds.width >= 2400 ? min(nearReach, 0.9) : 0.6
        let maxS = min(1, baseCap / min(zooms.max() ?? 1, 1))
        var c = cam
        c.scale = min(maxS, room.width / padded.width, max(room.height - stripRoom, 40) / padded.height)
        c.offset = CGPoint(
            x: (room.midX - padded.midX * c.scale).rounded(),
            y: (room.midY - stripRoom / 2 - padded.midY * c.scale).rounded())
        return c
    }
    func fitAll() {
        guard free(.view) else { return }
        if isCutoutCropActive { cancelCutoutCrop() }
        if pipInside { leavePip() }
        if let p = page, let pt = tiles[p.id] {
            clearWorkingScope(animated: true)
            selectedZoneID = nil
            leaveTile(why: "overview")
            exitPageToOverview(pt)
            return
        }
        if splitPair != nil { endSplitPair(animated: false, stay: true) }
        leaveTile(why: "overview")
        endFull(skipNearShade: true)
        gather(follow: false)
        if activeWorkingScope != nil { clearWorkingScope(animated: true) }
        if selectedZoneID != nil { selectedZoneID = nil }
        if let c = allView() { glide(to: c) }
    }

    @objc func tick(_ link: CADisplayLink) {
        // Fires 4 ms into the frame, not at its start. The window server collects the changes of all apps
        // about when this link fires; committed then, 1 picture in 4 came too late and was never shown.
        // Measured over 4 to 8 s scrolls: no wait 88 fps, 2 ms 112, 3 ms 115, 4 ms 117, 5 ms 116. With more
        // windows open 4 ms fell to 97 to 112, so the window you work in goes through Presenter.swift and
        // this wait covers the rest: moves of the view and the other tiles. It is a timer, not a sleep:
        // asleep, the main thread took no mouse event for half of every frame, and with a moving hand every
        // zoom had late frames.
        if idle > 3 {
            let now = CACurrentMediaTime()
            // Keep ProMotion warm only on VRR overview when neither `solid(true)` nor `directTile` is active, never
            // during a Space swipe, and pause immediately when `Hand` owns 120 Hz cursor drawing inside a tile.
            let proMotion = (window?.screen?.maximumFramesPerSecond ?? 60) > 60
            let swipeQuiet = now - fingersAt >= 1.5
            let canStir = Self.mayStir(solidActive: bg.isHidden, directActive: directTile != nil)
            let handOwnsCursor = inside != nil && hand != nil
            let hold = inside != nil ? (Tile.recentDirectInput(within: 2.0, now: now) ? 2.0 : 0.5) : Tokens.linkHold
            if !canStir || handOwnsCursor
                || !linkHolds(
                    visible: !outOfSight && swipeQuiet, idleFor: now - restAt, proMotion: proMotion, hold: hold)
            {
                if !awake.isHidden { awake.isHidden = true }
                lastTick = 0
                link.isPaused = true
                // Keep 20 Hz edge/bar/cursor-shape watching alive across the link pause during continuous motion
                // inside a tile so cursor shapes and edge/seam/FocusBar exits never stall up to 500 ms.
                if handOwnsCursor, !outOfSight, !systemAsleep, !isLockedOrSaver { armHandWatch() }
            } else {
                stir()
            }
            return
            // at rest: no work but stir, the screen kept at 120 Hz (Tokens.linkHold); pictures go by
            // the hop (Tile.asleep)
        }
        let early = link.timestamp + 0.004 - CACurrentMediaTime()
        guard !frameDue, early > 0.0002, early < 0.005 else {
            frameDue = false
            return frame(link)
        }  // the last one still waits: the main thread was busy, so now
        frameDue = true
        frameTimer.schedule(deadline: .now() + early, leeway: .nanoseconds(0))
    }
    /// Pure gate for opaque black `solid(true)` backdrop: never hide the canvas or other tiles mid-flight
    /// into Split Focus (wait until landed with `splitSeam` mounted) or standalone Focus.
    static func shouldEnableSolid(
        pageActive: Bool, fullAtRest: Bool, splitActive: Bool, splitReady: Bool, focusFilled: Bool
    ) -> Bool {
        pageActive || (fullAtRest && (splitActive ? splitReady : focusFilled))
    }
    /// Pure gate for `stir()`: never draw a `zPosition = 9999` translucent layer over `solid(true)` (`bg.isHidden`)
    /// or active Metal `Presenter` direct scanout (`directTile != nil`).
    static func mayStir(solidActive: Bool, directActive: Bool) -> Bool {
        !solidActive && !directActive
    }
    /// A point nobody sees (black at 1 or 2%) changes in every frame of the hold. The display link alone did
    /// not keep the screen at 120 Hz: with nothing new on it, the next zoom into a window had one 19 ms frame
    /// about 120 ms in (11 of 30 zooms, against 1 of 28 with the point).
    func stir() {
        guard Self.mayStir(solidActive: bg.isHidden, directActive: directTile != nil) else {
            if !awake.isHidden { awake.isHidden = true }
            return
        }
        if awake.superlayer == nil {
            awake.frame = CGRect(x: 2, y: 2, width: 1, height: 1)
            awake.zPosition = 9999
            awake.backgroundColor = .black
            awake.actions = Chrome.still("opacity", "hidden")
            layer?.addSublayer(awake)
        }
        if awake.isHidden { awake.isHidden = false }
        awake.opacity = awake.opacity > 0.015 ? 0.01 : 0.02
    }
    func frame(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        // Every move is worked out for the moment this frame will be on the screen, not for the moment this
        // code runs: the code runs 1 to 3 ms early or late, the screen does not.
        let shown = max(link.targetTimestamp, now)
        if link.duration > 0.004 { frameDur = link.duration }
        shownAt = shown
        let stageCursor: CGPoint? = (inside != nil || pipInside) ? CGEvent(source: nil)?.location : nil
        // One commit per frame: the pictures, the drawn pointer and the view move together. Each top-level
        // commit waits while the window server is behind (22 to 37 ms at a video start), and a separate
        // commit for the drawn pointer made a second wait at the end of the run-loop pass. The row
        // separates that wait from the tick's own work.
        let since = lastTick > 0 ? now - lastTick : 0  // 0: the link slept
        let moves = Perf.on ? doing : nil  // as the frame begins: its last one is part of the move
        CATransaction.begin()
        defer {
            let c0 = CACurrentMediaTime()
            let cpu = Perf.on ? clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) : 0
            CATransaction.commit()
            slow("commit", c0, cpu: cpu)
            slow("tick", now)
            if Perf.on {
                Perf.shared.frame(
                    now, gap: since, work: c0 - now, commit: CACurrentMediaTime() - c0, period: frameDur, doing: moves)
            }
            if inside != nil || pipInside {
                // Reuse stageCursor when the commit was fast (< 4 ms) to avoid a duplicate CGEvent.location IPC;
                // only re-read after a slow WindowServer commit so fast hand motion stays current.
                followHand(stagePoint: CACurrentMediaTime() - c0 < 0.004 ? stageCursor : nil)
            }
        }  // after the commit: what a move costs (a way out, a panel) never holds this frame
        if lastTick > 0 {
            let gap = now - lastTick
            worstNow = gap
            worstTick = max(worstTick, gap)
            // not a gap that began before the flight: nothing moved then
            if gap > frameDur * 1.5, let l = flightLog, now - l.at >= gap {
                flightLog?.slow += 1
                flightLog?.late += " \(Int((now - l.at) * 1000))+\(Int(gap * 1000))"
            }  // a late frame of the flight into a window (the "flight:" row)
        }
        lastTick = now
        ticks += 1
        // all new pictures of this frame, and one picture of the paced tile: committed with the rest of the
        // tick (the defer above)
        let pacing = showPictures(tick: true)
        let most = fly == nil ? 6 : 1
        let budget = stepStreams(now: now, most: most)
        let (keysIn, mods) = stepPointerOverlay(stageCursor: stageCursor)
        stepCamera(now: now, shown: shown)
        stepSplitGlide(now: shown)
        let parallaxActive = Backgrounds.stepParallax(dt: min(frameDur, 1.0 / 30))
        stepIdle(
            now: now, budget: budget, most: most, keysIn: keysIn, mods: mods, pacing: pacing,
            parallaxActive: parallaxActive)
    }

    func stepStreams(now: Double, most: Int) -> Int {
        // Landing frame +1: dispatch full LOD and stream reconciliation asynchronously right after this tick's
        // `CATransaction.commit()` so `updateLOD(force: true)` never stalls the display-link frame commit (5-11 ms).
        if fly == nil, steering == nil, landingLODDue {
            landingLODDue = false
            DispatchQueue.main.async { [weak self] in
                guard let self, self.fly == nil, self.steering == nil else { return }
                self.updateLOD(force: true)
            }
        }
        // Keep SCStream reconfigurations completely frozen during active flights so replayd/WindowServer never stall
        // mid-animation; only start a first stream for a blank tile that has no picture at all yet.
        var budget = most
        guard !systemAsleep, streamsCheckDue else { return budget }
        if fly != nil {
            for t in tiles.values
            where !Tile.held && !t.rests && t.lod.res == 0 && t.layer.contents == nil && t.wanted.fps > 0
                && t.wanted.res > 0
            {
                guard budget > 0 else { break }
                if t.setLOD(t.wanted) { budget -= 1 }
            }
            return budget
        }
        let moving = drag != nil || steering != nil || splitState.draggingSeam || splitState.glide != nil
        let restStill = !moving && now - lastMove > 0.15
        let swap = { (t: Tile) in
            t.part == t.shown
                ? t.filterDue
                : t.part != nil
                    ? t.shown != nil || !moving
                    : (restStill || (!moving && t === self.focus)) && (t.staged || now - t.offAt > 1)
        }
        var pendingMore = false
        for visibleFirst in [true, false] {
            for t in tiles.values
            where !Tile.held && !t.rests && (t.want == nil || t.slow || t.lod.res == 0)
                && t.wanted.fps > 0
                && (t.wanted != t.lod || t.scaleDue || swap(t) || t.miniCropDue || t.offSpaceSlow)
                && (t.wanted.fps > 1) == visibleFirst
            {
                guard
                    streamMayChange(t.wanted, t.lod, moving: moving) || t.scaleDue || swap(t) || t.miniCropDue
                        || t.offSpaceSlow
                else {
                    pendingMore = true
                    continue
                }
                guard budget > 0 else {
                    pendingMore = true
                    break
                }
                let wasSlow = t.offSpaceSlow
                if wasSlow { t.offSpaceSlow = false }
                if t.setLOD(t.wanted) {
                    budget -= 1
                } else if wasSlow {
                    t.offSpaceSlow = true
                }
            }
        }
        if let p = pip, !Tile.held, !p.rests, !miniClosed.contains(p.id), mini?.tile === p, p.lod.fps == 0, budget > 0 {
            if p.setLOD(LOD(res: miniLOD(p).res, fps: min(effectiveMaxHz, 60))) { budget -= 1 }
        }
        if !pendingMore, budget == most { streamsCheckDue = false }
        return budget
    }

    /// The window that has the keyboard, wherever the pointer is; nil when the keyboard is this app's or another's.
    var keysTile: Tile? {
        inside ?? (!NSApp.isActive && familyFront && window?.isOnActiveSpace == true ? focus : nil)
    }
    /// Restores `hold = .away(t, nil)` (and optionally reactivates `t.app` when Chukki is frontmost) for the active
    /// Focus, Split, or Near-Full tile after a transient overlay, launcher, popover, or aborted lid close ends.
    @discardableResult
    func restoreFocusAnchorIfNeeded(reactivate: Bool = true) -> Tile? {
        guard !Tile.quitting, inside == nil, modal == nil, newWindowPopover == nil, renaming == nil, fly == nil else {
            return nil
        }
        let candidate: Tile?
        if let sp = splitPair {
            candidate = focus.flatMap { sp.has($0.id) ? $0 : nil } ?? tiles[sp.left] ?? tiles[sp.right]
        } else if let fid = full?.id {
            candidate = tiles[fid]
        } else if let f = focus, centred === f || cam.near(tileView(f)) {
            candidate = f
        } else {
            candidate = nil
        }
        guard let t = candidate, tiles[t.id] === t, !t.closing, t.staged, t.paused == nil, !isConcealed(t) else {
            return nil
        }
        if hold == .free {
            hold = holdStep(hold, .paused(t, nil))
        }
        if reactivate, NSApp.isActive, window?.isOnActiveSpace != false {
            t.app?.activate()
        }
        return t
    }
    /// macOS is about to show a panel of its own (Spotlight, the app switcher). With Chrome active its window makes
    /// the stage the active display (log: "menu bar on stage") and the panel opens there, unseen. Leaving the tile
    /// and activating this app puts the panel on your screen; leave hold free so mouse movement cannot dismiss the
    /// opening system panel by jumping back into Chrome.
    /// Pure guard for restoring the `away` anchor when Chukki regains active/key status (e.g. after dismissing
    /// Spotlight, Raycast, or Mission Control with Escape), while skipping Chukki's own `systemPanelHere` /
    /// `Cmd+Shift+5` activations so opening system panels stay free of `backIn`.
    static func shouldRestoreFocusAnchorOnActivate(
        holdIsFree: Bool, onActiveSpace: Bool, modalOpen: Bool, lockedOrSaver: Bool,
        shotCornerActive: Bool, now: Double, shotGuardUntil: Double, systemPanelAt: Double,
        systemKeysHeld: Bool, shotKeysHeld: Bool
    ) -> Bool {
        guard holdIsFree, onActiveSpace, !modalOpen, !lockedOrSaver else { return false }
        guard !shotCornerActive, now >= shotGuardUntil, !systemKeysHeld, !shotKeysHeld else { return false }
        if systemPanelAt > 0, now - systemPanelAt < 0.35 { return false }
        return true
    }

    func systemPanelHere(_ why: String) {
        systemPanelAt = CACurrentMediaTime()
        leaveTile(why: why)
        if pipInside { leavePip() }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// True when the user pressed macOS's Emoji & Symbols shortcut (`Ctrl+Cmd+Space` or `Fn+E`).
    static func isEmojiPickerChord(flags: CGEventFlags, spaceDown: Bool, eDown: Bool) -> Bool {
        (flags.isSuperset(of: [.maskCommand, .maskControl]) && spaceDown)
            || (flags.contains(.maskSecondaryFn) && eDown)
    }

    /// Checks system shortcuts (Cmd+Tab, Cmd+Space, Ctrl+Arrow), Emoji Picker (Ctrl+Cmd+Space, Fn+E), and
    /// screenshot chords (Cmd+Shift+3/4/5) sub-frame. Callable from display-link ticks and input monitors.
    @discardableResult
    func checkSystemAndShotKeysNow() -> (keysIn: Tile?, mods: Bool) {
        let now = CACurrentMediaTime()
        let evFlags = NSEvent.modifierFlags
        let cmdCtrl = !evFlags.intersection([.command, .control]).isEmpty
        let mods = cmdCtrl || evFlags.contains(.function)
        let keysIn = inside ?? (mods ? keysTile : nil)
        let isSyntheticSpace =
            isSyntheticCommandSpaceActive(now: now)
            || NSApp.currentEvent?.cgEvent?.getIntegerValueField(.eventSourceUserData) == syntheticCommandSpaceTag
        let snap = systemKeySnapshot()
        let chordHit =
            !isSyntheticSpace
            && systemKeyChord.shouldFire(
                flags: snap.flags, tabDown: snap.tabDown, spaceDown: snap.spaceDown,
                arrowDown: snap.arrowDown, now: now)
        // Ctrl+Cmd+Space or Fn+E opens the Emoji & Symbols picker for the active browser input: flip stage capture
        // wide+foreign immediately at t=0 so the SCStream switch overlaps macOS opening the palette.
        let eDown =
            snap.flags.contains(.maskSecondaryFn)
            && CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_ANSI_E))
        if let t = keysIn, Self.isEmojiPickerChord(flags: snap.flags, spaceDown: snap.spaceDown, eDown: eDown) {
            wideTill = max(wideTill, now + 2.5)
            setWide(t, true, ["emoji"], foreign: true)
            lookSoon = max(lookSoon, now + 1.8)
            wakeLookTimer(urgent: true)
            for delay in [0.03, 0.12] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.inside != nil else { return }
                    self.lookMenus()
                }
            }
        }
        // One action per press: activate is not immediate, so for a few ticks the keys still count through
        // focus. Cleared when the keys go up.
        let keysHit = keysIn != nil && chordHit
        if keysHit, !keysSent, let t = keysIn {
            logBar(
                "keys: command-tab, command-space or control-arrow in window \(t.id), pointer \(inside == nil ? "on the canvas" : "in it"),",
                stageIDs)
            // control-arrow is a swipe by key: the canvas does not come back after it (AppDelegate, byHand)
            if evFlags.contains(.control) { fingersAt = CACurrentMediaTime() }
            if snap.spaceDown, !spotlightHasSpace() {
                launcherHere()
            } else {
                systemPanelHere("system key")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    logBar(
                        "keys: 150 ms later, active app \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"),",
                        self.stageIDs)
                }
            }
        }
        keysSent = keysHit
        let shotKind = cmdCtrl ? shotKeyKind() : .none
        let shotHit = shotKind != .none
        if shotHit, !shotKeysSent {
            keysWas = true
            log("screenshot: command-shift-3/4/5, releasing tile focus for capture and thumbnail")
            exitTileForScreenshot(at: CGEvent(source: nil)?.location, kind: shotKind)
        }
        shotKeysSent = shotHit
        return (keysIn, cmdCtrl)
    }

    private func stepPointerOverlay(stageCursor: CGPoint?) -> (keysIn: Tile?, mods: Bool) {
        // Your pointer in a tile, drawn at the same point of the picture from the pointer's current
        // position (one picture behind your hand). Keys also go to a tile with the pointer parked on the
        // canvas, because Chrome is the active app and its menu bar is on the stage. Modifiers are checked
        // first: the app asks only while Command or Control is down.
        let (keysIn, mods) = checkSystemAndShotKeysNow()
        if let t = inside, tiles[t.id] === t, let r = place(t) {
            refreshCursorShape()
            let at = drawnPointer(t, r, stagePoint: stageCursor)
            if at != handAt {
                handStill = 0
                handAt = at
                Tile.noteDirectInput(scroll: false)
                snapFocusReadingRateOnInput()
            } else {
                handStill += 1
            }
            if let h = hand { h.aim(handMap(t, r)) } else { cursor.position = at }
            cursor.isHidden = false
        } else if pipInside, let m = mini, m.tile === pip, let pf = pipStageFrame, pf.width > 10, pf.height > 10 {
            refreshCursorShape()
            let vf = m.pipPictureFrame(in: self)
            let k = max(vf.width / max(pf.width, 1), 0.01)
            let p = stageCursor ?? CGPoint(x: pf.midX, y: pf.midY)
            let at =
                hand?.seen(at: stageCursor)
                ?? CGPoint(x: vf.minX + (p.x - pf.minX) * k, y: vf.maxY - (p.y - pf.minY) * k)
            if at != handAt {
                handStill = 0
                handAt = at
                Tile.noteDirectInput(scroll: false)
                snapFocusReadingRateOnInput()
            } else {
                handStill += 1
            }
            let stage = stageBounds.at(CGPoint(x: pf.midX, y: pf.midY)) ?? pf
            if let h = hand {
                h.aim(HandMap(r: pf, v: vf, b: bounds, k: k, whole: false, stage: stage))
            } else {
                cursor.position = at
            }
            cursor.isHidden = false
        } else {
            hand?.aim(nil)
            if !cursor.isHidden { cursor.isHidden = true }
        }
        // a carried one also in the frame that sees you let go: it ends where your hand is
        if dragged, dragHeld || drag?.carried == true { pull() }
        if drag?.carried == true {
            wake()
            endLostPress()
        }  // it may get no event of its own: each frame looks for the end
        stepMap(min(frameDur, 1.0 / 60))
        playBar?.step(min(frameDur, 1.0 / 60))
        mini?.follow(late: worstNow > frameDur * 1.5)
        return (keysIn, mods)
    }

    #if HOOKS
        func testStepCamera(now: Double, shown: Double) {
            stepCamera(now: now, shown: shown)
        }
        func testStepIdle(now: Double) {
            stepIdle(now: now, budget: 0, most: 0, keysIn: nil, mods: false, pacing: false, parallaxActive: false)
        }
    #endif

    /// Dispatches `afterFlight` (browser activation and focus tip) only once the flight lands so cross-process
    /// activation never stalls the last 95%–100% deceleration frames on 120 Hz.
    static func shouldDispatchAfterFlight(
        flyNil: Bool, flyNear: Bool, modalOpen: Bool, hasCallback: Bool
    ) -> Bool {
        _ = flyNear
        return !modalOpen && hasCallback && flyNil
    }

    private func stepCamera(now: Double, shown: Double) {
        // Mark 95% progress for depth lift and click-in-tail handling without reconfiguring SCStreams mid-flight;
        // full LOD reconciliation runs cleanly on landing frame +1.
        if fly?.fresh == true {
            fly?.fresh = false
            fly?.t0 = shown - frameDur
        }
        if let f = fly, !f.near, f.progress(at: shown) > Tokens.Flight.liftAt {
            fly?.near = true
            flightThere = now
        }
        if let f = fly {
            if let c = f.camera(at: shown) {
                cam = c
                apply(flying: true)
            } else {
                cam = f.to
                apply()
                landingLODDue = true
                streamsCheckDue = true
            }
        } else if let s = steering {
            let u = min(max((shown - s.t0) / s.dur, 0), 1)
            cam = s.from.mixed(s.to, CGFloat(u))
            apply(flying: true)
            panFrames += 1
            if !panFresh { panStarved += 1 }
            panFresh = false
            if u >= 1 {
                steering = nil
                if !held { settleBand() }
                if fly == nil { updateNearShade() }
            }
        }
        if fly == nil {
            // After this frame's commit: a look at the window list in it cost 11 ms. It asks again whether the view rests.
            if steering == nil, !landingCallbacks.isEmpty {
                DispatchQueue.main.async { [weak self] in self?.drainLandingCallbacks() }
            }
            let into = steering == nil ? flightLog.flatMap { l in away.flatMap { $0.id == l.id ? $0 : nil } } : nil
            let c = flightClick
            flightClick = nil
            // Landed on the window that is yours, with the pointer over it: it goes in where it is.
            // This runs after the frame's commit, because the way in held the landing's frame for up to 41 ms.
            defer {
                if let t = into {
                    DispatchQueue.main.async {
                        if self.away === t, let p = CGEvent(source: nil)?.location, self.backIn(t, p), let c, c.t === t,
                            CACurrentMediaTime() - c.at < 1.5
                        {
                            self.sendClick(t, u: c.u, v: c.v)
                        }
                    }
                }
            }
            if let l = flightLog {
                flightLog = nil
                log(
                    "flight: \(l.id == 0 ? "to all windows" : "in window \(l.id)"), \(Int((now - l.at) * 1000)) ms, 95% there after \(Int((flightThere - l.at) * 1000)) ms,\(l.late.isEmpty ? "" : " late at\(l.late) ms,") slow frames \(l.slow)"
                )
            }
        }
        if Self.shouldDispatchAfterFlight(
            flyNil: fly == nil, flyNear: fly?.near == true, modalOpen: modal != nil, hasCallback: afterFlight != nil),
            let a = afterFlight
        {
            afterFlight = nil
            let gen = afterFlightGen
            afterFlightPending = true
            // Defer activation and focusTip out of stepCamera's synchronous CATransaction (matching
            // drainLandingCallbacks and backIn) so concealed-flight keysHome -> NSApp.activate + syncHotKeys
            // never stalls the landing tick for 10-12 ms.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.afterFlightGen == gen else { return }
                self.afterFlightPending = false
                guard !Tile.quitting, self.fly == nil else { return }
                if self.modal != nil {
                    if self.afterFlight == nil { self.afterFlight = a }
                    return
                }
                a()
                self.focusTip()
            }
        }
        // 95% of the way, or a hand took the view over: the others come back
        if dipped, fly.map({ $0.progress(at: shown) > Tokens.Flight.liftAt }) ?? true { depthLift() }
    }

    private func stepIdle(
        now: Double, budget: Int, most: Int, keysIn: Tile?, mods: Bool, pacing: Bool, parallaxActive: Bool
    ) {
        // Nothing moved for 4 ticks: stop ticking so idle wake-ups drop to zero. Picture updates alone do not
        // wake the link (showPictures), preventing continuously repainting pages from pinning it at 120 Hz.
        let shotReady = !outOfSight && !stages.isEmpty && NSEvent.modifierFlags.contains([.command, .shift])
        let keys = (keysIn != nil && mods) || shotReady
        let active =
            hasActiveMotion(now: now, budget: budget, most: most, keys: keys, pacing: pacing) || parallaxActive
        idle = active ? 0 : idle + 1
        // lastMove is ahead while the window still grows into your screen (sized)
        let full =
            fly == nil && steering == nil && drag == nil && (immersed || splitPair != nil)
            && (now >= lastMove || bg.isHidden)
        // not before the window has its focus size or Split Focus has landed: the theme, not a black void, shows until then
        solid(
            Self.shouldEnableSolid(
                pageActive: page != nil, fullAtRest: full,
                splitActive: splitPair != nil, splitReady: splitPair != nil && splitSeam != nil,
                focusFilled: focus.map(focusFilled) == true))
        if !Self.mayStir(solidActive: bg.isHidden, directActive: directTile != nil), !awake.isHidden {
            awake.isHidden = true
        }
        syncSteadyLightForDirectScanout()
        if idle > 3 {
            Tile.lock.lock()
            Tile.asleep = true
            // a picture that came in this instant is shown by the hop
            let left = !Tile.pending.isEmpty && !Tile.hopping
            if left { Tile.hopping = true }
            Tile.lock.unlock()
            restAt = now
            lastTick = 0
            if left { DispatchQueue.main.async { self.showPictures() } }
        }
    }

    /// Fetches the active macOS cursor bitmap on a dedicated serial queue when its seed changes or none is loaded yet.
    /// Caches bitmaps by `(cursorSeed, backingScale)` and routes updates onto `Hand`'s CAContext run loop so `hand.layer`
    /// is never mutated cross-thread from main.
    func refreshCursorShape() {
        let seed = cursorSeed?()
        let scale = max(window?.backingScaleFactor ?? 2, 1)
        let now = CACurrentMediaTime()
        if cursorLost, now < Self.cursorRetryAt { return }
        // One read of the shape costs 4 to 13.5 ms (measured). With a seed: trust the WindowServer seed and reuse
        // the cached bitmap indefinitely until the seed actually changes. Without a seed: poll every 200 ms.
        guard !cursorReading, edgePast == 0 || lastCursorTransparent else { return }
        if cursorHasArtwork && fly != nil { return }
        if let seed, seed != 0, Self.cursorCacheScale == scale, let hit = Self.cursorCache[seed] {
            if Self.cursorAppliedSeed != seed || Self.cursorAppliedScale != scale {
                Self.cursorAppliedSeed = seed
                Self.cursorAppliedScale = scale
                cursorSeen = seed
                applyCursor(
                    img: hit.img, size: hit.size, anchor: hit.anchor, scale: hit.scale, transparent: hit.isTransparent)
            }
            if cursorHasArtwork { return }
        } else if cursorHasArtwork,
            !(seed.map { $0 != cursorSeen } ?? (ticks % 24 == 0))
        {
            return
        }
        // Skip redundant NSCursor.currentSystem reads within 33 ms while seed is unchanged.
        if let seed, seed != 0, seed == Self.cursorLastReadSeed, now - Self.cursorLastReadAt < 0.033 {
            return
        }
        Self.cursorLastReadAt = now
        Self.cursorLastReadSeed = seed ?? -1
        cursorSeen = seed ?? 0
        cursorReading = true
        Self.cursorQueue.async { [weak self] in
            let c0 = CACurrentMediaTime()
            let seen = NSCursor.currentSystem
            let c = seen ?? .arrow
            let image = c.image
            let size = image.size
            let img = image.layerContents(forContentsScale: scale)
            let cg = asCGImage(img) ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let transparent = seen != nil && cg.map(Self.isTransparentCGImage) == true
            let anchor = CGPoint(x: c.hotSpot.x / max(size.width, 1), y: 1 - c.hotSpot.y / max(size.height, 1))
            let ms = (CACurrentMediaTime() - c0) * 1000
            DispatchQueue.main.async {
                guard let self else { return }
                self.cursorReading = false
                if seen == nil {
                    Self.cursorRetryAt = CACurrentMediaTime() + 10
                    if !self.cursorLost {
                        self.cursorLost = true
                        log("pointer: macOS gives no pointer shape, the arrow stands for all")
                    }  // Apple says a later macOS will always do so
                } else {
                    self.cursorLost = false
                    if let seed, seed != 0 {
                        if Self.cursorCacheScale != scale {
                            Self.cursorCache.removeAll(keepingCapacity: true)
                            Self.cursorCacheScale = scale
                        }
                        if Self.cursorCache.count >= 32, Self.cursorCache[seed] == nil {
                            Self.cursorCache.removeAll(keepingCapacity: true)
                        }
                        Self.cursorCache[seed] = CursorCacheEntry(
                            img: img, size: size, anchor: anchor, scale: scale, isTransparent: transparent)
                    }
                }
                guard self.inside != nil || self.pipInside || !self.cursorHasArtwork else { return }
                Self.cursorAppliedSeed = seed ?? -1
                Self.cursorAppliedScale = scale
                self.applyCursor(img: img, size: size, anchor: anchor, scale: scale, transparent: transparent)
                if ms > 4 { log(String(format: "slow: cursor shape %.1f ms, off the main thread", ms)) }
            }
        }
    }
    private func applyCursor(img: Any, size: CGSize, anchor: CGPoint, scale: CGFloat, transparent: Bool) {
        cursorHasArtwork = true
        lastCursorTransparent = transparent
        if let h = hand {
            h.setCursor(contents: img, size: size, anchor: anchor, scale: scale)
        } else {
            cursor.contentsScale = scale
            cursor.contents = img
            cursor.bounds.size = size
            cursor.anchorPoint = anchor
        }
    }

    /// Pure rule for whether the main-thread `CADisplayLink` must stay awake solely for pointer drawing:
    /// needed for floating PiP, when `Hand` is unavailable, or for the first 50 ms on tile entry (`h.aim` + cursor
    /// unhide). Once `Hand` owns 120 Hz cursor drawing on `chukki.hand`, main-thread ticks yield to `Hand`.
    static func needsMainLinkForPointer(
        inside: Bool, pipInside: Bool, hasHand: Bool, handStill: Int, sinceEnter: Double
    ) -> Bool {
        (pipInside && (handStill < 2 || sinceEnter < 0.15))
            || (inside && (hasHand ? sinceEnter < 0.05 : (handStill < 2 || sinceEnter < 0.15)))
    }

    /// Single predicate owning whether any feature needs the 120 Hz display link to keep ticking.
    /// When `Hand` already draws the 120 Hz cursor off-main inside a tile (`inside != nil && hand != nil`), the main
    /// display link does not need to spin at 120 Hz once initial cursor setup (`inAt`) finishes.
    func hasActiveMotion(now: Double, budget: Int, most: Int, keys: Bool, pacing: Bool) -> Bool {
        let mainPointerActive = Self.needsMainLinkForPointer(
            inside: inside != nil, pipInside: pipInside, hasHand: hand != nil, handStill: handStill,
            sinceEnter: now - inAt)
        return fly != nil || steering != nil || landingLODDue || budget < most || keys || pacing || mini?.held == true
            || mapPart != mapWant || playBar?.moving == true || lastMove > now || Backgrounds.isParallaxSpringRunning
            || splitState.glide != nil || splitState.draggingSeam || splitState.join != nil || mainPointerActive
    }

    func report() {
        let t0 = CACurrentMediaTime()
        defer { slow("report", t0) }
        let inMotion = fly != nil || steering != nil || drag != nil
        Tile.lock.lock()
        var drawn = 0
        var maxFrames = 0
        var maxTile: Tile?
        var anyMovingChanged = false
        for t in tiles.values {
            let was = moving(t)
            t.rate = t.frames
            let nowMoving = moving(t)
            if nowMoving != was { anyMovingChanged = true }
            if nowMoving {
                t.overviewMovedRecently = true
                t.overviewQuietTicks = 0
            } else if t.overviewMovedRecently {
                t.overviewQuietTicks += 1
                if t.overviewQuietTicks >= 3 {
                    t.overviewMovedRecently = false
                    if t.lod.res > 0, t.lod.res < 1.0, t === focus || t.id == fullBefore {
                        anyMovingChanged = true
                    }
                }
            }
            if t.frames > maxFrames {
                maxFrames = t.frames
                maxTile = t
            }
        }
        if anyMovingChanged { settled = false }
        drawn = (focus ?? maxTile)?.complete ?? 0
        let put = pacedTicks - pacedRepeats
        let lag = lagN > 0 ? lagSum / Double(lagN) : nil
        let f: [Int]
        let top: String
        let widths: [(Tile, Int)]
        if inMotion {
            f = []
            top = "-"
            widths = []
        } else {
            widths = tiles.values.map { ($0, $0.got) }
            if hooks {
                f = tiles.values.map(\.frames).sorted()
                top =
                    maxTile.map {
                        "window \($0.id) at \($0.frames)/s, asked \($0.lod.fps)"
                            + ($0.lod.fps >= stageHz
                                ? " [stage frames: \($0.complete) new, \($0.idle) idle, \($0.skipped) not sent; longest stretch without a new picture \($0.longest); overwritten \($0.overwritten); screen: \(pacedTicks) frames, \(pacedRepeats) with no new picture; lag after the stage: mean \(lagN > 0 ? String(format: "%.1f", lagSum / Double(lagN)) : "-") ms, max \(String(format: "%.1f", lagMax)) ms]"
                                : "")
                    } ?? "-"
            } else {
                f = []
                top = "-"
            }
        }
        let perf = Perf.on ? tiles.mapValues { $0.takeSecond() } : [:]
        let paced = (pacedTicks, pacedRepeats)
        for t in tiles.values {
            t.frames = 0
            t.complete = 0
            t.idle = 0
            t.skipped = 0
            t.overwritten = 0
            t.longest = 0
        }
        pacedTicks = 0
        pacedRepeats = 0
        lagSum = 0
        lagN = 0
        lagMax = 0
        let mpx = Double(Tile.pixels) / 1e6
        Tile.pixels = 0
        let streamCount = Tile.activeStreams
        Tile.lock.unlock()
        // Runs outside Tile.lock because wake() locks Tile.lock; only wakes for tiles that can actually reconfigure.
        if !inMotion, !outOfSight, !Tile.held, inside == nil, full == nil, splitPair == nil, page == nil,
            Tile.secondsSinceDirectInput(now: t0) >= 3.0
        {
            let overviewCap = (lastBatteryOn ?? false) ? 10 : 15
            if tiles.values.contains(where: {
                !$0.closing && !$0.rests && $0.staged && $0.paused == nil && $0.window != nil
                    && $0 !== hovered && $0 !== mini?.tile && $0.lod.fps > overviewCap
                    && $0.wanted.fps > overviewCap
                    && !(away === $0 && $0.focusLeftInsideAt > 0)
                    && !$0.isRecording && !($0.videoAt > 0 && $0.media == .audio)
            }) {
                settled = false
                wake()
            }
        }
        if Perf.on {
            if link?.isPaused != false { Perf.shared.endMove() }
            perfSecond(perf, shown: paced.0, repeats: paced.1, mpx: mpx, streams: streamCount)
        }
        restDirect()  // Presenter.swift
        watchMini()  // MiniPlayer.swift
        fpsShow(chrome: drawn, canvas: put, delay: lag)  // Meter.swift
        let linkOn = link?.isPaused == false
        if inMotion {
            // no row for a second in motion, but its late frames are what a report of jitter needs
            if worstTick > frameDur * 1.5 {
                log("motion: ticks/s=\(ticks) worst gap=\(String(format: "%.1f", worstTick * 1000))ms")
            }
            Tile.reconfigs = 0
            ticks = 0
            worstTick = 0
        } else {
            // Not while the view moves or a tile is dragged or settles: a new stream mid-motion stretches 3 to
            // 6 frames (row 6 of review code-3). The next report at rest heals it. 2 px tolerance avoids false heals.
            let still = t0 - lastMove > 0.15 && drag == nil
            // Use the active display's capture scale (matching Tile.setLOD and snapMatches) so moving from a 1x
            // screen to a 2x Retina or 4K reach > 1 display heals any stale 1x stream immediately.
            let captureScale = tileCaptureScale
            Tile.captureScale = captureScale
            for (t, got) in widths where still && t.window != nil && got > 0 && t.lod == t.wanted && lids[t.id] == nil {
                let want = max(64, Int(t.size.width * captureScale * t.lod.res))
                guard got + 2 < want, t0 - t.lodAt > 1, t.healed != want else {
                    if got + 2 >= want { t.healed = 0 }
                    continue
                }
                t.healed = want
                Tile.repairs += 1
                log(
                    "blurry: window \(t.id) shows pictures \(got) px wide \(String(format: "%.1f", t0 - t.lodAt)) s after \(want) px was asked: new stream"
                )
                t.setLOD(t.lod, fresh: true)
            }
            if panFrames > 0 {
                log(
                    "pan: \(panEvents) events moved the view over \(panFrames) frames; \(panStarved) of those frames had no new event and still moved"
                )
            }
            panEvents = 0
            panFrames = 0
            panStarved = 0
            // Only a test copy has this row: Debug Mode's sec and sys rows say the same without the main thread.
            let ed = hooks ? energy.sample() : nil
            let nowSec = CACurrentMediaTime()
            let curTicks = ticks
            let curWorst = worstTick
            let curReconfigs = Tile.reconfigs
            Tile.reconfigs = 0
            ticks = 0
            worstTick = 0
            let cpu = hooks ? clock() : 0
            if hooks {
                // top: the tile with the most pictures and the rate its stream asks for, so a stream above its
                // level-of-detail rate shows. link: stopped at rest (tick, idle).
                let line =
                    "tiles=\(f.count) updating=\(f.filter { $0 > 0 }.count) pictures/s med=\(f.isEmpty ? 0 : f[f.count / 2]) max=\(f.last ?? 0) top=\(top) | captured=\(Int(mpx))Mpx/s reconfigs=\(curReconfigs) | ticks/s=\(curTicks) link=\(linkOn ? "running" : "stopped") worst gap=\(String(format: "%.1f", curWorst * 1000))ms | zoom=\(Int(cam.scale * 100))%"
                let cpuStr =
                    ed.map { String(format: "%.1f%%", $0.cpuPct) }
                    ?? "\(Int(Double(cpu - lastCPU) / Double(CLOCKS_PER_SEC) * 100))%"
                let wkupStr = ed.map { String(format: " wkups=%.0f/s", $0.wakeupsPerSec) } ?? ""
                let mem = ed?.memMB ?? footprintMB()
                log(line + " | mem=\(mem)MB cpu=\(cpuStr)\(wkupStr)")
                lastCPU = cpu
            }  // this app only; capture work inside the system is not in it
            if let ed {
                let hot = ed.cpuPct >= 10 || mpx > 5 || ed.wakeupsPerSec >= 30
                if nowSec - energyLogAt >= (hot ? 10 : 30) {
                    energyLogAt = nowSec
                    let mpxInt = Int(mpx)
                    // IOKit battery queries stall the main thread (up to ~65 ms), so read power on logQueue.
                    logQueue.async {
                        let sp = EnergyTracker.readSystemPower()
                        log(EnergyTracker.formatLine(ed, power: sp, streams: streamCount, mpx: mpxInt, linkOn: linkOn))
                    }
                }
            }
            // the numbers go to run.log only. Messages are toasts (Toast.swift); help is the coach line and the
            // shortcut sheet
        }
        endLostPress()  // CanvasView+Input.swift: a drag with no button down
        heldLooks()  // Loader.swift: Stop sharing, a window with no stream
        let offSpaceIdle = !inMotion && window?.isOnActiveSpace == false && !linkOn && maxFrames == 0 && !hooks
        offSpaceReport += 1
        if !offSpaceIdle || offSpaceReport % 5 == 0 {
            checkState()  // AppStates.swift: once a second on-screen, every 5 s idle off-space
            watchStageManager()  // SystemHooks.swift
        }
    }
}
