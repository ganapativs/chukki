// Quick Split-View Pair Focus: side-by-side 2-tile focus filling the canvas edge-to-edge (50/50, 65/35, or 35/65)
// with a sleek 6 pt interactive glass seam (`SplitSeamView`), instant swap (`⌃⌥X`), ratio cycling, and automatic
// restore on exit or when either tile closes/moves out.
import AppKit

enum SplitRatio: CGFloat, CaseIterable {
    case even = 0.50
    case wideLeft = 0.65
    case wideRight = 0.35

    var label: String {
        switch self {
        case .even: "50 / 50"
        case .wideLeft: "65 / 35"
        case .wideRight: "35 / 65"
        }
    }
    func next() -> SplitRatio {
        let all = SplitRatio.allCases
        let i = all.firstIndex(of: self) ?? 0
        return all[(i + 1) % all.count]
    }
}

struct SplitPair: Equatable {
    var left: CGWindowID
    var right: CGWindowID
    var leftWas: CGSize
    var rightWas: CGSize
    var leftPos: CGPoint
    var rightPos: CGPoint
    var leftZoom: CGFloat
    var rightZoom: CGFloat
    var ratio: SplitRatio
    let returnCam: Camera
}

/// Interactive 6 pt center glass seam between the two split tiles with a centered hover handle supporting
/// click-to-cycle ratio and horizontal drag-to-snap between `35/65`, `50/50`, and `65/35`.
final class SplitSeamView: NSView {
    static let seamWidth: CGFloat = 6
    static let viewWidth: CGFloat = 136
    var onRatioChange: ((SplitRatio) -> Void)?
    var onSwap: (() -> Void)?
    var onExit: (() -> Void)?

    private let bar = CALayer()
    private let grip = CALayer()
    private let pill = NSView()
    private let ratioBtn = Press()
    private let swapBtn = Press()
    private let exitBtn = Press()
    private var hovering = false
    private var dragging = false
    private var dragStartX: CGFloat = 0
    private var ratio: SplitRatio = .even

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer!.zPosition = 5
        let light = Settings.shared.theme.light
        let ink = Settings.shared.theme.ink
        bar.backgroundColor = (light ? NSColor(white: 0.92, alpha: 0.85) : NSColor(white: 0.04, alpha: 0.92)).cgColor
        layer!.addSublayer(bar)

        grip.cornerRadius = 1.5
        grip.backgroundColor = ink.withAlphaComponent(0.36).cgColor
        layer!.addSublayer(grip)

        pill.wantsLayer = true
        pill.layer!.cornerRadius = 15
        pill.layer!.cornerCurve = .continuous
        pill.layer!.backgroundColor =
            (light ? NSColor(white: 0.98, alpha: 0.94) : NSColor(white: 0.13, alpha: 0.94)).cgColor
        pill.layer!.borderWidth = Tokens.hairline
        pill.layer!.borderColor = ink.withAlphaComponent(light ? 0.14 : 0.18).cgColor
        pill.layer!.shadowColor = NSColor.black.cgColor
        pill.layer!.shadowOpacity = light ? 0.16 : 0.42
        pill.layer!.shadowRadius = 10
        pill.layer!.shadowOffset = CGSize(width: 0, height: -2)
        pill.alphaValue = 0
        pill.isHidden = true

        ratioBtn.isBordered = false
        ratioBtn.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        ratioBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        ratioBtn.press = true
        ratioBtn.hoverInk = ink
        ratioBtn.wantsLayer = true
        ratioBtn.target = ratioBtn
        ratioBtn.action = #selector(Press.fire)
        ratioBtn.act = { [weak self] in self?.cycleTapped() }
        pill.addSubview(ratioBtn)

