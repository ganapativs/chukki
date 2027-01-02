// Loader: placeholders while Chrome makes a window (DESIGN.md 4 Loader, 10 New window), the launch placeholders
// (9), the optimistic close (10), the three paused looks (4) and the first-tile ring (12); the toast is in
// Toast.swift. A placeholder is a Tile with id 0 and no window: it counts for free spots and is never in `tiles`.
// Every animation is added once and runs in the render server.
import AppKit
import ScreenCaptureKit

extension CanvasView {
    /// Centres of every tile and placeholder (but x), plus any fanned stack's collapsed anchor so newly spawned
    /// tiles never land on the spot the stack will gather back into.
    func occupied(not x: Tile? = nil) -> [CGPoint] {
        var pts = (Array(tiles.values) + loaders).filter { $0 !== x }.map(\.layer.position)
        if let anchor = fan?.anchor { pts.append(anchor) }
        return pts
    }
    /// The room a new window needs (freeSpot): a full one, beside the biggest there is (a window you scaled over 100%).
    var spotSize: CGSize {
        let w = CanvasView.workSize
        let f = tiles.values.map(\.layer.frame.size)
        return CGSize(
            width: (w.width + max(w.width, f.map(\.width).max() ?? 0)) / 2,
            height: (w.height + max(w.height, f.map(\.height).max() ?? 0)) / 2)
    }

