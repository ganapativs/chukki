// What a window held over another one offers: Stack, Split and Swap, by where your hand is. What is lit is what happens
// when you let go. Swap: the two change places, each at the size of the place it goes to. Also Stack With, Split With and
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
    /// The choice for a hand `x` points from the middle, with parts `w` wide. 6 points of rest at each border, so a hand
    /// that stands there does not flicker between two. now: the one that is lit.
    static func at(_ x: CGFloat, part w: CGFloat, now: Drop?) -> Drop {
        let edge = { (border: CGFloat, right: Drop) -> Bool in
            x > border + (now.map { $0.rawValue >= right.rawValue ? -6 : 6 } ?? 0)
        }
        return edge(w / 2, .swap) ? .swap : edge(-w / 2, .split) ? .split : .stack
    }
}

/// The choices on the window you hold another one over. One solid capsule, a plate that slides under the choice.
final class DropBar: CALayer {
    static let part = CGSize(width: 84, height: 34)
    private let plate = CALayer(), marks = Drop.allCases.map { _ in CALayer() },
        texts = Drop.allCases.map { _ in CATextLayer() }
    private(set) var choice = Drop.stack

    override init() {
        super.init()
        let p = Self.part
        let still = Chrome.still("position", "bounds", "contents", "hidden", "opacity", "backgroundColor")
        actions = still
        bounds = CGRect(x: 0, y: 0, width: p.width * CGFloat(Drop.allCases.count) + 6, height: p.height + 6)
        cornerRadius = bounds.height / 2
        cornerCurve = .continuous
        borderWidth = 1
        plate.actions = still
        plate.frame = CGRect(origin: CGPoint(x: 3, y: 3), size: p)
        plate.cornerRadius = p.height / 2
        plate.cornerCurve = .continuous
        addSublayer(plate)
        for (i, s) in Drop.allCases.map(\.title).enumerated() {
            let w = (s as NSString).size(withAttributes: [.font: Tokens.font(Tokens.keyCap)]).width.rounded(.up) + 2
            let x = 3 + p.width * CGFloat(i) + ((p.width - 20 - w) / 2).rounded()
            marks[i].actions = still
            marks[i].contentsGravity = .resizeAspect
            marks[i].frame = CGRect(x: x, y: 13, width: 14, height: 14)
            texts[i].actions = still
            texts[i].string = s
            texts[i].font = Tokens.font(Tokens.keyCap)
            texts[i].fontSize = Tokens.keyCap.size
            texts[i].frame = CGRect(x: x + 20, y: 10.5, width: w, height: 16)
            addSublayer(marks[i])
            addSublayer(texts[i])
        }
        isHidden = true
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { nil }

    func paint(in v: NSView, scale: CGFloat) {
        let th = Settings.shared.theme
        backgroundColor = Tokens.solid(light: th.light).cgColor
        borderColor = th.ink.withAlphaComponent(highContrast ? 0.5 : 0.18).cgColor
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
        let to = 3 + Self.part.width * (CGFloat(d.rawValue) + 0.5)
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
    /// The place `t` has, with its middle at `at`. After a swap that is the whole place it was given, also where the
    /// window does not fill it: so a second swap puts both back as they were.
    func cell(_ t: Tile, at: CGPoint) -> CGRect {
        let s = t.layer.bounds.size
        let now = CGRect(x: at.x - s.width / 2, y: at.y - s.height / 2, width: s.width, height: s.height)
        guard let c = cells[t.id], abs(c.at.minX - now.minX) < 1, abs(c.at.minY - now.minY) < 1,
            abs(c.at.width - now.width) < 1, abs(c.at.height - now.height) < 1
        else { return now }
        return c.cell
    }

    /// At each step of a drag: what the window under it offers. hand: your pointer in the view.
    func offer(_ hand: CGPoint?) {
        // a card torn out of a stack has no place of its own to give
        guard let g = drag, let t = target, !g.tear else {
            dropBar.blend(hidden: true, Tokens.hoverIn)
            return swapGhost.blend(hidden: true, Tokens.hoverIn)
        }
        let s = t.layer.bounds.size
        let p = t.layer.position
        let seen = cam.toView(CGRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height))
            .intersection(bounds)
        guard !seen.isNull else { return }
        let scale = max(window?.backingScaleFactor ?? 2, 1)
        let fresh = dropBar.isHidden
        // under the bar's own parts; on a small window its thirds
        let was = dropBar.choice
        let d = Drop.at(
            hand.map { $0.x - seen.midX } ?? -.infinity, part: min(DropBar.part.width, seen.width / 3),
            now: fresh ? nil : dropBar.choice)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if dropBar.superlayer == nil { layer!.insertSublayer(dropBar, above: lens) }
        let half = CGSize(width: dropBar.bounds.width / 2 + 8, height: dropBar.bounds.height / 2 + 8)
        dropBar.position = CGPoint(
            x: min(max(seen.midX, half.width), bounds.width - half.width).rounded(),
            y: min(max(seen.midY, half.height), bounds.height - half.height).rounded())
        if fresh || d != dropBar.choice {
            dropBar.choose(d, in: self, scale: scale, slides: !fresh && !calm)
            if !fresh { haptic(.pass) }
        }
        dropBar.blend(hidden: false, Tokens.hoverIn)
        if d != .stack {
            // where the other window goes, or what the two will take together
            let to: CGRect
            if d == .swap {
                let q = seat(t.size, in: cell(g.tile, at: g.home), zoom: t.zoom)
                let size = CGSize(width: t.size.width * q.zoom, height: t.size.height * q.zoom)
                to = CGRect(
                    x: q.centre.x - size.width / 2, y: q.centre.y - size.height / 2, width: size.width,
                    height: size.height)
            } else {
                if let cached = drag?.splitRoomCache, cached.dragID == g.tile.id, cached.targetID == t.id {
                    to = cached.rect
                } else {
                    let computed = splitRoom(g.tile, t, mid: t.layer.position, zoom: ownZoom(t))
                    drag?.splitRoomCache = (g.tile.id, t.id, computed)
                    to = computed
                }
            }
            if swapGhost.superlayer == nil {
                swapGhost.actions = Chrome.ringActions
                swapGhost.cornerCurve = .continuous
                world.insertSublayer(swapGhost, at: 0)
                ghostSeam.actions = Chrome.ringActions
                swapGhost.addSublayer(ghostSeam)
            }
            let k = max(cam.scale, 0.01)
            // from one choice to the other the frame goes there, it does not jump
            if !calm, was != d, !swapGhost.isHidden, let from = swapGhost.presentation() {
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
            swapGhost.cornerRadius = Chrome.radius * to.height / max(d == .swap ? t.size.height : bounds.height, 1)
            swapGhost.borderWidth = Tokens.focusRing / k
            swapGhost.borderColor = Tokens.accent.cgColor
            swapGhost.backgroundColor = Tokens.accent.withAlphaComponent(0.12).cgColor
            ghostSeam.isHidden = d != .split
            ghostSeam.backgroundColor = Tokens.accent.cgColor
            ghostSeam.frame = CGRect(
                x: swapGhost.bounds.midX - Tokens.focusRing / k / 2, y: 0, width: Tokens.focusRing / k,
                height: swapGhost.bounds.height)
        }
        // over the window it is about: its frame says what it becomes. Under all others for a swap: an empty place
        swapGhost.zPosition = d == .split ? 1 : 0
        swapGhost.blend(hidden: d == .stack, Tokens.hoverIn)
    }

    /// a goes to b's place and b to a's. A stack goes with its cards. home: a's place before the drag.
    func exchange(_ a: Tile, _ b: Tile, home: CGPoint? = nil, before: [CGWindowID: CGPoint]? = nil) {
        guard free(.arrange) else { return }  // Lock.swift
        if splitPair != nil { endSplitPair(animated: false) }  // its sizes are for the moment
        endFull()
        if fan != nil { gather() }
        let (a, b) = (pile(a)?.first ?? a, pile(b)?.first ?? b)
        guard a !== b, split(of: a) == nil, split(of: b) == nil else { return }
        let was = before ?? centres()
        let z = zooms()
        let (from, to) = (cell(a, at: home ?? a.layer.position), cell(b, at: b.layer.position))
        let waits = morph([a.id: seat(a.size, in: to, zoom: a.zoom), b.id: seat(b.size, in: from, zoom: b.zoom)])
        cells = cells.filter { tiles[$0.key] != nil }
        for (t, c) in [(a, to), (b, from)] {
            let s = t.layer.bounds.size
            let p = t.layer.position
            cells[t.id] = (c, CGRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height))
        }
        raise(a)
        layPiles(Tokens.arrange, after: waits)
        haptic(.land)
        registerUndo("Swap", was, zooms: z)
        layoutMap()
        savePlaces()
        log("swap: window \(a.id) and window \(b.id)")
    }
    /// t and u become a split, each on the side it is on: `x`, where t was.
    func splitDrop(_ t: Tile, _ u: Tile, x: CGFloat, before: [CGWindowID: CGPoint]? = nil, was: [[CGWindowID]]? = nil) {
        let at = u.layer.position
        let (a, b) = x > at.x ? (u, t) : (t, u)
        if makeSplit(a, b, mid: at, zoom: ownZoom(u), before: before, was: was) != nil {
            haptic(.land)
        } else if let home = before?[t.id] {  // a lock, or a page in full screen: back to where it was
            if let was { piles = was }
            glideTiles([t.id: home], from: nil, spring: Tokens.snapRelease)
            layPiles()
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
            if home { glide(to: tileView(t)) }  // you work in it: the view goes along
        }
    }
}
