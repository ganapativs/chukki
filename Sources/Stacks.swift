// Stacks: piles of tiles on the canvas (DESIGN.md 5). A pile is a canvas matter only: the real windows keep their
// own places on the hidden display. Membership, the rest look and the fan are pure functions (stacksCheck); every
// motion is an additive spring in the render server (pile.fan, pile.gather).
import AppKit
import Carbon.HIToolbox

/// The open stack: its cards top first, the pile's place (the top card's centre at rest), the view it was laid out
/// for and that view's size, the card the arrows mark.
struct Fan {
    let pile: [CGWindowID], anchor: CGPoint, from: Camera, home: Camera, view: CGSize
    var pick = 0
}

/// `cards` go on top of the pile of `onto` (or onto that tile alone), the first card on top. Each card leaves the
/// pile it was in; a pile of one is no pile.
func joined(_ piles: [[CGWindowID]], _ cards: [CGWindowID], onto: CGWindowID) -> [[CGWindowID]] {
    guard !cards.contains(onto) else { return piles }
    let base = piles.first { $0.contains(onto) } ?? [onto]
    return
        (piles.filter { $0 != base }.map { $0.filter { !cards.contains($0) } } + [
            cards + base.filter { !cards.contains($0) }
        ]).filter { $0.count > 1 }
}
/// The piles without these windows (closed, or torn off).
func without(_ piles: [[CGWindowID]], _ ids: Set<CGWindowID>) -> [[CGWindowID]] {
    piles.map { $0.filter { !ids.contains($0) } }.filter { $0.count > 1 }
}
/// The card goes on top of its pile.
func onTop(_ piles: [[CGWindowID]], _ id: CGWindowID) -> [[CGWindowID]] {
    piles.map { $0.contains(id) ? [id] + $0.filter { $0 != id } : $0 }
}

/// The rest look of the card at `depth` (0 = top): its offset from the top card's centre in world points (y grows
/// upward) and its turn in degrees. Up to 3 cards show below the top one, each `step` points right and down; deeper
/// cards lie hidden under the third. Turns of 1.5 to 2.6 degrees, so it reads as a stack at a glance.
func pileRest(_ depth: Int, step: CGFloat = 24) -> (offset: CGPoint, degrees: CGFloat) {
    let d = min(depth, 3)
    return (CGPoint(x: step * CGFloat(d), y: -step * CGFloat(d)), [0, -2, 1.5, -2.6][d])
}
/// The step for a zoom: 24 world points at 50% and closer, doubled per halving of the zoom below that (at most
/// 192), so the cards under the top one stand out 12 to 24 points on the screen at any zoom. 24 points at 30% were
/// 7 pixels, no stack to see. Changes only at a doubling, and is laid at rest.
func pileOffset(_ scale: CGFloat) -> CGFloat { 24 * pow(2, min(3, max(0, ceil(log2(0.5 / scale))))) }
/// The card at `depth` under a top card of size `top`: its offset from the top's centre, how much smaller it is
/// shown to fit under it, its turn. Its bottom right corner lies `step` per depth past the top's, so a stack has
/// the same outline whatever sizes its windows have. snug: how much of the step and the turn there is room for.
func pileCard(_ depth: Int, _ s: CGSize, under top: CGSize, step: CGFloat, snug: CGFloat = 1) -> (
    offset: CGPoint, fit: CGFloat, degrees: CGFloat
) {
    let r = pileRest(depth, step: step * snug)
    let k = min(1, top.width / max(s.width, 1), top.height / max(s.height, 1))
    return (
        CGPoint(x: r.offset.x + (top.width - s.width * k) / 2, y: r.offset.y - (top.height - s.height * k) / 2), k,
        r.degrees * snug
    )
}
/// How far a stack reaches past its top card's right and bottom edges, the turned corners counted in. sizes: top
/// first. Only 3 cards show under the top, so more of them never make it larger.
func pileReach(_ sizes: [CGSize], step: CGFloat, snug: CGFloat = 1) -> CGSize {
    guard let top = sizes.first else { return .zero }
    return sizes.prefix(4).enumerated().dropFirst().reduce(into: CGSize.zero) { out, c in
        let q = pileCard(c.offset, c.element, under: top, step: step, snug: snug)
        let a = abs(q.degrees) * .pi / 180
        let w = c.element.width * q.fit
        let h = c.element.height * q.fit
        out.width = max(out.width, q.offset.x + (w * cos(a) + h * sin(a) - top.width) / 2)
        out.height = max(out.height, -q.offset.y + (w * sin(a) + h * cos(a) - top.height) / 2)
    }
}
/// How much of its reach a stack may use beside `others` (their title strips counted in): all of it, or so much
/// that Magic Fit's gap stays free. A window that already lies over the top card does not count: you put it there.
func pileSnug(_ top: CGRect, reach: CGSize, others: [CGRect]) -> CGFloat {
    let gap = Tokens.fillGap
    let all = CGRect(
        x: top.minX, y: top.minY - reach.height - gap, width: top.width + reach.width + gap,
        height: top.height + reach.height + gap)
    return others.filter { $0.intersects(all) && !$0.intersects(top) }.reduce(1) {
        let rx = reach.width > 0.001 ? ($1.minX - top.maxX - gap) / reach.width : 1
        let ry = reach.height > 0.001 ? (top.minY - $1.maxY - gap) / reach.height : 1
        return min($0, max(0.2, rx, ry))
    }
}
/// An open stack's places in the view (y up), by the same plan as Fill Screen.
func fanPlan(_ sizes: [CGSize], in room: CGRect) -> [CGRect]? {
    fillPlan(sizes, in: room.size, gap: Tokens.fanGap, header: CanvasView.header, least: 0)?.map {
        CGRect(x: room.minX + $0.minX, y: room.maxY - $0.maxY, width: $0.width, height: $0.height)
    }
}
/// The view an open stack is laid out for: the one you have. It zooms only so far that every card's scale stays in
/// `scales`.
func fanHome(_ c: Camera, _ plan: [CGRect], _ sizes: [CGSize], view: CGSize) -> Camera {
    let k = zip(plan, sizes).compactMap { p, s in s.width > 0 ? p.width / s.width : nil }
    guard let lo = k.min(), let hi = k.max() else { return c }
    let s = max(min(c.scale, lo / scales.lowerBound), hi / scales.upperBound)
    var h = c
    if s != c.scale { h.zoom(about: CGPoint(x: view.width / 2, y: view.height / 2), to: s) }
    return h
}

/// A card at p with scale z does not lie at `at` with scale `want`, as far as you can see it in a view of this
/// scale. A tile lies on whole points of the world and its scale has limits (setSize), so less than a point is no
/// reason to move; otherwise the rest pass asks forever.
func misplaced(_ p: CGPoint, _ z: CGFloat, _ at: CGPoint, _ want: CGFloat, _ scale: CGFloat) -> Bool {
    hypot(at.x - p.x, at.y - p.y) > max(1, 1 / scale)
        || abs(min(max(want, scales.lowerBound), scales.upperBound) / z - 1) > 0.002
}

private let hazeCI = CIContext(options: [.cacheIntermediates: false])

