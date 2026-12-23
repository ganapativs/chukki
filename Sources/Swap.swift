// Two windows change places, each at the size of the place it goes to. Hold a window over another and that one offers
// both: Stack on its left half, Swap on its right. What is lit is what happens when you let go. Also Swap With, in the
// strip's menu and in Arrange, for the keyboard and VoiceOver.
import AppKit

/// Where a window of `size` stands in a cell: whole, in the middle, its title in line with the cell's top. Never past
/// its real size (or the scale you gave it), where its text would blur.
func seat(_ size: CGSize, in cell: CGRect, zoom: CGFloat) -> (centre: CGPoint, zoom: CGFloat) {
    let k = min(cell.width / max(size.width, 1), cell.height / max(size.height, 1), max(zoom, 1))
    return (CGPoint(x: cell.midX, y: cell.maxY - size.height * k / 2), k)
}

/// The two choices on the window you hold another one over. One solid capsule, a plate that slides under the choice.
final class DropBar: CALayer {
    static let part = CGSize(width: 92, height: 34)
    private let plate = CALayer(), marks = [CALayer(), CALayer()], texts = [CATextLayer(), CATextLayer()]
    private(set) var swaps = false

    override init() {
        super.init()
        let p = Self.part
        let still = Chrome.still("position", "bounds", "contents", "hidden", "opacity", "backgroundColor")
        actions = still
        bounds = CGRect(x: 0, y: 0, width: p.width * 2 + 6, height: p.height + 6)
        cornerRadius = bounds.height / 2
        cornerCurve = .continuous
        borderWidth = 1
        plate.actions = still
        plate.frame = CGRect(origin: CGPoint(x: 3, y: 3), size: p)
        plate.cornerRadius = p.height / 2
        plate.cornerCurve = .continuous
        addSublayer(plate)
        for (i, s) in [Copy.Strip.stack, Copy.Strip.swap].enumerated() {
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
        for (i, symbol) in ["square.stack", "arrow.left.arrow.right"].enumerated() {
            let lit = (i == 1) == swaps
            let c = lit ? Tokens.onAccent(v) : th.ink.withAlphaComponent(Tokens.inkPrimary).cgColor
            marks[i].contents = Chrome.mark(NSColor(cgColor: c) ?? th.ink, symbol, "")
            texts[i].foregroundColor = c
            texts[i].contentsScale = scale
        }
    }
    func choose(_ on: Bool, in v: NSView, scale: CGFloat, slides: Bool) {
        swaps = on
        let to = 3 + Self.part.width / 2 + (on ? Self.part.width : 0)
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
        // a few points of rest at the middle, so a hand that stands there does not flicker between the two
        let on = hand.map { $0.x > seen.midX + (fresh ? 0 : dropBar.swaps ? -6 : 6) } ?? false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if dropBar.superlayer == nil { layer!.insertSublayer(dropBar, above: lens) }
        let half = CGSize(width: dropBar.bounds.width / 2 + 8, height: dropBar.bounds.height / 2 + 8)
        dropBar.position = CGPoint(
            x: min(max(seen.midX, half.width), bounds.width - half.width).rounded(),
            y: min(max(seen.midY, half.height), bounds.height - half.height).rounded())
        if fresh || on != dropBar.swaps {
            dropBar.choose(on, in: self, scale: scale, slides: !fresh && !calm)
            if !fresh { haptic(.pass) }
        }
        dropBar.blend(hidden: false, Tokens.hoverIn)
        if on {
            let to = seat(t.size, in: cell(g.tile, at: g.home), zoom: t.zoom)
            if swapGhost.superlayer == nil {
                swapGhost.actions = Chrome.ringActions
                swapGhost.cornerCurve = .continuous
                world.insertSublayer(swapGhost, at: 0)
            }
            let k = max(cam.scale, 0.01)
            swapGhost.bounds.size = CGSize(width: t.size.width * to.zoom, height: t.size.height * to.zoom)
            swapGhost.position = to.centre
            swapGhost.cornerRadius = Chrome.radius * to.zoom
            swapGhost.borderWidth = Tokens.focusRing / k
            swapGhost.borderColor = Tokens.accent.cgColor
            swapGhost.backgroundColor = Tokens.accent.withAlphaComponent(0.12).cgColor
        }
        swapGhost.blend(hidden: !on, Tokens.hoverIn)
    }

    /// a goes to b's place and b to a's. A stack goes with its cards. home: a's place before the drag.
    func exchange(_ a: Tile, _ b: Tile, home: CGPoint? = nil, before: [CGWindowID: CGPoint]? = nil) {
        guard free(.arrange) else { return }  // Lock.swift
        if splitPair != nil { endSplitPair(animated: false) }  // its sizes are for the moment
        endFull()
        if fan != nil { gather() }
        let (a, b) = (pile(a)?.first ?? a, pile(b)?.first ?? b)
        guard a !== b else { return }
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
    @objc func swapWithItem(_ i: NSMenuItem) {
        if let t = tiles[CGWindowID(i.tag)], let o = (i.representedObject as? CGWindowID).flatMap({ tiles[$0] }) {
            let home = cam.near(tileView(t))
            exchange(t, o)
            if home { glide(to: tileView(t)) }  // you work in it: the view goes along
        }
    }
}
