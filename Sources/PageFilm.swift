// A page's way into full screen and back, as you see it. Under it the window, the view, the picture and the
// hidden display change cleanly behind a pure cinema black curtain (zPosition = 7) with zero double-exposure crop
// ghosting; a subtle progress line appears only if the browser genuinely stalls past 1.5 s.
import AppKit

/// Size s in the middle of r, as large as it goes.
func filmFit(_ s: CGSize, in r: CGRect) -> CGRect {
    guard s.width > 0, s.height > 0 else { return r }
    let k = min(r.width / s.width, r.height / s.height)
    return CGRect(
        x: r.midX - s.width * k / 2, y: r.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
}
/// Where the video lies in its window (parts of 1, y down; VideoPart.swift), if that can be one: large enough, inside,
/// and with the shape of a film. 2 points in from its sides, or a light page shows as a line round it. nil: black alone.
func filmPart(_ p: CGRect, window s: CGSize) -> CGRect? {
    guard !p.isNull, !p.isInfinite, p.width * p.height >= 0.04,
        CGRect(x: -0.01, y: -0.01, width: 1.02, height: 1.02).contains(p), s.width > 0, s.height > 0
    else { return nil }
    return (0.4...3).contains(p.width * s.width / (p.height * s.height))
        ? p.insetBy(dx: 2 / s.width, dy: 2 / s.height) : nil
}
/// That part on the canvas, for a window drawn at v (y up).
func filmRect(_ p: CGRect, in v: CGRect) -> CGRect {
    CGRect(
        x: v.minX + p.minX * v.width, y: v.maxY - p.maxY * v.height, width: p.width * v.width,
        height: p.height * v.height)
}

extension CanvasView {
    /// After how long the film says that it waits, and how long the whole way in takes. With live centered stage-crop
    /// revealing at ~420 ms on wide stages too, the progress line is strictly a > 1.5 s stall fallback.
    static func filmWait(first: Bool) -> (says: Double, whole: Double) {
        first ? (1.5, DisplayGate.quietSeconds + 1.2) : (1.5, 3)
    }
    /// The way in, before the view and the window change: pure cinema black curtain above all canvas chrome.
    func openFilm(_ t: Tile) {
        pageCover?.releaseHeld()
        pageCover?.removeFromSuperview()
        endDirect(keep: true)
        film = nil
        let c = PageCover(frame: bounds, closing: false)
        pageCover = c
        addSubview(c)
        c.layer?.zPosition = 7
        c.open()
        let (says, whole) = Self.filmWait(first: stageParts > 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + says) { [weak c] in c?.wait(whole - says) }
        // Safety ceiling so a stalled browser never leaves the cinema curtain stuck.
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self, weak c] in
            guard let self, let c, self.pageCover === c else { return }
            log("full screen: nothing to show after 9 s, the film ends")
            self.uncoverPage()
        }
    }
    /// The window has its full size: lift the cinema curtain once macOS finishes the Space transition and the tile
    /// delivers a fresh post-Space picture at its target size.
    func filmPlays(
        _ t: Tile, startAt: Double = 0, targetSize: CGSize? = nil, cap: Double = 1.5,
        then onReady: (() -> Void)? = nil
    ) {
        let end = CACurrentMediaTime() + cap
        whenCalm(t, startAt: startAt, until: end) { [weak self] tile in
            let want = targetSize ?? self?.pageWideCrop?.size ?? self?.stageRect(tile)?.size
            return want.map { abs($0.width - tile.size.width) < 3 && abs($0.height - tile.size.height) < 3 } == true
        } then: { [weak self] in
            log(
                "full screen: window \(t.id) shown after \(Int((self?.pageCover?.age ?? 0) * 1000)) ms\(CACurrentMediaTime() < end ? "" : ", with no new picture yet")\(t.shown == nil ? ", from the window alone" : "")"
            )
            if let onReady { onReady() } else { self?.uncoverPage() }
        }
    }
    /// The way out, before the window and the view change: pure cinema black curtain so raw Space-exit frames and
    /// stale layout shifts never show. `pageEnd` calls `finishCloseFilm` once origin restoration completes.
    func closeFilm(_ t: Tile, instantBlack: Bool = false) {
        if pageCover?.closing == true { return }
        let hadOpenCover = pageCover != nil
        if let old = pageCover {
            old.releaseHeld()
            old.removeFromSuperview()
            pageCover = nil
        }
        endDirect(keep: true)
        let c = PageCover(frame: bounds, closing: true)
        pageCover = c
        addSubview(c)
        c.layer?.zPosition = 7
        c.open(instantBlack: instantBlack || hadOpenCover)
        // Safety ceiling if Chrome triggers an early resize jump but never finishes exiting full screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self, weak c] in
            guard let self, let c, self.pageCover === c else { return }
            if self.pageExiting == t.id {
                if self.held(t) { t.hold(0) }
                self.pageExiting = nil
            }
            self.pageCover = nil
            c.close()
        }
    }
    /// Waits behind the opaque exit curtain until Chrome returns to its restored stage place and delivers a clean
    /// post-Space frame (capped at 0.55 s so paused pages never stall), then lifts the curtain cleanly.
    func finishCloseFilm(_ t: Tile, exitStartAt: Double) {
        guard let c = pageCover, c.closing else {
            if pageExiting == t.id {
                if held(t) { t.hold(0) }
                pageExiting = nil
            }
            return
        }
        let end = CACurrentMediaTime() + 0.55
        whenCalm(t, startAt: exitStartAt, until: end) { [weak self] tile in
            self?.page == nil && (tile.staged || tile.ax == nil)
        } then: { [weak self, weak t, weak c] in
            guard let self, let c, self.pageCover === c else { return }
            if let t, self.pageExiting == t.id {
                if self.held(t) { t.hold(0) }
                self.pageExiting = nil
            }
            self.pageCover = nil
            c.close()
        }
    }
    /// The film ends here: the page plays under it, or something else came in between.
    func uncoverPage() {
        guard let c = pageCover else { return }
        pageCover = nil
        c.uncover()
    }
    /// Polls at 16 ms once `t.sizing` settles (40 ms while resizing) until macOS finishes the Space transition
    /// (`pageSpaceChangedAt > startAt`, capped at 0.65 s) and a post-Space frame lands at target geometry.
    private func whenCalm(
        _ t: Tile, startAt: Double, _ seen: Int = 0, _ last: Double = 0, until end: Double,
        _ ready: @escaping (Tile) -> Bool, then: @escaping () -> Void
    ) {
        let c = pageCover
        let step: Double = t.sizing == nil ? 0.016 : 0.04
        DispatchQueue.main.asyncAfter(deadline: .now() + step) { [weak self, weak t] in
            guard let self, let c, self.pageCover === c else { return }
            guard let t, self.tiles[t.id] === t else { return self.uncoverPage() }  // the window closed under it
            let now = CACurrentMediaTime()
            let spaceReady =
                startAt <= 0 || self.pageSpaceChangedAt > startAt || now - startAt >= 0.65
            // Release exit hold immediately once back on the stage and past Space transition (no 400 ms hold race).
            if c.closing, self.pageExiting == t.id, (t.staged || t.ax == nil), spaceReady, self.held(t) {
                t.hold(0)
            }
            Tile.lock.lock()
            let (at, open) = (t.lastPicture, mach_absolute_time() >= t.holdTill)
            Tile.lock.unlock()
            let afterSpace =
                startAt <= 0
                ? at > 0 : (self.pageSpaceChangedAt > startAt ? at > self.pageSpaceChangedAt : at > startAt)
            let isCalm = spaceReady && open && t.sizing == nil && self.fly == nil && ready(t)
            let n = !isCalm ? 0 : (afterSpace && at != last ? seen + 1 : seen)
            guard n < 1, now < end else { return then() }
            self.whenCalm(t, startAt: startAt, n, at, until: end, ready, then: then)
        }
    }
}