extension CanvasView {
    /// The cards of t's pile that are on the canvas, top first (O(pileSize) via pileLookup). nil: t is in no pile.
    func pile(_ t: Tile) -> [Tile]? {
        if pileLookup.isEmpty, !piles.isEmpty { rebuildPileLookup() }
        guard let info = pileLookup[t.id], info.pile < piles.count else { return nil }
        let c = piles[info.pile].compactMap { tiles[$0] }
        return c.count > 1 ? c : nil
    }
    func fanned(_ id: CGWindowID) -> Bool { fan?.pile.contains(id) == true }
    /// A card under the top one of a pile at rest: O(1) lookup via pileLookup.
    func isUnder(_ t: Tile) -> Bool {
        if pileLookup.isEmpty, !piles.isEmpty { rebuildPileLookup() }
        guard let info = pileLookup[t.id], info.depth > 0, info.pile < piles.count else { return false }
        if fanned(t.id) || splitPair.map({ t.id == $0.left || t.id == $0.right }) == true { return false }
        // Confirm at least one live card sits above it in the pile
        let p = piles[info.pile]
        for i in 0..<info.depth where tiles[p[i]] != nil { return true }
        return false
    }
    /// Every under card at rest with its top card and depth (the map draws them as stacked blocks).
    func pileDepths() -> [CGWindowID: (top: Tile, depth: Int)] {
        var r: [CGWindowID: (top: Tile, depth: Int)] = [:]
        for p in piles where !fanned(p[0]) {
            let c = p.compactMap { tiles[$0] }
            guard c.count > 1, split(of: c[0]) == nil else { continue }
            for (d, m) in c.enumerated().dropFirst() { r[m.id] = (c[0], d) }
        }
        return r
    }
    /// The pile the Arrange menu and the S hot key act on: the selected one, else the one you point at (a key),
    /// else the one with the keyboard, else the one nearest the middle of the view.
    func keyPile() -> Tile? {
        for t in [pickedStack, byKey ? pointed() : nil, focus] { if let t, let c = pile(t) { return c[0] } }
        let m = cam.toWorld(CGPoint(x: bounds.midX, y: bounds.midY))
        return piles.compactMap { p in p.lazy.compactMap { self.tiles[$0] }.first }.filter { pile($0) != nil }
            .min {
                hypot($0.layer.position.x - m.x, $0.layer.position.y - m.y)
                    < hypot($1.layer.position.x - m.x, $1.layer.position.y - m.y)
            }
    }

    /// Turns a card to `deg` (layer transform of the tile and its shadow; the top card and loose tiles stay at
    /// 0, pixel sharp). The turn rides an additive spring.
    func turn(_ t: Tile, _ deg: CGFloat, _ s: Tokens.Spring, delay: Double = 0) {
        guard t.tilt != deg else { return }
        let old = t.tilt
        t.tilt = deg
        for l in [t.layer, t.shadow] { l.transform = CATransform3DMakeRotation(deg * .pi / 180, 0, 0, 1) }
        guard !calm else { return }  // Reduce Motion: no turn; the move's fade carries it (springMove)
        let a = Tokens.spring("transform.rotation.z", s)
        let held = unbegun([t.layer, t.shadow], "turn").compactMap { ($0 as? NSNumber).map { CGFloat($0.doubleValue) } }
        a.isAdditive = true
        a.fromValue = held.reduce((old - deg) * .pi / 180, +)
        a.toValue = 0  // A turn not yet begun is taken over
        if delay > 0 {
            a.beginTime = CACurrentMediaTime() + delay
            a.fillMode = .backwards
        }
        moveSerial += 1
        for l in [t.layer, t.shadow] { l.add(a, forKey: "turn\(moveSerial)") }
    }
    /// Keeps a pile's strips (and top opener) strictly above all card layers in that pile without changing its
    /// z-order relative to unrelated foreground windows.
    func ensurePileStripsAboveLayers(_ c: [Tile]) {
        guard c.count > 1, let subs = world.sublayers else { return }
        var topLayer: CALayer?
        var topLayerIdx = -1
        for (i, l) in subs.enumerated() where c.contains(where: { $0.layer === l }) && i > topLayerIdx {
            topLayerIdx = i
            topLayer = l
        }
        guard var anchor = topLayer else { return }
        // Advance past any contiguous ring immediately above the pile's frontmost card layer so strips and
        // openers always render above the ring border too.
        var scan = topLayerIdx + 1
        while scan < subs.count {
            let l = subs[scan]
            if l === ring || l === pickRing || l === halo || l === overviewRing {
                topLayerIdx = scan
                anchor = l
                scan += 1
            } else {
                break
            }
        }
        var needsFix = false
        var lastStripIdx = topLayerIdx
        for card in c.reversed() where card.strip.superlayer === world {
            guard let si = subs.firstIndex(where: { $0 === card.strip }) else { continue }
            if si <= lastStripIdx {
                needsFix = true
                break
            }
            lastStripIdx = si
        }
        guard needsFix else { return }
        for card in c.reversed() where card.strip.superlayer === world {
            world.insertSublayer(card.strip, above: anchor)
            anchor = card.strip
        }
        invalidateZOrder()
    }
    /// Card c just under card t in the world's order (its strip, tile, shadow below t's shadow).
    func tuck(_ c: Tile, under t: Tile) {
        world.insertSublayer(c.strip, below: t.shadow)
        world.insertSublayer(c.layer, below: c.strip)
        world.insertSublayer(c.shadow, below: c.layer)
        invalidateZOrder()
    }

    /// Where the cards of a pile lie (top first) with its top card where it is now.
    func pileLook(_ c: [Tile], step: CGFloat) -> [(tile: Tile, at: CGPoint, zoom: CGFloat, degrees: CGFloat)] {
        if let r = split(of: c[0]).flatMap(besideLeft) { return [(c[1], r.at, r.zoom, 0)] }
        let tl = c[0].layer
        let top = CGRect(
            x: tl.position.x - tl.bounds.width / 2, y: tl.position.y - tl.bounds.height / 2, width: tl.bounds.width,
            // Not its frame: a card on its way to the top is still turned
            height: tl.bounds.height)
        let own = c.map(ownSize)
        let strip = CanvasView.header / cam.scale
        let sizes = [top.size] + own.dropFirst()
        let others = tiles.values.filter { t in !c.contains { $0 === t } && !isUnder(t) && !t.closing && t.window != nil
        }.map { t -> CGRect in
            var f = t.layer.frame
            f.size.height += strip
            return f
        }
        let snug = pileSnug(top, reach: pileReach(sizes, step: step), others: others)
        return c.enumerated().dropFirst().map { d, m in
            let q = pileCard(d, own[d], under: top.size, step: step, snug: snug)
            return (m, CGPoint(x: top.midX + q.offset.x, y: top.midY + q.offset.y), ownZoom(m) * q.fit, q.degrees)
        }
    }
    /// A window's size at your own scale.
    func ownSize(_ t: Tile) -> CGSize {
        let z = ownZoom(t)
        return CGSize(width: t.size.width * z, height: t.size.height * z)
    }
    /// A card of a pile at rest is not where it belongs: the zoom, its top card's size or a neighbour changed.
    /// Asked at rest (updateLOD).
    var pilesOff: Bool {
        let step = pileOffset(cam.scale)
        return piles.contains { p in
            let c = p.compactMap { tiles[$0] }
            return c.count > 1
                && pileLook(c, step: step).contains {
                    misplaced($0.tile.layer.position, $0.tile.zoom, $0.at, $0.zoom, cam.scale)
                }
        }
    }
    /// A window back to your own scale, at a centre.
    func rideHome(_ t: Tile, to c: CGPoint, _ s: Tokens.Spring, delay: Double = 0) {
        let z = ownZoom(t)
        fitted[t.id] = nil
        ride(t, to: c, zoom: z, s, delay: delay)
    }

