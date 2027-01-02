// WipeCompare: side-by-side curtain comparison of two tiles AND Option-hover Quick Peek for Overview tiles.
// Both features bind directly to existing tile layer.contents (0 extra SCStreams, 0 live blur, 0 idle timers).
import AppKit
import ScreenCaptureKit

/// Pure state & geometry for the Live Wipe Compare curtain divider (no slider underneath).
struct WipeCompareState: Equatable {
    static let minRatio: CGFloat = 0.02
    static let maxRatio: CGFloat = 0.98
    static let snapPoints: CGFloat = 6
    static let arrowStep: CGFloat = 0.05
    static let shiftArrowStep: CGFloat = 0.10

    var leftID: CGWindowID
    var rightID: CGWindowID
    var ratio: CGFloat = 0.50

    static func clampRatio(_ r: CGFloat) -> CGFloat {
        guard r.isFinite else { return 0.50 }
        return min(max(r, minRatio), maxRatio)
    }

    /// Maps a pointer X coordinate inside a view of width `w` to a clamped curtain ratio,
    /// applying a magnetic detent at 50% within `±snapPoints` points unless disabled (e.g. Command held).
    static func ratio(forX x: CGFloat, inWidth w: CGFloat, snap: Bool = true) -> (ratio: CGFloat, snapped: Bool) {
        guard w > 1 else { return (0.50, true) }
        if snap, abs(x - w * 0.5) <= snapPoints { return (0.50, true) }
        return (clampRatio(x / w), false)
    }

    mutating func nudge(by delta: CGFloat) {
        ratio = Self.clampRatio(ratio + delta)
    }

    mutating func swap() {
        let tmp = leftID
        leftID = rightID
        rightID = tmp
    }
}

/// Pure eligibility and geometry policy for Option-hover Quick Peek in zoomed-out Overview.
enum QuickPeekPolicy {
    static let maxOverviewZoom: CGFloat = 0.65

    /// Strictly gates Quick Peek so it never interferes with active focus, split, page-full, Tab Drawer,
    /// zone drags, PiP Option-drag, modals, or drags.
    static func isEligible(
        optionHeld: Bool,
        camScale: CGFloat,
        insideActive: Bool,
        overMini: Bool,
        dragging: Bool,
        modalOpen: Bool,
        renaming: Bool,
        wipeActive: Bool,
        cutoutCropActive: Bool,
        tileExists: Bool,
        tileConcealed: Bool,
        fullActive: Bool = false,
        splitActive: Bool = false,
        pageActive: Bool = false,
        tabDrawerOpen: Bool = false,
        zoneDragging: Bool = false
    ) -> Bool {
        optionHeld
            && camScale < maxOverviewZoom
            && !insideActive
            && !overMini
            && !dragging
            && !modalOpen
            && !renaming
            && !wipeActive
            && !cutoutCropActive
            && !fullActive
            && !splitActive
            && !pageActive
            && !tabDrawerOpen
            && !zoneDragging
            && tileExists
            && !tileConcealed
    }

    /// True only when Option is held without Control, Command, or Shift so `⌃⌥` / `⌘⌥` shortcuts never wake Quick Peek.
    static func isPureOptionHeld(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.option, .control, .command, .shift]) == .option
    }

    /// True aspect ratio of the visible portion of a tile's picture (`tile.size` scaled by `contentsRect`).
    static func pictureAspect(tileSize: CGSize, contentsRect: CGRect) -> CGFloat {
        let rw = contentsRect.width.isFinite && contentsRect.width > 0.01 ? contentsRect.width : 1
        let rh = contentsRect.height.isFinite && contentsRect.height > 0.01 ? contentsRect.height : 1
        let w = max(1, tileSize.width * rw)
        let h = max(1, tileSize.height * rh)
        return w / h
    }

    /// Computes a clamped preview card rect centered on `tileScreenRect`, preserving exact picture aspect ratio
    /// even when constrained by narrow or short viewports.
    static func previewFrame(
        for tileScreenRect: CGRect, tileAspect: CGFloat, in bounds: CGRect, inset: CGFloat = 24
    ) -> CGRect {
        let safeBounds = bounds.insetBy(dx: inset, dy: inset)
        guard safeBounds.width > 80, safeBounds.height > 80 else { return bounds }
        let aspect = max(0.2, min(tileAspect.isFinite && tileAspect > 0 ? tileAspect : 1.5, 8.0))
        let maxW = safeBounds.width * 0.62
        let maxH = max(1, safeBounds.height - 32)  // room for top micro-strip
        var w = min(max(tileScreenRect.width * 1.85, 520), maxW)
        var h = w / aspect
        if h > maxH {
            h = maxH
            w = h * aspect
        }
        if w > safeBounds.width {
            w = safeBounds.width
            h = w / aspect
        }
        var x = tileScreenRect.midX - w / 2
        var y = tileScreenRect.midY - h / 2
        x = min(max(x, safeBounds.minX), max(safeBounds.minX, safeBounds.maxX - w))
        y = min(max(y, safeBounds.minY), max(safeBounds.minY, safeBounds.maxY - h - 28))
        return CGRect(x: x.rounded(), y: y.rounded(), width: max(1, w.rounded()), height: max(1, h.rounded()))
    }
}

/// Full-viewport live wipe comparison overlay with a direct 1:1 draggable curtain divider.
/// No slider underneath; arrow keys nudge ±5%, Shift+Arrow nudges ±10%, Escape exits.
final class WipeCompareOverlay: NSView {
    var state: WipeCompareState
    var onSwap: (() -> Void)?
    var onExit: (() -> Void)?

