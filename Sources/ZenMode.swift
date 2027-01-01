// ZenMode: collapses all bottom chrome (toolbar, PlayBar, map, clock) into a single calm floating capsule at the
// bottom center, and smoothly expands everything back while respecting each visibility setting.
import AppKit

/// The floating center capsule shown while Zen Mode is active. Matches the toolbar's glass height (36 pt),
/// first-mouse clickability, hover fill, press spring, and Focus/edge-reveal behavior, while carrying compact
/// ambient cues (living music equalizer bars when audio plays, subtle accent lock icon when layout is locked).
final class ZenPillView: NSView {
    var onExpand: (() -> Void)?
    private let bgHost: NSView
    private let content: NSView
    private let hoverFill = CALayer()
    private let icon = NSImageView()
    private let lockDot = NSImageView()
    private let eqWrap = NSView()
    private var eqBars: [CALayer] = []
    private var hoverInk: NSColor = Settings.shared.theme.ink
    private var hovering = false
    private var pressed = false
    private var musicOn = false
    private var lockOn = false

    override init(frame: NSRect) {
        let (host, inner) = glass(NSSize(width: 60, height: 30), radius: 15)
        bgHost = host
        content = inner
        super.init(frame: frame)
        wantsLayer = true
        layer!.zPosition = 6  // Above canvas tiles and SplitSeamView (5), below PageCover (7) and modals (60–61).
        bgHost.frame = bounds
        bgHost.autoresizingMask = [.width, .height]
        addSubview(bgHost)

        hoverFill.cornerRadius = Tokens.Radius.toolbar - 3
        hoverFill.cornerCurve = .continuous
        hoverFill.backgroundColor = NSColor.clear.cgColor
        hoverFill.actions = Chrome.still("bounds", "position", "frame")
        content.layer!.addSublayer(hoverFill)

        icon.image = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: Copy.Tip.exitZen)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        icon.imageAlignment = .alignCenter
        content.addSubview(icon)