/// Pure cinema black curtain (zPosition = 7) with a > 1.5 s stall-fallback progress track. Every press goes through.
final class PageCover: NSView {
    static var enterBlack: Double { Tokens.time(0.14) }
    static var enterReveal: Double { Tokens.time(0.16) }
    static var exitBlack: Double { Tokens.time(0.12) }
    static var exitReveal: Double { Tokens.time(0.14) }

    let black = CALayer(), film = CALayer(), closing: Bool
    private let dim = CALayer(), track = CALayer(), fill = CALayer(), words = CATextLayer()
    private var held: IOSurface?, opened = 0.0, waits = false
    var age: Double { CACurrentMediaTime() - opened }
    private static let long: CGFloat = 160
    init(frame: NSRect, closing: Bool = false) {
        self.closing = closing
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.zPosition = 7
        let still = Chrome.still(
            "bounds", "position", "transform", "opacity", "contents", "contentsRect", "hidden")
        for l in [black, film, dim, track, fill] {
            l.actions = still
            if l !== fill { layer?.addSublayer(l) }
        }
        film.contentsGravity = .resizeAspect
        film.masksToBounds = true
        film.backgroundColor = .black
        film.opacity = 0
        [black, dim].forEach {
            $0.backgroundColor = .black
            $0.frame = bounds
            $0.opacity = 0
            $0.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        }
        // Subtle stall-fallback bar matching Loader.swift, shown only if Chrome stalls past 1.5 s.
        track.frame = CGRect(x: bounds.midX - Self.long / 2, y: bounds.midY - 12, width: Self.long, height: 2)
        track.backgroundColor = NSColor(white: 1, alpha: 0.22).cgColor
        track.cornerRadius = 1
        track.masksToBounds = true
        track.opacity = 0
        fill.backgroundColor = NSColor(white: 1, alpha: 0.92).cgColor
        fill.anchorPoint = .zero
        fill.frame = CGRect(x: 0, y: 0, width: 0, height: 2)
        track.addSublayer(fill)
        words.actions = still
        words.string = NSAttributedString(
            string: Copy.Toast.pageGrows,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor(white: 1, alpha: Tokens.inkPrimary),
            ])
        words.alignmentMode = .center
        words.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        words.frame = CGRect(x: bounds.midX - 200, y: bounds.midY + 2, width: 400, height: 18)
        words.opacity = 0
        [track, words].forEach {
            $0.autoresizingMask = [.layerMinXMargin, .layerMaxXMargin, .layerMinYMargin, .layerMaxYMargin]
        }
        layer?.addSublayer(words)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { releaseHeld() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    /// Releases any pinned IOSurface use count back to the stream pool immediately.
    func releaseHeld() {
        held?.decrementUseCount()
        held = nil
    }
    /// Fades the cinema curtain to opaque black (140 ms enter, 120 ms exit, 1 ms under Reduce Motion).
    func open(instantBlack: Bool = false) {
        opened = CACurrentMediaTime()
        if instantBlack {
            black.opacity = 1
        } else {
            fade(black, to: 1, closing ? Self.exitBlack : Self.enterBlack)
        }
    }
    /// Shown only if the browser genuinely stalls past 1.5 s.
    func wait(_ seconds: Double) {
        guard superview != nil, !waits else { return }
        waits = true
        fade(dim, to: 0.48, Self.enterReveal)
        fade(track, to: 1, Self.enterReveal)
        fade(words, to: 1, Self.enterReveal)
        fillLine(to: 0.92, max(seconds, 0.2), CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1))
        NSAccessibility.post(
            element: self, notification: .announcementRequested, userInfo: [.announcement: Copy.Toast.pageGrows])
    }
    /// Reveals live full-screen video once the entry fade-in completes (160 ms ease-out, 1 ms under Reduce Motion).
    func uncover() {
        let rest = max(0, opened + Self.enterBlack - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + rest) { [self] in
            let barFinish = Tokens.time(0.10)
            if waits { fillLine(to: 1, barFinish, easeOut) }
            leave(Self.enterReveal, after: waits ? barFinish : 0)
        }
    }
    /// Reveals the restored origin cleanly after exit (140 ms ease-out, 1 ms under Reduce Motion).
    func close() {
        let rest = max(0, opened + Self.exitBlack - CACurrentMediaTime())
        leave(Self.exitReveal, after: rest)
    }
    private func leave(_ seconds: Double, after: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [self] in
            guard let l = layer else {
                releaseHeld()
                film.contents = nil
                return removeFromSuperview()
            }
            fade(l, to: 0, seconds)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
                releaseHeld()
                film.contents = nil
                removeFromSuperview()
            }
        }
    }
    private func fade(_ l: CALayer, to o: Float, _ seconds: Double) {
        let m = CABasicAnimation(keyPath: "opacity")
        (m.fromValue, m.toValue, m.duration, m.timingFunction) = (
            (l.presentation() ?? l).opacity, o, seconds, easeOut
        )
        l.add(m, forKey: "opacity")
        l.opacity = o
    }
    private func fillLine(to part: CGFloat, _ seconds: Double, _ curve: CAMediaTimingFunction) {
        let m = CABasicAnimation(keyPath: "bounds.size.width")
        (m.fromValue, m.toValue, m.duration, m.timingFunction) = (
            (fill.presentation() ?? fill).bounds.width, Self.long * part, seconds, curve
        )
        fill.add(m, forKey: "width")
        fill.bounds.size.width = Self.long * part
    }
}