    private let rightLayer = CALayer()
    private let leftLayer = CALayer()
    private let leftMask = CALayer()
    private let edgeShadow = CALayer()
    private let dividerLine = CALayer()
    private let handle = NSView()
    private let handleIcon = NSImageView()
    private let leftPill = NSView()
    private let leftLabel = NSTextField(labelWithString: "")
    private let rightPill = NSView()
    private let rightLabel = NSTextField(labelWithString: "")
    private let controlPill = NSView()
    private let pctBtn = Press()
    private let swapBtn = Press()
    private let closeBtn = Press()
    private var dragging = false
    private var lastSnapped = true

    #if HOOKS
        var testControlPillFrame: CGRect { controlPill.frame }
        var testLeftPillFrame: CGRect { leftPill.frame }
        var testPctButton: Press { pctBtn }
        var testRatio: CGFloat { state.ratio }
        var testPctText: String { pctBtn.title }
        var testMaskWidth: CGFloat { leftMask.frame.width }
        var testDividerMidX: CGFloat { dividerLine.frame.midX }
        var testEdgeShadowMidX: CGFloat { edgeShadow.frame.midX }
        var testHandleMidX: CGFloat { handle.frame.midX }
        var testDividerActions: [String: CAAction]? { dividerLine.actions }
        var testEdgeShadowActions: [String: CAAction]? { edgeShadow.actions }
        var testMaskActions: [String: CAAction]? { leftMask.actions }
        var testHandleActions: [String: CAAction]? { handle.layer?.actions }
        var testActiveDragAnimCount: Int {
            [leftMask, dividerLine, edgeShadow, leftLayer, rightLayer].reduce(0) {
                $0 + ($1.animationKeys()?.count ?? 0)
            }
        }
        var testLeftTitle: String { leftLabel.stringValue }
        var testRightTitle: String { rightLabel.stringValue }
        var testLeftContents: Any? { leftLayer.contents }
    #endif

