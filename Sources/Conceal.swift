// Hide Contents (DESIGN.md section 4): a window keeps its place, its size and its page, and shows frosted glass of its
// own colours in place of its picture. For a call, a shared screen or a page you do not want to look at. It is one
// more paused look (setPaused, Loader.swift), so it holds the same alone, in a stack, in a split, near full and in focus.
// What must stay true: nothing readable of a hidden window is on the canvas. Its stream stops, the sharp picture
// leaves the layer once the frost covers it (the switcher, the small video and a stack's backdrop all read that layer),
// its title is not shown, and neither the pointer nor the keyboard goes in.
import AppKit
import CoreImage

extension Tile {
    /// A look that needs no stream: it waits for its turn, or its contents are hidden.
    var rests: Bool { paused == .shared || paused == .concealed }
}

/// The glass over a hidden window: its picture as soft colour, the theme's own surface over that, and in the middle an
/// eye, "Hidden" and what a click does. Drawn once; at rest it costs nothing.
final class Frost: CALayer {
    let colours = CALayer(), tint = CALayer(), face = CALayer(), disc = CALayer(), eye = CALayer(),
        title = CATextLayer(), hint = CATextLayer()
    /// How much of the theme's surface lies over the colours: text on it is 4.5:1 or better over any page (selfCheck).
    static let strength: CGFloat = 0.74, hintInk: CGFloat = 0.82

    override init() {
        super.init()
        zPosition = 4  // over the picture, the launch picture and the veil
        contentsGravity = .resize
        title.string = Copy.Strip.hidden
        hint.string = Copy.Strip.clickToShow
        for (l, f) in [(title, Tokens.emptyTitle), (hint, Tokens.body)] {
            l.font = Tokens.font(f)
            l.fontSize = f.size
            l.alignmentMode = .center
            l.contentsScale = 3
        }
        eye.contentsGravity = .center
        eye.contentsScale = 2
        disc.addSublayer(eye)
        for l in [disc, title, hint] { face.addSublayer(l) }
        for l in [colours, tint, face] { addSublayer(l) }
        for l in [self, colours, tint, face, disc, eye, title, hint] {
            l.actions = Chrome.still("position", "bounds", "transform", "contents", "backgroundColor", "opacity")
        }
        paint()
    }
    override init(layer: Any) { super.init(layer: layer) }  // Core Animation's own copy
    required init?(coder: NSCoder) { nil }

    func paint(open: Bool = false) {
        let light = Settings.shared.theme.light
        let k = NSColor(white: light ? 0 : 1, alpha: 1)
        tint.backgroundColor =
            Tokens.placeholder(light: light)
            .withAlphaComponent(solidMaterials || highContrast ? 1 : Self.strength).cgColor
        disc.backgroundColor = k.withAlphaComponent(Tokens.Skeleton.mark).cgColor
        title.foregroundColor = k.withAlphaComponent(Tokens.inkPrimary).cgColor
        hint.foregroundColor = k.withAlphaComponent(Self.hintInk).cgColor
        eye.contents = Chrome.mark(
            k.withAlphaComponent(Self.hintInk), open ? "eye" : "eye.slash", Copy.Strip.hidden, size: 24,
            weight: .regular)
    }
    /// box: the tile's own bounds. The face scales with the window, a third larger than the new window's (Loader.swift), so
    /// that you read it with all windows in view; a small window's is made smaller so that it fits.
    func fit(_ box: CGRect, zoom: CGFloat) {
        frame = box
        colours.frame = bounds
        tint.frame = bounds
        let size = CGSize(width: 240, height: 126)
        face.bounds = CGRect(origin: .zero, size: size)
        face.position = CGPoint(x: box.midX, y: box.midY)
        let k = min(zoom * 1.35, box.width * 0.8 / size.width, box.height * 0.8 / size.height)
        face.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
        disc.frame = CGRect(x: 92, y: 70, width: 56, height: 56)
        disc.cornerRadius = 28
        eye.frame = disc.bounds
        title.frame = CGRect(x: 0, y: 26, width: 240, height: 28)
        hint.frame = CGRect(x: 0, y: 2, width: 240, height: 18)
    }

