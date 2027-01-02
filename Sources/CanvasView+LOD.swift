// CanvasView level of detail: which tiles capture how much, and how often.
import AppKit

/// Layer-backed solid-color NSView that renders purely via CALayer.backgroundColor with zero CABackingStore bitmap.
private final class SolidStageView: NSView {
    var fillColor: NSColor {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.backgroundColor = fillColor.cgColor
            layer?.contents = nil
            CATransaction.commit()
        }
    }
    init(color: NSColor) {
        fillColor = color
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func makeBackingLayer() -> CALayer {
        let l = CALayer()
        l.isOpaque = true
        l.contents = nil
        l.backgroundColor = fillColor.cgColor
        l.actions = Chrome.still("backgroundColor", "bounds", "position", "opacity", "hidden", "contents")
        return l
    }
    override func updateLayer() {
        layer?.backgroundColor = fillColor.cgColor
        layer?.contents = nil
    }
}

/// Minimal solid-color borderless stage window (lids & floors) backed by an opaque CALayer with zero bitmap raster
/// store and sRGB color space (no wide-gamut promotion). Overrides `backgroundColor` so callers (`SettingsDispatch`)
/// keep working unchanged.
final class SolidStageWindow: NSWindow {
    private let solidView: SolidStageView
    init(level: NSWindow.Level, color: NSColor) {
        let view = SolidStageView(color: color)
        solidView = view
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        self.level = level
        isOpaque = true
        super.backgroundColor = color
        contentView = view
        ignoresMouseEvents = true
        hasShadow = false
        isReleasedWhenClosed = false
        colorSpace = .sRGB
        displaysWhenScreenProfileChanges = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }
    override var backgroundColor: NSColor! {
        get { solidView.fillColor }
        set {
            let c = newValue ?? .black
            solidView.fillColor = c
            super.backgroundColor = c
        }
    }
}

/// While you look at the canvas a window in a call is never covered. Covered, Meet takes itself for hidden and
/// opens its small floating window on your desktop, and macOS leaves the canvas for that desktop (about 1.03 s
/// after the lid, in two runs). `known`: nothing of Chrome records, or the window that does is found. With the
/// canvas out of sight the lid stays: there that small window is wanted, and nothing jumps.
/// Media state stays fresh for covering offscreen windows while CoreAudio's `soundWatch` reports silence,
/// since `shouldSkipLookMedia` intentionally skips polling until audio/mic starts.
extension CanvasView {
    static func mediaFreshForCover(
        mediaKnown: Bool, mediaAt: Double, lastMove: Double, hasSoundWatch: Bool, mediaOn: Bool
    ) -> Bool {
        guard mediaKnown else { return false }
        if hasSoundWatch && !mediaOn { return true }
        return mediaAt > lastMove
    }
}

func mayCover(_ media: Media, known: Bool) -> Bool { known && media != .recording }

extension LOD {
    /// Tightened resolution steps for live canvas tiles: >= 0.60 hits native 1.0 Retina, >= 0.35 keeps 0.75x,
    /// and >= 0.20 keeps 0.5x so small/medium tiles and zoom-in flights stay crisp without stretching low-res buffers.
    static func crispRes(zoom: CGFloat) -> CGFloat {
        if zoom >= 0.60 { return 1.0 }
        if zoom >= 0.35 { return 0.75 }
        if zoom >= 0.20 { return 0.5 }
        return steps.first { $0 >= zoom } ?? 1.0
    }
    static func pickCrisp(zoom: CGFloat, visible: CGFloat, near: Bool = false) -> LOD {
        let base = pick(zoom: zoom, visible: visible, near: near)
        let res = crispRes(zoom: zoom)
        guard visible > 0 else { return LOD(res: near ? res : 0.125, fps: 1) }
        return LOD(res: max(base.res, res), fps: base.fps)
    }
}

extension CanvasView {
    /// Grace window (seconds) after crossing off a focused tile (`away === focus`) before dropping 120 fps / Metal
    /// direct scanout, stopping Split-divider and tile-edge ping-pong reconfigs.
    static let focusInsideGrace: Double = 1.2

    /// Static reading dwell (seconds) before stepping a focused `inside` tile down:
    /// on battery 120 -> 60 at 2.5 s and 60 -> 30 at 8.0 s (when not in direct Metal scanout);
    /// on AC 120 -> 60 at 10.0 s (while retaining 1.0x Retina pixels and snapping back on frame 0 of input).
    static let batteryReadingDwell: Double = 2.5
    static let batteryDeepReadingDwell: Double = 8.0
    static let acReadingDwell: Double = 10.0

    /// Pure adaptive reading cadence rule for focused `inside` tiles. Leaves live-video, recording, and PageFull
    /// tiles at `maxHz`, keeps active Metal scanout (`directActive`) at >= 60 fps, and wakes to `maxHz` on frame 0.
    static func adaptiveReadingFPS(
        maxHz: Int, onBattery: Bool, staticFor: Double, hasLiveVideo: Bool, isRecording: Bool, isPageFull: Bool,
        directActive: Bool = false
    ) -> Int {
        guard !isRecording, !isPageFull, !hasLiveVideo else { return maxHz }
        if onBattery {
            if !directActive, staticFor >= batteryDeepReadingDwell { return min(maxHz, 30) }
            if staticFor >= batteryReadingDwell { return min(maxHz, 60) }
            return maxHz
        }
        if !directActive, staticFor >= acReadingDwell { return min(maxHz, 60) }
        return maxHz
    }

    /// Battery-conscious offscreen capture rate for source tiles backing visible Live Cutouts.
    static func cutoutOffscreenLOD(onBattery: Bool, maxHz: Int) -> LOD {
        LOD(res: 0.75, fps: min(maxHz, onBattery ? 12 : 24))
    }

    /// True only when an open, visible Split Focus covers non-split tiles behind it.
    /// Never treats the active `PageFull` tile as occluded (even while `PageFull` keeps a hidden `SplitSeamView` attached).
    static func isOccludedByOpenSplit(
        isPageFull: Bool, splitPairActive: Bool, seamVisible: Bool, inSplit: Bool
    ) -> Bool {
        !isPageFull && splitPairActive && seamVisible && !inSplit
    }

    /// Target capture cadence for a visible zoomed-out tile actively playing video in Overview:
    /// full display rate (`maxHz`, e.g. 120 fps) on AC power and smooth 60 fps on battery.
    static func overviewVideoFPS(maxHz: Int, onBattery: Bool) -> Int {
        onBattery ? min(maxHz, 60) : maxHz
    }

    /// Caps quiet Overview tiles after 3 s without direct input (10 fps on battery, 15 fps on AC) while leaving
    /// live-video, recording, and actively used tiles untouched.
    static func overviewIdleFPS(
        baseFps: Int, onBattery: Bool, inputIdle: Double, hasLiveVideo: Bool, isRecording: Bool
    ) -> Int {
        guard !isRecording, !hasLiveVideo, inputIdle >= 3.0 else { return baseFps }
        return min(baseFps, onBattery ? 10 : 15)
    }

    /// Caps non-inside focused tiles on battery (30 fps in quiet Overview, 60 fps when away, in Focus/Split, or
    /// playing live video) while leaving plugged-in and recording tiles uncapped.
    static func batteryPassiveFocusFPS(
        maxHz: Int, rateForZoom: Int, activeTier: Bool, onBattery: Bool, isRecording: Bool
    ) -> Int {
        if onBattery, !isRecording {
            return min(maxHz, rateForZoom, activeTier ? 60 : 30)
        }
        return min(maxHz, rateForZoom)
    }

    func effectiveOnBattery() -> Bool {
        #if HOOKS
            if let override = testOnBatteryOverride { return override }
        #endif
        return onBattery()
    }