        swapBtn.isBordered = false
        swapBtn.imagePosition = .imageOnly
        swapBtn.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "Swap pair")?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        swapBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        swapBtn.press = true
        swapBtn.hoverInk = ink
        swapBtn.wantsLayer = true
        swapBtn.target = swapBtn
        swapBtn.action = #selector(Press.fire)
        swapBtn.act = { [weak self] in self?.swapTapped() }
        pill.addSubview(swapBtn)

        exitBtn.isBordered = false
        exitBtn.imagePosition = .imageOnly
        exitBtn.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Exit Split Focus")?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        exitBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        exitBtn.press = true
        exitBtn.hoverInk = ink
        exitBtn.wantsLayer = true
        exitBtn.target = exitBtn
        exitBtn.action = #selector(Press.fire)
        exitBtn.act = { [weak self] in self?.exitTapped() }
        pill.addSubview(exitBtn)

        addSubview(pill)
        setRatio(.even)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    override func hitTest(_ p: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.01 else { return nil }
        let local = convert(p, from: superview)
        if !pill.isHidden, pill.alphaValue > 0.1, pill.frame.contains(local) {
            return pill.hitTest(local)
        }
        let strip = NSRect(x: bounds.midX - 11, y: 0, width: 22, height: bounds.height)
        return strip.contains(local) ? self : nil
    }
    /// Active hit zone in `superview` coordinates so transparent side wings never steal tile clicks.
    func activeHitRect(in view: NSView) -> CGRect {
        let strip = NSRect(x: bounds.midX - 11, y: 0, width: 22, height: bounds.height)
        let r = (!pill.isHidden && pill.alphaValue > 0.1) ? strip.union(pill.frame) : strip
        return convert(r, to: view)
    }

    func paintTheme() {
        let light = Settings.shared.theme.light
        let ink = Settings.shared.theme.ink
        bar.backgroundColor = (light ? NSColor(white: 0.92, alpha: 0.85) : NSColor(white: 0.04, alpha: 0.92)).cgColor
        grip.backgroundColor = ink.withAlphaComponent(hovering || dragging ? 0.72 : 0.36).cgColor
        pill.layer?.backgroundColor =
            (light ? NSColor(white: 0.98, alpha: 0.94) : NSColor(white: 0.13, alpha: 0.94)).cgColor
        pill.layer?.borderColor = ink.withAlphaComponent(light ? 0.14 : 0.18).cgColor
        pill.layer?.shadowOpacity = light ? 0.16 : 0.42
        ratioBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        ratioBtn.hoverInk = ink
        swapBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        swapBtn.hoverInk = ink
        exitBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        exitBtn.hoverInk = ink
        setRatio(ratio)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        let strip = NSRect(x: bounds.midX - 14, y: 0, width: 28, height: bounds.height)
        let zone = (!pill.isHidden && pill.alphaValue > 0.05) ? strip.union(pill.frame) : strip
        addTrackingArea(
            NSTrackingArea(
                rect: zone, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with e: NSEvent) {
        hovering = true
        updateChrome()
    }
    override func mouseExited(with e: NSEvent) {
        hovering = false
        if !dragging { updateChrome() }
    }
    override func mouseDown(with e: NSEvent) {
        dragging = true
        dragStartX = e.locationInWindow.x
        haptic(.press)
    }
    override func mouseDragged(with e: NSEvent) {
        guard dragging, let sv = superview, sv.bounds.width > 1 else { return }
        let x = e.locationInWindow.x
        let frac = x / sv.bounds.width
        let snapped: SplitRatio = frac < 0.425 ? .wideRight : frac > 0.575 ? .wideLeft : .even
        if snapped != ratio {
            ratio = snapped
            haptic(.snap)
            onRatioChange?(snapped)
        }
    }
    override func mouseUp(with e: NSEvent) {
        let moved = abs(e.locationInWindow.x - dragStartX)
        dragging = false
        if moved < 4 {
            let next = ratio.next()
            ratio = next
            haptic(.snap)
            onRatioChange?(next)
        }
        updateChrome()
    }

    @objc private func cycleTapped() {
        let next = ratio.next()
        ratio = next
        haptic(.snap)
        onRatioChange?(next)
    }
    @objc private func swapTapped() {
        haptic(.change)
        onSwap?()
    }
    @objc private func exitTapped() {
        haptic(.press)
        onExit?()
    }

    func setRatio(_ r: SplitRatio) {
        ratio = r
        ratioBtn.attributedTitle = NSAttributedString(
            string: r.label,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: Settings.shared.theme.ink.withAlphaComponent(Tokens.inkPrimary),
            ])
        relayout()
    }

    override func layout() {
        super.layout()
        relayout()
    }
    func relayout() {
        let sw = SplitSeamView.seamWidth
        bar.frame = CGRect(x: bounds.midX - sw / 2, y: 0, width: sw, height: bounds.height)
        grip.frame = CGRect(x: bounds.midX - 1.5, y: (bounds.height - 44) / 2, width: 3, height: 44)
        let pw: CGFloat = 122
        let ph: CGFloat = 30
        pill.frame = NSRect(x: (bounds.width - pw) / 2, y: bounds.midY - ph / 2, width: pw, height: ph)
        ratioBtn.frame = NSRect(x: 6, y: 3, width: 60, height: 24)
        swapBtn.frame = NSRect(x: 68, y: 3, width: 24, height: 24)
        exitBtn.frame = NSRect(x: 94, y: 3, width: 24, height: 24)
    }

    private func updateChrome() {
        let show = hovering || dragging
        if show { pill.isHidden = false }
        updateTrackingAreas()
        grip.backgroundColor = Settings.shared.theme.ink.withAlphaComponent(show ? 0.72 : 0.36).cgColor
        NSAnimationContext.runAnimationGroup({
            $0.duration = show ? Tokens.hoverIn : Tokens.hoverOut
            $0.timingFunction = easeOut
            pill.animator().alphaValue = show ? 1 : 0
        }) { [weak self] in
            guard let self, !self.hovering, !self.dragging else { return }
            self.pill.isHidden = true
            self.updateTrackingAreas()
        }
    }
}

