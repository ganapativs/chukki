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
        if !now.isEmpty, selectedZoneID != nil {
            selectedZoneID = nil
        }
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
        // a box drag builds no bar (its glass held a frame): boxEnd does. A bar that is there keeps up.
        if box == nil || pickBar != nil { layoutPickBar() }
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
        if i.action == #selector(stackPicks) { return chosen.count > 1 && pickedStack == nil }
        if i.action == #selector(goVideo) { return videoTile != nil }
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        b.layer.frame = r
        CATransaction.commit()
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
        if !chosen.isEmpty, pickBar == nil { layoutPickBar() }
    }

    /// The selection bar at bottom center between the toolbar and the map. Reuses one persistent glass capsule
    /// and pooled `Press` buttons so marquee selection never rebuilds `NSGlassEffectView` or flashes double-glass seams.
    func layoutPickBar() {
        defer {
            layoutClock()
            layoutWorkingScopeChip()  // the toast and the playing bar too: they give way to this bar
        }
        let pool = workingScopeHost(for: self).pickPool
        guard !chosen.isEmpty, !isFocusedOrSingleTileView()
        else {
            if let b = pickBar {
                pickBar = nil
                pickBarState = nil
                pool.panel = nil
                pool.content = nil
                pool.label = nil
                pool.leftDivider = nil
                pool.rightDivider = nil
                pool.buttons.removeAll(keepingCapacity: true)
                pool.doneButton = nil
                pool.lastSig = ""
                sink(b, Tokens.panelClose)
            }
            return
        }
        let n = chosen.count
        let left: CGFloat = Settings.shared.string(.toolbarPlace) == "Left" ? (toolbar?.frame.maxX ?? 0) : Shelf.edge
        // The map sits top-right now; reserve bottom-right PlayBar and any right-side Dock.
        let right = bounds.maxX - Shelf.edge - rightDockClearance() - (playBar == nil ? 0 : PlayBar.least + Shelf.gap)
        let room = right - left - 32
        let isMulti = n > 1
        let isPair = n == 2
        let isUnstack = pickedStack != nil
        let isSplit = pickedStack.map { split(of: $0) != nil } == true
        let themeKey = "\(Settings.shared.theme.name)-\(solidMaterials)-\(highContrast)"
        let sig = "\(isMulti)-\(isPair)-\(isUnstack)-\(isSplit)-\(Int((room / 40).rounded()))-\(themeKey)"
        // Zero-churn fast path: when marquee-selecting across many tiles, update the count in-place.
        if let bar = pickBar, let state = pickBarState, state.sig == sig, pool.panel === bar {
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
        typealias Act = (icon: String, sysIcon: String?, title: String, act: (Press) -> Void)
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
                        "splitFocus", nil, isSplit ? Copy.Strip.openSplit : Copy.Strip.split,
                        { [weak self] _ in self?.focusSplitPair() }
                    )
                ] : [])
            + [
                ("arrange", nil, Copy.Canvas.arrange, { [weak self] b in if let s = self { up(s.layoutItems(), b) } }),
                pickedStack.map { t in ("unstack", nil, apart(t), { [weak self] _ in self?.unstack(t) }) } ?? (
                    "stack", nil, Copy.Strip.stack, { [weak self] _ in self?.stackPicks() }
                ),
                (
                    "newZone", "rectangle.dashed", "New Zone",
                    { [weak self] _ in
                        guard let self, !self.picks.isEmpty else { return }
                        let idx = self.canvasZones.count + 1
                        let z = self.createZone(
                            named: "Zone \(idx)",
                            colorIndex: self.canvasZones.count % CanvasZone.paletteNames.count,
                            around: self.picks)
                        self.choose([])
                        self.selectedZoneID = z.id
                    }
                ),
            ]
        let all: [Act] = [
            (
                "colour", nil, Copy.Strip.colour,
                { [weak self] b in
                    if let s = self {
                        let m = NSMenu()
                        s.colourItems(for: s.picks.first).forEach(m.addItem)
                        up(m, b)
                    }
                }
            ),
            ("share", nil, Copy.Tip.share, { [weak self] b in if let s = self { s.share(s.picks, from: b) } }),
            (
                "closeWindow", nil, Copy.Tip.closeSelected,
                { [weak self] _ in if let s = self { s.requestClose(s.picks) } }
            ),
        ]
        let acts = (n > 1 ? many : []) + all

        func cachedSymbolImage(key: String, raw: NSImage?) -> NSImage? {
            if let hit = pool.iconCache[key] { return hit }
            guard
                let img = raw?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium)).map({ s in
                    let i = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { r in
                        s.draw(
                            in: NSRect(
                                x: (r.width - s.size.width) / 2, y: (r.height - s.size.height) / 2, width: s.size.width,
                                height: s.size.height))
                        return true
                    }
                    i.isTemplate = true
                    return i
                })
            else { return nil }
            pool.iconCache[key] = img
            return img
        }

        // Reuse single persistent glass capsule unless theme/material changed or none is mounted.
        let needFreshPanel = pool.panel == nil || pool.panel !== pickBar || pool.themeKey != themeKey
        let panel: NSView
        let content: NSView
        let label: NSTextField
        let leftDiv: NSBox
        let rightDiv: NSBox
        let done: Press
        if needFreshPanel {
            let old = pickBar
            let g = glass(NSSize(width: 240, height: 36), radius: Tokens.Radius.toolbar)
            panel = g.panel
            content = g.content
            label = textLabel(Copy.Strip.selected(n), Tokens.pill, ink.withAlphaComponent(Tokens.inkPrimary))
            content.addSubview(label)
            leftDiv = NSBox(frame: NSRect(x: 0, y: 10, width: 1, height: 16))
            leftDiv.boxType = .separator
            content.addSubview(leftDiv)
            rightDiv = NSBox(frame: NSRect(x: 0, y: 10, width: 1, height: 16))
            rightDiv.boxType = .separator
            content.addSubview(rightDiv)
            pool.buttons.removeAll(keepingCapacity: true)
            for _ in 0..<8 {
                let b = Press(title: "") {}
                b.isBordered = false
                b.imageHugsTitle = true
                b.font = Tokens.font(Tokens.pill)
                b.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
                b.hoverInk = ink
                b.press = true
                b.wantsLayer = true
                b.isHidden = true
                content.addSubview(b)
                pool.buttons.append(b)
            }
            done = Press(title: "") { [weak self] in self?.choose([]) }
            done.image = cachedSymbolImage(
                key: "deselect",
                raw: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: Copy.Tip.deselect))
            done.imagePosition = .imageOnly
            done.isBordered = false
            done.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
            done.hoverInk = ink
            done.press = true
            done.wantsLayer = true
            done.toolTip = Copy.Tip.deselect
            done.setAccessibilityLabel(Copy.Tip.deselect)
            done.frame.size = NSSize(width: 28, height: 28)
            content.addSubview(done)

            pool.panel = panel
            pool.content = content
            pool.label = label
            pool.leftDivider = leftDiv
            pool.rightDivider = rightDiv
            pool.doneButton = done
            pool.themeKey = themeKey
            if let old { sink(old, Tokens.hoverOut, to: 0) }
        } else {
            panel = pool.panel!
            content = pool.content!
            label = pool.label!
            leftDiv = pool.leftDivider!
            rightDiv = pool.rightDivider!
            done = pool.doneButton!
        }

        label.stringValue = Copy.Strip.selected(n)
        let lw = label.fittingSize.width.rounded(.up)

        func configureButtons(words: Bool) -> CGFloat {
            while pool.buttons.count < acts.count {
                let b = Press(title: "") {}
                b.isBordered = false
                b.imageHugsTitle = true
                b.font = Tokens.font(Tokens.pill)
                b.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
                b.hoverInk = ink
                b.press = true
                b.wantsLayer = true
                content.addSubview(b)
                pool.buttons.append(b)
            }
            var total = 16 + lw + 10 + 9 + 9 + 28 + 4
            for (idx, b) in pool.buttons.enumerated() {
                guard idx < acts.count else {
                    b.isHidden = true
                    b.act = {}
                    continue
                }
                let a = acts[idx]
                b.isHidden = false
                b.title = words ? a.title : ""
                b.imagePosition = words ? .imageLeading : .imageOnly
                b.image = cachedSymbolImage(
                    key: a.icon,
                    raw: a.sysIcon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: a.title) }
                        ?? Copy.icon(a.icon))
                b.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
                b.hoverInk = ink
                b.toolTip = words ? nil : a.title
                b.setAccessibilityLabel(idx == acts.count - 1 ? Copy.Strip.close(n) : a.title)
                b.act = { [weak b] in if let b { a.act(b) } }
                let bw: CGFloat = words ? b.fittingSize.width.rounded(.up) + 20 : 28
                b.frame.size = NSSize(width: bw, height: 28)
                total += bw + 2
            }
            return total
        }

        var width = configureButtons(words: true)
        if width > room { width = configureButtons(words: false) }

        label.frame = NSRect(x: 16, y: 10, width: lw, height: 16)
        var x = 16 + lw + 10
        leftDiv.frame = NSRect(x: x, y: 10, width: 1, height: 16)
        x += 5
        for idx in 0..<acts.count {
            let b = pool.buttons[idx]
            b.setFrameOrigin(NSPoint(x: x, y: 4))
            x += b.frame.width + 2
        }
        x += 2
        rightDiv.frame = NSRect(x: x, y: 10, width: 1, height: 16)
        x += 5
        done.setFrameOrigin(NSPoint(x: x, y: 4))

        let px = max(min(((bounds.width - width) / 2).rounded(), right - 8 - width), left + 8)
        let targetFrame = NSRect(x: px, y: 16, width: width, height: 36)
        panel.autoresizingMask = [.minXMargin, .maxXMargin]
        panel.setAccessibilityElement(true)
        panel.setAccessibilityRole(.group)
        panel.setAccessibilityLabel(Copy.Strip.selected(n))
        pickBar = panel
        pickBarState = acts.isEmpty ? nil : (sig, label, pool.buttons[acts.count - 1])
        pool.lastSig = sig

        if needFreshPanel {
            panel.frame = targetFrame
            if #available(macOS 26.0, *), let g = panel as? NSGlassEffectView {
                g.contentView?.frame = panel.bounds
            } else {
                content.frame = panel.bounds
            }
            addSubview(panel)
            rise(panel)
        } else if panel.frame != targetFrame {
            if calm {
                panel.frame = targetFrame
                if #available(macOS 26.0, *), let g = panel as? NSGlassEffectView {
                    g.contentView?.frame = panel.bounds
                } else {
                    content.frame = panel.bounds
                }
            } else {
                NSAnimationContext.runAnimationGroup {
                    $0.duration = Tokens.time(Tokens.panelOpen.response)
                    $0.timingFunction = Tokens.uiEaseOut
                    panel.animator().frame = targetFrame
                    if #available(macOS 26.0, *), let g = panel as? NSGlassEffectView {
                        g.contentView?.animator().frame = NSRect(origin: .zero, size: targetFrame.size)
                    } else {
                        content.animator().frame = NSRect(origin: .zero, size: targetFrame.size)
                    }
                }
            }
        }
    }
}

/// The look of a selected window: the accent line at its edge and a check at its corner, in the tile's own layer,
/// so they move, scale and close with it.
final class PickMark: CALayer {
    let check = CALayer()
    init(_ host: CALayer) {
        super.init()
        actions = Chrome.still("bounds", "position", "borderWidth", "cornerRadius")
        // Above Frost (zPosition = 4) so selected concealed/hidden windows still show the selection ring & tick
        // without revealing their frosted contents.
        zPosition = 5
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
