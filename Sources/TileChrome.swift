// TileChrome: what a tile wears around its picture: the name strip (key cap, colour dot, name, close mark), the
// shared shadow, focus ring, colour, hover and the strip's right-click menu (DESIGN.md 1 and 4). Per frame a strip
// gets position and transform (a coloured tile its 1 point edge); layout of its parts only on a change of name, key
// or colour.
import AppKit

enum Chrome {
    /// The one shadow picture all tiles share, a 9-slice (`contentsCenter`): black, blur 24, offset 0,-8, at
    /// 0.75 (the dragged strength). A tile shows it at rest by opacity (0.45 of 0.75, Paper 0.24). The middle
    /// is cut out so a fading tile shows no black slab. Then a contact line, blur 1.5 at 0.6, tight on the
    /// edge.
    static let margin: CGFloat = 56
    /// Matches macOS 26+ 16 pt continuous window corners plus 1 pt of dark AA fringe so corners clip cleanly
    /// with zero interior loss and zero extra compositor passes.
    static let radius: CGFloat = {
        if #available(macOS 26.0, *) { return 17 }
        return 10
    }()
    static let side = 2 * (margin + radius) + 2
    static let shadow: CGImage? = {
        let k: CGFloat = 2
        let inner = (side - 2 * margin) * k  // pixels: Core Graphics does not scale shadow values by the transform
        guard let c = Backgrounds.context(Int(side * k), Int(side * k)) else { return nil }
        let shape = CGPath(
            roundedRect: CGRect(x: margin * k, y: margin * k, width: inner, height: inner), cornerWidth: radius * k,
            cornerHeight: radius * k, transform: nil)
        c.setShadow(
            offset: CGSize(width: 0, height: -8 * k), blur: 24 * k, color: NSColor(white: 0, alpha: 0.75).cgColor)
        c.addPath(shape)
        c.setFillColor(.black)
        c.fillPath()
        c.setShadow(offset: .zero, blur: 1.5 * k, color: NSColor(white: 0, alpha: 0.6).cgColor)
        c.addPath(shape)
        c.fillPath()
        c.setShadow(offset: .zero, blur: 0, color: nil)
        c.setBlendMode(.clear)
        c.addPath(shape)
        c.fillPath()
        return c.makeImage()
    }()
    /// Pre-baked 9-slice focus glow per colour (blur 8, alpha 0.30, centre cleared): gives the same soft halo around
    /// the focused window without a live offscreen shadow pass over a 120 Hz tile.
    static let glowMargin: CGFloat = 20, glowRadius: CGFloat = radius + 2, glowSide = 2 * (glowMargin + glowRadius) + 2
    private static var glowCache: [String: CGImage] = [:]
    static func glow(for color: NSColor) -> CGImage? {
        let s = color.usingColorSpace(.sRGB) ?? color
        let key = String(
            format: "%.3f,%.3f,%.3f", s.redComponent, s.greenComponent, s.blueComponent)
        if let hit = glowCache[key] { return hit }
        if glowCache.count >= 16 { glowCache.removeAll(keepingCapacity: true) }
        let k: CGFloat = 2
        let inner = (glowSide - 2 * glowMargin) * k
        guard let c = Backgrounds.context(Int(glowSide * k), Int(glowSide * k)) else { return nil }
        let shape = CGPath(
            roundedRect: CGRect(x: glowMargin * k, y: glowMargin * k, width: inner, height: inner),
            cornerWidth: glowRadius * k, cornerHeight: glowRadius * k, transform: nil)
        c.setShadow(offset: .zero, blur: 8 * k, color: s.withAlphaComponent(0.30).cgColor)
        c.addPath(shape)
        c.setFillColor(s.cgColor)
        c.fillPath()
        c.setShadow(offset: .zero, blur: 0, color: nil)
        c.setBlendMode(.clear)
        c.addPath(shape)
        c.fillPath()
        guard let img = c.makeImage() else { return nil }
        glowCache[key] = img
        return img
    }
    /// Per-ring 9-slice glow sublayer so multiple CanvasView instances never share a single CALayer.
    static func ringGlow(in ring: CALayer) -> CALayer {
        if let existing = ring.sublayers?.first(where: { $0.name == "ringGlow" }) { return existing }
        let l = CALayer()
        l.name = "ringGlow"
        l.contentsScale = 2
        let c = (glowMargin + glowRadius) / glowSide
        l.contentsCenter = CGRect(x: c, y: c, width: 2 / glowSide, height: 2 / glowSide)
        l.actions = still("position", "bounds", "transform", "contents", "opacity", "hidden")
        l.isHidden = true
        ring.insertSublayer(l, at: 0)
        return l
    }
    /// A layer's actions with no implicit animation for the keys named: a change of them shows at once.
    static func still(_ keys: String...) -> [String: CAAction] {
        var map = [String: CAAction]()
        let null = NSNull() as CAAction
        for k in keys {
            map[k] = null
            // CALayer.frame is computed from position + bounds; disabling only "frame" still triggers 250 ms CA lag.
            if k == "frame" {
                map["position"] = null
                map["bounds"] = null
            }
        }
        return map
    }
    // the focus ring and the pick ring
    static let ringActions = still("position", "bounds", "borderWidth", "cornerRadius", "borderColor")
    // the strip's right end: Hide, Focus, More (`⋯`) and Close, 22 points each and 8 of air
    static let actions: CGFloat = 96
    static let mapBlock: CGFloat = 0.38  // a window's block on the map, of the ink, when it has no colour
    /// The close mark (`xmark`) in the theme's ink: one picture for every strip, made again only on a theme change.
    /// 11 points medium: the one size and weight of the strip's marks (close, Fit, Window Size, sound), taste-apple 6.
    static func mark(
        _ ink: NSColor, _ symbol: String = "xmark", _ what: String = Copy.Strip.closeMark, size: CGFloat = 11,
        weight: NSFont.Weight = .medium
    ) -> Any? {  // also the stack badge, the placeholder's, the state cards'
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(
            NSImage.SymbolConfiguration(paletteColors: [ink]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: what)?.withSymbolConfiguration(cfg)?
            .layerContents(forContentsScale: markScale)
    }
    /// A mark has 2 pixels a point on every screen, and so must its layer: with the scale of a screen that is not Retina it
    /// was twice as big.
    static let markScale: CGFloat = 2
    /// Cached colour dot swatches so right-clicking a tile never redraws 9 NSImages.
    private static var swatchCache: [String: NSImage] = [:]
    /// The dot of a colour in a menu; None is an empty ring.
    static func swatch(_ c: NSColor?, key: String? = nil) -> NSImage {
        let k = key ?? c?.description ?? "None"
        if let hit = swatchCache[k] { return hit }
        let img = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
            let p = NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5))
            if let c {
                c.setFill()
                p.fill()
            } else {
                NSColor.secondaryLabelColor.setStroke()
                p.lineWidth = 1
                p.stroke()
            }
            return true
        }
        swatchCache[k] = img
        return img
    }
    /// The text on a name pill of colour c: black or white, whichever has the larger WCAG contrast (all 8
    /// colours get black, 5.9 to 7.4:1).
    static func onColour(_ c: NSColor) -> NSColor {
        contrast(.black, 1, on: c) >= contrast(.white, 1, on: c) ? .black : .white
    }
    /// Per-canvas hover plate under the strip's action at the pointer so multiple views never steal one shared layer.
    private final class WeakPlate {
        weak var owner: CanvasView?
        let layer: CALayer
        init(owner: CanvasView) {
            self.owner = owner
            let l = CALayer()
            l.opacity = 0
            l.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
            l.cornerRadius = 5
            l.cornerCurve = .continuous
            l.actions = Chrome.still("position", "bounds", "backgroundColor")
            self.layer = l
        }
    }
    private static var plates: [ObjectIdentifier: WeakPlate] = [:]
    private static weak var lastPlateCanvas: CanvasView?
    private static let fallbackPlate: CALayer = {
        let l = CALayer()
        l.opacity = 0
        l.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        l.cornerRadius = 5
        l.cornerCurve = .continuous
        l.actions = Chrome.still("position", "bounds", "backgroundColor")
        return l
    }()
    static func plate(for canvas: CanvasView) -> CALayer {
        let key = ObjectIdentifier(canvas)
        if let hit = plates[key], hit.owner === canvas {
            lastPlateCanvas = canvas
            return hit.layer
        }
        plates = plates.filter { $0.value.owner != nil }
        let holder = WeakPlate(owner: canvas)
        plates[key] = holder
        lastPlateCanvas = canvas
        return holder.layer
    }
    static var plate: CALayer {
        if let c = lastPlateCanvas { return plate(for: c) }
        return fallbackPlate
    }
}