    init(frame: CGRect, state: WipeCompareState, leftTitle: String, rightTitle: String) {
        self.state = state
        super.init(frame: frame)
        wantsLayer = true
        layer!.zPosition = 50
        layer!.masksToBounds = true

        rightLayer.contentsGravity = .resizeAspect
        rightLayer.minificationFilter = .linear
        rightLayer.magnificationFilter = .linear
        rightLayer.actions = Chrome.still("frame", "contents", "contentsRect")
        layer!.addSublayer(rightLayer)

        leftLayer.contentsGravity = .resizeAspect
        leftLayer.minificationFilter = .linear
        leftLayer.magnificationFilter = .linear
        leftLayer.actions = Chrome.still("frame", "contents", "contentsRect")
        leftMask.backgroundColor = NSColor.black.cgColor
        leftMask.actions = Chrome.still("frame", "bounds", "position")
        leftLayer.mask = leftMask
        layer!.addSublayer(leftLayer)

        edgeShadow.backgroundColor = NSColor(white: 0, alpha: 0.35).cgColor
        edgeShadow.actions = Chrome.still("frame")
        layer!.addSublayer(edgeShadow)

        dividerLine.actions = Chrome.still("frame", "backgroundColor")
        layer!.addSublayer(dividerLine)

        handle.wantsLayer = true
        handle.layer!.actions = Chrome.still(
            "frame", "position", "bounds", "backgroundColor", "borderColor", "borderWidth")
        handle.layer!.cornerRadius = 16
        handle.layer!.cornerCurve = .continuous
        handle.layer!.borderWidth = 1
        handleIcon.image = NSImage(
            systemSymbolName: "chevron.left.chevron.right", accessibilityDescription: "Drag to compare")
        handleIcon.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        handleIcon.imageScaling = .scaleProportionallyDown
        handle.addSubview(handleIcon)
        addSubview(handle)

        for (pill, label, text) in [(leftPill, leftLabel, leftTitle), (rightPill, rightLabel, rightTitle)] {
            pill.wantsLayer = true
            pill.layer!.cornerRadius = 12
            pill.layer!.cornerCurve = .continuous
            pill.layer!.borderWidth = Tokens.hairline
            label.font = Tokens.font((11.5, .medium, 0))
            label.lineBreakMode = .byTruncatingTail
            label.stringValue = text
            pill.addSubview(label)
            addSubview(pill)
        }

        controlPill.wantsLayer = true
        controlPill.layer!.cornerRadius = 14
        controlPill.layer!.cornerCurve = .continuous
        controlPill.layer!.borderWidth = Tokens.hairline
        pctBtn.isBordered = false
        pctBtn.font = Tokens.font((11.5, .semibold, 0))
        pctBtn.alignment = .center
        pctBtn.press = true
        pctBtn.wantsLayer = true
        pctBtn.title = "50%"
        pctBtn.toolTip = "Reset 50% (Space)"
        pctBtn.setAccessibilityRole(.button)
        pctBtn.setAccessibilityLabel("Reset split to 50%")
        pctBtn.target = pctBtn
        pctBtn.action = #selector(Press.fire)
        pctBtn.act = { [weak self] in
            self?.setRatio(0.50, animated: true)
            haptic(.snap)
        }
        controlPill.addSubview(pctBtn)

        swapBtn.isBordered = false
        swapBtn.imagePosition = .imageOnly
        swapBtn.press = true
        swapBtn.wantsLayer = true
        swapBtn.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        swapBtn.dress("arrow.left.arrow.right", "Swap sides")
        swapBtn.target = swapBtn
        swapBtn.action = #selector(Press.fire)
        swapBtn.act = { [weak self] in
            self?.state.swap()
            self?.onSwap?()
            haptic(.change)
        }
        controlPill.addSubview(swapBtn)

        closeBtn.isBordered = false
        closeBtn.imagePosition = .imageOnly
        closeBtn.press = true
        closeBtn.wantsLayer = true
        closeBtn.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
        closeBtn.dress("xmark", "Exit compare")
        closeBtn.target = closeBtn
        closeBtn.action = #selector(Press.fire)
        closeBtn.act = { [weak self] in self?.onExit?() }
        controlPill.addSubview(closeBtn)
        addSubview(controlPill)

        restyle(Settings.shared.theme)
        layoutCurtain()
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        )
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(
            "Wipe compare. Left and right arrows move the divider, Space, R, or 0 resets to 50%, S swaps sides, Escape exits."
        )
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        layoutCurtain()
    }

    func updateSources(
        leftContents: Any?, leftContentsRect: CGRect, leftTitle: String,
        rightContents: Any?, rightContentsRect: CGRect, rightTitle: String
    ) {
        leftLayer.contents = leftContents
        leftLayer.contentsRect = leftContentsRect
        rightLayer.contents = rightContents
        rightLayer.contentsRect = rightContentsRect
        if leftLabel.stringValue != leftTitle || rightLabel.stringValue != rightTitle {
            leftLabel.stringValue = leftTitle
            rightLabel.stringValue = rightTitle
            layoutLabels()
        }
    }

    func restyle(_ theme: Theme) {
        let light = theme.light
        let ink = theme.ink
        let accent = Tokens.accent.cgColor
        let bg = Tokens.hudFill(light: light)
        let border = ink.withAlphaComponent(highContrast ? 0.5 : (light ? 0.14 : 0.18)).cgColor

        layer?.backgroundColor = theme.base.cgColor
        dividerLine.backgroundColor = accent
        handle.layer?.backgroundColor = bg.cgColor
        handle.layer?.borderColor = accent
        handle.layer?.borderWidth = highContrast ? 2.0 : 1.0
        handleIcon.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)

        for pill in [leftPill, rightPill, controlPill] {
            pill.layer?.backgroundColor = bg.cgColor
            pill.layer?.borderColor = border
            pill.layer?.borderWidth = highContrast ? 1.0 : Tokens.hairline
        }
        leftLabel.textColor = ink.withAlphaComponent(Tokens.inkPrimary)
        rightLabel.textColor = ink.withAlphaComponent(Tokens.inkPrimary)
        pctBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        pctBtn.hoverInk = ink
        swapBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        swapBtn.hoverInk = ink
        closeBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        closeBtn.hoverInk = ink
    }

    private func layoutCurtain() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = bounds.width
        let h = bounds.height
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if leftLayer.contentsScale != scale { leftLayer.contentsScale = scale }
        if rightLayer.contentsScale != scale { rightLayer.contentsScale = scale }
        leftLayer.frame = bounds
        rightLayer.frame = bounds
        let curtainX = (w * state.ratio).rounded()
        leftMask.frame = CGRect(x: 0, y: 0, width: curtainX, height: h)
        let lineW: CGFloat = highContrast ? 2.5 : 2.0
        edgeShadow.frame = CGRect(x: curtainX - lineW / 2 - 1, y: 0, width: lineW + 2, height: h)
        dividerLine.frame = CGRect(x: curtainX - lineW / 2, y: 0, width: lineW, height: h)
        handle.frame = NSRect(x: curtainX - 16, y: (h - 44) / 2, width: 32, height: 44)
        handleIcon.frame = NSRect(x: 6, y: 12, width: 20, height: 20)
        pctBtn.title = "\(Int((state.ratio * 100).rounded()))%"
        layoutLabels()
        CATransaction.commit()
    }

    private func layoutLabels() {
        let topClear = ((superview as? CanvasView)?.focusHeadBarTopOffset ?? 0) + 8
        let maxW = min(220, max(90, bounds.width * 0.28))
        for (pill, label, isLeft) in [(leftPill, leftLabel, true), (rightPill, rightLabel, false)] {
            let tw = (label.stringValue as NSString).size(withAttributes: [.font: label.font!]).width.rounded(.up)
            let pw = min(maxW, max(64, tw + 20))
            let px = isLeft ? 12 : bounds.width - pw - 12
            pill.frame = NSRect(
                x: px.rounded(), y: max(12, (bounds.height - topClear - 24).rounded()), width: pw, height: 24)
            label.frame = NSRect(x: 10, y: 4, width: pw - 20, height: 16)
        }
        let cw: CGFloat = 104
        controlPill.frame = NSRect(
            x: ((bounds.width - cw) / 2).rounded(),
            y: max(12, (bounds.height - topClear - 28).rounded()), width: cw, height: 28)
        pctBtn.frame = NSRect(x: 6, y: 3, width: 42, height: 22)
        swapBtn.frame = NSRect(x: 52, y: 3, width: 22, height: 22)
        closeBtn.frame = NSRect(x: 76, y: 3, width: 22, height: 22)
    }

    private func updateLabelVisibility(for pointer: CGPoint) {
        for pill in [leftPill, rightPill] {
            let near = pill.frame.insetBy(dx: -40, dy: -40).contains(pointer)
            let targetAlpha: CGFloat = near ? 0 : 1
            if abs(pill.alphaValue - targetAlpha) > 0.01 {
                NSAnimationContext.runAnimationGroup {
                    $0.duration = Tokens.time(0.12)
                    $0.timingFunction = easeOut
                    pill.animator().alphaValue = targetAlpha
                }
            }
        }
    }

    override func mouseMoved(with e: NSEvent) {
        updateLabelVisibility(for: convert(e.locationInWindow, from: nil))
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let curtainX = bounds.width * state.ratio
        if e.clickCount == 2, abs(p.x - curtainX) <= 28 {
            setRatio(0.50, animated: true)
            haptic(.snap)
            return
        }
        guard abs(p.x - curtainX) <= 28 || handle.frame.insetBy(dx: -8, dy: -8).contains(p) else { return }
        leftMask.removeAnimation(forKey: "snapW")
        leftMask.removeAnimation(forKey: "snapX")
        dividerLine.removeAnimation(forKey: "snapX")
        edgeShadow.removeAnimation(forKey: "snapX")
        handle.layer?.removeAnimation(forKey: "snapX")
        dragging = true
        lastSnapped = abs(state.ratio - 0.50) < 0.001
        updateRatio(forX: p.x, snap: !e.modifierFlags.contains(.command))
    }

    func cancelDrag() {
        dragging = false
    }

    override func mouseDragged(with e: NSEvent) {
        guard dragging else { return }
        let p = convert(e.locationInWindow, from: nil)
        updateRatio(forX: p.x, snap: !e.modifierFlags.contains(.command))
    }

    override func mouseUp(with e: NSEvent) {
        dragging = false
    }

    override func keyDown(with e: NSEvent) {
        if !handleKey(e) { super.keyDown(with: e) }
    }

    func handleKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let step = mods.contains(.shift) ? WipeCompareState.shiftArrowStep : WipeCompareState.arrowStep
        switch e.keyCode {
        case 123:  // Left arrow
            state.nudge(by: -step)
            layoutCurtain()
            return true
        case 124:  // Right arrow
            state.nudge(by: step)
            layoutCurtain()
            return true
        case 49, 15, 29:  // Space, R, 0
            guard mods.isDisjoint(with: [.command, .control, .option]) else { return false }
            setRatio(0.50, animated: true)
            haptic(.snap)
            return true
        case 1:  // S
            guard mods.isDisjoint(with: [.command, .control, .option]) else { return false }
            state.swap()
            onSwap?()
            haptic(.change)
            return true
        case 53:  // Escape
            onExit?()
            return true
        default:
            return false
        }
    }

    func updateRatio(forX x: CGFloat, snap: Bool) {
        let result = WipeCompareState.ratio(forX: x, inWidth: bounds.width, snap: snap)
        state.ratio = result.ratio
        if result.snapped, !lastSnapped { haptic(.snap) }
        lastSnapped = result.snapped
        layoutCurtain()
    }

    func setRatio(_ ratio: CGFloat, animated: Bool) {
        let clamped = WipeCompareState.clampRatio(ratio)
        state.ratio = clamped
        guard animated, !calm else {
            layoutCurtain()
            return
        }
        let targetX = (bounds.width * clamped).rounded()
        let prevX = leftMask.frame.width
        let prevMaskPosX = leftMask.position.x
        let prevLinePosX = dividerLine.position.x
        let prevShadowPosX = edgeShadow.position.x
        let prevHandlePosX = handle.layer?.position.x ?? handle.frame.origin.x
        layoutCurtain()
        let maskW = Tokens.spring("bounds.size.width", Tokens.snapRelease)
        maskW.fromValue = prevX
        maskW.toValue = targetX
        leftMask.add(maskW, forKey: "snapW")
        let maskP = Tokens.spring("position.x", Tokens.snapRelease)
        maskP.fromValue = prevMaskPosX
        maskP.toValue = leftMask.position.x
        leftMask.add(maskP, forKey: "snapX")
        let lineP = Tokens.spring("position.x", Tokens.snapRelease)
        lineP.fromValue = prevLinePosX
        lineP.toValue = dividerLine.position.x
        dividerLine.add(lineP, forKey: "snapX")
        let shadowP = Tokens.spring("position.x", Tokens.snapRelease)
        shadowP.fromValue = prevShadowPosX
        shadowP.toValue = edgeShadow.position.x
        edgeShadow.add(shadowP, forKey: "snapX")
        if let hl = handle.layer {
            let handleP = Tokens.spring("position.x", Tokens.snapRelease)
            handleP.fromValue = prevHandlePosX
            handleP.toValue = hl.position.x
            hl.add(handleP, forKey: "snapX")
        }
    }
}

