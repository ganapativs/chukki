// Guides: alignment guides and snapping while you drag a tile, and the snap to the grid when you let go. DESIGN.md
// section 3. The maths is pure (snap, gridSnap, checked in guidesCheck). The look is one screen-space layer with a
// pool of lines made once: a drag event sets frames and hidden only.
import AppKit

/// A guide line in world points. gap: an equal-gap segment and its size, drawn with end ticks and a capsule label.
struct Guide: Equatable { var a: CGPoint, b: CGPoint, gap: Int? }

/// Where the dragged tile goes for one drag event. r: the tile where your hand has it (world points, name strip
/// counted in the height). others: tiles within one screen of the view. scale: screen points per world point. held:
/// the snapped origin per axis after the last event. off: Command is down, no snapping. An axis snaps when an edge
/// or the centre comes within 8 screen points of another tile's, or a gap to a neighbour in the same row within 8
/// of an equal gap (the standard 120, or a gap between two other tiles in a row). It lets go only past 12. No
/// easing: the hand leads.
func snap(_ r: CGRect, others: [CGRect], scale: CGFloat, held: (x: CGFloat?, y: CGFloat?), off: Bool) -> (
    origin: CGPoint, held: (x: CGFloat?, y: CGFloat?), guides: [Guide]
) {
    guard !off else { return (r.origin, (nil, nil), []) }
    // y is x with the axes swapped
    let flip = { (q: CGRect) in CGRect(x: q.minY, y: q.minX, width: q.height, height: q.width) }
    let back = { (g: Guide) in Guide(a: CGPoint(x: g.a.y, y: g.a.x), b: CGPoint(x: g.b.y, y: g.b.x), gap: g.gap) }
    let flippedOthers = others.map(flip)
    let xGaps = equalGaps(others)
    let yGaps = equalGaps(flippedOthers)
    let x = snapAxis(r, others, xGaps, scale, held.x)
    let y = snapAxis(flip(r), flippedOthers, yGaps, scale, held.y)
    let o = CGPoint(x: x ?? r.minX, y: y ?? r.minY)
    let at = CGRect(origin: o, size: r.size)
    var g =
        (x == nil ? [] : guides(at, others, xGaps, scale))
        + (y == nil ? [] : guides(flip(at), flippedOthers, yGaps, scale).map(back))
    g = g.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    return (o, (x, y), g)
}

/// The gaps that count as equal along x: the standard 120 and each gap between two other tiles that share a row.
/// Uses a Set<Int> for O(1) dedup instead of O(G) linear scans.
private func equalGaps(_ others: [CGRect]) -> [CGFloat] {
    var g: [CGFloat] = [120]
    var seen: Set<Int> = [1200]
    for a in others {
        for b in others where b.minX > a.maxX && b.minY < a.maxY && a.minY < b.maxY {
            let d = b.minX - a.maxX
            let key = Int((d * 10).rounded())
            if seen.insert(key).inserted { g.append(d) }
        }
    }
    return g
}

/// The snapped left edge along x, or nil.
private func snapAxis(_ r: CGRect, _ others: [CGRect], _ gaps: [CGFloat], _ scale: CGFloat, _ held: CGFloat?)
    -> CGFloat?
{
    if let h = held, abs(h - r.minX) * scale <= 12 { return h }
    let w = r.width
    var best: CGFloat?
    func offer(_ v: CGFloat) { if abs(v - r.minX) < abs((best ?? .infinity) - r.minX) { best = v } }
    for o in others {
        [o.minX, o.maxX, o.minX - w, o.maxX - w, o.midX - w / 2].forEach(offer)  // edge to edge, centre to centre
        guard o.minY < r.maxY, r.minY < o.maxY else { continue }  // equal gaps only within a row
        for g in gaps {
            offer(o.maxX + g)
            offer(o.minX - g - w)
        }
    }
    return best.flatMap { abs($0 - r.minX) * scale <= 8 ? $0.rounded() : nil }
}

