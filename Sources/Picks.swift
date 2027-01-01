// Picks: several windows at once. Command-click or Shift-click selects, and a drag over empty canvas draws a box
// around several, as in Finder: alone it starts anew, with Shift it adds, with Command it turns each one over; a
// plain click, Escape or the keyboard in a window ends it. Arrange, Colour, Stack and Close act on what is selected
// (targets).
import AppKit

/// How far block b must move to lie clear of the others, 120 points apart: not at all when it is, else the shortest
/// way past all of them.
func clearBy(_ b: CGRect, _ others: [CGRect]) -> CGPoint {
    guard let u = others.reduce(nil as CGRect?, { $0?.union($1) ?? $1 }),
        others.contains(where: { $0.insetBy(dx: -60, dy: -60).intersects(b) })
    else { return .zero }
    return [
        CGPoint(x: u.maxX + 120 - b.minX, y: 0), CGPoint(x: u.minX - 120 - b.maxX, y: 0),
        CGPoint(x: 0, y: u.minY - 120 - b.maxY), CGPoint(x: 0, y: u.maxY + 120 - b.minY),
    ].min { hypot($0.x, $0.y) < hypot($1.x, $1.y) }!
}

extension CanvasView {
    /// The selected windows, in jump-key order.
    var picks: [Tile] { ordered.filter { chosen.contains($0.id) } }
    /// What an action on t means: every selected window when t is one of several, else t alone.
    func targets(_ t: Tile) -> [Tile] { chosen.count > 1 && chosen.contains(t.id) ? picks : [t] }

    func choose(_ ids: Set<CGWindowID>) {
        let now = ids.filter { tiles[$0].map { $0.window != nil && !$0.closing } ?? false }
        guard now != chosen else { return }
        chosen = now
        for t in tiles.values where now.contains(t.id) != (t.mark != nil) {
            guard let m = t.mark else {
                t.mark = PickMark(t.layer)
                paintEdge(t)
                continue
            }
            t.mark = nil
            m.leave()
            paintEdge(t)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutRing()
        CATransaction.commit()
        layoutPickBar()
        log("select: \(now.count) windows \(now.sorted())")
    }
    /// Command-click or Shift-click: in or out. A pile at rest is one thing on the canvas: all its cards.
    func togglePick(_ t: Tile) {
        guard fan == nil else { return }  // a card picked here would lie unseen in its pile once the fan gathers
        let ids = Set((pile(t) ?? [t]).map(\.id))
        choose(chosen.contains(t.id) ? chosen.subtracting(ids) : chosen.union(ids))
    }
    /// Command-A, from the Edit menu (a text field or a window in use takes it first).
    override func selectAll(_ sender: Any?) { if modal == nil, fan == nil { choose(Set(ordered.map(\.id))) } }
    @objc func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if i.action == #selector(paste(_:)) { return canPasteLinksNow() }
        return i.action != #selector(selectAll(_:)) || modal == nil && fan == nil
    }

