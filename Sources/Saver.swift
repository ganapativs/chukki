// Saver: the windows that wait behind another one at their place on the hidden display (more windows than Live
// windows in Settings). Their title stays, a leaf stands beside it, and each gets a new picture every 30 s. Chrome
// paints no window that is fully covered, so for a picture the window steps out 24 points past its neighbour's edge
// for a second. The window in front stays in front, where it is, and its own picture leaves the others out.
import AppKit
import ScreenCaptureKit

var saverEvery: Double { Double(Settings.shared.string(.saverEvery)) ?? 30 }

/// How sharp a waiting window's picture is, as a part of its full 2x size. When `compact` is true (live `.shared`
/// memory compaction and background saver snapshots), ANY waiting tile (`waiting >= 1`) immediately targets a bounded
/// view-sized resolution `min(0.5, max(wanted, 0.25))` (and tightens further past 24 tiles) so retained 28.6 MB
/// IOSurfaces are released back to WindowServer right away.
func saverRes(waiting: Int, wanted: CGFloat, compact: Bool = false) -> CGFloat {
    if compact {
        let viewBounded = min(0.5, max(wanted, 0.25))
        guard waiting > 24 else { return viewBounded }
        let budget = CGFloat(max(0.08, min(0.5, (64.0 / (Double(waiting) * 28.6)).squareRoot())))
        return min(viewBounded, budget)
    }
    if waiting <= 8 { return 1 }
    if waiting <= 24 { return max(wanted, 0.25) }
    let budget = CGFloat(max(0.08, min(0.5, (64.0 / (Double(waiting) * 28.6)).squareRoot())))
    return budget
}

/// A blurry waiting window steps out once even off screen so a quick jump finds it sharp; periodic refreshes stay
/// visible-only.
func mayPeek(soft: Bool, visible: Bool, waited: Double, every: Double) -> Bool {
    (soft || visible) && waited >= (soft ? 1 : every)
}

/// Where the window goes for its picture: its right edge `out` points past the place's. nil: no room on the hidden
/// display.
func peekSpot(_ size: CGSize, place: CGRect, stage: CGRect, out: CGFloat = 24) -> CGPoint? {
    let r = CGRect(
        x: place.maxX + out - size.width, y: place.minY, width: size.width, height: min(size.height, place.height))
    return stage.contains(r) ? r.origin : nil
}

private var compactingTiles = Set<CGWindowID>()  // main thread: deduplicates concurrent .shared compactions

