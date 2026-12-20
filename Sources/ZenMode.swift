// ZenMode: collapses all bottom chrome (toolbar, PlayBar, map, clock) into a single calm floating pill at the
// bottom center, and smoothly expands everything back while respecting each visibility setting.
import AppKit

private var zenActive = false
private weak var zenPillRef: ZenPillView?

/// The minimal floating center pill shown while Zen Mode is active: carries subtle ambient cues (living music
/// pulse when audio plays, tiny lock mark when layout is locked) and expands all controls back on click.
final class ZenPillView: NSView {
    var onExpand: (() -> Void)?
    private let bgHost: NSView
    private let content: NSView
    private let icon = NSImageView()
    private let lockDot = NSImageView()
    private let eqWrap = NSView()
    private var eqBars: [CALayer] = []
    private var hovering = false
    private var musicOn = false
    private var lockOn = false

    override init(frame: NSRect) {
        let (host, inner) = glass(NSSize(width: 68, height: 28), radius: 14)
        bgHost = host
        content = inner
        super.init(frame: frame)
        wantsLayer = true
        bgHost.frame = bounds
        bgHost.autoresizingMask = [.width, .height]
        addSubview(bgHost)

        icon.image = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: Copy.Tip.exitZen)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        icon.imageAlignment = .alignCenter
        content.addSubview(icon)

        lockDot.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: Copy.LockText.menu)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        lockDot.isHidden = true
        content.addSubview(lockDot)

        eqWrap.wantsLayer = true
        eqWrap.isHidden = true
        for i in 0..<3 {
            let b = CALayer()
            b.cornerRadius = 1
            b.frame = CGRect(x: CGFloat(i) * 4, y: 0, width: 2, height: 8)
            eqWrap.layer!.addSublayer(b)
            eqBars.append(b)
        }
        content.addSubview(eqWrap)

        toolTip = Copy.tip(Copy.Tip.exitZen, "zen")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(Copy.Tip.exitZen)
        alphaValue = 0.82
        relayout()
    }
    required init?(coder: NSCoder) { fatalError() }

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
        animateState(pressed: false)
    }
    override func mouseExited(with e: NSEvent) {
        hovering = false
        animateState(pressed: false)
    }
    override func mouseDown(with e: NSEvent) {
        haptic(.press)
        animateState(pressed: true)
    }
    override func mouseUp(with e: NSEvent) {
        let inside = bounds.contains(convert(e.locationInWindow, from: nil))
        animateState(pressed: false)
        if inside { onExpand?() }
    }
    override func accessibilityPerformPress() -> Bool {
        onExpand?()
        return true
    }

    private func animateState(pressed: Bool) {
        let targetAlpha: CGFloat = pressed || hovering ? 1.0 : 0.82
        NSAnimationContext.runAnimationGroup {
            $0.duration = pressed ? Tokens.press : Tokens.hoverIn
            $0.timingFunction = easeOut
            animator().alphaValue = targetAlpha
        }
        guard !calm, let l = layer else { return }
        let k: CGFloat = pressed ? 0.95 : hovering ? 1.04 : 1.0
        CATransaction.begin()
        CATransaction.setAnimationDuration(pressed ? Tokens.press : Tokens.hoverIn)
        CATransaction.setAnimationTimingFunction(easeOut)
        l.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
        CATransaction.commit()
    }

    func update(music: Bool, locked: Bool, theme th: Theme) {
        let changed = music != musicOn || locked != lockOn
        musicOn = music
        lockOn = locked
        icon.contentTintColor = th.ink(Tokens.inkPrimary)
        lockDot.contentTintColor = Tokens.accent
        let barColor = Tokens.accent.cgColor
        for b in eqBars { b.backgroundColor = barColor }
        lockDot.isHidden = !locked
        eqWrap.isHidden = !music
        if music && !calm {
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
        inner?.layer?.cornerRadius = 14
        inner?.layer?.backgroundColor = solidMaterials ? Tokens.solid(light: th.light).cgColor : nil
        if let inner { machine(inner, th, system: system) }
        if changed { relayout() }
    }

    private func startPulse() {
        let heights: [[CGFloat]] = [[4, 10, 5, 9, 4], [10, 4, 9, 5, 10], [6, 9, 4, 10, 6]]
        let durs: [Double] = [0.75, 0.62, 0.84]
        for (i, b) in eqBars.enumerated() where b.animation(forKey: "pulse") == nil {
            let a = CAKeyframeAnimation(keyPath: "bounds.size.height")
            a.values = heights[i]
            a.duration = durs[i]
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            b.add(a, forKey: "pulse")
        }
    }

    func relayout() {
        var width: CGFloat = 46
        if musicOn { width += 18 }
        if lockOn { width += 16 }
        let oldMid = frame.midX
        frame.size = NSSize(width: width, height: 28)
        if oldMid > 0 { frame.origin.x = (oldMid - width / 2).rounded() }
        bgHost.frame = bounds
        var x: CGFloat = 12
        if musicOn {
            eqWrap.frame = NSRect(x: x, y: 9, width: 12, height: 10)
            x += 18
        }
        let iconW: CGFloat = 22
        icon.frame = NSRect(x: musicOn || lockOn ? x : (width - iconW) / 2, y: 6, width: iconW, height: 16)
        x += iconW + 2
        if lockOn {
            lockDot.frame = NSRect(x: x, y: 7, width: 12, height: 14)
        }
    }
}