extension CanvasView {
    /// Once per tile, in add(): its shadow under it, and for a real window the strip above it.
    func dress(_ t: Tile) {
        let still = Chrome.still("position", "bounds", "transform", "contents", "hidden", "backgroundColor")
        t.shadow.actions = Chrome.still("position", "bounds")  // opacity and transform ease with the lift
        t.shadow.contents = Chrome.shadow
        t.shadow.contentsScale = 2
        let c = (Chrome.margin + Chrome.radius) / Chrome.side
        t.shadow.contentsCenter = CGRect(x: c, y: c, width: 2 / Chrome.side, height: 2 / Chrome.side)
        t.shadow.bounds = t.layer.bounds.insetBy(dx: -Chrome.margin, dy: -Chrome.margin)
        t.shadow.position = t.layer.position
        t.shadow.opacity = shadowRest
        world.addSublayer(t.shadow)
        world.addSublayer(t.layer)
        invalidateZOrder()
        guard t.window != nil || t.id == 0 else { return }  // a real window, or a placeholder (Loader.swift)
        t.strip.anchorPoint = .zero
        t.strip.actions = still
        t.keyCap.cornerRadius = Tokens.Radius.keyCap
        t.keyCap.cornerCurve = .continuous
        t.keyText.font = Tokens.font(Tokens.keyCap)
        t.keyText.fontSize = Tokens.keyCap.size
        t.keyText.alignmentMode = .center
        let scale = max(window?.backingScaleFactor ?? 2, 1)
        t.keyText.contentsScale = scale
        t.keyCap.addSublayer(t.keyText)
        t.dot.cornerRadius = 4
        // The strip's parts sit on y 16, 2 points over the strip's middle: 7 points of air to the tile, 3.5
        // clear of the focus ring (taste-apple 9).
        t.label.font = Tokens.font(Tokens.nameStrip)
        t.label.fontSize = Tokens.nameStrip.size
        t.label.contentsScale = scale
        t.label.truncationMode = .end
        t.label.anchorPoint = .zero
        t.label.bounds = CGRect(x: 0, y: 0, width: 260, height: 16)
        t.label.position = CGPoint(x: 8, y: 7)  // 7: the 12 point text's middle on y 16
        t.closer.anchorPoint = .zero
        t.closer.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        t.closer.position.y = 8
        t.closer.contentsGravity = .center
        t.closer.contentsScale = Chrome.markScale
        t.closer.contents = closeMark
        t.closer.opacity = 0
        t.mono.cornerRadius = 8
        t.mono.isHidden = true
        t.mono.addSublayer(t.monoText)
        for m in [t.hideMark, t.backMark, t.focusMark, t.moreMark, t.shotMark, t.recMark, t.stateMark] {
            m.anchorPoint = .zero
            m.bounds = CGRect(x: 0, y: 0, width: 18, height: 16)
            m.position.y = 8
            m.contentsGravity = .center
            m.contentsScale = Chrome.markScale
        }
        t.stateMark.bounds.size.width = 16
        t.stateMark.isHidden = true
        t.backMark.isHidden = true
        t.shotMark.isHidden = true
        t.recMark.isHidden = true
        t.recBadge.anchorPoint = .zero
        t.recBadge.bounds = CGRect(x: 0, y: 0, width: 56, height: 18)
        t.recBadge.position.y = 7
        t.recBadge.cornerRadius = 9
        t.recBadge.cornerCurve = .continuous
        t.recBadge.borderWidth = 1
        t.recBadge.isHidden = true
        t.recDot.frame = CGRect(x: 7, y: 6, width: 6, height: 6)
        t.recDot.cornerRadius = 3
        t.recBadgeText.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        t.recBadgeText.fontSize = 10.5
        t.recBadgeText.alignmentMode = .left
        t.recBadgeText.contentsScale = scale
        t.recBadgeText.frame = CGRect(x: 17, y: 2, width: 35, height: 14)
        t.recBadgeText.string = "00:00"
        t.recBadge.addSublayer(t.recDot)
        t.recBadge.addSublayer(t.recBadgeText)
        t.browserMark.anchorPoint = .zero
        t.browserMark.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        t.browserMark.position.y = 8
        t.browserMark.contentsGravity = .resizeAspect
        t.browserMark.staysSharpWhenSmaller()
        t.browserMark.contentsScale = scale
        t.browserMark.isHidden = true
        t.focusMark.contents = headMarks["focus"]
        t.backMark.contents = headMarks["back"]
        t.moreMark.contents = headMarks["more"]
        t.shotMark.contents = headMarks["shot"]
        t.recMark.contents = headMarks["rec"]
        paintHideMark(t)
        paintCaptureBadge(t)
        for m in [t.hideMark, t.backMark, t.focusMark, t.moreMark, t.shotMark, t.recMark] { m.opacity = 0 }
        t.monoText.font = Tokens.font(Tokens.monoLetter)
        t.monoText.fontSize = Tokens.monoLetter.size
        t.monoText.alignmentMode = .center
        t.monoText.contentsScale = scale
        let clip = CALayer()
        clip.anchorPoint = .zero
        clip.masksToBounds = true
        // Origin at the strip's, so the label keeps its coordinates; a bounds change here draws nothing
        // (layoutLabel).
        clip.addSublayer(t.label)
        t.actionsBox.anchorPoint = .zero
        t.actionsBox.position = .zero
        t.actionsBox.actions = still
        t.actionsBox.isHidden = true
        for l in [
            t.keyCap, t.keyText, t.browserMark, t.mono, t.monoText, t.dot, clip, t.label, t.stateMark,
            t.recBadge, t.recDot, t.recBadgeText,
            t.shotMark, t.recMark, t.backMark, t.hideMark, t.focusMark, t.moreMark, t.closer,
        ] {
            l.actions = still
            if l === t.shotMark || l === t.recMark || l === t.backMark || l === t.hideMark || l === t.focusMark
                || l === t.moreMark || l === t.closer
            {
                t.actionsBox.addSublayer(l)
            } else if l !== t.keyText, l !== t.monoText, l !== t.label, l !== t.recDot, l !== t.recBadgeText {
                t.strip.addSublayer(l)
            }
        }
        t.strip.addSublayer(t.actionsBox)
        t.keyCap.actions?["backgroundColor"] = nil  // the cap's colour eases with the focus (focusRingFade)
        world.addSublayer(t.strip)
        paintCap(t)
        paintColour(t)
        updateStateMark(t)
    }