/// The lines for a tile snapped along x: one vertical line per aligned edge or centre, over both tiles plus 24
/// screen points; equal gaps as segments.
private func guides(_ r: CGRect, _ others: [CGRect], _ gaps: [CGFloat], _ scale: CGFloat) -> [Guide] {
    let pad = 24 / scale
    var out: [Guide] = []
    for (x, theirs) in [
        (r.minX, \CGRect.minX), (r.maxX, \CGRect.minX), (r.minX, \CGRect.maxX), (r.maxX, \CGRect.maxX),
        (r.midX, \CGRect.midX),
    ] {
        let hit = others.filter { abs($0[keyPath: theirs] - x) < 0.5 }
        guard !hit.isEmpty else { continue }
        out.append(
            Guide(
                a: CGPoint(x: x, y: min(r.minY, hit.map(\.minY).min()!) - pad),
                b: CGPoint(x: x, y: max(r.maxY, hit.map(\.maxY).max()!) + pad), gap: nil))
    }
    let row = others.filter { $0.minY < r.maxY && r.minY < $0.maxY }
    var pairs: [(CGRect, CGRect)] = []
    if let l = row.filter({ $0.maxX <= r.minX + 0.5 }).max(by: { $0.maxX < $1.maxX }) { pairs.append((l, r)) }
    if let n = row.filter({ $0.minX >= r.maxX - 0.5 }).min(by: { $0.minX < $1.minX }) { pairs.append((r, n)) }
    for (a, b) in pairs {
        let g = b.minX - a.maxX
        guard g > 0.5, gaps.contains(where: { abs($0 - g) < 0.5 }) else { continue }
        let same = others.flatMap { p in
            others.compactMap { q in
                q.minX > p.maxX && abs(q.minX - p.maxX - g) < 0.5 && q.minY < p.maxY && p.minY < q.maxY ? (p, q) : nil
            }
        }  // the pairs it matches
        for (p, q) in [(a, b)] + same {
            let y = (max(p.minY, q.minY) + min(p.maxY, q.maxY)) / 2
            out.append(Guide(a: CGPoint(x: p.maxX, y: y), b: CGPoint(x: q.minX, y: y), gap: Int(g.rounded())))
        }
    }
    return out
}

/// The snap to the grid when you let go: the tile's top-left corner goes to the nearest 40 point world point, each
/// axis on its own, if that is within 8 screen points.
func gridSnap(_ p: CGPoint, scale: CGFloat) -> CGPoint {
    func one(_ v: CGFloat) -> CGFloat {
        let n = (v / 40).rounded() * 40
        return abs(n - v) * scale <= 8 ? n : v
    }
    return CGPoint(x: one(p.x), y: one(p.y))
}

/// One drag of a tile: where your hand has its origin, the snap per axis, every centre before the drag (undo).
/// mates (Stacks.swift) = the cards under it with offsets (a pile moves as one). tear = a fan card or an
/// Option-drag of a pile's strip, which leaves its pile past 64 screen points (torn). home = centre at the start.
/// piles = piles before the drag (undo).
struct Drag {
    let tile: Tile
    var free: CGPoint
    var held: (x: CGFloat?, y: CGFloat?) = (nil, nil)
    let before: [CGWindowID: CGPoint]
    var mates: [(Tile, CGPoint)] = [], tear = false, torn = false, home = CGPoint.zero, piles: [[CGWindowID]] = [],
        group = false  // group: the selected windows move together, and stack on nothing
    var hid: Set<CGWindowID> = []  // the strips this drag faded out (hideStrips)
    // it began in the browser's header (carry): macOS has had its mouse-up, so no event may say when it ends
    var carried = false
}