extension CanvasView {
    var zenMode: Bool { zenActive }
    var zenPill: ZenPillView? { zenPillRef }

    @objc func toggleZenMode() { setZen(!zenActive) }

    /// Smoothly converges all bottom chrome (toolbar, PlayBar, map, clock) into one calm center pill, or expands
    /// everything back out to its configured positions.
    func setZen(_ on: Bool, animated: Bool = true) {
        guard zenActive != on else { return }
        zenActive = on
        haptic(.change)
        log("zen: \(on ? "on" : "off")")
        let centerX = bounds.midX
        let bottomViews: [NSView] = [toolbar, map, playBar].compactMap { $0 }
        layoutClock()

        if on {
            let pill = zenPillRef ?? makeZenPill()
            pill.update(music: playing.contains(where: \.on), locked: !lock.isEmpty, theme: Settings.shared.theme)
            layoutZen()
            pill.isHidden = false
            if animated, !calm {
                for v in bottomViews where !v.isHidden && v.alphaValue > 0.01 {
                    let dx = centerX - v.frame.midX
                    v.wantsLayer = true
                    if let l = v.layer {
                        let move = CABasicAnimation(keyPath: "transform")
                        let toT = CATransform3DConcat(
                            CATransform3DMakeScale(0.86, 0.86, 1),
                            CATransform3DMakeTranslation(dx * 0.45, -4, 0))
                        move.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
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
                    }) { [weak v] in
                        if zenActive { v?.isHidden = true }
                    }
                }
                pill.alphaValue = 0
                if let l = pill.layer {
                    let pop = Tokens.spring("transform.scale", Tokens.panelOpen)
                    pop.fromValue = 0.86
                    pop.toValue = 1
                    l.add(pop, forKey: "zenIn")
                }
                NSAnimationContext.runAnimationGroup {
                    $0.duration = Tokens.hoverOut
                    $0.timingFunction = easeOut
                    pill.animator().alphaValue = 0.82
                }
            } else {
                for v in bottomViews {
                    v.alphaValue = 0
                    v.isHidden = true
                }
                pill.alphaValue = 0.82
            }
        } else {
            if let pill = zenPillRef {
                if animated, !calm {
                    NSAnimationContext.runAnimationGroup({
                        $0.duration = Tokens.panelClose
                        $0.timingFunction = easeOut
                        pill.animator().alphaValue = 0
                    }) {
                        if !zenActive { pill.isHidden = true }
                    }
                } else {
                    pill.alphaValue = 0
                    pill.isHidden = true
                }
            }
            for v in bottomViews {
                let shouldShow = v === map ? !tiles.isEmpty : true
                v.layer?.removeAnimation(forKey: "zenCollapse")
                guard shouldShow else { continue }
                v.isHidden = false
                if !immersed || barsUp {
                    if animated, !calm, let l = v.layer {
                        let dx = centerX - v.frame.midX
                        let expand = Tokens.spring("transform", Tokens.panelOpen)
                        let fromT = CATransform3DConcat(
                            CATransform3DMakeScale(0.88, 0.88, 1),
                            CATransform3DMakeTranslation(dx * 0.4, -4, 0))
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
        let p = ZenPillView(frame: NSRect(x: 0, y: 16, width: 68, height: 28))
        p.onExpand = { [weak self] in self?.setZen(false) }
        p.autoresizingMask = [.minXMargin, .maxXMargin]
        addSubview(p)
        zenPillRef = p
        return p
    }

    func layoutZen() {
        guard let pill = zenPillRef else { return }
        pill.relayout()
        pill.frame.origin = NSPoint(x: ((bounds.width - pill.frame.width) / 2).rounded(), y: 16)
    }

    func paintZen(_ th: Theme) {
        zenPillRef?.update(music: playing.contains(where: \.on), locked: !lock.isEmpty, theme: th)
        layoutZen()
    }

    func syncZenStatus() {
        guard zenActive, let pill = zenPillRef else { return }
        pill.update(music: playing.contains(where: \.on), locked: !lock.isEmpty, theme: Settings.shared.theme)
        layoutZen()
    }
}
