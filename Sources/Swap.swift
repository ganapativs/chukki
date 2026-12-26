// What a window held over another one offers: Stack, Split and Swap, by where your hand is. What is lit is what happens
// when you let go. Swap: the two change places, each at the size of the place it goes to. A stack and a split go as one,
// and a split has room for two, so with one there is no Split. Also Stack With, Split With and
// Swap With, in the strip's menu and in Arrange, for the keyboard and VoiceOver.
import AppKit

/// Where a window of `size` stands in a cell: whole, in the middle, its title in line with the cell's top. Never past
/// its real size (or the scale you gave it), where its text would blur.
func seat(_ size: CGSize, in cell: CGRect, zoom: CGFloat) -> (centre: CGPoint, zoom: CGFloat) {
    let k = min(cell.width / max(size.width, 1), cell.height / max(size.height, 1), max(zoom, 1))
    return (CGPoint(x: cell.midX, y: cell.maxY - size.height * k / 2), k)
}

/// What a drop does. In the order of the bar, from the left.
enum Drop: Int, CaseIterable {
    case stack, split, swap
    var title: String { [Copy.Strip.stack, Copy.Strip.split, Copy.Strip.swap][rawValue] }
    var icon: String { ["stack", "splitWith", "swapWith"][rawValue] }
    /// The choice of `all` for a hand `x` points from the middle, with parts `w` wide. 6 points of rest at each border, so
    /// a hand that stands there does not flicker between two. now: the one that is lit.
    static func at(_ x: CGFloat, part w: CGFloat, of all: [Drop] = Drop.allCases, now: Drop?) -> Drop {
        let lit = now.flatMap(all.firstIndex)
        let i = (1..<all.count).last { i in
            x > (CGFloat(i) - CGFloat(all.count) / 2) * w + (lit.map { $0 >= i ? -6 : 6 } ?? 0)
        }
        return all[i ?? 0]
    }
}

/// The choices on the window you hold another one over. One solid capsule, a plate that slides under the choice.
final class DropBar: CALayer {
    static let part = CGSize(width: 84, height: 34)
    private let plate = CALayer(), marks = Drop.allCases.map { _ in CALayer() },
        texts = Drop.allCases.map { _ in CATextLayer() }
    private(set) var choice = Drop.stack
    private var wide = Drop.allCases.map { _ in CGFloat(0) }
    /// The choices it shows, and the window it is about.
    var parts = Drop.allCases { didSet { if parts != oldValue { lay() } } }
    var about: CGWindowID?