extension CanvasView {
    /// Picks the two tiles for Split-View Pair Focus: explicit pair, else 2 selected, else top 2 in focused stack,
    /// else focused tile + most recently used other staged tile.
    func resolveSplitCandidates() -> (Tile, Tile)? {
        if chosen.count == 2 {
            let pair = chosen.compactMap { tiles[$0] }.sorted { $0.layer.position.x < $1.layer.position.x }
            if pair.count == 2 { return (pair[0], pair[1]) }
        }
        if let f = focus, let p = pile(f), p.count >= 2 {
            return (p[0], p[1])
        }
        let staged = ordered.filter { $0.staged }
        guard staged.count >= 2 else { return nil }
        if let f = focus, staged.contains(where: { $0 === f }),
            let other = staged.filter({ $0 !== f }).max(by: { $0.used < $1.used })
        {
            return (f, other)
        }
        let byRecent = staged.sorted { $0.used > $1.used }
        return (byRecent[0], byRecent[1])
    }

    /// Enters or exits Split-View Pair Focus (`⌃⌥D`).
    func focusSplitPair(_ ratio: SplitRatio = .even) {
        if splitPair != nil {
            endSplitPair()
            return
        }
        guard let (a, b) = resolveSplitCandidates() else {
            return showToast("Need at least two open windows for Split Focus")
        }
        guard page?.id != a.id, page?.id != b.id else {
            return showToast(Copy.Toast.pageStays)
        }
        guard free(.positions), free(.sizes), free(.view) else { return }
        endRename(commit: true)
        hideNearShade()
        if full != nil { endFull() }
        if fan != nil { gather(follow: false) }
        if isUnder(a) { bringTop(a) }
        if isUnder(b) { bringTop(b) }
        if let f = fitted.removeValue(forKey: a.id) { setSize(a, zoom: f.own, centre: a.layer.position) }
        if let f = fitted.removeValue(forKey: b.id) { setSize(b, zoom: f.own, centre: b.layer.position) }
        if !chosen.isEmpty { choose([]) }
        leaveTile()
        let savedCam = fly?.to ?? cam
        let pair = SplitPair(
            left: a.id, right: b.id,
            leftWas: a.want ?? a.size, rightWas: b.want ?? b.size,
            leftPos: a.layer.position, rightPos: b.layer.position,
            leftZoom: ownZoom(a), rightZoom: ownZoom(b),
            ratio: ratio, returnCam: savedCam)
        splitPair = pair
        focus = a
        raise(a)
        raise(b)
        layoutSplitPair(pair, animated: true)
        solid(true)
        fadeBars()
        haptic(.snap)
        log("split: enter \(a.id) | \(b.id) ratio=\(ratio.label)")
    }

    func setSplitRatio(_ ratio: SplitRatio) {
        guard var pair = splitPair else { return }
        pair.ratio = ratio
        splitPair = pair
        layoutSplitPair(pair, animated: true)
    }

    func cycleSplitRatio() {
        guard let pair = splitPair else { return }
        setSplitRatio(pair.ratio.next())
    }

