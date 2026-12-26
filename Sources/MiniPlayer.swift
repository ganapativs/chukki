// Mini player: a window that plays a video and goes out of view stays in sight as a small live picture in a corner
// of the canvas. It is the tile's own capture, cut to the video, so it works for every site. As the Mac's own: drag
// or flick it to a corner, drag an edge or pinch to size it, the controls show under the pointer, a right-click has
// them all. A click goes to the window.
import AppKit

final class MiniPlayer: NSView {
    let tile: Tile, picture = CALayer(), controls = NSView(), pipBar = NSView()
    private let shadowLayer = CALayer()
    private(set) var closer: Press!, player: Press!
    private static let shadowMargin: CGFloat = 44, shadowSide = 2 * (shadowMargin + radius) + 2
    /// Pre-baked 9-slice drop shadow matching `radius=12, blur=18, offset=(0,-6), alpha=0.4` so 60 fps corner video
    /// never triggers a live offscreen CoreAnimation shadow blur pass.
    private static let shadowImage: CGImage? = {
        let k: CGFloat = 2
        let side = Int(shadowSide * k)
        let inner = (shadowSide - 2 * shadowMargin) * k
        guard let c = Backgrounds.context(side, side) else { return nil }
        let rect = CGRect(x: shadowMargin * k, y: shadowMargin * k, width: inner, height: inner)
        let shape = CGPath(roundedRect: rect, cornerWidth: radius * k, cornerHeight: radius * k, transform: nil)
        c.setShadow(
            offset: CGSize(width: 0, height: -6 * k), blur: 18 * k, color: NSColor(white: 0, alpha: 0.4).cgColor)
        c.addPath(shape)
        c.setFillColor(NSColor.black.cgColor)
        c.fillPath()
        c.setShadow(offset: .zero, blur: 0, color: nil)
        c.setBlendMode(.clear)
        c.addPath(shape)
        c.fillPath()
        return c.makeImage()
    }()
    private weak var canvas: CanvasView?
    private var pipBarShown = false, pipMore: Press?, pipHide: Press?, pipGrip: NSImageView?, pipDivider: NSView?
    private var drawn = 0, lateOnes = 0, since = 0.0  // frames of this drag, for its row
    var letGoAt = 0.0  // when a drag of it ended (endPress)
    private var grab: (at: CGPoint, frame: CGRect, x: CGFloat, y: CGFloat)?, dragged = false, onPipBar = false,
        trail: [(t: Double, p: CGPoint)] = []  // x, y: the edge in the hand, -1, 0 or 1
    private var lastPipShadowSize = CGSize.zero, lastShadowPicRect = CGRect.null
    var placed = CGRect.null  // where it belongs; a drag and its way back are the hand's
    var held: Bool { grab != nil }
    var pausedHere = false  // paused by its own button: it stays until you close it
    private var askedAt = 0.0  // the button was pressed then: Chrome's sound mark follows 2 to 4 s later
    static let edge: CGFloat = 8, radius: CGFloat = 12, pipHeader: CGFloat = 30
    static let pipBarSize = CGSize(width: 98, height: 24)
    var isPip: Bool { tile === canvas?.pip }
    /// Video bounds in local coordinates, excluding the floating header band reserved above a real PiP window.
    var pipPictureRect: CGRect {
        isPip
            ? CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - MiniPlayer.pipHeader))
            : bounds
    }
    /// Video bounds in `view` coordinates (excludes the floating header band above a real PiP window).
    func pipPictureFrame(in view: NSView) -> CGRect { convert(pipPictureRect, to: view) }

    init(_ t: Tile, _ c: CanvasView) {
        tile = t
        canvas = c
        super.init(frame: .zero)
        wantsLayer = true
        layer!.masksToBounds = false
        let sc = (MiniPlayer.shadowMargin + MiniPlayer.radius) / MiniPlayer.shadowSide
        shadowLayer.contents = MiniPlayer.shadowImage
        shadowLayer.contentsScale = 2
        shadowLayer.contentsCenter = CGRect(
            x: sc, y: sc, width: 2 / MiniPlayer.shadowSide, height: 2 / MiniPlayer.shadowSide)
        shadowLayer.actions = Chrome.still("bounds", "position", "frame", "contents", "opacity", "hidden")
        layer!.addSublayer(shadowLayer)
        picture.cornerRadius = MiniPlayer.radius
        picture.cornerCurve = .continuous
        picture.masksToBounds = true
        picture.backgroundColor = .black
        picture.borderWidth = highContrast ? 1 : Tokens.hairline
        picture.borderColor = NSColor(white: 1, alpha: highContrast ? 0.6 : 0.22).cgColor
        picture.contentsGravity = .resizeAspect
        // Linear avoids per-frame GPU mipmap generation at 60 fps on a corner video box.
        picture.minificationFilter = .linear
        picture.actions = Chrome.still("contents", "contentsRect", "bounds", "position")
        layer!.addSublayer(picture)
        controls.wantsLayer = true
        controls.alphaValue = 0
        addSubview(controls)
        closer = knob("xmark", Copy.Mini.close, 28) { [weak self] in self?.close() }
        _ = knob("square.and.arrow.up", Copy.Mini.share, 28) { [weak self] in
            if let s = self { s.canvas?.share([s.tile], from: s.controls.subviews[1]) }
        }
        _ = knob("pip.exit", Copy.Mini.go, 28) { [weak self] in self?.go() }
        controls.isHidden = t === c.pip  // a page's small window has its own
        player = knob("pause.fill", Copy.Mini.pause, 44) { [weak self] in self?.playPause() }
        if t === c.pip {
            pipBar.wantsLayer = true
            pipBar.layer!.cornerRadius = MiniPlayer.pipBarSize.height / 2
            pipBar.layer!.cornerCurve = .continuous
            pipBar.layer!.borderWidth = Tokens.hairline
            pipBar.layer!.shadowOpacity = 0.3
            pipBar.layer!.shadowRadius = 8
            pipBar.layer!.shadowOffset = CGSize(width: 0, height: -2)
            pipBar.alphaValue = 0
            let grip = NSImageView(frame: NSRect(x: 0, y: 0, width: 36, height: 24))
            grip.imageScaling = .scaleNone
            grip.image = NSImage(
                systemSymbolName: "arrow.up.and.down.and.arrow.left.and.right",
                accessibilityDescription: Copy.Mini.move
            )?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
            grip.toolTip = Copy.Mini.move
            pipBar.addSubview(grip)
            pipGrip = grip
            let div = NSView(frame: NSRect(x: 36, y: 6, width: 1, height: 12))
            div.wantsLayer = true
            pipBar.addSubview(div)
            pipDivider = div
            let more = Press(title: "") { [weak self] in
                guard let self, let c = self.canvas else { return }
                let m = c.pipSizeMenu(self)
                m.withIcons.popUp(
                    positioning: nil, at: NSPoint(x: 0, y: -4), in: self.pipMore ?? self.pipBar)
            }
            more.frame = NSRect(x: 40, y: 1, width: 26, height: 22)
            more.isBordered = false
            more.imagePosition = .imageOnly
            more.press = true
            more.wantsLayer = true
            more.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
            more.dress("ellipsis", Copy.Mini.size)
            pipBar.addSubview(more)
            pipMore = more
            let hide = Press(title: "") { [weak self] in self?.close() }
            hide.frame = NSRect(x: 68, y: 1, width: 26, height: 22)
            hide.isBordered = false
            hide.imagePosition = .imageOnly
            hide.press = true
            hide.wantsLayer = true
            hide.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            hide.dress("xmark", Copy.Mini.close)
            pipBar.addSubview(hide)
            pipHide = hide
            paintPipBar(Settings.shared.theme)
            addSubview(pipBar)
        }
        let opts: NSTrackingArea.Options =
            t === c.pip
            ? [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]
            : [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: opts, owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Copy.Mini.label(c.title(t)))  // its buttons are elements of their own inside
    }
    required init?(coder: NSCoder) { nil }
    /// A white symbol on a dark round plate: it reads on any picture.
    private func knob(_ symbol: String, _ name: String, _ d: CGFloat, _ act: @escaping () -> Void) -> Press {
        let plate = NSView(frame: NSRect(x: 0, y: 0, width: d, height: d))
        let b = Press(title: "", act)
        plate.wantsLayer = true
        plate.layer!.cornerRadius = d / 2
        plate.layer!.backgroundColor = NSColor(white: 0, alpha: solidMaterials || highContrast ? 0.85 : 0.55).cgColor
        b.frame = plate.bounds
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.contentTintColor = .white
        b.press = true
        b.wantsLayer = true
        b.hoverInk = .white
        b.symbolConfiguration = .init(pointSize: d == 44 ? 18 : 12, weight: .semibold)
        b.dress(symbol, name)
        plate.addSubview(b)
        controls.addSubview(plate)
        return b
    }
    /// The button shows what it does next.
    func showState() {
        guard CACurrentMediaTime() - askedAt > 5 else { return }
        let on = tile.media == .audio
        if on { pausedHere = false }
        paint(on)
    }
    private func paint(_ playing: Bool) {
        let n = playing ? Copy.Mini.pause : Copy.Mini.play
        player.dress(playing ? "pause.fill" : "play.fill", n)
    }

    func paintPipBar(_ th: Theme) {
        guard pipBar.superview === self, let l = pipBar.layer else { return }
        let light = th.light
        let alpha: CGFloat = solidMaterials || highContrast ? (light ? 0.96 : 0.94) : (light ? 0.88 : 0.78)
        l.backgroundColor = NSColor(white: light ? 0.98 : 0.10, alpha: alpha).cgColor
        l.borderColor =
            NSColor(white: light ? 0 : 1, alpha: highContrast ? (light ? 0.32 : 0.45) : (light ? 0.12 : 0.20)).cgColor
        l.shadowOpacity = light ? 0.18 : 0.35
        pipDivider?.layer?.backgroundColor = NSColor(white: light ? 0 : 1, alpha: light ? 0.12 : 0.16).cgColor
        pipGrip?.contentTintColor = NSColor(white: light ? 0.10 : 1, alpha: light ? 0.68 : 0.78)
        let tint = NSColor(white: light ? 0.10 : 1, alpha: light ? 0.90 : 0.92)
        for b in [pipMore, pipHide].compactMap({ $0 }) {
            b.contentTintColor = tint
            b.hoverInk = th.ink
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let pic = pipPictureRect
        picture.frame = pic
        controls.frame = pic
        // a window has round corners of its own: past them it is black
        let r = isPip ? 18 * pic.width / max(tile.size.width, 1) : MiniPlayer.radius
        picture.cornerRadius = r
        let p = controls.subviews
        let top = pic.height - 36
        p[0].setFrameOrigin(NSPoint(x: 8, y: top))
        p[2].setFrameOrigin(NSPoint(x: pic.width - 36, y: top))
        p[1].setFrameOrigin(NSPoint(x: pic.width - 70, y: top))
        p[3].setFrameOrigin(NSPoint(x: ((pic.width - 44) / 2).rounded(), y: ((pic.height - 44) / 2).rounded()))
        if pipBar.superview === self {
            let bs = MiniPlayer.pipBarSize
            pipBar.frame = NSRect(
                x: ((bounds.width - bs.width) / 2).rounded(), y: bounds.height - bs.height, width: bs.width,
                height: bs.height)
            if (pipBarShown || pipBar.alphaValue > 0.01), pipBar.bounds.size != lastPipShadowSize {
                lastPipShadowSize = pipBar.bounds.size
                pipBar.layer?.shadowPath = CGPath(
                    roundedRect: pipBar.bounds, cornerWidth: bs.height / 2, cornerHeight: bs.height / 2, transform: nil
                )
            }
        }
        if pic != lastShadowPicRect {
            lastShadowPicRect = pic
            shadowLayer.frame = pic.insetBy(dx: -MiniPlayer.shadowMargin, dy: -MiniPlayer.shadowMargin)
        }
        CATransaction.commit()
        if isPip, canvas?.pipInside == true { canvas?.syncPipHand(in: self) }
        if !held { window?.invalidateCursorRects(for: self) }
    }
    override func resetCursorRects() {
        guard #available(macOS 15.0, *) else { return }
        let e = MiniPlayer.edge
        let pic = pipPictureRect
        let w = pic.width
        let h = pic.height
        for (x, y, at) in [
            (0, 0, NSCursor.FrameResizePosition.bottomLeft), (1, 0, .bottom), (2, 0, .bottomRight), (0, 1, .left),
            (2, 1, .right), (0, 2, .topLeft), (1, 2, .top), (2, 2, .topRight),
        ] {
            addCursorRect(
                NSRect(
                    x: pic.minX + (x == 0 ? 0 : x == 1 ? e : w - e),
                    y: pic.minY + (y == 0 ? 0 : y == 1 ? e : h - e),
                    width: x == 1 ? max(0, w - 2 * e) : e, height: y == 1 ? max(0, h - 2 * e) : e),
                cursor: .frameResize(position: at, directions: .all))
        }
        if isPip, pipBarShown, pipBar.superview === self {
            addCursorRect(
                NSRect(x: pipBar.frame.minX, y: pipBar.frame.minY, width: 36, height: pipBar.frame.height),
                cursor: .openHand)
        }
    }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? {
        if isPip, let sp = superview {
            let local = sp.convert(p, to: self)
            if local.y > pipPictureRect.maxY {
                guard pipBarShown || pipBar.alphaValue > 0.05,
                    pipBar.frame.insetBy(dx: -2, dy: -2).contains(local)
                else { return nil }
                let h = super.hitTest(p)
                return h is Press ? h : self
            }
        }
        let h = super.hitTest(p)
        return h == nil || h is Press ? h : self
    }  // a plain view over it would keep the first press for itself while Chrome is in front
    override func mouseEntered(with e: NSEvent) {
        if isPip {
            handlePipMove(e)
        } else {
            mark(1)
        }
    }
    override func mouseMoved(with e: NSEvent) {
        if isPip { handlePipMove(e) }
    }
    override func mouseExited(with e: NSEvent) {
        if isPip {
            if canvas?.pipInside != true { setPipBar(false) }
        } else {
            mark(0)
        }
    }
    /// Hover pill region in parent (`CanvasView`) coordinates.
    func pipHeaderRect(in view: NSView) -> CGRect {
        guard pipBar.superview === self else { return .null }
        return pipBar.convert(pipBar.bounds, to: view).insetBy(dx: -4, dy: -4)
    }
    func setPipBar(_ show: Bool) {
        guard pipBar.superview === self, show != pipBarShown else { return }
        pipBarShown = show
        if show, pipBar.bounds.size != lastPipShadowSize {
            let bs = MiniPlayer.pipBarSize
            lastPipShadowSize = pipBar.bounds.size
            pipBar.layer?.shadowPath = CGPath(
                roundedRect: pipBar.bounds, cornerWidth: bs.height / 2, cornerHeight: bs.height / 2, transform: nil)
        }
        window?.invalidateCursorRects(for: self)
        NSAnimationContext.runAnimationGroup {
            $0.duration = show ? Tokens.hoverIn : Tokens.hoverOut
            $0.timingFunction = easeOut
            pipBar.animator().alphaValue = show ? 1 : 0
        }
    }
    private func handlePipMove(_ e: NSEvent) {
        guard let c = canvas, !held else { return }
        let local = convert(e.locationInWindow, from: nil)
        let pic = pipPictureRect
        let edge = MiniPlayer.edge - 2
        let nearTop = local.y >= pic.maxY - 36
        let onEdge =
            pic.contains(local)
            && (local.x < edge || local.x > pic.maxX - edge || local.y < edge || local.y > pic.maxY - edge)
        let inBar = pipBar.frame.insetBy(dx: -4, dy: -4).contains(local)
        setPipBar(nearTop || onEdge || inBar)
        if pic.contains(local), !inBar, !onEdge, !e.modifierFlags.contains(.option), let sv = superview {
            c.enterPip(at: convert(local, to: sv), in: self)
        }
    }
    private func mark(_ a: CGFloat) {
        NSAnimationContext.runAnimationGroup {
            $0.duration = a == 1 ? Tokens.hoverIn : Tokens.hoverOut
            $0.timingFunction = easeOut
            controls.animator().alphaValue = a
        }
    }
    override func scrollWheel(with e: NSEvent) {}  // not the canvas's: the view must not move under it
    override func magnify(with e: NSEvent) {
        guard let c = canvas else { return }
        c.miniWide *= 1 + e.magnification
        placed = c.miniFrame(self)
        frame = placed
        if e.phase == .ended || e.phase == .cancelled {
            c.saveMini()
            c.settled = false
        }
    }
    override func rightMouseDown(with e: NSEvent) {
        guard let c = canvas else { return }
        let m = tile === c.pip ? c.pipSizeMenu(self) : c.miniMenu(self)
        log("menu: mini")
        NSMenu.popUpContextMenu(m.withIcons, with: e, for: self)
        letGoAt = CACurrentMediaTime()
    }
    override func mouseDown(with e: NSEvent) {
        // caught on its way: from where you see it
        if let l = layer, let p = l.presentation(), l.animationKeys()?.contains("throwX") == true {
            l.removeAnimation(forKey: "throwX")
            l.removeAnimation(forKey: "throwY")
            setFrameOrigin(p.frame.origin)
        }
        let p = convert(e.locationInWindow, from: nil)
        let k = MiniPlayer.edge
        let pic = pipPictureRect
        onPipBar = isPip && pipBar.superview === self && pipBar.frame.contains(p)
        grab = (
            e.locationInWindow, frame,
            onPipBar ? 0 : (p.x < k ? -1 : p.x > pic.maxX - k ? 1 : 0),
            onPipBar ? 0 : (p.y < k ? -1 : p.y > pic.maxY - k ? 1 : 0)
        )
        dragged = false
        trail = [(e.timestamp, e.locationInWindow)]
        if !isPip { alphaValue = 0.85 }  // keep real PiP crisp without a dim blink on clicks
    }
    override func mouseDragged(with e: NSEvent) {
        guard let g = grab, let c = canvas else { return }
        let d = CGPoint(x: e.locationInWindow.x - g.at.x, y: e.locationInWindow.y - g.at.y)
        guard dragged || hypot(d.x, d.y) > 4 else { return }
        if !dragged {
            dragged = true
            alphaValue = 1
            drawn = 0
            lateOnes = 0
            since = CACurrentMediaTime()
        }
        trail = trail.suffix(5) + [(e.timestamp, e.locationInWindow)]
        c.wake()  // the frame moves it (follow), not the event
    }
    /// Once a frame while it is in your hand (tick), in that frame's one commit, at the pointer's place then.
    /// Setting the view's frame on each mouse event made the drag rough: events come at their own times, so a
    /// frame showed two steps and the next one none. A move is the layer's transform only; the view gets its
    /// frame when you let go.
    func follow(late: Bool) {
        guard let g = grab, dragged, let c = canvas, let w = window else { return }
        drawn += 1
        if late, drawn > 1 { lateOnes += 1 }
        let p = w.convertPoint(fromScreen: NSEvent.mouseLocation)
        let d = CGPoint(x: p.x - g.at.x, y: p.y - g.at.y)
        guard g.x != 0 || g.y != 0 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer!.setAffineTransform(CGAffineTransform(translationX: d.x, y: d.y))
            CATransaction.commit()
            return
        }
        // An edge: the shape stays, the opposite side stays where it is.
        let picH = max(1, g.frame.height - (tile === c.pip ? MiniPlayer.pipHeader : 0))
        let wide = max(
            g.x == 0 ? -.infinity : g.frame.width + g.x * d.x,
            g.y == 0 ? -.infinity : (picH + g.y * d.y) * g.frame.width / picH)
        let tileW = max(tile.size.width, 1)
        let frameShape = g.frame.width / max(g.frame.height, 1)
        c.miniWide =
            tile === c.pip
            ? 400 * wide / tileW : MiniPlayer.wide(of: wide, shape: frameShape)
        let s = c.miniFrame(self).size
        frame = NSRect(
            x: g.x < 0 ? g.frame.maxX - s.width : g.frame.minX, y: g.y < 0 ? g.frame.maxY - s.height : g.frame.minY,
            width: s.width, height: s.height)
    }
    override func mouseUp(with e: NSEvent) {
        guard let g = grab else { return }
        let wasOnBar = onPipBar
        grab = nil
        onPipBar = false
        alphaValue = 1
        guard dragged, let c = canvas else {
            let p = convert(e.locationInWindow, from: nil)
            if let c = canvas, tile === c.pip {
                let pic = pipPictureRect
                if !wasOnBar, pic.contains(p), pic.width > 0, pic.height > 0 {
                    c.pipClick(p.x / pic.width, 1 - p.y / pic.height)
                }
                if frame.origin != placed.origin { settle(.zero) }  // caught on its way, and not dragged
            } else {
                go()
            }
            return
        }
        letGoAt = CACurrentMediaTime()  // endPress
        if g.x == 0, g.y == 0 {  // where you see it is where it is
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer!.setAffineTransform(.identity)
            setFrameOrigin(
                NSPoint(
                    x: g.frame.minX + e.locationInWindow.x - g.at.x, y: g.frame.minY + e.locationInWindow.y - g.at.y))
            CATransaction.commit()
        }
        log(
            "mini: \(g.x == 0 && g.y == 0 ? "dragged" : "sized") \(drawn) frames in \(Int((CACurrentMediaTime() - since) * 1000)) ms, \(lateOnes) late"
        )
        // A flick goes on to the corner it points at (Apple's projection: 0.998 a millisecond), with the
        // speed of the hand.
        var v = CGPoint.zero
        if g.x == 0, g.y == 0, let a = trail.first(where: { e.timestamp - $0.t < 0.1 }), e.timestamp - a.t > 0.005 {
            v = CGPoint(
                x: (e.locationInWindow.x - a.p.x) / (e.timestamp - a.t),
                y: (e.locationInWindow.y - a.p.y) / (e.timestamp - a.t))
        }
        UserDefaults.standard.set(
            (frame.midX + v.x * 0.5 > c.bounds.midX ? 1 : 0) + (frame.midY + v.y * 0.5 > c.bounds.midY ? 2 : 0),
            forKey: "miniCorner")
        haptic(.snap)  // it lands in its corner
        c.saveMini()
        c.settled = false  // a new size: the pass at rest gives the picture its sharpness
        settle(v)
        log(
            "mini: to corner \(UserDefaults.standard.integer(forKey: "miniCorner")), \(Int(frame.width))x\(Int(frame.height))"
        )
    }
    /// The bars came or went: to its place beside them.
    func makeRoom() {
        if !held, superview != nil, let c = canvas, c.miniFrame(self).origin != placed.origin {
            settle(.zero, Tokens.panelOpen)
        }
    }  // in step with the map that pushes it
    /// To its place, from where it is, with the hand's speed v.
    private func settle(_ v: CGPoint, _ spring: Tokens.Spring = Tokens.miniMove) {
        guard let c = canvas else { return }
        var from = frame.origin
        if let l = layer, l.animation(forKey: "throwY") != nil, let p = l.presentation() {
            from.x += p.position.x - l.position.x
            from.y += p.position.y - l.position.y
        }  // turned round on its way: from where you see it
        placed = c.miniFrame(self)
        frame = placed
        guard !calm else { return }
        for (key, by, speed) in [("X", from.x - placed.minX, v.x), ("Y", from.y - placed.minY, v.y)] {
            let a = Tokens.spring("position.\(key.lowercased())", hypot(v.x, v.y) > 400 ? Tokens.miniThrow : spring)
            a.isAdditive = true
            a.fromValue = by
            a.toValue = 0
            if abs(by) > 1 { (a as? CASpringAnimation)?.initialVelocity = min(max(speed / -by, -30), 30) }
            layer!.add(a, forKey: "throw\(key)")
        }
    }
    /// The size is kept as the width of a 16:9 picture of the same area, so a tall video does not fill the screen.
    static func wide(of width: CGFloat, shape k: CGFloat) -> CGFloat {
        let safeK = k.isFinite && k > 0.05 ? k : 16.0 / 9.0
        return width / (safeK * 9 / 16).squareRoot()
    }
    static func size(_ wide: CGFloat, shape k: CGFloat, in b: CGSize) -> CGSize {
        let safeK = k.isFinite && k > 0.05 ? k : 16.0 / 9.0
        let maxW = b.width > 0 ? max(240, b.width * 0.6) : max(wide, 240)
        let w = min(max(wide, 240), maxW) * (safeK * 9 / 16).squareRoot()
        let maxH = b.height > 0 ? b.height * 0.7 : w / safeK
        let h = max(1, min(w / safeK, maxH))
        return CGSize(width: max(1, (h * safeK).rounded()), height: h.rounded())
    }
    func go() {
        guard let c = canvas else { return }
        log("mini: to window \(tile.id)")
        c.endMini()
        c.leaveTile()
        c.jump(to: tile)
    }
    func close() {
        guard let c = canvas else { return }
        c.miniClosed.insert(tile.id)
        c.endMini()
        c.settled = false
        log("mini: closed")
    }
    /// Routes through the same page-button play/pause path as PlayBar so pausing a video never toggles another app's
    /// music, falling back to the Mac's media key only when no track button exists.
    func playPause() {
        pausedHere = player.toolTip == Copy.Mini.pause
        paint(!pausedHere)
        askedAt = CACurrentMediaTime()
        tile.quietAt = askedAt
        if let c = canvas {
            c.toggleVideoPlayback(for: tile)
        }
        log("mini: \(pausedHere ? "pause" : "play")")
    }
}