    override init() {
        super.init()
        let p = Self.part
        let still = Chrome.still("position", "bounds", "contents", "hidden", "opacity", "backgroundColor")
        actions = still
        cornerRadius = (p.height + 6) / 2
        cornerCurve = .continuous
        borderWidth = 1
        shadowOffset = CGSize(width: 0, height: -4)
        shadowRadius = 12
        plate.actions = still
        plate.frame = CGRect(origin: CGPoint(x: 3, y: 3), size: p)
        plate.cornerRadius = p.height / 2
        plate.cornerCurve = .continuous
        addSublayer(plate)
        for (i, s) in Drop.allCases.map(\.title).enumerated() {
            wide[i] = (s as NSString).size(withAttributes: [.font: Tokens.font(Tokens.keyCap)]).width.rounded(.up) + 2
            marks[i].actions = still
            marks[i].contentsGravity = .resizeAspect
            texts[i].actions = still
            texts[i].string = s
            texts[i].font = Tokens.font(Tokens.keyCap)
            texts[i].fontSize = Tokens.keyCap.size
            addSublayer(marks[i])
            addSublayer(texts[i])
        }
        lay()
        isHidden = true
    }
    private func lay() {
        let p = Self.part
        bounds = CGRect(x: 0, y: 0, width: p.width * CGFloat(parts.count) + 6, height: p.height + 6)
        // Explicit shadowPath avoids an offscreen alpha-mask pass over live 120 Hz tiles while keeping the pill legible
        // over dark or busy window content.
        shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        for (i, d) in Drop.allCases.enumerated() {
            let n = parts.firstIndex(of: d)
            marks[i].isHidden = n == nil
            texts[i].isHidden = n == nil
            let x = 3 + p.width * CGFloat(n ?? 0) + ((p.width - 20 - wide[i]) / 2).rounded()
            marks[i].frame = CGRect(x: x, y: 13, width: 14, height: 14)
            texts[i].frame = CGRect(x: x + 20, y: 10.5, width: wide[i], height: 16)
        }
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { nil }

    func paint(in v: NSView, scale: CGFloat) {
        let th = Settings.shared.theme
        backgroundColor = Tokens.solid(light: th.light).cgColor
        borderColor = th.ink.withAlphaComponent(highContrast ? 0.5 : 0.18).cgColor
        shadowColor = NSColor.black.cgColor
        shadowOpacity = solidMaterials ? 0 : (th.light ? 0.14 : 0.30)
        plate.backgroundColor = Tokens.accentFill(v)
        for (i, d) in Drop.allCases.enumerated() {
            let lit = d == choice
            let c = lit ? Tokens.onAccent(v) : th.ink.withAlphaComponent(Tokens.inkPrimary).cgColor
            marks[i].contents = Chrome.mark(NSColor(cgColor: c) ?? th.ink, Copy.icons[d.icon]!, "")
            texts[i].foregroundColor = c
            texts[i].contentsScale = scale
        }
    }
    func choose(_ d: Drop, in v: NSView, scale: CGFloat, slides: Bool) {
        choice = d
        let to = 3 + Self.part.width * (CGFloat(parts.firstIndex(of: d) ?? 0) + 0.5)
        if slides {
            let a = CABasicAnimation(keyPath: "position.x")
            a.fromValue = plate.presentation()?.position.x ?? plate.position.x
            a.toValue = to
            a.duration = Tokens.hoverOut
            a.timingFunction = easeOut
            plate.add(a, forKey: "slide")
        }
        plate.position.x = to
        paint(in: v, scale: scale)
    }
}

extension CanvasView {
    /// What `t` takes with its middle at `at`; for the left half of a split both halves, unless it is alone.
    private func room(_ t: Tile, at: CGPoint, alone: Bool = false) -> CGRect {
        if !alone, split(of: t) != nil {
            return block(t).offsetBy(dx: at.x - t.layer.position.x, dy: at.y - t.layer.position.y)
        }
        let s = t.layer.bounds.size
        return CGRect(x: at.x - s.width / 2, y: at.y - s.height / 2, width: s.width, height: s.height)
    }
    /// The size at 100% and the scale `t` has when it leaves its place. alone: a half without its split, as it was before.
    private func load(_ t: Tile, alone: Bool) -> (size: CGSize, zoom: CGFloat) {
        guard let p = split(of: t) else { return (t.size, t.zoom) }
        if alone { return (p.was(t.id), p.zoom(t.id)) }
        let r = block(t)
        return (CGSize(width: r.width / t.zoom, height: r.height / t.zoom), t.zoom)
    }
    /// The place what you hold leaves to u: its own. A card out of a stack left none, so the free spot nearest to it.
    func leaves(_ g: Drag, to u: Tile) -> CGRect {
        let a = pile(g.tile)?.first ?? g.tile
        guard g.tear else { return cell(a, at: g.before[a.id] ?? g.home) }
        let l = load(u, alone: true)
        let size = CGSize(width: l.size.width * l.zoom, height: l.size.height * l.zoom)
        let c = freeSpot(near: g.home, among: occupied(not: u).filter { $0 != g.tile.layer.position }, size: size)
        return CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
    }
    /// The place `t` has, with its middle at `at`. After a swap that is the whole place it was given, also where the
    /// window does not fill it: so a second swap puts both back as they were.
    func cell(_ t: Tile, at: CGPoint) -> CGRect {
        let now = room(t, at: at)
        guard let c = cells[t.id], abs(c.at.minX - now.minX) < 1, abs(c.at.minY - now.minY) < 1,
            abs(c.at.width - now.width) < 1, abs(c.at.height - now.height) < 1
        else { return now }
        return c.cell
    }