    /// The frost grows out of the point you hid the window from, as a circle with a soft edge, and draws back to the
    /// point you show it from: the theme's pour, for one window. It starts from what you see now, so a second press half
    /// way turns it round. Reduce Motion: a fade.
    func move(over cover: Bool, at p: CGPoint, then: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(then)
        let time = cover ? Tokens.frostIn : Tokens.frostOut
        let run = { (l: CALayer, key: String, from: Any?, to: Any?) in
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = from
            a.toValue = to
            a.duration = time
            a.timingFunction = Tokens.settle
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            l.add(a, forKey: "frost")
        }
        if calm {
            run(self, "opacity", cover ? 0 : 1, cover ? 1 : 0)
        } else {
            let m = mask ?? CAGradientLayer()
            var from: CGFloat = cover ? 0.01 : 1
            if mask != nil, let now = m.presentation() { from = now.affineTransform().a }
            if let g = m as? CAGradientLayer, mask == nil {
                let r =
                    [CGPoint.zero, CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1)]
                    .map { hypot($0.x * bounds.width - p.x, $0.y * bounds.height - p.y) }.max()! / 0.8
                g.type = .radial
                g.colors = [NSColor.black, .black, .clear].map(\.cgColor)
                g.locations = [0, 0.8, 1]
                g.startPoint = CGPoint(x: 0.5, y: 0.5)
                g.endPoint = CGPoint(x: 1, y: 1)
                g.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
                g.position = p
                mask = g
            }
            run(m, "transform.scale", from, cover ? 1 : 0.01)
        }
        CATransaction.commit()
    }
}

/// A picture as soft colour: 96 pixels at most, blurred over 8% of that, so no word and no face is left in it.
func frosted(_ picture: Any?, _ part: CGRect) -> CGImage? {
    guard let small = snapshotSurface(picture, contentsRect: part, maxDim: 96) else { return nil }
    let ci = CIImage(cgImage: small)
    let out = ci.clampedToExtent().applyingGaussianBlur(sigma: 8)
        .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 2.6])
    return Backgrounds.ci.createCGImage(out, from: ci.extent)
}

