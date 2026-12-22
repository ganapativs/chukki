// CanvasView level of detail: which tiles capture how much, and how often.
import AppKit

/// While you look at the canvas a window in a call is never covered. Covered, Meet takes itself for hidden and
/// opens its small floating window on your desktop, and macOS leaves the canvas for that desktop (about 1.03 s
/// after the lid, in two runs). `known`: nothing of Chrome records, or the window that does is found. With the
/// canvas out of sight the lid stays: there that small window is wanted, and nothing jumps.
func mayCover(_ media: Media, known: Bool) -> Bool { known && media != .recording }

extension CanvasView {
    // No stream changes while the view moves: each size or rate change stretches 3 to 6 frames (Instruments: 26
    // to 39 late frames in 15 s with a pass a second mid-motion, 0 without). Only two passes run: one at a
    // flight's start (raises, lowers nothing) and one full pass at rest.
    /// True iff any eligible tile still needs a stream rate, sharpness, or filter update.
    func needsStreamWork() -> Bool {
        tiles.values.contains { t in
            !Tile.held && t.paused != .shared && (t.want == nil || t.slow || t.lod.res == 0) && t.wanted.fps > 0
                && (t.wanted != t.lod || t.part != t.shown || t.filterDue)
        }
    }

    func updateLOD(force: Bool = false) {
        // Rest = no flight, no steering, no tile in the hand. A dragged tile never sets lastMove, and a
        // drop sets it ahead by its spring (dragEnd, settlePiles).
        let full = (force ? fly == nil && steering == nil : CACurrentMediaTime() - lastMove > 0.15) && drag == nil
        guard force || (full ? !settled : tiles.values.contains { $0.lod.res == 0 }) else { return }
        settled = full
        CATransaction.begin()
        // its strips and the map in one commit, not two: each top-level commit waits while the window
        // server is behind
        defer { CATransaction.commit() }
        // A trackpad pan at 100%, or a pinch held at 100%, rests at a fraction of a point and
        // the 2x picture is resampled. At rest only, never mid-motion.
        if full, fly == nil, steering == nil, cam.scale == 1,
            cam.offset != CGPoint(x: cam.offset.x.rounded(), y: cam.offset.y.rounded())
        {
            cam.offset = CGPoint(x: cam.offset.x.rounded(), y: cam.offset.y.rounded())
            apply()
            settled = true
        }
        if full || (force && fly?.near != true) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for t in tiles.values where t.window != nil { layoutLabel(t) }
            for t in loaders { layoutLabel(t) }
            hasDirtyStrips = false
            layoutRing()
            CATransaction.commit()
        }  // not at 95% of a flight: that pass only raises streams, the labels wait for rest
        if full, fly == nil, steering == nil, modal == nil, let f = self.full,
            tiles[f.id].map({ $0.want == nil && !cam.near(tileView($0)) }) ?? true
        {
            log("focus: the view left window \(f.id)")
            endFull()
        }
        if full, fly == nil, steering == nil {
            layoutMap()
            layoutClock()  // the exact zoom readout and ring and edge widths: mid-motion they move in steps
            // the view moved under a still pointer: what is there now
            if hovered != nil, let w = window { hover(at: convert(w.mouseLocationOutsideOfEventStream, from: nil)) }
            fadeBars()  // the view moved under a pointer in a tile: does the tile cover the bars now
            // the stacks follow the zoom, their top card's size and the windows beside them
            // (Stacks.swift), at rest only
            if drag == nil, resizing == nil, fan == nil, peeked == nil, !piles.isEmpty, pilesOff { layPiles() }
            if fan != nil, drag == nil, resizing == nil, inside == nil, nearCard == nil { refan() }
            showOpeners()
        }
        // Nobody sees the canvas (another Space, covered, minimised) or a modal panel shows
        // (Switcher.swift): 1 picture a second at each tile's size, so it is sharp on return. In one run, 4
        // tiles kept 513 Mpx a second going while the user typed elsewhere. Not in a modal's first 2 s
        // (openModal asks again then): a short visit's drop and return would be 2 stream changes.
        let offSpace = window?.isOnActiveSpace == false
        if window?.occlusionState.contains(.visible) == false || offSpace
            || (modal != nil && CACurrentMediaTime() - modalAt >= 2)
        {
            if offSpace { endDirect(keep: false) }
            for t in tiles.values where t.lod.res > 0 { t.wanted = LOD(res: t.lod.res, fps: 1) }
            // nobody sees the canvas: every window is covered
            if full { lid(modal != nil ? [] : Set(tiles.values.filter { $0.staged && $0.window != nil }.map(\.id))) }
            if modal == nil, deepSleepGen != hideGen {
                deepSleepGen = hideGen
                let gen = hideGen
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self, self.hideGen == gen,
                        self.window?.occlusionState.contains(.visible) == false
                            || self.window?.isOnActiveSpace == false
                    else { return }
                    var changed = false
                    for t in self.tiles.values where !t.offSpaceSlow && t.lod.fps == 1 && t.lod.res > 0 {
                        t.offSpaceSlow = true
                        t.applyOffSpaceRate()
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
        for t in tiles.values where t.offSpaceSlow { t.offSpaceSlow = false }
        // During a flight a tile is judged for the view now and for the view at the landing, and gets the
        // better of the two. Otherwise a jump from the map judged the target for the view at the click,
        // where it was off screen, and it stayed at 1/8 size. At 95% (fly.near) only the landing's view
        // counts: the view then still shows the landing's neighbours at its edges, and each was raised to
        // full size, 3 new streams in the tail (3 of 8 zooms late with that pass, 0 of 9 without).
        let views = window?.isVisible == false ? [] : fly.map { $0.near ? [$0.to] : [cam, $0.to] } ?? [cam]
        let around = bounds.insetBy(dx: -bounds.width, dy: -bounds.height)
        // Battery saver: on battery, every tile but the one with the keyboard at half its rate. The power
        // source is asked once per pass at rest, never per frame.
        let saver = full && Settings.shared.bool(.batterySaver) && onBattery()
        if full, modal == nil { updateMini() }  // not over an open panel
        var covered = Set<CGWindowID>()
        for t in tiles.values {
            var part: CGFloat = 0
            var best = LOD(res: 0.125, fps: 1)
            for c in views {
                let r = c.toView(t.layer.frame)
                let seen = r.intersection(bounds)
                let p = seen.isNull ? 0 : seen.width * seen.height / (r.width * r.height)
                // sharp for a pan to it: set at rest, never in a flight
                let l = LOD.pick(zoom: c.scale * t.zoom, visible: p, near: fly == nil && r.intersects(around))
                best = LOD(res: max(best.res, l.res), fps: max(best.fps, l.fps))
                part = max(part, p)
            }
            if saver, t !== focus { best.fps = max(1, best.fps / 2) }
            // behind an open stack, or a hidden card of a pile (Stacks.swift): 1 picture a second, at
            // the size it has. At rest only: the flight pass above only raises
            if isUnder(t) || fan != nil && !fanned(t.id) { best.fps = 1 }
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
            if t === hovered || t === inside, part > 0, let w = warmth(t) {
                best = LOD(res: max(best.res, w.res), fps: w.fps)
            }  // hover() asks for this pass; the tile the pointer left goes back down in it
            if t === mini?.tile {
                let m = miniLOD(t)
                best = LOD(res: max(best.res, m.res), fps: m.fps)
            }
            // Out of the view a tile keeps its size up to 0.25 at 1 picture a second. Dropping it to
            // 0.125 while you were in a window made 5 streams grow again at each zoom out (2 of 9 zooms
            // late, against 0 of 9 without the drop).
            if part == 0 { best.res = max(best.res, min(t.lod.res, 0.25)) }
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
            if full, part == 0, t !== focus, t !== mini?.tile, t.staged, t.window != nil, !sharesPlace(t),
                mayCover(t.media, known: mediaKnown && mediaAt > lastMove)
            {
                covered.insert(t.id)
            }  // no part of it is in the view
        }
        // a modal panel's first 2 s: no lids, so the switcher's previews of windows out of view are fresh
        if full { lid(modal != nil ? [] : covered) }
        let streamWork = needsStreamWork()
        if streamWork { streamsCheckDue = true }
        if streamWork || fly != nil || steering != nil { wake() }
    }
    /// True when a stage lid frame would overlap the user's main canvas screen (guards against macOS clamping a lid
    /// onto the main display during a display reconfiguration).
    static func lidOverlapsMain(_ lidFrame: NSRect, mainFrame: NSRect) -> Bool {
        !mainFrame.isEmpty && lidFrame.intersects(mainFrame.insetBy(dx: 8, dy: 8))
    }
    /// Yes: Chrome paints every stage window at the stage's rate all the time, also outside the view and while
    /// you work elsewhere. A lid is a plain opaque window of this app over one stage window: macOS tells Chrome
    /// it is covered and it stops painting. `want` is the set of windows to cover now. It is set in the pass at
    /// rest only; any move of the view (apply) and any window that gets the keyboard take the lids off first.
    func lid(_ want: Set<CGWindowID>) {
        guard !Tile.quitting else { return }
        let mainFrame = window?.screen?.frame ?? NSScreen.main?.frame ?? .zero
        var evicted = false
        for (id, w) in lids where CanvasView.lidOverlapsMain(w.frame, mainFrame: mainFrame) {
            w.alphaValue = 0
            lidPool.append(w)
            lids[id] = nil
            tiles[id]?.setLidded(false)
            evicted = true
            log("lids: evicted window \(id) lid after macOS clamped it onto main screen")
        }
        guard want != Set(lids.keys) || evicted else { return }
        // Off means alpha 0, not orderOut. The lids came off in the first frame of a view move, and
        // orderOut cost that frame 13 to 17 ms on the main thread. A window at alpha 0 stays in the window
        // list and covers nothing, so Chrome paints the window under it again.
        for (id, w) in lids where !want.contains(id) {
            w.alphaValue = 0
            lidPool.append(w)
            lids[id] = nil
            tiles[id]?.setLidded(false)
        }
        let top = mainTop()
        for id in want where lids[id] == nil {
            guard let t = tiles[id], let r = place(t) else { continue }
            let target = NSRect(x: r.minX - 2, y: top - r.maxY - 2, width: r.width + 4, height: r.height + 4)
            if CanvasView.lidOverlapsMain(target, mainFrame: mainFrame) {
                log("lids: skipped window \(id), target lid overlaps main screen")
                continue
            }
            let w =
                lidPool.popLast()
                ?? {
                    let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
                    // Over windows, under a page's small window (3)
                    w.level = .init(rawValue: 2)
                    w.isOpaque = true
                    w.backgroundColor = Tokens.placeholder(light: false)
                    w.ignoresMouseEvents = true
                    w.hasShadow = false
                    w.isReleasedWhenClosed = false
                    w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
                    return w
                }()
            t.setLidded(true)  // before the lid shows: the tile keeps its last picture of the page
            w.setFrame(target, display: false)
            if CanvasView.lidOverlapsMain(w.frame, mainFrame: mainFrame) {
                w.alphaValue = 0
                lidPool.append(w)
                t.setLidded(false)
                log("lids: skipped window \(id), macOS clamped lid onto main screen")
                continue
            }
            w.alphaValue = 1
            if !w.isVisible { w.orderFront(nil) }  // once per lid window; from then on only its alpha and frame change
            lids[id] = w
        }
        armLidTrim()
        log(
            "lids: \(lids.count) of \(tiles.count) windows covered on the stage\(lids.isEmpty ? "" : ", Chrome may stop painting them")"
        )
    }
    /// A cover at alpha 0 still holds its window's backing store in the window server (about 4 bytes a pixel of
    /// its place). Covers that wait in the pool beyond 2 are closed once the view has rested 10 s. One
    /// `orderOut` costs a frame, so never while the view moves.
    func trimLids() {
        lidTrim = false
        guard lidPool.count > 2 else { return }
        guard fly == nil, steering == nil, drag == nil, inside == nil, CACurrentMediaTime() - lastMove > 10 else {
            return armLidTrim()
        }
        while lidPool.count > 2 { lidPool.removeLast().close() }
    }
    /// macOS says memory is short (warning or critical): let go of what comes back by itself. That is the
    /// waiting covers (not while the view moves), Core Image's pools, the wallpaper of Glass (read again from
    /// its small file), a closed Settings window, and malloc's free pages.
    func relieve() {
        log("memory: macOS asks for memory, \(lidPool.count) covers, the caches and a closed Settings window go")
        if fly == nil, steering == nil, drag == nil, inside == nil { while let w = lidPool.popLast() { w.close() } }
        Backgrounds.ci.clearCaches()
        Backgrounds.queue.async { Backgrounds.wall = nil }
        SettingsWindow.release()
        let vis = viewWorld
        for t in tiles.values where t.paused == .shared && !t.layer.frame.intersects(vis) {
            compactSharedPicture(t, forceLow: true)
        }
        clearAllTileSnaps()
        malloc_zone_pressure_relief(nil, 0)
    }
    func armLidTrim() {
        guard lidPool.count > 2, !lidTrim else { return }
        lidTrim = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.trimLids() }
    }
    /// The page in t moves: at the stage's rate it still sends 12 or more pictures a second; below it, 80% of
    /// what it is asked for.
    func moving(_ t: Tile) -> Bool {
        t.lod.fps >= stageHz ? t.rate >= 12 : t.lod.fps >= 5 && t.rate * 5 >= t.lod.fps * 4
    }
    /// Flights in from 45% had commits of 4.4 to 40.3 ms because the stream went to the landing's size in the
    /// first frame. Now the tile under the pointer gets the landing's size and every picture at rest, so a
    /// click on its title flies with no stream change. It keeps them while you work in it, so there is no
    /// stream change at the way in or out. ponytail: every tile the pointer crosses under 50% is warmed, at
    /// rest; add a dwell if a sweep over many tiles shows hitches.
    func warmth(_ t: Tile) -> LOD? {
        guard cam.scale < 0.5, inside == nil || inside === t, modal == nil, t.window != nil, t.lod.res > 0 else {
            return nil
        }
        return LOD(
            res: LOD.pick(zoom: tileView(t).scale * t.zoom, visible: 1).res,
            fps: inside === t ? stageHz : min(30, stageHz))
    }
    /// Tiles ride a spring now (a drop, a pile): the full pass waits until it settles, through lastMove, and
    /// the 0.1 s timer runs it then (row 5 of review code-3).
    func settleFor(_ s: Tokens.Spring) {
        lastMove = max(lastMove, CACurrentMediaTime() + Tokens.spring("position", s).duration + Tokens.staggerSpan)
        settled = false
    }

}