    /// The rest look of every pile not fanned out: the top card stays where it is, the others ride to their
    /// offsets and turns, 24 ms apart (pile.gather). after: the waits of top cards that move now, whose cards
    /// go along at the same time. Strips of under cards hide; loose tiles turn back to 0 and to your own scale.
    /// Positions, sizes, transforms and hidden only, no text, so it may run in the middle of a drag (a
    /// tear-off).
    func layPiles(_ s: Tokens.Spring = Tokens.pileGather, step: CGFloat? = nil, after: [CGWindowID: Double]? = nil) {
        // Never unhide or reposition stack cards while a page owns full screen.
        guard page == nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pileStep = step ?? pileOffset(cam.scale)
        if drag == nil { setSplits(splits) }  // a split whose stack changed is over; not in the middle of a tear-off
        for t in tiles.values where fitted[t.id] != nil && !isUnder(t) && !fanned(t.id) && !inSplit(t) {
            rideHome(t, to: t.layer.position, s)
        }  // first: the cards under a top are fitted to it
        for p in piles where !fanned(p[0]) {
            let c = p.compactMap { tiles[$0] }
            guard c.count > 1, !inSplit(c[0]) else { continue }
            let halves = split(of: c[0]) != nil
            for (i, (m, at, zoom, degrees)) in pileLook(c, step: pileStep).enumerated() {
                // on whole points, a point off is in its place: a half that waits for its new size keeps its shape
                if halves, m.tilt == 0, !misplaced(m.layer.position, m.zoom, at, zoom, cam.scale) { continue }
                let d = i + 1
                let delay = after.map { $0[c[0].id] ?? 0 } ?? Tokens.stagger(d, c.count, Tokens.staggerGather)
                let own = ownZoom(m)
                if hypot(at.x - m.layer.position.x, at.y - m.layer.position.y) > 0.5 || abs(zoom - m.zoom) > 0.001 {
                    ride(m, to: at, zoom: zoom, s, delay: delay)
                }
                fitted[m.id] = halves || own == m.zoom ? nil : (own, m.zoom)
                turn(m, degrees, s, delay: delay)
                if halves { raise(c[0]) } else { tuck(m, under: c[d - 1]) }
                let hide = d > 3
                m.layer.blend(hidden: hide, s.response)
                m.shadow.blend(hidden: hide, s.response)  // under the pile by the time it is gone
            }
            ensurePileStripsAboveLayers(c)
        }
        for t in tiles.values where t.window != nil {
            let under = isHiddenCard(t)
            let hide = under || t.closing || inSplit(t)
            t.strip.blend(hidden: hide)
            if !under {
                t.layer.blend(hidden: false)
                t.shadow.blend(hidden: false)
                turn(t, 0, s)
            }
            if fan != nil || pile(t)?.first !== t {
                t.badge?.blend(hidden: true)
                t.opener?.blend(hidden: true)
            }
        }
        CATransaction.commit()
    }
    /// The text side: the badge with the count on each top card, every strip with its own name, and the 1 pt
    /// edge of the cards under a top. At rest only.
    func dressStrips() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for t in tiles.values where t.window != nil {
            let n = fan == nil ? (pile(t).map { $0[0] === t ? $0.count : 0 } ?? 0) : 0
            if split(of: t) != nil {
                t.badge?.blend(hidden: true)
                if n > 1 { opener(t, 0) }  // 0: a split
            } else if n > 1 {
                badge(t, n)
                opener(t, n)
            }
            name(t)
            paintEdge(t)
            layoutLabel(t)
        }
        CATransaction.commit()
        showOpeners()
    }
    /// After a change of the piles: the look, the text, the map, and a level-of-detail pass at rest (hidden
    /// cards go to 1 picture a second).
    func settlePiles(_ s: Tokens.Spring = Tokens.pileGather) {
        layPiles(s)
        dressStrips()
        layoutMap()
        layoutZones()
        // the full pass (hidden cards to 1 picture a second) comes from the 0.1 s timer once the cards stop
        settleFor(s)
    }

    /// The stack mark and a text in a capsule, in t's strip: the badge and the handle.
    private func capsule(_ t: Tile, _ mark: CGRect, _ f: Tokens.Face, _ radius: CGFloat) -> CALayer {
        let b = CALayer()
        let icon = CALayer()
        let text = CATextLayer()
        for l in [b, icon, text] {
            l.actions = Chrome.still("position", "bounds", "hidden", "contents", "string")
            l.contentsScale = max(window?.backingScaleFactor ?? 2, 1)
        }
        b.cornerRadius = radius
        b.cornerCurve = .continuous
        icon.frame = mark
        icon.contentsGravity = .center
        icon.contentsScale = Chrome.markScale
        text.font = Tokens.font(f)
        text.fontSize = f.size
        b.addSublayer(icon)
        b.addSublayer(text)
        t.strip.addSublayer(b)
        return b
    }
    /// The badge in a top card's strip: `square.stack` and the count, on the key cap's faint fill. Made once
    /// per tile; its text is set on a change of count only.
    func badge(_ t: Tile, _ n: Int) {
        let b =
            t.badge
            ?? {
                let b = capsule(t, CGRect(x: 5, y: 2, width: 12, height: 12), Tokens.badge, 8)
                t.badge = b
                b.position.y = 16
                b.borderWidth = 0.5
                b.sublayers?.first?.contentsGravity = .resizeAspect  // on the strip's parts' line (taste-apple 9)
                paintBadge(t)
                return b
            }()
        guard let text = b.sublayers?.last as? CATextLayer else { return }
        let s = "\(n)"
        if text.string as? String != s {
            let w = ((s as NSString).size(withAttributes: [.font: Tokens.font(Tokens.badge)]).width).rounded(.up)
            text.string = s
            // -2: text draws from the top; this puts its middle on the badge's
            text.frame = CGRect(x: 20, y: -2, width: w + 2, height: 16)
            b.bounds = CGRect(x: 0, y: 0, width: 20 + w + 6, height: 16)
        }
        b.blend(hidden: false)
    }
    func paintBadge(_ t: Tile) {
        guard let b = t.badge else { return }
        b.backgroundColor = ink.withAlphaComponent(Tokens.keyCapFill).cgColor
        b.borderColor = ink.withAlphaComponent(highContrast ? 0.35 : 0.14).cgColor
        b.sublayers?.first?.contents = stackMark
        (b.sublayers?.last as? CATextLayer)?.foregroundColor = ink.withAlphaComponent(Tokens.inkPrimary).cgColor
    }

    // MARK: the handle.
    /// A capsule on the middle of the top card's bottom edge, in its strip's layer: the stack mark and the
    /// count. Under the pointer it says what a click does.
    func opener(_ t: Tile, _ n: Int) {
        let o =
            t.opener
            ?? {
                let o = capsule(t, CGRect(x: 9, y: 5, width: 14, height: 14), Tokens.keyCap, 12)
                t.opener = o
                o.borderWidth = 1
                o.isHidden = true
                o.sublayers?.last?.masksToBounds = true
                paintOpener(t)
                return o
            }()
        if o.value(forKey: "n") as? Int != n {
            o.setValue(n, forKey: "n")
            paintOpener(t)
            sayOpener(t, openerOn === t)
        }
    }
    func paintOpener(_ t: Tile) {
        guard let o = t.opener else { return }
        let th = Settings.shared.theme
        o.backgroundColor = Tokens.solid(light: th.light).cgColor
        o.borderColor = th.ink.withAlphaComponent(highContrast ? 0.5 : 0.18).cgColor
        o.sublayers?.first?.contents = Chrome.mark(
            th.ink.withAlphaComponent(Tokens.inkPrimary),
            split(of: t) == nil ? "square.stack" : Copy.icons["splitWith"]!, Copy.Strip.stackMark)
        (o.sublayers?.last as? CATextLayer)?.foregroundColor = th.ink.withAlphaComponent(Tokens.inkPrimary).cgColor
    }
    /// The handle's words and the width for them.
    private func sayOpener(_ t: Tile, _ on: Bool) {
        guard let o = t.opener, let n = o.value(forKey: "n") as? Int, let text = o.sublayers?.last as? CATextLayer
        else { return }
        // 0: a split, whose mark says it at rest
        let s = n == 0 ? (on ? Copy.Strip.openSplit : "") : on ? Copy.Strip.showAll(n) : "\(n)"
        let w =
            s.isEmpty
            ? -6 : (s as NSString).size(withAttributes: [.font: Tokens.font(Tokens.keyCap)]).width.rounded(.up) + 2
        let was = o.presentation()?.bounds.width ?? 0
        text.string = s
        text.frame = CGRect(x: 28, y: 2.5, width: max(w, 0), height: 16)
        // 2.5: text draws from the top; this puts its middle on the capsule's
        o.bounds = CGRect(x: 0, y: 0, width: 28 + w + 10, height: 24)
        guard !calm, !o.isHidden, was > 0 else { return }
        let d = on ? Tokens.hoverOut : Tokens.hoverIn
        let a = CABasicAnimation(keyPath: "bounds.size.width")
        let f = CATransition()
        a.fromValue = was
        a.duration = d
        a.timingFunction = easeOut
        o.add(a, forKey: "grow")
        f.duration = d
        f.timingFunction = easeOut
        text.add(f, forKey: "says")
    }
    /// Where t's handle is on the screen.
    func openerRect(_ t: Tile) -> CGRect? {
        guard let o = t.opener, pile(t)?.first === t else { return nil }
        let v = cam.toView(block(t))
        let below = stripBelowClearance(for: t, scale: cam.scale)
        return CGRect(
            x: v.midX - o.bounds.width / 2,
            y: openerY(v, o.bounds.width, belowClearance: below) - 12,
            width: o.bounds.width, height: 24)
    }
    /// Its middle: the card's bottom edge, tucked inside (`v.minY + 14`) when a lower tile sits within 42 screen pt
    /// below, or clear of the bars over it, on the card. Zero allocations on zoom frames.
    func openerY(_ v: CGRect, _ w: CGFloat, belowClearance: CGFloat = .infinity) -> CGFloat {
        if belowClearance < 42 { return min(v.minY + 14, v.maxY - 12) }
        let lo = v.midX - w / 2
        let hi = v.midX + w / 2
        func overlaps(_ b: NSView) -> Bool {
            !b.isHidden
                && b.frame.minX - 12 < hi && b.frame.maxX + 12 > lo
                && v.minY < b.frame.maxY + 12 && v.maxY > b.frame.minY - 12
        }
        var under = false
        if let b = toolbar, overlaps(b) {
            under = true
        } else {
            for b in widgets where overlaps(b) {
                under = true
                break
            }
        }
        return under ? max(v.minY, min(Shelf.edge + Shelf.rest + 20, v.maxY - 40)) : v.minY
    }
    /// The stack whose handle is at view point p. Reuses precomputed `(underKind, hitTile)` when called from `mouseMoved`.
    func opener(at p: CGPoint, underKind: Under? = nil, hitTile: Tile?? = nil) -> Tile? {
        guard fan == nil, splitPair == nil, full == nil, !piles.isEmpty else { return nil }
        let isBar = (underKind ?? underPointer(p, tiles: false).0) == .bar
        guard !isBar else { return nil }
        let front = hitTile ?? tile(at: p)
        for q in piles {
            guard let t = q.lazy.compactMap({ self.tiles[$0] }).first else { continue }
            guard !t.strip.isHidden, t.opener?.isHidden == false, t.strip.opacity > 0,
                openerRect(t)?.insetBy(dx: -4, dy: -4).contains(p) == true
            else { continue }
            if let f = front, pile(t)?.contains(where: { $0 === f }) != true { continue }
            return t
        }
        return nil
    }
    /// Which handles show: every stack's, but not of the window you work in, nor of one near full, nor while
    /// the pointer is over its page away from the handle. p: the pointer in the view, nil: not over it.
    func showOpeners(_ p: CGPoint? = nil, underKind: Under? = nil, hitTile: Tile?? = nil) {
        // the last stack came apart under the pointer: let go of its handle, or no window gets a ring again
        guard !piles.isEmpty || openerOn != nil else { return }
        let p = p ?? window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) } ?? .zero
        let front = hitTile ?? tile(at: p)
        for q in piles {
            if let t = q.lazy.compactMap({ self.tiles[$0] }).first, let r = openerRect(t) {
                let v = cam.toView(block(t))
                let halfW = t.layer.bounds.width * cam.scale
                let isSplit = split(of: t) != nil
                let tooSmall = v.width < 180 || v.height < 80 || (isSplit && halfW < 110)
                let near = r.insetBy(dx: -24, dy: -24).contains(p)
                let used =
                    pile(t)?.contains { $0 === inside } == true && (inside === t || isSplit)
                    || v.contains(p) && !near
                        && front.map { $0 === t || split(of: $0)?.has(t.id) == true } == true
                t.opener?.blend(
                    hidden: fan != nil || splitPair != nil || full != nil || t.strip.isHidden || used
                        || tooSmall || cam.scale > tileView(t).scale * 0.9 || target === t,
                    used ? Tokens.hoverIn : Tokens.hoverOut)
            }
        }
        let on = opener(at: p, underKind: underKind, hitTile: .some(front))
        guard on !== openerOn else { return }
        let was = openerOn
        openerOn = on
        if let was { sayOpener(was, false) }
        if let on {
            sayOpener(on, true)
            hover(nil)
        }
    }
    /// The press: smaller while the button is down. Reduce Motion: fainter.
    func pressOpener(_ t: Tile, _ down: Bool) {
        guard let o = t.opener else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.press)
        CATransaction.setAnimationTimingFunction(easeOut)
        if calm {
            o.opacity = down ? 0.6 : 1
        } else {
            o.setAffineTransform(down ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity)
        }
        CATransaction.commit()
    }

    /// The ring of a stack target or of the fan's pick: the focus ring's look on another tile. Its frame
    /// follows in layoutRing.
    func showPick(_ t: Tile?) {
        if t !== picked { pickRing.leaveGhost() }
        picked = t
        guard let t else {
            pickRing.removeFromSuperlayer()
            return layoutRing()  // the ring of the window you work in is back
        }
        pickRing.actions = Chrome.ringActions
        pickRing.cornerCurve = .continuous
        pickRing.borderColor = Tokens.accent.cgColor
        pickRing.zPosition = 0
        world.insertSublayer(pickRing, above: topLayerForRing(t))
        if let c = pile(t) { ensurePileStripsAboveLayers(c) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutRing()
        CATransaction.commit()
    }
    /// Picks the candidate with the largest overlap ratio (`> 0.4` of the smaller rect), breaking near-ties (`< 0.02`)
    /// in favor of the higher z-order index so coincident or stacked tiles still prefer frontmost order.
    static func bestDropTargetIndex(for dragged: CGRect, among candidates: [CGRect]) -> Int? {
        let fArea = dragged.width * dragged.height
        guard fArea > 0 else { return nil }
        var bestIdx: Int?
        var bestRatio: CGFloat = 0.4
        for (idx, rect) in candidates.enumerated() {
            let uArea = rect.width * rect.height
            guard uArea > 0 else { continue }
            let inter = rect.intersection(dragged)
            guard !inter.isNull else { continue }
            let ratio = (inter.width * inter.height) / min(uArea, fArea)
            guard ratio > 0.4 else { continue }
            // Near-ties (< 2% difference) favor later candidates (higher z-order in `stacked`).
            if bestIdx == nil || ratio >= bestRatio - 0.02 {
                bestRatio = max(bestRatio, ratio)
                bestIdx = idx
            }
        }
        return bestIdx
    }

    /// While a tile is dragged: the tile it covers most (over 40% of the smaller of the two, so a small window can
    /// take the place of a large one) becomes the target of a stack or a swap, with the ring and a scale of 0.98
    /// (120 ms). Sets a transform and the ring's frame on a change of target only.
    /// hand: your pointer in the view, which says which half of a split.
    func aim(_ f: CGRect?, skip: [Tile], hand: CGPoint? = nil) {
        let hit: Tile? = f.flatMap { f in
            var eligible: [Tile] = []
            var rects: [CGRect] = []
            let ordered = zOrdered
            eligible.reserveCapacity(ordered.count)
            rects.reserveCapacity(ordered.count)
            // Single pass over zOrdered using unscaled model rects so an already-targeted tile scaled to 0.98 does
            // not lose 4% area to neighbors.
            for u in ordered
            where u.layer.opacity > 0 && !u.layer.isHidden && !skip.contains(where: { $0 === u }) && !isHiddenCard(u)
                && !fanned(u.id)
            {
                let s = u.layer.bounds.size
                let p = u.layer.position
                eligible.append(u)
                rects.append(CGRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height))
            }
            guard let idx = Self.bestDropTargetIndex(for: f, among: rects) else { return nil }
            return half(of: eligible[idx], under: hand)
        }
        guard hit !== target else { return }
        drag?.rooms = [:]
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.lift)
        CATransaction.setAnimationTimingFunction(easeOut)
        for (u, k) in [(target, 1.0), (hit, calm ? 1 : 0.98)] as [(Tile?, CGFloat)] {
            if let u { swell(u, k, whole: !holdsOne) }
        }
        CATransaction.commit()
        target = hit
        showPick(hit)
    }

    /// You carry one window, no stack and no split: over a split it is about one half.
    var holdsOne: Bool { drag?.mates.isEmpty == true }
    /// The half of a split that a drop is about: the one under your hand, for a whole thing the left one, which stands for
    /// both. 6 points of rest at the line. Any other window: itself.
    private func half(of u: Tile, under hand: CGPoint?) -> Tile {
        guard let p = split(of: u), let l = tiles[p.left], let r = tiles[p.right] else { return u }
        guard holdsOne else { return l }
        guard let hand else { return u }
        // not its frame: what you aim at is shown at 0.98
        let line = cam.toView(CGRect(origin: r.layer.position, size: .zero)).minX - r.layer.bounds.width / 2 * cam.scale
        return hand.x < line + (target === l ? 6 : target === r ? -6 : 0) ? l : r
    }

    /// Cards (a tile, or a whole pile top first) go on top of o's pile, at that pile's place. pile.gather,
    /// staggered; the badge pops; one haptic tick. Undo: "Stack".
    func stack(_ cards: [Tile], onto o: Tile, before: [CGWindowID: CGPoint]? = nil, was: [[CGWindowID]]? = nil) {
        guard free(.arrange) else { return }  // Lock.swift
        if splitPair != nil { endSplitPair(animated: false) }  // its scales are for the moment
        if fan != nil { gather() }
        let b = before ?? centres()
        let p0 = was ?? piles
        let (s0, z) = (splits, zooms())
        let anchor = (pile(o)?.first ?? o).layer.position
        piles = joined(piles, cards.map(\.id), onto: o.id)
        guard let top = cards.first, pile(top) != nil else { return }
        // the one drop that keeps its bounce: it ends a drag
        glideTiles([top.id: anchor], from: nil, spring: Tokens.pileStack)
        raise(top)
        settlePiles()
        if let badge = top.badge, !calm {
            let a = Tokens.spring("transform.scale", Tokens.badgePop)
            a.fromValue = 0.8
            a.toValue = 1
            badge.add(a, forKey: "pop")
        }  // Nothing grows from half size.
        haptic(.land)
        undoPiles("Stack", p0, b, s0, z)
        savePlaces()
        log("stack: \(cards.map(\.id)) on window \(o.id), pile now \(pile(top)!.map(\.id))")
    }
    /// The pile comes apart: the top card stays, the others go right of it to free spots (arrange spring, by
    /// distance). Undo: "Unstack".
    func unstack(_ t: Tile) {
        guard free(.arrange) else { return }  // Lock.swift
        if fan != nil { gather() }
        if splitPair != nil { endSplitPair() }
        guard let cards = pile(t) else { return }
        choose([])
        let b = centres()
        let p0 = piles
        let (s0, z) = (splits, zooms())
        let a = cards[0].layer.position
        // the halves of a split get their own sizes back, and need the room for them
        let pair = split(of: t)
        let size = { (c: Tile) -> CGSize in
            guard let p = pair else { return self.ownSize(c) }
            return CGSize(width: p.was(c.id).width * p.zoom(c.id), height: p.was(c.id).height * p.zoom(c.id))
        }
        let step = cards.map { size($0).width }.max()! + 120
        piles = piles.filter { !$0.contains(t.id) }
        var taken = occupied().filter { p in !cards.contains { $0.layer.position == p } } + [a]
        var to = [cards[0].id: a]
        for (i, c) in cards.enumerated().dropFirst() {
            let p = freeSpot(near: CGPoint(x: a.x + CGFloat(i) * step, y: a.y), among: taken, size: size(c))
            to[c.id] = p
            taken.append(p)
        }
        glideTiles(to, from: a)
        settlePiles(Tokens.arrange)
        undoPiles(pair == nil ? Copy.Strip.unstack : Copy.Strip.separate, p0, b, s0, z)
        savePlaces()
        log("stack: unstacked \(cards.map(\.id))")
    }
    /// One card leaves its stack for the free spot right of it, the others stay. Of two that is Unstack.
    func takeOut(_ t: Tile) {
        guard free(.arrange) else { return }  // Lock.swift
        let home = cam.near(tileView(t))
        if fan != nil { gather() }
        guard let cards = pile(t), cards.count > 2 else { return }
        leaveTile()
        choose([])
        let (b, p0, s0, z) = (centres(), piles, splits, zooms())
        let a = cards[0].layer.position
        let size = ownSize(t)
        let step = (cards[0].layer.bounds.width + size.width) / 2 + 120
        piles = without(piles, [t.id])
        let to = freeSpot(near: CGPoint(x: a.x + step, y: a.y), among: occupied(not: t), size: size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rideHome(t, to: to, Tokens.arrange)
        if cards[0] === t { rideHome(cards[1], to: a, Tokens.arrange) }
        CATransaction.commit()
        raise(t)
        settlePiles(Tokens.arrange)
        haptic(.change)
        if home { glide(to: tileView(t)) }  // you work in it: the view goes along
        undoPiles(Copy.Strip.takeOut, p0, b, s0, z)
        savePlaces()
        log("stack: window \(t.id) taken out, \(cards.count - 1) stay")
    }
    /// Undo and redo of a change of piles: the piles and every tile's centre and scale as they were. It registers its
    /// own way back as it runs.
    func undoPiles(
        _ name: String, _ before: [[CGWindowID]], _ at: [CGWindowID: CGPoint], _ halves: [SplitPair],
        _ zooms: [CGWindowID: CGFloat]
    ) {
        undoStep(name) {
            $0.registerUndo(withTarget: self) { v in
                if v.splitPair != nil { v.endSplitPair(animated: false) }
                let now = v.piles
                let c = v.centres()
                let s = v.splits
                let z = v.zooms()
                if v.fan != nil {
                    v.fan = nil
                    v.showPick(nil)
                }
                // not a window that closed since: its split would ask the other half for a size
                let wait = v.launchWaiting()
                v.piles = without(
                    before, Set(before.joined().filter { v.tiles[$0] == nil && !wait.contains(String($0)) }))
                v.setSplits(halves)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for t in v.tiles.values {
                    guard let p = at[t.id], let k = zooms[t.id] else { continue }
                    if v.isHiddenCard(t) {
                        v.fitted[t.id] = (k, t.zoom)  // it goes along with its top (layPiles)
                    } else {
                        v.fitted[t.id] = nil
                        v.ride(t, to: p, zoom: k, Tokens.arrange)
                    }
                }
                CATransaction.commit()
                v.settlePiles()
                v.savePlaces()
                v.undoPiles(name, now, c, s, z)
                log("undo: \(name.lowercased()), \(before.count) piles as they were")
            }
        }  // the Edit menu reads "Undo Stack" or "Undo Unstack"
    }
    /// A hidden card is wanted (a jump key, the map, the Window menu): it comes on top at the pile's place.
    func bringTop(_ t: Tile) {
        guard let cards = pile(t), cards[0] !== t, split(of: t) == nil else { return }
        let a = cards[0].layer.position
        piles = onTop(piles, t.id)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rideHome(t, to: a, Tokens.pileGather)
        CATransaction.commit()
        raise(t)
        settlePiles()
        log("stack: window \(t.id) comes on top of its pile")
    }

    /// The open stack: its cards go from the pile to the places Fill Screen would give them in the view you
    /// have, 18 ms apart (pile.fan), and turn flat. The view stays where it is, or comes nearer (fanHome) and
    /// goes back as it closes, so the stack closes back into the spot you opened it from, and nothing has to be
    /// drawn per frame. Chukki takes the keyboard for the arrows, Return and Escape.
    func fanOut(_ t: Tile) {
        peekAt(nil)
        if let p = split(of: t) { return openSplit(p, on: t) }
        guard fan == nil, let cards = pile(t) else { return }
        haptic(.change)
        if inside != nil { leaveTile() }
        let wasFull = full != nil
        let preLookout = lookout
        if splitPair != nil { endSplitPair(animated: false) }
        endFull()
        let sizes = cards.map { $0.want ?? $0.size }
        guard let plan = fanPlan(sizes, in: clearRoom(Tokens.fanAir)) else {
            return log("stack: no room to open \(cards.count) cards")
        }
        // Derive `from` from pre-focus `lookout` when fanning out of Focus Mode and clamp to `nearReach` so
        // 4K/scaled Focus cameras never leave `fan.home` above `Camera.maxScale`.
        var from = (wasFull ? preLookout : nil) ?? fly?.to ?? steering?.to ?? cam
        if !bounds.isEmpty, from.scale > nearReach {
            from.zoom(about: CGPoint(x: bounds.midX, y: bounds.midY), to: nearReach)
        }
        var home = fanHome(from, plan, sizes, view: bounds.size)
        if !bounds.isEmpty, home.scale > nearReach {
            home.zoom(about: CGPoint(x: bounds.midX, y: bounds.midY), to: nearReach)
        }
        fan = Fan(pile: cards.map(\.id), anchor: cards[0].layer.position, from: from, home: home, view: bounds.size)
        raise(cards[0])
        showShade()
        deal(cards, plan, Tokens.pileFan, step: Tokens.staggerFan)
        layPiles()
        dressStrips()
        showPick(cards[0])
        layoutMap()
        settleFor(Tokens.pileFan)
        if !cam.near(home) { glide(to: home) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
        log("stack: fanned out \(cards.map(\.id))")
    }
    /// The cards of the open stack ride to their places in its view. True: one had to move.
    @discardableResult func deal(_ cards: [Tile], _ plan: [CGRect], _ s: Tokens.Spring, step: Double = 0) -> Bool {
        guard let home = fan?.home else { return false }
        var moved = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, (c, r)) in zip(cards, plan).enumerated() {
            let own = ownZoom(c)
            let delay = Tokens.stagger(i, cards.count, step)
            let at = home.toWorld(CGPoint(x: r.midX, y: r.midY))
            let zoom = r.width / (home.scale * (c.want ?? c.size).width)
            c.layer.blend(hidden: false)
            c.shadow.blend(hidden: false)
            if misplaced(c.layer.position, c.zoom, at, zoom, home.scale) {
                ride(c, to: at, zoom: zoom, s, delay: delay)
                fitted[c.id] = (own, c.zoom)
                moved = true
            }
            turn(c, 0, Tokens.pileTurn, delay: delay)  // delight 3: each card turns flat as it is dealt
        }
        CATransaction.commit()
        return moved
    }
    /// The open stack is a small canvas of its own: its cards answer as any window does (the ring under the
    /// pointer, a click, the four-finger tap, the strip's marks, a corner), "all windows" is this view of it,
    /// and it stays open while you work in its cards. It closes by a press outside it, Escape, Return (with
    /// that card on top), Control-Option-S, or when you go to a window that is not in it (focusOn).
    func fanView() -> Camera? { fan?.home }
    /// The card that fills the view: a press beside it is not one outside the stack, and when the stack closes
    /// the view goes with it.
    var nearCard: Tile? {
        let v = fly?.to ?? steering?.to ?? cam
        let m = CGPoint(x: bounds.midX, y: bounds.midY)
        return fan?.pile.compactMap { tiles[$0] }.first {
            v.scale > tileView($0).scale * 0.9 && v.toView($0.layer.frame).contains(m)
        }
    }
    /// Resizes and recenters the active fan or Near-Full backdrop tint for the current viewport bounds and scale.
    func recenterShade() {
        guard !shade.isHidden, shade.superlayer != nil, !bounds.isEmpty else { return }
        let v: Camera
        if let f = fan {
            v = f.home
        } else if nearShaded != nil {
            v = fly?.to ?? cam
        } else {
            return
        }
        let s = max(min(v.scale, cam.scale), 0.05)
        let tintW = max(bounds.width / s * 4, 4096)
        let tintH = max(bounds.height / s * 4, 4096)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.bounds = CGRect(x: 0, y: 0, width: tintW, height: tintH)
        tint.position = v.toWorld(CGPoint(x: bounds.midX, y: bounds.midY))
        CATransaction.commit()
    }
    /// A card closed, or has a new size, or the canvas has: the others make room or close the gap. Nothing
    /// moves when each is in its place. One card left is no stack.
    func refan(zoomedCard preZoomed: Tile? = nil) {
        guard page == nil, let f = fan else { return }
        let ids = f.pile.filter { tiles[$0] != nil }
        guard ids.count > 1 else { return gather() }
        let cards = ids.compactMap { tiles[$0] }.filter { !$0.closing }
        let sizes = cards.map { $0.want ?? $0.size }
        guard let plan = fanPlan(sizes, in: clearRoom(Tokens.fanAir)) else { return }
        let resized = f.view != bounds.size
        let zoomedCard = resized ? (preZoomed ?? nearCard) : nil
        var newHome = fanHome(f.home, plan, sizes, view: bounds.size)
        if !bounds.isEmpty, newHome.scale > nearReach {
            newHome.zoom(about: CGPoint(x: bounds.midX, y: bounds.midY), to: nearReach)
        }
        if ids != f.pile || resized {
            fan = Fan(
                pile: ids, anchor: f.anchor, from: f.from, home: newHome,
                view: bounds.size, pick: min(f.pick, ids.count - 1))
        }
        // Keep the camera aligned with the updated fan home when resized outside a near-full card.
        if resized, zoomedCard == nil, !newHome.near(f.home), !cam.near(newHome) {
            cam = newHome
            fly = nil
            steering = nil
            apply()
        }
        if resized { recenterShade() }
        if deal(cards, plan, Tokens.pileGather) {
            settleFor(Tokens.pileGather)
            layoutMap()
        }  // only then: the rest pass asks this, and a move asks for another rest pass
        if let card = zoomedCard {
            cam = tileView(card)
            fly = nil
            steering = nil
            apply()
        }
    }
    /// An open fan owns the stage. The windows outside it go (200 ms ease-out, with the deal) and come back
    /// when it closes (300 ms), however it closes (CanvasView.fan's didSet); what is left of them is the
    /// blurred picture of the shade. An additive opacity animation that stays (key "fan"), as depthDip does:
    /// that dim lifts back to 0 while the fan is open, not to 1.
    func dimOthers(_ f: Fan?) {
        let dim = { (l: CALayer, full: CGFloat, on: Bool) in
            let to = on ? -full : 0
            let now =
                (l.animation(forKey: "fan") as? CABasicAnimation).flatMap { $0.toValue as? NSNumber }.map {
                    CGFloat($0.doubleValue)
                } ?? 0
            guard abs(now - to) > 1e-6 else { return }
            let a = CABasicAnimation(keyPath: "opacity")
            a.isAdditive = true
            a.fromValue = now
            a.toValue = to
            a.duration = on ? Tokens.fanDimIn : Tokens.fanDimOut
            a.timingFunction = easeOut
            a.fillMode = .both
            a.isRemovedOnCompletion = !on
            l.add(a, forKey: "fan")
        }
        for t in Array(tiles.values) + loaders where !(f?.pile.contains(t.id) ?? false) {
            for l in [t.layer, t.shadow, t.strip] { dim(l, l === t.shadow ? CGFloat(shadowRest) : 1, f != nil) }
        }
        // the focus ring of a window outside the fan
        dim(ring, 1, f.map { f in focus.map { !f.pile.contains($0.id) } ?? false } ?? false)
        if f == nil { hideShade() }
    }
    /// Behind the cards, over all else in the world: one small blurred picture of the other windows (haze), and
    /// the theme's own base colour over it at Tokens.shade. A still picture, not a live blur: you zoom and
    /// scroll in the cards above it, and a live blur of the whole screen would be drawn again in each of those
    /// frames. With Reduce Transparency or Increase Contrast: the colour alone, solid.
    func showShade() {
        guard let f = fan,
            let low = f.pile.compactMap({ tiles[$0]?.shadow }).min(by: {
                (world.sublayers?.firstIndex(of: $0) ?? 0) < (world.sublayers?.firstIndex(of: $1) ?? 0)
            })
        else { return }
        nearShaded = nil
        let solid = solidMaterials || highContrast
        let mid = f.home.toWorld(CGPoint(x: bounds.midX, y: bounds.midY))
        placeShade(below: low, mid: mid, scale: f.home.scale)
        guard !solid else { return }
        let pile = f.pile
        let shots = stacked.filter { !fanned($0.id) }.compactMap { t in
            t.layer.contents.map { (picture: $0, part: t.layer.contentsRect, at: t.layer.frame) }
        }
        renderHaze(shots: shots, scale: f.home.scale) { self.fan?.pile == pile }
    }
    /// Shared backdrop placement for both Stack Fan and Near-Full narrow-window focus.
    private func placeShade(
        below target: CALayer, mid: CGPoint, scale: CGFloat = 1, alpha: CGFloat? = nil, reveal: Bool = true
    ) {
        backdropState.shadeGen += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if shade.sublayers == nil {
            for l in [shade, haze, tint] {
                l.actions = Chrome.still("position", "bounds", "contents", "hidden", "backgroundColor")
            }
            shade.isHidden = true
            shade.allowsGroupOpacity = false  // as one group its fade drew the whole screen twice in each frame
            shade.addSublayer(haze)
            shade.addSublayer(tint)
        }
        if let alpha {
            tint.backgroundColor = Settings.shared.theme.shade.withAlphaComponent(alpha).cgColor
        } else {
            paintShade()
        }
        let s = max(min(scale, cam.scale), 0.05)
        let tintW = max(bounds.width / s * 4, 4096)
        let tintH = max(bounds.height / s * 4, 4096)
        world.insertSublayer(shade, below: target)
        tint.bounds = CGRect(x: 0, y: 0, width: tintW, height: tintH)
        tint.position = mid
        haze.contents = nil
        haze.isHidden = true
        CATransaction.commit()
        if reveal { shade.blend(hidden: false, Tokens.fanDimIn) }
    }
    /// Renders one static <= 320 px Gaussian-blurred snapshot of `shots` off the main thread.
    /// Downscales each tile into a small CGContext and releases each live IOSurface immediately before blurring
    /// so live streams never starve Tile.pool's 8-surface budget or contend on Backgrounds.ci.
    private func renderHaze(
        shots: [(picture: Any, part: CGRect, at: CGRect)], scale: CGFloat, revealShade: Bool = false,
        valid: @escaping () -> Bool
    ) {
        let capped = shots.count > 8 ? Array(shots.suffix(8)) : shots
        guard
            let box = capped.map(\.at).reduce(nil as CGRect?, { $0?.union($1) ?? $1 })?.insetBy(
                dx: -60 / scale, dy: -60 / scale)
        else {
            if revealShade, valid() { shade.blend(hidden: false, Tokens.fanDimIn) }
            return
        }
        let gen = backdropState.shadeGen
        var heldSurfaces: [IOSurface] = []
        var lastUseIndex: [ObjectIdentifier: Int] = [:]
        for (i, shot) in capped.enumerated() {
            if let s = shot.picture as? IOSurface {
                let oid = ObjectIdentifier(s)
                if lastUseIndex[oid] == nil {
                    s.incrementUseCount()
                    heldSurfaces.append(s)
                }
                lastUseIndex[oid] = i
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var released = Set<ObjectIdentifier>()
            func releaseSurface(_ surf: IOSurface) {
                if released.insert(ObjectIdentifier(surf)).inserted { surf.decrementUseCount() }
            }
            defer {
                for s in heldSurfaces {
                    releaseSurface(s)
                }
            }
            let k = min(scale / 6, 320 / max(box.width, box.height))
            let pw = max(1, Int((box.width * k).rounded(.up)))
            let ph = max(1, Int((box.height * k).rounded(.up)))
            let px = CGRect(x: 0, y: 0, width: pw, height: ph)
            let soft: CGImage?
            if let ctx = Backgrounds.context(pw, ph) {
                ctx.interpolationQuality = .low
                for (i, s) in capped.enumerated() {
                    let dst = CGRect(
                        x: (s.at.minX - box.minX) * k,
                        y: (s.at.minY - box.minY) * k,
                        width: max(1, s.at.width * k),
                        height: max(1, s.at.height * k))
                    let maxTileDim = max(dst.width, dst.height, 16)
                    if let thumb = snapshotSurface(s.picture, contentsRect: s.part, maxDim: maxTileDim) {
                        ctx.draw(thumb, in: dst)
                    }
                    // Release live IOSurface immediately after its last downscale, before Gaussian blur.
                    if let surf = s.picture as? IOSurface, lastUseIndex[ObjectIdentifier(surf)] == i {
                        releaseSurface(surf)
                    }
                }
                if let composite = ctx.makeImage() {
                    let ci = CIImage(cgImage: composite)
                    soft = hazeCI.createCGImage(
                        ci.applyingGaussianBlur(sigma: Double(Tokens.shadeBlur / scale * k)), from: px)
                } else {
                    soft = nil
                }
            } else {
                soft = nil
            }
            DispatchQueue.main.async {
                guard let self, self.backdropState.shadeGen == gen, valid(), self.haze.contents == nil else { return }
                if let soft {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.haze.frame = box
                    self.haze.contents = soft
                    if revealShade { self.haze.isHidden = false }
                    CATransaction.commit()
                    if revealShade {
                        self.shade.blend(hidden: false, Tokens.fanDimIn)
                    } else {
                        self.haze.blend(hidden: false, Tokens.fanDimIn)
                    }
                } else if revealShade {
                    self.shade.blend(hidden: false, Tokens.fanDimIn)
                }
            }
        }
    }
    private func nearShadeAlpha(blur: Bool) -> CGFloat {
        (solidMaterials || highContrast || !blur) ? (blur ? 0.88 : 0.72) : 0.55
    }
    func paintShade() {
        let alpha: CGFloat
        if let n = nearShaded, fan == nil {
            alpha = nearShadeAlpha(blur: n.mode == "Blur")
        } else {
            alpha = solidMaterials || highContrast ? 1 : Tokens.shade
        }
        tint.backgroundColor = Settings.shared.theme.shade.withAlphaComponent(alpha).cgColor
    }
    /// It goes with the cards or Near-Full, from what you see now; its picture is let go when it is gone.
    func hideShade() {
        backdropState.shadeGen += 1
        let gen = backdropState.shadeGen
        shade.blend(hidden: true, Tokens.fanDimOut)
        DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.fanDimOut + 0.1) { [weak self] in
            guard let self, self.backdropState.shadeGen == gen else { return }
            if self.fan == nil && self.nearShaded == nil {
                self.shade.removeFromSuperlayer()
                self.haze.contents = nil
            }
        }
    }
    /// True when at least one visible tile other than `t` peeks into the viewport at `view` (so blur work is
    /// skipped when a wide window already fills the screen).
    func hasVisibleNeighbor(beside t: Tile, in view: Camera? = nil) -> Bool {
        let v = view ?? cam
        return tiles.values.contains { o in
            o !== t && !o.closing && !o.layer.isHidden && !isHiddenCard(o)
                && v.toView(o.layer.frame).intersects(bounds)
        }
    }
    /// Target tile and camera for Near-Full backdrop: activates immediately at flight start so the shade eases in
    /// alongside the camera instead of popping after landing.
    private func nearBackdropTarget() -> (tile: Tile, view: Camera)? {
        if let f = fly {
            guard let t = tiles.values.first(where: { !$0.closing && f.to.near(tileView($0)) }),
                hasVisibleNeighbor(beside: t, in: f.to)
            else { return nil }
            return (t, f.to)
        }
        guard steering == nil, drag == nil, let t = centred, hasVisibleNeighbor(beside: t) else { return nil }
        return (t, cam)
    }
    /// Updates the soft blurred Near-Full backdrop when a narrow window is zoomed in (or flying in) with neighbors visible.
    func updateNearShade() {
        let mode = HotSettings.shared.focusBackdrop
        guard mode != "Canvas", fan == nil, full == nil, splitPair == nil, modal == nil,
            let target = nearBackdropTarget()
        else {
            if nearShaded != nil { hideNearShade() }
            return
        }
        guard nearShaded?.id != target.tile.id || nearShaded?.mode != mode else { return }
        showNearShade(for: target.tile, blur: mode == "Blur", at: target.view)
    }
    func showNearShade(for t: Tile, blur: Bool, at view: Camera? = nil) {
        let id = t.id
        let v = view ?? cam
        nearShaded = (id, blur ? "Blur" : "Dim")
        // Ensure the centred tile sits above every sibling so no neighbor draws unblurred over the shade.
        raise(t)
        let solid = solidMaterials || highContrast || !blur
        let mid = v.toWorld(CGPoint(x: bounds.midX, y: bounds.midY))
        // The shade and the blur come in with the flight, one change. The blur after the landing was a second one, and
        // you saw it. It costs a flight nothing: a picture of 320 pixels, made off the main thread.
        placeShade(below: t.shadow, mid: mid, scale: v.scale, alpha: nearShadeAlpha(blur: blur), reveal: true)
        guard !solid else { return }
        let viewBox = bounds.insetBy(dx: -80, dy: -80)
        let shots = stacked.filter { o in
            o !== t && !isHiddenCard(o) && v.toView(o.layer.frame).intersects(viewBox)
        }.compactMap { o in
            o.layer.contents.map { (picture: $0, part: o.layer.contentsRect, at: o.layer.frame) }
        }
        renderHaze(shots: shots, scale: v.scale) {
            self.nearShaded?.id == id && self.nearShaded?.mode == "Blur" && self.fan == nil
        }
    }
    func hideNearShade() {
        guard nearShaded != nil else { return }
        nearShaded = nil
        hideShade()
    }
    /// The pointer on a stack's badge in t's strip (p: a view point): the badge's part of the strip, left of
    /// the close mark.
    func onBadge(_ t: Tile, _ p: CGPoint) -> Bool {
        guard let b = t.badge, !b.isHidden, !onCloseMark(t, p) else { return false }
        let x = (cam.toWorld(p).x - t.layer.frame.minX) * cam.scale
        return x >= b.frame.minX - 4 && x <= b.frame.maxX + 4
    }
    /// Stack peek: the pointer rests 250 ms on a stack's badge (t), and the cards under the top slide 10 screen
    /// points a step further along their rest offsets and turn 1.5 times their rest angle (spring 0.3 s,
    /// damping 0.8). When the pointer leaves, they go back on pile.gather. It hints "this opens" before the
    /// click. Reduce Motion: none.
    func peekAt(_ t: Tile?) {
        guard t !== peekFor else { return }
        peekFor = t
        guard let t else { return peek(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.peekWait) { [weak self] in
            if let self, self.peekFor === t { self.peek(t) }
        }
    }
    /// The peek look on (t: the top card of a pile) or off (nil). Positions and transforms of layers that
    /// exist, on render-server springs.
    func peek(_ t: Tile?) {
        guard t !== peeked else { return }
        if peeked != nil {
            peeked = nil
            layPiles()
            settleFor(Tokens.pileGather)
        }
        // no motion under a modal's blur (rule 6)
        guard let t, !calm, fan == nil, drag == nil, modal == nil, let c = pile(t), c[0] === t else { return }
        peeked = t
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (m, at, _, degrees) in pileLook(c, step: pileStep).prefix(3) {
            let d = CGFloat((c.firstIndex { $0 === m } ?? 1)) * 10 / cam.scale
            let to = CGPoint(x: at.x + d, y: at.y - d)
            let from = m.layer.position
            put(m, to)
            springMove(m, by: CGPoint(x: from.x - to.x, y: from.y - to.y), Tokens.pilePeek)
            turn(m, degrees * 1.5, Tokens.pilePeek)
        }
        CATransaction.commit()
        settleFor(Tokens.pilePeek)
    }
    /// Gather the fan back into its pile (pile.gather, 24 ms apart), the card you work in on top. pick: that
    /// card goes on top and gets the keyboard. follow: false when the caller moves the view itself.
    func gather(pick: Tile? = nil, follow: Bool = true) {
        guard let f = fan else { return }
        if follow { haptic(.change) }  // not when it closes because of something else you did
        let near = follow ? nearCard : nil
        if pick == nil, near != nil { leaveTile() }  // its card moves away under the pointer
        let pick = pick ?? near
        let over = pick ?? focus
        fan = nil
        showPick(nil)
        if let over, !over.closing, f.pile.contains(over.id) { piles = onTop(piles, over.id) }
        var anchorTile: Tile?
        if let top = piles.first(where: { !Set($0).isDisjoint(with: f.pile) })?.lazy.compactMap({ self.tiles[$0] })
            .first ?? f.pile.lazy.compactMap({ self.tiles[$0] }).first
        {  // the last one left goes back to the pile's place too
            anchorTile = top
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rideHome(top, to: f.anchor, Tokens.pileGather)
            CATransaction.commit()
            raise(top)
        }
        settlePiles()
        savePlaces()
        if let pick, tiles[pick.id] === pick, pick.staged {
            let replaceLookout = lookout == nil || lookout?.near(f.home) == true
            jump(to: pick)
            if replaceLookout { lookout = f.from }
        } else if follow {
            let now = fly?.to ?? steering?.to ?? cam
            let anchorFrame = anchorTile?.layer.frame ?? CGRect(origin: f.anchor, size: .zero)
            let anchorOffScreen = !bounds.isEmpty && !now.toView(anchorFrame).intersects(bounds)
            if (!f.home.near(f.from) && now.near(f.home)) || anchorOffScreen {
                glide(to: adaptCamera(f.from))
            }
        }  // opening it took the view nearer, or you panned the anchor off-screen: back to what you saw
        log("stack: gathered \(f.pile)\(pick.map { ", window \($0.id) on top" } ?? "")")
    }
    /// The keys of an open fan, while Chukki has the keyboard: arrows move the pick, Return takes it, Escape
    /// gathers. Any other key is not the fan's.
    func fanKey(_ code: Int) -> Bool {
        guard var f = fan else { return false }
        switch code {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Tab:
            if code == kVK_LeftArrow || code == kVK_RightArrow || code == kVK_Tab {
                let back =
                    code == kVK_LeftArrow
                    || (code == kVK_Tab && NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
                f.pick = (f.pick + (back ? -1 : 1) + f.pile.count) % f.pile.count
            } else if let t = tiles[f.pile[f.pick]],
                let n = neighbour(
                    of: t.layer.position, CGPoint(x: 0, y: code == kVK_UpArrow ? 1 : -1),
                    f.pile.compactMap { tiles[$0] }.filter { $0 !== t }),
                let idx = f.pile.firstIndex(of: n.id)
            {
                f.pick = idx
            }
            fan = f
            showPick(tiles[f.pile[f.pick]])
            if let t = tiles[f.pile[f.pick]] {
                NSAccessibility.post(
                    element: self, notification: .announcementRequested,
                    userInfo: [.announcement: baseName(t), .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }  // the ring alone says nothing to VoiceOver
        case kVK_Return, kVK_ANSI_KeypadEnter: gather(pick: tiles[f.pile[f.pick]])
        case kVK_Escape: gather()
        default: return false
        }
        return true
    }
    /// Tear-off, past 64 screen points of a drag of a fan card or an Option-drag of a pile's strip: the card
    /// leaves the pile and lifts, the rest closes at the pile's place. In the middle of the drag: positions,
    /// transforms and hidden only (layPiles). The text follows at the release.
    func tearOff(_ t: Tile, anchor a: CGPoint) {
        guard free(.arrange) else { return }
        let rest = (fan.map { $0.pile.compactMap { tiles[$0] } } ?? pile(t) ?? []).filter { $0 !== t }
        fan = nil
        showPick(nil)
        piles = without(piles, [t.id])
        lift(t, true)
        CATransaction.begin()
        defer {
            CATransaction.commit()
            layPiles()
            haptic(.change)
            log("stack: window \(t.id) torn off its pile, \(rest.count) left at \(Int(a.x)),\(Int(a.y))")
        }
        CATransaction.setDisableActions(true)
        if fitted[t.id] != nil, let g = drag, let w = window {  // it takes its own size about the point you hold it by
            let h = cam.toWorld(convert(w.mouseLocationOutsideOfEventStream, from: nil))
            let was = t.layer.bounds.size
            let n = ownSize(t)
            if was.width > 0, was.height > 0 {
                let free = CGPoint(
                    x: h.x - (h.x - g.free.x) * n.width / was.width,
                    y: h.y - (h.y - g.free.y) * n.height / was.height)
                drag?.free = free
                rideHome(t, to: CGPoint(x: free.x + n.width / 2, y: free.y + n.height / 2), Tokens.pileGather)
            }
        }
        if let top = rest.first { rideHome(top, to: a, Tokens.pileGather) }
    }
}