    /// At each step of a drag: what the window under it offers. hand: your pointer in the view.
    func offer(_ hand: CGPoint?) {
        guard let g = drag, let t = target else {
            dropBar.blend(hidden: true, Tokens.hoverIn)
            return swapGhost.blend(hidden: true, Tokens.hoverIn)
        }
        // one window over a split is about the half under it; all else is about the whole
        let pair = split(of: t)
        let alone = pair != nil && g.mates.isEmpty
        let seen = cam.toView(room(t, at: t.layer.position, alone: alone)).intersection(bounds)
        guard !seen.isNull else { return }
        let scale = max(window?.backingScaleFactor ?? 2, 1)
        // a split is two windows: no third one beside them
        let parts = pair != nil || split(of: g.tile) != nil ? [.stack, .swap] : Drop.allCases
        let hidden = dropBar.isHidden
        let fresh = hidden || dropBar.parts != parts
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if dropBar.superlayer == nil { layer!.insertSublayer(dropBar, above: lens) }
        dropBar.parts = parts
        let half = CGSize(width: dropBar.bounds.width / 2 + 8, height: dropBar.bounds.height / 2 + 8)
        let barX = min(max(seen.midX, half.width), max(half.width, bounds.width - half.width)).rounded()
        var minY = half.height
        var maxY = max(minY, bounds.height - half.height)
        // Keep the capsule clear of the visible floating toolbar (or Zen Mode pill) so tiles near the top or
        // bottom-left never tuck Stack/Split/Swap behind it.
        let topChrome = zenMode ? zenPill : toolbar
        if let bar = topChrome, !bar.isHidden, bar.alphaValue > 0.01,
            barX + half.width > bar.frame.minX, barX - half.width < bar.frame.maxX
        {
            if bar.frame.minY > bounds.height / 2 {
                maxY = max(minY, min(maxY, bar.frame.minY - half.height))
            } else {
                minY = min(maxY, max(minY, bar.frame.maxY + half.height))
            }
        }
        let barY = min(max(seen.midY, minY), maxY).rounded()
        let pos = CGPoint(x: barX, y: barY)
        // Match choice hit zones to the clamped capsule position so hovering over a button near a screen edge always
        // lights the button under the pointer; on small unclamped tiles, split across the tile's own thirds/halves.
        let clampedX = abs(barX - seen.midX) > 0.5
        let hitPart = clampedX ? DropBar.part.width : min(DropBar.part.width, seen.width / CGFloat(parts.count))
        let d = Drop.at(
            hand.map { $0.x - barX } ?? -.infinity, part: hitPart, of: parts, now: fresh ? nil : dropBar.choice)
        // from one half to the other the bar goes along with your hand
        if !hidden, !calm, dropBar.about != t.id, let from = dropBar.presentation()?.position {
            let m = CABasicAnimation(keyPath: "position")
            (m.fromValue, m.toValue, m.duration, m.timingFunction) = (
                NSValue(point: from), NSValue(point: pos), Tokens.hoverOut, easeOut
            )
            dropBar.add(m, forKey: "along")
        }
        dropBar.about = t.id
        dropBar.position = pos
        if fresh || d != dropBar.choice {
            dropBar.choose(d, in: self, scale: scale, slides: !fresh && !calm)
            if !hidden { haptic(.pass) }
        }
        if hidden, !calm {
            let pop = CABasicAnimation(keyPath: "transform.scale")
            (pop.fromValue, pop.toValue, pop.duration, pop.timingFunction) = (0.95, 1.0, Tokens.hoverIn, easeOut)
            dropBar.add(pop, forKey: "appear")
        }
        dropBar.blend(hidden: false, Tokens.hoverIn)
        if d != .stack {
            // where the other window goes, or what the two will take together
            let (to, zoom) =
                g.rooms[d]
                ?? {
                    if d == .split {
                        return (splitRoom(g.tile, t, mid: t.layer.position, zoom: ownZoom(t)), ownZoom(t))
                    }
                    let l = load(t, alone: alone)
                    let q = seat(l.size, in: leaves(g, to: t), zoom: l.zoom)
                    let size = CGSize(width: l.size.width * q.zoom, height: l.size.height * q.zoom)
                    return (
                        CGRect(
                            x: q.centre.x - size.width / 2, y: q.centre.y - size.height / 2, width: size.width,
                            height: size.height), q.zoom
                    )
                }()
            drag?.rooms[d] = (to, zoom)
            if swapGhost.superlayer == nil {
                swapGhost.actions = Chrome.ringActions
                swapGhost.cornerCurve = .continuous
                world.insertSublayer(swapGhost, at: 0)
                ghostSeam.actions = Chrome.ringActions
                swapGhost.addSublayer(ghostSeam)
            }
            let k = max(cam.scale, 0.01)
            // from one choice or window to the other the frame goes there, it does not jump
            let rests = swapGhost.bounds.size == to.size && swapGhost.position == CGPoint(x: to.midX, y: to.midY)
            if !calm, !rests, !swapGhost.isHidden, let from = swapGhost.presentation() {
                for (key, a, b) in [
                    ("position", NSValue(point: from.position), NSValue(point: CGPoint(x: to.midX, y: to.midY))),
                    ("bounds.size", NSValue(size: from.bounds.size), NSValue(size: to.size)),
                ] {
                    let m = CABasicAnimation(keyPath: key)
                    (m.fromValue, m.toValue, m.duration, m.timingFunction) = (a, b, Tokens.hoverOut, easeOut)
                    swapGhost.add(m, forKey: key)
                }
            }
            swapGhost.bounds.size = to.size
            swapGhost.position = CGPoint(x: to.midX, y: to.midY)
            swapGhost.cornerRadius = Chrome.radius * zoom
            swapGhost.borderWidth = Tokens.focusRing / k
            swapGhost.borderColor = Tokens.accent.cgColor
            swapGhost.backgroundColor = Tokens.accent.withAlphaComponent(0.12).cgColor
            // the line of the split it will be, or of the one that goes there
            ghostSeam.isHidden = d != .split && (pair == nil || alone)
            ghostSeam.backgroundColor = Tokens.accent.cgColor
            ghostSeam.frame = CGRect(
                x: to.width * (d == .split ? 0.5 : pair?.ratio.rawValue ?? 0.5) - Tokens.focusRing / k / 2, y: 0,
                width: Tokens.focusRing / k, height: to.height)
        }
        // over the window it is about: its frame says what it becomes. Under all others for a swap: an empty place
        swapGhost.zPosition = d == .split ? 1 : 0
        swapGhost.blend(hidden: d == .stack, Tokens.hoverIn)
    }