/// Non-modal enlarged preview card popped when holding Option over a zoomed-out Overview tile.
/// Reuses the tile's existing IOSurface/layer.contents with zero extra streams and zero live blur.
final class QuickPeekOverlay: NSView {
    let tileID: CGWindowID
    var onJump: (() -> Void)?
    var onScroll: ((NSEvent) -> Void)?

    private let shadowLayer = CALayer()
    private let cardLayer = CALayer()
    private let strip = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "Click to open")

    #if HOOKS
        var testTitle: String { titleLabel.stringValue }
        var testHasContents: Bool { cardLayer.contents != nil }
    #endif

    init(frame: CGRect, tileID: CGWindowID, title: String) {
        self.tileID = tileID
        super.init(frame: frame)
        wantsLayer = true
        layer!.zPosition = 45

        shadowLayer.contents = Chrome.shadow
        shadowLayer.contentsScale = 2
        let sc = (Chrome.margin + Chrome.radius) / Chrome.side
        shadowLayer.contentsCenter = CGRect(x: sc, y: sc, width: 2 / Chrome.side, height: 2 / Chrome.side)
        shadowLayer.actions = Chrome.still("frame", "opacity", "hidden")
        layer!.addSublayer(shadowLayer)

        cardLayer.cornerRadius = Chrome.radius
        cardLayer.cornerCurve = .continuous
        cardLayer.masksToBounds = true
        cardLayer.contentsGravity = .resize
        cardLayer.minificationFilter = .linear
        cardLayer.magnificationFilter = .linear
        cardLayer.actions = Chrome.still("frame", "contents", "contentsRect", "borderColor", "borderWidth")
        layer!.addSublayer(cardLayer)

        strip.wantsLayer = true
        strip.layer!.cornerRadius = 12
        strip.layer!.cornerCurve = .continuous
        strip.layer!.borderWidth = Tokens.hairline
        titleLabel.font = Tokens.font((12, .medium, 0))
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.stringValue = title
        hintLabel.font = Tokens.font((11, .regular, 0))
        hintLabel.alignment = .right
        strip.addSubview(titleLabel)
        strip.addSubview(hintLabel)
        addSubview(strip)

        restyle(Settings.shared.theme)
        layoutParts()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Peeking \(title)")
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        layoutParts()
    }

    private func layoutParts() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if cardLayer.contentsScale != scale { cardLayer.contentsScale = scale }
        let cardFrame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 28))
        cardLayer.frame = cardFrame
        shadowLayer.frame = cardFrame.insetBy(dx: -Chrome.margin, dy: -Chrome.margin)
        strip.frame = NSRect(x: 0, y: cardFrame.maxY + 4, width: bounds.width, height: 24)
        let hintW = min(92, max(60, bounds.width * 0.4))
        let titleW = max(40, bounds.width - hintW - 24)
        titleLabel.frame = NSRect(x: 10, y: 4, width: titleW, height: 16)
        hintLabel.frame = NSRect(x: bounds.width - hintW - 10, y: 5, width: hintW, height: 14)
        CATransaction.commit()
    }

    func update(contents: Any?, contentsRect: CGRect, title: String) {
        cardLayer.contents = contents
        cardLayer.contentsRect = contentsRect
        if titleLabel.stringValue != title { titleLabel.stringValue = title }
    }

    func restyle(_ theme: Theme) {
        let light = theme.light
        let ink = theme.ink
        shadowLayer.isHidden = solidMaterials
        shadowLayer.opacity = light ? 0.28 : 0.65
        cardLayer.borderWidth = highContrast ? 2.5 : 1.5
        cardLayer.borderColor = Tokens.accent.cgColor
        strip.layer?.backgroundColor = Tokens.hudFill(light: light).cgColor
        strip.layer?.borderColor = ink.withAlphaComponent(highContrast ? 0.5 : (light ? 0.14 : 0.18)).cgColor
        strip.layer?.borderWidth = highContrast ? 1.0 : Tokens.hairline
        titleLabel.textColor = ink.withAlphaComponent(Tokens.inkPrimary)
        hintLabel.textColor = ink.withAlphaComponent(Tokens.inkTertiary)
    }

    override func mouseDown(with e: NSEvent) {
        onJump?()
    }

    override func scrollWheel(with e: NSEvent) {
        onScroll?(e)
    }
}

