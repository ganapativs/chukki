// Saver: the windows that wait behind another one at their place on the hidden display (more windows than Live
// windows in Settings). Their title stays, a leaf stands beside it, and each gets a new picture every 30 s. Chrome
// paints no window that is fully covered, so for a picture the window steps out 24 points past its neighbour's edge
// for a second. The window in front stays in front, where it is, and its own picture leaves the others out.
import AppKit
import ScreenCaptureKit

var saverEvery: Double { Double(Settings.shared.string("saverEvery")) ?? 30 }

/// How sharp a waiting window's picture is, as a part of its full 2x size. Full (about 28 MB each) while few wait,
/// so no zoom ever shows it blurred; with more, what the view needs.
func saverRes(waiting: Int, wanted: CGFloat) -> CGFloat { waiting <= 8 ? 1 : max(wanted, 0.25) }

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

extension CanvasView {
    /// The leaf in the strip: on while the window saves power.
    func setSaver(_ t: Tile, _ on: Bool) {
        guard t.saver.isHidden == on else { return }
        // its last picture is new, but only as large as the view was then: a small one is taken again at
        // once (peekSaver)
        if on {
            t.peekAt = CACurrentMediaTime()
            let c = t.layer.contents
            let w =
                (c as? IOSurface)?.width ?? c.flatMap {
                    CFGetTypeID($0 as CFTypeRef) == CGImage.typeID ? ($0 as! CGImage).width : nil
                } ?? 0
            t.peekRes = CGFloat(w) * t.layer.contentsRect.width / (2 * max(t.size.width, 1))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if on { t.saver.blend(hidden: false, Tokens.focusRingFade) } else { t.saver.isHidden = true }
        layoutLabel(t)
        CATransaction.commit()
    }
    /// Every 2 s: a window whose picture is too small for the view, else the one that waited longest, if you
    /// can see it. One at a time, so 30 windows cost no more than 3: each then waits longer.
    func peekSaver() {
        guard peeking == nil, window?.occlusionState.contains(.visible) == true, fly == nil, steering == nil,
            drag == nil, resizing == nil, modal == nil, !Tile.held, page == nil,
            !popups.contains(where: { $0.layer == 101 }), NSEvent.pressedMouseButtons == 0,
            !(Settings.shared.bool("batterySaver") && onBattery())
        else { return }
        let now = CACurrentMediaTime()
        let waiting = tiles.values.filter { $0.paused == .shared }
        func res(_ t: Tile) -> CGFloat { saverRes(waiting: waiting.count, wanted: t.wanted.res) }
        func soft(_ t: Tile) -> Bool { t.peekRes < res(t) * 0.95 }
        func seen(_ t: Tile) -> Bool { cam.toView(t.layer.frame).intersects(bounds) }
        guard
            let t = waiting.filter({
                $0.staged && !$0.closing && !isUnder($0)
                    && mayPeek(soft: soft($0), visible: seen($0), waited: now - $0.peekAt, every: saverEvery)
            }).min(by: {
                (soft($0) ? 0 : 1, seen($0) ? 0 : 1, $0.peekAt) < (soft($1) ? 0 : 1, seen($1) ? 0 : 1, $1.peekAt)
            }),
            let ax = t.ax, let w = t.window, let r = place(t), let s = stageRect(t),
            let p = peekSpot(t.size, place: r, stage: s)
        else { return }
        let k = res(t)
        t.peekAt = now
        t.peekRes = k
        peeking = t.id  // set before it is taken: one that fails is tried again after 30 s, not at each look
        axQueue.async { axSet(ax, at: p) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if self.peeking == t.id, t.peekAt == now { self.peekEnd(t, ax) }
        }  // the capture never answered
        // Chrome paints it again some 0.1 to 0.5 s after it shows
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard self.tiles[t.id] === t, t.paused == .shared else { return self.peekEnd(t, ax) }
            let cfg = SCStreamConfiguration()
            cfg.width = Int(t.size.width * 2 * k)
            cfg.height = Int(t.size.height * 2 * k)
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = true
            SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg
            ) { img, err in
                DispatchQueue.main.async {
                    self.peekEnd(t, ax)
                    guard let img, self.tiles[t.id] === t, t.paused == .shared else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.show(t, img)
                    CATransaction.commit()
                    self.takeCover(t, img)
                    if hooks { log("saver: window \(t.id) has a new picture, \(img.width)x\(img.height)") }
                }
            }
        }
    }
    /// Back to its place, also when you clicked it meanwhile. Not a window that left the canvas.
    func peekEnd(_ t: Tile, _ ax: AXUIElement) {
        guard tiles[t.id] === t, let r = place(t) else {
            peeking = nil
            return
        }
        move(ax, to: r) { self.peeking = nil }
    }
}
