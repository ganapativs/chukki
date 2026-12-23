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
        DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.paintWait + 0.1) { [weak self] in
            guard let self, self.painted(t) else { return }  // a drag of its side: only the last size counts
            self.settled = false
            self.wake()
        }
    }
    func painted(_ t: Tile) -> Bool { CACurrentMediaTime() - t.shapedAt >= Tokens.paintWait }
    /// The leaf in the strip: on while the window saves power.
    func setSaver(_ t: Tile, _ on: Bool) {
        let wasOn = !t.stateMark.isHidden && t.media == .quiet && !isPinnedLive(t)
        guard wasOn != on else { return }
        if on {
            t.peekAt = CACurrentMediaTime()
            t.halfPainted = t.peekAt - t.shapedAt < Tokens.paintWait
            let c = t.layer.contents
            let w = (c as? IOSurface)?.width ?? asCGImage(c)?.width ?? 0
            t.peekRes = CGFloat(w) * t.layer.contentsRect.width / (2 * max(t.size.width, 1))
            compactSharedPicture(t)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateStateMark(t, animate: on)
        layoutLabel(t)
        CATransaction.commit()
    }
    /// Every 2 s: a window whose picture is too small for the view, else the one that waited longest, if you
    /// can see it. One at a time, and never while video plays, right after a gesture, or under system pressure,
    /// because SCScreenshotManager stalls WindowServer for 80-170 ms.
    func peekSaver() {
        let now = CACurrentMediaTime()
        guard peeking == nil, inside == nil, window?.occlusionState.contains(.visible) == true, fly == nil,
            steering == nil, drag == nil, resizing == nil, modal == nil, !Tile.held, page == nil,
            directTile == nil, mini == nil, now - lastMove > 3.0, !SystemPressure.isActive(),
            !popups.contains(where: { $0.layer == 101 }), NSEvent.pressedMouseButtons == 0,
            !(Settings.shared.bool(.batterySaver) && onBattery()),
            !tiles.values.contains(where: {
                $0.lod.fps >= 30 && moving($0) && cam.toView($0.layer.frame).intersects(bounds)
            })
        else { return }
        let waiting = tiles.values.filter { $0.paused == .shared }
        func seen(_ t: Tile) -> Bool { cam.toView(t.layer.frame).intersects(bounds) }
        func res(_ t: Tile) -> CGFloat {
            let base = saverRes(waiting: max(waiting.count, 1), wanted: t.wanted.res, compact: true)
            if seen(t) { return min(0.75, max(base, waiting.count <= 6 ? 0.75 : 0.5)) }
            return min(base, 0.25)
        }
        func soft(_ t: Tile) -> Bool { t.halfPainted || t.peekRes < res(t) * 0.95 }
        guard
            let t = waiting.filter({
                $0.staged && !$0.closing && !isHiddenCard($0)
                    && mayPeek(soft: soft($0), visible: seen($0), waited: now - $0.peekAt, every: saverEvery)
            }).min(by: {
                (soft($0) ? 0 : 1, seen($0) ? 0 : 1, $0.peekAt) < (soft($1) ? 0 : 1, seen($1) ? 0 : 1, $1.peekAt)
            }),
            let ax = t.ax, let w = t.window, let r = place(t), let s = stageRect(t),
            let p = peekSpot(t.size, place: r, stage: s)
        else { return }
        let k = res(t)
        // Capture full 2x Retina when reading album art for an audio/player web app so covers stay razor crisp,
        // then immediately re-compact the waiting tile's retained canvas layer back to `k`.
        let captureK: CGFloat = (t.media == .audio || t.song?.cover != nil) ? 1.0 : k
        t.peekAt = now
        t.peekRes = k
        t.halfPainted = false
        peeking = t.id  // set before it is taken: one that fails is tried again after 30 s, not at each look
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
            let cfg = SCStreamConfiguration()
            cfg.width = max(64, Int((t.size.width * 2 * captureK).rounded()))
            cfg.height = max(64, Int((t.size.height * 2 * captureK).rounded()))
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = true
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
                    if captureK > k { self.compactSharedPicture(t) }
                    if hooks { log("saver: window \(t.id) has a new picture, \(img.width)x\(img.height)") }
                }
            }
        }
    }
    /// Any tile entering `.shared` (`waiting >= 1`) immediately downsamples its retained ~28.6 MB IOSurface to a
    /// view-sized CGImage (`min(0.5, max(wanted, 0.25))`) on `Backgrounds.queue` and releases the IOSurface back to
    /// WindowServer.
    func compactSharedPicture(_ t: Tile, forceLow: Bool = false) {
        let waiting = tiles.values.reduce(0) { $0 + ($1.paused == .shared ? 1 : 0) }
        guard forceLow || waiting >= 1 || t.paused == .shared, let c = t.layer.contents else { return }
        let isSurface = c is IOSurface
        let srcW = (c as? IOSurface)?.width ?? asCGImage(c)?.width ?? 0
        let visible = cam.toView(t.layer.frame).intersects(bounds)
        let baseRes =
            forceLow
            ? CGFloat(0.125)
            : saverRes(waiting: max(waiting, 1), wanted: t.wanted.res, compact: true)
        // Keep visible .shared tiles crisp (0.5x-0.75x) while aggressively compacting off-screen .shared tiles
        // (<= 0.25x, or 0.125x under memory pressure) so WindowServer reclaims IOSurface RAM immediately.
        let res: CGFloat
        if forceLow {
            res = 0.125
        } else if visible {
            // a flight into it shows this picture until its stream is back
            if !forceLow, isSurface, t === focus || t.id == fullBefore { return }
            let floor: CGFloat = (waiting <= 6 || t === focus || t.id == fullBefore) ? 0.75 : 0.5
            res = min(0.75, max(baseRes, floor))
        } else {
            res = min(baseRes, 0.25)
        }
        let targetW = max(96, Int((t.size.width * 2 * res).rounded()))
        let targetH = max(64, Int((t.size.height * 2 * res).rounded()))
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
                t.layer.contents = img
                t.layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                t.peekRes = res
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
        move(ax, to: r) { [weak self] in if self?.peeking == id { self?.peeking = nil } }
    }
}
