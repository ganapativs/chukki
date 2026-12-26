// A page's way into full screen and back, as you see it. Under it the window, the view, the picture and the first time
// the hidden display change one after the other (PageFull.swift): 0.5 to 3 s of old and stretched pictures. Over it all
// lies this: the video's last picture grows from its place in the page to the full screen, on black, until the page plays
// there; on the way out it goes back to its place.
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
    /// The film's place in full screen: as the page has it, in the middle of the hidden display's shape.
    private func filmFull(_ film: CGSize) -> CGRect {
        filmFit(film, in: filmFit(stageSize(CanvasView.tileSize), in: bounds))
    }
    /// The picture a tile shows now, to lie still in a film. Reads `latestSurface(for:)` for live Metal-presented
    /// tiles (skipping main-thread `IOSurfaceLock` since a live Presenter tile is known non-blank), and computes
    /// `surfaceSignature` at most once otherwise.
    private func still(_ t: Tile) -> (IOSurface, CGRect)? {
        let (surface, rect) = latestSurface(for: t)
        guard let s = surface as? IOSurface else { return nil }
        if directTile !== t {
            let sig = surfaceSignature(s)
            guard let low = sig.min(), let high = sig.max(), high - low > 8 else { return nil }
        }
        return (s, rect)
    }
    /// After how long the film says that it waits, and how long the whole way in takes.
    static func filmWait(first: Bool) -> (says: Double, whole: Double) {
        first ? (0.5, DisplayGate.quietSeconds + 1.2) : (1.5, 3)
    }
    /// The way in, before the view and the window change.
    func openFilm(_ t: Tile) {
        pageCover?.releaseHeld()
        pageCover?.removeFromSuperview()
        endDirect(keep: true)
        let shot = still(t)
        let c = PageCover(frame: bounds, closing: false)
        film = nil
        var targetRect: CGRect?
        if let (s, rect) = shot, let part = filmPart(t.videoPart, window: t.size) {
            let size = CGSize(width: part.width * t.size.width, height: part.height * t.size.height)
            film = (part, size)
            c.show(
                s, miniContentsRect(videoPart: part, tileContentsRect: rect),
                at: filmRect(part, in: cam.toView(t.layer.frame)))
            targetRect = filmFull(size)
        }
        pageCover = c
        addSubview(c)
        c.open(to: targetRect, reduceMotion: calm)
        // The first time: 2.6 s after the page's own change (narrowStage), then the hidden display's. Else it takes about
        // a second, and a line that comes and goes in that time is only unrest.
        let (says, whole) = Self.filmWait(first: stageParts > 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + says) { [weak c] in c?.wait(whole - says) }
        // whatever keeps the window from its size: no wait without an end
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self, weak c] in
            guard let self, let c, self.pageCover === c else { return }
            log("full screen: nothing to show after 9 s, the film ends")
            self.uncoverPage()
        }
    }
    /// The window has its full size: the film ends when the page plays there. A paused video sends no pictures: 1.5 s at
    /// most.
    func filmPlays(_ t: Tile) {
        let end = CACurrentMediaTime() + 1.5
        whenCalm(t, until: end) { [weak self] t in
            self?.stageRect(t).map { abs($0.width - t.size.width) < 3 && abs($0.height - t.size.height) < 3 } == true
        } then: { [weak self] in
            log(
                "full screen: window \(t.id) shown after \(Int((self?.pageCover?.age ?? 0) * 1000)) ms\(CACurrentMediaTime() < end ? "" : ", with no new picture yet")\(t.shown == nil ? ", from the window alone" : "")"
            )
            self?.uncoverPage()
        }
    }
    /// The way out, before the window and the view change: the film lies still in full screen until the window is at its
    /// place again, then goes back to its place in the page (or smoothly cross-fades if entered without known video
    /// bounds, so Chrome's raw exit stretch is never exposed).
    func closeFilm(_ t: Tile) {
        guard pageCover == nil else { return }
        endDirect(keep: true)
        guard let (s, rect) = still(t) else { return }
        let v = cam.toView(t.layer.frame)
        let c = PageCover(frame: bounds, closing: true)
        let savedFilm = film
        if let savedFilm {
            let full = filmFull(savedFilm.size).intersection(v)
            guard full.width > 1, full.height > 1 else { return }
            let part = CGRect(
                x: (full.minX - v.minX) / v.width, y: (v.maxY - full.maxY) / v.height, width: full.width / v.width,
                height: full.height / v.height)
            c.show(s, miniContentsRect(videoPart: part, tileContentsRect: rect), at: full)
        } else {
            let full = filmFit(t.size, in: v.intersection(bounds))
            guard full.width > 1, full.height > 1 else { return }
            c.show(s, rect, at: full)
        }
        c.black.opacity = 1
        pageCover = c
        addSubview(c)
        whenCalm(t, until: CACurrentMediaTime() + 1.4) { [weak self] tile in
            self?.page == nil && tile.staged
        } then: { [weak self, weak t] in
            guard let self, let t else { return }
            self.pageCover = nil
            if self.page == nil, let savedFilm {
                c.close(to: filmRect(savedFilm.part, in: self.cam.toView(t.layer.frame)), reduceMotion: calm)
            } else {
                c.close(to: nil, reduceMotion: calm)
            }
        }
    }
    /// The film ends here: the page plays under it, or something else came in between.
    func uncoverPage() {
        guard let c = pageCover else { return }
        pageCover = nil
        c.uncover()
    }
    /// The page under the film moves and lies still in its frame: 2 new pictures polled at 16 ms once `t.sizing`
    /// settles (50 ms while still resizing), with the view at rest.
    private func whenCalm(
        _ t: Tile, _ seen: Int = 0, _ last: Double = 0, until end: Double, _ ready: @escaping (Tile) -> Bool,
        then: @escaping () -> Void
    ) {
        let c = pageCover
        let step: Double = t.sizing == nil ? 0.016 : 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + step) { [weak self, weak t] in
            guard let self, let c, self.pageCover === c else { return }
            guard let t, self.tiles[t.id] === t else { return self.uncoverPage() }  // the window closed under it
            Tile.lock.lock()
            let (at, open) = (t.lastPicture, mach_absolute_time() >= t.holdTill)
            Tile.lock.unlock()
            let calm = open && t.sizing == nil && self.fly == nil && ready(t)
            let n = !calm ? 0 : at != last ? seen + 1 : seen
            guard n < 2, CACurrentMediaTime() < end else { return then() }
            self.whenCalm(t, n, at, until: end, ready, then: then)
        }
    }
}