        lockDot.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: Copy.LockText.menu)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        lockDot.imageAlignment = .alignCenter
        lockDot.isHidden = true
        content.addSubview(lockDot)

        eqWrap.wantsLayer = true
        eqWrap.isHidden = true
        for i in 0..<3 {
            let b = CALayer()
            b.cornerRadius = 1
            b.anchorPoint = CGPoint(x: 0.5, y: 0)
            b.bounds = CGRect(x: 0, y: 0, width: 2, height: 10)
            b.position = CGPoint(x: CGFloat(i) * 4 + 1, y: 1)
            eqWrap.layer!.addSublayer(b)
            eqBars.append(b)
        }
        content.addSubview(eqWrap)

        toolTip = Copy.tip(Copy.Tip.exitZen, "zen")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(Copy.Tip.exitZen)
        relayout()
    }
    required init?(coder: NSCoder) { fatalError() }

    // Chrome is often the frontmost app: the very first click must expand Zen Mode, just like Press buttons.
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    // Every pixel of the capsule routes straight to ZenPillView so inner glass/icon views never swallow clicks.
    override func hitTest(_ p: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.01 else { return nil }
        return bounds.contains(convert(p, from: superview)) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
    }
    override func mouseEntered(with e: NSEvent) {
        hovering = true
        animateState()
    }
    override func mouseExited(with e: NSEvent) {
        hovering = false
        pressed = false
        animateState()
    }
    override func mouseDown(with e: NSEvent) {
        pressed = true
        haptic(.press)
        animateState()
    }
    override func mouseUp(with e: NSEvent) {
        let inside = bounds.contains(convert(e.locationInWindow, from: nil))
        pressed = false
        animateState()
        if inside { onExpand?() }
    }
    override func accessibilityPerformPress() -> Bool {
        onExpand?()
        return true
    }

    private func animateState() {
        let fillAlpha: CGFloat = pressed ? 0.16 : hovering ? 0.10 : 0
        let dur = pressed ? Tokens.press : hovering ? Tokens.hoverIn : Tokens.hoverOut
        let to = hoverInk.withAlphaComponent(fillAlpha).cgColor
        let anim = CABasicAnimation(keyPath: "backgroundColor")
        anim.fromValue = hoverFill.presentation()?.backgroundColor ?? hoverFill.backgroundColor
        anim.toValue = to
        anim.duration = dur
        anim.timingFunction = easeOut
        hoverFill.backgroundColor = to
        hoverFill.add(anim, forKey: "hover")

        guard !calm, let l = layer else { return }
        let target = pressed ? scaled(l, 0.94) : CATransform3DIdentity
        let from = l.presentation()?.transform ?? l.transform
        l.transform = target
        if pressed {
            let animT = CABasicAnimation(keyPath: "transform")
            animT.fromValue = NSValue(caTransform3D: from)
            animT.toValue = NSValue(caTransform3D: target)
            animT.duration = Tokens.press
            animT.timingFunction = Tokens.uiEaseOut
            l.add(animT, forKey: "press")
        } else {
            let spring = Tokens.spring("transform", Tokens.pressBack)
            spring.fromValue = NSValue(caTransform3D: from)
            spring.toValue = NSValue(caTransform3D: target)
            l.add(spring, forKey: "press")
        }
    }

    func update(music: Bool, locked: Bool, theme th: Theme) {
        let changed = music != musicOn || locked != lockOn
        musicOn = music
        lockOn = locked
        hoverInk = th.ink
        appearance = NSAppearance(named: th.light ? .aqua : .darkAqua)
        icon.contentTintColor = th.ink(Tokens.inkPrimary)
        lockDot.contentTintColor = Tokens.accent
        let barColor = Tokens.accent.cgColor
        for b in eqBars { b.backgroundColor = barColor }
        lockDot.isHidden = !locked
        eqWrap.isHidden = !music
        let visibleInWindow =
            !NSApp.isHidden
            && (window == nil
                || (window?.occlusionState.contains(.visible) != false && window?.isOnActiveSpace != false))
        if music && !calm && !ProcessInfo.processInfo.isLowPowerModeEnabled && visibleInWindow {
            startPulse()
        } else {
            eqBars.forEach { $0.removeAllAnimations() }
        }
        var inner = bgHost.subviews.first
        var system = false
        if #available(macOS 26.0, *), let g = bgHost as? NSGlassEffectView {
            inner = g.contentView
            system = true
        }
        inner?.wantsLayer = true
        inner?.layer?.cornerRadius = 15
        inner?.layer?.backgroundColor = solidMaterials ? Tokens.solid(light: th.light).cgColor : nil
        if let inner { machine(inner, th, system: system) }
        let isTop = Settings.shared.string(.toolbarPlace) != "Left"
        icon.image = NSImage(
            systemSymbolName: isTop ? "chevron.down" : "chevron.up", accessibilityDescription: Copy.Tip.exitZen)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        if changed { relayout() }
    }

    func stopPulse() {
        eqBars.forEach { $0.removeAllAnimations() }
    }

    private func startPulse() {
        let scales: [[CGFloat]] = [[0.4, 1.0, 0.5, 0.9, 0.4], [1.0, 0.4, 0.9, 0.5, 1.0], [0.6, 0.9, 0.4, 1.0, 0.6]]
        let durs: [Double] = [0.75, 0.62, 0.84]
        for (i, b) in eqBars.enumerated() where b.animation(forKey: "pulse") == nil {
            let a = CAKeyframeAnimation(keyPath: "transform.scale.y")
            a.values = scales[i]
            a.duration = durs[i]
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.preferredFrameRateRange = Equalizer.pace(0)
            b.add(a, forKey: "pulse")
        }
    }

    func relayout() {
        let iconW: CGFloat = 18
        let eqW: CGFloat = 10
        let lockW: CGFloat = 12
        let gap: CGFloat = 8
        var contentW = iconW
        if musicOn { contentW += eqW + gap }
        if lockOn { contentW += gap + lockW }
        let width = max(56, contentW + 28)
        let h: CGFloat = 30
        let oldMid = frame.midX
        frame.size = NSSize(width: width, height: h)
        if oldMid > 0 { frame.origin.x = (oldMid - width / 2).rounded() }
        bgHost.frame = bounds
        hoverFill.frame = bounds.insetBy(dx: 3, dy: 3)

        var x = ((width - contentW) / 2).rounded()
        if musicOn {
            eqWrap.frame = NSRect(x: x, y: (h - 10) / 2, width: eqW, height: 10)
            x += eqW + gap
        }
        icon.frame = NSRect(x: x, y: (h - 16) / 2, width: iconW, height: 16)
        x += iconW + gap
        if lockOn {
            lockDot.frame = NSRect(x: x, y: (h - 14) / 2, width: lockW, height: 14)
        }
    }
}

extension CanvasView {
    var zenMode: Bool { zenActive }
    var zenPill: ZenPillView? { zenPillView }

    @objc func toggleZenMode() { setZen(!zenActive) }

