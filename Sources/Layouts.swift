// Layouts: the five ways Arrange lays out the windows (DESIGN.md section 3), as pure functions from tiles to
// centres; the springs that move tiles; undo.
import AppKit

// each tile move and card turn gets its own animation key, so a later one can find an earlier one that has not
// begun (unbegun)
var moveSerial = 0

enum Layout: String, CaseIterable {
    case grid, profile, around, recent, fill  // fill: Sizes.swift, it scales the tiles
    var index: Int { Layout.allCases.firstIndex(of: self)! }
    // its key: control-option-G, P, F, T, R (hot key 30 + index)
    var title: String { Copy.key("layout.\(rawValue)").title }
}
struct LayoutItem { let id: CGWindowID, profile: String?, incognito: Bool, used: Double, size: CGSize }

/// A centre for every item. items: in jump-key order. centre: the middle of the layout (Around This Window: the
/// focus tile's own centre, so it stays put). Cells are 120 points apart, the name strip counted in. Every origin
/// lands on whole points, so with an odd side the centre is on a half point.
func arrangement(_ kind: Layout, _ items: [LayoutItem], around centre: CGPoint, focus: CGWindowID?) -> [CGWindowID:
    CGPoint]
{
    guard !items.isEmpty else { return [:] }
    let dx = items.map(\.size.width).max()! + 120
    let dy = items.map(\.size.height).max()! + CanvasView.header + 120
    let recent = items.sorted { $0.used != $1.used ? $0.used > $1.used : $0.id < $1.id }  // most recent first
    var cells: [(id: CGWindowID, col: CGFloat, row: CGFloat)] = []  // from the middle; rows count downward
    switch kind {
    case .grid:  // today's grid, jump-key order
        let cols = Int(Double(items.count).squareRoot().rounded(.up))
        let rows = (items.count + cols - 1) / cols
        for (i, t) in items.enumerated() {
            cells.append((t.id, CGFloat(i % cols) - CGFloat(cols - 1) / 2, CGFloat(i / cols) - CGFloat(rows - 1) / 2))
        }
    case .profile:  // one row per profile by name, incognito last; each row by recent use
        let rows = Dictionary(grouping: recent) { ($0.incognito ? "1" : "0") + ($0.profile ?? "") }.sorted {
            $0.key < $1.key
        }
        for (r, g) in rows.enumerated() {
            for (i, t) in g.value.enumerated() {
                cells.append(
                    (t.id, CGFloat(i) - CGFloat(g.value.count - 1) / 2, CGFloat(r) - CGFloat(rows.count - 1) / 2))
            }
        }
    case .around:  // the focus tile in the middle, the others in rings around it, the most recent in the nearest cell
        let mid = items.first { $0.id == focus } ?? recent[0]
        let n = Int(Double(items.count).squareRoot()) + 1
        let around = (-n...n).flatMap { c in (-n...n).map { r in (CGFloat(c), CGFloat(r)) } }.filter { $0 != (0, 0) }
        let ring = around.sorted { a, b in
            let near: (CGFloat, CGFloat) = (hypot(a.0 * dx, a.1 * dy), atan2(a.1, a.0))
            let far: (CGFloat, CGFloat) = (hypot(b.0 * dx, b.1 * dy), atan2(b.1, b.0))
            return near < far
        }
        cells.append((mid.id, 0, 0))
        for (i, t) in recent.filter({ $0.id != mid.id }).enumerated() { cells.append((t.id, ring[i].0, ring[i].1)) }
    // one row, oldest left, newest right (Fill Screen has its own plan, fillPlan; here only for the pure check)
    case .recent, .fill:
        for (i, t) in recent.reversed().enumerated() {
            cells.append((t.id, CGFloat(i) - CGFloat(items.count - 1) / 2, 0))
        }
    }
    let size = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.size) })
    return Dictionary(
        uniqueKeysWithValues: cells.map { c in
            let s = size[c.id]!
            let o = CGPoint(
                x: (centre.x + c.col * dx - s.width / 2).rounded(), y: (centre.y - c.row * dy - s.height / 2).rounded())
            return (c.id, CGPoint(x: o.x + s.width / 2, y: o.y + s.height / 2))
        })
}

extension CanvasView {
    /// Every window's centre now: what undo puts back.
    func centres() -> [CGWindowID: CGPoint] {
        Dictionary(
            uniqueKeysWithValues: tiles.values.filter { $0.window != nil }.map { t in
                (t.id, fan.flatMap { $0.pile.contains(t.id) ? $0.anchor : nil } ?? restSpot(t) ?? t.layer.position)
            })
    }  // an open stack is a passing look: the pile's place is what is kept, and what an undo goes back to