extension CanvasView {
    func isConcealed(_ t: Tile) -> Bool { concealed.contains(String(t.id != 0 ? t.id : t.expect)) }
    /// Hide what is shown among these windows, or show them all when each is hidden. p: where on the canvas you asked.
    func toggleConcealed(_ ts: [Tile], at p: CGPoint? = nil) {
        let ts = ts.filter { $0.window != nil && !$0.closing }
        guard !ts.isEmpty else { return }
        if ts.contains(where: { page?.id == $0.id }) { return showToast(Copy.Toast.hideNotNow) }
        let hide = !ts.allSatisfy(isConcealed)
        haptic(.change)
        for t in ts where isConcealed(t) != hide { hide ? conceal(t, at: p) : reveal(t, at: p) }
        // One you show again is the one you want: it gets the keyboard, and with it the live picture. Behind another window
        // at its place it had no stream, and the blur stayed.
        if !hide, ts.count == 1 { focusOn(ts[0]) }
        updateLOD(force: true)
    }
    /// A browser that started again gives its windows new numbers, and one whose title changed too is not known again
    /// (heir, CanvasView+Stage.swift). While a window you hid is still missing, any unknown one of its browser may be it:
    /// that one is hidden as well. A click shows it; the other way round it would have been seen.
    func mayBeConcealed(app: String?, alive: (CGWindowID) -> Bool) -> Bool {
        launchWaiting().contains { k in
            concealed.contains(k) && launchMeta[k]?.bundleID == app && CGWindowID(k).map(alive) != true
        }
    }
    /// The same after the start: a window you hid closed, or its browser ended and started again while this app runs. The
    /// window that comes with its title is that one. In the first minute of the browser's next start any window may be it,
    /// and of that start only: one you closed for good hid every window at each start after it.
    func hiddenBefore(title: String, app: String?, pid: pid_t?, started: Date?) -> Bool {
        if !title.isEmpty, let i = hiddenGone.lastIndex(where: { $0.app == app && $0.title == title }) {
            hiddenGone.remove(at: i)
            return true
        }
        for i in hiddenGone.indices where hiddenGone[i].app == app && hiddenGone[i].pid != pid {
            hiddenGone[i].next = hiddenGone[i].next ?? pid
        }
        guard let started, -started.timeIntervalSinceNow < 60 else { return false }
        return hiddenGone.contains { $0.app == app && $0.pid != pid && $0.next == pid }
    }
    /// The keyboard back from t's browser, if it has it. Not when you are in another app.
    func keysHome(_ t: Tile) {
        if focus === t, familyFront { (NSApp.delegate as? AppDelegate)?.back() }  // asks again when macOS refuses
    }
    /// A canvas point in the tile's own layer; none given: the pointer if it is over the tile, else the middle.
    private func spot(_ t: Tile, _ p: CGPoint?) -> CGPoint {
        let f = t.layer.frame
        if let w = (p ?? window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }).map(cam.toWorld),
            p != nil || f.contains(w)
        {
            return CGPoint(x: w.x - f.minX, y: w.y - f.minY)
        }
        return CGPoint(x: t.layer.bounds.midX, y: t.layer.bounds.midY)
    }

    private func conceal(_ t: Tile, at p: CGPoint?) {
        endRename(commit: true)  // its field has the page's title
        if inside === t { leaveTile(why: "conceal") }
        if directTile === t { endDirect(keep: true) }
        // the saved pictures of it. Not dropTileSnaps: that takes back a size the browser has still to be asked for
        dropHold(t)
        t.canvasSnap = nil
        t.focusSnap = nil
        let (picture, part) = (t.layer.contents, t.layer.contentsRect)
        concealed.insert(String(t.id))
        clearPageWatch(for: t.id)
        syncPageCutouts()
        syncWipeCompare()
        syncQuickPeek()
        setPaused(t, .concealed)
        keysHome(t)  // what you type goes to the canvas from now on, not into a page you cannot see
        log("conceal: window \(t.id) hidden")
        let from = spot(t, p)
        if t.frost != nil { return cover(t, from) }  // it was on its way out: it turns round
        let surface = picture as? IOSurface
        surface?.incrementUseCount()
        DispatchQueue.global(qos: .userInteractive).async { [weak self, weak t] in
            let soft = frosted(picture, part)
            surface?.decrementUseCount()
            DispatchQueue.main.async {
                guard let self, let t, self.isConcealed(t), t.frost == nil else { return }
                self.frost(t, soft)
                self.cover(t, from)
            }
        }
    }
    private func cover(_ t: Tile, _ p: CGPoint) {
        guard let f = t.frost else { return }
        f.paint()
        f.move(over: true, at: p) { [weak self, weak t] in
            guard let self, let t, t.frost === f, self.isConcealed(t) else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            f.mask = nil
            f.removeAnimation(forKey: "frost")
            // the sharp picture goes: 28 MB, and nothing that reads this layer can show it
            t.setDisplayedContents(f.colours.contents, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
            CATransaction.commit()
        }
    }
    /// A window that is one of the hidden ones and not covered yet: at once, whatever way it came back.
    func stayConcealed(_ t: Tile) {
        guard isConcealed(t), t.paused != .concealed else { return }
        frost(t)
        setPaused(t, .concealed)
    }
    /// The frost with no motion: a window of the last run that was hidden, from the first frame.
    func frost(_ t: Tile, _ soft: CGImage? = nil) {
        t.frost?.removeFromSuperlayer()
        let f = Frost()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        f.colours.contents = soft
        f.fit(t.layer.bounds, zoom: t.zoom)
        t.layer.addSublayer(f)
        t.frost = f
        CATransaction.commit()
    }

    /// The eye opens at once; the frost goes when the window's first live picture is under it, or after 0.6 s.
    private func reveal(_ t: Tile, at p: CGPoint?) {
        concealed.remove(String(t.id))
        noteZoneTileRevealed(t.id)
        log("conceal: window \(t.id) shown again")
        t.frostSpot = spot(t, p)
        t.frost?.paint(open: true)
        setPaused(t, nil)
        pausedLooks()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak t] in
            if let self, let t { self.liftFrost(t) }
        }
    }
    func liftFrost(_ t: Tile) {
        guard let f = t.frost, let p = t.frostSpot, !isConcealed(t) else { return }
        t.frostSpot = nil
        f.move(over: false, at: p) { [weak self, weak t] in
            guard let self, let t, t.frost === f, !self.isConcealed(t) else { return }
            f.removeFromSuperlayer()
            t.frost = nil
            self.syncFocusTileScanout(t)
        }
    }
    @objc func concealItem(_ i: NSMenuItem) { toggleConcealed(meant(i)) }
}