    /// tile.appear: the picture comes in as square blocks in a diagonal wave from its top-left corner (blocks),
    /// the strip and shadow fade in with it, and the whole tile settles from 0.98 on a spring (0.32, 0.86).
    /// Reduce Motion: a fade only, 120 ms.
    func appear(_ t: Tile) {
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 0
        o.toValue = 1
        o.duration = calm ? Tokens.calmFade : Tokens.blockIn.sweep
        o.timingFunction = easeOut
        for l in calm ? [t.layer, t.shadow, t.strip] : [t.shadow, t.strip] { l.add(o, forKey: "appear") }
        guard !calm else { return }
        // At most Tokens.blockRuns reveals at once (each is a masked pass over a live picture); a
        // tile off the screen or past that fades in.
        if !cam.toView(t.layer.frame).intersects(bounds)
            || (Array(tiles.values) + loaders).filter({ $0.layer.mask != nil }).count >= Tokens.blockRuns
        {
            if let f = o.copy() as? CABasicAnimation {
                f.duration = Tokens.calmFade
                t.layer.add(f, forKey: "appear")
            }
            return
        }
        blocks(t, reveal: true)
        let s = Tokens.spring("transform.scale", Tokens.tileAppear)
        s.fromValue = 0.98
        s.toValue = 1
        for l in [t.layer, t.shadow] { l.add(s, forKey: "grow") }
    }
    /// A page builds up in square blocks on open, and the same in reverse on close. The picture is masked by
    /// square blocks that grow from 40% and fade in, diagonal by diagonal (out: from the far corner), one block
    /// layer copied by two replicator layers. A block is Tokens.blockSize screen points, at most
    /// Tokens.blockMost of them (40 world points were 4 screen points at 10%, a plain dissolve). delay: the
    /// blocks hold still that long first (failLoader: after its shake).
    func blocks(_ t: Tile, reveal: Bool, delay: Double = 0) {
        let b = t.layer.bounds
        guard b.width > 0, b.height > 0, cam.scale > 0 else { return }
        let c = max(Tokens.blockSize / cam.scale, (b.width * b.height / Tokens.blockMost).squareRoot())
        let cols = max(1, Int((b.width / c).rounded(.up)))
        let rows = max(1, Int((b.height / c).rounded(.up)))
        let (sweep, each) = reveal ? Tokens.blockIn : Tokens.blockOut
        let step = sweep / Double(cols + rows)
        let cell = CALayer()
        let across = CAReplicatorLayer()
        let down = CAReplicatorLayer()
        let mask = CALayer()
        // In: the wave starts at the top-left block (y grows up in the tile's layer, as in the world). Out:
        // at the bottom-right one.
        cell.frame = CGRect(
            x: reveal ? 0 : CGFloat(cols - 1) * c, y: reveal ? CGFloat(rows - 1) * c : 0, width: c + 0.5,
            height: c + 0.5)  // +0.5: no hairline between blocks
        cell.backgroundColor = NSColor.black.cgColor
        let o = CABasicAnimation(keyPath: "opacity")
        let s = CABasicAnimation(keyPath: "transform.scale")
        let g = CAAnimationGroup()
        o.fromValue = reveal ? 0 : 1
        o.toValue = reveal ? 1 : 0
        s.fromValue = reveal ? 0.4 : 1
        s.toValue = reveal ? 1 : 0.4
        g.animations = [o, s]
        g.duration = each
        g.timingFunction = easeOut
        g.fillMode = .both
        g.isRemovedOnCompletion = false
        g.beginTime = cell.convertTime(CACurrentMediaTime(), from: nil) + delay
        cell.add(g, forKey: "block")
        down.instanceCount = rows
        down.instanceTransform = CATransform3DMakeTranslation(0, reveal ? -c : c, 0)
        down.instanceDelay = step
        down.addSublayer(cell)
        across.instanceCount = cols
        across.instanceTransform = CATransform3DMakeTranslation(reveal ? c : -c, 0, 0)
        across.instanceDelay = step
        across.addSublayer(down)
        for l in [down, across, mask] { l.frame = b }
        mask.addSublayer(across)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak t] in
            guard let t else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if t.layer.mask === mask {
                t.layer.mask = nil
                if !reveal, t.closing { t.layer.opacity = 0 }
            }
            CATransaction.commit()
        }  // no implicit fade: the picture would pop back, then fade
        let hold = CABasicAnimation(keyPath: "opacity")
        hold.fromValue = 1
        hold.toValue = 1
        hold.duration = delay + sweep + each  // the transaction ends when the last block does
        mask.add(hold, forKey: "hold")
        t.layer.mask = mask
        CATransaction.commit()
    }
    /// tile.close (DESIGN.md, the motion table): the blocks leave, to 96% and clear, after `delay`. The model
    /// opacity is 0 from now; `then` runs at the end.
    func vanish(_ t: Tile, delay: Double = 0, extra: [CALayer] = [], then: (() -> Void)? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(then)
        let o = CABasicAnimation(keyPath: "opacity")
        let s = CABasicAnimation(keyPath: "transform.scale")
        let g = CAAnimationGroup()
        o.toValue = 0
        s.fromValue = 1
        s.toValue = 0.96
        g.duration = calm ? Tokens.tileClose : Tokens.blockOut.sweep + Tokens.blockOut.cell
        g.timingFunction = easeOut
        if delay > 0 {
            g.beginTime = CACurrentMediaTime() + delay
            g.fillMode = .backwards
        }
        // The picture leaves block by block (the reverse of its reveal); the strip, shadow and ring fade
        // with it. A close during the reveal lets the reveal's blocks run on and fades the picture: new
        // blocks would start from a whole picture, a pop.
        let picture = !calm && t.layer.mask == nil
        for l in (picture ? [t.shadow, t.strip] : [t.layer, t.shadow, t.strip]) + extra {
            guard let f = o.copy() as? CABasicAnimation, let a = g.copy() as? CAAnimationGroup else { continue }
            // during the fade in: from where it is, no pop
            f.fromValue = l.animation(forKey: "appear") == nil ? 1 : l.presentation()?.opacity ?? 1
            // the strip is scaled 1/zoom: an absolute transform.scale would jump it to 1
            a.animations = calm || l === t.strip ? [f] : [f, s]
            l.add(a, forKey: "close")
            l.opacity = 0
        }
        if picture { blocks(t, reveal: false, delay: delay) }
        CATransaction.commit()
    }
    func dropLayers(_ t: Tile) {
        cleanupWakingState(t)
        for l in [t.shadow, t.layer, t.strip] { l.removeFromSuperlayer() }
        invalidateZOrder()
    }

    // MARK: Calm Pre-Live ("Waking") State & Click-to-Prioritize

    func isWaking(_ t: Tile) -> Bool { wakingTiles.contains(ObjectIdentifier(t)) }
    func cleanupWakingState(_ t: Tile) {
        let key = ObjectIdentifier(t)
        if wakingTiles.remove(key) != nil { launchStep(gone: t) }  // it went before it was live
        savedLoaderHidden.remove(key)
        savedLoaderFitted.removeValue(forKey: key)
        if launchRingTile === t {
            launchRingTile = nil
            launchRing.removeAllAnimations()
            launchRing.removeFromSuperlayer()
        }
    }

    /// The look of a window that is not live yet: its picture is dimmed and a light runs along its bottom edge.
    func setWaking(_ t: Tile, _ on: Bool, animated: Bool = false) {
        guard on else { return finishWaking(t, animated: animated) }
        wakingTiles.insert(ObjectIdentifier(t))
        let light = Settings.shared.theme.light
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let v = veil(t)
        v.frame = t.layer.bounds
        v.backgroundColor = (light ? NSColor.white : NSColor.black).cgColor
        v.opacity = Float(Tokens.wakingVeil(light: light))
        wakeLine(t)
        paintCap(t)
        layoutLabel(t)
        CATransaction.commit()
    }
    /// The dim layer over a tile's picture, made the first time a look needs it.
    private func veil(_ t: Tile) -> CALayer {
        if let v = t.veil { return v }
        let v = CALayer()
        v.backgroundColor = NSColor.black.cgColor
        v.opacity = 0
        v.frame = t.layer.bounds
        v.zPosition = 2
        v.actions = Chrome.still("position", "bounds", "backgroundColor")
        t.layer.addSublayer(v)
        t.veil = v
        return v
    }
    /// The light on the bottom edge: the new window's sweep (shimmer) on a track, `Tokens.WakeLine.height` screen points
    /// high at any zoom (fitWakeLine). Reduce Motion: the track alone, half lit.
    private func wakeLine(_ t: Tile) {
        stopShimmer(t)
        let line = CALayer()
        line.anchorPoint = .zero
        line.zPosition = 3
        line.masksToBounds = true
        line.actions = Chrome.still("position", "bounds")
        line.backgroundColor =
            calm
            ? Tokens.accent.withAlphaComponent(0.55).cgColor : NSColor(white: 1, alpha: Tokens.WakeLine.track).cgColor
        if !calm {
            let g = sweep(t.layer.bounds.width, height: 200, for: .infinity)
            g.position.y = 0
            line.addSublayer(g)
        }
        t.layer.addSublayer(line)
        t.shimmer = line
        fitWakeLine(t)
    }
    func fitWakeLine(_ t: Tile) {
        t.shimmer?.bounds = CGRect(
            x: 0, y: 0, width: t.layer.bounds.width, height: Tokens.WakeLine.height / max(cam.scale, 0.01))
    }

    /// A waking tile is live (its first picture), or has its place and waits for its turn there (`.shared`). In one
    /// commit: the launch picture or the skeleton fades over the live one, the light stops, the dim lifts.
    func finishWaking(_ t: Tile, animated: Bool = true) {
        let wasWaking = wakingTiles.remove(ObjectIdentifier(t)) != nil
        let keep = t.paused == .shared && t.layer.contents == nil  // it has no other picture yet
        if launchRingTile === t {
            launchRingTile = nil
            fadeAway(launchRing, animated ? Tokens.wakeFade : 0) { [weak self] in self?.launchRingTile == nil }
        }
        var old: [CALayer] = []
        if !keep {
            if let s = t.sneak { old.append(s) }
            if var f = t.says?.superlayer {
                if let up = f.superlayer, up !== t.layer { f = up }
                old.append(f)
            }
            t.sneak = nil
            t.says = nil
        }
        // the skeleton lies under the launch picture: only the top one fades, or the face would show through it
        for (i, l) in old.enumerated() {
            let top = i == 0 && animated && t.layer.contents != nil
            fadeAway(l, top ? Tokens.unveil : 0) {
                old.dropFirst().forEach { $0.removeFromSuperlayer() }
                return true
            }
            if top { break }
        }
        guard wasWaking else { return }
        if let line = t.shimmer {
            t.shimmer = nil
            fadeAway(line, animated ? Tokens.wakeFade : 0)
        }
        if let v = t.veil, t.paused == nil || t.rests {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if animated {
                CATransaction.setCompletionBlock { [weak self, weak t] in
                    guard let self, let t, self.tiles[t.id] === t else { return }
                    self.syncFocusTileScanout(t)
                }
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = v.presentation()?.opacity ?? v.opacity
                a.toValue = 0
                a.duration = Tokens.wakeLift
                a.timingFunction = easeOut
                v.add(a, forKey: "wakeLift")
            }
            v.opacity = 0
            CATransaction.commit()
            if !animated { syncFocusTileScanout(t) }
        } else {
            syncFocusTileScanout(t)
        }
        paintCap(t)
        launchStep()
    }
    /// A layer goes: it fades from what you see now, then leaves, unless `still` says it is in use again.
    private func fadeAway(_ l: CALayer, _ d: Double, _ still: @escaping () -> Bool = { true }) {
        guard d > 0, l.superlayer != nil else {
            l.removeAllAnimations()
            l.removeFromSuperlayer()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { if still() { l.removeFromSuperlayer() } }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = l.presentation()?.opacity ?? l.opacity
        a.toValue = 0
        a.duration = d
        a.timingFunction = easeOut
        l.add(a, forKey: "out")
        l.opacity = 0
        CATransaction.commit()
    }

    /// Click-to-prioritize a waking launch placeholder: records target for slot-0 staging, gives a calm accent
    /// ring (0.45 opacity) and plays one light `.press` haptic. Never triggers canvas ripple.
    func prioritizeWakingTile(_ t: Tile, at p: CGPoint) {
        revealLaunchPillIfNeeded()
        let targetID = t.id != 0 ? t.id : t.expect
        guard targetID != 0 else { return }
        let r = cam.toView(t.layer.frame)
        let u = r.width > 0 ? min(max((p.x - r.minX) / r.width, 0), 1) : 0.5
        let v = r.height > 0 ? min(max((r.maxY - p.y) / r.height, 0), 1) : 0.5
        launchClickTarget = (id: targetID, u: u, v: v, at: CACurrentMediaTime())
        launchRingTile = t
        haptic(.press)
        launchRing.actions = Chrome.ringActions
        launchRing.cornerCurve = .continuous
        launchRing.borderColor = Tokens.accent.cgColor
        launchRing.removeAnimation(forKey: "out")
        world.insertSublayer(launchRing, above: t.layer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutRing()
        launchRing.opacity = 0.45
        if !calm {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0
            a.toValue = 0.45
            a.duration = Tokens.calmFade
            a.timingFunction = easeOut
            launchRing.add(a, forKey: "in")
        }
        CATransaction.commit()
        log("launch: prioritized waking window \(targetID) on click")
    }

    func clearLaunchClickTarget() {
        launchClickTarget = nil
        launchRingTile = nil
        launchRing.removeAllAnimations()
        launchRing.removeFromSuperlayer()
    }

    /// The strip's text changes at rest only (frame rule: no text layout while the view moves or a tile is
    /// dragged). It waits 50 ms at a time. `from`: change it only if it still says that, so a late wait never
    /// puts an older text over a newer one.
    func note(_ t: Tile, _ s: String?, from: String?? = nil) {
        if let from, t.note != from { return }
        if fly != nil || steering != nil || drag != nil {
            let now = t.note
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak t] in
                guard let self, let t, !Tile.quitting else { return }
                self.note(t, s, from: now)
            }
        }
        t.note = s
        name(t)
    }
    /// After s seconds, while t is still a placeholder. Behind the lock screen macOS shows no app its windows, so
    /// that time does not count, here and for the places of the last run (launchWaiting).
    func whileWaiting(_ s: Double, _ t: Tile, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self, weak t] in
            guard let self, let t, !Tile.quitting, self.loaders.contains(where: { $0 === t }) else { return }
            if screenLocked() || self.lidAway || lidClosed() {
                self.savedAt = Date()
                return self.whileWaiting(max(s, 1), t, f)
            }
            f()
        }
    }

    /// A placeholder tile at c, `strip` in its name strip, built once at its final `(size, zoom)` with zero
    /// post-hoc transform resize. `appearing: false` defers reveal/strip layout for `showSaved()`'s unified Frame-0
    /// launch reveal. `meta` restores key cap, browser icon, and profile monogram on Frame 0.
    func placeholder(
        at c: CGPoint, _ strip: String, title: String, letter: String? = nil, incognito: Bool = false,
        size: CGSize = CanvasView.workSize, zoom: CGFloat = 1, appearing: Bool = true,
        expect: CGWindowID = 0, meta: LaunchMeta? = nil
    ) -> Tile {
        let clampedZoom = min(max(zoom, scales.lowerBound), scales.upperBound)
        let t = Tile(
            id: 0, window: nil, size: size, origin: CGPoint(x: c.x - size.width / 2, y: c.y - size.height / 2))
        t.expect = expect
        t.zoom = clampedZoom
        let shown = t.shown2
        if clampedZoom != 1 {
            t.layer.bounds = CGRect(origin: .zero, size: shown)
            t.layer.position = CGPoint(x: c.x.rounded(), y: c.y.rounded())
            t.layer.cornerRadius = Chrome.radius * clampedZoom
        }
        t.note = strip
        t.label.foregroundColor = ink.withAlphaComponent(Tokens.onCanvas(Tokens.inkSecondary)).cgColor
        halo(t.label, Settings.shared.theme)
        if let meta {
            t.number = meta.number
            t.incognito = meta.incognito
            t.profile = meta.incognito ? nil : meta.profile
            if let bid = meta.bundleID {
                if let cached = Self.cachedAppIcon(bundleID: bid) {
                    t.appIcon = cached.image
                    t.browserMark.contents = cached.layerContents
                } else {
                    Self.loadAppIconAsync(bundleID: bid) { [weak self, weak t] cached in
                        guard let self, let t, let cached,
                            self.loaders.contains(where: { $0 === t }) || self.tiles[t.id] === t
                        else { return }
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        t.appIcon = cached.image
                        t.browserMark.contents = cached.layerContents
                        self.layoutStrip(t)
                        CATransaction.commit()
                    }
                }
            }
        }
        typealias Sk = Tokens.Skeleton
        let light = Settings.shared.theme.light
        let k = NSColor(white: light ? 0 : 1, alpha: 1)
        let say = Tokens.placeholderInk(light: light)
        let z = clampedZoom
        let W = size.width
        let H = size.height
        let face = CALayer()
        face.bounds = CGRect(origin: .zero, size: size)
        face.position = CGPoint(x: shown.width / 2, y: shown.height / 2)
        if z != 1 { face.setAffineTransform(CGAffineTransform(scaleX: z, y: z)) }
        func box(_ r: CGRect, _ a: CGFloat, radius: CGFloat = 0) -> CALayer {
            let l = CALayer()
            l.frame = r
            l.backgroundColor = k.withAlphaComponent(a).cgColor
            l.cornerRadius = radius
            face.addSublayer(l)
            return l
        }
        func text(_ r: CGRect, _ f: Tokens.Face, _ c: NSColor, _ v: Any) -> CATextLayer {
            let l = CATextLayer()
            l.frame = r
            l.font = Tokens.font(f)
            l.fontSize = f.size
            l.foregroundColor = c.cgColor
            l.alignmentMode = .center
            l.truncationMode = .end
            l.contentsScale = 2
            l.string = v
            l.actions = ["string": NSNull(), "contents": NSNull()]
            face.addSublayer(l)
            return l
        }
        // y counts from the tile's top: H - top - height
        _ = box(CGRect(x: 0, y: H - 38, width: W, height: 38), Sk.band)
        for x in [20, 40, 60] as [CGFloat] {
            _ = box(CGRect(x: x - 6, y: H - 25, width: 12, height: 12), Sk.dots, radius: 6)
        }
        _ = box(CGRect(x: 0, y: H - 76, width: W, height: 38), Sk.bar)
        _ = box(CGRect(x: 132, y: H - 69, width: (0.42 * W).rounded(), height: 24), Sk.field, radius: 12)
        _ = box(CGRect(x: 0, y: H - 77, width: W, height: 2), Sk.track)
        let effIncognito = incognito || meta?.incognito == true
        let effLetter = effIncognito ? nil : (letter ?? meta?.profile.flatMap(monogram))
        let mark = effLetter != nil || effIncognito
        let group: CGFloat = (mark ? 72 : 0) + 28 + 6 + 18  // circle 56 and 16, title 28, 6, the line 18
        var y = (H / 2 + group / 2).rounded()
        if mark {
            let o = box(CGRect(x: (W / 2 - 28).rounded(), y: y - 56, width: 56, height: 56), Sk.mark, radius: 28)
            if let effLetter {
                o.addSublayer(text(CGRect(x: 0, y: 12, width: 56, height: 30), Tokens.loaderMonogram, say, effLetter))
            }  // 12: the letter's middle on the circle's
            else {
                let e = CALayer()
                e.frame = o.bounds
                e.contentsGravity = .center
                e.contentsScale = 2
                e.contents = Chrome.mark(say, "eyeglasses", Copy.Strip.incognito, size: 24, weight: .regular)
                o.addSublayer(e)
            }
            y -= 72
        }
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = .byTruncatingTail
        let f = Tokens.emptyTitle
        let big = NSAttributedString(
            string: title,
            attributes: [
                .font: Tokens.font(f), .kern: f.tracking,
                .foregroundColor: k.withAlphaComponent(Tokens.inkPrimary),
                .paragraphStyle: p,
            ])
        _ = text(CGRect(x: 24, y: y - 28, width: max(W - 48, 8), height: 28), f, k, big)
        t.says = text(CGRect(x: 24, y: y - 52, width: max(W - 48, 8), height: 18), Tokens.body, say, "")
        t.layer.addSublayer(face)
        loaders.append(t)
        dress(t)
        name(t)
        if appearing {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layoutLabel(t)
            CATransaction.commit()
            appear(t)
        }
        return t
    }

    /// Frame 0 of a new window: a placeholder at a free spot (strip "New window · <profile>" for the whole
    /// wait), tile.appear and the flight to it. 150 ms: the sweep and "Opening a new window in Chrome…". 3 s:
    /// "Chrome is slow to answer. Still waiting." At `fail` s with no window: failLoader. demo: no Chrome, no
    /// fail timer.
    @discardableResult func startLoader(
        at spot: CGPoint, profile: String?, incognito: Bool, demo: Bool = false, fail: Double = 12
    ) -> Tile {
        if !demo, let old = asking {
            asking = nil
            loaders.removeAll { $0 === old }
            vanish(old) { self.dropLayers(old) }
        }  // a newer ask wins; the old one goes quietly
        let who = incognito ? Copy.Strip.incognito : profile
        let t = placeholder(
            at: freeSpot(near: spot, among: occupied(), size: spotSize), Copy.Strip.newWindow(who),
            title: who ?? Copy.Strip.newWindow(nil),
            letter: incognito ? nil : profile.flatMap(monogram), incognito: incognito)
        if !demo { asking = t }
        if inside != nil { leaveTile() }
        // the view you asked from: if Chrome says no, the view goes back there (failLoader)
        askedFrom = (t, cam, tileView(t))
        glide(to: tileView(t))
        whileWaiting(0.15, t) {
            self.shimmer(t, for: fail)
            self.say(t, Copy.Strip.opening(self.askedBrowser), from: "")
        }
        whileWaiting(3, t) { self.say(t, Copy.Strip.slow(self.askedBrowser)) }
        if !demo {
            whileWaiting(fail, t) {
                if self.asking === t {
                    log("open: no window in \(Int(fail)) s")
                    self.failLoader(t)
                }
            }
        }
        return t
    }
    /// The browser or web app you asked for a window last.
    var askedBrowser: String { BrowserRegistry.shared.shortName(lastAsk?.browserID ?? chromeID) }
    /// The middle line of a placeholder, at rest only, as note does for the strip. `from`: only if it still says that.
    func say(_ t: Tile, _ s: String, from: String? = nil) {
        guard loaders.contains(where: { $0 === t }) else { return }  // the window came: its face is not written on
        if let from, t.says?.string as? String != from { return }
        if fly != nil || steering != nil || drag != nil {
            let now = t.says?.string as? String
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak t] in
                guard let self, let t, !Tile.quitting else { return }
                self.say(t, s, from: now)
            }
        }
        t.says?.string = s
    }
    /// The sweep: an accent gradient 0.3 of the tile wide runs left to right every 1.2 s on the progress track,
    /// as Chrome shows progress. One gradient, drawn once; only its position moves, in the render server, for
    /// the wait only (`for` seconds), then it rests left of the tile (clipped). Reduce Motion: none, the track
    /// alone.
    func shimmer(_ t: Tile, for s: Double) {
        guard !calm, t.shimmer == nil else { return }
        let g = sweep(t.layer.bounds.width, height: 2, for: s)
        g.position.y = t.layer.bounds.height - 76  // on the track, 75 to 77 from the top
        t.layer.addSublayer(g)
        t.shimmer = g
    }
    private func sweep(_ w: CGFloat, height: CGFloat, for s: Double) -> CALayer {
        let g = CAGradientLayer()
        let period = Tokens.Skeleton.sweepPeriod
        g.colors = [0, Tokens.Skeleton.sweep, 0].map { Tokens.accent.withAlphaComponent($0).cgColor }
        g.startPoint = CGPoint(x: 0, y: 0.5)
        g.endPoint = CGPoint(x: 1, y: 0.5)
        g.actions = Chrome.still("position", "bounds")
        g.bounds = CGRect(x: 0, y: 0, width: w * 0.3, height: height)
        g.position.x = -w * 0.15
        let a = CABasicAnimation(keyPath: "position.x")
        a.fromValue = -w * 0.15
        a.toValue = w * 1.15
        a.duration = period
        a.repeatCount = Float((s / period).rounded(.up))
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        g.add(a, forKey: "band")
        return g
    }
    func stopShimmer(_ t: Tile) {
        t.shimmer?.removeFromSuperlayer()
        t.shimmer = nil
    }
    func dropFace(_ t: Tile) {
        var l = t.says?.superlayer
        if let up = l?.superlayer, up !== t.layer { l = up }
        l?.removeFromSuperlayer()
        t.says = nil
        t.sneak?.removeFromSuperlayer()
        t.sneak = nil
    }  // a moved-out card stands in a layer of its own (openMark)

    /// 12 s, or Chrome refused: the shimmer stops, the tile shakes (3 times, 6 points, 300 ms), closes
    /// (tile.close) and the toast offers Try Again. The ask ends with it: pendingSpot goes, so a late Chrome
    /// window is not moved or taken. Only this placeholder's ask ends: an older ask's late failure leaves a
    /// newer ask alone.
    func failLoader(_ t: Tile?, demo: Bool = false) {
        guard let t, loaders.contains(where: { $0 === t }) else { return }
        if asking === t {
            asking = nil
            pendingSpot = nil
        }
        loaders.removeAll { $0 === t }
        stopShimmer(t)
        if !calm {
            let k = CAKeyframeAnimation(keyPath: "position.x")
            let d = 6 / cam.scale
            k.values = [0, -d, d, -d, d, -d, d, 0]
            k.isAdditive = true
            k.duration = 0.3
            for l in [t.layer, t.shadow, t.strip] { l.add(k, forKey: "shake") }
        }
        vanish(t, delay: calm ? 0 : 0.3) { self.dropLayers(t) }
        viewBack(t, after: (calm ? 0 : 0.3) + Tokens.tileClose)
        let ask = lastAsk
        showToast(Copy.Toast.notOpened(askedBrowser), action: Copy.Toast.tryAgain) { [weak self] in
            if demo { return log("loader-demo: Try Again pressed (demo: no window is asked for)") }
            if let a = ask {
                if let u = a.app {
                    self?.openApp(u, at: a.spot)
                } else {
                    self?.openWindow(
                        browserID: a.browserID, profile: a.profile, incognito: a.incognito, at: a.spot)
                }
            }
        }
        log("open: the placeholder failed, shake, close, toast\(demo ? " (demo)" : "")")
    }
    /// A placeholder went with no window in its place: the view goes back to where you asked from, after the
    /// close, unless you moved it since (it is not on the placeholder's view now, within a point: Camera.near).
    func viewBack(_ t: Tile, after s: Double) {
        guard let a = askedFrom, a.tile === t else { return }
        askedFrom = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
            guard let self, !Tile.quitting else { return }
            if self.fly == nil, self.steering == nil, self.modal == nil, self.cam.near(a.to) {
                self.glide(to: a.from)
                log("open: no window came, the view goes back to where you asked from")
            }
        }
    }
    /// The real window takes the placeholder's place: same spot, same size, same stack tilt/z-order, nothing
    /// jumps. The face, sneak, waking veil and the light move over and stay until `finishWaking`.
    func takeOver(_ ph: Tile, by t: Tile) {
        if asking === ph { asking = nil }
        if askedFrom?.tile === ph { askedFrom = nil }  // a window is there now: the view stays on it
        if launchPill?.ids.remove(ph.expect) != nil { launchPill?.ids.insert(t.id) }  // another number after a restart
        let phKey = ObjectIdentifier(ph)
        let wasWaking = wakingTiles.remove(phKey) != nil
        let phFit = savedLoaderFitted.removeValue(forKey: phKey)
        let wasPrioritized = launchRingTile === ph
        savedLoaderHidden.remove(phKey)
        loaders.removeAll { $0 === ph }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if ph.shadow.superlayer === world {
            world.insertSublayer(t.shadow, above: ph.shadow)
            world.insertSublayer(t.layer, above: ph.layer)
            world.insertSublayer(t.strip, above: ph.strip)
            invalidateZOrder()
        }
        if ph.tilt != 0 {
            t.tilt = ph.tilt
            let rot = CATransform3DMakeRotation(ph.tilt * .pi / 180, 0, 0, 1)
            t.layer.transform = rot
            t.shadow.transform = rot
        }
        if let phFit { fitted[t.id] = phFit }
        t.layer.isHidden = ph.layer.isHidden
        t.shadow.isHidden = ph.shadow.isHidden
        t.strip.isHidden = ph.strip.isHidden
        if let f = ph.says?.superlayer {
            if ph.card == .zero {
                t.layer.addSublayer(f)
            } else {
                let hold = CALayer()
                hold.addSublayer(f)
                t.layer.addSublayer(hold)
            }
            t.says = ph.says
        }
        if let s = ph.shimmer {
            t.layer.addSublayer(s)
            t.shimmer = s
            ph.shimmer = nil
        }
        if let s = ph.sneak {
            s.zPosition = 1
            t.layer.addSublayer(s)
            t.sneak = s
            fitSneak(t)
        }
        if let v = ph.veil {
            v.zPosition = 2
            t.layer.addSublayer(v)
            t.veil = v
            v.frame = t.layer.bounds
            ph.veil = nil
        }
        if wasWaking { wakingTiles.insert(ObjectIdentifier(t)) }
        if wasPrioritized {
            launchRingTile = t
            world.insertSublayer(launchRing, above: t.layer)
        }
        dropLayers(ph)
        if wasWaking {
            paintCap(t)
            layoutLabel(t)
        }
        CATransaction.commit()
        t.unveil = true
        if isConcealed(t) { dropFace(t) }  // the glass is on already (addTile), and the face would shine through
        log("new: window \(t.id) took over its placeholder")
    }
    /// The first picture of a tile that took over a placeholder crossfades cleanly over its sneak/face (180 ms),
    /// lifts the waking veil, and stops any new-window sweep. A stale tile with a picture again
    /// is live. In tick, once per tile, called right after `show(t, surface)` populates `t.layer.contents`.
    func firstPicture(_ t: Tile) {
        if t.unveil || isWaking(t) {
            t.unveil = false
            if !isWaking(t) { stopShimmer(t) }
            finishWaking(t, animated: true)
        }
        if t.frost != nil { liftFrost(t) }  // you show it again, and it is live under the frost
        if t.paused == .stale, !t.forced {
            setPaused(t, nil)
            log("paused: window \(t.id) has pictures again")
        }
    }

    /// Post-fullscreen launch entry hook: pre-warms off-Space browser AX handles inside the 1.5 s wait before
    /// `makeStage()` and kicks off deferred launch `sneakPictures()` cleanly after fullscreen finishes.
    func onLaunchFullScreenEntered() {
        if !seeded || !loaders.isEmpty {
            prewarmOtherDesktopWindows()
        }
        if launchSneakDeferred {
            launchSneakDeferred = false
            sneakPictures()
        }
    }

    private func prewarmOtherDesktopWindows() {
        guard granted, !hooks, !Tile.quitting, !outOfSight, !systemAsleep else { return }
        let wantIDs = Set(loaders.map(\.expect).filter { $0 != 0 })
        DispatchQueue.global(qos: .utility).async { [weak self] in
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { c, _ in
                guard let c else { return }
                let apps = NSWorkspace.shared.runningApplications.filter(isChromiumApp)
                let pids = Set(apps.map(\.processIdentifier))
                guard !pids.isEmpty else { return }
                var axKnown = Set<CGWindowID>()
                for p in pids { axKnown.formUnion(axMap(p).keys) }
                var elsewhere: [pid_t: Set<CGWindowID>] = [:]
                for w in c.windows where w.windowLayer == 0 && w.frame.height > 300 {
                    guard let pid = w.owningApplication?.processID, pids.contains(pid),
                        !axKnown.contains(w.windowID),
                        wantIDs.isEmpty || wantIDs.contains(w.windowID) || w.title?.isEmpty == false
                    else { continue }
                    elsewhere[pid, default: []].insert(w.windowID)
                }
                guard !elsewhere.isEmpty else { return }
                _ = otherDesktopWindowsAsync(elsewhere) { [weak self] in
                    DispatchQueue.main.async {
                        guard let self, !Tile.quitting else { return }
                        self.lookDue = true
                        if !self.places.isEmpty, !self.refreshing { self.refresh() }
                    }
                }
            }
        }
    }

    /// Launch: a picture of each window over its placeholder, a moment after the start. Visible waking
    /// placeholders are captured first (up to 12 per batch, chaining a follow-up at +0.35 s if >12 visible
    /// waking placeholders remain, capped at 24 accepted captures total), plus bounded +0.7 s retries for windows
    /// still leaving Stage Manager.
    /// strip: this launch turned Stage Manager off (or recovered a prior Stage Manager run). Honor >= 0.45 s since
    /// launch so WindowManager finishes dismissing 3D perspective thumbnails before capturing, reject any skewed-corner
    /// capture, and never count skipped windows against the 24-capture budget.
    /// Pure gate for launch `sneakPictures`: requires visibility, unlocked/active session, Space/gesture quiet
    /// (`>= 0.5 s` / `>= 1.5 s`), and no imminent virtual-stage creation collision.
    static func sneakPicturesDelay(
        now: Double, lastSpaceChangeAt: Double, lastFingersAt: Double,
        hasStage: Bool, deferredForFullScreen: Bool, stageLaunchRemaining: Double
    ) -> Double? {
        // Never overlap SCScreenshotManager with an imminent launch makeStage() call.
        if !hasStage, deferredForFullScreen, stageLaunchRemaining < 0.25 { return nil }
        let spaceWait = max(0, 0.5 - (now - lastSpaceChangeAt))
        let fingerWait = max(0, 1.5 - (now - lastFingersAt))
        // Windowed launch starts makeStage() right after showSaved(); wait for stage creation to settle first.
        let stageWait = !hasStage && !deferredForFullScreen ? max(0.35, stageLaunchRemaining) : 0
        return max(spaceWait, fingerWait, stageWait)
    }

    private func sneakPictures(
        again: Bool = false, pass: Int = 0, taken: Int = 0, left: Int = 0, settled: Bool = false
    ) {
        guard !hooks, !Tile.quitting, !systemAsleep, !sessionInactive, !lidAway, !isLockedOrSaver, !screenLocked(),
            !outOfSight, CGPreflightScreenCaptureAccess(), taken < 24
        else { return }
        let now = CACurrentMediaTime()
        guard
            let gateDelay = Self.sneakPicturesDelay(
                now: now, lastSpaceChangeAt: Tile.lastSpaceChangeAt, lastFingersAt: fingersAt,
                hasStage: !stages.isEmpty, deferredForFullScreen: AppDelegate.deferStageForFullScreenLaunch,
                stageLaunchRemaining: DisplayGate.remainingForStageLaunch(at: now))
        else {
            if pass < 3, !sneakDue(limit: 1).isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.sneakPictures(
                        again: true, pass: pass + 1, taken: taken, left: max(left, 1), settled: true)
                }
            }
            return
        }
        let strip =
            (NSApp.delegate as? AppDelegate)?.switchedStageManager == true
            || UserDefaults.standard.bool(forKey: "stageManagerWasOn")
        let stripWait =
            (!again && pass == 0 && !settled && strip) ? max(0, 0.45 - Date().timeIntervalSince(started)) : 0
        let totalWait = max(gateDelay, stripWait)
        if totalWait > 0.01 {
            DispatchQueue.main.asyncAfter(deadline: .now() + totalWait + 0.02) { [weak self] in
                self?.sneakPictures(
                    again: again, pass: pass, taken: taken, left: left, settled: settled || stripWait <= 0.01)
            }
            return
        }
        let room = min(12, 24 - taken)
        let due = sneakDue(limit: room).map {
            (id: $0.expect, tile: $0, drawSize: $0.layer.bounds.size, winSize: $0.size)
        }
        guard !due.isEmpty else { return }
        let t0 = CACurrentMediaTime()
        let px = cam.scale * (window?.backingScaleFactor ?? 2)
        let retries = strip ? 4 : 1
        let more = again ? left : retries
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { [weak self] c, _ in
            guard let self, !Tile.quitting else { return }
            var jobs: [(id: CGWindowID, tile: Tile, win: SCWindow, cfg: SCStreamConfiguration)] = []
            for d in due {
                // the number may be another app's window by now
                guard let w = c?.windows.first(where: { $0.windowID == d.id }), !onShelf(w.frame.size),
                    let app = w.owningApplication?.bundleIdentifier,
                    BrowserRegistry.shared.isBrowserEnabled(BrowserRegistry.shared.hostBrowser(of: app) ?? app)
                else {
                    log("launch: window \(d.id) is on the shelf, gone or not a browser's")
                    continue
                }
                // Check live AX size (including cached off-Space AX handles). When own == nil, rely on !onShelf and
                // !looksSkewed instead of comparing desktop window bounds against the saved stage size d.winSize.
                let own = axWindow(
                    d.id, pid: w.owningApplication?.processID ?? 0, known: cachedOtherDesktopWindow(d.id)
                ).flatMap(axFrame)?.size
                let liveSize = liveFrame(d.id)?.size
                guard
                    !drawnSmall(w.frame.size, own: own),
                    liveSize.map({ !drawnSmall($0, own: own) }) ?? true
                else {
                    log(
                        "launch: window \(d.id) is still a Stage Manager thumbnail, \(Int(w.frame.width))x\(Int(w.frame.height)) of \(Int(own?.width ?? 0))x\(Int(own?.height ?? 0)) points"
                    )
                    continue
                }
                let k = min(2, max(d.drawSize.width / w.frame.width, d.drawSize.height / w.frame.height) * px)
                let cfg = SCStreamConfiguration()
                cfg.width = max(8, Int((w.frame.width * k).rounded()))
                cfg.height = max(8, Int((w.frame.height * k).rounded()))
                cfg.showsCursor = false
                cfg.ignoreShadowsSingleWindow = true
                cfg.backgroundColor = CGColor.clear
                jobs.append((d.id, d.tile, w, cfg))
            }
            // Bound concurrent SCScreenshotManager IPCs to <= 2 in flight so WindowServer never sees a 12-way burst.
            DispatchQueue.main.async { [weak self] in
                guard let self, !Tile.quitting else { return }
                var nextIdx = 0
                var inFlight = 0
                var accepted = 0
                func finishBatch() {
                    guard !Tile.quitting else { return }
                    let nextTaken = taken + accepted
                    guard nextTaken < 24 else { return }
                    let remainingVisible = self.loaders.contains {
                        $0.expect != 0 && $0.sneak == nil && !$0.layer.isHidden && !self.isConcealed($0)
                            && !self.savedLoaderHidden.contains(ObjectIdentifier($0))
                            && self.cam.toView($0.layer.frame).intersects(self.bounds)
                    }
                    if pass == 0, remainingVisible, accepted > 0 {
                        let nextLeft = accepted == due.count ? retries : max(more - 1, 0)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                            self?.sneakPictures(
                                again: accepted < due.count, pass: 1, taken: nextTaken, left: nextLeft, settled: true)
                        }
                    } else if more > 0, !self.sneakDue(limit: 1).isEmpty {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                            self?.sneakPictures(
                                again: true, pass: 2, taken: nextTaken, left: more - 1, settled: true)
                        }
                    }
                }
                func pump() {
                    while inFlight < 2, nextIdx < jobs.count {
                        let capNow = CACurrentMediaTime()
                        if Tile.quitting || self.systemAsleep || self.sessionInactive || self.lidAway
                            || self.isLockedOrSaver || self.outOfSight
                            || capNow - Tile.lastSpaceChangeAt < 0.5 || capNow - fingersAt < 1.5
                            || (self.stages.isEmpty && AppDelegate.deferStageForFullScreenLaunch
                                && DisplayGate.remainingForStageLaunch(at: capNow) < 0.25)
                        {
                            nextIdx = jobs.count
                            break
                        }
                        let job = jobs[nextIdx]
                        nextIdx += 1
                        guard self.loaders.contains(where: { $0 === job.tile }), job.tile.sneak == nil else {
                            continue
                        }
                        inFlight += 1
                        SCScreenshotManager.captureImage(
                            contentFilter: SCContentFilter(desktopIndependentWindow: job.win), configuration: job.cfg
                        ) { [weak self] img, err in
                            let valid = img.flatMap { !looksSkewed($0) ? $0 : nil }
                            if img == nil {
                                log("launch: no picture of window \(job.id): \(err?.localizedDescription ?? "?")")
                            } else if valid == nil {
                                log("launch: window \(job.id) preview is still skewed, retrying")
                            }
                            DispatchQueue.main.async {
                                guard let self else { return }
                                if let valid, !Tile.quitting, self.loaders.contains(where: { $0 === job.tile }),
                                    job.tile.sneak == nil
                                {
                                    self.sneak(valid, over: job.tile)
                                    accepted += 1
                                    log(
                                        "launch: window \(job.id) shown after \(Int((CACurrentMediaTime() - t0) * 1000)) ms"
                                    )
                                }
                                inFlight -= 1
                                pump()
                            }
                        }
                    }
                    if inFlight == 0, nextIdx >= jobs.count { finishBatch() }
                }
                pump()
            }
        }
    }
    /// Up to `limit` (default 12) launch placeholders lacking a sneak preview; visible waking ones first.
    func sneakDue(limit: Int = 12) -> [Tile] {
        let visible = { (t: Tile) in
            !t.layer.isHidden && !self.savedLoaderHidden.contains(ObjectIdentifier(t))
                && self.cam.toView(t.layer.frame).intersects(self.bounds)
        }
        let all = loaders.filter { $0.expect != 0 && $0.sneak == nil && !$0.layer.isHidden && !isConcealed($0) }
        return Array((all.filter(visible) + all.filter { !visible($0) }).prefix(limit))
    }
    /// Cut to fill the tile from its top left, never stretched: the window may have had another shape on your desktop.
    func sneak(_ img: CGImage, over t: Tile) {
        let l = CALayer()
        l.contents = img
        l.cornerRadius = t.layer.cornerRadius
        l.cornerCurve = .continuous
        l.masksToBounds = true
        l.zPosition = 1
        l.staysSharpWhenSmaller()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        t.layer.addSublayer(l)
        t.sneak = l
        fitSneak(t)
        if let v = t.veil {
            v.zPosition = 2
            if isWaking(t), t.paused == nil { v.opacity = 0.04 }
        }
        CATransaction.commit()
        if !calm {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0
            a.duration = 0.12
            a.timingFunction = easeOut
            l.add(a, forKey: "sneak")
        }
    }

    /// Each time the tile takes another size: the real window's is often not the saved one, and the part cut for the
    /// old size was stretched over the new one.
    func fitSneak(_ t: Tile) {
        guard let l = t.sneak, let p = asCGImage(l.contents) else { return }
        l.frame = t.layer.bounds
        l.cornerRadius = t.layer.cornerRadius
        l.contentsRect = fillPart(CGSize(width: p.width, height: p.height), into: l.bounds.size)
    }

    /// Pre-applies saved `piles` and `splits` onto launch `loaders` on Frame 0 so stacks and split pairs appear
    /// tucked, tilted, badged, and side-by-side before the live windows arrive — zero collapse/jump at `settlePiles()`.
    func laySavedLoaderPiles() {
        let byID = Dictionary(uniqueKeysWithValues: loaders.filter { $0.expect != 0 }.map { ($0.expect, $0) })
        guard !byID.isEmpty, !piles.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let step = pileOffset(cam.scale)
        pileStep = step
        savedLoaderHidden.removeAll()
        savedLoaderFitted.removeAll()
        // Collect top-level non-under loader IDs so pileSnug checks only top cards & loose tiles.
        var underIDs = Set<CGWindowID>()
        for p in piles {
            let sp = splits.first { $0.pile == p }
            guard sp == nil else { continue }
            let c = p.compactMap { byID[$0] }
            if c.count > 1 { for m in c.dropFirst() { underIDs.insert(m.expect) } }
        }
        let stripH = CanvasView.header / max(cam.scale, 0.01)
        for p in piles {
            let c = p.compactMap { byID[$0] }
            guard c.count > 1 else { continue }
            if let sp = splits.first(where: { $0.pile == p }), let l = byID[sp.left], let r = byID[sp.right] {
                let lSize = l.size
                let rSize = r.size
                let z = l.zoom
                let rAt = CGPoint(
                    x: l.layer.position.x + (lSize.width / 2 + SplitSeamView.seamWidth + rSize.width / 2) * z,
                    y: l.layer.position.y + (lSize.height - rSize.height) / 2 * z)
                setSize(r, zoom: z, centre: rAt)
                r.tilt = 0
                r.layer.transform = CATransform3DIdentity
                r.shadow.transform = CATransform3DIdentity
                for card in [l, r] where card.shadow.superlayer === world { world.addSublayer(card.shadow) }
                // Keep all card layers below all strips so l.opener (inside l.strip) clears the right half.
                for card in [r, l] where card.layer.superlayer === world { world.addSublayer(card.layer) }
                for card in [r, l] {
                    if card.strip.superlayer === world { world.addSublayer(card.strip) }
                    card.strip.isHidden = false
                    card.layer.isHidden = false
                    card.shadow.isHidden = false
                }
                opener(c[0], 0)
                continue
            }
            let tl = c[0].layer
            let top = CGRect(
                x: tl.position.x - tl.bounds.width / 2, y: tl.position.y - tl.bounds.height / 2,
                width: tl.bounds.width, height: tl.bounds.height)
            let own = c.map { CGSize(width: $0.size.width * $0.zoom, height: $0.size.height * $0.zoom) }
            let sizes = [top.size] + own.dropFirst()
            let others = loaders.filter { t in
                !c.contains { $0 === t } && !underIDs.contains(t.expect)
            }.map { t -> CGRect in
                var f = t.layer.frame
                f.size.height += stripH
                return f
            }
            let snug = pileSnug(top, reach: pileReach(sizes, step: step), others: others)
            for (d, m) in c.enumerated().dropFirst() {
                let q = pileCard(d, own[d], under: top.size, step: step, snug: snug)
                let at = CGPoint(x: top.midX + q.offset.x, y: top.midY + q.offset.y)
                let ownZ = m.zoom
                let fitZ = ownZ * q.fit
                setSize(m, zoom: fitZ, centre: at)
                if ownZ != m.zoom { savedLoaderFitted[ObjectIdentifier(m)] = (own: ownZ, fit: m.zoom) }
                m.tilt = q.degrees
                let rot = CATransform3DMakeRotation(q.degrees * .pi / 180, 0, 0, 1)
                m.layer.transform = rot
                m.shadow.transform = rot
                tuck(m, under: c[d - 1])
                savedLoaderHidden.insert(ObjectIdentifier(m))
                m.strip.isHidden = true
                let hide = d > 3
                m.layer.isHidden = hide
                m.shadow.isHidden = hide
            }
            badge(c[0], c.count)
            opener(c[0], c.count)
        }
        CATransaction.commit()
    }

    /// The size a window had when this app last ran, no larger than it may be now. A half of a split is as high as
    /// your screen, any other window fits under its title (resizeWindow). Cut to that height, a half came back 43
    /// points short, and grew after the view had landed on its split the first time you opened it.
    func savedSize(_ p: [Double], of id: CGWindowID) -> CGSize {
        let cap = splits.contains { $0.has(id) } ? CanvasView.tileSize : CanvasView.workSize
        return p.count > 5 ? CGSize(width: min(p[4], cap.width), height: min(p[5], cap.height)) : CanvasView.workSize
    }

    /// True when an incoming window with the same numeric `CGWindowID` is compatible with the saved metadata.
    /// After a Mac reboot, window numbers reset and a completely different browser, incognito state, or same-browser
    /// domain/title window can reuse an old ID; rejecting mismatches routes them through `rebootHeirMap`.
    func savedPlaceCompatible(key: String, bundleID: String?, incognito: Bool, title: String? = nil) -> Bool {
        guard savedPlaces[key] != nil else { return false }
        guard let meta = launchMeta[key] else { return true }
        if meta.incognito != incognito { return false }
        if let sb = meta.bundleID, !sb.isEmpty, let lb = bundleID, !lb.isEmpty, sb != lb { return false }
        if !incognito, let raw = title, !raw.isEmpty {
            let savedDom = meta.domain ?? normalizedDomain(from: tileTitles[key] ?? "")
            let incomingDom = normalizedDomain(from: raw)
            if let sd = savedDom, let id = incomingDom, sd != id {
                return false
            }
            if savedDom == nil || incomingDom == nil {
                let savedToks = Set(meta.titleTokens ?? titleTokens(from: tileTitles[key] ?? ""))
                let incomingToks = Set(titleTokens(from: raw))
                if savedToks.count >= 2 && incomingToks.count >= 2 && savedToks.isDisjoint(with: incomingToks) {
                    return false
                }
            }
        }
        return true
    }

    /// Deterministically matches returning windows whose `CGWindowID` changed across a Mac restart to saved
    /// layout keys using `(bundleID, profile, normalized domain/title)` fingerprints from `Scenes.swift`.
    /// Each saved slot is assigned at most once, preventing duplicate slots after reboot.
    func rebootHeirMap(
        candidates: [(
            id: CGWindowID, bundleID: String?, appName: String?, profile: String?, incognito: Bool,
            title: String
        )],
        excludingLiveIDs liveIDs: Set<CGWindowID>
    ) -> [CGWindowID: String] {
        guard !candidates.isEmpty else { return [:] }
        let waiting = launchWaiting().sorted()
        guard !waiting.isEmpty else { return [:] }
        let saved: [(key: String, fingerprint: TileFingerprint)] = waiting.compactMap { k in
            guard savedPlaces[k] != nil, CGWindowID(k).map({ !liveIDs.contains($0) }) != false else { return nil }
            let meta = launchMeta[k]
            let isPriv = meta?.incognito == true
            let rawTitle = isPriv ? "" : (tileTitles[k] ?? "")
            let dom = isPriv ? nil : (meta?.domain ?? normalizedDomain(from: rawTitle))
            let toks = isPriv ? [] : (meta?.titleTokens ?? titleTokens(from: rawTitle))
            let fp = TileFingerprint(
                lastWindowID: CGWindowID(k) ?? 0,
                appName: meta?.appName,
                profile: isPriv ? nil : meta?.profile,
                domain: dom,
                customName: tileNames[k],
                titleTokens: toks,
                incognito: isPriv,
                bundleID: meta?.bundleID)
            return (key: k, fingerprint: fp)
        }
        guard !saved.isEmpty else { return [:] }
        let incoming: [(id: CGWindowID, fingerprint: TileFingerprint)] = candidates.map { c in
            let rawTitle = c.incognito ? "" : c.title
            let dom =
                c.incognito ? nil : (normalizedDomain(from: rawTitle) ?? c.appName.flatMap(normalizedDomain(from:)))
            let fp = TileFingerprint(
                lastWindowID: c.id,
                appName: c.appName,
                profile: c.incognito ? nil : c.profile,
                domain: dom,
                customName: nil,
                titleTokens: c.incognito ? [] : titleTokens(from: rawTitle),
                incognito: c.incognito,
                bundleID: c.bundleID)
            return (id: c.id, fingerprint: fp)
        }
        return matchSavedWindowKeys(saved: saved, incoming: incoming, minScore: 35)
    }

    /// Launch: every saved tile shows at once as a placeholder at its exact saved geometry, colour, stack/split
    /// layout, and strip metadata with a single unified 160 ms launch reveal and calm waking state. 8 s with no
    /// window: "No longer open" (Copy.Strip.notFound), then it fades after 2 s.
    func showSaved() {
        // tiles from earlier runs: the first-tile ring is long past
        if !savedPlaces.isEmpty { UserDefaults.standard.set(true, forKey: "firstTile") }
        launchIDs = Set(savedPlaces.keys)
        savedAt = Date()  // savePlaces keeps these until each is seen, or 60 s (row 2 of review code-3)
        for (k, p) in savedPlaces where p.count >= 2 {
            guard let id = CGWindowID(k),
                let name = tileNames[k] ?? (concealed.contains(k) ? Copy.Strip.hiddenTitle : tileTitles[k])
            else { continue }
            let savedZoom: CGFloat = p.count > 5 ? CGFloat(p[3]) : 1
            let meta = launchMeta[k]
            let t = placeholder(
                at: CGPoint(x: p[0], y: p[1]), name, title: name,
                letter: meta?.incognito == true ? nil : meta?.profile.flatMap(monogram),
                incognito: meta?.incognito == true, size: savedSize(p, of: id), zoom: savedZoom,
                appearing: false,
                expect: id, meta: meta)
            whileWaiting(8, t) { [weak self, weak t] in
                guard let self, let t else { return }
                if self.chrome != nil {
                    self.note(t, Copy.Strip.notFound)
                    self.say(t, Copy.Strip.notFound)
                }  // no Chrome yet: the state card says so, the window is not gone
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak t] in
                    guard let self, let t, !Tile.quitting, self.loaders.contains(where: { $0 === t }) else { return }
                    self.loaders.removeAll { $0 === t }
                    self.vanish(t) { [weak self] in self?.dropLayers(t) }
                    log("launch: window \(id) not found, its placeholder went")
                    // When the last saved placeholder expires and the restored camera points at empty space, fit live tiles into view.
                    if self.loaders.isEmpty, self.viewHome == nil, self.drag == nil, self.fly == nil,
                        self.focus == nil, !self.tiles.isEmpty
                    {
                        let v = self.cam
                        let visibleFrames = self.tiles.values.filter { !$0.closing }.map { v.toView($0.layer.frame) }
                        if !hasVisibleTile(frames: visibleFrames, view: self.bounds),
                            let all = self.fanView() ?? self.allWindows()
                        {
                            log("launch: saved view held no live windows, fitting all windows")
                            self.glide(to: all)
                        }
                    }
                }
            }
        }
        guard !loaders.isEmpty else { return }
        defer {
            // Defer launch sneak captures until after full-screen entry finishes so SCScreenshotManager never
            // collides with the fullscreen transition or overlaps makeStage().
            if AppDelegate.deferStageForFullScreenLaunch {
                launchSneakDeferred = true
            } else {
                sneakPictures()
            }
        }
        // First mark hidden under-cards (d > 3) so initial launchView() frames only visible cards, then lay
        // saved stacks & splits at the true cam.scale, re-frame once if no savedView was present, and finish
        // with one clean layoutStrip + layoutLabel + paintEdge + waking pass before the unified reveal.
        if !piles.isEmpty {
            let byID = Dictionary(uniqueKeysWithValues: loaders.map { ($0.expect, $0) })
            for p in piles where !splits.contains(where: { $0.pile == p }) {
                let c = p.compactMap { byID[$0] }
                if c.count > 1 {
                    for (d, m) in c.enumerated().dropFirst() {
                        savedLoaderHidden.insert(ObjectIdentifier(m))
                        if d > 3 {
                            m.layer.isHidden = true
                            m.shadow.isHidden = true
                        }
                    }
                }
            }
        }
        launchView()
        let scale0 = cam.scale
        laySavedLoaderPiles()
        launchView()
        if pileOffset(cam.scale) != pileOffset(scale0) { laySavedLoaderPiles() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for t in loaders {
            if isConcealed(t) {
                dropFace(t)  // else the skeleton shines through the glass
                frost(t)
            } else {
                setWaking(t, true)
            }
            paintEdge(t)
            layoutStrip(t)
            layoutLabel(t, moving: false)
        }
        if !calm {
            let dur = Tokens.launchReveal
            for t in loaders where !t.layer.isHidden {
                let lAnim = CABasicAnimation(keyPath: "opacity")
                lAnim.fromValue = 0
                lAnim.toValue = t.layer.opacity
                lAnim.duration = dur
                lAnim.timingFunction = easeOut
                t.layer.add(lAnim, forKey: "launchReveal")
                if !t.shadow.isHidden {
                    let sAnim = CABasicAnimation(keyPath: "opacity")
                    sAnim.fromValue = 0
                    sAnim.toValue = t.shadow.opacity
                    sAnim.duration = dur
                    sAnim.timingFunction = easeOut
                    t.shadow.add(sAnim, forKey: "launchReveal")
                }
                if !t.strip.isHidden, t.strip.opacity > 0 {
                    let stAnim = CABasicAnimation(keyPath: "opacity")
                    stAnim.fromValue = 0
                    stAnim.toValue = t.strip.opacity
                    stAnim.duration = dur
                    stAnim.timingFunction = easeOut
                    t.strip.add(stAnim, forKey: "launchReveal")
                }
            }
        }
        CATransaction.commit()
        let seen = loaders.filter { !$0.layer.isHidden && cam.toView($0.layer.frame).intersects(bounds) }.count
        startLaunchPill()  // LaunchPill.swift
        log("launch: \(loaders.count) placeholders at their saved places, \(seen) in view at \(Int(cam.scale * 100))%")
    }

    /// Optimistic close: the tile goes at once (tile.close). If its window is still there after 1.5 s (Chrome
    /// asks "Leave site?"), it comes back with the keyboard and says why.
    func closeLook(_ t: Tile, pressed: Bool = true) {
        guard !t.closing else { return }
        t.closing = true
        // Always release the pointer and direct presenter immediately when the active tile closes
        // (including tab merge-back or Cmd-W when sibling tiles remain visible) so neither can strand.
        if inside === t { leaveTile(why: "closed") }
        if directTile === t { endDirect(keep: false) }
        if hovered === t { hover(nil) }
        if nearShaded?.id == t.id { hideNearShade() }
        vanish(t, extra: focus === t ? [ring] : [])
        if pressed { closeCheck(t) }
        let v = fly?.to ?? steering?.to ?? cam
        let rest = tiles.values.filter { !$0.closing }
        if viewHome == nil, drag == nil, window?.isOnActiveSpace == true,
            leavesBlank(v.toView(t.layer.frame), others: rest.map { v.toView($0.layer.frame) }, view: bounds),
            let all = fanView() ?? allWindows()
        {
            log("close: window \(t.id) filled the view, to all windows")
            if let f = full, f.id == t.id {
                t.fullWas = f.was
                full = nil
                dwellAt = 0
                hideHead()
            }  // no order for its old size: it closes (closeCheck gives it back to one that stays)
            // else the keys go to Chrome's next window, which you do not see
            if familyFront { NSApp.activate(ignoringOtherApps: true) }
            focus = nil
            glide(to: all)  // nil: its end (refresh) does not send the view into the next window
        }
    }
    private static var closeCheckPending: [ObjectIdentifier: [CGWindowID: (look: Int, dueAt: Double)]] = [:]
    private static var closeCheckArmed = Set<ObjectIdentifier>()

    /// A busy Chrome (13 windows, heavy tabs) closed the window after 1.5 s, and the tile came back as a ghost,
    /// flew in, and went again. So the window server is asked off the main thread in one batched query across all
    /// closing tiles: a window that is gone waits for the window list; one still there is asked again at 3 s, then
    /// the tile comes back. With 56 windows closed at once, Chrome takes a window off the screen and drops it
    /// seconds later; 31 of those tiles came back and the view flew to each. A window that asks is on the screen;
    /// one on no screen is asked for up to 12 s.
    func closeCheck(_ t: Tile, look: Int = 1) {
        let key = ObjectIdentifier(self)
        let dueAt = CACurrentMediaTime() + 1.5
        var pending = Self.closeCheckPending[key] ?? [:]
        pending[t.id] = (look: look, dueAt: dueAt)
        Self.closeCheckPending[key] = pending
        scheduleCloseCheckBatch()
    }

    private func scheduleCloseCheckBatch() {
        let key = ObjectIdentifier(self)
        guard !Self.closeCheckArmed.contains(key), let pending = Self.closeCheckPending[key], !pending.isEmpty else {
            return
        }
        Self.closeCheckArmed.insert(key)
        let earliest = pending.values.map(\.dueAt).min() ?? CACurrentMediaTime()
        let delay = max(0.02, earliest - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            Self.closeCheckArmed.remove(key)
            guard let self, !Tile.quitting else {
                Self.closeCheckPending.removeValue(forKey: key)
                return
            }
            let now = CACurrentMediaTime()
            var pending = Self.closeCheckPending[key] ?? [:]
            var due: [(id: CGWindowID, look: Int)] = []
            for (id, entry) in pending {
                guard let t = self.tiles[id], t.closing else {
                    pending.removeValue(forKey: id)
                    continue
                }
                if entry.dueAt <= now + 0.05 {
                    due.append((id: id, look: entry.look))
                    pending.removeValue(forKey: id)
                }
            }
            Self.closeCheckPending[key] = pending.isEmpty ? nil : pending
            if !pending.isEmpty { self.scheduleCloseCheckBatch() }
            guard !due.isEmpty else { return }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var status: [CGWindowID: (exists: Bool, onScreen: Bool)] = Dictionary(minimumCapacity: due.count)
                if due.count == 1 {
                    let id = due[0].id
                    let row = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
                    let exists = row.flatMap(wsFrame) != nil
                    let onscreen = (row?[kCGWindowIsOnscreen as String] as? Bool) == true
                    status[id] = (exists, onscreen)
                } else {
                    let list = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
                    let wanted = Set(due.map(\.id))
                    for row in list {
                        guard let id = row[kCGWindowNumber as String] as? CGWindowID, wanted.contains(id) else {
                            continue
                        }
                        let exists = wsFrame(row) != nil
                        let onscreen = (row[kCGWindowIsOnscreen as String] as? Bool) == true
                        status[id] = (exists, onscreen)
                    }
                }
                DispatchQueue.main.async {
                    guard let self, !Tile.quitting else { return }
                    var needsRefresh = false
                    for item in due {
                        guard let t = self.tiles[item.id], t.closing else { continue }
                        let info = status[item.id] ?? (exists: false, onScreen: false)
                        if !info.exists {
                            needsRefresh = true
                            continue
                        }
                        if item.look < (info.onScreen ? 2 : 8) {
                            self.closeCheck(t, look: item.look + 1)
                            continue
                        }
                        t.closing = false
                        t.setLidded(false)  // chromeClosedWindow froze its picture: it comes back live
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        t.layer.mask = nil
                        for l in [t.layer, t.shadow, t.strip, self.ring] {
                            l.removeAnimation(forKey: "close")
                            l.opacity = 1
                        }
                        t.strip.isHidden = self.isHiddenCard(t)
                        CATransaction.commit()
                        self.appear(t)
                        self.jump(to: t)
                        if let s = t.fullWas {
                            t.fullWas = nil
                            self.sizeLanded(t, s)
                        }
                        let why = Copy.Strip.closeAsked
                        self.note(t, why)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak t] in
                            guard let self, let t, !Tile.quitting else { return }
                            self.note(t, nil, from: why)
                        }
                        log(
                            "close: window \(t.id) is still there after \(item.look * 3 / 2) s, Chrome asks first: the tile is back"
                        )
                    }
                    if needsRefresh { self.refresh() }
                }
            }
        }
    }

    /// The paused looks: a dim layer over the picture (black 0.35, Minimized 0.5, 200 ms), the strip says why,
    /// and a click does what it says (wakeUp). Shared place: no dim and no words, its title stays and a leaf
    /// stands beside it (Saver.swift).
    func setPaused(_ t: Tile, _ asked: Paused?) {
        let kind = isConcealed(t) ? .concealed : asked  // whatever else happens to it, it stays hidden (Conceal.swift)
        guard t.paused != kind else { return }
        let rested = t.rests
        t.paused = kind
        if t.rests {
            if fly != nil || steering != nil {
                landed { [weak self, weak t] in
                    guard let self, let t, self.tiles[t.id] === t, t.rests else { return }
                    t.rest()
                }
            } else {
                t.rest()
            }
        } else if rested {
            streamsCheckDue = true
            let next = t.wanted.res > 0 && t.wanted.fps > 0 ? t.wanted : t.lod
            if next.res > 0, next.fps > 0, (fly == nil && steering == nil) || t.layer.contents == nil {
                t.setLOD(next, fresh: true)
            } else {
                // Flight/steering deferred restart: clear stale lod so landing reconciliation starts a live stream.
                t.lod = LOD(res: 0, fps: 0)
            }
        }
        // a new window that never sent a picture: the paused look, not the skeleton under it.
        // Shared tiles with no live contents yet keep their waking skeleton until `peekSaver` lands.
        if kind != nil, kind != .shared || t.layer.contents != nil { dropFace(t) }
        if kind == .shared, t.staged, isWaking(t) {
            finishWaking(t, animated: true)
        } else if kind != nil, kind != .shared, isWaking(t) {
            finishWaking(t, animated: false)
        }
        let v = veil(t)
        if kind == .minimized || kind == .stale { v.backgroundColor = NSColor.black.cgColor }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.time(0.2))
        CATransaction.setAnimationTimingFunction(easeOut)
        CATransaction.setCompletionBlock { [weak self, weak t] in
            guard let self, let t, self.tiles[t.id] === t else { return }
            self.syncFocusTileScanout(t)
        }
        if kind == nil || t.rests {
            v.opacity = isWaking(t) ? Float(Tokens.wakingVeil(light: Settings.shared.theme.light)) : 0
        } else {
            v.opacity = kind == .minimized ? 0.5 : 0.35
        }
        CATransaction.commit()
        syncFocusTileScanout(t)
        note(t, kind?.says)
        paintHideMark(t)
        setSaver(t, kind == .shared)
    }
    /// The looks that follow the workbench: Minimized (from refresh's look at Chrome), Shared place (a window
    /// behind another at its place on the hidden display).
    func pausedLooks(mini: Set<CGWindowID>? = nil) {
        // The front window of a place is painted by Chrome and live; only the windows behind it there are
        // paused (30 windows on 12 places: 18 dim, not 29). Front: the focus at its place (its raise is
        // still on axQueue), else the first tile of that place in refresh's window order (zOrder, read off
        // the main thread).
        var front: [Int: CGWindowID] = [:]
        if !places.isEmpty, tiles.count > places.count {
            for id in protectedLiveTileIDs() + [splitPair?.left, splitPair?.right].compactMap({ $0 }) {
                if let t = tiles[id], t.staged { front[t.slot % places.count] = id }
            }  // the halves of an open split last: both are live, also at a pinned window's place
            if let f = focus, f.staged, front[f.slot % places.count] == nil { front[f.slot % places.count] = f.id }
            for n in zOrder {
                if let t = tiles[n], t.staged, front[t.slot % places.count] == nil { front[t.slot % places.count] = n }
            }
            // Deterministic fallback when zOrder is empty or misses a populated slot: keep the most recently used
            // staged non-minimized tile (tie-break highest id) live so an empty zOrder never pauses every tile.
            let fallback = tiles.values
                .filter { $0.staged && $0.window != nil && $0.paused != .minimized }
                .sorted { ($0.used, $0.id) > ($1.used, $1.id) }
            for t in fallback {
                let slot = t.slot % places.count
                if front[slot] == nil { front[slot] = t.id }
            }
        }
        let cutoutSources = Set(activeCutoutSourceIDs())
        var cutoutChanged = false
        for t in tiles.values where t.window != nil && !t.forced && t.paused != .stale {
            stayConcealed(t)
            let m = mini.map { $0.contains(t.id) } ?? (t.paused == .minimized)
            let next: Paused? =
                m
                ? .minimized
                : t.staged && t.region == nil && !inSplit(t) && sharesPlace(t)
                    && front[t.slot % places.count] != t.id
                    ? .shared : nil
            if cutoutSources.contains(t.id), t.paused != next { cutoutChanged = true }
            setPaused(t, next)
        }
        if cutoutChanged { syncPageCutouts() }
    }
    /// After Stop sharing (Tile.held) no tile gets a stream until a click on a Stale tile. A window that came
    /// after it had no stream to stop, so no Stale look and nothing to click: it stayed blank for the run once
    /// the Stale ones were closed. Each window with no picture for 3 s is Stale while capture is held; the
    /// toast says "Click any window".
    func heldLooks() {
        guard Tile.held else { return }
        let now = CACurrentMediaTime()
        for t in tiles.values where t.window != nil && t.paused == nil {
            Tile.lock.lock()
            let seen = t.lastPicture
            Tile.lock.unlock()
            if now - seen > 3 {
                setPaused(t, .stale)
                log("paused: window \(t.id) has no stream while capture is stopped: Stale, a click on it starts all")
            }
        }
    }
    /// A click on a paused tile: Stale restarts its stream, Minimized brings the window back, Shared place
    /// makes it the live one there. No click goes into the page.
    func wakeUp(_ t: Tile) {
        guard let k = t.paused else { return }
        t.forced = false
        switch k {
        case .stale where Tile.held:
            Tile.held = false
            for s in tiles.values where s.paused == .stale {
                s.restreams = 0
                let target = (s.lod.res > 0 && s.lod.fps > 0) ? s.lod : s.wanted
                if target.res > 0, target.fps > 0 { s.setLOD(target, fresh: true) }
                if lids[s.id] != nil { setPaused(s, nil) }
            }
            if let p = pip {
                let target = (p.lod.res > 0 && p.lod.fps > 0) ? p.lod : p.wanted
                if target.res > 0, target.fps > 0 { p.setLOD(target, fresh: true) }
            }
            // res 0: a window that came while capture was stopped (heldLooks), updateLOD gives it its
            // first stream. Under a lid (out of the view) a tile shows no picture by design, so none
            // would end its Stale look
            updateLOD(force: true)
        case .stale:
            let target = (t.lod.res > 0 && t.lod.fps > 0) ? t.lod : t.wanted
            if target.res > 0, target.fps > 0 {
                t.setLOD(target, fresh: true)
            } else {
                updateLOD(force: true)
            }
        case .minimized:
            t.staged = false
            stageIt(t)
        case .shared: focusOn(t)
        case .concealed:
            toggleConcealed([t], at: window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) })
        }
        log("paused: click on window \(t.id) (\(k))")
    }
    /// A stream stopped by the system: no picture 3 s later is the Stale look; one more stream 2 s after that;
    /// then a click restarts it.
    func watchStale(_ t: Tile) {
        let at = CACurrentMediaTime()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak t] in
            guard let self, let t, !Tile.quitting else { return }
            Tile.lock.lock()
            let seen = t.lastPicture
            Tile.lock.unlock()
            guard self.tiles[t.id] === t, seen < at else { return }
            let was = t.paused
            self.setPaused(t, .stale)
            // Each silent retry called this again and started one more loop
            guard was != .stale else { return }
            log("paused: window \(t.id) had no picture for 3 s")
            t.restreams = 0
            self.restreamStale(t, after: 2)
        }
    }
    /// After a lock, sleep or Stop sharing a Stale tile got one more stream at 5 s and then none: it stayed dim
    /// until clicked, one click per tile. Now one more comes every 10 s while it is Stale, and at once on wake
    /// and unlock (CanvasView init). A picture ends the Stale look (setPaused nil) and the loop.
    func restreamStale(_ t: Tile, after s: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self, weak t] in
            guard let self, let t, !Tile.quitting, self.tiles[t.id] === t, t.paused == .stale else { return }
            // Out of sight: drop the 10 s retry loop and rest the dead stream so returning to sight opens one fresh stream via updateLOD.
            if self.isMediaAway {
                t.rest()
                t.restreams = 0
                return
            }
            // asleep, or no screen is on: no stream starts now, and the try is not one of the 30
            guard !self.streamsRest else { return self.restreamStale(t, after: 10) }
            let target = (t.lod.res > 0 && t.lod.fps > 0) ? t.lod : t.wanted
            if target.res > 0, target.fps > 0 {
                t.setLOD(target, fresh: true)
            } else {
                self.updateLOD(force: true)
            }
            log("paused: window \(t.id), one more stream")
            if t.restreams < 30 {
                t.restreams += 1
                self.restreamStale(t, after: 10)
            }
        }
    }

    /// Delight 1: the first tile ever gets an accent ring that grows from 1 to 1.15 and fades, 500 ms. Once
    /// (key firstTile).
    func firstTileRing(_ t: Tile) {
        guard !UserDefaults.standard.bool(forKey: "firstTile") else { return }
        UserDefaults.standard.set(true, forKey: "firstTile")
        guard !calm else { return }
        let r = CALayer()
        let out = 4 / cam.scale
        r.frame = t.layer.frame.insetBy(dx: -out, dy: -out)
        r.cornerRadius = Chrome.radius * t.zoom + out
        r.cornerCurve = .continuous
        r.borderColor = Tokens.accent.cgColor
        r.borderWidth = 2 / cam.scale
        r.opacity = 0
        world.addSublayer(r)
        let s = CABasicAnimation(keyPath: "transform.scale")
        let o = CABasicAnimation(keyPath: "opacity")
        let g = CAAnimationGroup()
        s.fromValue = 1
        s.toValue = 1.15
        o.fromValue = 1
        o.toValue = 0
        g.animations = [s, o]
        g.duration = 0.5
        g.timingFunction = easeOut
        CATransaction.begin()
        CATransaction.setCompletionBlock { r.removeFromSuperlayer() }
        r.add(g, forKey: nil)
        CATransaction.commit()
    }
}