    /// Smoothly converges all bottom chrome (toolbar, PlayBar, map, clock) into one calm center capsule, or expands
    /// everything back out to its configured positions.
    func setZen(_ on: Bool, animated: Bool = true) {
        guard zenActive != on else { return }
        zenActive = on
        zenState.gen += 1
        let gen = zenState.gen
        endRename(commit: true)
        if on, selectedZoneID != nil { selectedZoneID = nil }
        haptic(.change)
        log("zen: \(on ? "on" : "off")")
        let centerX = bounds.midX
        let bottomViews: [NSView] = [toolbar, map, playBar].compactMap { $0 }
        layoutClock()
        layoutWorkingScopeChip()
        syncPageCutouts()

        if on {
            let pill = zenPillView ?? makeZenPill()
            // Keep the Zen capsule at the top of normal chrome subviews so nothing intercepts hover or clicks.
            if modal == nil { addSubview(pill) }
            pill.layer?.zPosition = 6
            pill.layer?.removeAnimation(forKey: "edge")
            pill.update(music: playing.contains(where: \.on), locked: !lock.isEmpty, theme: Settings.shared.theme)
            layoutZen()
            pill.isHidden = false
            let hideChrome = immersed || splitPair != nil
            let showNow = !hideChrome
            if animated, !calm {
                for v in bottomViews where !v.isHidden && v.alphaValue > 0.01 {
                    let dx = centerX - v.frame.midX
                    v.wantsLayer = true
                    if let l = v.layer {
                        let move = CABasicAnimation(keyPath: "transform")
                        let toT = CATransform3DConcat(
                            CATransform3DMakeScale(0.86, 0.86, 1),
                            CATransform3DMakeTranslation(
                                dx * 0.45, Settings.shared.string(.toolbarPlace) == "Left" ? -4 : 6, 0))
                        move.fromValue = NSValue(caTransform3D: l.presentation()?.transform ?? CATransform3DIdentity)
                        move.toValue = NSValue(caTransform3D: toT)
                        move.duration = Tokens.panelClose
                        move.timingFunction = easeOut
                        move.fillMode = .forwards
                        move.isRemovedOnCompletion = false
                        l.add(move, forKey: "zenCollapse")
                    }
                    NSAnimationContext.runAnimationGroup({
                        $0.duration = Tokens.panelClose
                        $0.timingFunction = easeOut
                        v.animator().alphaValue = 0
                    }) { [weak v, weak self] in
                        guard let self, self.zenState.gen == gen, self.zenActive else { return }
                        v?.isHidden = true
                        v?.layer?.removeAnimation(forKey: "zenCollapse")
                        setGlassActive(v, false)
                    }
                }
                if showNow {
                    setGlassActive(pill, !outOfSight, allowHideLayer: false)
                    pill.alphaValue = 0
                    if let l = pill.layer {
                        let pop = Tokens.spring("transform", Tokens.panelOpen)
                        pop.fromValue = NSValue(caTransform3D: scaled(l, 0.86))
                        pop.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                        l.add(pop, forKey: "zenIn")
                    }
                    NSAnimationContext.runAnimationGroup {
                        $0.duration = Tokens.hoverOut
                        $0.timingFunction = easeOut
                        pill.animator().alphaValue = 1
                    }
                } else {
                    pill.alphaValue = 0
                    setGlassActive(pill, false)
                }
                if !showNow { pill.stopPulse() }
            } else {
                for v in bottomViews {
                    v.layer?.removeAnimation(forKey: "zenCollapse")
                    v.layer?.removeAnimation(forKey: "zenExpand")
                    v.layer?.removeAnimation(forKey: "edge")
                    v.layer?.transform = CATransform3DIdentity
                    v.alphaValue = 0
                    v.isHidden = true
                    setGlassActive(v, false)
                }
                pill.alphaValue = showNow ? 1 : 0
                setGlassActive(pill, showNow && !outOfSight, allowHideLayer: !showNow)
                if !showNow { pill.stopPulse() }
            }
            fadeBars()
        } else {
            if let pill = zenPillView {
                pill.layer?.removeAnimation(forKey: "edge")
                pill.layer?.removeAnimation(forKey: "zenIn")
                pill.stopPulse()
                if animated, !calm, pill.alphaValue > 0.01 {
                    NSAnimationContext.runAnimationGroup({
                        $0.duration = Tokens.panelClose
                        $0.timingFunction = easeOut
                        pill.animator().alphaValue = 0
                    }) { [weak self] in
                        guard let self, self.zenState.gen == gen, !self.zenActive else { return }
                        pill.isHidden = true
                        setGlassActive(pill, false)
                    }
                } else {
                    pill.alphaValue = 0
                    pill.isHidden = true
                    setGlassActive(pill, false)
                }
            }
            let coveredTile = inside.map {
                (fly?.to ?? cam).toView(spillOf === $0 ? $0.layer.frame.union(spill.frame) : $0.layer.frame)
            }
            for v in bottomViews {
                let fromNow = v.layer?.presentation()?.transform
                let wasCollapsing = v.layer?.animation(forKey: "zenCollapse") != nil
                v.layer?.removeAnimation(forKey: "zenCollapse")
                v.layer?.removeAnimation(forKey: "edge")
                v.layer?.transform = CATransform3DIdentity
                let shouldShow: Bool
                if v === map {
                    shouldShow = Settings.shared.bool(.showMap) && !tiles.isEmpty
                } else {
                    shouldShow = true
                }
                guard shouldShow else { continue }
                v.isHidden = false
                let hideChrome = immersed || splitPair != nil
                let hiddenByTile = !hideChrome && barHidden(coveredTile, bar: v.frame) && !barsNear
                if !hideChrome && !hiddenByTile {
                    // Activate glass before the expand spring so bars never animate in hidden or unblurred.
                    setGlassActive(v, !outOfSight, allowHideLayer: false)
                    if animated, !calm, let l = v.layer {
                        let dx = centerX - v.frame.midX
                        let expand = Tokens.spring("transform", Tokens.panelOpen)
                        let fallback = CATransform3DConcat(
                            CATransform3DMakeScale(0.88, 0.88, 1),
                            CATransform3DMakeTranslation(dx * 0.4, -4, 0))
                        let fromT = wasCollapsing ? (fromNow ?? fallback) : fallback
                        expand.fromValue = NSValue(caTransform3D: fromT)
                        expand.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                        l.add(expand, forKey: "zenExpand")
                        NSAnimationContext.runAnimationGroup {
                            $0.duration = Tokens.hoverOut
                            $0.timingFunction = easeOut
                            v.animator().alphaValue = 1
                        }
                    } else {
                        v.alphaValue = 1
                    }
                } else {
                    v.alphaValue = 0
                }
            }
            layoutShelf()
            layoutClock()
            fadeBars()
        }
        NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first {
            $0.representedObject as? String == "zen"
        }?.state = on ? .on : .off
    }