    /// Arrange, then the camera fits all. Command-Z puts every tile back.
    func arrange(_ kind: Layout = .grid) {
        guard free(.arrange) else { return }  // Lock.swift
        haptic(.land)
        if splitPair != nil { endSplitPair(animated: false) }
        endFull()
        if kind == .fill { return fillScreen() }
        gather(follow: false)
        // several selected: only they are arranged, clear of the others, and the view shows them
        let few = chosen.count > 1
        // a pile is one tile: its top card is placed, the cards under it keep their offsets
        let o = (few ? picks : ordered).filter { !isUnder($0) }
        guard !o.isEmpty, let box = few ? around(o) : allTiles else { return }
        let f = o.first { $0 === (kind == .around ? aimed : focus) } ?? o.max { $0.used < $1.used }
        // around the middle of where they are now
        let near = kind == .around ? block(f!) : box
        let mid = CGPoint(x: near.midX, y: near.midY)
        var to = arrangement(
            kind,
            o.map {
                LayoutItem(
                    id: $0.id, profile: $0.profile, incognito: $0.incognito, used: $0.used, size: block($0).size)
            }, around: mid, focus: f?.id)
        if few {
            let d = clearBy(
                o.compactMap { t in
                    let s = block(t).size
                    return to[t.id].map {
                        CGRect(x: $0.x - s.width / 2, y: $0.y - s.height / 2, width: s.width, height: s.height)
                    }
                }.reduce(.null) { $0.union($1) }, unpicked())
            to = to.mapValues { CGPoint(x: $0.x + d.x, y: $0.y + d.y) }
        }
        for t in o {  // a split is placed by its middle, and its left half leads
            if let p = split(of: t), let c = to[t.id] { to[t.id] = leftSpot(p, mid: c, zoom: t.zoom) }
        }
        let before = centres()
        let beforeZones = zoneRectSnapshot()
        let waits: [CGWindowID: Double]
        if !few, !canvasZones.isEmpty {
            var remaining = o
            var zoneEntries: [(zone: CanvasZone, leaders: [Tile], internalPos: [CGWindowID: CGPoint], rect: CGRect)] =
                []
            for zone in canvasZones {
                let members = remaining.filter { zone.containsTileFrame(block($0)) }
                guard !members.isEmpty else { continue }
                let memberIDs = Set(members.map(\.id))
                remaining.removeAll { memberIDs.contains($0.id) }
                let zItems = members.map {
                    LayoutItem(
                        id: $0.id, profile: $0.profile, incognito: $0.incognito, used: $0.used, size: block($0).size)
                }
                let localMid = CGPoint(x: zone.worldRect.midX, y: zone.worldRect.midY)
                let localPos = arrangement(kind, zItems, around: localMid, focus: f?.id)
                let memberRects = members.compactMap { t -> CGRect? in
                    guard let c = localPos[t.id] else { return nil }
                    let s = block(t).size
                    return CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height)
                }
                let refit = CanvasZone.enclosingRect(for: memberRects)
                zoneEntries.append((zone, members, localPos, refit))
            }
            // Super-items: each non-empty zone block + each unzoned leader tile.
            let zoneTokenBase: CGWindowID = 0xF000_0000
            var superItems: [LayoutItem] = []
            var zoneIndexByToken: [CGWindowID: Int] = [:]
            for (idx, entry) in zoneEntries.enumerated() {
                let tok = zoneTokenBase + CGWindowID(idx)
                zoneIndexByToken[tok] = idx
                superItems.append(
                    LayoutItem(
                        id: tok, profile: nil, incognito: false,
                        used: entry.leaders.map(\.used).max() ?? 0, size: entry.rect.size))
            }
            for t in remaining {
                superItems.append(
                    LayoutItem(
                        id: t.id, profile: t.profile, incognito: t.incognito, used: t.used, size: block(t).size))
            }
            let focusSuperID: CGWindowID? = {
                guard let fid = f?.id else { return nil }
                if let idx = zoneEntries.firstIndex(where: { $0.leaders.contains { $0.id == fid } }) {
                    return zoneTokenBase + CGWindowID(idx)
                }
                return fid
            }()
            let superPos = arrangement(kind, superItems, around: mid, focus: focusSuperID)
            var zoneTo: [CGWindowID: CGPoint] = [:]
            var nextZones = beforeZones
            for (idx, entry) in zoneEntries.enumerated() {
                let tok = zoneTokenBase + CGWindowID(idx)
                guard let targetMid = superPos[tok] else { continue }
                let dx = (targetMid.x - entry.rect.midX).rounded()
                let dy = (targetMid.y - entry.rect.midY).rounded()
                nextZones[entry.zone.id] = entry.rect.offsetBy(dx: dx, dy: dy)
                for t in entry.leaders {
                    guard let lp = entry.internalPos[t.id] else { continue }
                    let shifted = CGPoint(x: lp.x + dx, y: lp.y + dy)
                    if let p = split(of: t) {
                        zoneTo[t.id] = leftSpot(p, mid: shifted, zoom: t.zoom)
                    } else {
                        zoneTo[t.id] = shifted
                    }
                }
            }
            for t in remaining {
                guard let c = superPos[t.id] else { continue }
                if let p = split(of: t) {
                    zoneTo[t.id] = leftSpot(p, mid: c, zoom: t.zoom)
                } else {
                    zoneTo[t.id] = c
                }
            }
            waits = glideTiles(zoneTo, from: mid)
            restoreZoneRectSnapshot(nextZones)
        } else {
            waits = glideTiles(to, from: mid)
            if !canvasZones.isEmpty { layoutZones() }
        }
        let tops = around(few ? o : ordered.filter { !isUnder($0) }).map(allView)
        // the cards under a top go with it, with the step of the zoom the view goes to
        layPiles(Tokens.arrange, step: tops.map { pileOffset($0.scale) }, after: waits)
        if centres() != before || zoneRectSnapshot() != beforeZones {
            registerUndo("Arrange", before, zones: beforeZones.isEmpty ? nil : beforeZones)
        }
        log("arrange: \(kind.title), \(o.count) windows")
        if lastLayout != kind || Settings.shared.string(.lastLayout) != kind.rawValue {
            lastLayout = kind
            Settings.shared.set(.lastLayout, kind.rawValue)
            toolTips()
        }  // the Arrange button's click does this one next
        layoutMap()
        savePlaces()
        if few, let b = around(o) { glide(to: allView(b)) } else { fitAll() }
    }
    func around(_ ts: [Tile]) -> CGRect? { ts.map(block).reduce(nil as CGRect?) { $0?.union($1) ?? $1 } }
    /// The tiles a layout of the selection must not cover.
    func unpicked() -> [CGRect] { tiles.values.filter { !chosen.contains($0.id) }.map(\.layer.frame) }

    /// Tiles go to new centres with a spring, the one that lands nearest to `from` first, 12 ms apart (from
    /// nil: all at once). The model values change now, so the camera's fit, clicks and saved places see the
    /// end. The motion is an additive render-server animation, so a new move adds to one still running and
    /// nothing runs per frame.
    @discardableResult func glideTiles(
        _ to: [CGWindowID: CGPoint], from: CGPoint?, spring: Tokens.Spring = Tokens.arrange
    ) -> [CGWindowID: Double] {
        let d = { (p: CGPoint) in from.map { hypot(p.x - $0.x, p.y - $0.y) } ?? 0 }
        let moving = to.compactMap { id, c in tiles[id].map { ($0, c) } }.sorted { d($0.1) < d($1.1) }
        var waits: [CGWindowID: Double] = [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, (t, c)) in moving.enumerated() {
            waits[t.id] = from == nil ? 0 : Tokens.stagger(i, moving.count, Tokens.staggerArrange)
            let p0 = t.layer.position
            let s = t.layer.bounds.size
            let p1 = CGPoint(
                // Whole-point origins
                x: (c.x - s.width / 2).rounded() + s.width / 2, y: (c.y - s.height / 2).rounded() + s.height / 2)
            guard p1 != p0 else { continue }
            put(t, p1)
            springMove(t, by: CGPoint(x: p0.x - p1.x, y: p0.y - p1.y), spring, delay: waits[t.id]!)
        }
        CATransaction.commit()
        return waits
    }
    /// The layers of a tile ride from `by` away back to their model place on spring `s`. Reduce Motion: no
    /// ride, the tile fades in at its new place (120 ms).
    func springMove(_ t: Tile, by d: CGPoint, _ s: Tokens.Spring, delay: Double = 0) {
        let ls = [t.layer, t.shadow, t.strip] + (focus === t ? [ring] : [])
        if calm {  // additive from -1: a layer whose model opacity is 0 (a hidden strip) stays hidden
            let f = CABasicAnimation(keyPath: "opacity")
            f.isAdditive = true
            f.fromValue = -1
            f.toValue = 0
            f.duration = Tokens.calmFade
            f.timingFunction = easeOut
            for l in ls { l.add(f, forKey: "calm") }
            return
        }
        moveSerial += 1
        // the strip apart: a morph gives it its own offset (Sizes.swift), so it holds its own
        for g in [ls.filter { $0 !== t.strip }, [t.strip]] {
            let a = Tokens.spring("position", s)
            let held = unbegun(g, "move").compactMap { ($0 as? NSValue)?.pointValue }
            a.isAdditive = true
            a.fromValue = NSValue(point: held.reduce(d) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) })
            a.toValue = NSValue(point: .zero)
            if delay > 0 {
                a.beginTime = CACurrentMediaTime() + delay
                a.fillMode = .backwards
            }  // waits at the old spot
            for l in g { l.add(a, forKey: "move\(moveSerial)") }
        }
    }
    /// A staggered move that has not begun yet holds all of its offset; a new move on top of it sent the tile
    /// to 2 x old - new and back. The new move takes those offsets over: they are returned (fromValues) and
    /// removed from every layer in `ls`.
    func unbegun(_ ls: [CALayer], _ prefix: String) -> [Any] {
        guard let l = ls.first else { return [] }
        let now = CACurrentMediaTime()
        return (l.animationKeys() ?? []).filter { $0.hasPrefix(prefix) }.compactMap { k in
            guard let a = l.animation(forKey: k) as? CABasicAnimation, a.beginTime > now, let v = a.fromValue else {
                return nil
            }
            for m in ls { m.removeAnimation(forKey: k) }
            return v
        }
    }

    func registerUndo(
        _ name: String, _ before: [CGWindowID: CGPoint], zooms: [CGWindowID: CGFloat]? = nil,
        zones: [String: CGRect]? = nil
    ) {
        // the Edit menu reads "Undo Move" or "Undo Arrange"
        undoStep(name) {
            $0.registerUndo(withTarget: self) { $0.putBack(before, name, zooms: zooms, zones: zones) }
        }
    }
    /// One action, one undo step. AppKit closes its automatic undo group only at the end of an event, so
    /// actions with no event between them (test hook lines, a demo's drop) fell into one group, and "Undo
    /// Unstack" took back an earlier Stack too. So each action makes its own group, with the automatic one off
    /// for that moment; inside an undo or redo the manager groups itself. Closing the automatic group by hand
    /// does not work: AppKit closes it once more at the end of the event, and two actions in one event stopped
    /// the app.
    func undoStep(_ name: String, _ register: (UndoManager) -> Void) {
        guard let u = window?.undoManager else { return }
        u.levelsOfUndo = 100  // 0, the default, keeps every step until the quit
        let own = !u.isUndoing && !u.isRedoing
        if own {
            u.groupsByEvent = false
            u.beginUndoGrouping()
        }
        register(u)
        u.setActionName(name)
        if own {
            u.endUndoGrouping()
            u.groupsByEvent = true
        }
    }
    /// Undo and redo: every tile back where it was. It registers its own way back as it runs, which is the redo.
    func putBack(
        _ c: [CGWindowID: CGPoint], _ name: String, zooms z: [CGWindowID: CGFloat]? = nil,
        zones: [String: CGRect]? = nil
    ) {
        let curZones = zones != nil ? zoneRectSnapshot() : nil
        registerUndo(name, centres(), zooms: z.map { _ in zooms() }, zones: curZones)
        if splitPair != nil { endSplitPair(animated: false) }
        gather(follow: false)  // an open stack closes: the places are those of the canvas
        // a card under a top goes with it (layPiles)
        for t in tiles.values where isUnder(t) { if let k = z?[t.id] { fitted[t.id] = (k, t.zoom) } }
        let c = c.filter { id, _ in tiles[id].map { !isUnder($0) } ?? false }
        layPiles(
            Tokens.arrange,
            after: z.map { z in
                morph(Dictionary(uniqueKeysWithValues: c.map { id, p in (id, (p, z[id] ?? tiles[id]!.zoom)) }))
            } ?? glideTiles(c, from: nil))
        if let zones {
            restoreZoneRectSnapshot(zones)
        } else if !canvasZones.isEmpty {
            layoutZones()
        }
        log("undo: \(name.lowercased()), \(c.filter { tiles[$0.key] != nil }.count) windows back where they were")
        layoutMap()
        savePlaces()
        if name == "Arrange" { fitAll() }
    }
}
