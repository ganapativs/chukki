// CanvasView map and toolbar, and what VoiceOver sees of the canvas.
import AppKit

/// VoiceOver: one element per window on the canvas, a button whose kind reads "window". Its frame is asked when
/// VoiceOver needs it, from the camera then, so nothing is set per frame. Press: the view flies there and the
/// window gets the keyboard, as a click on its map block does.
final class AXItem: NSAccessibilityElement {
    var frameNow: () -> NSRect = { .zero }, press: () -> Void = {}
    override func accessibilityFrame() -> NSRect { frameNow() }
    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }
}

extension CanvasView {
    private static var mapMorphCache:
        (
            owner: ObjectIdentifier, box: CGRect, under: [CGWindowID: (top: Tile, depth: Int)]
        )?

    func makeMap() {
        mapWant = Settings.shared.bool(.mapOpen) ? 1 : 0
        mapPart = mapWant
        mapDue = mapWant == 1
        // Toast.swift: the system's own glass
        let (panel, content) = glass(mapFrame(1).size, radius: Tokens.Radius.map)
        panel.autoresizingMask = [.minXMargin, .minYMargin]
        content.autoresizingMask = [.width, .height]
        // The count in the key cap's face, the zoom in the caption's: both tabular, so a live number does not jitter.
        for (l, align, f) in [
            (mapTitle, CATextLayerAlignmentMode.left, Tokens.keyCap), (mapZoom, .right, Tokens.caption),
        ] {
            l.font = Tokens.font(f)
            l.fontSize = f.size
            l.contentsScale = max(window?.backingScaleFactor ?? 2, 1)
            l.alignmentMode = align
            l.truncationMode = .end
            content.layer!.addSublayer(l)
        }
        // The zoom readout is a button: click it, or press it with the keyboard or VoiceOver, and every
        // window comes into view. Its text brightens under the pointer.
        let fit = Press(frame: .zero)
        fit.title = ""
        fit.isBordered = false
        fit.act = { [weak self] in
            log("map: the zoom readout, fit all")
            self?.fitAll()
        }
        fit.target = fit
        fit.action = #selector(Press.fire)
        fit.toolTip = Copy.Tip.fitAll
        fit.setAccessibilityLabel(Copy.Tip.fitAll)
        fit.onHover = { [weak self] on in
            guard let s = self else { return }
            s.mapZoom.foregroundColor = s.ink.withAlphaComponent(on ? 1 : Tokens.inkPrimary).cgColor
        }
        content.addSubview(fit)
        mapFit = fit
        mapBox.wantsLayer = true
        mapBox.layer!.masksToBounds = true
        mapRing.cornerRadius = Tokens.Radius.mapBlock
        mapRing.zPosition = 1
        // no fill: at overview a fill tinted the whole map
        mapRing.borderColor = Tokens.accent.cgColor
        mapBox.layer!.addSublayer(mapRing)
        content.addSubview(mapBox)
        panel.isHidden = true
        panel.setAccessibilityElement(true)
        panel.setAccessibilityRole(.group)
        panel.setAccessibilityLabel(Copy.Map.label)
        addSubview(panel)
        map = panel
        shapeMap()
        // Consolidated 7-icon Command Pill (262 x 34 pt, radius 17 pt):
        // [ + ] [ All ] [ Magic Fit ] [ Search ] | [ Lock ▾ ] [ Zen ] [ ⋯ ]
        // Overflow `⋯` holds Fit All, Arrange submenu, Scenes, Show Minimap, Shortcuts, Settings.
        let (tools, bar) = glass(NSSize(width: 262, height: 34), radius: 17)
        tools.frame.origin = NSPoint(x: 16, y: 16)
        let items: [(String, String, () -> Void)] = [
            (
                "plus", Copy.Tip.newWindow,
                { [weak self] in
                    if let s = self { s.askNewWindow(at: CGPoint(x: s.bounds.midX, y: s.bounds.midY), fromBar: true) }
                }
            ),
            ("rectangle.3.group", Copy.Tip.all, { [weak self] in self?.overview() }),
            (
                "wand.and.rays", Copy.Tip.arrange,
                { [weak self] in
                    if let s = self {
                        s.leaveTile()
                        s.arrange(s.lastLayout)
                    }
                }
            ),
            ("magnifyingglass", Copy.Tip.goTo, { [weak self] in self?.openSwitcher() }),
            ("lock.open", Copy.Tip.lock, { [weak self] in self?.toggleLock() }),  // Lock.swift; its chevron follows it
            ("eye.slash", Copy.Tip.zen, { [weak self] in self?.toggleZenMode() }),
            ("ellipsis", Copy.Tip.more, { [weak self] in self?.moreMenu() }),
        ]
        let xs: [CGFloat] = [8, 40, 72, 104, 145, 194, 226]
        toolButtons = items.enumerated().map { i, item in
            let b = Press(frame: NSRect(x: xs[i], y: 3, width: 28, height: 28))
            b.image = NSImage(systemSymbolName: item.0, accessibilityDescription: item.1)
            b.imagePosition = .imageOnly
            b.isBordered = false
            // plus is thin and reads smaller: one point more balances it
            b.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: i == 0 ? 15 : 14, weight: .medium)
            b.act = item.2
            b.target = b
            b.action = #selector(Press.fire)
            b.press = true
            b.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
            b.hoverInk = ink
            b.setAccessibilityLabel(item.1)
            bar.addSubview(b)
            return b
        }
        toolButtons[2].right = { [weak self] _ in self?.layoutMenu() }
        toolButtons[6].right = { [weak self] _ in self?.moreMenu() }
        addLockChevron(bar, at: toolButtons[4].frame.maxX + 1)
        let divider = NSBox(frame: NSRect(x: 138, y: 9, width: 1, height: 16))
        divider.boxType = .separator
        bar.addSubview(divider)
        addSubview(tools)
        tools.wantsLayer = true
        tools.layer?.zPosition = 6
        toolbar = tools
        layoutToolbar()
        toolTips()
        hearMusic()  // PlayBar.swift
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Copy.Canvas.label)
    }
    /// Pure vertical placement for the top-center Command Pill: sits `Shelf.edge` (`16 pt`) below the top safe area
    /// in Overview (`34 pt` height), and docks compactly (`30 pt` height, `1 pt` below top safe area) inside the
    /// `32 pt` header lane above the tile body in zoomed-in canvas mode so `bar.minY >= tile.maxY + 1` ALWAYS.
    static func topToolbarOriginY(
        boundsHeight: CGFloat, barHeight: CGFloat, centeredTopInset: CGFloat, topClear: CGFloat,
        dockedInStripLane: Bool
    ) -> CGFloat {
        let inset = dockedInStripLane ? (topClear + 1) : centeredTopInset
        return boundsHeight - inset - barHeight
    }

    /// True ONLY in single-tile Near-Full Focus (`centred` or camera matching `tileView(t)`) when that focused tile
    /// sits near the top edge, so the top-center Command Pill / Zen Pill docks cleanly inside the strip lane above
    /// the tile rather than over browser tabs. Never triggers in non-focus Overview when tiles pan up behind the bar.
    func shouldDockTopToolbarInStripLane(camera c: Camera? = nil) -> Bool {
        guard Settings.shared.string(.toolbarPlace) != "Left", !immersed, splitPair == nil,
            let bar = toolbar, !bounds.isEmpty
        else { return false }
        let camNow = c ?? fly?.to ?? cam
        let normalMinY = bounds.height - centeredTopSafeInset() - 34
        for t in tiles.values where !t.closing && !isHiddenCard(t) && !t.layer.isHidden && t.layer.opacity > 0 {
            guard centred === t || camNow.near(tileView(t)) else { continue }
            let body = camNow.toView(t.layer.frame)
            guard body.maxX > bar.frame.minX - 24 && body.minX < bar.frame.maxX + 24 else { continue }
            if body.maxY > normalMinY - 2 && body.minY < bounds.height {
                return true
            }
        }
        return false
    }

    /// Adapts the Command Pill's capsule height (`34 pt` Overview vs `30 pt` docked inside the `32 pt` zoomed-in
    /// tile strip lane) while keeping the `28 pt` icon targets vertically centered.
    private func applyToolbarHeight(_ tools: NSView, docked: Bool) {
        let wantH: CGFloat = docked ? 30 : 34
        let radius = wantH / 2
        if abs(tools.frame.height - wantH) > 0.5 {
            tools.setFrameSize(NSSize(width: tools.frame.width, height: wantH))
            if #available(macOS 26.0, *), let g = tools as? NSGlassEffectView {
                g.cornerRadius = radius
                g.contentView?.frame = NSRect(origin: .zero, size: tools.frame.size)
                g.contentView?.layer?.cornerRadius = radius
            } else {
                tools.layer?.cornerRadius = radius
                if let content = tools.subviews.first {
                    content.frame = NSRect(origin: .zero, size: tools.frame.size)
                    content.layer?.cornerRadius = radius
                }
            }
            let btnY: CGFloat = docked ? 1 : 3
            for b in toolButtons where abs(b.frame.minY - btnY) > 0.5 {
                b.setFrameOrigin(NSPoint(x: b.frame.minX, y: btnY))
            }
            for sub in tools.descendants {
                if let p = sub as? Press, !toolButtons.contains(p), p.frame.width <= 18 {
                    let cy = ((wantH - p.frame.height) / 2).rounded()
                    if abs(p.frame.minY - cy) > 0.5 { p.setFrameOrigin(NSPoint(x: p.frame.minX, y: cy)) }
                } else if let box = sub as? NSBox, box.boxType == .separator {
                    let sy = ((wantH - box.frame.height) / 2).rounded()
                    if abs(box.frame.minY - sy) > 0.5 { box.setFrameOrigin(NSPoint(x: box.frame.minX, y: sy)) }
                }
            }
        }
    }

    /// Places the Command Pill at top-center (`Top`, default) so the macOS Dock and vertical tabs stay 100% clear,
    /// or at bottom-left (`Left`) if chosen in Settings.
    func layoutToolbar() {
        guard let tools = toolbar else { return }
        let isTop = Settings.shared.string(.toolbarPlace) != "Left"
        let topClear = max(notchOverlap, fullScreenMenuReveal)
        let docked = isTop && shouldDockTopToolbarInStripLane()
        let oldFrame = tools.frame
        applyToolbarHeight(tools, docked: docked)
        let x: CGFloat = isTop ? ((bounds.width - tools.frame.width) / 2).rounded() : Shelf.edge
        let y: CGFloat =
            isTop
            ? Self.topToolbarOriginY(
                boundsHeight: bounds.height, barHeight: tools.frame.height,
                centeredTopInset: centeredTopSafeInset(), topClear: topClear, dockedInStripLane: docked)
            : Shelf.edge
        let at = NSPoint(x: max(Shelf.edge, x), y: max(Shelf.edge, y))
        if tools.frame.origin != at { tools.setFrameOrigin(at) }
        let moved = tools.frame != oldFrame
        tools.autoresizingMask = isTop ? [.minXMargin, .maxXMargin, .minYMargin] : []
        if let chev = tools.descendants.compactMap({ $0 as? Press }).first(where: {
            !toolButtons.contains($0) && $0.frame.width <= 18
        }) {
            chev.image = NSImage(
                systemSymbolName: isTop ? "chevron.down" : "chevron.up", accessibilityDescription: Copy.LockText.menu)
        }
        layoutFocusGrabber()
        layoutCaptureOverlays()
        layoutWorkingScopeChip()
        layoutZoneActionBar()
        if moved { relayoutVisibleTileLabels() }
    }
    /// Name and key, from the table in Copy.swift. Again when the hot-key modifiers or the last layout change.
    func toolTips() {
        let keys: [String?] = ["newWindow", "all", "layout.\(lastLayout.rawValue)", "goto", "lock", "zen", nil]
        let names = [
            Copy.Tip.newWindow, Copy.Tip.all, Copy.Tip.arrange, Copy.Tip.goTo, Copy.Tip.lock, Copy.Tip.zen,
            Copy.Tip.more,
        ]
        for (b, (n, k)) in zip(toolButtons, zip(names, keys)) { b.toolTip = Copy.tip(n, k) }
        paintLock()
    }
    /// Consolidated overflow menu (`⋯` on the Command Pill and unified Top Focus Bar).
    func moreMenu(from anchor: NSView? = nil) {
        let m = NSMenu(title: Copy.Tip.more)
        let count = tiles.values.filter { $0.window != nil }.count
        let pct = Int((cam.scale * 100).rounded())
        let fit = m.addItem(
            withTitle: "\(Copy.Tip.fitAll)  (\(Copy.Map.count(count)) \u{00B7} \(pct)%)",
            action: #selector(fitAllItem), keyEquivalent: "")
        fit.target = self
        fit.image = Copy.icon("fit")
        m.addItem(.separator())
        let arrange = m.addItem(withTitle: Copy.Tip.arrange, action: nil, keyEquivalent: "")
        arrange.image = Copy.icon("arrange")
        let sub = layoutItems()
        sub.items[lastLayout.index].state = .on
        arrange.submenu = sub
        let scenes = Copy.menuItem("scenes", #selector(AppDelegate.showScenes))
        scenes.target = NSApp.delegate
        m.addItem(scenes)
        let workbench = NSMenuItem(title: Copy.CommandBar.workbenchMenu, action: nil, keyEquivalent: "")
        workbench.image = NSImage(systemSymbolName: "wrench.and.screwdriver", accessibilityDescription: nil)
        let wbMenu = NSMenu(title: Copy.CommandBar.workbenchMenu)
        wbMenu.autoenablesItems = false
        let hasTile = !ordered.isEmpty
        let hasUnconcealed = ordered.contains { !isConcealed($0) }
        func wbItem(
            _ title: String, _ symbol: String, _ action: Selector, enabled: Bool = true,
            key: String = "", mods: NSEvent.ModifierFlags = [], state: NSControl.StateValue = .off
        ) {
            let item = wbMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.isEnabled = enabled
            item.state = state
        }
        wbItem("Tab Drawer", "square.on.square", #selector(wbTabDrawerItem), enabled: hasTile)
        wbItem(
            "Filter Lenses", "line.3.horizontal.decrease.circle", #selector(wbFilterLensesItem),
            key: "\\",
            mods: Copy.mask(
                Copy.Key(id: "filterLenses", title: "Filter Lenses", key: "\\", mods: .hot, group: nil, symbol: nil)))
        wbItem(
            "Wipe Compare", "rectangle.split.2x1", #selector(wbWipeCompareItem),
            enabled: ordered.filter { !isConcealed($0) }.count >= 2 || splitPair != nil)
        wbItem("New Zone from Window", "rectangle.dashed", #selector(wbNewZoneItem), enabled: hasTile)
        wbItem("Pin Live Cutout", "crop", #selector(wbPageCutoutItem), enabled: hasUnconcealed)
        let activeWatch = aimed.map { isWatchingPage($0.id) } ?? false
        wbItem(
            activeWatch ? "Stop Watching Page" : "Watch for Changes", "eye", #selector(wbToggleWatchItem),
            enabled: hasUnconcealed, state: activeWatch ? .on : .off)
        workbench.submenu = wbMenu
        m.addItem(workbench)
        m.addItem(.separator())
        let mapToggle = m.addItem(
            withTitle: Copy.Pref.showMap, action: #selector(toggleShowMapItem), keyEquivalent: "")
        mapToggle.target = self
        mapToggle.state = Settings.shared.bool(.showMap) ? .on : .off
        mapToggle.image = Copy.icon("map")
        m.addItem(.separator())
        let keys = Copy.menuItem("shortcuts", #selector(AppDelegate.showShortcuts))
        keys.target = NSApp.delegate
        m.addItem(keys)
        let issue = Copy.menuItem("reportIssue", #selector(AppDelegate.reportIssue))
        issue.target = NSApp.delegate
        m.addItem(issue)
        let prefs = Copy.menuItem("settings", #selector(AppDelegate.openSettings))
        prefs.target = NSApp.delegate
        m.addItem(prefs)
        log("menu: more, \(m.items.count) lines")
        let target = anchor ?? toolbar
        guard let bar = target else { return }
        let barRect = bar.superview === self ? bar.frame : bar.convert(bar.bounds, to: self)
        let x = anchor != nil ? barRect.maxX - 62 : barRect.minX + toolButtons[6].frame.minX
        popFromBar(m, x: x, bar: bar, down: anchor != nil)
    }
    /// Computes menu anchor point and direction so Top bars open cleanly below (`minY - 6`) and Bottom-Left opens above.
    static func barMenuAnchor(bar: CGRect, x: CGFloat, opensDown: Bool) -> (point: CGPoint, fromLast: Bool) {
        (CGPoint(x: x, y: opensDown ? bar.minY - 6 : bar.maxY + 34), !opensDown)
    }
    /// Shared dropdown presenter for all toolbar & Focus Bar menus so none ever cover their parent pill.
    func popFromBar(_ m: NSMenu, x: CGFloat, bar: NSView? = nil, down: Bool = false) {
        guard let target = bar ?? toolbar else { return }
        let opensDown = down || Settings.shared.string(.toolbarPlace) != "Left"
        let targetRect = target.superview === self ? target.frame : target.convert(target.bounds, to: self)
        let anchor = CanvasView.barMenuAnchor(bar: targetRect, x: x, opensDown: opensDown)
        m.withIcons.popUp(positioning: anchor.fromLast ? m.items.last : nil, at: anchor.point, in: self)
    }
    @objc func fitAllItem() { fitAll() }
    @objc func toggleShowMapItem() {
        Settings.shared.set(.showMap, !Settings.shared.bool(.showMap))
    }
    private func workbenchTargetTile() -> Tile? {
        inside ?? pointed() ?? focus ?? ordered.first
    }
    @objc func wbTabDrawerItem() {
        guard let t = workbenchTargetTile() else { return showToast(Copy.CommandBar.noTargetWindow) }
        toggleTabDrawer(for: t)
    }
    @objc func wbFilterLensesItem() {
        toggleFilterLensBar()
    }
    @objc func wbWipeCompareItem() {
        if splitPair != nil {
            startWipeCompareFromSplit()
            return
        }
        let eligible = ordered.filter { !$0.closing && !isConcealed($0) && $0.window != nil }
        guard let left = eligible.first(where: { $0 === workbenchTargetTile() }) ?? eligible.first else {
            return showToast(Copy.CommandBar.noWipePair)
        }
        let candidates = eligible.map {
            SplitCandidate(
                id: $0.id, closing: $0.closing, concealed: false, hasWindow: true, used: $0.used, inSameSplit: false)
        }
        guard let rightID = pickLastSplitPartner(current: left.id, history: history.list, tiles: candidates),
            let right = tiles[rightID]
        else {
            return showToast(Copy.CommandBar.noWipePair)
        }
        startWipeCompare(left: left, right: right)
    }
    @objc func wbNewZoneItem() {
        let members = chosen.isEmpty ? (workbenchTargetTile().map { [$0] } ?? []) : picks
        guard !members.isEmpty else { return showToast(Copy.CommandBar.noTargetWindow) }
        let idx = canvasZones.count + 1
        _ = createZone(
            named: "Zone \(idx)", colorIndex: canvasZones.count % CanvasZone.paletteNames.count, around: members)
    }
    @objc func wbPageCutoutItem() {
        guard let t = workbenchTargetTile(), !isConcealed(t) else { return showToast(Copy.CommandBar.noTargetWindow) }
        startCutoutCrop(for: t)
    }
    @objc func wbToggleWatchItem() {
        guard let t = workbenchTargetTile(), !isConcealed(t) else { return showToast(Copy.CommandBar.noTargetWindow) }
        togglePageWatch(for: t, mode: .untilStill)
    }
    /// Right-click on the Arrange button or menu fallback: the layouts.
    func layoutMenu() {
        guard let bar = toolbar else { return }
        let m = layoutItems()
        m.items[lastLayout.index].state = .on
        log("menu: open, \(m.items.count) lines")
        let x = bar.frame.minX + (toolButtons.count > 2 ? toolButtons[2].frame.minX : 8)
        popFromBar(m, x: x, bar: bar)
    }
    // Clicks on the map and on a state card's text are the canvas's. The buttons and text fields take their
    // own, and so does all of a modal panel and its backdrop.
    override func hitTest(_ p: NSPoint) -> NSView? {
        if modal == nil, let z = zenPill, !z.isHidden, z.alphaValue > 0.01, let zh = z.hitTest(p) { return zh }
        if modal == nil, let g = focusGrabber, g.interactive, !g.isHidden, g.alphaValue > 0.01, let gh = g.hitTest(p) {
            return gh
        }
        if modal == nil, let tb = toolbar, !tb.isHidden, tb.alphaValue > 0.01, let th = tb.hitTest(p) {
            return th
        }
        let h = super.hitTest(p)
        if let m = modal, let h, h.isDescendant(of: m.backdrop) || h.isDescendant(of: m.panel) { return h }
        // The mini player's keys, line, rows and right click all get a press, not only its keys.
        // Workbench overlays, floating cutouts, and watch badges also own their own clicks and drags.
        if let h {
            if [
                mini, playBar, zenPill, splitSeam, newWindowPopover, tabDrawerPopover, filterLensBar,
                captureCard, recordingPill, workingScopeChipView, zoneActionBarView,
                cutoutCropOverlay(), wipeCompareOverlay, quickPeekOverlay,
            ].contains(where: { $0.map(h.isDescendant) == true }) {
                return h
            }
            var cur: NSView? = h
            while let v = cur, v !== self {
                if v is PageCutoutView || v is PageWatchBadge { return h }
                cur = v.superview
            }
        }
        return h is NSButton || h is NSText || (h != nil && h === renaming) ? h : h == nil ? nil : self
    }
    /// The toolbar, the toast or the coach line is at view point p. A click on their padding or text would
    /// reach the canvas (hitTest) and go into the tile under them, so mouseDown and rightMouseDown keep such a
    /// press with them, as the map keeps its own.
    func onBars(_ p: CGPoint) -> Bool {
        hitOverlayBar(at: p, toastCrossOnly: false) || hitWorkingScopeOrZoneBar(at: p)
    }

    /// The map's place when open by `o`: anchored Top-Right, growing downward so PlayBar owns Bottom-Right
    /// free of the macOS Dock.
    func mapFrame(_ o: CGFloat) -> CGRect {
        let w = 176 + 32 * o
        let h = 36 + 100 * o
        let right = Shelf.edge + rightDockClearance()
        return CGRect(x: bounds.maxX - right - w, y: bounds.maxY - topSafeInset() - h, width: w, height: h)
    }
    var mapRadius: CGFloat { Tokens.Radius.toolbar + (Tokens.Radius.map - Tokens.Radius.toolbar) * mapPart }
    /// Parts move linearly in `o`, pinned to the top row so the zoom button stays fixed under the pointer
    /// as the minimap expands downward.
    static func mapParts(_ o: CGFloat) -> (picture: CGRect, title: CGRect, says: CGFloat, zoom: CGRect) {
        let w = 176 + 32 * o
        let h = 36 + 100 * o
        let pill = o < 0.5
        let topY = h - 25
        return (
            CGRect(x: 10 + 4 * o, y: 8 + 4 * o, width: 44 + 136 * o, height: 20 + 64 * o),
            CGRect(x: pill ? 62 + 32 * o : 14, y: topY, width: pill ? 68 : 132, height: 14),
            max(0, pill ? 1 - o / 0.15 : (o - 0.57) / 0.43), CGRect(x: w - 52 - 2 * o, y: topY, width: 40, height: 14)
        )
    }
    /// The glass and all that is on it, in one commit: no layer eases on its own (the words and the ring ran
    /// 0.25 s behind the glass). Snaps size to whole points and corner radius to 0.5 pt steps; skips synchronous
    /// `layoutSubtreeIfNeeded()` mid-spring so 120 Hz animations avoid Liquid Glass relayout storms.
    func shapeMap(settled: Bool = true) {
        guard let map else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let o = min(max(mapPart, 0), 1)
        let raw = mapFrame(o)
        let f = CGRect(
            x: raw.minX.rounded(), y: raw.minY.rounded(),
            width: raw.width.rounded(), height: raw.height.rounded())
        let qRadius = (mapRadius * 2).rounded() / 2
        let p = CanvasView.mapParts(o)
        if map.frame != f {
            map.frame = f
            layoutShelf()
        }
        func fill(_ c: NSView?) {
            let sz = CGRect(origin: .zero, size: f.size)
            if c?.frame != sz { c?.frame = sz }
            if c?.layer?.cornerRadius != qRadius { c?.layer?.cornerRadius = qRadius }
        }
        if #available(macOS 26.0, *), let g = map as? NSGlassEffectView {
            if g.cornerRadius != qRadius { g.cornerRadius = qRadius }
            fill(g.contentView)
        } else if let c = map.subviews.first {
            if map.layer?.cornerRadius != qRadius { map.layer?.cornerRadius = qRadius }
            fill(c)
            machine(c, Settings.shared.theme)
        }  // its rim is drawn for one size
        mapBox.frame = p.picture
        mapTitle.frame = p.title
        mapTitle.opacity = Float(p.says)
        mapZoom.frame = p.zoom
        mapFit.frame = CGRect(x: p.zoom.minX - 4, y: p.zoom.minY - 7, width: 52, height: 28)
        mapRing.borderWidth = 1 + 0.5 * o
        // open: the focus ring's weight; at rest nothing in the pill asks for your eye
        mapRing.opacity = Float(0.5 + 0.5 * o)
        if settled { map.layoutSubtreeIfNeeded() }
        if immersed { placeMeter() }
    }
    /// The pointer is at view point p, or not on the canvas (nil). On the map: it opens after 50 ms, so a hand
    /// on its way past opens nothing, and closes 0.2 s after the hand left.
    func overMap(_ p: CGPoint?) {
        let on =
            p.flatMap { p in
                map.map { !$0.isHidden && $0.alphaValue > 0.5 && $0.frame.insetBy(dx: -4, dy: -4).contains(p) }
            } ?? false
        let want = on || pressMode.isMap || HotSettings.shared.mapOpen
        let t =
            on && mapPart > 0.5
            ? p.flatMap(mapPoint(at:)).flatMap { w in
                let s = stacked
                return frontmost(w, s.map(\.layer.frame)).map { s[$0] }
            } : nil
        if t !== mapTile {
            mapTile = t
            layoutMap()
        }  // no haptic: a hand on its way to the toolbar crosses the map too
        guard want != mapDue else { return }
        mapDue = want
        DispatchQueue.main.asyncAfter(deadline: .now() + (want ? 0.05 : 0.2)) { [weak self] in
            if let s = self, s.mapDue == want { s.openMap(want) }
        }
    }
    func openMap(_ on: Bool) {
        guard mapWant != (on ? 1 : 0) else { return }
        mapWant = on ? 1 : 0
        Self.mapMorphCache = nil
        log("map: \(on ? "open" : "a pill again")")
        if calm {
            mapPart = mapWant
            mapSpeed = 0
            shapeMap()
            layoutMap()
        } else {
            if let box = allTiles {
                Self.mapMorphCache = (ObjectIdentifier(self), box, piles.isEmpty ? [:] : pileDepths())
            }
            wake()
        }
        mini?.makeRoom()
    }
    /// A frame of the way there: a spring from where it is, with the speed it has, so a hand that turns back
    /// turns the map round. Critically damped (Tokens.panelOpen). Reuses cached `allTiles` + `pileDepths` across
    /// morph frames so 120 Hz open/close avoids recomputing tile bounds/piles/labels/a11y per frame.
    func stepMap(_ dt: CGFloat) {
        guard mapPart != mapWant else { return }
        #if HOOKS
            if hooks, mapSpeed != 0 {
                for l in [mapBox.layer!, mapTitle, mapZoom, mapRing] {
                    if let p = l.presentation() {
                        mapOff = max(
                            mapOff, abs(p.frame.minX - l.frame.minX), abs(p.frame.minY - l.frame.minY),
                            abs(p.frame.width - l.frame.width))
                    }
                }
            }  // what the screen shows against what was set
        #endif
        springStep(&mapPart, &mapSpeed, to: mapWant, dt)  // PlayBar.swift
        mapShapeAccum += dt
        let mapSettled = mapPart == mapWant
        if mapSettled || mapShapeAccum >= (1.0 / 65.0) {
            mapShapeAccum = 0
            shapeMap(settled: mapSettled)
        }
        if mapSettled {
            Self.mapMorphCache = nil
            layoutMap()
        } else if let cache = Self.mapMorphCache, cache.owner == ObjectIdentifier(self), HotSettings.shared.showMap,
            let map, !map.isHidden
        {
            layoutMapMorph(box: cache.box, under: cache.under)
        } else {
            layoutMap()
        }
    }

    private func layoutMapMorph(box: CGRect, under: [CGWindowID: (top: Tile, depth: Int)]) {
        let area = mapBox.bounds
        guard area.width > 0, area.height > 0 else { return }
        mapK = min(area.width / box.width, area.height / box.height, 0.05 * area.height / 84)
        mapO = CGPoint(x: area.midX - box.midX * mapK, y: area.midY - box.midY * mapK)
        let fine = min(area.height / 84, 1)
        let gap = 0.25 + 0.5 * fine
        let radius = Tokens.Radius.mapBlock * (0.5 + 0.5 * fine)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, l) in mapBlocks {
            guard let t = tiles[id] else { continue }
            let d = under[id].map { CGFloat(min($0.depth, 3)) } ?? 0
            l.frame = mapRect((under[id]?.top ?? t).layer.frame).insetBy(dx: gap, dy: gap).offsetBy(
                dx: 2 * d * fine, dy: -2 * d * fine)
            l.cornerRadius = radius
            if l.animationKeys() != nil { l.removeAllAnimations() }
        }
        if mapRing.animationKeys() != nil { mapRing.removeAllAnimations() }
        mapRing.frame = viewRing()
        CATransaction.commit()
    }

    /// ringOnly: per frame of a camera move, the view's ring and the readout's 10% steps; the
    /// blocks, the count and the exact zoom follow at rest (updateLOD's pass).
    func layoutMap(ringOnly: Bool = false) {
        if ringOnly {
            guard HotSettings.shared.showMap, let map, !map.isHidden, mapK > 0 else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if mapRing.animationKeys() != nil { mapRing.removeAllAnimations() }  // still on its way from the last rest
            mapRing.frame = viewRing()
            zoomText()
            return CATransaction.commit()
        }
        guard let map else { return }
        if !HotSettings.shared.showMap {
            map.isHidden = true
            map.alphaValue = 0
            return
        }
        let morph = mapPart != mapWant  // on its way open or closed: whoever asks, nothing eases on its own
        let real = tiles.values.filter { $0.window != nil }
        let shouldShow = !real.isEmpty && !zenMode && !immersed && splitPair == nil
        guard let box = allTiles, shouldShow else {
            if !map.isHidden, map.alphaValue > 0.01 {
                mapFadeGenState &+= 1
                mapHiddenForEmpty = true
                let gen = mapFadeGenState
                NSAnimationContext.runAnimationGroup({
                    $0.duration = Tokens.panelClose
                    $0.timingFunction = Tokens.uiEaseOut
                    map.animator().alphaValue = 0
                }) { [weak self] in
                    guard let self, self.mapFadeGenState == gen else { return }
                    let nowEmpty = self.tiles.values.filter { $0.window != nil }.isEmpty
                    if nowEmpty || self.allTiles == nil || self.zenMode || self.immersed || self.splitPair != nil {
                        self.map?.isHidden = true
                        self.layoutShelf()
                    }
                }
            } else if !map.isHidden, map.alphaValue <= 0.01 {
                mapHiddenForEmpty = true
                map.isHidden = true
                layoutShelf()
            }
            return
        }
        if map.isHidden || mapHiddenForEmpty {
            mapFadeGenState &+= 1
            mapHiddenForEmpty = false
            map.isHidden = false
            layoutShelf()
            rise(map)
        }
        let area = mapBox.bounds
        // a single window does not fill the whole map
        mapK = min(area.width / box.width, area.height / box.height, 0.05 * area.height / 84)
        mapO = CGPoint(x: area.midX - box.midX * mapK, y: area.midY - box.midY * mapK)
        CATransaction.begin()
        CATransaction.setDisableActions(calm || morph)
        CATransaction.setAnimationDuration(Tokens.hoverOut)
        // a block glides to its window's new place, and a new window's fades in
        CATransaction.setAnimationTimingFunction(easeOut)
        // a pile: stacked blocks, 2 map points apart, under its top card's block
        let under = piles.isEmpty ? [:] : pileDepths()
        let fine = min(area.height / 84, 1)
        let gap = 0.25 + 0.5 * fine  // in the pill the gaps and corners are small too
        for t in real {
            let l =
                mapBlocks[t.id]
                ?? {
                    let l = CALayer()
                    l.backgroundColor =
                        (colour(t)?.withAlphaComponent(Tokens.mapColour) ?? ink.withAlphaComponent(Chrome.mapBlock))
                        .cgColor
                    l.isHidden = true
                    mapBox.layer!.addSublayer(l)
                    mapBlocks[t.id] = l
                    return l
                }()
            let d = under[t.id].map { CGFloat(min($0.depth, 3)) } ?? 0
            l.frame = mapRect((under[t.id]?.top ?? t).layer.frame).insetBy(dx: gap, dy: gap).offsetBy(
                dx: 2 * d * fine, dy: -2 * d * fine)
            l.cornerRadius = Tokens.Radius.mapBlock * (0.5 + 0.5 * fine)
            l.borderColor = ink.cgColor
            l.borderWidth = t === mapTile && t !== mapAt ? 1.5 : 0  // the block you are in has the ring only
            if morph, l.animationKeys() != nil { l.removeAllAnimations() }  // still gliding from the last pass
            if l.zPosition != -d { l.zPosition = -d }
            l.blend(hidden: false)
        }
        for (id, l) in mapBlocks where tiles[id] == nil {
            mapBlocks[id] = nil
            l.blend(hidden: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { l.removeFromSuperlayer() }
        }
        if morph, mapRing.animationKeys() != nil { mapRing.removeAllAnimations() }
        mapRing.frame = viewRing()
        zoomText()
        let n = Copy.Map.count(real.count)
        let says = mapTile.map(baseName) ?? n
        if mapTitle.string as? String != says { mapTitle.string = says }
        if map.accessibilityLabel() != "\(Copy.Map.label), \(n)" {
            map.setAccessibilityLabel("\(Copy.Map.label), \(n)")
        }  // VoiceOver cannot see the text layer.
        CATransaction.commit()
    }
    /// Each new readout text is drawn on the main thread. While the view moves it changes in steps of 10%, at
    /// rest it is exact (updateLOD's pass at rest calls layoutMap).
    private func zoomText() {
        let z =
            "\(fly != nil || steering != nil ? Int((cam.scale * 10).rounded()) * 10 : Int((cam.scale * 100).rounded()))%"
        if mapZoom.string as? String != z { mapZoom.string = z }
    }
    /// A world rect in the map's points, and the part of the world the view shows now.
    func mapRect(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * mapK + mapO.x, y: r.minY * mapK + mapO.y, width: r.width * mapK, height: r.height * mapK)
    }
    var viewWorld: CGRect {
        CGRect(
            origin: cam.toWorld(.zero), size: CGSize(width: bounds.width / cam.scale, height: bounds.height / cam.scale)
        )
    }
    /// The view's ring, held inside the map. A view that holds every window rings the whole map ("you see
    /// all"), never a clipped box. Off the map there is no ring. In a window at about 100% the ring hugs its
    /// block: taken from the view's own rect it sat 1 to 2 points off the block on some sides, and the map's
    /// rim cut it on others, beside a white hover line. The window the view rests on, wherever the pointer is
    /// (bare needs it inside the window; on the map it is not).
    var mapAt: Tile? { focus.flatMap { (fly?.to ?? cam).near(tileView($0)) ? $0 : nil } }
    // on the block's own edge: 1 point out, the map's rim clipped it on one side
    func viewRing() -> CGRect { mapAt.flatMap { mapBlocks[$0.id]?.frame } ?? ringIn(mapRect(viewWorld)) }
    func ringIn(_ r: CGRect) -> CGRect {
        let c = r.insetBy(dx: -1, dy: -1).intersection(mapBox.bounds.insetBy(dx: 0.75, dy: 0.75))
        return c.isNull ? .zero : c
    }
    /// VoiceOver's children: the views (toolbar, map, cards, toasts), then a button per window, in jump-key
    /// order. Cards hidden deep in a stack are left out.
    override func accessibilityChildren() -> [Any]? {
        // what lies behind the blur is out of reach, as for the pointer
        if let m = modal { return NSAccessibility.unignoredChildren(from: [m.panel]) }
        if let pop = newWindowPopover { return NSAccessibility.unignoredChildren(from: [pop]) }
        if let pop = tabDrawerPopover { return NSAccessibility.unignoredChildren(from: [pop]) }
        if isCutoutCropActive {
            return NSAccessibility.unignoredChildren(from: subviews.filter { $0 is CutoutCropOverlay })
        }
        if let wipe = wipeCompareOverlay { return NSAccessibility.unignoredChildren(from: [wipe]) }
        for id in axItems.keys where tiles[id] == nil { axItems[id] = nil }
        let items = ordered.filter { !isHiddenCard($0) }.map { t -> AXItem in
            let e =
                axItems[t.id]
                ?? {
                    let e = AXItem()
                    e.setAccessibilityRole(.button)
                    e.setAccessibilityRoleDescription(Copy.A11y.window)
                    e.setAccessibilityParent(self)
                    e.frameNow = { [weak self, weak t] in
                        guard let s = self, let t, let w = s.window else { return .zero }
                        return w.convertToScreen(s.convert(s.cam.toView(t.layer.frame), to: nil))
                    }
                    e.press = { [weak self, weak t] in
                        guard let s = self, let t else { return }
                        s.leaveTile()
                        s.jump(to: t)
                    }
                    // Critique 6: the strip's actions, which show only on hover, as VoiceOver's
                    // actions of the window (VO-Command-Space), with the menu bar's names. Fit
                    // is the item's own press (above).
                    let act = {
                        [weak self, weak t] (name: String, run: @escaping (CanvasView, Tile) -> Void)
                            -> NSAccessibilityCustomAction in
                        NSAccessibilityCustomAction(name: name) {
                            guard let s = self, let t else { return false }
                            run(s, t)
                            return true
                        }
                    }
                    e.setAccessibilityCustomActions([
                        act(Copy.key("focus").title) { s, t in
                            s.leaveTile()
                            s.focusWindow(t)
                        }, act(Copy.Strip.sizes) { s, t in s.popSizeMenu(t) },
                        act(Copy.key("rename").title) { s, t in
                            s.leaveTile()
                            s.rename(t)
                        }, act(Copy.A11y.conceal) { s, t in s.toggleConcealed([t]) },
                        act(Copy.key("closeWindow").title) { s, t in s.requestClose(t) },
                    ])
                    axItems[t.id] = e
                    return e
                }()
            let said = t.note ?? baseName(t)
            let label = said.isEmpty ? Copy.Strip.fallback(t.number) : said
            // the strip's own text: the name, or what the window waits for
            let n = fan == nil && split(of: t) == nil ? pile(t)?.count ?? 0 : 0
            let acts = e.accessibilityCustomActions() ?? []
            let has = acts.last?.name == Copy.key("fan").title  // a stack's handle, as an action
            if has != (n > 1) {
                e.setAccessibilityCustomActions(
                    n > 1
                        ? acts + [
                            NSAccessibilityCustomAction(name: Copy.key("fan").title) { [weak self, weak t] in
                                guard let s = self, let t, s.fan == nil, s.pile(t) != nil else { return false }
                                s.fanOut(t)
                                return true
                            }
                        ] : acts.dropLast())
            }
            e.setAccessibilitySelected(chosen.contains(t.id))
            // a stack's top card: its count, which the badge shows on screen
            let other = split(of: t).flatMap { tiles[$0.left == t.id ? $0.right : $0.left] }
            e.setAccessibilityLabel(
                n > 1 ? Copy.A11y.stack(label, n) : other.map { Copy.A11y.half(label, baseName($0)) } ?? label)
            return e
        }
        let out = outMarks.map { ph -> AXItem in
            let e = ph.markItem ?? AXItem()
            ph.markItem = e
            e.setAccessibilityRole(.button)
            e.setAccessibilityParent(self)
            e.setAccessibilityLabel(Copy.Strip.bringBackNamed(ph.note ?? ""))
            e.frameNow = { [weak self, weak ph] in
                guard let s = self, let ph, let w = s.window else { return .zero }
                return w.convertToScreen(s.convert(s.cam.toView(ph.layer.frame), to: nil))
            }
            e.press = { [weak self, weak ph] in
                if let s = self, let ph, s.movedOut[ph.expect] != nil { s.bringBack([ph.expect]) }
            }
            e.setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: Copy.Strip.leaveIt) { [weak self, weak ph] in
                    guard let s = self, let ph else { return false }
                    s.leaveOut(ph)
                    return true
                }
            ])
            return e
        }
        return (super.accessibilityChildren() ?? []) + zoneAccessibilityElements() + items + out
    }

    /// The canvas point under the pointer when the pointer is on the map.
    func mapPoint(_ e: NSEvent) -> CGPoint? { mapPoint(at: convert(e.locationInWindow, from: nil)) }
    func mapPoint(at v: CGPoint) -> CGPoint? {
        guard let map, !map.isHidden, map.alphaValue > 0.5, mapK > 0, map.frame.contains(v) else { return nil }
        let p = mapBox.convert(v, from: self)
        // a press on the count is no place on the canvas; a drag goes on past the picture
        guard onMap || mapBox.bounds.insetBy(dx: -8, dy: -8).contains(p) else { return nil }
        return CGPoint(x: (p.x - mapO.x) / mapK, y: (p.y - mapO.y) / mapK)
    }

}