    /// a goes to b's place and b to a's. A stack goes with its cards, a split as a whole; one window over a split changes
    /// places with that half of it. from: the place a leaves, if it is under way.
    func exchange(
        _ a: Tile, _ b: Tile, from: CGRect? = nil, before: [CGWindowID: CGPoint]? = nil, was p0: [[CGWindowID]]? = nil
    ) {
        guard free(.arrange) else { return }  // Lock.swift
        if splitPair != nil { endSplitPair(animated: false) }  // its sizes are for the moment
        endFull()
        if fan != nil { gather() }
        if pile(a) == nil, let p = split(of: b) {
            return trade(a, b, p, from: from ?? cell(a, at: a.layer.position), before: before, was: p0)
        }
        let (a, b) = (pile(a)?.first ?? a, pile(b)?.first ?? b)
        guard a !== b else { return }
        let (was, piled, halved, z) = (before ?? centres(), p0 ?? piles, splits, zooms())
        let (from, to) = (from ?? cell(a, at: a.layer.position), cell(b, at: b.layer.position))
        let seats = [(a, to), (b, from)].map { t, c in
            let l = load(t, alone: false)
            let q = seat(l.size, in: c, zoom: l.zoom)
            return (
                t.id, (centre: split(of: t).map { leftSpot($0, mid: q.centre, zoom: q.zoom) } ?? q.centre, zoom: q.zoom)
            )
        }
        let waits = morph(Dictionary(uniqueKeysWithValues: seats))
        cells = cells.filter { tiles[$0.key] != nil }
        for (t, c) in [(a, to), (b, from)] { cells[t.id] = (c, room(t, at: t.layer.position)) }
        raise(a)
        layPiles(Tokens.arrange, after: waits)
        haptic(.land)
        undoPiles("Swap", piled, was, halved, z)
        dressStrips()
        pausedLooks()
        layoutMap()
        savePlaces()
        log("swap: window \(a.id) and window \(b.id)")
    }
    /// t takes the place of h in its split p, and h goes to the place t left, with the size it had before the split.
    private func trade(
        _ t: Tile, _ h: Tile, _ p: SplitPair, from cell: CGRect, before: [CGWindowID: CGPoint]?, was: [[CGWindowID]]?
    ) {
        guard let o = tiles[h.id == p.left ? p.right : p.left] else { return }
        let (r, zoom, p0, at) = (block(h), h.zoom, h.layer.position, before ?? centres())
        let l = load(h, alone: true)
        let q = seat(l.size, in: cell, zoom: l.zoom)
        let (a, b) = h.id == p.left ? (t, o) : (o, t)
        guard
            makeSplit(
                a, b, p.ratio, mid: CGPoint(x: r.midX, y: r.midY), zoom: zoom, before: at, was: was,
                out: (h, q.centre, q.zoom)) != nil
        else { return dropBack(t, at, was) }
        springMove(h, by: CGPoint(x: p0.x - q.centre.x, y: p0.y - q.centre.y), Tokens.pileStack)
        haptic(.land)
    }
    /// A drop that a lock or a page in full screen does not let happen: back to where it was.
    private func dropBack(_ t: Tile, _ before: [CGWindowID: CGPoint], _ was: [[CGWindowID]]?) {
        if let was { piles = was }
        if let home = before[t.id] { glideTiles([t.id: home], from: nil, spring: Tokens.snapRelease) }
        settlePiles()  // with the badge and the handle that a tear-off took away
    }
    /// t and u become a split, each on the side it is on: `x`, where t was.
    func splitDrop(_ t: Tile, _ u: Tile, x: CGFloat, before: [CGWindowID: CGPoint]? = nil, was: [[CGWindowID]]? = nil) {
        let at = u.layer.position
        let (a, b) = x > at.x ? (u, t) : (t, u)
        if makeSplit(a, b, mid: at, zoom: ownZoom(u), before: before, was: was) != nil {
            haptic(.land)
        } else if let before {
            dropBack(t, before, was)
        }
    }
    @objc func splitWithItem(_ i: NSMenuItem) {
        guard let t = tiles[CGWindowID(i.tag)], let o = (i.representedObject as? CGWindowID).flatMap({ tiles[$0] })
        else {
            return
        }
        let home = cam.near(tileView(t))
        splitDrop(t, o, x: t.layer.position.x)
        if home, let p = split(of: t) { openSplit(p, on: t) }  // you work in it: you go on in the split
    }
    @objc func swapWithItem(_ i: NSMenuItem) {
        if let t = tiles[CGWindowID(i.tag)], let o = (i.representedObject as? CGWindowID).flatMap({ tiles[$0] }) {
            let home = cam.near(tileView(t))
            exchange(t, o)
            // you work in it: the view goes along
            if home { split(of: t).map { openSplit($0, on: t) } ?? glide(to: tileView(t)) }
        }
    }
}
