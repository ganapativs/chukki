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
/// Precomputed non-dragged tile rects and equal gaps for O(1)-alloc 120 Hz snapping across a drag.
struct SnapCache {
    let others: [CGRect]
    let flippedOthers: [CGRect]
    let xGaps: [CGFloat]
    let yGaps: [CGFloat]
}

@inline(__always)
private func flipRect(_ q: CGRect) -> CGRect {
    CGRect(x: q.minY, y: q.minX, width: q.height, height: q.width)
}

func makeSnapCache(_ others: [CGRect]) -> SnapCache {
    let flipped = others.map(flipRect)
    return SnapCache(others: others, flippedOthers: flipped, xGaps: equalGaps(others), yGaps: equalGaps(flipped))
}

func snap(_ r: CGRect, others: [CGRect], scale: CGFloat, held: (x: CGFloat?, y: CGFloat?), off: Bool) -> (
    origin: CGPoint, held: (x: CGFloat?, y: CGFloat?), guides: [Guide]
) {
    guard !off else { return (r.origin, (nil, nil), []) }
    return snapCached(r, cache: makeSnapCache(others), scale: scale, held: held, off: false)
}

func snapCached(_ r: CGRect, cache: SnapCache, scale: CGFloat, held: (x: CGFloat?, y: CGFloat?), off: Bool) -> (
    origin: CGPoint, held: (x: CGFloat?, y: CGFloat?), guides: [Guide]
) {
    guard !off else { return (r.origin, (nil, nil), []) }
    // y is x with the axes swapped
    let back = { (g: Guide) in Guide(a: CGPoint(x: g.a.y, y: g.a.x), b: CGPoint(x: g.b.y, y: g.b.x), gap: g.gap) }
    let x = snapAxis(r, cache.others, cache.xGaps, scale, held.x)
    let y = snapAxis(flipRect(r), cache.flippedOthers, cache.yGaps, scale, held.y)
    let o = CGPoint(x: x ?? r.minX, y: y ?? r.minY)
    let at = CGRect(origin: o, size: r.size)
    var g =
        (x == nil ? [] : guides(at, cache.others, cache.xGaps, scale))
        + (y == nil ? [] : guides(flipRect(at), cache.flippedOthers, cache.yGaps, scale).map(back))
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
    let halfW = w * 0.5
    let rx = r.minX
    var best = CGFloat.infinity
    var bestDist = CGFloat.infinity
    @inline(__always) func offer(_ v: CGFloat) {
        let d = abs(v - rx)
        if d < bestDist {
            bestDist = d
            best = v
        }
    }
    for o in others {
        offer(o.minX)
        offer(o.maxX)
        offer(o.minX - w)
        offer(o.maxX - w)
        offer(o.midX - halfW)
        guard o.minY < r.maxY, r.minY < o.maxY else { continue }  // equal gaps only within a row
        for g in gaps {
            offer(o.maxX + g)
            offer(o.minX - g - w)
        }
    }
    return bestDist.isFinite && bestDist * scale <= 8 ? best.rounded() : nil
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
    var skipIDs: Set<CGWindowID> = []
    var snapCache: SnapCache?
    var rooms: [Drop: (rect: CGRect, zoom: CGFloat)] = [:]  // the frames of its choices, for the target it has
}

extension CanvasView {
    private func buildDragSnapCache(skipIDs: Set<CGWindowID>) -> SnapCache {
        let near = bounds.insetBy(dx: -bounds.width, dy: -bounds.height)
        var others: [CGRect] = []
        others.reserveCapacity(tiles.count)
        for u in tiles.values where !u.closing && !skipIDs.contains(u.id) {
            var f = u.layer.frame
            if cam.toView(f).intersects(near) {
                f.size.height += CanvasView.header
                others.append(f)
            }
        }
        return makeSnapCache(others)
    }