    func closeAll(_ ts: [Tile]) {
        choose(chosen.subtracting(ts.map(\.id)))
        ts.forEach(closeWindow)
    }
    /// The selection is one whole stack: Unstack stands where Stack does. Before, with all windows in one stack
    /// and selected, there was no Unstack option and Stack did nothing.
    var pickedStack: Tile? { picks.first.flatMap(pile).flatMap { c in Set(c.map(\.id)) == chosen ? c[0] : nil } }
    /// The selected windows become one stack where the last of them lies.
    @objc func stackPicks() {
        let p = picks
        guard p.count > 1, pickedStack == nil else { return }
        choose([])
        stack(Array(p.dropLast()), onto: p.last!)
    }
    func layoutItems() -> NSMenu {
        let m = NSMenu(title: Copy.Canvas.arrange)
        for k in Layout.allCases {
            let i = Copy.menuItem("layout.\(k.rawValue)", #selector(layoutItem(_:)))
            i.target = self
            i.tag = k.index
            m.addItem(i)
        }
        return m
    }

    // MARK: the box of a drag over empty canvas: what it touches is selected.
    func boxBegin(_ p: CGPoint, adds: Bool, flips: Bool) {
        let l = CALayer()
        l.borderWidth = 1.25
        l.borderColor = Tokens.accent.withAlphaComponent(0.9).cgColor
        l.backgroundColor = Tokens.accent.withAlphaComponent(0.10).cgColor
        l.cornerRadius = 6
        l.cornerCurve = .continuous
        l.actions = Chrome.still("position", "bounds")
        layer!.addSublayer(l)
        box = (l, cam.toWorld(p), adds ? chosen : [], flips)
    }
    func boxTo(_ p: CGPoint) {
        guard let b = box else { return }
        let o = cam.toView(CGRect(origin: b.from, size: .zero)).origin
        // its first corner stays on the canvas when you scroll with the button down
        let r = CGRect(x: min(p.x, o.x), y: min(p.y, o.y), width: abs(p.x - o.x), height: abs(p.y - o.y))
        b.layer.frame = r
        let hit = Set(
            tiles.values.filter { !isHiddenCard($0) && cam.toView($0.layer.frame).intersects(r) }.flatMap {
                pile($0) ?? [$0]
            }.map(\.id))
        let next = b.flips ? b.was.symmetricDifference(hit) : b.was.union(hit)
        if next.count != chosen.count {
            let now = CACurrentMediaTime()
            if now - pickHapticAt >= 0.04 {
                pickHapticAt = now
                haptic(.pass)
            }
        }
        choose(next)
    }
    func boxEnd() {
        guard let b = box else { return }
        box = nil
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.hoverOut)
        CATransaction.setCompletionBlock { b.layer.removeFromSuperlayer() }
        b.layer.opacity = 0
        CATransaction.commit()
    }