private final class WipePeekHost {
    var wipeOverlay: WipeCompareOverlay?
    weak var wipePriorResponder: NSResponder?
    var wipeOpenCam: Camera?
    var wipeOpenBoundsSize: CGSize = .zero
    var wipeOpenFullID: CGWindowID?
    var wipeOpenSplitPair: SplitPair?
    var wipeOpenPageID: CGWindowID?
    var wipeSharedImages: [CGWindowID: CGImage] = [:]
    var quickPeekSharedImage: (tileID: CGWindowID, image: CGImage)?
    var quickPeek: QuickPeekOverlay?
    var quickPeekOpenCam: Camera?
    var quickPeekOpenBoundsSize: CGSize = .zero
    var quickPeekPendingWork: DispatchWorkItem?
    var quickPeekPendingTileID: CGWindowID?
    var quickPeekSuppressedUntilOptionUp = false
    var spaceObserver: NSObjectProtocol?

    deinit {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }
}

private let wipePeekHosts = NSMapTable<CanvasView, WipePeekHost>.weakToStrongObjects()

private func wipePeekHost(for canvas: CanvasView) -> WipePeekHost {
    if let h = wipePeekHosts.object(forKey: canvas) { return h }
    let h = WipePeekHost()
    wipePeekHosts.setObject(h, forKey: canvas)
    return h
}

private func ensureWipePeekSpaceObserver(for canvas: CanvasView, host: WipePeekHost) {
    guard host.spaceObserver == nil else { return }
    host.spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { [weak canvas] _ in
        guard let canvas, canvas.window?.isOnActiveSpace == false else { return }
        canvas.dismissWipeCompare()
        canvas.dismissQuickPeek(animated: false)
    }
}

extension CanvasView {
    // MARK: Live Wipe Compare

    #if HOOKS
        func testSetWipeSharedImage(_ img: CGImage, for id: CGWindowID) {
            wipePeekHost(for: self).wipeSharedImages[id] = img
        }
        func testWipeSharedImage(for id: CGWindowID) -> CGImage? {
            wipePeekHost(for: self).wipeSharedImages[id]
        }
    #endif

