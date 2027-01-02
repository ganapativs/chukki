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
    let dy = items.map(\.size.height).max()! + CanvasView.header + 160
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

enum ArrangeTarget: Equatable {
    case zone(String)
    case selection([CGWindowID])
    case canvas
}

extension CanvasView {
    /// Single deterministic target rule shared by Toolbar Magic Fit, PickBar Arrange, Zone Action Bar,
    /// right-click Arrange, Menu Bar Arrange, and layout hotkeys.
    func arrangeTargetScope() -> ArrangeTarget {
        pruneWorkingScope()
        if chosen.count > 1 {
            let pickedLeaders = picks.filter { !isUnder($0) }
            let pickedIDs = Set(pickedLeaders.map(\.id))
            if !pickedLeaders.isEmpty {
                let allLeaderIDs = Set(ordered.filter { !isUnder($0) }.map(\.id))
                if pickedIDs == allLeaderIDs {
                    return .canvas
                }
                let matchingZones = canvasZones.filter { z in
                    let zLeaders = Set(zoneLeaderTiles(z.id).map(\.id))
                    return !zLeaders.isEmpty && zLeaders == pickedIDs
                }
                if matchingZones.count == 1, let z = matchingZones.first {
                    return .zone(z.id)
                }
            }
            return .selection(pickedLeaders.map(\.id))
        }
        if let zid = selectedZoneID, zoneStore.zone(id: zid) != nil, !zoneLeaderTiles(zid).isEmpty {
            return .zone(zid)
        }
        if let scope = activeWorkingScope {
            switch scope.kind {
            case .zone(let zid):
                if zoneStore.zone(id: zid) != nil { return .zone(zid) }
            case .selection(let ids):
                let scopeLeaders = ordered.filter { ids.contains($0.id) && !isUnder($0) }
                if !scopeLeaders.isEmpty { return .selection(scopeLeaders.map(\.id)) }
            }
        }
        return .canvas
    }

    /// Unscaled footprint of a leader tile (standalone, stack top, or split pair) at zoom = 1.0.
    /// Uses `t.size` (matching `t.shown2`) so planned rects never overflow while Chrome resizes toward `t.want`.
    func layoutNaturalSize(_ t: Tile) -> CGSize {
        guard let p = split(of: t), let l = tiles[p.left], let r = tiles[p.right] else {
            return t.size
        }
        return CGSize(
            width: l.size.width + SplitSeamView.seamWidth + r.size.width,
            height: max(l.size.height, r.size.height))
    }

    /// Composite bounding box of unzoned leader blocks unioned with participating zone rectangles.
    /// Using the exact same definition before and after layout eliminates asymmetric header/zone drift.
    func compositeLayoutBox(
        leaders: [Tile], zones: [String: CGRect], participatingZoneIDs: Set<String>
    ) -> CGRect? {
        var box: CGRect?
        for zid in participatingZoneIDs {
            guard let zr = zones[zid] else { continue }
            box = box?.union(zr) ?? zr
        }
        for t in leaders {
            let f = block(t)
            let inZone = participatingZoneIDs.contains { zid in
                zones[zid]?.contains(CGPoint(x: f.midX, y: f.midY)) == true
            }
            if !inZone {
                box = box?.union(f) ?? f
            }
        }
        return box
    }

    /// True when every target leader centre/zoom and zone rect already matches the current canvas state.
    func isLayoutNoOp(
        leaders: [Tile],
        toCentres: [CGWindowID: CGPoint],
        toZooms: [CGWindowID: CGFloat]? = nil,
        nextZones: [String: CGRect],
        beforeZones: [String: CGRect]
    ) -> Bool {
        for (id, nr) in nextZones {
            guard let br = beforeZones[id] else { return false }
            if abs(nr.minX - br.minX) > 0.5 || abs(nr.minY - br.minY) > 0.5
                || abs(nr.width - br.width) > 0.5 || abs(nr.height - br.height) > 0.5
            {
                return false
            }
        }
        for t in leaders {
            guard let tc = toCentres[t.id] else { continue }
            let targetZ = toZooms?[t.id] ?? 1.0
            let expectedPos = split(of: t).map { leftSpot($0, mid: tc, zoom: targetZ) } ?? tc
            if hypot(t.layer.position.x - expectedPos.x, t.layer.position.y - expectedPos.y) > 0.5 {
                return false
            }
            if abs(t.zoom - targetZ) > 0.002 {
                return false
            }
        }
        return true
    }