    /// Snaps a reading-capped focused `inside` tile straight back to `effectiveMaxHz` in-place on frame 0 of any
    /// scroll, keystroke, or pointer move, and updates the single coalesced check with zero IOKit IPCs.
    func snapFocusReadingRateOnInput(now: Double = CACurrentMediaTime()) {
        guard let t = inside, t === focus, !Tile.held, !t.rests, page?.id != t.id else { return }
        let maxHz = effectiveMaxHz
        if t.batteryReadingCapped, t.lod.res > 0, t.lod.fps > 0, t.lod.fps < maxHz {
            t.batteryReadingCapped = false
            let target = LOD(res: max(t.lod.res, 1.0), fps: maxHz)
            t.wanted = target
            _ = t.setLOD(target, priority: true)
        }
        if maxHz > 60 {
            let dwell = lastBatteryOn == true ? Self.batteryReadingDwell : Self.acReadingDwell
            scheduleBatteryReadingCheck(for: t, now: now, dwell: dwell)
        }
    }

    /// Coalesces one single-shot `asyncAfter` check at `now + dwell + 0.05 s` while focused `inside`.
    /// Never schedules a timer on <= 60 Hz displays, out of sight, or when already at the floor rate.
    func scheduleBatteryReadingCheck(for t: Tile, now: Double = CACurrentMediaTime(), dwell: Double? = nil) {
        guard effectiveMaxHz > 60, !Tile.quitting, !outOfSight, !systemAsleep, inside === t, focus === t,
            page?.id != t.id
        else { return }
        let step = dwell ?? (lastBatteryOn == true ? Self.batteryReadingDwell : Self.acReadingDwell)
        let due = now + step + 0.05
        batteryReadingDue = max(batteryReadingDue, due)
        guard !batteryReadingScheduled else { return }
        armBatteryReadingFire(at: batteryReadingDue)
    }

    private func armBatteryReadingFire(at due: Double) {
        batteryReadingScheduled = true
        let delay = max(0.05, due - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.batteryReadingScheduled = false
            guard !Tile.quitting, !self.outOfSight, !self.systemAsleep,
                let t = self.inside, t === self.focus, self.page?.id != t.id
            else { return }
            let now = CACurrentMediaTime()
            if self.batteryReadingDue > now + 0.05 {
                self.armBatteryReadingFire(at: self.batteryReadingDue)
                return
            }
            self.lastBatteryOn = self.effectiveOnBattery()
            self.settled = false
            self.updateLOD(force: true)
        }
    }

    /// Rate cap for visible non-focused tiles (`t !== focus && t !== inside`): audio-only tabs without detected
    /// video (`media == .audio && videoAt == 0`) cap at 30 fps (`pool = 5`, ~90 MB IOSurface savings vs 120 fps),
    /// while moving or video-playing secondary tiles cap at 60 fps.
    static func secondaryLiveFPS(zoom: CGFloat, maxHz: Int, media: Media, videoAt: Double) -> Int {
        let cap = (media == .audio && videoAt == 0) ? 30 : 60
        return min(maxHz, min(LOD.rate(zoom: zoom), cap))
    }

    /// Preserves an existing stream's resolution across low-rate overview/idle transitions while memory and battery
    /// are healthy so focus-exit or hover sweeps never yo-yo `1.0 -> 0.5 -> 1.0` on tiles emitting ~0 frames/s.
    static func resWithHysteresis(
        bestRes: CGFloat, currentRes: CGFloat, bestFps: Int, part: CGFloat, underPressure: Bool, saver: Bool
    ) -> CGFloat {
        guard !underPressure, !saver, currentRes > bestRes else { return bestRes }
        if part > 0, bestFps <= 5 { return min(currentRes, 1.0) }
        if part == 0, bestFps <= 1 { return max(bestRes, min(currentRes, 0.5)) }
        return bestRes
    }

    /// Pure out-of-sight lidding gate: skips tiles actively recording/screen-sharing so shared browser tabs
    /// keep painting on the hidden display while the user is on another Space.
    static func shouldLidOutOfSight(staged: Bool, hasWindow: Bool, painted: Bool, media: Media) -> Bool {
        staged && hasWindow && painted && media != .recording
    }

    /// Real hardware screen frames (excluding Chukki's `0x7AB` virtual stage displays) for multi-monitor lid guards.
    static func realScreenFrames() -> [NSRect] {
        NSScreen.screens.compactMap { s in
            let id = s.displayID
            guard id != 0, !isChukkiStage(id) else { return nil }
            return s.frame
        }
    }

    /// Invalidates cached non-stage screen geometry on display parameter or stage updates.
    func invalidateRealScreenCache() {
        cachedRealNSFrames = nil
        cachedRealRects = nil
    }

    func cachedRealScreenNSFrames() -> [NSRect] {
        if let hit = cachedRealNSFrames { return hit }
        let fresh = Self.realScreenFrames()
        cachedRealNSFrames = fresh
        return fresh
    }

    func cachedRealScreenRects() -> [CGRect] {
        if let hit = cachedRealRects { return hit }
        let fresh = cachedRealScreenNSFrames().map { flipY($0) }
        cachedRealRects = fresh
        return fresh
    }

    // No stream changes while the view moves: each size or rate change stretches 3 to 6 frames (Instruments: 26
    // to 39 late frames in 15 s with a pass a second mid-motion, 0 without). Only two passes run: one at a
    // flight's start (raises, lowers nothing) and one full pass at rest.
    /// True iff any eligible tile (or floating PiP) still needs a stream rate, sharpness, crop, or filter update.
    func needsStreamWork() -> Bool {
        if let p = pip, !Tile.held, !p.rests, !miniClosed.contains(p.id), mini?.tile === p, p.lod.fps == 0 {
            return true
        }
        return tiles.values.contains { t in
            !Tile.held && !t.rests && (t.want == nil || t.slow || t.lod.res == 0) && t.wanted.fps > 0
                && (t.wanted != t.lod || t.part != t.shown || t.scaleDue || t.filterDue || t.miniCropDue
                    || t.offSpaceSlow)
        }
    }

    /// Effective capture ceiling: never capture faster than the real screen currently showing the canvas.
    var effectiveMaxHz: Int {
        guard let screen = window?.screen else { return stageHz }
        let id = screen.displayID
        guard id == 0 || !isChukkiStage(id) else { return stageHz }
        let hz = screen.maximumFramesPerSecond
        return hz >= 30 ? min(stageHz, hz) : stageHz
    }

    /// Nobody sees the canvas: another Space is shown, the app is hidden, or something covers it.
    var outOfSight: Bool {
        window?.occlusionState.contains(.visible) == false || window?.isOnActiveSpace == false || NSApp.isHidden
    }
    /// A swipe brings it in: you see it, and its Space is not the active one yet.
    var slidingIn: Bool {
        window?.occlusionState.contains(.visible) == true && window?.isOnActiveSpace == false
    }
    /// True when mid-swipe unlidding may run: guards against 10-80 ms post-leave occlusion flickers during
    /// multi-Space swipes past Chukki.
    static func shouldUnlidForSlide(
        slidingIn: Bool, hasLids: Bool, now: Double, leftSpaceAt: Double, cooldown: Double = 0.35
    ) -> Bool {
        slidingIn && hasLids && (leftSpaceAt == 0 || now - leftSpaceAt >= cooldown)
    }
    /// True iff any active live (non-closing, unpaused) window tile still has `lod.res == 0` and needs an initial stream.
    /// Excludes `.shared`, `.concealed`, and closing tiles that permanently sit at `lod.res == 0`.
    static func hasUnstartedLiveTile(_ tiles: some Sequence<Tile>) -> Bool {
        tiles.contains { !$0.closing && $0.paused == nil && $0.window != nil && $0.lod.res == 0 }
    }

    var hasUnstartedLiveTile: Bool { Self.hasUnstartedLiveTile(tiles.values) }