    func dragBegin(_ t: Tile, tear: Bool = false) {
        hideNearShade()
        peekAt(nil)  // a peeked stack goes back to rest first: the mates' offsets are taken from the rest look
        let p = t.layer.position
        var g = Drag(
            tile: t, free: CGPoint(x: p.x - t.layer.bounds.width / 2, y: p.y - t.layer.bounds.height / 2),
            before: centres(), tear: tear, home: p, piles: piles)
        let all = Set(targets(t).flatMap { pile($0) ?? [$0] })
        if !tear, targets(t).count == 1, let c = pile(t) {
            g.mates = c.filter { $0 !== t }.map {
                ($0, CGPoint(x: $0.layer.position.x - p.x, y: $0.layer.position.y - p.y))
            }
        }  // drag the strip of a pile: all cards follow
        else if !tear, targets(t).count > 1 {
            g.group = true
            // back to front, so they keep their order; then the cards deep in a pile
            let seen = stacked.filter(all.contains)
            for m in seen + all.subtracting(seen) where m !== t {
                raise(m)
                g.mates.append((m, CGPoint(x: m.layer.position.x - p.x, y: m.layer.position.y - p.y)))
            }
        }
        var skipIDs: Set<CGWindowID> = [t.id]
        for (m, _) in g.mates { skipIDs.insert(m.id) }
        g.skipIDs = skipIDs
        if HotSettings.shared.guides {
            g.snapCache = buildDragSnapCache(skipIDs: skipIDs)
        }
        drag = g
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
        g.free.x += d.x / s
        g.free.y += d.y / s
        // A whole split pair snaps and drop-targets as one combined block (whether dragged by its left or right half).
        let wholeSplit = !g.tear && !g.group && split(of: t) != nil && !g.mates.isEmpty
        var footprint = CGRect(origin: g.free, size: size)
        if wholeSplit {
            let leadCentre = CGPoint(x: g.free.x + size.width / 2, y: g.free.y + size.height / 2)
            for (m, o) in g.mates {
                let ms = m.layer.bounds.size
                footprint = footprint.union(
                    CGRect(
                        x: leadCentre.x + o.x - ms.width / 2, y: leadCentre.y + o.y - ms.height / 2,
                        width: ms.width, height: ms.height))
            }
        }
        let footDelta = CGPoint(x: footprint.minX - g.free.x, y: footprint.minY - g.free.y)
        let out: (origin: CGPoint, held: (x: CGFloat?, y: CGFloat?), guides: [Guide])
        if HotSettings.shared.guides {
            let cache = g.snapCache ?? buildDragSnapCache(skipIDs: g.skipIDs)
            if g.snapCache == nil { g.snapCache = cache }
            out = snapCached(
                CGRect(
                    origin: footprint.origin,
                    size: CGSize(width: footprint.width, height: footprint.height + CanvasView.header)),
                cache: cache, scale: s, held: g.held, off: off)
        } else {
            out = (footprint.origin, (nil, nil), [])
        }
        if (out.held.x != nil && out.held.x != g.held.x) || (out.held.y != nil && out.held.y != g.held.y) {
            haptic(.snap)
        }  // once per new snap
        g.held = out.held
        let leadOrigin = CGPoint(x: out.origin.x - footDelta.x, y: out.origin.y - footDelta.y)
        let c = CGPoint(x: leadOrigin.x + size.width / 2, y: leadOrigin.y + size.height / 2)
        let tearNow =
            g.tear && !g.torn
            && hypot(g.free.x + size.width / 2 - g.home.x, g.free.y + size.height / 2 - g.home.y) * s > 64
        if tearNow {
            g.torn = true
            g.snapCache = nil
        }
        drag = g
        let skip = [t] + g.mates.map(\.0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        put(t, c)
        for (m, o) in g.mates { put(m, CGPoint(x: c.x + o.x, y: c.y + o.y)) }
        showGuides(out.guides)
        CATransaction.commit()  // not over the next lines: the lift of a card and the scale of the target ease
        if tearNow { tearOff(t, anchor: fan?.anchor ?? g.home) }  // Stacks.swift: the card lifts, the pile closes
        // over 40% of another tile: a stack or a swap on release. Command held, or a locked layout: it
        // lies where you put it
        if !g.group, !g.tear || g.torn {
            aim(
                off || lock.contains(.arrange) ? nil : CGRect(origin: out.origin, size: footprint.size),
                skip: skip, hand: hand)
            offer(hand)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var mapNeedsFull = false
        if HotSettings.shared.showMap, let map, !map.isHidden, mapK > 0 {
            let under = piles.isEmpty ? [:] : pileDepths()
            let fine = min(mapBox.bounds.height / 84, 1)
            let gap = 0.25 + 0.5 * fine
            let mapArea = mapBox.bounds.insetBy(dx: 1, dy: 1)
            for u in skip {
                let r = mapRect((under[u.id]?.top ?? u).layer.frame)
                if mapBlocks[u.id] == nil || !mapArea.contains(r) {
                    mapNeedsFull = true
                    break
                }
            }
            if !mapNeedsFull {
                for u in skip {
                    if let l = mapBlocks[u.id] {
                        let d = under[u.id].map { CGFloat(min($0.depth, 3)) } ?? 0
                        l.frame = mapRect((under[u.id]?.top ?? u).layer.frame).insetBy(dx: gap, dy: gap).offsetBy(
                            dx: 2 * d * fine, dy: -2 * d * fine)
                    }
                }
            }
        }
        CATransaction.commit()
        if mapNeedsFull { layoutMap() }
        hideStrips(under: t, skipIDs: g.skipIDs)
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
        // one that closed in your hand is dropped on nothing
        let tg = tiles[t.id] === t && !t.closing ? target : nil
        if target != nil { aim(nil, skip: []) }
        if !off, let tg {  // a stack forms (Stacks.swift); no grid snap
            lift(t, false)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            showGuides([])
            CATransaction.commit()
            switch choice {
            case .swap: return exchange(t, tg, from: leaves(g, to: tg), before: g.before, was: g.piles)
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
        if !off, g.held.x == nil, g.held.y == nil, HotSettings.shared.snapGrid {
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
            let (s0, z) = (splits, zooms())
            setSplits(splits)  // a half you pulled out: the two windows get their own sizes back
            undoPiles(splits == s0 ? Copy.Strip.unstack : Copy.Strip.separate, g.piles, g.before, s0, z)
            dressStrips()
        }  // the text of the torn card and its old pile, now at rest
        else if centres() != g.before {
            registerUndo("Move", g.before)
        }
        layoutMap()
    }
    /// Escape: nothing is dropped, and what you carried goes back to where you took it.
    func dragCancel() {
        guard let g = drag else { return }
        aim(nil, skip: [])
        if g.tear, !g.torn { return dragEnd(free: true) }  // it goes back to its stack by itself
        drag = nil
        offer(nil)
        for id in g.hid { if let u = tiles[id] { layoutLabel(u) } }
        lift(g.tile, false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        showGuides([])
        CATransaction.commit()
        if g.torn { piles = g.piles }
        glideTiles(g.before, from: nil, spring: Tokens.snapRelease)
        settlePiles(Tokens.snapRelease)
    }
    /// Strips have no backing, so a strip that any dragged tile (lead, split mate, or multi-select companion) or its
    /// strip covers fades out (80 ms, opacity only), and back when clear. Only opens an 80 ms fade transaction when at
    /// least one strip changes state.
    func hideStrips(under t: Tile, skipIDs: Set<CGWindowID>) {
        guard var g = drag else { return }
        let h = CanvasView.header / cam.scale
        var covered: [CGRect] = []
        covered.reserveCapacity(1 + g.mates.count)
        let tf = t.layer.frame
        covered.append(CGRect(x: tf.minX, y: tf.minY, width: tf.width, height: tf.height + h))
        for (m, _) in g.mates {
            let mf = m.layer.frame
            covered.append(
                CGRect(x: mf.minX, y: mf.minY, width: mf.width, height: mf.height + (m.strip.isHidden ? 0 : h)))
        }
        var toHide: [Tile] = []
        var toShow: [Tile] = []
        for u in tiles.values where u.window != nil && !skipIDs.contains(u.id) {
            let uf = u.layer.frame
            let stripRect = CGRect(x: uf.minX, y: uf.maxY, width: uf.width, height: h)
            let hit = covered.contains { $0.intersects(stripRect) }
            let shown = u.strip.opacity == 1
            if hit, shown {
                toHide.append(u)
            } else if !hit, !shown, g.hid.contains(u.id) {
                toShow.append(u)
            }
        }
        guard !toHide.isEmpty || !toShow.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.stripHide)
        CATransaction.setAnimationTimingFunction(easeOut)
        for u in toHide {
            u.strip.opacity = 0
            g.hid.insert(u.id)
        }
        for u in toShow {
            u.strip.opacity = 1
            g.hid.remove(u.id)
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
        swell(t, k, whole: true)
        t.shadow.opacity = on ? shadowLift : shadowRest
        CATransaction.commit()
    }
    /// t shown at k of its size; whole: a split about its own middle, so its halves stay together.
    func swell(_ t: Tile, _ k: CGFloat, whole: Bool) {
        let p = whole || k == 1 ? split(of: t) : nil
        let r = block(t)
        for u in p.map({ $0.pile.compactMap { tiles[$0] } }) ?? [t] {
            let c = u.layer.position
            let m = CGAffineTransform(
                a: k, b: 0, c: 0, d: k, tx: p == nil ? 0 : (r.midX - c.x) * (1 - k),
                ty: p == nil ? 0 : (r.midY - c.y) * (1 - k))
            for l in [u.layer, u.shadow] { l.setAffineTransform(m) }
        }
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