    /// The bar of the selection, bottom centre between the toolbar and the map: how many, what can be done with
    /// them, and the way out. Symbols alone where the words have no room.
    func layoutPickBar() {
        defer { layoutClock() }  // it gives way to this bar
        guard !chosen.isEmpty, !immersed, splitPair == nil, !zenMode else {
            if let b = pickBar {
                pickBar = nil
                pickBarState = nil
                sink(b, Tokens.panelClose)
            }
            return
        }
        let old = pickBar
        let n = chosen.count
        let left: CGFloat = Settings.shared.string(.toolbarPlace) == "Left" ? (toolbar?.frame.maxX ?? 0) : Shelf.edge
        // The map sits top-right now; reserve bottom-right PlayBar and any right-side Dock.
        let right = bounds.maxX - Shelf.edge - rightDockClearance() - (playBar == nil ? 0 : PlayBar.least + Shelf.gap)
        let room = right - left - 32
        let isMulti = n > 1
        let isPair = n == 2
        let isUnstack = pickedStack != nil
        let isSplit = pickedStack.map { split(of: $0) != nil } == true
        let sig =
            "\(isMulti)-\(isPair)-\(isUnstack)-\(isSplit)-\(Int((room / 40).rounded()))-\(Settings.shared.theme.name)-\(solidMaterials)"
        // Zero-churn fast path: when marquee-selecting across many tiles, update the count in-place instead of
        // tearing down and recreating the NSGlassEffectView on every tile entered.
        if let bar = old, let state = pickBarState, state.sig == sig {
            let text = Copy.Strip.selected(n)
            if state.label.stringValue != text {
                let oldW = state.label.frame.width
                state.label.stringValue = text
                let newW = state.label.fittingSize.width.rounded(.up)
                if abs(newW - oldW) <= 1 {
                    bar.setAccessibilityLabel(text)
                    state.close.setAccessibilityLabel(Copy.Strip.close(n))
                    return
                }
            } else {
                return
            }
        }
        typealias Act = (icon: String, title: String, act: (Press) -> Void)
        let up = { [weak self] (m: NSMenu, b: Press) in  // it grows up from its button, as the toolbar's menus do
            guard let s = self else { return }
            let o = b.convert(NSPoint.zero, to: s)
            log("menu: from the bar, \(m.items.count) lines")
            m.withIcons.popUp(positioning: m.items.last, at: CGPoint(x: o.x, y: CanvasView.aboveBar + 22), in: s)
        }
        let many: [Act] =
            (n == 2
                ? [
                    (
                        "splitFocus", isSplit ? Copy.Strip.openSplit : Copy.Strip.split,
                        { [weak self] _ in self?.focusSplitPair() }
                    )
                ] : [])
            + [
                ("arrange", Copy.Canvas.arrange, { [weak self] b in if let s = self { up(s.layoutItems(), b) } }),
                pickedStack.map { t in ("unstack", apart(t), { [weak self] _ in self?.unstack(t) }) } ?? (
                    "stack", Copy.Strip.stack, { [weak self] _ in self?.stackPicks() }
                ),
            ]
        let all: [Act] = [
            (
                "colour", Copy.Strip.colour,
                { [weak self] b in
                    if let s = self {
                        let m = NSMenu()
                        s.colourItems(for: s.picks.first).forEach(m.addItem)
                        up(m, b)
                    }
                }
            ),
            ("share", Copy.Tip.share, { [weak self] b in if let s = self { s.share(s.picks, from: b) } }),
            ("closeWindow", Copy.Tip.closeSelected, { [weak self] _ in if let s = self { s.requestClose(s.picks) } }),
        ]
        let acts = (n > 1 ? many : []) + all
        let label = textLabel(Copy.Strip.selected(n), Tokens.pill, ink.withAlphaComponent(Tokens.inkPrimary))
        let lw = label.fittingSize.width.rounded(.up)
        func make(_ icon: NSImage?, _ name: String, words: Bool, _ act: @escaping (Press) -> Void) -> Press {
            let b = Press(title: words ? name : "") {}
            b.act = { [weak b] in if let b { act(b) } }
            // Every symbol in a box of one size, in its middle: the words then stand on one line, at
            // one distance from their symbols.
            b.image = icon?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium)).map { s in
                let i = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { r in
                    s.draw(
                        in: NSRect(
                            x: (r.width - s.size.width) / 2, y: (r.height - s.size.height) / 2, width: s.size.width,
                            height: s.size.height))
                    return true
                }
                i.isTemplate = true
                return i
            }
            b.imagePosition = words ? .imageLeading : .imageOnly
            b.imageHugsTitle = true
            b.isBordered = false
            b.font = Tokens.font(Tokens.pill)
            b.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
            b.hoverInk = ink
            b.press = true
            b.wantsLayer = true
            b.setAccessibilityLabel(name)
            if !words { b.toolTip = name }
            b.frame.size = NSSize(width: words ? b.fittingSize.width.rounded(.up) + 20 : 28, height: 28)
            return b
        }
        func row(words: Bool) -> (buttons: [Press], width: CGFloat) {
            let b = acts.map { make(Copy.icon($0.icon), $0.title, words: words, $0.act) }
            b.last?.setAccessibilityLabel(Copy.Strip.close(n))
            return (b, b.reduce(16 + lw + 10 + 9 + 9 + 28 + 4) { $0 + $1.frame.width + 2 })
        }
        var r = row(words: true)
        if r.width > room { r = row(words: false) }
        let (panel, content) = glass(NSSize(width: r.width, height: 36), radius: Tokens.Radius.toolbar)
        label.frame = NSRect(x: 16, y: 10, width: lw, height: 16)
        content.addSubview(label)
        func divider(_ x: CGFloat) {
            let d = NSBox(frame: NSRect(x: x, y: 10, width: 1, height: 16))
            d.boxType = .separator
            content.addSubview(d)
        }
        var x = 16 + lw + 10
        divider(x)
        x += 5
        for b in r.buttons {
            b.setFrameOrigin(NSPoint(x: x, y: 4))
            content.addSubview(b)
            x += b.frame.width + 2
        }
        x += 2
        divider(x)
        x += 5
        let done = make(
            NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: Copy.Tip.deselect),
            Copy.Tip.deselect, words: false
        ) { [weak self] _ in self?.choose([]) }
        done.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        done.setFrameOrigin(NSPoint(x: x, y: 4))
        content.addSubview(done)
        let px = max(min(((bounds.width - r.width) / 2).rounded(), right - 8 - r.width), left + 8)
        let py: CGFloat = 16
        panel.setFrameOrigin(NSPoint(x: px, y: py))
        panel.autoresizingMask = [.minXMargin, .maxXMargin]
        panel.setAccessibilityElement(true)
        panel.setAccessibilityRole(.group)
        panel.setAccessibilityLabel(Copy.Strip.selected(n))
        pickBar = panel
        pickBarState = r.buttons.last.map { (sig, label, $0) }
        if let old {
            addSubview(panel, positioned: .below, relativeTo: old)
            sink(old, Tokens.hoverOut, to: 0)
        } else {
            addSubview(panel)
            rise(panel)
        }  // a new count: the old words dissolve over the new ones
    }
}