    func updateLOD(force: Bool = false) {
        // The canvas just left your screen: covers and new streams are work for the window server, and the swipe is still
        // on. Here and not at the callers: a page that stopped moving, or another app that came to the front, asked for
        // this pass in the middle of the swipe.
        if !outOfSight {
            awayAt = 0
            awaySuspendAt = 0
            deepSleepGen = -1
            deepSleepDone = false
        } else {
            if awayAt == 0 || slidingIn { awayAt = CACurrentMediaTime() }
            if slidingIn {
                // Brief Space peeks/swipes-past can unlid tiles or trigger fresh full-res Exposé freezes without
                // completing an in-sight updateLOD pass; reset deepSleepDone so returning off-Space schedules cleanup.
                deepSleepGen = -1
                deepSleepDone = false
            }
            // Unlid with alpha 0 while sliding back in so Chrome starts painting during the Space swipe with zero stall.
            if Self.shouldUnlidForSlide(
                slidingIn: slidingIn, hasLids: !lids.isEmpty, now: CACurrentMediaTime(), leftSpaceAt: leftSpaceAt)
            {
                unlidVisibleForSlide()
            }
            let remaining = Tokens.awayWait - (CACurrentMediaTime() - awayAt)
            if remaining > 0 {
                settled = false
                // Schedule a one-shot wakeup on main so OOS suspension still fires after awayWait even when
                // NSView.displayLink and periodic timers are already paused off-Space or on Cmd-H.
                if !slidingIn {
                    let stamp = awayAt
                    if awaySuspendAt != stamp {
                        awaySuspendAt = stamp
                        DispatchQueue.main.asyncAfter(deadline: .now() + remaining + 0.05) { [weak self] in
                            guard let self else { return }
                            if self.awaySuspendAt == stamp { self.awaySuspendAt = 0 }
                            guard self.outOfSight, !self.slidingIn, self.awayAt == stamp else { return }
                            self.updateLOD(force: true)
                        }
                    }
                }
                return
            }
        }
        // Rest = no flight, no steering, no tile in the hand. A dragged tile never sets lastMove, and a
        // drop sets it ahead by its spring (dragEnd, settlePiles).
        let full = (force ? fly == nil && steering == nil : CACurrentMediaTime() - lastMove > 0.15) && drag == nil
        guard force || (full ? !settled : hasUnstartedLiveTile) else { return }
        settled = full
        CATransaction.begin()
        // its strips and the map in one commit, not two: each top-level commit waits while the window
        // server is behind
        defer { CATransaction.commit() }
        // Snap rest tile origins and cam.offset to the device-pixel grid at any rest scale (not just 100%)
        // so Retina tile textures land on exact hardware pixels instead of subpixel resampling.
        if full, fly == nil, steering == nil, resizing == nil {
            let backing = max(window?.backingScaleFactor ?? 2, 1)
            // World-space origin rounding aligns tiles to device pixels only at <= 100% camera scale; when zoomed in
            // on a scaled-down tile (cam.scale > 1), the screen-space anchor snap below aligns it exactly without
            // amplifying a 0.25 pt world nudge by cam.scale.
            if fan == nil, cam.scale <= 1.01 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for t in tiles.values where t.window != nil && !isHiddenCard(t) && t.tilt == 0 {
                    let f = t.layer.frame
                    let sx = (f.minX * backing).rounded() / backing
                    let sy = (f.minY * backing).rounded() / backing
                    let dx = sx - f.minX
                    let dy = sy - f.minY
                    if abs(dx) > 1e-4 || abs(dy) > 1e-4 {
                        t.layer.position = CGPoint(x: t.layer.position.x + dx, y: t.layer.position.y + dy)
                        t.shadow.position = t.layer.position
                    }
                }
                CATransaction.commit()
            }
            let anchor = (focus ?? ordered.first).map { cam.toView($0.layer.frame).origin } ?? cam.offset
            let dx = (anchor.x * backing).rounded() / backing - anchor.x
            let dy = (anchor.y * backing).rounded() / backing - anchor.y
            if abs(dx) > 1e-4 || abs(dy) > 1e-4, window?.occlusionState.contains(.visible) != false,
                window?.isOnActiveSpace != false
            {
                cam.offset = CGPoint(x: cam.offset.x + dx, y: cam.offset.y + dy)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                world.position = cam.offset
                CATransaction.commit()
                settled = true
            }
        }
        // Only relayout every tile strip at true rest; flight start (force && fly != nil) skips full-canvas label
        // passes because apply(flying: true) lays out visible strips on the very next frame without stalling frame 0.
        if full {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for t in tiles.values where t.window != nil { layoutLabel(t) }
            for t in loaders { layoutLabel(t) }
            hasDirtyStrips = false
            layoutRing()
            CATransaction.commit()
        }
        if full, fly == nil, steering == nil, modal == nil, page == nil, let f = self.full, pageGlidePending != f.id,
            tiles[f.id].map({ $0.want == nil && !cam.near(tileView($0)) }) ?? true
        {
            log("focus: the view left window \(f.id)")
            endFull()
        }
        if full, fly == nil, steering == nil {
            layoutMap()
            layoutZones()
            syncPageWatchBadges()
            restorePageCutouts()
            layoutClock()  // the exact zoom readout and ring and edge widths: mid-motion they move in steps
            fadeBars()  // the view moved under a pointer in a tile: does the tile cover the bars now
            // the stacks follow the zoom, their top card's size and the windows beside them
            // (Stacks.swift), at rest only; never unhide or re-deal behind Focus Mode or PageFull.
            if page == nil, self.full == nil, drag == nil, resizing == nil, fan == nil, peeked == nil,
                splitPair == nil, !piles.isEmpty, pilesOff
            {
                layPiles()
            }
            if page == nil, self.full == nil, fan != nil, drag == nil, resizing == nil, inside == nil, nearCard == nil {
                refan()
            }
            showOpeners()
            updateNearShade()  // a neighbour closed, a drop, a stack closed: no move of the view says so
            if modal == nil, let f = focus, f.window != nil,
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Tile.anyInput) > 2.0
            {
                scheduleTileSnap(f, forFocus: fills(f), minAge: 15)
            }
            trimTileSnapBudget()
        }
        // Nobody sees the canvas (another Space, covered, hidden, minimised): suspend streams directly on main
        // instead of waiting on NSView.displayLink (which macOS pauses off-Space), keep crisp 2x heldPictures for
        // visible tiles, cover every staged window so Chrome halts GPU painting, and leave CGVirtualDisplay alive
        // for zero DisplayGate churn on return.
        // Out of sight: drop to 1 fps/60 s anchor, clear focus-grace timers, and hide SteadyLight.
        if outOfSight {
            for t in tiles.values where t.focusLeftInsideAt != 0 {
                t.focusLeftInsideAt = 0
                t.wasFocusInside = false
            }
            let now = CACurrentMediaTime()
            // Snap only flights/steering that were already running before leaving sight (never a brand-new flight).
            if let target = (fly.flatMap { now - $0.t0 > 0.5 ? $0.to : nil })
                ?? (steering.flatMap { now - $0.t0 > 0.5 ? $0.to : nil })
            {
                motion = .rest
                cam = target
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                world.position = cam.offset
                world.setAffineTransform(CGAffineTransform(scaleX: cam.scale, y: cam.scale))
                CATransaction.commit()
            }
            if fly == nil && steering == nil {
                lastTick = 0
                link?.isPaused = true
                Tile.lock.lock()
                Tile.asleep = true
                Tile.lock.unlock()
            }
            endDirect(keep: true)
            light?.layer.isHidden = true
            // Never cover tiles actively screen-sharing/recording (Zoom/Slack/Teams) out of sight so shared tabs
            // keep painting cleanly on the hidden display.
            lid(
                modal != nil
                    ? []
                    : Set(
                        tiles.values.filter {
                            Self.shouldLidOutOfSight(
                                staged: $0.staged, hasWindow: $0.window != nil, painted: painted($0), media: $0.media)
                        }.map(\.id)))
            // Keep one anchor stream alive in place at 1 frame / 60 s (under lids -> 0 frames painted) so macOS
            // never tears down and rebuilds its screen-sharing menu-bar Live Activity across Space switches;
            // always prefer a tile with a live SCStream over a non-streaming tile so activeStreams never hits 0.
            let anchor = CanvasView.pickOffSpaceAnchor(tiles: Array(tiles.values), focus: focus)
            for t in tiles.values {
                t.setPointerActive(false)
                t.miniCrop = nil
                Tile.lock.lock()
                t.watched = false
                Tile.lock.unlock()
                let keepRes = t.lod.res > 0 ? t.lod.res : t.wanted.res
                if keepRes > 0 { t.wanted = LOD(res: keepRes, fps: 1) }
                if t === anchor || t.isRecording {
                    if !t.isRecording && !t.offSpaceSlow {
                        t.offSpaceSlow = true
                        if keepRes > 0 { t.lod = LOD(res: keepRes, fps: 1) }
                        t.applyOffSpaceRate(slow: true)
                    }
                } else {
                    t.offSpaceSlow = false
                    if t.lod.fps > 0 || t.shown != nil || t.hasActiveStream {
                        t.suspendStream(keepRes: keepRes)
                    }
                }
                // Keep 2x heldPicture only for visible/focused tiles so offscreen tiles release ~30 MB IOSurfaces
                // after the stream has stopped.
                if t !== focus, !cam.toView(t.layer.frame).intersects(bounds), t.heldPicture != nil {
                    t.heldPicture = nil
                }
            }
            if let p = pip {
                p.setPointerActive(false)
                if p.lod.fps > 0 || p.shown != nil || p.hasActiveStream {
                    p.suspendStream(keepRes: p.lod.res)
                }
            }
            streamsCheckDue = false
            settled = true
            let hasOversizedFreeze = tiles.values.contains { $0.hasOversizedExposeFreeze() }
            if Self.shouldScheduleDeepSleep(
                modalOpen: modal != nil, deepSleepDone: deepSleepDone, deepSleepGen: deepSleepGen,
                hideGen: hideGen, hasOversizedFreeze: hasOversizedFreeze)
            {
                deepSleepGen = hideGen
                let gen = hideGen
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self, self.hideGen == gen, self.outOfSight else { return }
                    self.performDeepSleep()
                }
            }
            return
        }
        // Restore light and any off-space anchor stream BEFORE modal early-return so returning to a Space while
        // Switcher/modal is open never leaves the anchor stuck at 1 frame / 60 s or dims XDR.
        deepSleepGen = -1
        deepSleepDone = false
        syncSteadyLightForDirectScanout()
        let maxHz = effectiveMaxHz
        Tile.captureScale = tileCaptureScale
        syncDisplayLinkRate()
        // Modal panel on screen (Switcher, Shortcut sheet): drop tiles to 1 fps after 2 s while blur is static.
        if modal != nil && CACurrentMediaTime() - modalAt >= 2 {
            for t in tiles.values {
                t.setPointerActive(false)
                if t.lod.res > 0 { t.wanted = LOD(res: t.lod.res, fps: 1) }
                if t.offSpaceSlow {
                    t.offSpaceSlow = false
                    t.applyOffSpaceRate(slow: false)
                }
                if t.heldPicture != nil { t.heldPicture = nil }
            }
            if full { lid([]) }
            if needsStreamWork() {
                streamsCheckDue = true
                wake()
            }
            return
        }
        if let dt = directTile,
            dt !== focus || dt === mini?.tile || hasVisibleCutout(for: dt.id) || isInWipeCompare(dt.id)
                || fly != nil || steering != nil || drag != nil
        {
            _ = dt.clearDirectFeed()
        }
        if full, fly == nil, steering == nil, hovered != nil, let w = window {
            hover(at: convert(w.mouseLocationOutsideOfEventStream, from: nil))
        }
        // During a flight a tile is judged for the view now and for the view at the landing, and gets the
        // better of the two. Otherwise a jump from the map judged the target for the view at the click,
        // where it was off screen, and it stayed at 1/8 size. At 95% (fly.near) only the landing's view
        // counts: the view then still shows the landing's neighbours at its edges, and each was raised to
        // full size, 3 new streams in the tail (3 of 8 zooms late with that pass, 0 of 9 without).
        let views = window?.isVisible == false ? [] : fly.map { $0.near ? [$0.to] : [cam, $0.to] } ?? [cam]
        let around = bounds.insetBy(dx: -bounds.width, dy: -bounds.height)
        // Battery saver & system RAM/thermal pressure: asked once per pass at rest, never per frame.
        let unplugged = effectiveOnBattery()
        lastBatteryOn = unplugged
        if full, lastSteadyLightBattery != unplugged {
            lastSteadyLightBattery = unplugged
            steadyLight(
                now: window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1, onBattery: unplugged)
        }
        let saver = full && isBatterySaverActive()
        let underPressure = SystemPressure.isActive()
        let now = CACurrentMediaTime()
        let singleFull =
            full && splitPair == nil && modal == nil && fly == nil && steering == nil
            && (page != nil || (immersed && focus.map(focusFilled) == true))
        if full, modal == nil { updateMini() }  // not over an open panel
        var covered = Set<CGWindowID>()
        var resumeTiles: [Tile] = []
        var resumedAnchorID: CGWindowID?
        let focusHasLiveStream =
            focus.map { !$0.rests && ($0.hasActiveStream || ($0.window == nil && $0.lod.fps > 0)) } ?? false
        for t in tiles.values {
            t.isPriority = t === focus || page?.id == t.id
            t.isExposeFullRes = t.isPriority || inSplit(t)
            t.setPointerActive(t === inside || t === hovered)
            t.setSkipVideoLook(page?.id == t.id)
            // Keep staged non-occluded tiles consistently on stageRect capture so FPS/res changes stay in-place
            // (< 2 ms updateConfiguration) instead of tearing down and rebuilding SCStreams on startQueue.
            t.preferWindowCapture = false
            // 1.2 s grace period on `inside` loss while `t === focus && away === t` stops Split-divider / tile-edge
            // crossings from ping-ponging 120 <-> 30/60 fps and tearing down directTile.
            if t === focus {
                if inside === t {
                    t.wasFocusInside = true
                    t.focusLeftInsideAt = 0
                } else if t.wasFocusInside, away === t {
                    if t.focusLeftInsideAt == 0 {
                        t.focusLeftInsideAt = now
                        let leftAt = now
                        DispatchQueue.main.asyncAfter(deadline: .now() + Self.focusInsideGrace + 0.02) {
                            [weak self, weak t] in
                            guard let self, let t, !Tile.quitting, !self.outOfSight, !self.systemAsleep,
                                self.focus === t, self.inside !== t, t.focusLeftInsideAt == leftAt
                            else { return }
                            t.wasFocusInside = false
                            t.focusLeftInsideAt = 0
                            self.settled = false
                            self.wake()
                        }
                    } else if now - t.focusLeftInsideAt >= Self.focusInsideGrace {
                        t.wasFocusInside = false
                        t.focusLeftInsideAt = 0
                    }
                } else {
                    t.wasFocusInside = false
                    t.focusLeftInsideAt = 0
                }
            } else {
                t.wasFocusInside = false
                t.focusLeftInsideAt = 0
            }
            // Hover dwell (130 ms) prevents SCStream reconfig storms during fast overview cursor sweeps;
            // cooldown (300 ms) avoids stepping down and immediately back up on brief cursor jitters.
            if t === inside {
                t.hoverLeaveAt = 0
                t.hoverWarmed = true
            } else if t === hovered {
                t.hoverLeaveAt = 0
                if t.hoverEnterAt == 0 { t.hoverEnterAt = now }
                if now - t.hoverEnterAt >= 0.13 {
                    t.hoverWarmed = true
                } else if !t.hoverWarmed {
                    let entered = t.hoverEnterAt
                    let delay = max(0.01, 0.135 - (now - entered))
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak t] in
                        guard let self, let t, self.hovered === t, t.hoverEnterAt == entered else { return }
                        self.settled = false
                        self.wake()
                    }
                }
            } else {
                t.hoverEnterAt = 0
                if t.hoverWarmed {
                    if t.hoverLeaveAt == 0 {
                        t.hoverLeaveAt = now
                        let left = now
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.305) { [weak self, weak t] in
                            guard let self, let t, self.hovered !== t, self.inside !== t, t.hoverLeaveAt == left
                            else { return }
                            t.hoverWarmed = false
                            t.hoverLeaveAt = 0
                            self.settled = false
                            self.wake()
                        }
                    } else if now - t.hoverLeaveAt >= 0.30 {
                        t.hoverWarmed = false
                        t.hoverLeaveAt = 0
                    }
                }
            }
            var part: CGFloat = 0
            var best = LOD(res: 0.125, fps: 1)
            for c in views {
                let r = c.toView(t.layer.frame)
                let seen = r.intersection(bounds)
                // behind an open split you see none of the others
                let away = Self.isOccludedByOpenSplit(
                    isPageFull: page?.id == t.id,
                    splitPairActive: splitPair != nil,
                    seamVisible: splitSeam.map { !$0.isHidden } ?? false,
                    inSplit: inSplit(t))
                let p = seen.isNull || away ? 0 : seen.width * seen.height / (r.width * r.height)
                // sharp for a pan to it: set at rest, never in a flight
                let l = LOD.pickCrisp(zoom: c.scale * t.zoom, visible: p, near: fly == nil && r.intersects(around))
                best = LOD(res: max(best.res, l.res), fps: max(best.fps, l.fps))
                part = max(part, p)
            }
            if saver, t !== focus { best.fps = max(1, best.fps / 2) }
            // behind an open stack, or a hidden card of a pile (Stacks.swift): 1 picture a second, at
            // the size it has. At rest only: the flight pass above only raises
            let hiddenBehindStack = page?.id != t.id && (isHiddenCard(t) || (fan != nil && !fanned(t.id)))
            if hiddenBehindStack { best.fps = 1 }
            let tileMoving = moving(t)
            let overviewPlayingVideo =
                part >= 0.25 && !saver && !underPressure && t.videoAt > 0 && t.media == .audio && !hiddenBehindStack
            // The tile with the keyboard gets full/live rate while active (inside, away, Focus, Split, PageFull,
            // or zoom >= 0.60); in true Overview at rest (< 0.60x), focused tiles follow LOD.pickCrisp (10 fps at
            // 0.2-0.5x, 5 fps < 0.2x) so small animating pages don't burn 230+ MP/s. Quiet moving secondary tiles
            // boost only at zoom >= 0.50, while audio tiles keep >= 0.30. Visible tiles playing video keep smooth
            // overviewVideoFPS (120 fps AC / 60 fps battery) even when zoomed out.
            let effZoom = cam.scale * t.zoom
            let focusActive =
                page?.id == t.id || inside === t || away === t || fills(t) || inSplit(t) || effZoom >= 0.60
            if t === focus, part > 0, focusActive {
                let keepInsideRate =
                    inside === t
                    || (away === t && t.focusLeftInsideAt > 0 && now - t.focusLeftInsideAt < Self.focusInsideGrace)
                if page?.id == t.id {
                    best.fps = min(maxHz, 60)
                    t.batteryReadingCapped = false
                } else if keepInsideRate {
                    if inside === t {
                        let directStatic = Tile.secondsSinceDirectInput(now: now)
                        let sinceEnter = inAt > 0 ? max(0, now - inAt) : directStatic
                        let staticFor = min(directStatic, sinceEnter)
                        let hasLiveVideo = t.videoAt > 0 && t.media == .audio
                        let directActive = directTile === t
                        let targetFps = Self.adaptiveReadingFPS(
                            maxHz: maxHz, onBattery: unplugged, staticFor: staticFor, hasLiveVideo: hasLiveVideo,
                            isRecording: t.isRecording, isPageFull: false, directActive: directActive)
                        best.fps = targetFps
                        t.batteryReadingCapped = targetFps < maxHz
                        if maxHz > 60, !t.isRecording, !hasLiveVideo, unplugged || !directActive {
                            let nextDwell: Double? =
                                unplugged
                                ? (staticFor < Self.batteryReadingDwell
                                    ? Self.batteryReadingDwell
                                    : (staticFor < Self.batteryDeepReadingDwell ? Self.batteryDeepReadingDwell : nil))
                                : (staticFor < Self.acReadingDwell ? Self.acReadingDwell : nil)
                            if let nextDwell {
                                scheduleBatteryReadingCheck(for: t, now: now - staticFor, dwell: nextDwell)
                            }
                        }
                    } else {
                        best.fps = maxHz
                        t.batteryReadingCapped = false
                    }
                } else {
                    let hasLiveVideo = (t.videoAt > 0 && t.media == .audio) || overviewPlayingVideo
                    best.fps = Self.batteryPassiveFocusFPS(
                        maxHz: maxHz, rateForZoom: LOD.rate(zoom: effZoom),
                        activeTier: away === t || fills(t) || inSplit(t) || hasLiveVideo,
                        onBattery: unplugged, isRecording: t.isRecording)
                    if overviewPlayingVideo {
                        best.fps = max(best.fps, Self.overviewVideoFPS(maxHz: maxHz, onBattery: unplugged))
                    }
                    t.batteryReadingCapped = false
                }
            } else {
                t.batteryReadingCapped = false
                if t === inside, part > 0 {
                    best.fps = maxHz
                } else if overviewPlayingVideo {
                    best.fps = max(best.fps, Self.overviewVideoFPS(maxHz: maxHz, onBattery: unplugged))
                } else if !hiddenBehindStack, part >= 0.5, !saver,
                    (t.media == .audio && effZoom >= 0.30) || (tileMoving && effZoom >= 0.50)
                {
                    best.fps = Self.secondaryLiveFPS(
                        zoom: effZoom, maxHz: maxHz, media: t.media, videoAt: t.videoAt)
                }
            }
            let warmEligible =
                t === inside || t === hovered || (t.hoverWarmed && t.hoverLeaveAt > 0 && now - t.hoverLeaveAt < 0.30)
            if warmEligible, !t.batteryReadingCapped, part > 0, let w = warmth(t) {
                best = LOD(res: max(best.res, w.res), fps: max(best.fps, w.fps))
            }  // hover() asks for this pass; dwell/cooldown prevents reconfig thrashing
            let isMini = t === mini?.tile
            let hasCutout = hasVisibleCutout(for: t.id)
            let inWipe = isInWipeCompare(t.id) || isInQuickPeek(t.id)
            let inFocusGrace =
                away === t && t.focusLeftInsideAt > 0 && now - t.focusLeftInsideAt < Self.focusInsideGrace
            if inside == nil, self.full == nil, splitPair == nil, page == nil, t !== hovered, part > 0, !isMini,
                !hasCutout, !inWipe, !inFocusGrace
            {
                let hasLiveVideo = (t.videoAt > 0 && t.media == .audio) || overviewPlayingVideo
                best.fps = Self.overviewIdleFPS(
                    baseFps: best.fps, onBattery: unplugged,
                    inputIdle: Tile.secondsSinceDirectInput(now: now), hasLiveVideo: hasLiveVideo,
                    isRecording: t.isRecording)
            }
            let protectFromShed = t === hovered || t === inside || isMini || hasCutout || inWipe
            best.fps = SystemPressure.shedFPS(
                best.fps, focused: t === focus && focusActive, hovered: protectFromShed, underPressure: underPressure)
            if inWipe {
                // Full 1.0x Retina sharpness even when Wipe Compare is launched from zoomed-out Overview.
                best = LOD(res: 1.0, fps: max(best.fps, min(maxHz, 30)))
            }
            if hasCutout, part == 0 {
                let cLod = Self.cutoutOffscreenLOD(onBattery: unplugged, maxHz: maxHz)
                best = LOD(res: max(best.res, cLod.res), fps: max(best.fps, cLod.fps))
            }
            if isMini {
                let m = miniLOD(t)
                best = LOD(res: max(best.res, m.res), fps: max(best.fps, m.fps))
                let vp = miniPart(t)
                let isSubRect = vp != CGRect(x: 0, y: 0, width: 1, height: 1)
                t.miniCrop = part == 0 && t.staged && t.region != nil && t.reach == nil && isSubRect ? vp : nil
            } else {
                t.miniCrop = nil
            }
            // Out of the view a tile keeps its size up to 0.25 at 1 picture a second. Dropping it to
            // 0.125 while you were in a window made 5 streams grow again at each zoom out (2 of 9 zooms
            // late, against 0 of 9 without the drop).
            if part == 0 { best.res = max(best.res, min(t.lod.res, 0.25)) }
            if tiles.count <= 8, part > 0 {
                best.res = max(best.res, 0.5)
            }
            let batteryPeripheral =
                part > 0 && inside != nil && unplugged && t !== focus && t !== inside && !inSplit(t) && !isMini
                && !hasCutout && !inWipe && !isPinnedLive(t) && t.media == .quiet && !t.isRecording
            best.res = Self.resWithHysteresis(
                bestRes: best.res, currentRes: t.lod.res, bestFps: best.fps, part: part,
                underPressure: underPressure, saver: saver)
            // Keep native 1.0x pixels in Overview for static focus tiles (0 MP/s) and active/large focus tiles,
            // while small animating overview focus tiles drop to crispRes (0.5x at 0.32x = 2.5x screen pixels).
            // Require 3 quiet report ticks before re-promoting an animating tile that lowered to < 1.0x so 7-8 fps
            // animations near the moving(t) threshold never oscillate 0.5x <-> 1.0x every second, while focusing a
            // previously static unfocused tile promotes immediately.
            if tileMoving {
                t.overviewMovedRecently = true
                t.overviewQuietTicks = 0
            }
            let overviewStill =
                !tileMoving
                && (!(t.overviewMovedRecently && t.lod.res > 0 && t.lod.res < 1.0) || t.overviewQuietTicks >= 3)
            let overviewActive = t === inside || fills(t) || inSplit(t) || page?.id == t.id
            let keepFocusRes =
                t === focus && (overviewActive || overviewStill || (focusActive && effZoom >= 0.75))
            let keepFullRes =
                inWipe || keepFocusRes
                || (!underPressure && t.id == fullBefore && (effZoom >= 0.75 || overviewStill))
            if keepFullRes, part > 0 || inWipe { best.res = 1.0 }
            if batteryPeripheral { best.res = min(best.res, 0.5) }
            best.res = SystemPressure.shedRes(
                best.res, focused: keepFocusRes || inWipe, hovered: protectFromShed, underPressure: underPressure)
            // In edge-to-edge Focus Mode or PageFull (not split), suspend streams on completely hidden background
            // tiles so WindowServer/GPU only composite the one active window. Exempt audio tiles still probing for
            // video onset so a background tab that starts playing video can still open MiniPlayer.
            var probingAudioVideo = false
            if singleFull, part == 0, t.media == .audio, t.isWeb || t.frontAudio, t.videoAt == 0 {
                Tile.lock.lock()
                probingAudioVideo = t.video.quietRounds < 10
                Tile.lock.unlock()
            }
            let keepRec = t.isRecording
            if keepRec {
                let recTarget = Int(Settings.shared.string(.captureVideoFPS)) ?? 60
                best.fps = max(best.fps, min(maxHz, recTarget))
                best.res = 1.0
            }
            if singleFull, focusHasLiveStream, part == 0, t !== focus, !isMini, !hasCutout, !inWipe, !keepRec,
                !probingAudioVideo, !t.rests,
                t.window != nil
            {
                let keepRes = max(t.lod.res, 0.25)
                t.wanted = LOD(res: keepRes, fps: 0)
                if t.lod.fps > 0 || t.shown != nil || t.hasActiveStream {
                    t.suspendStream(keepRes: keepRes)
                }
                let coverFresh = Self.mediaFreshForCover(
                    mediaKnown: mediaKnown, mediaAt: mediaAt, lastMove: lastMove,
                    hasSoundWatch: soundWatch != nil, mediaOn: mediaOn)
                if t.staged, painted(t), mayCover(t.media, known: coverFresh) {
                    covered.insert(t.id)
                }
                continue
            }
            if t.room != nil { best.fps = maxHz }  // a half whose seam moves: at 60 it lagged behind the other one
            if full || t.lod.res == 0 {
                t.wanted = best
            }  // at rest, and a tile with no stream yet
            // 95% of the way (tick sets fly.near): the landing's size and rate, raise only. The stream
            // changes in the slow tail, not at the start's peak speed.
            else if force, part > 0, fly?.near == true {
                t.wanted = LOD(res: max(best.res, t.wanted.res), fps: max(best.fps, t.wanted.fps))
            }
            // Start of a flight: sharper only, at the rate the stream has (a rate change is
            // a stream change too, 3 to 6 stretched frames). Asked now, set at 95% (tick).
            else if force, part > 0, best.res > t.wanted.res {
                t.wanted = LOD(res: best.res, fps: t.wanted.fps)
            }
            // Space-return: restore the anchor stream in place (<2 ms updateConfiguration) without creating a new
            // SCStream. Tiles staying at the exact same 1 fps LOD clear the 60 s throttle directly; tiles changing
            // rate or resolution keep `offSpaceSlow` until `setLOD` succeeds so a deferred call can never leave the
            // live stream stuck at 1 frame / 60 s.
            var wasOffSpaceSlow = false
            if t.offSpaceSlow {
                wasOffSpaceSlow = true
                if t.wanted == t.lod && t.lod.fps == 1 && t.lod.res > 0 {
                    t.offSpaceSlow = false
                    t.applyOffSpaceRate(slow: false)
                } else if t.wanted.fps > 0, t.wanted.res > 0 {
                    resumedAnchorID = t.id
                }
            }
            if full, fly == nil, steering == nil, !Tile.held, !t.rests, part > 0 || isMini || hasCutout || inWipe,
                t.lod.fps == 0 || (wasOffSpaceSlow && (t.wanted != t.lod || t.offSpaceSlow))
                    || (inWipe && t.lod.res < 1.0),
                t.wanted.fps > 0, t.wanted.res > 0
            {
                resumeTiles.append(t)
            }
            if full, part == 0, t !== focus, t !== mini?.tile, !hasCutout, !inWipe, !t.isRecording, !probingAudioVideo,
                t.staged,
                t.window != nil,
                painted(t),
                mayCover(
                    t.media,
                    known: Self.mediaFreshForCover(
                        mediaKnown: mediaKnown, mediaAt: mediaAt, lastMove: lastMove,
                        hasSoundWatch: soundWatch != nil, mediaOn: mediaOn))
            {
                covered.insert(t.id)
            }  // no part of it is in the view; lid() shares one cover per stage place when all tiles there are covered
        }
        // a modal panel's first 2 s: no lids, so the switcher's previews of windows out of view are fresh
        if full {
            if modal != nil {
                for t in tiles.values where t.heldPicture != nil { t.heldPicture = nil }
            }
            lid(modal != nil ? [] : covered)
        } else if !lids.isEmpty {
            let stillCovered = Set(
                lids.keys.filter { id in
                    tiles[id].map { t in !views.contains { $0.toView(t.layer.frame).intersects(bounds) } } ?? false
                })
            if stillCovered.count != lids.count { lid(stillCovered) }
        }
        // Immediately resume suspended streams on Space/Focus return (focus first, then visible tiles) without
        // waiting for CADisplayLink stepStreams, and promote landed focus tiles to 1.0 Retina at once.
        var resumedAny = false
        if full, fly == nil, steering == nil, !Tile.held {
            func resumeStream(_ t: Tile, priority: Bool = false) -> Bool {
                let wasSlow = t.offSpaceSlow
                if wasSlow { t.offSpaceSlow = false }
                if t.setLOD(t.wanted, priority: priority) { return true }
                if wasSlow { t.offSpaceSlow = true }
                return false
            }
            if let f = focus, !f.rests, f.wanted.fps > 0, f.wanted.res > 0,
                f.lod.fps == 0 || (resumedAnchorID == f.id && (f.lod != f.wanted || f.offSpaceSlow))
                    || (f.wanted.res >= 1.0 && f.lod.res < 1.0)
                    || (f === inside && f.lod.fps != f.wanted.fps)
            {
                let needsWake = f.lod.fps == 0 || resumedAnchorID == f.id
                if resumeStream(f, priority: true), needsWake { resumedAny = true }
            }
            for t in resumeTiles
            where t !== focus
                && (t.lod.fps == 0 || t.id == resumedAnchorID
                    || ((isInWipeCompare(t.id) || isInQuickPeek(t.id)) && t.lod.res < 1.0))
            {
                if resumeStream(t) { resumedAny = true }
            }
            for t in tiles.values where !t.rests && t.miniCropDue && t.wanted.fps > 0 && t.wanted.res > 0 {
                t.setLOD(t.wanted)
            }
            if let p = pip, !miniClosed.contains(p.id), mini?.tile === p, p.lod.fps == 0 {
                if p.setLOD(LOD(res: miniLOD(p).res, fps: min(maxHz, 60))) { resumedAny = true }
            }
        }
        let streamWork = needsStreamWork()
        if streamWork { streamsCheckDue = true }
        if streamWork || resumedAny || fly != nil || steering != nil { wake() }
        if full { peekSaver() }  // one that grew, or came out of a stack, has a picture too small for its new size
    }
    /// Unlids only tiles visible in the current viewport (plus `focus` and active MiniPlayer) during a Space swipe IN
    /// so hidden offscreen Focus-Mode background windows stay lidded instead of waking Chrome and re-lidding on land.
    func unlidVisibleForSlide() {
        deepSleepGen = -1
        deepSleepDone = false
        guard !lids.isEmpty else { return }
        let keepCovered = Set(
            lids.keys.filter { id in
                guard let t = tiles[id] else { return false }
                if t === focus || t === mini?.tile || hasVisibleCutout(for: t.id) || isInWipeCompare(t.id) {
                    return false
                }
                return !cam.toView(t.layer.frame).intersects(bounds)
            })
        if keepCovered.count != lids.count { lid(keepCovered) }
    }

    /// True when off-space deep sleep should be armed for the current `hideGen`: runs once per off-space visit,
    /// and re-arms if any tile still holds an oversized full-res Exposé freeze after a brief Space peek.
    static func shouldScheduleDeepSleep(
        modalOpen: Bool, deepSleepDone: Bool, deepSleepGen: Int, hideGen: Int, hasOversizedFreeze: Bool
    ) -> Bool {
        !modalOpen && (!deepSleepDone || hasOversizedFreeze) && deepSleepGen != hideGen
    }

    /// Releases off-space caches, downscales any oversized frozen tile `CGImage`s (> 1280 px) off-main so
    /// full-res focused/Split Exposé freezes never sit pinned at 200+ MB idle, and purges malloc free pages.
    func performDeepSleep(shouldCommit: (() -> Bool)? = nil, completion: (() -> Void)? = nil) {
        deepSleepDone = true
        clearAllTileSnaps()
        Backgrounds.ci.clearCaches()
        let gen = hideGen
        let commitCheck =
            shouldCommit
            ?? { [weak self] in
                guard let self else { return false }
                return self.outOfSight && self.hideGen == gen
            }
        let oversized = tiles.values.filter { $0.hasOversizedExposeFreeze() }
        if oversized.isEmpty {
            DispatchQueue.global(qos: .utility).async {
                malloc_zone_pressure_relief(nil, 0)
            }
            log("energy: off-space deep sleep caches cleared")
            completion?()
            return
        }
        let group = DispatchGroup()
        var downscaledCount = 0
        for t in oversized {
            group.enter()
            let started = t.downscaleOversizedContentsForDeepSleep(
                shouldCommit: commitCheck,
                completion: { group.leave() })
            if started {
                downscaledCount += 1
            } else {
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            if self != nil { CATransaction.flush() }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.1) {
                malloc_zone_pressure_relief(nil, 0)
            }
            log("energy: off-space deep sleep caches cleared (\(downscaledCount) frozen tiles downscaled)")
            completion?()
        }
    }

    /// Picks the single tile to hold an active stream alive in place out of sight so `activeStreams` never drops to 0.
    /// Always prefers tiles with a real live `SCStream` (`hasActiveStream`) over non-streaming `lod.fps > 0` tiles.
    static func pickOffSpaceAnchor(tiles: [Tile], focus: Tile?) -> Tile? {
        let liveStreams = tiles.filter { !$0.rests && $0.hasActiveStream }
        let candidates = !liveStreams.isEmpty ? liveStreams : tiles.filter { !$0.rests && $0.lod.fps > 0 }
        if let f = focus, candidates.contains(where: { $0 === f }) { return f }
        return candidates.min(by: { $0.id < $1.id })
    }
    /// True when a stage lid frame would overlap ANY real hardware display (guards against macOS clamping a
    /// `SolidStageWindow` onto the main screen or a secondary external monitor during a display reconfiguration).
    static func lidOverlapsAnyRealScreen(_ lidFrame: NSRect, realFrames: [NSRect]) -> Bool {
        realFrames.contains { !$0.isEmpty && lidFrame.intersects($0.insetBy(dx: 8, dy: 8)) }
    }
    /// Single-screen convenience wrapper kept for existing callers/tests.
    static func lidOverlapsMain(_ lidFrame: NSRect, mainFrame: NSRect) -> Bool {
        lidOverlapsAnyRealScreen(lidFrame, realFrames: [mainFrame])
    }
    /// Maximum waiting covers kept in `lidPool` at rest: capped at `max(1, places.count)` (falling back to
    /// `max(1, liveWanted)` when no virtual displays exist in offscreen unit tests) so 50+ covered tiles never pin
    /// 1.5 GB of WindowServer backing stores.
    var lidPoolCap: Int { places.isEmpty ? max(1, stageLiveWanted) : max(1, places.count) }

    func recycleLidWindow(_ w: NSWindow) {
        w.alphaValue = 0
        if !lidPool.contains(where: { $0 === w }) {
            lidPool.append(w)
        }
        armLidTrim()
    }

    /// Yes: Chrome paints every stage window at the stage's rate all the time, also outside the view and while
    /// you work elsewhere. A lid is a plain opaque window of this app over one stage place: macOS tells Chrome
    /// it is covered and it stops painting. Shares ONE lid `NSWindow` per stage place whenever every staged tile
    /// assigned to that stage place is in `want`, capping live lid windows to `places.count`.
    func lid(_ want: Set<CGWindowID>) {
        guard !Tile.quitting else { return }
        // Fast-return when nothing is covered and nothing should be covered, skipping NSScreen queries.
        if lids.isEmpty && want.isEmpty { return }
        let prevKeys = Set(lids.keys)
        let real = cachedRealScreenNSFrames()
        let realFrames = real.isEmpty ? [window?.screen?.frame ?? NSScreen.main?.frame ?? .zero] : real
        var evicted = false
        var evictedWindows: [NSWindow] = []
        for (id, w) in lids where CanvasView.lidOverlapsAnyRealScreen(w.frame, realFrames: realFrames) {
            lids[id] = nil
            tiles[id]?.setLidded(false)
            if !evictedWindows.contains(where: { $0 === w }) { evictedWindows.append(w) }
            evicted = true
            log("lids: evicted window \(id) lid after macOS clamped it onto a real screen")
        }
        for w in evictedWindows where !lids.values.contains(where: { $0 === w }) {
            recycleLidWindow(w)
        }
        // A stage place gets a shared cover only when every staged tile assigned to that place is in `want`.
        var effectiveWant = Set<CGWindowID>()
        var tilesBySlot: [Int: [Tile]] = [:]
        if !places.isEmpty {
            let n = places.count
            for u in tiles.values where u.staged && u.window != nil {
                tilesBySlot[u.slot % n, default: []].append(u)
            }
            for (_, group) in tilesBySlot where !group.isEmpty && group.allSatisfy({ want.contains($0.id) }) {
                for u in group { effectiveWant.insert(u.id) }
            }
        }
        guard effectiveWant != Set(lids.keys) || evicted else { return }
        // Off means alpha 0, not orderOut, so mid-motion unlidding never stalls the first frame of a view move.
        var candidatesToPool: [NSWindow] = []
        for (id, w) in lids where !effectiveWant.contains(id) {
            lids[id] = nil
            tiles[id]?.setLidded(false)
            if !candidatesToPool.contains(where: { $0 === w }) { candidatesToPool.append(w) }
        }
        for w in candidatesToPool where !lids.values.contains(where: { $0 === w }) {
            recycleLidWindow(w)
        }
        if !places.isEmpty {
            let top = mainTop()
            let n = places.count
            for slot in 0..<n {
                guard let group = tilesBySlot[slot], !group.isEmpty,
                    group.allSatisfy({ effectiveWant.contains($0.id) })
                else { continue }
                var distinct: [NSWindow] = []
                for u in group {
                    if let w = lids[u.id], !distinct.contains(where: { $0 === w }) { distinct.append(w) }
                }
                guard group.contains(where: { lids[$0.id] == nil }) || distinct.count > 1 else { continue }
                var unionRect: CGRect?
                for u in group {
                    if let r = place(u) { unionRect = unionRect?.union(r) ?? r }
                    if let sr = stageRect(u) { unionRect = unionRect?.union(sr) ?? sr }
                }
                guard let r = unionRect else { continue }
                let target = NSRect(x: r.minX - 2, y: top - r.maxY - 2, width: r.width + 4, height: r.height + 4)
                if CanvasView.lidOverlapsAnyRealScreen(target, realFrames: realFrames) {
                    log("lids: skipped place \(slot), target lid overlaps a real screen")
                    continue
                }
                let shared =
                    distinct.first
                    ?? lidPool.popLast()
                    ?? SolidStageWindow(level: .init(rawValue: 2), color: .black)
                for u in group { u.setLidded(true) }
                let wasHidden = !shared.isVisible || shared.alphaValue < 0.99
                if shared.frame != target { shared.setFrame(target, display: false) }
                if CanvasView.lidOverlapsAnyRealScreen(shared.frame, realFrames: realFrames) {
                    for u in group {
                        lids[u.id] = nil
                        u.setLidded(false)
                    }
                    if !lids.values.contains(where: { $0 === shared }) { recycleLidWindow(shared) }
                    for old in distinct where old !== shared && !lids.values.contains(where: { $0 === old }) {
                        recycleLidWindow(old)
                    }
                    log("lids: skipped place \(slot), macOS clamped lid onto a real screen")
                    continue
                }
                shared.alphaValue = 1
                if wasHidden { shared.orderFront(nil) }
                for u in group { lids[u.id] = shared }
                for old in distinct where old !== shared && !lids.values.contains(where: { $0 === old }) {
                    recycleLidWindow(old)
                }
            }
        }
        armLidTrim()
        if Set(lids.keys) != prevKeys {
            log(
                "lids: \(lids.count) of \(tiles.count) windows covered on the stage\(lids.isEmpty ? "" : ", Chrome may stop painting them")"
            )
        }
    }
    /// A cover at alpha 0 still holds its window's backing store in the window server (about 4 bytes a pixel of
    /// its place). Covers waiting in `lidPool` beyond `lidPoolCap` (`max(1, places.count)`) are closed once the view
    /// has rested 10 s, and remaining pooled covers shrink to 1x1 pt so WindowServer pins zero full-stage surfaces.
    func trimLids() {
        let cap = lidPoolCap
        lidTrim = false
        guard !lidPool.isEmpty else { return }
        guard fly == nil, steering == nil, drag == nil, inside == nil, CACurrentMediaTime() - lastMove > 10 else {
            return armLidTrim()
        }
        // SolidStageWindow uses layerContentsRedrawPolicy = .never and contents = nil (zero backing bitmap),
        // so keeping retained pool frames avoids WindowServer setFrame resize IPC on the next lid cycle.
        while lidPool.count > cap { lidPool.removeLast().close() }
    }
    /// macOS says memory is short (warning or critical): let go of what comes back by itself. That is the
    /// waiting covers (not while the view moves), idle Metal drawables, Core Image's pools, a
    /// closed Settings window, and malloc's free pages.
    func relieve() {
        SystemPressure.noteMemoryPressure()
        log("memory: macOS asks for memory, \(lidPool.count) covers, the caches and a closed Settings window go")
        if fly == nil, steering == nil, drag == nil, inside == nil {
            while let w = lidPool.popLast() { w.close() }
            endDirect()
        }
        Backgrounds.clearCache()
        if gridStep >= 0, let cur = gridPictures[gridStep] {
            gridPictures = [gridStep: cur]
        } else {
            gridPictures = [:]
        }
        SettingsWindow.release()
        let vis = viewWorld
        for t in tiles.values where t.paused == .shared && !t.layer.frame.intersects(vis) {
            compactSharedPicture(t, forceLow: true)
        }
        clearAllTileSnaps()
        if outOfSight {
            for t in tiles.values where t.hasOversizedExposeFreeze() {
                t.downscaleOversizedContentsForDeepSleep(shouldCommit: { [weak self] in self?.outOfSight == true })
            }
        }
        DispatchQueue.global(qos: .utility).async {
            malloc_zone_pressure_relief(nil, 0)
        }
        if fly == nil, steering == nil { updateLOD(force: true) }
    }

    /// The saved pictures for the way into and out of focus: 64 MB, the two of one window on a 16 inch screen. The
    /// oldest go first, never those of the window in focus or `keep`.
    func trimTileSnapBudget(maxBytes: Int = 64 * 1024 * 1024, keep: Tile? = nil) {
        func snapBytes(_ s: TileSnap?) -> Int { s.map { $0.px.w * $0.px.h * 4 } ?? 0 }
        var total = 0
        for t in tiles.values { total += snapBytes(t.canvasSnap) + snapBytes(t.focusSnap) }
        guard total > maxBytes else { return }
        let ordered = tiles.values.sorted {
            let p0 = ($0 === focus || fills($0)) ? 1 : 0
            let p1 = ($1 === focus || fills($1)) ? 1 : 0
            return (p0, $0.used) < (p1, $1.used)
        }
        for t in ordered where total > maxBytes {
            if t === focus || t === keep || fills(t) { continue }
            let freed = snapBytes(t.canvasSnap) + snapBytes(t.focusSnap)
            if freed > 0 {
                t.canvasSnap = nil
                t.focusSnap = nil
                total -= freed
            }
        }
    }
    func armLidTrim() {
        let needsShrink = lidPool.contains { $0.frame.width > 1 || $0.frame.height > 1 }
        guard (lidPool.count > lidPoolCap || needsShrink), !lidTrim else { return }
        lidTrim = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.trimLids() }
    }
    /// The page in t moves: at >= 20 fps capture rates, >= 12 fps means live video/animation (so 24/30 fps
    /// video captured at 60 fps never oscillates back down); at lower rates (5-19 fps), 80% of the requested rate.
    func moving(_ t: Tile) -> Bool {
        t.lod.fps >= 20 ? t.rate >= 12 : t.lod.fps >= 5 && t.rate * 5 >= t.lod.fps * 4
    }
    /// Flights in from 45% had commits of 4.4 to 40.3 ms because the stream went to the landing's size in the
    /// first frame. Now the tile under the pointer gets the landing's size and every picture at rest after a
    /// 130 ms hover dwell (and keeps it for a 300 ms cooldown on leave), so sweeping across overview tiles never
    /// triggers SCStream reconfig storms while a deliberate hover flies with no stream change.
    func warmth(_ t: Tile) -> LOD? {
        guard cam.scale * t.zoom < 0.85, inside == nil || inside === t, modal == nil, t.window != nil, t.lod.res > 0
        else {
            return nil
        }
        if inside !== t {
            let now = CACurrentMediaTime()
            if t.hoverEnterAt > 0, !t.hoverWarmed, now - t.hoverEnterAt < 0.13 { return nil }
            if t.hoverLeaveAt > 0, now - t.hoverLeaveAt >= 0.30 { return nil }
        }
        return LOD(
            res: 1.0,
            fps: inside === t ? effectiveMaxHz : min(30, effectiveMaxHz))
    }
    /// Tiles ride a spring now (a drop, a pile): the full pass waits until it settles, through lastMove, and
    /// the 0.1 s timer runs it then (row 5 of review code-3).
    func settleFor(_ s: Tokens.Spring) {
        lastMove = max(lastMove, CACurrentMediaTime() + Tokens.spring("position", s).duration + Tokens.staggerSpan)
        settled = false
    }

}