/// The film and what lies round it. Every press goes through.
final class PageCover: NSView {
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
        let still = Chrome.still(
            "bounds", "position", "transform", "opacity", "contents", "contentsRect", "hidden")
        for l in [black, film, dim, track, fill] {
            l.actions = still
            if l !== fill { layer?.addSublayer(l) }
        }
        film.contentsGravity = .resizeAspect
        film.masksToBounds = true
        film.backgroundColor = .black
        [black, dim].forEach {
            $0.backgroundColor = .black
            $0.frame = bounds
            $0.opacity = 0
            $0.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        }
        // the app's own look of a wait: a thin line, as at the foot of a new window (Loader.swift)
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
    /// Releases the pinned IOSurface use count back to the stream pool immediately.
    func releaseHeld() {
        held?.decrementUseCount()
        held = nil
    }
    /// picture: held, so that the stream does not draw the next one into it.
    func show(_ picture: Any, _ part: CGRect, at r: CGRect) {
        if let s = picture as? IOSurface {
            s.incrementUseCount()
            held?.decrementUseCount()
            held = s
        }
        film.contents = picture
        film.contentsRect = part
        film.transform = CATransform3DIdentity
        film.frame = r
    }
    /// The film grows to r, and all round it goes black. With no film: black alone.
    func open(to r: CGRect?, reduceMotion: Bool = false) {
        opened = CACurrentMediaTime()
        fade(black, to: 1, Tokens.filmBlack)
        if let r {
            if reduceMotion {
                film.transform = CATransform3DIdentity
                film.frame = r
                film.opacity = 0
                fade(film, to: 1, Tokens.filmBlack)
            } else {
                go(to: r)
            }
        }
    }
    /// It takes longer than a blink: a line that fills in the time it takes. The film stands still, so it is gently
    /// dimmed while keeping the video frame recognizable behind the progress bar.
    func wait(_ seconds: Double) {
        guard superview != nil, !waits else { return }
        waits = true
        fade(dim, to: 0.48, Tokens.filmFade)
        fade(track, to: 1, Tokens.filmFade)
        fade(words, to: 1, Tokens.filmFade)
        fillLine(to: 0.92, seconds, CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1))
        NSAccessibility.post(
            element: self, notification: .announcementRequested, userInfo: [.announcement: Copy.Toast.pageGrows])
    }
    /// The page plays under it at the same place: finish the line and fade the cover out.
    /// `releaseHeld()` runs in `leave()` after the fade completes so SCStream never overwrites `film.contents` mid-fade.
    func uncover() {
        let rest = max(0, opened + Tokens.filmGrow - CACurrentMediaTime())  // it grows to its end first
        DispatchQueue.main.asyncAfter(deadline: .now() + rest) { [self] in
            if waits { fillLine(to: 1, Tokens.filmBlack, easeOut) }
            leave(Tokens.filmFade, after: waits ? Tokens.filmBlack : 0)
        }
    }
    /// Back to its place in the page, the black going with it (or clean cross-fade when video bounds weren't locked).
    func close(to r: CGRect?, reduceMotion: Bool = false) {
        if let r, !reduceMotion {
            go(to: r)
            fade(black, to: 0, Tokens.filmGrow)
            leave(Tokens.filmBlack, after: Tokens.filmGrow)
        } else {
            leave(Tokens.filmFade, after: 0)
        }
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
    /// GPU-composite position + uniform scale animation (never animates bounds.size or non-uniformly stretches video).
    private func go(to r: CGRect) {
        guard r.width > 0, r.height > 0 else {
            film.transform = CATransform3DIdentity
            film.frame = r
            return
        }
        let fromFrame = (film.presentation() ?? film).frame
        let sx = fromFrame.width > 0 ? fromFrame.width / r.width : 1
        let sy = fromFrame.height > 0 ? fromFrame.height / r.height : 1
        // Uniform scale prevents aspect stretching if the source and target frames differ by a few pixels.
        let scale = min(sx, sy)
        let posAnim = CABasicAnimation(keyPath: "position")
        posAnim.fromValue = NSValue(point: CGPoint(x: fromFrame.midX, y: fromFrame.midY))
        posAnim.toValue = NSValue(point: CGPoint(x: r.midX, y: r.midY))
        posAnim.duration = Tokens.filmGrow
        posAnim.timingFunction = Tokens.settle
        let xformAnim = CABasicAnimation(keyPath: "transform")
        xformAnim.fromValue = NSValue(caTransform3D: CATransform3DMakeScale(scale, scale, 1))
        xformAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        xformAnim.duration = Tokens.filmGrow
        xformAnim.timingFunction = Tokens.settle
        film.bounds = CGRect(origin: .zero, size: r.size)
        film.position = CGPoint(x: r.midX, y: r.midY)
        film.transform = CATransform3DIdentity
        film.add(posAnim, forKey: "position")
        film.add(xformAnim, forKey: "transform")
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