/// Composes a window-normalized crop `videoPart` (0...1, y down) into `CALayer.contentsRect` space (0...1, y up),
/// preserving the tile's own `contentsRect` when the capture surface includes stage padding or a status bubble.
func miniContentsRect(videoPart r: CGRect, tileContentsRect cr: CGRect) -> CGRect {
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    let base: CGRect = {
        let hit = cr.intersection(unit)
        return hit.isNull || hit.width < 0.05 || hit.height < 0.05 ? unit : hit
    }()
    let rx = min(max(r.minX, 0), 1)
    let ry = min(max(r.minY, 0), 1)
    let rw = min(max(r.width, 0), 1 - rx)
    let rh = min(max(r.height, 0), 1 - ry)
    let yUp = 1 - (ry + rh)
    return CGRect(
        x: base.minX + rx * base.width,
        y: base.minY + yUp * base.height,
        width: rw * base.width,
        height: rh * base.height
    )
}

extension CanvasView {
    /// The part of the tile that is in the view, 0...1: at the landing when the view flies.
    private func inView(_ t: Tile) -> CGFloat {
        let r = (fly?.to ?? cam).toView(t.layer.frame)
        let area = r.width * r.height
        guard area > 0 else { return 0 }
        let s = r.intersection(bounds)
        return s.isNull ? 0 : s.width * s.height / area
    }
    /// Once a second, on the main thread (report). Remembers which window shows a moving picture while you see
    /// it (sound alone is music) and where in the window it moves (VideoPart.swift).
    func watchMini() {
        let now = CACurrentMediaTime()
        let away = outOfSight
        let busy = fly != nil || drag != nil
        for t in tiles.values {
            let fullVideo = page?.id == t.id
            let title = t.tabTitle ?? t.window?.title ?? ""
            let offView = away || inView(t) < 0.35
            var meta = t.videoWatchMeta
            let contentChanged = !away && (meta.map { $0.title != title || $0.size != t.size } ?? false)
            if !away, contentChanged || meta == nil {
                meta = (title: title, size: t.size, offViewRetried: false)
                t.videoWatchMeta = meta
            }
            Tile.lock.lock()
            if away {
                t.watched = false
            } else {
                if contentChanged {
                    t.video = VideoPart()
                    t.videoGen &+= 1
                }
                if offView, t.media == .audio, !fullVideo, t.videoPart.isNull, t.video.quietRounds >= 10,
                    meta?.offViewRetried == false
                {
                    t.video = VideoPart()
                    t.videoGen &+= 1
                    t.videoWatchMeta = (title: title, size: t.size, offViewRetried: true)
                }
                // Stop 8 Hz IOSurface scans once the video box is stable (3 rounds) or an audio-only tab stays still
                // (10 s), and never scan while the video is in full screen. Keep watching regardless of MiniPlayer
                // setting because PlayBar thumbnails, PageFilm, MediaCoordinator, and DRM checks also read `t.video`.
                t.watched = t.media == .audio && !fullVideo && t.video.stableRounds < 3 && t.video.quietRounds < 10
            }
            let v = t.video
            if t.media == .quiet, now - t.quietAt > 10, t !== mini?.tile {
                t.video = VideoPart()
                t.videoGen &+= 1
            }
            Tile.lock.unlock()
            if contentChanged, t.media == .audio, t.lod.fps == 0 { settled = false }
            if !offView {
                miniClosed.remove(t.id)
                if !busy { lookProtected(t) }
            }
            if t.media == .audio, v.rounds > 1 || (v.rounds >= 1 && !v.part.isNull) {
                if t.videoAt == 0 { log("mini: window \(t.id) plays a video") }
                t.videoAt = now
            } else if t.media == .quiet, t !== mini?.tile {
                if t.videoAt > 0 { videoHeld = t.id }
                t.videoAt = 0
            }
            if t.videoPart != v.part {
                t.videoPart = v.part
                log(
                    String(
                        format: "mini: the video of window %d is at %.3f,%.3f %.3fx%.3f", t.id, v.part.minX,
                        v.part.minY, v.part.width, v.part.height))
                playBar?.newPicture(of: t.id)
                if t === mini?.tile { settled = false }
            }
        }
        if !busy && !away {
            discoverFloatingPipIfNeeded()
        }
        watchProtectedDesktopReturn()  // also out of sight: that is where you watch it
        mini?.showState()
        if !away, pickMini() !== mini?.tile { settled = false }  // the pass at rest changes it (updateLOD)
    }
    private func pickMini() -> Tile? {
        if let pip, !miniClosed.contains(pip.id) { return pip }
        guard Settings.shared.bool(.miniVideo), pipsOut.isEmpty else { return nil }
        let now = CACurrentMediaTime()
        // A pause leaves the picture for 10 s (Chrome takes the sound mark off the tab); a pause by its own
        // button, until you close it. Never show a recording call tab as an uncropped full-window mini player.
        let curMini = mini
        let can = tiles.values.filter { t in
            t.videoAt > 0
                && (t.media == .audio
                    || (curMini != nil && t === curMini?.tile && (curMini!.pausedHere || now - t.quietAt < 10)))
                && (t.media != .recording || !t.videoPart.isNull)
                && !miniClosed.contains(t.id) && t.window != nil && t.staged && !t.closing && t.paused == nil
                && inView(t) < 0.35
        }
        return can.first { $0 === mini?.tile } ?? can.max { $0.videoAt < $1.videoAt }
    }
    /// The video's part of the window (units, y down), or all of it when its edges were not found or what they
    /// hold is small, very wide or very tall.
    func miniPart(_ t: Tile) -> CGRect {
        let r = t.videoPart
        let w = r.width * t.size.width
        let h = r.height * t.size.height
        return r.isNull || w < 240 || h < 135 || w / h > 2.6 || w / h < 0.4
            ? CGRect(x: 0, y: 0, width: 1, height: 1) : r
    }
    /// The pass at rest, before the rates are set.
    func updateMini() {
        let t = pickMini()
        if mini?.tile !== t { endMini() }
        guard let t else { return }
        if t === pip { parkPip() }
        let r = miniPart(t)
        let fresh = mini == nil
        if fresh {
            mini = MiniPlayer(t, self)
            mini!.picture.contents = t.layer.contents
            mini!.showState()
        }
        let m = mini!
        // Compose the window-normalized video crop with the tile's own contentsRect when showing uncropped tile
        // surfaces; cropped off-screen MiniPlayer streams already match the video sub-rect directly.
        if fresh || (t.miniCrop == nil && (m.picture.contents as AnyObject?) === (t.layer.contents as AnyObject?)) {
            m.picture.contentsRect = miniContentsRect(videoPart: r, tileContentsRect: t.layer.contentsRect)
        }
        let f = miniFrame(m)
        if m.placed != f, !m.held {
            m.placed = f
            m.frame = f
        }
        if t === pip { t.setLOD(LOD(res: miniLOD(t).res, fps: min(effectiveMaxHz, 60))) }
        guard fresh else { return }
        addSubview(m)
        rise(m)
        log("mini: shows window \(t.id)")
    }
    /// Its size, as the width of a 16:9 picture; kept.
    var miniWide: CGFloat {
        get {
            if miniNow == 0 { miniNow = UserDefaults.standard.double(forKey: "miniWide") }
            return miniNow > 0 ? miniNow : 400
        }
        set {
            let cap = bounds.width > 0 ? max(240, bounds.width * 0.6) : max(newValue, 240)
            miniNow = min(max(newValue, 240), cap)
        }
    }
    // when you let go, not at each step
    func saveMini() { UserDefaults.standard.set(Double(miniWide), forKey: "miniWide") }
    /// In the corner you left it in (bit 0: right, bit 1: top), clear of the toolbar, the map and the frame-rate box.
    func miniFrame(_ m: MiniPlayer) -> CGRect {
        let r = miniPart(m.tile)
        let tw = max(m.tile.size.width, 1)
        let th = max(m.tile.size.height, 1)
        let k = min(miniWide / 400, max(bounds.height * 0.7, 120) / th)
        let s =
            m.tile === pip
            ? CGSize(
                width: max(1, (tw * k).rounded()),
                height: max(1, (th * k).rounded()) + MiniPlayer.pipHeader)
            : MiniPlayer.size(
                miniWide, shape: (r.width * tw) / max(r.height * th, 1), in: bounds.size)
        let c = UserDefaults.standard.object(forKey: "miniCorner") as? Int ?? 3
        let right = c & 1 == 1
        let up = c & 2 == 2
        let full = immersed
        let none = full && !barsUp
        let box: CGFloat = full && right && fpsBox != nil ? 40 : 0
        let barBottom =
            playBar.map { !$0.isHidden && $0.alphaValue > 0.01 ? $0.frame.maxY + 12 : 16 } ?? 16
        let low =
            (right
                ? (none ? 16 : max(barBottom, map.map { !$0.isHidden ? shelfTop + 12 : 16 } ?? 16))
                : none ? 16 : CanvasView.aboveBar)
            + box
        let rightClear = rightDockClearance()
        let top: CGFloat =
            // the title bar's buttons
            right && fpsBox != nil && !full ? 52 : window?.styleMask.contains(.fullScreen) == true ? 16 : 40
        m.autoresizingMask = [right ? .minXMargin : .maxXMargin, up ? .minYMargin : .maxYMargin]
        return CGRect(
            origin: CGPoint(
                x: right ? bounds.width - s.width - 16 - rightClear : 16,
                y: up ? bounds.height - s.height - top : low),
            size: s)
    }
    /// The rate and the sharpness its tile needs.
    func miniLOD(_ t: Tile) -> LOD {
        LOD(
            res: LOD.pick(zoom: (mini?.frame.width ?? 400) / max(miniPart(t).width * t.size.width, 1), visible: 1).res,
            fps: min(effectiveMaxHz, 60))
        // No video has more than 60 pictures a second; a page that draws 120 beside it cost the window
        // server a second full stream (800 Mpx/s).
    }
    func endMini() {
        guard let m = mini else { return }
        let wasPip = m.tile === pip
        m.tile.miniCrop = nil
        leavePip()
        mini = nil
        if wasPip { m.tile.stop() }
        log("mini: gone")
        sink(m, Tokens.panelClose) { m.picture.contents = nil }
    }
    func miniMenu(_ m: MiniPlayer) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title: String, _ icon: String, _ a: Selector, _ tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: a, keyEquivalent: "")
            i.image = Copy.icon(icon)
            i.target = self
            i.tag = tag
            return i
        }
        let sizes = NSMenu(title: Copy.Mini.size)
        let names = [Copy.Mini.small, Copy.Mini.medium, Copy.Mini.large]
        for (n, w) in zip(names, [280, 400, 560]) {
            let i = item(n, "", #selector(miniSizeItem(_:)), w)
            i.state = abs(miniWide - CGFloat(w)) < 1 ? .on : .off
            sizes.addItem(i)
        }
        let size = NSMenuItem(title: Copy.Mini.size, action: nil, keyEquivalent: "")
        size.submenu = sizes
        size.image = Copy.icon("videoSize")
        let on = m.player.toolTip == Copy.Mini.pause
        for i in [
            item(on ? Copy.Mini.pause : Copy.Mini.play, on ? "videoPause" : "videoPlay", #selector(playPauseVideo)),
            item(Copy.Mini.go, "goVideo", #selector(goVideo)), size, .separator(),
            item(Copy.Strip.copyLink(1), "copyLink", #selector(copyLinkItem(_:)), Int(m.tile.id)),
            item(Copy.Strip.share, "share", #selector(shareItem(_:)), Int(m.tile.id)), .separator(),
            item(Copy.Mini.close, "closeWindow", #selector(closeVideo)),
        ] { menu.addItem(i) }
        return menu
    }
    @objc func miniSizeItem(_ i: NSMenuItem) {
        miniWide = CGFloat(i.tag)
        saveMini()
        settled = false
    }
    /// In the corner: its own button. In its window: as the playing bar's button does.
    @objc func playPauseVideo() { if let mini { mini.playPause() } else if let t = videoTrack { playPause(t) } }
    /// Paused, its window is still the one to play again, as long as the playing bar keeps it.
    var videoTrack: Track? {
        (videoTile?.id ?? videoHeld).flatMap { id in playing.first { $0.tile == id && reaches($0) } }
    }
    @objc func closeVideo() { mini?.close() }
    /// The window that plays a video, in the corner or not: View > Go to Playing Video and its key.
    var videoTile: Tile? {
        mini.flatMap { $0.tile === pip ? nil : $0.tile }
            ?? tiles.values.filter { $0.videoAt > 0 }.max { ($0.videoAt, $0.soundAt) < ($1.videoAt, $1.soundAt) }
    }  // two that play: the one that began last
    @objc func goVideo() {
        if let m = mini, m.tile !== pip {
            m.go()
        } else if let t = videoTile {
            leaveTile()
            jump(to: t)
        }
    }
}