/// Stage Manager's shelf shows a window at some 130 points wide; a browser's own windows start at 500 (a web app's 200).
func onShelf(_ s: CGSize) -> Bool { s.width < 190 || s.height < 100 }

/// A window drawn smaller than its own size or with a mismatched aspect ratio (> 12%) is a Stage Manager thumbnail
/// or mid-transition frame and should wait before taking a launch preview.
func drawnSmall(_ shown: CGSize, own: CGSize?) -> Bool {
    guard let own, own.width > 0, own.height > 0, shown.width > 0, shown.height > 0 else { return false }
    if shown.width < own.width * 0.9 || shown.height < own.height * 0.9 { return true }
    let shownRatio = shown.width / shown.height
    let ownRatio = own.width / own.height
    return abs(shownRatio - ownRatio) / max(ownRatio, 0.001) > 0.12
}

/// True when a launch screenshot has transparent near-edge corners past the window corner radius (characteristic
/// of a Stage Manager 3D-perspective thumbnail captured mid-dismissal rather than a flat opaque browser window).
func looksSkewed(_ img: CGImage) -> Bool {
    let w = img.width
    let h = img.height
    guard w >= 16, h >= 16 else { return false }
    switch img.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast:
        return false
    default:
        break
    }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
    // Sample 3 px inside the left/right edges well past macOS 26 Tahoe's continuous rounded corner radius
    // (up to ~52 px @2x): flat windows are opaque there, whereas Stage Manager 3D trapezoids leave transparent wedges.
    let ex = min(3, max(1, w / 16))
    let cy = min(max(36, Int((Double(h) * 0.08).rounded())), max(1, h / 4))
    let points = [
        (ex, cy),
        (w - 1 - ex, cy),
        (ex, h - 1 - cy),
        (w - 1 - ex, h - 1 - cy),
    ]
    var pixel = [UInt8](repeating: 0, count: 4)
    for (x, y) in points {
        guard let sample = img.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { continue }
        pixel[0] = 0
        pixel[1] = 0
        pixel[2] = 0
        pixel[3] = 0
        let drawn = pixel.withUnsafeMutableBytes { buf -> Bool in
            guard
                let ctx = CGContext(
                    data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
            ctx.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        if drawn, pixel[3] < 200 { return true }
    }
    return false
}

/// The part of a picture that fills a box with no stretch: all of its width or all of its height, from the top left.
/// 0...1 from the bottom left, as a layer counts.
func fillPart(_ pic: CGSize, into box: CGSize) -> CGRect {
    guard pic.width > 0, pic.height > 0, box.width > 0, box.height > 0 else {
        return CGRect(x: 0, y: 0, width: 1, height: 1)
    }
    let k = max(box.width / pic.width, box.height / pic.height)
    let w = box.width / (pic.width * k)
    let h = box.height / (pic.height * k)
    return CGRect(x: 0, y: 1 - h, width: w, height: h)
}