    /// Syncs the Magic Fit wand button's remembered layout style, Settings, and tooltips.
    func syncLastLayout(_ kind: Layout) {
        if lastLayout != kind || Settings.shared.string(.lastLayout) != kind.rawValue {
            lastLayout = kind
            Settings.shared.set(.lastLayout, kind.rawValue)
            toolTips()
        }
    }

    /// Applies non-fill layout centres while normalizing tile zooms to 1.0 (preserving Split proportions),
    /// animating both size and position smoothly when coming from Fill Screen.
    @discardableResult
    func applyNormalizedLayout(
        _ toCentres: [CGWindowID: CGPoint], leaders: [Tile], from: CGPoint
    ) -> [CGWindowID: Double] {
        var morphTo: [CGWindowID: (CGPoint, CGFloat)] = [:]
        var glideTo: [CGWindowID: CGPoint] = [:]
        for t in leaders {
            guard let c = toCentres[t.id] else { continue }
            let isSplit = split(of: t) != nil
            let target = split(of: t).map { leftSpot($0, mid: c, zoom: 1.0) } ?? c
            if !isSplit, let cards = pile(t) {
                for m in cards.dropFirst() where abs(ownZoom(m) - 1.0) > 0.001 || fitted[m.id] != nil {
                    fitted[m.id] = (1.0, max(m.zoom, 0.01))
                }
            }
            if abs(t.zoom - 1.0) > 0.001 || fitted[t.id] != nil {
                morphTo[t.id] = (target, 1.0)
            } else {
                glideTo[t.id] = target
            }
        }
        var waits: [CGWindowID: Double] = [:]
        if !morphTo.isEmpty { waits.merge(morph(morphTo)) { _, b in b } }
        if !glideTo.isEmpty { waits.merge(glideTiles(glideTo, from: from)) { _, b in b } }
        return waits
    }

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
        if kind == .fill { return fillScreen() }
        switch arrangeTargetScope() {
        case .zone(let zid):
            arrangeZone(id: zid, kind: kind)
            return
        case .selection(let targetIDs):
            if splitPair != nil { endSplitPair(animated: false) }
            endFull()
            gather(follow: false)
            let o = targetIDs.compactMap { tiles[$0] }.filter { $0.window != nil && !$0.closing && !isUnder($0) }
            guard !o.isEmpty, let box = around(o) else { return }
            let targetAllIDs = Set(o.flatMap { (pile($0) ?? [$0]).map(\.id) })
            let targetLeaderIDs = Set(o.map(\.id))
            let completeZones = canvasZones.filter { z in
                let zl = zoneLeaderTiles(z.id)
                return !zl.isEmpty && zl.allSatisfy { targetLeaderIDs.contains($0.id) }
            }
            let completeZoneIDs = Set(completeZones.map(\.id))
            let targetCenters = targetAllIDs.compactMap { tiles[$0]?.layer.position }
            let unrelatedZoneRects = canvasZones.filter { zone in
                !completeZoneIDs.contains(zone.id) && !targetCenters.contains { zone.worldRect.contains($0) }
            }.map(\.worldRect)
            let others = tiles.values.filter { !targetAllIDs.contains($0.id) }.map(\.layer.frame) + unrelatedZoneRects
            let f = o.first { $0 === (kind == .around ? aimed : focus) } ?? o.max { $0.used < $1.used }
            let near = kind == .around ? block(f!) : box
            let mid = CGPoint(x: near.midX, y: near.midY)
            let before = centres()
            let beforeZooms = zooms()
            let beforeZones = zoneRectSnapshot()
            let waits: [CGWindowID: Double]
            if !completeZones.isEmpty {
                var remaining = o
                var zoneEntries:
                    [(zone: CanvasZone, leaders: [Tile], internalPos: [CGWindowID: CGPoint], rect: CGRect)] = []
                for zone in completeZones {
                    let members = remaining.filter { zone.containsTileFrame(block($0)) }
                    guard !members.isEmpty else { continue }
                    let memberIDs = Set(members.map(\.id))
                    remaining.removeAll { memberIDs.contains($0.id) }
                    let zItems = members.map {
                        LayoutItem(
                            id: $0.id, profile: $0.profile, incognito: $0.incognito, used: $0.used,
                            size: layoutNaturalSize($0))
                    }
                    let localMid = CGPoint(x: zone.worldRect.midX.rounded(), y: zone.worldRect.midY.rounded())
                    let localPos = arrangement(kind, zItems, around: localMid, focus: f?.id)
                    let memberRects = members.compactMap { t -> CGRect? in
                        guard let c = localPos[t.id] else { return nil }
                        let s = layoutNaturalSize(t)
                        return CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height)
                    }
                    let refit = CanvasZone.enclosingRect(for: memberRects)
                    zoneEntries.append((zone, members, localPos, refit))
                }
                let zoneTokenBase: CGWindowID = 0xF000_0000
                var superItems: [LayoutItem] = []
                for (idx, entry) in zoneEntries.enumerated() {
                    let tok = zoneTokenBase + CGWindowID(idx)
                    superItems.append(
                        LayoutItem(
                            id: tok, profile: nil, incognito: false,
                            used: entry.leaders.map(\.used).max() ?? 0, size: entry.rect.size))
                }
                for t in remaining {
                    superItems.append(
                        LayoutItem(
                            id: t.id, profile: t.profile, incognito: t.incognito, used: t.used,
                            size: layoutNaturalSize(t)))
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
                        zoneTo[t.id] = CGPoint(x: lp.x + dx, y: lp.y + dy)
                    }
                }
                for t in remaining {
                    guard let c = superPos[t.id] else { continue }
                    zoneTo[t.id] = c
                }
                var plannedBox = CGRect.null
                for entry in zoneEntries {
                    if let zr = nextZones[entry.zone.id] { plannedBox = plannedBox.union(zr) }
                }
                for t in remaining {
                    if let c = zoneTo[t.id] {
                        let s = layoutNaturalSize(t)
                        plannedBox = plannedBox.union(
                            CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height))
                    }
                }
                let oldBox =
                    compositeLayoutBox(leaders: o, zones: beforeZones, participatingZoneIDs: completeZoneIDs) ?? box
                let recenter: CGPoint = {
                    if kind == .around, let f, let fc = zoneTo[f.id] {
                        return CGPoint(x: (block(f).midX - fc.x).rounded(), y: (block(f).midY - fc.y).rounded())
                    }
                    guard !plannedBox.isNull else { return .zero }
                    return CGPoint(
                        x: (oldBox.midX - plannedBox.midX).rounded(),
                        y: (oldBox.midY - plannedBox.midY).rounded())
                }()
                let d = clearBy(plannedBox.offsetBy(dx: recenter.x, dy: recenter.y), others)
                let shift = CGPoint(x: recenter.x + d.x, y: recenter.y + d.y)
                if shift != .zero {
                    zoneTo = zoneTo.mapValues { CGPoint(x: $0.x + shift.x, y: $0.y + shift.y) }
                    for entry in zoneEntries {
                        if let zr = nextZones[entry.zone.id] {
                            nextZones[entry.zone.id] = zr.offsetBy(dx: shift.x, dy: shift.y)
                        }
                    }
                }
                let boundsAfterZ = around(o).map { r in
                    zoneEntries.compactMap { nextZones[$0.zone.id] }.reduce(r) { $0.union($1) }
                }
                let camAfterZ = boundsAfterZ.map(allView)
                if isLayoutNoOp(
                    leaders: o, toCentres: zoneTo, nextZones: nextZones, beforeZones: beforeZones)
                {
                    if let camAfterZ, !cam.near(camAfterZ) { glide(to: camAfterZ) }
                    return
                }
                waits = applyNormalizedLayout(zoneTo, leaders: o, from: mid)
                restoreZoneRectSnapshot(nextZones, animated: true)
            } else {
                var to = arrangement(
                    kind,
                    o.map {
                        LayoutItem(
                            id: $0.id, profile: $0.profile, incognito: $0.incognito, used: $0.used,
                            size: layoutNaturalSize($0))
                    }, around: mid, focus: f?.id)
                let planned = o.compactMap { t -> CGRect? in
                    let s = layoutNaturalSize(t)
                    return to[t.id].map {
                        CGRect(x: $0.x - s.width / 2, y: $0.y - s.height / 2, width: s.width, height: s.height)
                    }
                }.reduce(CGRect.null) { $0.union($1) }
                if kind == .around, let f, let fc = to[f.id] {
                    let dx = (block(f).midX - fc.x).rounded()
                    let dy = (block(f).midY - fc.y).rounded()
                    to = to.mapValues { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                } else if !planned.isNull {
                    let dx = (box.midX - planned.midX).rounded()
                    let dy = (box.midY - planned.midY).rounded()
                    to = to.mapValues { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                }
                let shiftedPlanned = o.compactMap { t -> CGRect? in
                    let s = layoutNaturalSize(t)
                    return to[t.id].map {
                        CGRect(x: $0.x - s.width / 2, y: $0.y - s.height / 2, width: s.width, height: s.height)
                    }
                }.reduce(CGRect.null) { $0.union($1) }
                let d = clearBy(shiftedPlanned, others)
                to = to.mapValues { CGPoint(x: $0.x + d.x, y: $0.y + d.y) }
                let boundsAfterNoZone = around(o)
                let camAfterNoZone = boundsAfterNoZone.map(allView)
                if isLayoutNoOp(
                    leaders: o, toCentres: to, nextZones: beforeZones, beforeZones: beforeZones)
                {
                    if let camAfterNoZone, !cam.near(camAfterNoZone) { glide(to: camAfterNoZone) }
                    return
                }
                waits = applyNormalizedLayout(to, leaders: o, from: mid)
                if !canvasZones.isEmpty { layoutZones() }
            }
            let boundsAfter = around(o)
            let tops = boundsAfter.map(allView)
            layPiles(Tokens.arrange, step: tops.map { pileOffset($0.scale) }, after: waits)
            let zoomsChanged = zooms() != beforeZooms
            if centres() != before || zoomsChanged || zoneRectSnapshot() != beforeZones {
                registerUndo(
                    "Arrange", before,
                    zooms: zoomsChanged ? beforeZooms : nil,
                    zones: beforeZones.isEmpty ? nil : beforeZones)
            }
            if let boundsAfter, let camAfter = tops,
                case .selection(let scopeIDs) = activeWorkingScope?.kind
            {
                activeWorkingScope = WorkingScope(
                    kind: .selection(scopeIDs), camera: camAfter, worldRect: boundsAfter,
                    label: activeWorkingScope?.label ?? "\(o.count) \(o.count == 1 ? "window" : "windows")")
            }
            log("arrange: \(kind.title), \(o.count) windows")
            syncLastLayout(kind)
            layoutMap()
            savePlaces()
            if let camAfter = tops { glide(to: camAfter) }
            return
        case .canvas:
            break
        }
        if splitPair != nil { endSplitPair(animated: false) }
        endFull()
        gather(follow: false)
        // a pile is one tile: its top card is placed, the cards under it keep their offsets
        let o = ordered.filter { !isUnder($0) }
        guard !o.isEmpty, let box = allTiles else { return }
        let f = o.first { $0 === (kind == .around ? aimed : focus) } ?? o.max { $0.used < $1.used }
        // around the middle of where they are now
        let near = kind == .around ? block(f!) : box
        let mid = CGPoint(x: near.midX, y: near.midY)
        let before = centres()
        let beforeZooms = zooms()
        let beforeZones = zoneRectSnapshot()
        let waits: [CGWindowID: Double]
        if !canvasZones.isEmpty {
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
                        id: $0.id, profile: $0.profile, incognito: $0.incognito, used: $0.used,
                        size: layoutNaturalSize($0))
                }
                let localMid = CGPoint(x: zone.worldRect.midX.rounded(), y: zone.worldRect.midY.rounded())
                let localPos = arrangement(kind, zItems, around: localMid, focus: f?.id)
                let memberRects = members.compactMap { t -> CGRect? in
                    guard let c = localPos[t.id] else { return nil }
                    let s = layoutNaturalSize(t)
                    return CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height)
                }
                let refit = CanvasZone.enclosingRect(for: memberRects)
                zoneEntries.append((zone, members, localPos, refit))
            }
            // Super-items: each non-empty zone block + each unzoned leader tile.
            let zoneTokenBase: CGWindowID = 0xF000_0000
            var superItems: [LayoutItem] = []
            for (idx, entry) in zoneEntries.enumerated() {
                let tok = zoneTokenBase + CGWindowID(idx)
                superItems.append(
                    LayoutItem(
                        id: tok, profile: nil, incognito: false,
                        used: entry.leaders.map(\.used).max() ?? 0, size: entry.rect.size))
            }
            for t in remaining {
                superItems.append(
                    LayoutItem(
                        id: t.id, profile: t.profile, incognito: t.incognito, used: t.used,
                        size: layoutNaturalSize(t)))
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
                    zoneTo[t.id] = CGPoint(x: lp.x + dx, y: lp.y + dy)
                }
            }
            for t in remaining {
                guard let c = superPos[t.id] else { continue }
                zoneTo[t.id] = c
            }
            var plannedBox = CGRect.null
            for entry in zoneEntries {
                if let zr = nextZones[entry.zone.id] { plannedBox = plannedBox.union(zr) }
            }
            for t in remaining {
                if let c = zoneTo[t.id] {
                    let s = layoutNaturalSize(t)
                    plannedBox = plannedBox.union(
                        CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height))
                }
            }
            let partIDs = Set(zoneEntries.map(\.zone.id))
            let oldBox = compositeLayoutBox(leaders: o, zones: beforeZones, participatingZoneIDs: partIDs) ?? box
            let shift: CGPoint = {
                if kind == .around, let f, let fc = zoneTo[f.id] {
                    return CGPoint(x: (block(f).midX - fc.x).rounded(), y: (block(f).midY - fc.y).rounded())
                }
                guard !plannedBox.isNull else { return .zero }
                return CGPoint(
                    x: (oldBox.midX - plannedBox.midX).rounded(),
                    y: (oldBox.midY - plannedBox.midY).rounded())
            }()
            if shift != .zero {
                zoneTo = zoneTo.mapValues { CGPoint(x: $0.x + shift.x, y: $0.y + shift.y) }
                for entry in zoneEntries {
                    if let zr = nextZones[entry.zone.id] {
                        nextZones[entry.zone.id] = zr.offsetBy(dx: shift.x, dy: shift.y)
                    }
                }
            }
            let afterBox = around(o).map { r in
                zoneEntries.compactMap { nextZones[$0.zone.id] }.reduce(r) { $0.union($1) }
            }
            let camAfter = afterBox.map(allView)
            if isLayoutNoOp(leaders: o, toCentres: zoneTo, nextZones: nextZones, beforeZones: beforeZones) {
                if let camAfter, !cam.near(camAfter) { glide(to: camAfter) }
                return
            }
            waits = applyNormalizedLayout(zoneTo, leaders: o, from: mid)
            restoreZoneRectSnapshot(nextZones, animated: true)
        } else {
            var to = arrangement(
                kind,
                o.map {
                    LayoutItem(
                        id: $0.id, profile: $0.profile, incognito: $0.incognito, used: $0.used,
                        size: layoutNaturalSize($0))
                }, around: mid, focus: f?.id)
            let plannedBox = o.compactMap { t -> CGRect? in
                let s = layoutNaturalSize(t)
                return to[t.id].map {
                    CGRect(x: $0.x - s.width / 2, y: $0.y - s.height / 2, width: s.width, height: s.height)
                }
            }.reduce(CGRect.null) { $0.union($1) }
            let shift: CGPoint = {
                if kind == .around, let f, let fc = to[f.id] {
                    return CGPoint(x: (block(f).midX - fc.x).rounded(), y: (block(f).midY - fc.y).rounded())
                }
                guard !plannedBox.isNull else { return .zero }
                return CGPoint(x: (box.midX - plannedBox.midX).rounded(), y: (box.midY - plannedBox.midY).rounded())
            }()
            if shift != .zero {
                to = to.mapValues { CGPoint(x: $0.x + shift.x, y: $0.y + shift.y) }
            }
            let camAfter = around(o).map(allView)
            if isLayoutNoOp(leaders: o, toCentres: to, nextZones: beforeZones, beforeZones: beforeZones) {
                if let camAfter, !cam.near(camAfter) { glide(to: camAfter) }
                return
            }
            waits = applyNormalizedLayout(to, leaders: o, from: mid)
        }
        let tops = around(o).map(allView)
        // the cards under a top go with it, with the step of the zoom the view goes to
        layPiles(Tokens.arrange, step: tops.map { pileOffset($0.scale) }, after: waits)
        let zoomsChanged = zooms() != beforeZooms
        if centres() != before || zoomsChanged || zoneRectSnapshot() != beforeZones {
            registerUndo(
                "Arrange", before,
                zooms: zoomsChanged ? beforeZooms : nil,
                zones: beforeZones.isEmpty ? nil : beforeZones)
        }
        log("arrange: \(kind.title), \(o.count) windows")
        syncLastLayout(kind)  // the Arrange button's click does this one next
        layoutMap()
        savePlaces()
        fitAll()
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
        zones: [String: CGRect]? = nil, scope: WorkingScope? = nil, captureScope: Bool = true
    ) {
        let savedScope = captureScope ? activeWorkingScope : scope
        // the Edit menu reads "Undo Move" or "Undo Arrange"
        undoStep(name) {
            $0.registerUndo(withTarget: self) {
                $0.putBack(before, name, zooms: zooms, zones: zones, scope: savedScope)
            }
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
        zones: [String: CGRect]? = nil, scope: WorkingScope? = nil
    ) {
        let curZones = zones != nil ? zoneRectSnapshot() : nil
        let curScope = activeWorkingScope
        registerUndo(
            name, centres(), zooms: z.map { _ in zooms() }, zones: curZones, scope: curScope, captureScope: false)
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
        let scopeAction = name == "Arrange" || name == "Fill Zone" || name == "Arrange Zone"
        if scopeAction {
            if let scope {
                activeWorkingScope = scope
                layoutWorkingScopeChip()
            } else {
                clearWorkingScope(animated: false)
            }
        }
        log("undo: \(name.lowercased()), \(c.filter { tiles[$0.key] != nil }.count) windows back where they were")
        layoutMap()
        savePlaces()
        if scopeAction {
            if let cam = adaptedWorkingScopeCamera() {
                glide(to: cam)
            } else {
                fitAll()
            }
        }
    }
}