    /// The eye in the strip says what a click on it does.
    func paintHideMark(_ t: Tile) {
        t.hideMark.contents = headMarks[isConcealed(t) ? "reveal" : "conceal"]
        if inSplit(t) { paintSeamEyes() }
    }
    /// Styles the persistent live-recording capsule on `t.strip` with >= 4.5:1 text contrast on dark and light themes.
    func paintCaptureBadge(_ t: Tile, hovered: Bool = false) {
        let light = Settings.shared.theme.light
        let dangerInk = Tokens.danger(light: light)
        let dangerFill = Tokens.dangerFill(light: light)
        let baseFill = dangerFill.withAlphaComponent(hovered ? (light ? 0.20 : 0.28) : (light ? 0.12 : 0.18))
        let borderAlpha: CGFloat = highContrast ? 0.90 : (hovered ? 0.72 : 0.45)
        t.recBadge.backgroundColor = baseFill.cgColor
        t.recBadge.borderColor = dangerInk.withAlphaComponent(borderAlpha).cgColor
        t.recDot.backgroundColor = dangerFill.cgColor
        t.recBadgeText.foregroundColor = dangerInk.cgColor
    }
    func pressRecBadge(_ t: Tile?, _ down: Bool) {
        guard let t else { return }
        let k: CGFloat = down && !calm ? 0.97 : 1
        guard t.recBadge.affineTransform().a != k else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.press)
        CATransaction.setAnimationTimingFunction(easeOut)
        t.recBadge.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
        CATransaction.commit()
    }
    /// Priority state-mark icon key: audio/recording > Watch for Changes > Always-Live pin > power-saver leaf.
    func stateMarkKey(_ t: Tile) -> String? {
        let pinned = isPinnedLive(t)
        if t.media == .recording { return "recording" }
        if t.media == .audio { return pinned ? "audioPin" : "audio" }
        if isWatchingPage(t.id) { return "watch" }
        if pinned { return "pin" }
        if t.paused == .shared { return "saver" }
        return nil
    }
    /// Single source of truth for state-mark visibility: hides below 120 pt (96 pt for live audio/recording) so
    /// narrow split halves and zoomed-out tiles never lose title space to a saver leaf. Uses `contents != nil`
    /// (owned by `updateStateMark`) so `layoutStrip` never unhides the leaf before `setSaver` initializes `peekPx`.
    func shouldShowStateMark(_ t: Tile, stripWidth W: CGFloat) -> Bool {
        let minW: CGFloat = (t.media == .audio || t.media == .recording) ? 96 : 120
        return W >= minW && t.stateMark.contents != nil
    }
    /// Single priority left-side status indicator: audio/recording > Always-Live pin > power-saver leaf.
    func updateStateMark(_ t: Tile, animate: Bool = false) {
        let key = stateMarkKey(t)
        let W = t.layer.bounds.width * cam.scale
        let wasHidden = t.stateMark.isHidden
        t.stateMark.contents = key.flatMap { headMarks[$0] }
        let show = shouldShowStateMark(t, stripWidth: W)
        let animatedIn = show && animate && wasHidden
        if show {
            if animatedIn {
                t.stateMark.blend(hidden: false, Tokens.focusRingFade)
            } else {
                t.stateMark.removeAnimation(forKey: "blend")
                t.stateMark.isHidden = false
            }
        } else {
            t.stateMark.removeAnimation(forKey: "blend")
            t.stateMark.isHidden = true
        }
        if wasHidden != t.stateMark.isHidden { layoutStrip(t, keepStateBlend: animatedIn) }
    }

    /// Consolidated strip layout (max 3 left slots, 3 right hover icons):
    /// Left: [keyCap (colour-tinted) or dot] [single priority stateMark] [profile initial] [title].
    /// Custom names replace the page title directly so the strip never shows duplicate text.
    func layoutStrip(_ t: Tile, animated: Bool = false, keepStateBlend: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        t.stripIconsDirty = false
        let x0 = t.label.position.x
        var x: CGFloat = 8
        let key = t.keyText.string as? String ?? ""
        let c = colour(t)
        t.keyCap.blend(hidden: key.isEmpty)
        if !key.isEmpty {
            let w = max(
                ((key as NSString).size(withAttributes: [.font: Tokens.font(Tokens.keyCap)]).width + 10).rounded(.up),
                18)  // one digit: a square
            t.keyCap.frame = CGRect(x: x, y: 7, width: w, height: 18)
            t.keyText.frame = CGRect(x: 0, y: -0.5, width: w, height: 16)
            t.dot.blend(hidden: true)
            x += w + 6
        } else if let c {
            t.dot.backgroundColor = c.cgColor
            t.dot.frame = CGRect(x: x, y: 12, width: 8, height: 8)
            t.dot.blend(hidden: false)
            x += 14
        } else {
            t.dot.blend(hidden: true)
        }
        let stripW = t.layer.bounds.width * cam.scale
        let showState = shouldShowStateMark(t, stripWidth: stripW)
        if !keepStateBlend || !showState {
            t.stateMark.removeAnimation(forKey: "blend")
        }
        t.stateMark.isHidden = !showState
        t.stateMark.position.x = showState ? x : -100
        if showState { x += 21 }
        let showIcon = shouldShowBrowserIcon(t, stripWidth: stripW)
        t.browserMark.removeAnimation(forKey: "blend")
        t.browserMark.isHidden = !showIcon
        if showIcon {
            t.browserMark.frame = CGRect(x: x, y: 8, width: 16, height: 16)
            x += 22
        }
        let showMono = shouldShowMono(t, stripWidth: stripW)
        if animated {
            t.mono.blend(hidden: !showMono)
        } else {
            // Drop any lingering opacity/hidden animation so narrow tiles never flash the monogram over the title.
            t.mono.removeAnimation(forKey: "blend")
            t.mono.isHidden = !showMono
        }
        if showMono {
            t.mono.frame = CGRect(x: x, y: 8, width: 16, height: 16)
            t.monoText.frame = CGRect(x: 0, y: -1, width: 16, height: 15)
            x += 22
        }
        t.label.position.x = x
        layoutLabel(t)
        if animated, t.strip.opacity > 0, !calm {
            let dx = x0 - t.label.position.x
            if dx != 0 {
                let a = CABasicAnimation(keyPath: "position.x")
                a.isAdditive = true
                a.fromValue = dx
                a.toValue = 0
                a.duration = Tokens.stripChange
                a.timingFunction = easeOut
                t.label.add(a, forKey: "slide")
            }
        }
        CATransaction.commit()
    }

    /// Puts a tile's centre at p with what hangs on it: shadow, strip, ring. Inside the caller's transaction.
    func put(_ t: Tile, _ p: CGPoint) {
        t.layer.position = p
        t.shadow.position = p
        layoutLabel(t)
        if focus === t || picked === t { layoutRing(moving: drag != nil) }
    }
    func isTopTile(_ t: Tile) -> Bool {
        guard t.layer.superlayer === world, pile(t) == nil, split(of: t) == nil,
            let subs = world.sublayers, let ti = subs.lastIndex(where: { $0 === t.layer })
        else { return false }
        let above = subs[(ti + 1)...]
        if above.isEmpty { return true }
        var aboveIDs = Set<ObjectIdentifier>()
        for l in above { aboveIDs.insert(ObjectIdentifier(l)) }
        return !tiles.values.contains { $0 !== t && aboveIDs.contains(ObjectIdentifier($0.layer)) }
    }
    /// The tile, its shadow and its strip on top of the others, with its whole pile in pile order; the rings
    /// stay just above their tiles.
    func raise(_ t: Tile) {
        let cards = (pile(t) ?? [t]).reversed()
        let isSplit = split(of: t) != nil
        // The halves of a split lie on one level so neither shadow falls on the other; every card's strip
        // (including the pile's opener on top) sits strictly above every card layer in the pile.
        if isSplit {
            for c in cards where c.shadow.superlayer === world { world.addSublayer(c.shadow) }
            for c in cards where c.layer.superlayer === world { world.addSublayer(c.layer) }
        } else {
            for c in cards {
                for l in [c.shadow, c.layer] where l.superlayer === world { world.addSublayer(l) }
            }
        }
        for c in cards where c.strip.superlayer === world { world.addSublayer(c.strip) }
        if let f = focus, ring.superlayer != nil {
            ring.zPosition = 0
            world.insertSublayer(ring, above: topLayerForRing(f))
        }
        if let p = picked, pickRing.superlayer != nil {
            pickRing.zPosition = 0
            world.insertSublayer(pickRing, above: topLayerForRing(p))
        }
        if let id = overviewFocusID, let o = tiles[id], overviewRing.superlayer != nil {
            overviewRing.zPosition = 0
            world.insertSublayer(overviewRing, above: topLayerForRing(o))
        }
        if let h = haloed, halo.superlayer != nil {
            halo.zPosition = 0
            world.insertSublayer(halo, above: topLayerForRing(h))
        }
        invalidateZOrder()
    }

    /// Returns the topmost tile layer among a tile and its Split pair sibling so focus/selection rings render cleanly
    /// above both halves and never disappear along the center seam when zoomed out.
    func topLayerForRing(_ t: Tile) -> CALayer {
        guard let p = split(of: t), let lt = tiles[p.left], let rt = tiles[p.right],
            let subs = world.sublayers,
            let li = subs.firstIndex(where: { $0 === lt.layer }),
            let ri = subs.firstIndex(where: { $0 === rt.layer })
        else { return t.layer }
        return li >= ri ? lt.layer : rt.layer
    }

    // MARK: focus ring: 1
    // 5 points of accent (2.5 with Increase Contrast), 2 points outside the tile, at any zoom. A coloured
    // window's is 3 points of its colour: no second colour beside it. Per frame it gets a frame; its border
    // width and corner radius only when 10% off while moving (a change of either redraws it), and exactly at
    // rest.
    func focusChanged(_ old: Tile?) {
        endDirect()  // Presenter.swift: only the window you work in
        hideHead()  // FocusMode.swift: another window
        if let o = old { paintCap(o) }
        // a colour only: nothing eases on the others, a flight may be on its way
        for u in [old, focus].compactMap({ $0 }) where u.edgeWidth > 1 { paintEdge(u, Tokens.focusRingFade) }
        layoutHover()
        ring.leaveGhost()
        // dimmed for a window outside an open stack (dimOthers): now it goes to a card, or the stack is
        // closed
        ring.removeAnimation(forKey: "fan")
        guard let t = focus else { return ring.removeFromSuperlayer() }
        if !historyMove { history.push(t.id) }  // Switcher.swift: back and forward
        paintCap(t)
        paintRing()
        if ring.superlayer == nil {
            ring.actions = Chrome.ringActions
            ring.cornerCurve = .continuous
        }
        ring.opacity = 1  // a close (Loader.swift) may have faded it with the tile
        ring.zPosition = 0
        world.insertSublayer(ring, above: topLayerForRing(t))
        if let c = pile(t) { ensurePileStripsAboveLayers(c) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutRing()
        CATransaction.commit()
        let a = CABasicAnimation(keyPath: "opacity")  // focus.ring: ease-out
        a.fromValue = 0
        a.toValue = 1
        a.duration = Tokens.focusRingFade
        a.timingFunction = easeOut
        if !(bg.isHidden || chosen.contains(t.id) || hidesFocusChrome(t)) {
            ring.add(a, forKey: "in")
        }
    }
    /// Visual-only predicate: rings and custom color borders belong strictly to zoomed-out Overview, never to
    /// focused, active, split, or near-full zoomed-in tiles. Leaves `locked` (scroll-locking physics) untouched.
    func hidesFocusChrome(_ t: Tile) -> Bool {
        if bg.isHidden || fills(t) || splitPair?.has(t.id) == true || inside === t { return true }
        let view = fly?.to ?? steering?.to ?? cam
        let tv = tileView(t)
        let scaleMatch = abs(log(max(view.scale, 0.001) / max(tv.scale, 0.001))) < 0.08
        let r = view.toView(t.layer.frame)
        let dominates = r.width >= bounds.width * 0.72 || r.height >= bounds.height * 0.72
        return scaleMatch && dominates && r.intersects(bounds)
    }
    func layoutOverviewRing() {
        let s = max(cam.scale, 0.01)
        guard let id = overviewFocusID, let t = tiles[id], !isHiddenCard(t), !bg.isHidden else {
            overviewRing.removeFromSuperlayer()
            return
        }
        if overviewRing.superlayer == nil {
            overviewRing.actions = Chrome.ringActions
            overviewRing.cornerCurve = .continuous
        }
        let w = Tokens.focusRing
        let out = (2 + w) / s
        overviewRing.borderColor = Tokens.accent.cgColor
        overviewRing.borderWidth = w / s
        overviewRing.frame = block(t).insetBy(dx: -out, dy: -out)
        overviewRing.cornerRadius = Chrome.radius * t.zoom + out
        overviewRing.opacity = 1
        overviewRing.zPosition = 0
        world.insertSublayer(overviewRing, above: topLayerForRing(t))
        if let c = pile(t) { ensurePileStripsAboveLayers(c) }
    }
    /// No ring on the window you work in: it is selected, it fills the view, or a stack is open. There the ring is on the
    /// card that Return opens, and two alike did not say which.
    private var ringHidden: Bool {
        bg.isHidden || fan != nil && picked != nil
            || focus.map { chosen.contains($0.id) || hidesFocusChrome($0) } ?? true
    }
    func layoutRing(moving: Bool = false) {
        let s = max(cam.scale, 0.01)
        for (r, t) in [(pickRing, picked), (halo, haloed), (ring, focus), (launchRing, launchRingTile)] {
            guard let t, r.superlayer != nil else { continue }
            let w = r === ring && t.edgeWidth > 1 ? Tokens.colourRing : ringWidth
            let out = (2 + w) / s
            // what a tap opens: a split is one, the window with the keyboard is one of its two
            let one = r === ring || r === launchRing || r === pickRing && holdsOne
            r.frame = (one ? t.layer.frame : block(t)).insetBy(dx: -out, dy: -out)
            if !moving || abs(r.borderWidth * s / w - 1) > 0.1 {
                r.borderWidth = w / s
                r.cornerRadius = Chrome.radius * t.zoom + out
            }
            if r === ring {
                if r.shadowOpacity != 0 { r.shadowOpacity = 0 }
                let glowOn = !solidMaterials && !highContrast && !HotSettings.shared.themeLight
                let hideRing = ringHidden
                let g = Chrome.ringGlow(in: r)
                if glowOn && !hideRing {
                    if g.contents == nil { g.contents = Chrome.glow(for: focus.flatMap(colour) ?? Tokens.accent) }
                    g.isHidden = false
                    g.position = CGPoint(x: r.bounds.midX, y: r.bounds.midY)
                    let wantW = r.bounds.width * s + 2 * Chrome.glowMargin
                    let wantH = r.bounds.height * s + 2 * Chrome.glowMargin
                    if !moving || g.bounds.width == 0
                        || abs(g.bounds.width - wantW) / max(wantW, 1) > 0.1
                        || abs(g.bounds.height - wantH) / max(wantH, 1) > 0.1
                    {
                        g.bounds = CGRect(x: 0, y: 0, width: wantW, height: wantH)
                        g.setAffineTransform(CGAffineTransform(scaleX: 1 / s, y: 1 / s))
                    }
                } else if !g.isHidden {
                    g.isHidden = true
                }
            }
        }
        // In the window at about 100%, in focus, near-full, or split: no line around it at all; key cap keeps color.
        let nextBare = [focus, inside, full.flatMap { tiles[$0.id] }].compactMap { $0 }.first(where: hidesFocusChrome)
        if nextBare !== bare {
            let o = bare
            bare = nextBare
            for u in [o, bare].compactMap({ $0 }) { paintEdge(u, Tokens.focusRingFade) }
        }
        // Hide ring and glow on selected, full, split, or near-full active tiles.
        let hideRing = ringHidden
        ring.blend(hidden: hideRing, Tokens.focusRingFade)
        if hideRing { Chrome.ringGlow(in: ring).isHidden = true }
        layoutOverviewRing()
        for id in chosen {
            if let m = tiles[id]?.mark, !moving || abs(m.borderWidth * s / (2 * ringWidth) - 1) > 0.1 {
                m.fit(s, 2 * ringWidth)
            }
        }
    }
    func paintRing(_ d: Double = 0) {
        let color = focus.flatMap(colour) ?? Tokens.accent
        ring.tint(color.cgColor, d)
        ring.shadowOpacity = 0
        let g = Chrome.ringGlow(in: ring)
        if d > 0, !calm, !g.isHidden {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = d
            fade.timingFunction = easeOut
            g.add(fade, forKey: "glowTint")
        }
        g.contents = Chrome.glow(for: color)
    }
    /// The key cap: the window's colour, or the accent fill, with its text colour for the tile with the
    /// keyboard; else a tint of the colour, or the ink's faint fill.
    func paintCap(_ t: Tile) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.focusRingFade)
        CATransaction.setAnimationTimingFunction(easeOut)
        let on = focus === t
        let c = colour(t)
        let keyId = t.id != 0 ? String(t.id) : String(t.expect)
        let named = tileNames[keyId] != nil
        let labelAlpha =
            isWaking(t)
            ? Tokens.inkTertiary : (on || hovered === t || named ? Tokens.inkPrimary : Tokens.inkSecondary)
        t.label.ink(ink.withAlphaComponent(Tokens.onCanvas(labelAlpha)).cgColor, Tokens.focusRingFade)
        t.keyCap.backgroundColor =
            c?.cgColor
            ?? (on
                ? Tokens.accentFill(self)
                // on a see-through window it holds its number over any page
                : glassOn
                    ? Settings.shared.theme.base.withAlphaComponent(0.6).cgColor
                    : ink.withAlphaComponent(Tokens.keyCapFill).cgColor)
        t.keyText.ink(
            c.map { Chrome.onColour($0).cgColor }
                ?? (on ? Tokens.onAccent(self) : ink.withAlphaComponent(Tokens.onCanvas(Tokens.inkSecondary)).cgColor),
            Tokens.focusRingFade)
        t.mono.backgroundColor =
            glassOn
            ? Settings.shared.theme.base.withAlphaComponent(0.6).cgColor
            : ink.withAlphaComponent(highContrast ? max(Tokens.monogram, 0.24) : Tokens.monogram).cgColor
        t.mono.borderWidth = highContrast ? 0.75 : 0
        t.mono.borderColor = highContrast ? ink.withAlphaComponent(0.45).cgColor : nil
        t.monoText.ink(ink.withAlphaComponent(Tokens.inkPrimary).cgColor, Tokens.focusRingFade)
        CATransaction.commit()
    }

    // MARK: colour: a 2 point edge, which steps out into the focus ring with the keyboard; the key cap; the name's pill; the map block; kept in UserDefaults "colours" by window number, dropped with the names
    // No colour: the ink's hairline at the theme's strength (Theme.edge). A card under a stack's top: the ink
    // at 0.22. Increase Contrast: hairline 0.3 or more.
    func colour(_ t: Tile) -> NSColor? {
        let key = t.id != 0 ? String(t.id) : String(t.expect)
        return tileColours[key].flatMap { n in Tokens.tileColours.first { $0.name == n }?.color }
    }
    func setColour(_ t: Tile, _ name: String) {
        tileColours[String(t.id)] = name == "None" ? nil : name
        UserDefaults.standard.set(tileColours, forKey: "colours")
        paintEdge(t, Tokens.stripChange)
        paintCap(t)
        layoutStrip(t, animated: true)
        if focus === t {
            paintRing(Tokens.stripChange)
            layoutRing()
        }
        log("colour: window \(t.id) \(name.lowercased())")
    }
    func paintColour(_ t: Tile) {
        paintEdge(t)
        layoutStrip(t)
    }
    /// The edge and the map block only: also from dressStrips, at rest, when a card goes under or comes on top.
    func paintEdge(_ t: Tile, _ d: Double = 0) {
        let c = colour(t)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let e = highContrast ? max(tileEdge, 0.3) : tileEdge
        let edge =
            (bare === t || hidesFocusChrome(t))
            ? (c ?? ink).withAlphaComponent(0)
            : c.map { focus === t || t.mark != nil ? $0.withAlphaComponent(0) : $0 }
                ?? (t.window == nil && t.expect == 0
                    ? nil
                    : (isHiddenCard(t) || savedLoaderHidden.contains(ObjectIdentifier(t)))
                        ? ink.withAlphaComponent(Tokens.underEdge) : e > 0 ? ink.withAlphaComponent(e) : nil)
        t.edgeWidth = c == nil ? 1 : Tokens.colourEdge
        // selected: its line is the colour too
        t.mark?.paint(c ?? Tokens.accent, tick: c.map(Chrome.onColour) ?? .white)
        t.layer.tint(edge?.cgColor, d)
        t.layer.borderWidth = edge == nil ? 0 : t.edgeWidth / max(cam.scale, 0.01)
        mapBlocks[t.id]?.backgroundColor =
            (c?.withAlphaComponent(Tokens.mapColour) ?? ink.withAlphaComponent(Chrome.mapBlock)).cgColor
        CATransaction.commit()
    }

    // MARK: hover: the strip under the pointer gets primary ink and its actions, in 80 ms; the strip it leaves goes back in 150 ms
    // The view's own mouse-moved events, from a tracking area.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                    owner: self))
        }
    }
    override func mouseMoved(with e: NSEvent) {
        // drag: one carried out of a browser's header comes as moves (carry), and lights nothing on its way
        guard modal == nil, newWindowPopover == nil, drag == nil else {
            cornerCursor(nil)
            if toolTip != nil { toolTip = nil }
            return
        }
        let p = convert(e.locationInWindow, from: nil)
        let t = headerTile(at: p)
        let part = t.map { headerPart($0, p) }
        // Taste-apple 7: zoomed out, the tile under the pointer shows its strip's actions too, the bigger
        // target. The strip still owns the clicks.
        overMap(p)  // CanvasView+Map.swift
        // What is under the pointer half way through a zoom means nothing, and the marks, the ring and the
        // tip cost a frame there (9 of 24 zooms).
        guard fly == nil else { return }
        // Single zero-allocation hit-test shared across hover, outMark, showOpeners, and corner.
        let (underKind, hitTile) = underPointer(p)
        hover(at: p, header: t, hitTile: hitTile)
        hoverZone(at: t == nil && hitTile == nil && underKind != .bar ? p : nil)
        layoutHover()
        showPlate(t, part)
        let out = t == nil && underKind != .bar ? outMark(at: p) : nil
        hoverMark(out, cross: out.map { onCross($0, p) } == true)
        showOpeners(p, underKind: underKind, hitTile: .some(hitTile))
        peekAt(openerOn ?? t.flatMap { onBadge($0, p) ? $0 : nil })  // the peek of a stack (Stacks.swift)
        // The strip's tooltips: the view's own, there only while the pointer is on that part (headerPart,
        // as in mouseUp). The title's is the whole title.
        let tip = t.flatMap { t -> String? in
            if isWaking(t) { return Copy.Strip.preparing }
            switch part ?? "" {
            case "close": return Copy.Tip.close
            case "focus": return Copy.Strip.focusMark
            case "back": return Copy.tip(Copy.Tip.backToCanvas, "all")
            case "conceal": return Copy.Strip.hideTip(isConcealed(t))
            case "more": return Copy.Tip.tileMore
            case "shot": return Copy.tip(Copy.Capture.screenshotWindow, "screenshot")
            case "rec": return Copy.tip(Copy.Capture.recordWindow, "recordVideo")
            case "recBadge":
                let time = CaptureStorage.formattedDuration(activeVideoRecorder?.elapsedSeconds ?? 0)
                let body =
                    activeVideoRecorder?.isPaused == true
                    ? Copy.Capture.stripRecordingPausedTip(time) : Copy.Capture.stripRecordingTip(time)
                return Copy.tip(body, "recordVideo")
            case "state":
                let pinned = isPinnedLive(t)
                if t.media == .recording { return Copy.Strip.recording }
                if t.media == .audio { return pinned ? Copy.Strip.audioPinTip : Copy.Strip.audio }
                if isWatchingPage(t.id) { return "Watching for changes" }
                if pinned { return Copy.Strip.pinTip }
                if t.paused == .shared { return Copy.Strip.saver }
                return nil
            case "key": return Copy.Strip.keyTip(t.number)
            case "mono": return t.profile
            default:
                if isConcealed(t) { return baseName(t) }
                // Suppress native AppKit tooltip on Micro hover tags (< 110 pt) or whenever the title fits untruncated.
                let stripScreenW = t.layer.bounds.width * cam.scale
                if stripScreenW < 110, t.strip.backgroundColor != nil { return nil }
                let labelTruncated = !t.label.isHidden && t.label.bounds.width + 1 < t.titleW
                let hasCustomAlias = tileNames[String(t.id)] != nil
                if t.label.isHidden {
                    let visibleTitle = t.label.string as? String ?? ""
                    return visibleTitle.isEmpty ? nil : visibleTitle
                }
                guard labelTruncated || hasCustomAlias else { return nil }
                return [tileNames[String(t.id)], t.tabTitle ?? t.window?.title].compactMap { $0 }.joined(
                    separator: "\n")
            }
        }
        if toolTip != tip { toolTip = tip }
        cornerCursor(t == nil && openerOn == nil ? corner(at: p) : nil)
        updateQuickPeek(
            at: p, optionHeld: QuickPeekPolicy.isPureOptionHeld(e.modifierFlags),
            rawOptionHeld: e.modifierFlags.contains(.option))
    }
    override func mouseExited(with e: NSEvent) {
        focusGrabber?.clearApproach()
        dismissQuickPeek()
        overMap(nil)
        hover(nil)
        hoverZone(at: nil)
        hoverMark(nil)
        showPlate(nil, nil)
        peekAt(nil)
        showOpeners(CGPoint(x: -1e4, y: -1e4))
    }
    func hover(at p: CGPoint) {
        hover(at: p, header: headerTile(at: p), hitTile: inside == nil ? underPointer(p).1 : nil)
    }
    func hover(at p: CGPoint, header: Tile?, hitTile: Tile?) {
        let view = fly?.to ?? steering?.to ?? cam
        hover(
            header ?? mapTile
                ?? (inside == nil
                    ? hitTile.flatMap { $0.window != nil && !view.near(tileView($0)) ? $0 : nil }
                    : nil))
        // Any window not already centered at its near-full view can be hovered and tapped, including narrow
        // mobile/tablet windows in a 2-card fan whose height already sits at 100% scale.
    }
    func hover(_ to: Tile?) {
        // the edge of a card under a stack's top means the stack, as a click there does
        let to = openerOn != nil ? nil : to.flatMap { isHiddenCard($0) ? pile($0)?.first : $0 }
        // what lies outside an open stack is behind it: a press there closes the stack
        let t = to.flatMap { fan == nil || fanned($0.id) ? $0 : nil }
        guard t !== hovered else { return }
        if let i = t.flatMap({ fan?.pile.firstIndex(of: $0.id) }) {
            fan?.pick = i
            showPick(nil)
        }  // the pointer's ring takes over from the arrow keys', which go on from here
        let old = hovered
        if let old, old.strip.backgroundColor != nil {
            noteFloatingPillLeft(tileID: old.id)
        }
        hovered = t
        t?.hoverEnterAt = CACurrentMediaTime()  // the dwell counts from here, not from the next pass (updateLOD)
        layoutHover()
        if armedPageWatchCount > 0 { syncPageWatchBadges() }
        // the pass at rest warms the new one and lowers the old (warmth, CanvasView+LOD.swift): a click
        // then flies with no stream change
        if cam.scale < 0.5 { settled = false }
        for (u, on) in [(old, false), (t, true)] {
            guard let u else { continue }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            u.strip.zPosition = on ? 5 : 0
            layoutLabel(u)
            CATransaction.commit()
            CATransaction.begin()
            CATransaction.setAnimationDuration(on ? Tokens.hoverIn : Tokens.hoverOut)
            CATransaction.setAnimationTimingFunction(easeOut)
            let named = tileNames[String(u.id)] != nil
            let labelAlpha =
                isWaking(u)
                ? Tokens.inkTertiary : (on || focus === u || named ? Tokens.inkPrimary : Tokens.inkSecondary)
            u.label.ink(
                ink.withAlphaComponent(Tokens.onCanvas(labelAlpha)).cgColor,
                on ? Tokens.hoverIn : Tokens.hoverOut)
            // The centre mark hides too, like the other responsive buttons.
            let showActions = on && u.id != 0 && !isWaking(u)
            if showActions {
                u.actionsBox.isHidden = false
            } else {
                CATransaction.setCompletionBlock { [weak u] in
                    guard let u, u.closer.opacity == 0 else { return }
                    u.actionsBox.isHidden = true
                }
            }
            for m in [u.closer, u.moreMark, u.focusMark, u.hideMark, u.backMark, u.shotMark, u.recMark] {
                m.opacity = showActions ? 1 : 0
            }
            CATransaction.commit()
        }
    }
    /// The window a four-finger tap, Option-Tab, Command-0, Control-Option-Return and the keys of `aimed` act
    /// on: the one under your pointer, while the view shows it smaller than near full. The ring shows which;
    /// after a way out it comes with the next move of your hand, so the same tap again still goes back.
    func pointed() -> Tile? {
        guard drag == nil, resizing == nil, modal == nil, let t = inside ?? hovered, t.window != nil, !t.closing,
            tiles[t.id] === t
        else { return nil }
        return !(fly?.to ?? steering?.to ?? cam).near(tileView(t)) ? t : nil
    }
    /// What a key that names no window acts on: the one with the ring, else the one with the keyboard. A menu
    /// picked with the mouse: the keyboard's, for the pointer is on the menu.
    var aimed: Tile? { (byKey ? pointed() : nil) ?? focus }
    var byKey: Bool {
        hotNow
            || NSApp.currentEvent.map {
                $0.type == .keyDown && !$0.modifierFlags.isDisjoint(with: [.command, .control, .option])
            } ?? false
    }
    /// Its ring: the focus ring's shape in the ink, half as strong. None on the window with the keyboard, whose
    /// ring is the accent's. In 80 ms, out 150 ms.
    func layoutHover() {
        let t = pointed().flatMap {
            $0 === focus || $0 === inside || isHiddenCard($0) || bg.isHidden || inSplit($0) || hidesFocusChrome($0)
                ? nil : $0
        }
        if t !== haloed {
            halo.leaveGhost()
            haloed = t
            guard let t else { return halo.removeFromSuperlayer() }
            halo.actions = Chrome.ringActions
            halo.cornerCurve = .continuous
            halo.borderColor = ink.withAlphaComponent(highContrast ? 0.9 : 0.5).cgColor
            halo.zPosition = 0
            world.insertSublayer(halo, above: topLayerForRing(t))
            if let c = pile(t) { ensurePileStripsAboveLayers(c) }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layoutRing()
            CATransaction.commit()
        }
    }
    /// The hover plate for this canvas under the action at the pointer: close, size or centre of t's strip; else
    /// it fades. In 80 ms, out 150 ms, the key cap's faint ink.
    func showPlate(_ t: Tile?, _ part: String?) {
        let pl = Chrome.plate(for: self)
        var m: CALayer? = nil
        if let t {
            switch part {
            case "close": m = t.closer
            case "more": m = t.moreMark
            case "focus": m = t.focusMark
            case "back": m = t.backMark
            case "conceal": m = t.hideMark
            case "shot": m = t.shotMark
            case "rec": m = t.recMark
            default: break
            }
        }
        let nextBadge = part == "recBadge" && t?.recBadge.isHidden == false ? t : nil
        if nextBadge !== recBadgeHoveredTile {
            if let old = recBadgeHoveredTile { paintCaptureBadge(old, hovered: false) }
            recBadgeHoveredTile = nextBadge
            if let nextBadge { paintCaptureBadge(nextBadge, hovered: true) }
        }
        if m?.isHidden == true { m = nil }
        CATransaction.begin()
        CATransaction.setAnimationTimingFunction(easeOut)
        if let t, let m {
            let at = CGPoint(x: m.frame.midX, y: m.frame.midY)
            let sameStrip = pl.superlayer === t.strip
            let wasVisible = sameStrip && pl.opacity > 0.01
            if !sameStrip { t.strip.insertSublayer(pl, at: 0) }
            if pl.position != at {
                let fromX = pl.presentation()?.position.x ?? pl.position.x
                pl.position = at
                if wasVisible, !calm, abs(fromX - at.x) > 0.5 {
                    let glide = CABasicAnimation(keyPath: "position.x")
                    glide.fromValue = fromX
                    glide.toValue = at.x
                    glide.duration = Tokens.hoverOut
                    glide.timingFunction = easeOut
                    pl.add(glide, forKey: "glide")
                }
            }
            pl.backgroundColor = ink.withAlphaComponent(Tokens.keyCapFill).cgColor
            CATransaction.setAnimationDuration(Tokens.hoverIn)
            if pl.opacity != 1 { pl.opacity = 1 }
        } else {
            CATransaction.setAnimationDuration(Tokens.hoverOut)
            if pl.opacity != 0 { pl.opacity = 0 }
        }
        CATransaction.commit()
    }
    /// A press on an action: the plate to 0.97, back on the release (Tokens.press). Reduce Motion: no scale.
    func pressPlate(_ down: Bool) {
        let pl = Chrome.plate(for: self)
        let k: CGFloat = down && !calm ? 0.97 : 1
        guard pl.affineTransform().a != k else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.press)
        CATransaction.setAnimationTimingFunction(easeOut)
        pl.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
        CATransaction.commit()
    }

    // MARK: right-click a tile or its strip: Rename…, Colour, Close Window; several selected: what acts on them all
    // Right-click empty canvas: New Window Here, Arrange, Go to Window.
    override func rightMouseDown(with e: NSEvent) {
        clearForeignOverlayGrace()
        clearStaleShotGuardOnCanvasClick()
        let p = convert(e.locationInWindow, from: nil)
        if let pop = newWindowPopover, !pop.frame.contains(p) {
            closeNewWindowPopover(animated: true)
            return
        }
        pressedRim(p)
        let u = underPointer(p)  // as a left click finds its tile
        // The toolbar's padding, the map, the toast and the coach line: no menu of the tile or canvas under
        // them.
        if onBars(p) || u.0 == .bar { return }
        // In the window you work in the pointer is on the stage, and the menu is Chrome's.
        guard var t = u.1 ?? headerTile(at: p) else {
            if let zm = zoneContextMenu(at: p) {
                NSMenu.popUpContextMenu(zm, with: e, for: self)
                return
            }
            return canvasMenu(e, p)
        }
        guard t.id != 0 else { return }
        if isHiddenCard(t), let top = pile(t)?.first { t = top }
        endRename(commit: true)
        log("menu: window \(t.id), right-click, \(targets(t).count) windows")
        NSMenu.popUpContextMenu(tileMenu(t).withIcons, with: e, for: self)
    }
    func tileMenu(_ t: Tile) -> NSMenu {
        let m = NSMenu()
        let n = targets(t).count
        m.autoenablesItems = false
        func item(
            _ title: String, _ icon: String, _ a: Selector? = nil, _ sub: NSMenu? = nil, keyId: String? = nil
        ) {
            let k = keyId.map(Copy.key)
            let i = m.addItem(withTitle: title, action: a, keyEquivalent: k?.key ?? "")
            if let k { i.keyEquivalentModifierMask = Copy.mask(k) }
            i.image = Copy.icon(icon)
            i.target = self
            i.tag = Int(t.id)
            i.submenu = sub
        }
        let colours = NSMenu(title: Copy.Strip.colour)
        colourItems(for: t).forEach(colours.addItem)
        if n > 1 {  // several selected: what acts on them all
            m.addItem(.sectionHeader(title: Copy.Strip.selected(n)))
            let isPairedSplit = pickedStack.map { split(of: $0) != nil } == true
            if n == 2 {
                item(
                    isPairedSplit ? Copy.Strip.openSplit : Copy.Strip.split, "splitFocus",
                    #selector(splitPicksItem(_:)), keyId: "splitFocus")
            }
            item(Copy.Canvas.arrange, "arrange", nil, layoutItems())
            if pickedStack != nil {
                item(apart(t), "unstack", #selector(unstackItem(_:)), keyId: "unstack")
            } else {
                item(Copy.Strip.stack, "stack", #selector(stackPicks), keyId: "stackPicks")
            }
            item(Copy.Strip.colour, "colour", nil, colours)
            if n == 2, targets(t).allSatisfy({ !isConcealed($0) }) {
                let wipeItem = m.addItem(
                    withTitle: "Wipe Compare\u{2026}", action: #selector(wipeCompareSelectionItem(_:)),
                    keyEquivalent: "")
                wipeItem.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
                wipeItem.target = self
                wipeItem.tag = Int(t.id)
            }
            let newZone = m.addItem(
                withTitle: "New Zone from Selection", action: #selector(newZoneFromSelectionItem(_:)),
                keyEquivalent: "")
            newZone.image = NSImage(systemSymbolName: "rectangle.dashed", accessibilityDescription: nil)
            newZone.target = self
            newZone.tag = Int(t.id)
        } else {
            let halves = split(of: t) != nil
            if halves {  // Fit and Focus would both open it
                item(Copy.key("splitFocus").title, "splitFocus", #selector(focusItem(_:)), keyId: "splitFocus")
                item(Copy.key("swapSplit").title, "swapSplit", #selector(swapSidesItem(_:)), keyId: "swapSplit")
            } else if fills(t) {
                item(Copy.Tip.exitFocusTitle, "exitFocus", #selector(focusItem(_:)), keyId: "focus")
            } else {
                item(Copy.key("fit").title, "fit", #selector(fitItem(_:)), keyId: "fit")
                item(Copy.key("focus").title, "focus", #selector(focusItem(_:)), keyId: "focus")
            }
            item(Copy.Strip.rename, "rename", #selector(renameItem(_:)), keyId: "rename")
            if !halves { item(Copy.Strip.sizes, "size", nil, sizeMenu(t)) }
            item(Copy.Strip.colour, "colour", nil, colours)
            m.addItem(.separator())
            let pinned = isPinnedLive(t)
            let cap = maxPinnedLive
            let pinTitle =
                pinned
                ? Copy.Strip.stopLive
                : cap == 0 ? Copy.Strip.needMoreLive : Copy.Strip.keepLive(pinnedLive.count, cap)
            item(pinTitle, "pinLive", #selector(pinLiveItem(_:)))
            m.items.last?.isEnabled = pinned || canPinLive(t)
            m.items.last?.state = pinned ? .on : .off
            let isCompanion = isCompanionTile(t)
            if !isCompanion {
                let tabsItem = m.addItem(
                    withTitle: "Tabs\u{2026}", action: #selector(tabDrawerItem(_:)), keyEquivalent: "")
                tabsItem.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil)
                tabsItem.target = self
                tabsItem.tag = Int(t.id)
                if let bm = switchBrowserMenu(for: t) {
                    let bi = NSMenuItem(title: bm.title, action: nil, keyEquivalent: "")
                    bi.submenu = bm
                    bi.image = NSImage(
                        systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: bm.title)
                    m.addItem(bi)
                }
            }
            if !isConcealed(t) {
                m.addItem(.separator())
                item(Copy.key("screenshot").title, "screenshot", #selector(screenshotMenuItem(_:)), keyId: "screenshot")
                let recHere = activeVideoRecorder?.tileID == t.id
                item(
                    recHere ? Copy.Capture.stopRecording : Copy.key("recordVideo").title,
                    "recordVideo", #selector(recordMenuItem(_:)), keyId: "recordVideo")
                let cutItem = m.addItem(
                    withTitle: "Pin Live Cutout\u{2026}", action: #selector(pinCutoutItem(_:)), keyEquivalent: "")
                cutItem.image = NSImage(systemSymbolName: "crop", accessibilityDescription: nil)
                cutItem.target = self
                cutItem.tag = Int(t.id)

                let watchMenu = NSMenu(title: "Watch for Changes")
                watchMenu.autoenablesItems = false
                let curMode = pageWatchMode(for: t.id)
                for (title, mode) in [
                    ("Any Change", PageWatchMode.anyChange), ("Until Still", PageWatchMode.untilStill),
                ] {
                    let wi = watchMenu.addItem(
                        withTitle: title, action: #selector(watchModeItem(_:)), keyEquivalent: "")
                    wi.target = self
                    wi.tag = Int(t.id)
                    wi.representedObject = mode.rawValue
                    wi.state = curMode == mode ? .on : .off
                }
                if curMode != nil {
                    watchMenu.addItem(.separator())
                    let stop = watchMenu.addItem(
                        withTitle: "Stop Watching", action: #selector(stopWatchItem(_:)), keyEquivalent: "")
                    stop.target = self
                    stop.tag = Int(t.id)
                }
                let watchItem = NSMenuItem(title: "Watch for Changes", action: nil, keyEquivalent: "")
                watchItem.image = NSImage(systemSymbolName: "eye", accessibilityDescription: nil)
                watchItem.submenu = watchMenu
                m.addItem(watchItem)
            }
            if let p = splitPair.flatMap({ $0.has(t.id) ? $0 : nil }) ?? split(of: t),
                let l = tiles[p.left], let r = tiles[p.right],
                !isConcealed(l), !isConcealed(r)
            {
                let wipeItem = m.addItem(
                    withTitle: "Wipe Compare\u{2026}", action: #selector(wipeCompareItem(_:)), keyEquivalent: "")
                wipeItem.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
                wipeItem.target = self
                wipeItem.tag = Int(t.id)
            }
            m.addItem(.separator())
            // Stack With: every other tile by name (this tile's whole pile goes on top of that one's);
            // Unstack: only for a tile in a pile.
            for (title, icon, act) in [
                (Copy.Strip.stackWith, "stackWith", #selector(stackWithItem(_:))),
                (Copy.Strip.splitWith, "splitWith", #selector(splitWithItem(_:))),
                (Copy.Strip.swapWith, "swapWith", #selector(swapWithItem(_:))),
            ] where !halves || icon != "splitWith" {  // a split takes no third window
                let with = NSMenu(title: title)
                stackItems(for: t, act).forEach(with.addItem)
                item(title, icon, nil, with)
                m.items.last?.isEnabled = !with.items.isEmpty
            }
            if let cards = pile(t) {
                // of two, that is Unstack
                if cards.count > 2 { item(Copy.Strip.takeOut, "takeOut", #selector(takeOutItem(_:))) }
                item(apart(t), "unstack", #selector(unstackItem(_:)), keyId: "unstack")
                item(halves ? Copy.Strip.bothHalves : Copy.Strip.wholeStack, "stack", nil, wholeMenu(t, cards))
            }
        }
        let hidden = targets(t).allSatisfy(isConcealed)
        item(
            hidden ? Copy.Strip.reveal : Copy.Strip.conceal, hidden ? "reveal" : "conceal", #selector(concealItem(_:)),
            keyId: "conceal")
        let isCompanion = targets(t).allSatisfy(isCompanionTile)
        let isPulledOnly = n == 1 && isPulledCompanionTile(t)
        if !isCompanion {
            m.addItem(.separator())
            item(Copy.Strip.copyLink(n), "copyLink", #selector(copyLinkItem(_:)), keyId: "copyLink")  // Links.swift
            item(Copy.Strip.share, "share", #selector(shareItem(_:)), keyId: "share")
        }
        m.addItem(.separator())
        item(
            isPulledOnly ? Copy.Companion.sendBack : Copy.Strip.moveOut(n),
            "moveOut", #selector(moveOutItem(_:)), keyId: "moveOut")  // MoveOut.swift
        item(Copy.Strip.close(n), "closeWindow", #selector(closeItem(_:)), keyId: n == 1 ? "closeWindow" : nil)
        return m
    }
    /// What takes a stack or a split apart is called.
    func apart(_ t: Tile) -> String { split(of: t) != nil ? Copy.Strip.separate : Copy.Strip.unstack }
    /// The lines of the strip's menu that mean one card, for all of them.
    private func wholeMenu(_ t: Tile, _ cards: [Tile]) -> NSMenu {
        let m = NSMenu()
        let n = cards.count
        let hidden = cards.allSatisfy(isConcealed)
        for (title, icon, act) in [
            (
                hidden ? Copy.Strip.reveal : Copy.Strip.conceal, hidden ? "reveal" : "conceal",
                #selector(concealItem(_:))
            ),
            (Copy.Strip.copyLink(n), "copyLink", #selector(copyLinkItem(_:))),
            (Copy.Strip.moveOut(n), "moveOut", #selector(moveOutItem(_:))),
            (Copy.Strip.close(n), "closeWindow", #selector(closeItem(_:))),
        ] {
            let i = m.addItem(withTitle: title, action: act, keyEquivalent: "")
            i.image = Copy.icon(icon)
            i.target = self
            i.tag = Int(t.id)
            i.representedObject = Copy.Strip.wholeStack
        }
        return m
    }
    /// The windows a line of the strip's menu means: the stack or split, the selection, or the one.
    func meant(_ i: NSMenuItem) -> [Tile] {
        guard let t = tiles[CGWindowID(i.tag)] else { return [] }
        return i.representedObject as? String == Copy.Strip.wholeStack ? pile(t) ?? [t] : targets(t)
    }
    /// Stack With and Swap With: recent windows first, with a "More Windows" overflow submenu past 12 items so right-clicking
    /// stays sub-millisecond even with 500 open Chrome windows.
    func stackItems(for t: Tile, _ act: Selector = #selector(stackWithItem(_:))) -> [NSMenuItem] {
        // a split takes no third window
        let splits = act == #selector(splitWithItem(_:))
        guard !splits || split(of: t) == nil else { return [] }
        let mine = Set((pile(t) ?? [t]).map(\.id))
        let others = ordered.filter { !mine.contains($0.id) && (!splits || split(of: $0) == nil) }.sorted { a, b in
            a.used != b.used ? a.used > b.used : a.id < b.id
        }
        func row(_ o: Tile) -> NSMenuItem {
            let i = NSMenuItem(
                title: baseName(o).isEmpty ? Copy.Strip.fallback(o.number) : String(baseName(o).prefix(70)),
                action: act, keyEquivalent: "")
            i.target = self
            i.tag = Int(t.id)
            i.representedObject = o.id
            if let col = colour(o) { i.image = Chrome.swatch(col, key: tileColours[String(o.id)]) }
            return i
        }
        if others.count <= 14 { return others.map(row) }
        var out = others.prefix(12).map(row)
        let rest = others.dropFirst(12)
        let more = NSMenuItem(title: "More Windows (\(rest.count))\u{2026}", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: more.title)
        for o in rest.prefix(60) { sub.addItem(row(o)) }
        more.submenu = sub
        out.append(.separator())
        out.append(more)
        return out
    }
    func canvasMenu(_ e: NSEvent, _ p: CGPoint) {
        endRename(commit: true)
        let m = NSMenu()
        let here = m.addItem(withTitle: Copy.Canvas.newHere, action: #selector(newHereItem(_:)), keyEquivalent: "")
        here.image = Copy.icon("newWindow")
        here.target = self
        here.representedObject = NSValue(point: p)
        // Show profiles in a submenu so picking New Window Here does not dismiss and re-pop a second menu.
        if Settings.shared.string(.newWindowProfile).isEmpty {
            menuSpot = cam.toWorld(p)
            here.submenu = newWindowMenu()
        }  // an item with a submenu sends no action
        func item(_ id: String, _ a: Selector) {
            let i = Copy.menuItem(id, a)
            i.target = self
            m.addItem(i)
        }
        item("reopen", #selector(reopenClosed))
        if !movedOut.isEmpty {
            let one = outMark(at: p)?.expect ?? 0
            item("bringBack", #selector(bringBackItem(_:)))
            m.items.last?.title = Copy.Strip.bringBack(one == 0 ? movedOut.count : 1)
            m.items.last?.tag = Int(one)
        }
        m.addItem(.separator())
        item("selectAll", #selector(selectAll(_:)))
        let a = m.addItem(withTitle: Copy.Canvas.arrange, action: nil, keyEquivalent: "")
        a.image = Copy.icon("arrange")
        a.submenu = layoutItems()
        m.addItem(.separator())
        item("all", #selector(allItem))
        item("goto", #selector(gotoItem))
        if !ordered.isEmpty {
            m.addItem(.separator())
            let park = m.addItem(
                withTitle: "Park Workspace\u{2026}", action: #selector(parkWorkspaceItem), keyEquivalent: "")
            park.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: nil)
            park.target = self
        }
        log("menu: right-click on empty canvas")
        NSMenu.popUpContextMenu(m.withIcons, with: e, for: self)
    }
    @objc func newHereItem(_ i: NSMenuItem) {
        if let p = (i.representedObject as? NSValue)?.pointValue { askNewWindow(at: p) }
    }
    @objc func layoutItem(_ i: NSMenuItem) {
        guard Layout.allCases.indices.contains(i.tag) else { return }
        leaveTile()
        arrange(Layout.allCases[i.tag])
    }
    @objc func gotoItem() { openSwitcher() }
    @objc func allItem() { fitAll() }
    @objc func fitItem(_ i: NSMenuItem) {
        if let t = tiles[CGWindowID(i.tag)] {
            leaveTile()
            endFull()
            jump(to: t)
        }
    }
    @objc func focusItem(_ i: NSMenuItem) {
        if let t = tiles[CGWindowID(i.tag)] {
            leaveTile()
            focusWindow(t)
        }
    }
    /// The 8 colours with their dot, then None; a check mark on the tile's own.
    func colourItems(for t: Tile?) -> [NSMenuItem] {
        guard let t else {
            let i = NSMenuItem(title: Copy.Strip.noWindow, action: nil, keyEquivalent: "")
            i.isEnabled = false
            return [i]
        }
        let now = tileColours[String(t.id)] ?? "None"
        return Tokens.tileColours.flatMap { c -> [NSMenuItem] in
            let i = NSMenuItem(title: c.name, action: #selector(colourItem(_:)), keyEquivalent: "")
            i.target = self
            i.tag = Int(t.id)
            i.representedObject = c.name
            i.image = Chrome.swatch(c.color, key: c.name)
            i.state = c.name == now ? .on : .off
            return c.color == nil ? [.separator(), i] : [i]
        }
    }
    @objc func renameItem(_ i: NSMenuItem) {
        if let t = tiles[CGWindowID(i.tag)] {
            leaveTile()
            rename(t)
        }
    }
    @objc func closeItem(_ i: NSMenuItem) { requestClose(meant(i)) }
    @objc func takeOutItem(_ i: NSMenuItem) { if let t = tiles[CGWindowID(i.tag)] { takeOut(t) } }
    @objc func swapSidesItem(_ i: NSMenuItem) { swapSplitPair(of: tiles[CGWindowID(i.tag)]) }
    @objc func stackWithItem(_ i: NSMenuItem) {
        if let t = tiles[CGWindowID(i.tag)], let o = (i.representedObject as? CGWindowID).flatMap({ tiles[$0] }) {
            stack(pile(t) ?? [t], onto: o)
        }
    }
    @objc func unstackItem(_ i: NSMenuItem) { if let t = tiles[CGWindowID(i.tag)] { unstack(t) } }
    @objc func pinLiveItem(_ i: NSMenuItem) { if let t = tiles[CGWindowID(i.tag)] { togglePinLive(t) } }
    @objc func tabDrawerItem(_ i: NSMenuItem) {
        guard let t = tiles[CGWindowID(i.tag)] else { return }
        let r = cam.toView(t.layer.frame)
        let anchor = CGRect(x: r.maxX - 44, y: r.maxY, width: 40, height: CanvasView.header)
        toggleTabDrawer(for: t, anchorViewRect: anchor)
    }
    @objc func pinCutoutItem(_ i: NSMenuItem) {
        if let t = tiles[CGWindowID(i.tag)] { startCutoutCrop(for: t) }
    }
    @objc func watchModeItem(_ i: NSMenuItem) {
        guard let t = tiles[CGWindowID(i.tag)], let raw = i.representedObject as? String,
            let mode = PageWatchMode(rawValue: raw)
        else { return }
        if pageWatchMode(for: t.id) != nil { clearPageWatch(for: t.id) }
        togglePageWatch(for: t, mode: mode)
    }
    @objc func stopWatchItem(_ i: NSMenuItem) { clearPageWatch(for: CGWindowID(i.tag)) }
    @objc func splitPicksItem(_ i: NSMenuItem) { focusSplitPair() }
    @objc func wipeCompareSelectionItem(_ i: NSMenuItem) {
        guard let t = tiles[CGWindowID(i.tag)] else { return }
        let pair = targets(t)
        guard pair.count == 2 else { return }
        startWipeCompare(left: pair[0], right: pair[1])
    }
    @objc func wipeCompareItem(_ i: NSMenuItem) {
        if splitPair != nil {
            startWipeCompareFromSplit()
        } else if let t = tiles[CGWindowID(i.tag)], let p = split(of: t), let l = tiles[p.left], let r = tiles[p.right]
        {
            startWipeCompare(left: l, right: r)
        }
    }
    @objc func newZoneFromSelectionItem(_ i: NSMenuItem) {
        guard let t = tiles[CGWindowID(i.tag)] else { return }
        let members = targets(t)
        let nextIndex = canvasZones.count + 1
        let z = createZone(
            named: "Zone \(nextIndex)", colorIndex: canvasZones.count % CanvasZone.paletteNames.count, around: members)
        choose([])
        selectedZoneID = z.id
    }
    @objc func parkWorkspaceItem() {
        let name = "Workspace \(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short))"
        parkScene(named: name)
    }
    @objc func colourItem(_ i: NSMenuItem) {
        if let t = tiles[CGWindowID(i.tag)], let n = i.representedObject as? String {
            targets(t).forEach { setColour($0, n) }
        }
    }
}

extension CALayer {
    /// A picture shown smaller than it is. Trilinear mixes in the next smaller copy of the picture, half its size, from
    /// the first step under 100%: a page kept half its sharpness (measured: 3288 of 7083 at 40%). 0.75 of a step later
    /// it stays sharp down to 60% of its size, and small text still does not sparkle while it moves.
    func staysSharpWhenSmaller() {
        minificationFilter = .trilinear
        minificationFilterBias = -0.75
    }
}

extension Tile {
    /// At 60% of the picture's own pixels or more, trilinear reads the full picture alone (the bias above), so linear
    /// gives the same pixels. But trilinear makes the smaller copies of each new picture first: 2 ms of the GPU for a
    /// full screen window, in each frame of a zoom out of it (measured: 3.4 ms a frame against 1.3).
    /// pixels: the screen's pixels for each point of the canvas.
    func pickFilter(_ pixels: CGFloat) {
        let s = layer.contents as? IOSurface
        let full = s.map { layer.frame.width * pixels >= 0.6 * CGFloat($0.width) * layer.contentsRect.width } ?? false
        let want: CALayerContentsFilter = full ? .linear : .trilinear
        if layer.minificationFilter != want { layer.minificationFilter = want }
    }
}