    func startWipeCompare(left: Tile, right: Tile) {
        // Validate both targets before tearing down any existing overlays or popovers.
        guard left.id != right.id, tiles[left.id] === left, tiles[right.id] === right,
            !left.closing, !right.closing, !isConcealed(left), !isConcealed(right),
            left.paused != .concealed, right.paused != .concealed
        else { return }
        let rawResponder = window?.firstResponder
        let savedResponder: NSResponder? =
            if let tv = rawResponder as? NSTextView, tv.isFieldEditor, let owner = tv.delegate as? NSResponder {
                owner
            } else {
                rawResponder
            }
        if inside != nil { leaveTile(why: "wipe") }
        endRename(commit: true)
        closeNewWindowPopover(animated: false)
        if isCutoutCropActive { cancelCutoutCrop() }
        closeTabDrawer(animated: false, restoreFocus: false)
        hideFilterLensBar(reset: true)
        dismissWipeCompare()
        dismissQuickPeek(animated: false)
        if directTile === left { _ = left.clearDirectFeed() }
        if directTile === right { _ = right.clearDirectFeed() }
        let state = WipeCompareState(leftID: left.id, rightID: right.id, ratio: 0.50)
        let overlay = WipeCompareOverlay(
            frame: bounds, state: state,
            leftTitle: "Left \u{00B7} \(title(left, profile: false))",
            rightTitle: "Right \u{00B7} \(title(right, profile: false))")
        overlay.onSwap = { [weak self] in self?.syncWipeCompare() }
        overlay.onExit = { [weak self] in self?.dismissWipeCompare() }
        let host = wipePeekHost(for: self)
        ensureWipePeekSpaceObserver(for: self, host: host)
        host.wipePriorResponder = savedResponder
        host.wipeOpenCam = cam
        host.wipeOpenBoundsSize = bounds.size
        host.wipeOpenFullID = full?.id
        host.wipeOpenSplitPair = splitPair
        host.wipeOpenPageID = page?.id
        host.wipeOverlay = overlay
        host.wipeSharedImages.removeAll(keepingCapacity: true)
        addSubview(overlay)
        window?.makeFirstResponder(overlay)
        // Promote both compared tiles to full 1.0x Retina immediately (even from zoomed-out Overview)
        // and unlid either if previously suspended so Wipe Compare never stretches a blurry low-res buffer.
        // Never start a rogue SCStream on a paused (.shared) tile — grab a crisp 1.0x screenshot instead.
        let keepCovered = Set(lids.keys.filter { $0 != left.id && $0 != right.id })
        if keepCovered.count != lids.count { lid(keepCovered) }
        let wipeFPS = min(effectiveMaxHz, 30)
        for t in [left, right] {
            promoteTileForRetinaOverlay(t, fps: wipeFPS) { [weak self] img in
                guard let self else { return }
                let h = wipePeekHost(for: self)
                guard let ov = h.wipeOverlay, ov.state.leftID == t.id || ov.state.rightID == t.id else { return }
                h.wipeSharedImages[t.id] = img
                self.syncWipeCompare()
            }
        }
        updateLOD(force: true)
        wake()
        syncWipeCompare()
        syncFocusGrabber()
        haptic(.change)
    }

    /// Launches Wipe Compare directly from the active Split Focus pair if one is open.
    func startWipeCompareFromSplit() {
        guard let pair = splitPair, let l = tiles[pair.left], let r = tiles[pair.right] else { return }
        startWipeCompare(left: l, right: r)
    }

    func syncWipeCompare() {
        let host = wipePeekHost(for: self)
        guard let overlay = host.wipeOverlay else { return }
        let s = overlay.state
        guard let left = tiles[s.leftID], let right = tiles[s.rightID],
            !left.closing, !right.closing, !isConcealed(left), !isConcealed(right),
            left.paused != .concealed, right.paused != .concealed,
            full?.id == host.wipeOpenFullID,
            splitPair == host.wipeOpenSplitPair,
            page?.id == host.wipeOpenPageID
        else {
            dismissWipeCompare()
            return
        }
        if bounds.size != host.wipeOpenBoundsSize {
            host.wipeOpenBoundsSize = bounds.size
            host.wipeOpenCam = cam
        } else if let openCam = host.wipeOpenCam, !cam.near(openCam) {
            dismissWipeCompare()
            return
        }
        let fullRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        if left.paused != .shared { host.wipeSharedImages.removeValue(forKey: left.id) }
        if right.paused != .shared { host.wipeSharedImages.removeValue(forKey: right.id) }
        let (rawLeftSrc, rawLeftRect) = latestSurface(for: left)
        let (rawRightSrc, rawRightRect) = latestSurface(for: right)
        let leftSharedImg: CGImage? = left.paused == .shared ? host.wipeSharedImages[left.id] : nil
        let rightSharedImg: CGImage? = right.paused == .shared ? host.wipeSharedImages[right.id] : nil
        let leftSrc: Any? = leftSharedImg ?? rawLeftSrc
        let leftRect: CGRect = leftSharedImg != nil ? fullRect : rawLeftRect
        let rightSrc: Any? = rightSharedImg ?? rawRightSrc
        let rightRect: CGRect = rightSharedImg != nil ? fullRect : rawRightRect
        overlay.frame = bounds
        overlay.updateSources(
            leftContents: leftSrc, leftContentsRect: leftRect,
            leftTitle: "Left \u{00B7} \(title(left, profile: false))",
            rightContents: rightSrc, rightContentsRect: rightRect,
            rightTitle: "Right \u{00B7} \(title(right, profile: false))")
    }

    func dismissWipeCompare() {
        let host = wipePeekHost(for: self)
        guard let overlay = host.wipeOverlay else { return }
        let restoreTo = host.wipePriorResponder
        host.wipePriorResponder = nil
        host.wipeOpenCam = nil
        host.wipeOpenBoundsSize = .zero
        host.wipeOpenFullID = nil
        host.wipeOpenSplitPair = nil
        host.wipeOpenPageID = nil
        host.wipeOverlay = nil
        host.wipeSharedImages.removeAll(keepingCapacity: true)
        overlay.removeFromSuperview()
        updateLOD(force: true)
        wake()
        syncFocusGrabber()
        guard modal == nil, newWindowPopover == nil else { return }
        if let restoreTo,
            restoreTo !== overlay,
            let vResp = restoreTo as? NSView,
            vResp.window === window,
            !vResp.isDescendant(of: overlay),
            !vResp.isHiddenOrHasHiddenAncestor
        {
            window?.makeFirstResponder(vResp)
        } else {
            window?.makeFirstResponder(self)
        }
    }

    func handleWipeCompareKey(_ event: NSEvent) -> Bool {
        wipePeekHost(for: self).wipeOverlay?.handleKey(event) ?? false
    }

    func cancelWipeCompareDrag() {
        wipePeekHost(for: self).wipeOverlay?.cancelDrag()
    }

    var wipeCompareOverlay: WipeCompareOverlay? {
        wipePeekHost(for: self).wipeOverlay
    }

    func isInWipeCompare(_ id: CGWindowID) -> Bool {
        guard let s = wipePeekHost(for: self).wipeOverlay?.state else { return false }
        return s.leftID == id || s.rightID == id
    }

    // MARK: Option-Hover Quick Peek

