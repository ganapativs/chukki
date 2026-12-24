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
    // No stream changes while the view moves: each size or rate change stretches 3 to 6 frames (Instruments: 26
    // to 39 late frames in 15 s with a pass a second mid-motion, 0 without). Only two passes run: one at a
    // flight's start (raises, lowers nothing) and one full pass at rest.
    /// True iff any eligible tile still needs a stream rate, sharpness, or filter update.
    func needsStreamWork() -> Bool {
        tiles.values.contains { t in
            !Tile.held && !t.rests && (t.want == nil || t.slow || t.lod.res == 0) && t.wanted.fps > 0
                && (t.wanted != t.lod || t.part != t.shown || t.filterDue)
        }
    }

    /// Nobody sees the canvas: another Space is shown, or something covers it.
    var outOfSight: Bool {
        window?.occlusionState.contains(.visible) == false || window?.isOnActiveSpace == false
    }
    /// A swipe brings it in: you see it, and its Space is not the active one yet.
    var slidingIn: Bool {
        window?.occlusionState.contains(.visible) == true && window?.isOnActiveSpace == false
    }
    func updateLOD(force: Bool = false) {
        // The canvas just left your screen: covers and new streams are work for the window server, and the swipe is still
        // on. Here and not at the callers: a page that stopped moving, or another app that came to the front, asked for
        // this pass in the middle of the swipe.
        if !outOfSight {
            awayAt = 0
        } else {
            if awayAt == 0 || slidingIn { awayAt = CACurrentMediaTime() }
            if CACurrentMediaTime() - awayAt < Tokens.awayWait {
                settled = false  // its timer asks again
                return
            }
        }
        // Rest = no flight, no steering, no tile in the hand. A dragged tile never sets lastMove, and a
        // drop sets it ahead by its spring (dragEnd, settlePiles).
        let full = (force ? fly == nil && steering == nil : CACurrentMediaTime() - lastMove > 0.15) && drag == nil
        guard force || (full ? !settled : tiles.values.contains { $0.lod.res == 0 }) else { return }
        settled = full
        CATransaction.begin()
        // its strips and the map in one commit, not two: each top-level commit waits while the window
        // server is behind
        defer { CATransaction.commit() }
        // Snap rest tile origins and cam.offset to the device-pixel grid at any rest scale (not just 100%)
        // so Retina tile textures land on exact hardware pixels instead of subpixel resampling.
        if full, fly == nil, steering == nil, resizing == nil {
            let backing = max(window?.backingScaleFactor ?? 2, 1)
            if fan == nil {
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
        if full, fly == nil, steering == nil, modal == nil, let f = self.full,
            tiles[f.id].map({ $0.want == nil && !cam.near(tileView($0)) }) ?? true
        {
            log("focus: the view left window \(f.id)")
            endFull()
        }
        if full, fly == nil, steering == nil {
            layoutMap()
            layoutClock()  // the exact zoom readout and ring and edge widths: mid-motion they move in steps
            fadeBars()  // the view moved under a pointer in a tile: does the tile cover the bars now
            // the stacks follow the zoom, their top card's size and the windows beside them
            // (Stacks.swift), at rest only
            if drag == nil, resizing == nil, fan == nil, peeked == nil, splitPair == nil, !piles.isEmpty, pilesOff {
                layPiles()
            }
            if fan != nil, drag == nil, resizing == nil, inside == nil, nearCard == nil { refan() }
            showOpeners()
            updateNearShade()  // a neighbour closed, a drop, a stack closed: no move of the view says so
            if modal == nil, let f = focus, f.window != nil,
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Tile.anyInput) > 2.0
            {
                scheduleTileSnap(f, forFocus: fills(f), minAge: 15)
            }
            trimTileSnapBudget()
        }
        // Nobody sees the canvas (another Space, covered, minimised) or a modal panel shows
        // (Switcher.swift): 1 picture a second at each tile's size, so it is sharp on return. In one run, 4
        // tiles kept 513 Mpx a second going while the user typed elsewhere. Not in a modal's first 2 s
        // (openModal asks again then): a short visit's drop and return would be 2 stream changes.
        let offSpace = window?.isOnActiveSpace == false
        if outOfSight
            || (modal != nil && CACurrentMediaTime() - modalAt >= 2)
        {
            if outOfSight {
                endDirect(keep: !offSpace)
                Backgrounds.markActiveWorldVolatile()
            }
            for t in tiles.values {
                t.setPointerActive(false)
                if t.lod.res > 0 { t.wanted = LOD(res: t.lod.res, fps: 1) }
            }
            // nobody sees the canvas: every window is covered
            if full {
                lid(
                    modal != nil
                        ? [] : Set(tiles.values.filter { $0.staged && $0.window != nil && painted($0) }.map(\.id)))
            }
            if modal == nil, deepSleepGen != hideGen {
                deepSleepGen = hideGen
                let gen = hideGen
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self, self.hideGen == gen,
                        self.window?.occlusionState.contains(.visible) == false
                            || self.window?.isOnActiveSpace == false
                    else { return }
                    self.clearAllTileSnaps()
                    Backgrounds.ci.clearCaches()
                    malloc_zone_pressure_relief(nil, 0)
                    var changed = false
                    for t in self.tiles.values where !t.offSpaceSlow && t.lod.fps == 1 && t.lod.res > 0 {
                        t.offSpaceSlow = true
                        t.applyOffSpaceRate(slow: true)
                        changed = true
                    }
                    if changed { log("energy: off-space deep sleep 0.2 fps") }
                }
            }
            if needsStreamWork() {
                streamsCheckDue = true
                wake()
            }
            return
        }
        deepSleepGen = -1
        if let dt = directTile, dt !== focus || dt === mini?.tile || fly != nil || steering != nil || drag != nil {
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
        let saver = full && Settings.shared.bool(.batterySaver) && onBattery()
        let underPressure = SystemPressure.isActive()
        let now = CACurrentMediaTime()
        if full, modal == nil { updateMini() }  // not over an open panel
        var covered = Set<CGWindowID>()
        for t in tiles.values {
            t.setPointerActive(t === inside || t === hovered)
            t.setSkipVideoLook(page?.id == t.id)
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
                let away = splitSeam != nil && !inSplit(t)
                let p = seen.isNull || away ? 0 : seen.width * seen.height / (r.width * r.height)
                // sharp for a pan to it: set at rest, never in a flight
                let l = LOD.pickCrisp(zoom: c.scale * t.zoom, visible: p, near: fly == nil && r.intersects(around))
                best = LOD(res: max(best.res, l.res), fps: max(best.fps, l.fps))
                part = max(part, p)
            }
            if saver, t !== focus { best.fps = max(1, best.fps / 2) }
            // behind an open stack, or a hidden card of a pile (Stacks.swift): 1 picture a second, at
            // the size it has. At rest only: the flight pass above only raises
            if isHiddenCard(t) || fan != nil && !fanned(t.id) { best.fps = 1 }
            // The tile with the keyboard, and a big tile whose page moves or plays sound, get every
            // picture whenever they show (a step from 20 to 120 is a new stream); a still page sends
            // about 0 at any rate. Else the normal rate. ponytail: which tile is not proven; a stream
            // of a part of the stage may get a picture for a change anywhere on it. run.log's `top=`
            // names the tile and its rate.
            if t === focus, part > 0 {
                best.fps = inside === t ? stageHz : LOD.rate(zoom: cam.scale * t.zoom)
                // The window your pointer is in gets every picture the stage makes, at any zoom;
                // otherwise the rate follows its size on your screen (LOD.rate).
            } else if part >= 0.5, cam.scale * t.zoom >= 0.3, !saver, moving(t) || t.media == .audio {
                best.fps = LOD.rate(zoom: cam.scale * t.zoom)
            }
            let warmEligible =
                t === inside || t === hovered || (t.hoverWarmed && t.hoverLeaveAt > 0 && now - t.hoverLeaveAt < 0.30)
            if warmEligible, part > 0, let w = warmth(t) {
                best = LOD(res: max(best.res, w.res), fps: w.fps)
            }  // hover() asks for this pass; dwell/cooldown prevents reconfig thrashing
            let isMini = t === mini?.tile
            let protectFromShed = t === hovered || t === inside || isMini
            best.fps = SystemPressure.shedFPS(
                best.fps, focused: t === focus, hovered: protectFromShed, underPressure: underPressure)
            if isMini {
                let m = miniLOD(t)
                best = LOD(res: max(best.res, m.res), fps: m.fps)
            }
            // Out of the view a tile keeps its size up to 0.25 at 1 picture a second. Dropping it to
            // 0.125 while you were in a window made 5 streams grow again at each zoom out (2 of 9 zooms
            // late, against 0 of 9 without the drop).
            if part == 0 { best.res = max(best.res, min(t.lod.res, 0.25)) }
            if tiles.count <= 8, part > 0 {
                best.res = max(best.res, 0.5)
            }
            best.res = SystemPressure.shedRes(
                best.res, focused: t === focus, hovered: protectFromShed, underPressure: underPressure)
            // The window a tap or a key takes you back to keeps every pixel in the overview: a flight changes no
            // stream, so at 0.5 or 0.75 it was a blur until after the landing. Nor does its stream change twice a trip.
            if t === focus || (!underPressure && t.id == fullBefore), part > 0 { best.res = 1.0 }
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
            // Space-return: only restore 0.2 -> 1 fps in place for tiles staying at 1 fps; tiles ramping up
            // get a single setLOD(t.wanted) call instead of two back-to-back updateConfiguration IPCs.
            if t.offSpaceSlow {
                t.offSpaceSlow = false
                if t.wanted.fps == 1 && t.lod.fps == 1 && t.lod.res > 0 {
                    t.applyOffSpaceRate(slow: false)
                }
            }
            if full, part == 0, t !== focus, t !== mini?.tile, t.staged, t.window != nil, painted(t),
                mayCover(t.media, known: mediaKnown && mediaAt > lastMove)
            {
                covered.insert(t.id)
            }  // no part of it is in the view; lid() shares one cover per stage place when all tiles there are covered
        }
        // a modal panel's first 2 s: no lids, so the switcher's previews of windows out of view are fresh
        if full { lid(modal != nil ? [] : covered) }
        // At landing/rest (`fly == nil && steering == nil`), promote focused landed tiles to full 1.0 Retina
        // immediately without waiting 0.15 s for `lastMove`.
        if full, !Tile.held, let f = focus, !f.rests, f.wanted.fps > 0,
            f.wanted.res >= 1.0 && f.lod.res < 1.0
        {
            f.setLOD(f.wanted)
        }
        let streamWork = needsStreamWork()
        if streamWork { streamsCheckDue = true }
        if streamWork || fly != nil || steering != nil { wake() }
        if full { peekSaver() }  // one that grew, or came out of a stack, has a picture too small for its new size
    }
    /// True when a stage lid frame would overlap the user's main canvas screen (guards against macOS clamping a lid
    /// onto the main display during a display reconfiguration).
    static func lidOverlapsMain(_ lidFrame: NSRect, mainFrame: NSRect) -> Bool {
        !mainFrame.isEmpty && lidFrame.intersects(mainFrame.insetBy(dx: 8, dy: 8))
    }
    /// Maximum waiting covers kept in `lidPool` at rest: capped at `max(1, places.count)` (falling back to
    /// `max(1, liveWanted)` when no virtual displays exist in offscreen unit tests) so 50+ covered tiles never pin
    /// 1.5 GB of WindowServer backing stores.
    var lidPoolCap: Int { places.isEmpty ? max(1, liveWanted) : max(1, places.count) }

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
        let prevKeys = Set(lids.keys)
        let mainFrame = window?.screen?.frame ?? NSScreen.main?.frame ?? .zero
        var evicted = false
        var evictedWindows: [NSWindow] = []
        for (id, w) in lids where CanvasView.lidOverlapsMain(w.frame, mainFrame: mainFrame) {
            lids[id] = nil
            tiles[id]?.setLidded(false)
            if !evictedWindows.contains(where: { $0 === w }) { evictedWindows.append(w) }
            evicted = true
            log("lids: evicted window \(id) lid after macOS clamped it onto main screen")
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
                }
                guard let r = unionRect else { continue }
                let target = NSRect(x: r.minX - 2, y: top - r.maxY - 2, width: r.width + 4, height: r.height + 4)
                if CanvasView.lidOverlapsMain(target, mainFrame: mainFrame) {
                    log("lids: skipped place \(slot), target lid overlaps main screen")
                    continue
                }
                let shared =
                    distinct.first
                    ?? lidPool.popLast()
                    ?? SolidStageWindow(level: .init(rawValue: 2), color: Tokens.placeholder(light: false))
                for u in group { u.setLidded(true) }
                shared.setFrame(target, display: false)
                if CanvasView.lidOverlapsMain(shared.frame, mainFrame: mainFrame) {
                    for u in group {
                        lids[u.id] = nil
                        u.setLidded(false)
                    }
                    if !lids.values.contains(where: { $0 === shared }) { recycleLidWindow(shared) }
                    for old in distinct where old !== shared && !lids.values.contains(where: { $0 === old }) {
                        recycleLidWindow(old)
                    }
                    log("lids: skipped place \(slot), macOS clamped lid onto main screen")
                    continue
                }
                shared.alphaValue = 1
                if !shared.isVisible { shared.orderFront(nil) }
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
        while lidPool.count > cap { lidPool.removeLast().close() }
        for w in lidPool where w.frame.width > 1 || w.frame.height > 1 {
            w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: 1, height: 1)), display: false)
        }
    }
    /// macOS says memory is short (warning or critical): let go of what comes back by itself. That is the
    /// waiting covers (not while the view moves), idle Metal drawables, Core Image's pools, the wallpaper of
    /// Glass (read again from its small file), a closed Settings window, and malloc's free pages.
    func relieve() {
        SystemPressure.noteMemoryPressure()
        log("memory: macOS asks for memory, \(lidPool.count) covers, the caches and a closed Settings window go")
        if fly == nil, steering == nil, drag == nil, inside == nil {
            while let w = lidPool.popLast() { w.close() }
            endDirect()
        }
        Backgrounds.markActiveWorldVolatile()
        Backgrounds.clearCache()
        Backgrounds.queue.async { Backgrounds.wall = nil }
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
        malloc_zone_pressure_relief(nil, 0)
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
    /// The page in t moves: at the stage's rate it still sends 12 or more pictures a second; below it, 80% of
    /// what it is asked for.
    func moving(_ t: Tile) -> Bool {
        t.lod.fps >= stageHz ? t.rate >= 12 : t.lod.fps >= 5 && t.rate * 5 >= t.lod.fps * 4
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
            fps: inside === t ? stageHz : min(30, stageHz))
    }
    /// Tiles ride a spring now (a drop, a pile): the full pass waits until it settles, through lastMove, and
    /// the 0.1 s timer runs it then (row 5 of review code-3).
    func settleFor(_ s: Tokens.Spring) {
        lastMove = max(lastMove, CACurrentMediaTime() + Tokens.spring("position", s).duration + Tokens.staggerSpan)
        settled = false
    }

}