    private func makeZenPill() -> ZenPillView {
        let p = ZenPillView(frame: NSRect(x: 0, y: Shelf.edge, width: 60, height: 30))
        p.onExpand = { [weak self] in self?.setZen(false) }
        p.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        addSubview(p)
        p.layer?.zPosition = 6
        zenPillView = p
        return p
    }

    func layoutZen() {
        guard let pill = zenPillView else { return }
        pill.update(music: playing.contains(where: \.on), locked: !lock.isEmpty, theme: Settings.shared.theme)
        pill.relayout()
        let isTop = Settings.shared.string(.toolbarPlace) != "Left"
        let topClear = max(notchOverlap, fullScreenMenuReveal)
        let pillMinX = ((bounds.width - pill.frame.width) / 2).rounded()
        let pillMaxX = pillMinX + pill.frame.width
        let docked: Bool = {
            guard isTop, !immersed, splitPair == nil, !bounds.isEmpty else { return false }
            if shouldDockTopToolbarInStripLane() { return true }
            let camNow = fly?.to ?? cam
            let normalMinY = bounds.height - centeredTopSafeInset() - pill.frame.height
            for t in tiles.values where !t.closing && !isHiddenCard(t) && !t.layer.isHidden && t.layer.opacity > 0 {
                let body = camNow.toView(t.layer.frame)
                guard body.maxX > pillMinX - 24 && body.minX < pillMaxX + 24 else { continue }
                if body.maxY > normalMinY - 2 && body.minY < bounds.height { return true }
            }
            return false
        }()
        let y =
            isTop
            ? Self.topToolbarOriginY(
                boundsHeight: bounds.height, barHeight: pill.frame.height,
                centeredTopInset: centeredTopSafeInset(), topClear: topClear, dockedInStripLane: docked)
            : Shelf.edge
        let oldFrame = pill.frame
        pill.frame.origin = NSPoint(x: pillMinX, y: max(Shelf.edge, y))
        pill.autoresizingMask = isTop ? [.minXMargin, .maxXMargin, .minYMargin] : [.minXMargin, .maxXMargin]
        if pill.frame != oldFrame { relayoutVisibleTileLabels() }
    }

    func paintZen(_ th: Theme) {
        zenPillView?.update(music: playing.contains(where: \.on), locked: !lock.isEmpty, theme: th)
        layoutZen()
    }

    func syncZenStatus() {
        guard zenActive, let pill = zenPillView else { return }
        layoutZen()
        if outOfSight || pill.alphaValue < 0.01 {
            pill.stopPulse()
            setGlassActive(pill, false, allowHideLayer: pill.alphaValue < 0.01)
        } else {
            setGlassActive(pill, true)
        }
    }
}