extension CanvasView {
    func dragBegin(_ t: Tile, tear: Bool = false) {
        peekAt(nil)  // a peeked stack goes back to rest first: the mates' offsets are taken from the rest look
        let p = t.layer.position
        drag = Drag(
            tile: t, free: CGPoint(x: p.x - t.layer.bounds.width / 2, y: p.y - t.layer.bounds.height / 2),
            before: centres(), tear: tear, home: p, piles: piles)
        let all = Set(targets(t).flatMap { pile($0) ?? [$0] })
        if !tear, targets(t).count == 1, let c = pile(t) {
            drag!.group = split(of: t) != nil  // a split goes on no other window
            drag!.mates = c.filter { $0 !== t }.map {
                ($0, CGPoint(x: $0.layer.position.x - p.x, y: $0.layer.position.y - p.y))
            }
        }  // drag the strip of a pile: all cards follow
        else if !tear, targets(t).count > 1 {
            drag!.group = true
            // back to front, so they keep their order; then the cards deep in a pile
            let seen = stacked.filter(all.contains)
            for m in seen + all.subtracting(seen) where m !== t {
                raise(m)
                drag!.mates.append((m, CGPoint(x: m.layer.position.x - p.x, y: m.layer.position.y - p.y)))
            }
        }
        raise(t)
        // the tile you carry lies above the others, and stays there. A tear-off lifts at 64 points
        if !tear { lift(t, true) }
    }
    /// One drag event: d in screen points. Sets positions and the guide lines' frames only (frame rule).
    /// hand: your pointer in the view, which picks between Stack and Swap (Swap.swift).
    func dragBy(_ d: CGPoint, free off: Bool, hand: CGPoint? = nil) {
        guard var g = drag else { return }
        let t = g.tile
        let s = cam.scale
        let size = t.layer.bounds.size
        let near = bounds.insetBy(dx: -bounds.width, dy: -bounds.height)
        g.free.x += d.x / s
        g.free.y += d.y / s
        let skip = [t] + g.mates.map(\.0)
        var others: [CGRect] = []
        if Settings.shared.bool(.guides) {
            let skipSet = g.mates.count > 1 ? Set(skip.map(ObjectIdentifier.init)) : nil
            others.reserveCapacity(tiles.count)
            for u in tiles.values where !u.closing {
                if let skipSet {
                    if skipSet.contains(ObjectIdentifier(u)) { continue }
                } else if u === t || g.mates.first?.0 === u {
                    continue
                }
                var f = u.layer.frame
                if cam.toView(f).intersects(near) {
                    f.size.height += CanvasView.header
                    others.append(f)
                }
            }
        }
        let out = snap(
            CGRect(origin: g.free, size: CGSize(width: size.width, height: size.height + CanvasView.header)),
            others: others, scale: s, held: g.held, off: off)
        if (out.held.x != nil && out.held.x != g.held.x) || (out.held.y != nil && out.held.y != g.held.y) {
            haptic(.snap)
        }  // once per new snap
        g.held = out.held
        let c = CGPoint(x: out.origin.x + size.width / 2, y: out.origin.y + size.height / 2)
        let tearNow =
            g.tear && !g.torn
            && hypot(g.free.x + size.width / 2 - g.home.x, g.free.y + size.height / 2 - g.home.y) * s > 64
        if tearNow { g.torn = true }
        drag = g
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        put(t, c)
        for (m, o) in g.mates { put(m, CGPoint(x: c.x + o.x, y: c.y + o.y)) }
        showGuides(out.guides)
        CATransaction.commit()
        hideStrips(under: t, skip: skip)
        if tearNow { tearOff(t, anchor: fan?.anchor ?? g.home) }  // Stacks.swift: the card lifts, the pile closes
        // over 40% of another tile: a stack or a swap on release. Command held, or a locked layout: it
        // lies where you put it
        if !g.group, !g.tear || g.torn {
            aim(off || lock.contains(.arrange) ? nil : CGRect(origin: out.origin, size: size), skip: skip)
            offer(hand)
        }
        // Update only dragged tiles' map blocks in O(1) while they stay inside the current map frame,
        // falling back to a full layoutMap() only when a tile pushes the world bounds outward.
        if let map, !map.isHidden, mapK > 0 {
            let under = piles.isEmpty ? [:] : pileDepths()
            let fine = min(mapBox.bounds.height / 84, 1)
            let gap = 0.25 + 0.5 * fine
            let bounds = mapBox.bounds.insetBy(dx: 1, dy: 1)
            var needsFull = false
            for u in skip {
                let r = mapRect((under[u.id]?.top ?? u).layer.frame)
                if mapBlocks[u.id] == nil || !bounds.contains(r) {
                    needsFull = true
                    break
                }
            }
            if needsFull {
                layoutMap()
            } else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for u in skip {
                    if let l = mapBlocks[u.id] {
                        let d = under[u.id].map { CGFloat(min($0.depth, 3)) } ?? 0
                        l.frame = mapRect((under[u.id]?.top ?? u).layer.frame).insetBy(dx: gap, dy: gap).offsetBy(
                            dx: 2 * d * fine, dy: -2 * d * fine)
                    }
                }
                CATransaction.commit()
            }
        }
    }
    /// The hand lets go: the grid catches the tile if no guide did (snap.release spring), the tile lands on
    /// whole points, and the move can be undone.
    func dragEnd(free off: Bool) {
        guard let g = drag else { return }
        let choice = dropBar.isHidden ? .stack : dropBar.choice
        drag = nil
        offer(nil)
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.stripHide)
        CATransaction.setAnimationTimingFunction(easeOut)
        // the hidden strips come back, each with its own look (the W < 140 rule)
        for id in g.hid { if let u = tiles[id] { layoutLabel(u) } }
        CATransaction.commit()
        // the full pass waits for the release spring: no stream change while the tile still moves
        settleFor(Tokens.snapRelease)
        let t = g.tile
        let size = t.layer.bounds.size
        let p0 = t.layer.position
        if let tg = target {  // a stack forms (Stacks.swift); no grid snap
            aim(nil, skip: [])
            lift(t, false)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            showGuides([])
            CATransaction.commit()
            switch choice {
            case .swap: return exchange(t, tg, home: g.home, before: g.before)
            case .split:
                // one window with one: the rest of a stack you held goes back to where it was
                for (m, o) in g.mates { put(m, CGPoint(x: g.home.x + o.x, y: g.home.y + o.y)) }
                return splitDrop(t, pile(tg)?.first ?? tg, x: g.home.x, before: g.before, was: g.piles)
            case .stack: break
            }
            return stack([t] + g.mates.map(\.0), onto: tg, before: g.before, was: g.piles)
        }
        if g.tear, !g.torn {  // let go before 64 points: the card goes back to its spot in the pile or the fan
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            showGuides([])
            put(t, g.home)
            springMove(t, by: CGPoint(x: p0.x - g.home.x, y: p0.y - g.home.y), Tokens.snapRelease)
            CATransaction.commit()
            return layoutMap()
        }
        var o = CGPoint(x: p0.x - size.width / 2, y: p0.y - size.height / 2)
        if !off, g.held.x == nil, g.held.y == nil, Settings.shared.bool(.snapGrid) {
            let tl = gridSnap(CGPoint(x: o.x, y: o.y + size.height), scale: cam.scale)
            if hypot(tl.x - o.x, tl.y - size.height - o.y) * cam.scale > 0.5 { haptic(.snap) }
            o = CGPoint(x: tl.x, y: tl.y - size.height)
        }
        // The origin on whole points
        let p1 = CGPoint(x: o.x.rounded() + size.width / 2, y: o.y.rounded() + size.height / 2)
        lift(t, false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        showGuides([])
        put(t, p1)
        if hypot(p1.x - p0.x, p1.y - p0.y) * cam.scale > 0.5 {
            springMove(t, by: CGPoint(x: p0.x - p1.x, y: p0.y - p1.y), Tokens.snapRelease)
        }
        for (m, q) in g.mates {
            let q0 = m.layer.position
            let q1 = CGPoint(x: p1.x + q.x, y: p1.y + q.y)
            put(m, q1)
            if q0 != q1 { springMove(m, by: CGPoint(x: q0.x - q1.x, y: q0.y - q1.y), Tokens.snapRelease) }
        }
        CATransaction.commit()
        if g.torn {
            let s0 = splits
            setSplits(splits)  // a half you pulled out: the two windows get their own sizes back
            undoPiles("Unstack", g.piles, g.before, s0)
            dressStrips()
        }  // the text of the torn card and its old pile, now at rest
        else if centres() != g.before {
            registerUndo("Move", g.before)
        }
        layoutMap()
    }
    /// Strips have no backing, so a strip that the dragged tile or its strip covers fades out (80 ms, opacity
    /// only), and back when it is clear. A strip in world points: the tile's width, 28 screen points above it.
    /// Only strips that show are hidden; only the ones hidden here come back.
    func hideStrips(under t: Tile, skip: [Tile]) {
        guard var g = drag else { return }
        let h = CanvasView.header / cam.scale
        let strip = { (u: Tile) in
            CGRect(x: u.layer.frame.minX, y: u.layer.frame.maxY, width: u.layer.frame.width, height: h)
        }
        let mine = t.layer.frame.union(strip(t))
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.stripHide)
        CATransaction.setAnimationTimingFunction(easeOut)
        for u in tiles.values where u.window != nil && !skip.contains(where: { $0 === u }) {
            let hit = strip(u).intersects(mine)
            let shown = u.strip.opacity == 1
            if hit, shown {
                u.strip.opacity = 0
                g.hid.insert(u.id)
            } else if !hit, !shown, g.hid.contains(u.id) {
                u.strip.opacity = 1
                g.hid.remove(u.id)
            }
        }
        CATransaction.commit()
        drag = g
    }
    /// Dragged: scale 1.015 and the stronger shadow, 120 ms. Reduce Motion: the shadow only.
    func lift(_ t: Tile, _ on: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.lift)
        CATransaction.setAnimationTimingFunction(easeOut)
        let k: CGFloat = on && !calm ? 1.015 : 1
        for l in [t.layer, t.shadow] { l.setAffineTransform(CGAffineTransform(scaleX: k, y: k)) }
        t.shadow.opacity = on ? shadowLift : shadowRest
        CATransaction.commit()
    }

    /// The guide lines on the screen. Inside the caller's transaction; no layer is made after the first drag,
    /// no text is set unless a gap's number changes.
    func showGuides(_ list: [Guide]) {
        if guideLayer.superlayer == nil {
            guideLayer.frame = bounds
            guideLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            guideLayer.opacity = 0
            layer!.insertSublayer(guideLayer, above: lens)  // the world lies in the lens (Switcher.swift)
        }
        let need = list.reduce(0) { $0 + ($1.gap == nil ? 1 : 3) }
        let labels = list.filter { $0.gap != nil }.count
        while guideLines.count < need {
            let l = CALayer()
            l.actions = Chrome.still("position", "bounds", "hidden", "contents", "backgroundColor")
            guideLayer.addSublayer(l)
            guideLines.append(l)
        }
        while guideLabels.count < labels {
            let l = CATextLayer()
            l.actions = Chrome.still("position", "bounds", "hidden", "contents", "backgroundColor", "string")
            l.font = Tokens.font(Tokens.badge)
            l.fontSize = Tokens.badge.size
            l.alignmentMode = .center
            l.contentsScale = max(window?.backingScaleFactor ?? 2, 1)
            l.cornerRadius = 8
            l.foregroundColor = Tokens.onAccent(self)
            guideLayer.addSublayer(l)
            guideLabels.append(l)
        }
        let accent = Tokens.accent.withAlphaComponent(0.9).cgColor
        let fill = Tokens.accentFill(self)  // the gap label is text: on the fill made for it
        var li = 0
        var la = 0
        func line(_ r: CGRect) {
            let l = guideLines[li]
            li += 1
            l.frame = r
            l.backgroundColor = accent
            l.blend(hidden: false, Tokens.guideIn)
        }
        for g in list {
            let a = cam.toView(CGRect(origin: g.a, size: .zero)).origin
            let b = cam.toView(CGRect(origin: g.b, size: .zero)).origin
            let up = abs(a.x - b.x) < 0.01
            line(
                up
                    ? CGRect(x: a.x.rounded() - 0.5, y: min(a.y, b.y), width: 1, height: abs(b.y - a.y))
                    : CGRect(x: min(a.x, b.x), y: a.y.rounded() - 0.5, width: abs(b.x - a.x), height: 1))
            guard let gap = g.gap else { continue }
            for p in [a, b] {
                line(
                    up
                        ? CGRect(x: p.x.rounded() - 3, y: p.y.rounded() - 0.5, width: 6, height: 1)
                        : CGRect(x: p.x.rounded() - 0.5, y: p.y.rounded() - 3, width: 1, height: 6))
            }  // 6 point end ticks
            let l = guideLabels[la]
            let text = "\(gap)"
            let w = CGFloat(text.count) * 6.5 + 12
            la += 1
            if l.string as? String != text { l.string = text }
            l.frame = CGRect(
                x: ((a.x + b.x) / 2 - w / 2).rounded(), y: ((a.y + b.y) / 2 - 8).rounded(), width: w, height: 16)
            l.backgroundColor = fill
            l.blend(hidden: false, Tokens.guideIn)
        }
        for l in guideLines[li...] where !l.isHidden { l.blend(hidden: true, Tokens.guideOut) }
        for l in guideLabels[la...] where !l.isHidden { l.blend(hidden: true, Tokens.guideOut) }
        let to: Float = list.isEmpty ? 0 : 1  // guide: 80 ms in, 150 ms out
        guard guideLayer.opacity != to else { return }
        let f = CABasicAnimation(keyPath: "opacity")
        f.fromValue = guideLayer.presentation()?.opacity ?? guideLayer.opacity
        f.toValue = to
        f.duration = to == 1 ? Tokens.guideIn : Tokens.guideOut
        f.timingFunction = easeOut
        guideLayer.add(f, forKey: "fade")
        guideLayer.opacity = to
    }
}