    /// Evaluates whether Option-hover Quick Peek should show, update, or dismiss at `viewPoint`.
    /// Gates initial appearance behind a cancellable 90 ms hold (zero flash on Option-Tab / Option-drag).
    /// Zero idle timers; uses existing tile layer.contents directly.
    func updateQuickPeek(
        at viewPoint: CGPoint, optionHeld: Bool, holdDelay: Double = 0.09, rawOptionHeld: Bool? = nil
    ) {
        let host = wipePeekHost(for: self)
        if !(rawOptionHeld ?? optionHeld) { host.quickPeekSuppressedUntilOptionUp = false }
        if host.quickPeekSuppressedUntilOptionUp {
            dismissQuickPeek()
            return
        }
        let overMini = mini?.takesPointer(at: viewPoint) == true
        let (_, rawHitTile) = underPointer(viewPoint, ignoreQuickPeek: true)
        let hitTile: Tile? = {
            if let existing = host.quickPeek, let existingTile = tiles[existing.tileID],
                !existingTile.closing, existing.frame.contains(viewPoint)
            {
                return existingTile
            }
            return rawHitTile
        }()
        let eligible = QuickPeekPolicy.isEligible(
            optionHeld: optionHeld,
            camScale: cam.scale,
            insideActive: inside != nil,
            overMini: overMini,
            dragging: drag != nil || resizing != nil,
            modalOpen: modal != nil || newWindowPopover != nil,
            renaming: renaming != nil,
            wipeActive: host.wipeOverlay != nil,
            cutoutCropActive: isCutoutCropActive,
            tileExists: hitTile.map { !isHiddenCard($0) } ?? false,
            tileConcealed: hitTile.map { isConcealed($0) || $0.paused == .concealed } ?? true,
            fullActive: full != nil,
            splitActive: splitPair != nil,
            pageActive: page != nil,
            tabDrawerOpen: isTabDrawerOpen,
            zoneDragging: isDraggingZone)
        guard eligible, let tile = hitTile else {
            dismissQuickPeek()
            return
        }
        // If already peeking a tile, update or switch immediately without re-waiting 90 ms.
        if host.quickPeek != nil || holdDelay <= 0 {
            host.quickPeekPendingWork?.cancel()
            host.quickPeekPendingWork = nil
            host.quickPeekPendingTileID = nil
            presentQuickPeek(for: tile)
            return
        }
        if host.quickPeekPendingTileID == tile.id, host.quickPeekPendingWork != nil { return }
        host.quickPeekPendingWork?.cancel()
        host.quickPeekPendingTileID = tile.id
        let tileID = tile.id
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let h = wipePeekHost(for: self)
            h.quickPeekPendingWork = nil
            h.quickPeekPendingTileID = nil
            guard let t = self.tiles[tileID], !t.closing, !self.isConcealed(t), t.paused != .concealed,
                !self.isHiddenCard(t), !self.bg.isHidden, !h.quickPeekSuppressedUntilOptionUp,
                self.inside == nil, self.full == nil, self.splitPair == nil, self.page == nil,
                self.fly == nil,
                self.cam.scale < QuickPeekPolicy.maxOverviewZoom,
                self.modal == nil, self.newWindowPopover == nil, self.renaming == nil, self.drag == nil,
                self.resizing == nil,
                !self.isDraggingZone, !self.isTabDrawerOpen,
                h.wipeOverlay == nil, !self.isCutoutCropActive
            else { return }
            self.presentQuickPeek(for: t)
        }
        host.quickPeekPendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + holdDelay, execute: work)
    }

    private func presentQuickPeek(for tile: Tile) {
        let host = wipePeekHost(for: self)
        ensureWipePeekSpaceObserver(for: self, host: host)
        let tileRect = cam.toView(tile.layer.frame)
        let aspect = QuickPeekPolicy.pictureAspect(tileSize: tile.size, contentsRect: tile.layer.contentsRect)
        let cardFrame = QuickPeekPolicy.previewFrame(for: tileRect, tileAspect: aspect, in: bounds)
        let peekFrame = CGRect(
            x: cardFrame.minX, y: cardFrame.minY, width: cardFrame.width, height: cardFrame.height + 28)
        if let existing = host.quickPeek, existing.tileID == tile.id {
            if existing.frame != peekFrame { existing.frame = peekFrame }
            host.quickPeekOpenCam = cam
            host.quickPeekOpenBoundsSize = bounds.size
            if tile.paused != .shared { host.quickPeekSharedImage = nil }
            if tile.paused == .shared, let shared = host.quickPeekSharedImage, shared.tileID == tile.id {
                existing.update(
                    contents: shared.image, contentsRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                    title: title(tile, profile: false))
            } else {
                existing.update(
                    contents: tile.layer.contents, contentsRect: tile.layer.contentsRect,
                    title: title(tile, profile: false))
            }
            return
        }
        dismissQuickPeek(animated: false)
        let peek = QuickPeekOverlay(frame: peekFrame, tileID: tile.id, title: title(tile, profile: false))
        if tile.paused != .shared { host.quickPeekSharedImage = nil }
        if let shared = host.quickPeekSharedImage, shared.tileID == tile.id {
            peek.update(
                contents: shared.image, contentsRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                title: title(tile, profile: false))
        } else {
            peek.update(
                contents: tile.layer.contents, contentsRect: tile.layer.contentsRect,
                title: title(tile, profile: false))
        }
        peek.onJump = { [weak self, weak tile] in
            guard let self, let tile else { return }
            self.dismissQuickPeek(animated: false)
            self.jump(to: tile)
        }
        peek.onScroll = { [weak self, weak tile] _ in
            guard let self, let tile, self.tiles[tile.id] === tile else { return }
            self.syncQuickPeek()
        }
        host.quickPeekOpenCam = cam
        host.quickPeekOpenBoundsSize = bounds.size
        host.quickPeekSharedImage = nil
        host.quickPeek = peek
        // Promote peeked Overview tile to crisp 1.0x Retina while Quick Peek is open.
        // Never start a rogue SCStream on a paused (.shared) tile — grab a crisp 1.0x screenshot instead.
        let peekFPS = min(effectiveMaxHz, 30)
        promoteTileForRetinaOverlay(tile, fps: peekFPS) { [weak self] img in
            guard let self else { return }
            let h = wipePeekHost(for: self)
            guard let cur = h.quickPeek, cur.tileID == tile.id else { return }
            h.quickPeekSharedImage = (tile.id, img)
            cur.update(
                contents: img, contentsRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                title: self.title(tile, profile: false))
        }
        updateLOD(force: true)
        wake()
        // Hide underlying tile hover tag immediately while Quick Peek is open (zero double title bar).
        layoutLabel(tile)
        addSubview(peek)
        peek.alphaValue = 0
        NSAnimationContext.runAnimationGroup {
            $0.duration = Tokens.time(0.14)
            $0.timingFunction = easeOut
            peek.animator().alphaValue = 1
        }
        if !calm, let l = peek.layer {
            let s = CABasicAnimation(keyPath: "transform")
            s.fromValue = NSValue(caTransform3D: scaled(l, 0.94))
            s.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            s.duration = Tokens.time(0.14)
            s.timingFunction = easeOut
            l.add(s, forKey: "peekIn")
        }
    }

    func syncQuickPeek() {
        let host = wipePeekHost(for: self)
        guard let peek = host.quickPeek else { return }
        guard cam.scale < QuickPeekPolicy.maxOverviewZoom,
            inside == nil,
            full == nil,
            splitPair == nil,
            page == nil,
            !bg.isHidden,
            modal == nil,
            newWindowPopover == nil,
            renaming == nil,
            !isTabDrawerOpen,
            drag == nil,
            resizing == nil,
            !isDraggingZone,
            host.wipeOverlay == nil,
            !isCutoutCropActive,
            let tile = tiles[peek.tileID], !tile.closing, !isConcealed(tile), tile.paused != .concealed,
            !isHiddenCard(tile),
            cam.toView(tile.layer.frame).intersects(bounds)
        else {
            dismissQuickPeek(animated: false)
            return
        }
        if bounds.size != host.quickPeekOpenBoundsSize {
            host.quickPeekOpenBoundsSize = bounds.size
            host.quickPeekOpenCam = cam
        } else if let openCam = host.quickPeekOpenCam, !cam.near(openCam) {
            dismissQuickPeek(animated: false)
            return
        }
        if tile.paused != .shared { host.quickPeekSharedImage = nil }
        if let shared = host.quickPeekSharedImage, shared.tileID == tile.id {
            peek.update(
                contents: shared.image, contentsRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                title: title(tile, profile: false))
        } else {
            peek.update(
                contents: tile.layer.contents, contentsRect: tile.layer.contentsRect,
                title: title(tile, profile: false))
        }
    }

    func dismissQuickPeek(animated: Bool = true, suppressUntilOptionUp: Bool = false) {
        let host = wipePeekHost(for: self)
        if suppressUntilOptionUp { host.quickPeekSuppressedUntilOptionUp = true }
        host.quickPeekPendingWork?.cancel()
        host.quickPeekPendingWork = nil
        host.quickPeekPendingTileID = nil
        host.quickPeekOpenCam = nil
        host.quickPeekOpenBoundsSize = .zero
        guard let peek = host.quickPeek else { return }
        peek.onJump = nil
        peek.onScroll = nil
        let tileID = peek.tileID
        host.quickPeek = nil
        host.quickPeekSharedImage = nil
        if let t = tiles[tileID] { layoutLabel(t) }
        updateLOD(force: true)
        wake()
        guard animated, !calm else {
            peek.removeFromSuperview()
            return
        }
        NSAnimationContext.runAnimationGroup({
            $0.duration = Tokens.time(0.10)
            $0.timingFunction = easeOut
            peek.animator().alphaValue = 0
        }) {
            peek.removeFromSuperview()
        }
    }

    func restyleWipeAndPeek(_ theme: Theme) {
        let host = wipePeekHost(for: self)
        host.wipeOverlay?.restyle(theme)
        host.quickPeek?.restyle(theme)
    }

    var quickPeekOverlay: QuickPeekOverlay? {
        wipePeekHost(for: self).quickPeek
    }

    func isInQuickPeek(_ id: CGWindowID) -> Bool {
        wipePeekHost(for: self).quickPeek?.tileID == id
    }

    /// Promotes a live tile to 1.0x Retina for Wipe Compare / Quick Peek, or captures a single crisp
    /// 1.0x screenshot for a paused `.shared` tile so we never leak a rogue SCStream on covered windows.
    private func promoteTileForRetinaOverlay(_ t: Tile, fps: Int, onSharpImage: @escaping (CGImage) -> Void) {
        if t.rests {
            if t.paused == .shared, sharpness(t) < 0.9, let w = t.window {
                let filter = SCContentFilter(desktopIndependentWindow: w)
                let cfg = SCStreamConfiguration()
                cfg.width = Int(t.size.width * tileCaptureScale)
                cfg.height = Int(t.size.height * tileCaptureScale)
                cfg.showsCursor = false
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, _ in
                    guard let img else { return }
                    DispatchQueue.main.async { onSharpImage(img) }
                }
            }
            return
        }
        let target = LOD(res: 1.0, fps: max(t.wanted.fps, fps))
        t.wanted = target
        if t.lod.res < 1.0 || t.lod.fps == 0 {
            _ = t.setLOD(LOD(res: 1.0, fps: max(t.lod.fps, fps)), priority: true)
        }
    }
}