extension CanvasView {
    /// Its real window has a new size or place. Chrome needs a moment on top to paint the new part and stops when the
    /// window is covered: a picture taken then stayed for half a minute with a white strip at its right. So no lid for
    /// `paintWait`, and a new picture soon if another window came over it (halfPainted).
    func newShape(_ t: Tile) {
        t.shapedAt = CACurrentMediaTime()
        t.reshaped = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.paintWait + 0.1) { [weak self] in
            guard let self, self.painted(t) else { return }  // a drag of its side: only the last size counts
            self.settled = false
            self.wake()
        }
    }
    func painted(_ t: Tile) -> Bool { CACurrentMediaTime() - t.shapedAt >= Tokens.paintWait }
    /// The leaf in the strip: on while the window saves power.
    func setSaver(_ t: Tile, _ on: Bool) {
        let wasOn = t.stateMark.contents != nil && t.media == .quiet && !isPinnedLive(t)
        guard wasOn != on else { return }
        if on {
            t.peekAt = CACurrentMediaTime()
            t.halfPainted = t.peekAt - t.shapedAt < Tokens.paintWait
            t.reshaped = false
            let c = t.layer.contents
            let w = (c as? IOSurface)?.width ?? asCGImage(c)?.width ?? 0
            t.peekPx = CGFloat(w) * t.layer.contentsRect.width
            compactSharedPicture(t)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateStateMark(t, animate: on)
        layoutLabel(t)
        CATransaction.commit()
    }
    /// How many pixels a waiting window's picture has, as a part of its full stage size. From the size it has now: one
    /// that grew kept the word "sharp" from its old size, and was a blur for half a minute.
    func sharpness(_ t: Tile) -> CGFloat { t.peekPx / (tileCaptureScale * max(t.size.width, 1)) }
    /// True only when a `.shared` tile carries cover artwork metadata (`song.cover != nil`) whose cached album art
    /// is missing or belongs to a different track; coverless audio tabs skip the full-scale `captureImage` path.
    static func sharedPeekNeedsArt(hasCover: Bool, hasArt: Bool, artOf: String?, songTitle: String?) -> Bool {
        hasCover && (!hasArt || artOf != songTitle)
    }
    /// How many it should have. In your view: what your screen shows of it, so it is never a blur. The cards under a
    /// stack's top one lie on one spot and show an edge: they get less, 30 full ones would be 0.9 GB.
    func waitRes(_ t: Tile, seen: Bool, waiting: Int) -> CGFloat {
        guard seen else { return min(saverRes(waiting: max(waiting, 1), wanted: t.wanted.res, compact: true), 0.25) }
        return max(waiting <= 6 ? 0.75 : 0.5, isHiddenCard(t) ? 0 : t.wanted.res)
    }
    /// The waiting window that needs a new picture most. quick: you see it, and it has another shape than its picture, or
    /// fewer pixels than your screen shows.
    func nextPeek(_ now: Double) -> (tile: Tile, res: CGFloat, quick: Bool)? {
        let all = tiles.values.filter { $0.paused == .shared }
        // an open split, an open stack or a window in focus hides the others
        func seen(_ t: Tile) -> Bool {
            !t.layer.isHidden && (fan == nil || fanned(t.id)) && cam.toView(t.layer.frame).intersects(bounds)
        }
        func res(_ t: Tile) -> CGFloat { waitRes(t, seen: seen(t), waiting: all.count) }
        func soft(_ t: Tile) -> Bool { t.halfPainted || t.reshaped || sharpness(t) < res(t) * 0.95 }
        func quick(_ t: Tile) -> Bool {
            seen(t) && soft(t) && (t.reshaped || sharpness(t) < min(1, cam.scale * t.zoom) * 0.95)
        }
        func rank(_ t: Tile) -> (Int, Int, Int, Double) {
            (quick(t) ? 0 : 1, soft(t) ? 0 : 1, seen(t) && !isHiddenCard(t) ? 0 : 1, t.peekAt)
        }
        return all.filter {
            $0.staged && !$0.closing && (soft($0) || !isHiddenCard($0))
                && mayPeek(soft: soft($0), visible: seen($0), waited: now - $0.peekAt, every: saverEvery)
        }.min { rank($0) < rank($1) }.map { ($0, res($0), quick($0)) }
    }
    /// Nothing moves under your hand, and you are in no window.
    private var atRest: Bool {
        inside == nil && fly == nil && steering == nil && drag == nil && resizing == nil
            && CACurrentMediaTime() - lastMove > 0.15
    }
    /// Every 2 s and when the view comes to rest: a window whose picture is too small for the view, else the one that
    /// waited longest, if you can see it. One at a time, and never while video plays, right after a gesture, or under
    /// system pressure, because SCScreenshotManager stalls WindowServer for 80-170 ms. One you see as a blur does not
    /// wait for a gesture long gone, nor for a page that never stops moving.
    func peekSaver() {
        let now = CACurrentMediaTime()
        let videoPlaying = tiles.values.contains {
            $0.lod.fps >= 30 && moving($0) && cam.toView($0.layer.frame).intersects(bounds)
        }
        guard peeking == nil, atRest, !outOfSight, !systemAsleep, !sessionInactive, !lidAway,
            !isLockedOrSaver, !screenLocked(), !Tile.quitting, modal == nil, !Tile.held,
            page == nil, directTile == nil, mini == nil, !SystemPressure.isActive(),
            !videoPlaying,
            DisplayGate.isQuiet(at: now), now - Tile.lastSpaceChangeAt >= 1.0, now - fingersAt >= 2.0,
            !popups.contains(where: { $0.layer == 101 }), NSEvent.pressedMouseButtons == 0,
            let (t, k, quick) = nextPeek(now),
            quick || (now - lastMove > 3 && !(Settings.shared.bool(.batterySaver) && onBattery()))
        else { return }
        // set before it is taken: one that fails, or has no room to step out, is tried again after 30 s, not at each look
        let pxScale = tileCaptureScale
        t.peekAt = now
        t.peekPx = k * pxScale * t.size.width
        t.reshaped = false
        t.halfPainted = !painted(t)  // a page that is slow with its new size: once more when it had its time
        guard let ax = t.ax, let w = t.window, let r = place(t), let s = stageRect(t),
            let p = peekSpot(t.size, place: r, stage: s)
        else { return }
        // Capture full stage resolution only when an artwork-bearing song is missing or stale cover art.
        let needsArt = Self.sharedPeekNeedsArt(
            hasCover: t.song?.cover != nil, hasArt: t.art != nil, artOf: t.artOf, songTitle: t.song?.title)
        let captureK: CGFloat = needsArt ? 1.0 : k
        peeking = t.id
        axQueue.async { axSet(ax, at: p) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self else { return }
            if self.peeking == t.id, t.peekAt == now { self.peekEnd(t, ax) }
        }  // the capture never answered
        // Chrome paints it again some 0.1 to 0.5 s after it shows
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            guard self.peeking == t.id, t.peekAt == now else { return }
            guard self.tiles[t.id] === t, t.paused == .shared else { return self.peekEnd(t, ax) }
            // you moved on or a Space/display/sleep/lock transition started meanwhile: no SCScreenshotManager collision
            let capNow = CACurrentMediaTime()
            guard self.atRest, !self.outOfSight, !self.systemAsleep, !self.sessionInactive, !self.lidAway,
                !self.isLockedOrSaver, !screenLocked(), !Tile.quitting, !Tile.held,
                DisplayGate.isQuiet(at: capNow),
                capNow - Tile.lastSpaceChangeAt >= 1.0, capNow - fingersAt >= 2.0
            else {
                t.reshaped = true
                return self.peekEnd(t, ax)
            }
            let cfg = SCStreamConfiguration()
            cfg.width = max(64, Int((t.size.width * pxScale * captureK).rounded()))
            cfg.height = max(64, Int((t.size.height * pxScale * captureK).rounded()))
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = true
            cfg.backgroundColor = CGColor.clear
            if #available(macOS 14.2, *) {
                cfg.includeChildWindows = false
                // Keep `shouldBeOpaque` false so rounded Chrome window corners stay transparent instead of white.
            }
            if needsArt {
                SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg
                ) { [weak self] img, _ in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if self.peeking == t.id, t.peekAt == now { self.peekEnd(t, ax) }
                        guard let img, self.tiles[t.id] === t, t.paused == .shared else { return }
                        self.takeCover(t, img, fromStageRegion: t.part != nil)
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        self.show(t, img)
                        CATransaction.commit()
                        if t.sneak != nil || t.says != nil { self.finishWaking(t, animated: true) }
                        if captureK > k { self.compactSharedPicture(t) }
                        if hooks { log("saver: window \(t.id) has a new picture, \(img.width)x\(img.height)") }
                    }
                }
            } else {
                // Capture directly into a display-native BGRA IOSurface so CoreAnimation displays it without
                // converting to a CGImage via vImage on the main thread.
                cfg.pixelFormat = kCVPixelFormatType_32BGRA
                SCScreenshotManager.captureSampleBuffer(
                    contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg
                ) { [weak self] sb, _ in
                    let surf: IOSurface? =
                        sb
                        .flatMap { CMSampleBufferGetImageBuffer($0) }
                        .flatMap { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }
                        .map { unsafeBitCast($0, to: IOSurface.self) }
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if self.peeking == t.id, t.peekAt == now { self.peekEnd(t, ax) }
                        guard let surf, self.tiles[t.id] === t, t.paused == .shared else { return }
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        self.show(t, surf)
                        CATransaction.commit()
                        if t.sneak != nil || t.says != nil { self.finishWaking(t, animated: true) }
                        if hooks { log("saver: window \(t.id) has a new picture, \(surf.width)x\(surf.height)") }
                    }
                }
            }
        }
    }
    /// Any tile entering `.shared` (`waiting >= 1`) immediately downsamples its retained ~28.6 MB IOSurface to a
    /// view-sized CGImage (`waitRes`) on `Backgrounds.queue` and releases the IOSurface back to
    /// WindowServer.
    func compactSharedPicture(_ t: Tile, forceLow: Bool = false) {
        let waiting = tiles.values.reduce(0) { $0 + ($1.paused == .shared ? 1 : 0) }
        guard forceLow || waiting >= 1 || t.paused == .shared, let c = t.layer.contents else { return }
        let isSurface = c is IOSurface
        let srcW = (c as? IOSurface)?.width ?? asCGImage(c)?.width ?? 0
        let visible = cam.toView(t.layer.frame).intersects(bounds)
        // a flight into it shows this picture until its stream is back
        if visible, !forceLow, isSurface, t === focus || t.id == fullBefore { return }
        let res = forceLow ? 0.125 : waitRes(t, seen: visible, waiting: waiting)
        let pxScale = tileCaptureScale
        let targetW = max(96, Int((t.size.width * pxScale * res).rounded()))
        let targetH = max(64, Int((t.size.height * pxScale * res).rounded()))
        guard isSurface || srcW > targetW + 64 else { return }
        let id = t.id
        guard compactingTiles.insert(id).inserted else { return }
        let crop = t.layer.contentsRect
        let srcObj = c as AnyObject
        let surf = c as? IOSurface
        surf?.incrementUseCount()
        let work = { [weak self, weak t] in
            let img: CGImage? = autoreleasepool {
                defer { surf?.decrementUseCount() }
                let maxDim = CGFloat(max(targetW, targetH))
                return snapshotSurface(c, contentsRect: crop, maxDim: maxDim)
            }
            DispatchQueue.main.async {
                compactingTiles.remove(id)
                guard let self, let t, let img, self.tiles[id] === t, t.paused == .shared,
                    t.layer.contents as AnyObject === srcObj
                else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                t.setDisplayedContents(img, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
                t.peekPx = CGFloat(img.width)
                CATransaction.commit()
            }
        }
        if fly != nil || steering != nil {
            Backgrounds.queue.asyncAfter(deadline: .now() + 0.28, execute: work)
        } else {
            Backgrounds.queue.async(execute: work)
        }
    }
    /// Back to its place, also when you clicked it meanwhile. Not a window that left the canvas.
    func peekEnd(_ t: Tile, _ ax: AXUIElement) {
        let id = t.id
        guard tiles[id] === t, let r = place(t) else {
            if peeking == id { peeking = nil }
            return
        }
        move(ax, to: r) { [weak self] in
            guard self?.peeking == id else { return }
            self?.peeking = nil
            self?.peekSaver()  // the other half of a split, the next card
        }
    }
}