/// The look of a selected window: the accent line at its edge and a check at its corner, in the tile's own layer,
/// so they move, scale and close with it.
final class PickMark: CALayer {
    let check = CALayer()
    init(_ host: CALayer) {
        super.init()
        actions = Chrome.still("bounds", "position", "borderWidth", "cornerRadius")
        zPosition = 1
        cornerCurve = .continuous
        check.actions = actions
        check.contentsGravity = .resizeAspect
        check.shadowOpacity = 0.35
        check.shadowRadius = 3
        check.shadowOffset = CGSize(width: 0, height: -1)
        addSublayer(check)
        frame = host.bounds
        cornerRadius = host.cornerRadius
        host.addSublayer(self)
        let f = CABasicAnimation(keyPath: "opacity")
        f.fromValue = 0
        f.toValue = 1
        f.duration = Tokens.focusRingFade
        f.timingFunction = easeOut
        add(f, forKey: "in")
        if !calm {
            let s = Tokens.spring("transform.scale", Tokens.badgePop)
            s.fromValue = 0.7
            s.toValue = 1
            check.add(s, forKey: "pop")
        }
    }
    required init?(coder: NSCoder) { nil }
    override init(layer: Any) { super.init(layer: layer) }
    /// The window's own colour, or the accent: one line around a window, as the focus ring (paintEdge).
    func paint(_ c: NSColor, tick: NSColor) {
        guard borderColor != c.cgColor else { return }
        borderColor = c.cgColor
        backgroundColor = c.withAlphaComponent(0.08).cgColor
        check.contents = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(
                .init(pointSize: 44, weight: .semibold).applying(.init(paletteColors: [tick, c])))?.layerContents(
                forContentsScale: 2)
    }
    /// The same weight on your screen at every zoom. s: screen points per point of the tile; w: ignored in favour
    /// of crisp 1.5–2.0 pt outline scaling so tiny tiles never vanish under a thick ring.
    func fit(_ s: CGFloat, _ w: CGFloat) {
        let effS = max(s, 0.01)
        let screenMin = min(bounds.width, bounds.height) * effS
        let ringPt: CGFloat = screenMin < 72 ? 1.5 : 2.0
        borderWidth = ringPt / effS
        cornerRadius = superlayer?.cornerRadius ?? cornerRadius
        check.isHidden = screenMin < 72
        let d = 20 / effS
        check.frame = CGRect(x: bounds.width - d * 1.4, y: d * 0.4, width: d, height: d)
        check.shadowRadius = 3 / effS
    }
    func leave() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.hoverOut)
        CATransaction.setAnimationTimingFunction(easeOut)
        CATransaction.setCompletionBlock { self.removeFromSuperlayer() }
        opacity = 0
        CATransaction.commit()
    }
}