    func swapSplitPair() {
        guard var pair = splitPair else { return }
        swap(&pair.left, &pair.right)
        swap(&pair.leftWas, &pair.rightWas)
        swap(&pair.leftPos, &pair.rightPos)
        swap(&pair.leftZoom, &pair.rightZoom)
        splitPair = pair
        layoutSplitPair(pair, animated: true)
        haptic(.change)
        log("split: swapped \(pair.left) | \(pair.right)")
    }

    func endSplitPair(animated: Bool = true) {
        guard let pair = splitPair else { return }
        splitPair = nil
        splitSeam?.removeFromSuperview()
        splitSeam = nil
        solid(false)
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || calm)
        if let lt = tiles[pair.left] {
            dropHold(lt)
            lt.strip.isHidden = isUnder(lt)
            sizeLanded(lt, pair.leftWas, immediate: true)
            setSize(lt, zoom: pair.leftZoom, centre: pair.leftPos, moving: false)
        }
        if let rt = tiles[pair.right] {
            dropHold(rt)
            rt.strip.isHidden = isUnder(rt)
            sizeLanded(rt, pair.rightWas, immediate: true)
            setSize(rt, zoom: pair.rightZoom, centre: pair.rightPos, moving: false)
        }
        CATransaction.commit()
        if animated {
            glide(to: pair.returnCam)
        } else {
            cam = pair.returnCam
            apply()
        }
        layoutMap()
        fadeBars()
        log("split: exit")
    }

    func layoutSplitPair(_ pair: SplitPair, animated: Bool) {
        guard let lt = tiles[pair.left], let rt = tiles[pair.right] else {
            endSplitPair(animated: false)
            return
        }
        let gap = SplitSeamView.seamWidth
        let totalW = max(200, bounds.width)
        let totalH = max(200, bounds.height)
        let leftW = ((totalW - gap) * pair.ratio.rawValue).rounded()
        let rightW = max(80, totalW - gap - leftW)
        let worldOrigin = CGPoint(x: 0, y: 0)
        let leftSize = CGSize(width: leftW, height: totalH)
        let rightSize = CGSize(width: rightW, height: totalH)
        let leftCentre = CGPoint(x: worldOrigin.x + leftW / 2, y: worldOrigin.y + totalH / 2)
        let rightCentre = CGPoint(x: worldOrigin.x + leftW + gap + rightW / 2, y: worldOrigin.y + totalH / 2)

        // The window's size comes with the first picture of that size (takeSize). Until then each half shows the old
        // picture cut to fit, not stretched (holdPart).
        dropHold(lt)
        dropHold(rt)
        sizeLanded(lt, leftSize, immediate: true)
        sizeLanded(rt, rightSize, immediate: true)
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || calm)
        CATransaction.setAnimationDuration(0.22)
        CATransaction.setAnimationTimingFunction(easeOut)
        lt.layer.isHidden = false
        lt.shadow.isHidden = false
        lt.strip.isHidden = true
        lt.tilt = 0
        lt.layer.transform = CATransform3DIdentity
        lt.shadow.transform = CATransform3DIdentity
        rt.layer.isHidden = false
        rt.shadow.isHidden = false
        rt.strip.isHidden = true
        rt.tilt = 0
        rt.layer.transform = CATransform3DIdentity
        rt.shadow.transform = CATransform3DIdentity
        setSize(lt, zoom: 1, centre: leftCentre, moving: animated)
        setSize(rt, zoom: 1, centre: rightCentre, moving: animated)
        CATransaction.commit()
        holdPart(lt, leftSize)
        holdPart(rt, rightSize)

        var c = Camera(scale: 1, offset: .zero)
        c.offset = CGPoint(x: 0, y: 0)
        cam = c
        fly = nil
        apply()

        let seamX = leftW - (SplitSeamView.viewWidth - gap) / 2
        let seam =
            splitSeam
            ?? {
                let s = SplitSeamView(frame: NSRect(x: seamX, y: 0, width: SplitSeamView.viewWidth, height: totalH))
                s.onRatioChange = { [weak self] r in self?.setSplitRatio(r) }
                s.onSwap = { [weak self] in self?.swapSplitPair() }
                s.onExit = { [weak self] in self?.endSplitPair() }
                addSubview(s)
                splitSeam = s
                return s
            }()
        seam.frame = NSRect(x: seamX, y: 0, width: SplitSeamView.viewWidth, height: totalH)
        seam.setRatio(pair.ratio)
        seam.isHidden = false
        layoutRing()
    }
}
