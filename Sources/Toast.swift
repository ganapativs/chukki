// Toast (DESIGN.md section 9, last line): one glass line above the toolbar, 6 s, newest wins, an optional action.
// Every status message goes through it. Also the pieces the app's own surfaces share: the glass (toolbar, map,
// toast, coach line, modal panels), a label, and a button with a closure and press feedback.
import AppKit

/// The app's glass at `size`: the system's own glass on macOS 26, a HUD material before. Reduce Transparency: the
/// content is solid (paintInk keeps the toolbar and map current).
func glass(_ size: NSSize, radius: CGFloat) -> (panel: NSView, content: NSView) {
    let content = NSView(frame: NSRect(origin: .zero, size: size))
    let panel: NSView
    let th = Settings.shared.theme
    content.wantsLayer = true
    content.layer!.cornerRadius = radius
    content.layer!.cornerCurve = .continuous
    if solidMaterials { content.layer!.backgroundColor = Tokens.solid(light: th.light).cgColor }
    if #available(macOS 26.0, *) {
        let g = NSGlassEffectView()
        g.cornerRadius = radius
        g.contentView = content
        panel = g
        machine(content, th, system: true)
    }  // The system glass draws its own rim, so no bezel.
    else {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .withinWindow
        v.state = .active
        v.wantsLayer = true
        v.layer!.cornerRadius = radius
        v.layer!.cornerCurve = .continuous
        v.layer!.masksToBounds = true
        v.addSubview(content)
        machine(content, th)
        panel = v
    }
    panel.frame = NSRect(origin: .zero, size: size)
    return (panel, content)
}
/// Inner content view of a glass panel (or wrapper view such as `ZenPillView` / `PlayBar`) so
/// Core Image filters soften icons and labels without disturbing `NSGlassEffectView` or
/// `NSVisualEffectView` backdrop sampling.
func glassContentView(of view: NSView) -> NSView? {
    if #available(macOS 26.0, *), let g = view as? NSGlassEffectView {
        return g.contentView
    }
    if let v = view as? NSVisualEffectView {
        return v.subviews.first
    }
    if let first = view.subviews.first {
        if #available(macOS 26.0, *), first is NSGlassEffectView {
            return glassContentView(of: first)
        }
        if first is NSVisualEffectView {
            return glassContentView(of: first)
        }
    }
    return view
}
/// Pauses live backdrop blur sampling on glass bars while keeping `view.isHidden == false` so VoiceOver and keyboard
/// shortcuts stay intact. On macOS 26+, `NSGlassEffectView` owns the bar's content sublayers, so only hide its layer
/// when the bar is faded out or hidden (`allowHideLayer` and `alphaValue < 0.01 || isHidden`), never while visible
/// out-of-sight (which would pop in during a Space swipe back to Chukki).
func setGlassActive(_ view: NSView?, _ active: Bool, allowHideLayer: Bool = true) {
    guard let view else { return }
    let hideGlassLayer = !active && allowHideLayer && (view.alphaValue < 0.01 || view.isHidden)
    func apply(_ target: NSView) {
        if let v = target as? NSVisualEffectView {
            let want: NSVisualEffectView.State = active ? .active : .inactive
            if v.state != want { v.state = want }
        } else if #available(macOS 26.0, *), target is NSGlassEffectView {
            if let l = target.layer, l.isHidden != hideGlassLayer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                l.isHidden = hideGlassLayer
                CATransaction.commit()
            }
        }
    }
    apply(view)
    for sub in view.subviews { apply(sub) }
}
/// Machined edges: one static bezel on every glass panel. Inside, a 1 point ring of light (white 0.16 at the top to
/// 0.04 at the bottom); outside, a 0.5 point dark line (Paper: a light ring 0.70, a black line 0.10), so the edge
/// holds on any background. Increase Contrast: a 1 point line of the ink at 0.5. Set at creation and by paintInk.
func machine(_ content: NSView, _ th: Theme, system: Bool = false) {
    guard let c = content.layer else { return }
    c.sublayers?.filter { $0.name == "bezel" }.forEach { $0.removeFromSuperlayer() }
    if system {
        c.borderWidth = highContrast ? 1 : 0
        c.borderColor = th.ink(0.5).cgColor
        return
    }  // The system glass draws its own rim; Increase Contrast keeps its 1 pt line.
    c.borderWidth = highContrast ? 1 : Tokens.hairline
    c.borderColor = (highContrast ? th.ink(0.5) : NSColor(white: 0, alpha: th.light ? 0.10 : 0.45)).cgColor
    guard !highContrast else { return }
    let ring = CAGradientLayer()
    let shape = CAShapeLayer()
    let inset = c.borderWidth + 0.5
    let r = c.cornerRadius - inset
    ring.name = "bezel"
    ring.frame = content.bounds
    ring.actions = ["bounds": NSNull(), "position": NSNull()]
    ring.colors = [
        NSColor(white: 1, alpha: th.light ? 0.70 : 0.16).cgColor,
        NSColor(white: 1, alpha: th.light ? 0.70 : 0.04).cgColor,
    ]
    ring.startPoint = CGPoint(x: 0.5, y: 1)
    ring.endPoint = CGPoint(x: 0.5, y: 0)
    shape.path = CGPath(
        roundedRect: content.bounds.insetBy(dx: inset, dy: inset), cornerWidth: r, cornerHeight: r, transform: nil)
    shape.fillColor = nil
    shape.strokeColor = NSColor.black.cgColor
    shape.lineWidth = 1
    ring.mask = shape
    c.insertSublayer(ring, at: 0)
}

extension CATextLayer {
    /// The text's colour, eased by a cross-fade so the text is drawn once. An eased foregroundColor draws it
    /// again in every frame, and each draw can wait for the window server: 131 of 212 jumps from window to
    /// window had a late frame, 15 to 130 ms in.
    func ink(_ c: CGColor, _ d: Double) {
        guard foregroundColor != c else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        foregroundColor = c
        CATransaction.commit()
        guard !CATransaction.disableActions() else { return }  // a theme change shows at once, the text with it
        let a = CATransition()
        a.type = .fade
        a.duration = d
        a.timingFunction = easeOut
        add(a, forKey: "ink")
    }
}

extension CALayer {
    /// There or gone at once for the code (hit tests read isHidden), blended for the eye: it fades from what
    /// you see now, also out, the animation of `hidden` keeps it drawn until then.
    func blend(hidden to: Bool, _ d: Double = Tokens.hoverOut) {
        guard isHidden != to else { return }
        let from = presentation().map { $0.isHidden ? 0 : $0.opacity } ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        isHidden = to
        guard opacity > 0 else { return }
        let o = CABasicAnimation(keyPath: "opacity")
        let h = CABasicAnimation(keyPath: "hidden")
        let g = CAAnimationGroup()
        o.fromValue = from
        o.toValue = to ? 0 : opacity
        h.fromValue = false
        h.toValue = false
        g.animations = [o, h]
        g.duration = d
        g.timingFunction = easeOut
        add(g, forKey: "blend")
    }
    /// The border's colour, eased from what the screen shows now. 0 s: at once.
    func tint(_ c: CGColor?, _ d: Double) {
        let a = CABasicAnimation(keyPath: "borderColor")
        a.fromValue = presentation()?.borderColor ?? borderColor
        a.toValue = c
        a.duration = d
        a.timingFunction = easeOut
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderColor = c
        CATransaction.commit()
        if d > 0 { add(a, forKey: "tint") } else { removeAnimation(forKey: "tint") }
    }
    /// A ring that jumps to another window, or goes, leaves a copy of itself that fades where it was.
    func leaveGhost() {
        guard let s = superlayer, !isHidden, opacity > 0 else { return }
        let g = CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        g.frame = frame
        g.borderWidth = borderWidth
        g.borderColor = borderColor
        g.cornerRadius = cornerRadius
        g.cornerCurve = cornerCurve
        g.opacity = 0
        s.insertSublayer(g, above: self)
        CATransaction.setCompletionBlock { g.removeFromSuperlayer() }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = presentation()?.opacity ?? opacity
        a.toValue = 0
        a.duration = Tokens.hoverOut
        a.timingFunction = easeOut
        g.add(a, forKey: "gone")
        CATransaction.commit()
    }
}

/// What you feel on a trackpad with haptics, lightest first. The call names what happened, never a pattern, so the
/// same kind of action feels the same everywhere. macOS has three patterns and no strength: the weight is the
/// pattern, with a second beat for the two heaviest, so a limit is a bump, not a switch.
enum Feel: Int {
    case pass  // one more of many goes by: a row, the place in a song
    case snap  // something clicks into place: a guide, the grid, a size, a corner
    case press  // a button
    case change  // a switch, a choice, another view, something opens or closes
    case limit  // it goes no further: a size, the zoom, a lock
    case land  // a window arrives somewhere else: on a stack, on your desktop, back on the canvas
    var beats: [NSHapticFeedbackManager.FeedbackPattern] {
        switch self {
        case .pass, .snap: [.alignment]
        case .press: [.generic]
        case .change: [.levelChange]
        case .limit: [.levelChange, .levelChange]
        case .land: [.generic, .alignment]
        }
    }
    /// The setting Haptic feedback: All, Snaps (guides, sizes and limits), Off.
    func plays(_ setting: String) -> Bool {
        setting == "All" || setting == "Snaps" && (self == .snap || self == .limit)
    }
    static func one(_ a: Feel?, _ b: Feel) -> Feel { a.map { $0.rawValue > b.rawValue ? $0 : b } ?? b }
}
private var hapticFeel: Feel?
private var soundFeel: Feel?
private var feedbackQueued = false
private var lastHapticAt = -1.0
private var lastSoundAt = -1.0
#if HOOKS
    var felt: [Feel] = []  // tests: what was asked for
#endif
/// Minimum 45 ms cadence check so rapid drags or scrubs never buzz-spam the trackpad or machine-gun foley.
func shouldEmitFeedback(now: Double, lastAt: Double) -> Bool {
    lastAt < 0 || now - lastAt >= Tokens.hapticCadence
}

/// One action, one feel per channel: coalesces haptics and sound separately on the same run-loop turn so differing
/// Haptics and Sound FX modes never drop each other's cues, gated independently to at least 45 ms between emissions.
func haptic(_ f: Feel) {
    let wantHaptic = f.plays(Settings.shared.string(.haptics))
    let wantSound = f.plays(Settings.shared.string(.soundFX))
    #if HOOKS
        if wantHaptic { felt.append(f) }
    #endif
    guard wantHaptic || wantSound else { return }
    if wantHaptic { hapticFeel = Feel.one(hapticFeel, f) }
    if wantSound { soundFeel = Feel.one(soundFeel, f) }
    guard !feedbackQueued else { return }
    feedbackQueued = true
    DispatchQueue.main.async {
        feedbackQueued = false
        let chosenHaptic = hapticFeel
        let chosenSound = soundFeel
        hapticFeel = nil
        soundFeel = nil
        guard chosenHaptic != nil || chosenSound != nil else { return }
        let now = CACurrentMediaTime()
        if let s = chosenSound, s.plays(Settings.shared.string(.soundFX)),
            shouldEmitFeedback(now: now, lastAt: lastSoundAt)
        {
            lastSoundAt = now
            SoundFX.play(s)
        }
        guard let chosen = chosenHaptic, chosen.plays(Settings.shared.string(.haptics)),
            shouldEmitFeedback(now: now, lastAt: lastHapticAt)
        else { return }
        lastHapticAt = now
        let me = NSHapticFeedbackManager.defaultPerformer
        let beats = chosen.beats
        for (i, b) in beats.enumerated() {
            if i == 0 {
                me.perform(b, performanceTime: .now)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.07 * Double(i)) {
                    me.perform(b, performanceTime: .now)
                }
            }
        }
    }
}

/// Explicit feel preview for interactive test pads in Settings > General and the onboarding tour: fires both
/// trackpad haptics (unless Haptics is Off) and SoundFX.preview (unless Sound Effects is Off) on the same frame.
func previewFeedback(_ f: Feel) {
    let now = CACurrentMediaTime()
    lastHapticAt = now
    lastSoundAt = now
    SoundFX.preview(f)
    guard Settings.shared.string(.haptics) != "Off" else { return }
    let me = NSHapticFeedbackManager.defaultPerformer
    for (i, b) in f.beats.enumerated() {
        if i == 0 {
            me.perform(b, performanceTime: .now)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07 * Double(i)) {
                me.perform(b, performanceTime: .now)
            }
        }
    }
}

extension NSView { var descendants: [NSView] { subviews + subviews.flatMap(\.descendants) } }
/// A one-line label in a face of Tokens.
func textLabel(
    _ s: String, _ f: Tokens.Face, _ c: NSColor, align: NSTextAlignment = .natural, cap: Bool = false
) -> NSTextField {
    let l = cap ? CapLabel(labelWithString: s) : NSTextField(labelWithString: s)
    l.font = Tokens.font(f)
    l.textColor = c
    l.lineBreakMode = .byTruncatingTail
    l.alignment = align
    // a text with its own attributes ignores the field's alignment (seen: the empty-state title stayed left),
    // so the alignment goes into the text
    if f.tracking != 0 {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = l.lineBreakMode
        l.attributedStringValue = NSAttributedString(
            string: s, attributes: [.font: Tokens.font(f), .foregroundColor: c, .kern: f.tracking, .paragraphStyle: p])
    }
    return l
}

/// A label that paints its own plate (a key cap): its text stands in the middle, where a plain one starts at the top.
final class CapLabel: NSTextField {
    override class var cellClass: AnyClass? {
        get { VerticallyCenteredTextFieldCell.self }
        set {}
    }
}

/// Borderless single-line text field cell that vertically centers its text and active field editor inside its frame.
final class VerticallyCenteredTextFieldCell: NSTextFieldCell {
    private var isEditingOrSelecting = false
    private func lineHeight() -> CGFloat {
        guard let f = font else { return 18 }
        return ceil(f.ascender - f.descender + f.leading)
    }
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var r = super.drawingRect(forBounds: rect)
        if !isEditingOrSelecting {
            let textH = lineHeight()
            let dy = (r.height - textH) / 2
            if dy > 0 {
                r.origin.y += dy
                r.size.height = textH
            }
        }
        return r
    }
    override func titleRect(forBounds rect: NSRect) -> NSRect { drawingRect(forBounds: rect) }
    override func edit(
        withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?
    ) {
        let inset = drawingRect(forBounds: rect)
        isEditingOrSelecting = true
        super.edit(withFrame: inset, in: controlView, editor: textObj, delegate: delegate, event: event)
        isEditingOrSelecting = false
    }
    override func select(
        withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int,
        length selLength: Int
    ) {
        let inset = drawingRect(forBounds: rect)
        isEditingOrSelecting = true
        super.select(
            withFrame: inset, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        isEditingOrSelecting = false
    }
}

/// Configures a borderless single-line input whose text, placeholder, and caret stay vertically centered.
func configureCenteredInput(
    _ field: NSTextField, font: NSFont, textColor: NSColor, placeholder: String, placeholderColor: NSColor,
    tracking: CGFloat = 0
) {
    let cell = VerticallyCenteredTextFieldCell(textCell: "")
    cell.isEditable = true
    cell.isSelectable = true
    cell.isScrollable = true
    cell.usesSingleLineMode = true
    field.cell = cell
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = font
    field.textColor = textColor
    var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: placeholderColor]
    if tracking != 0 { attrs[.kern] = tracking }
    field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: attrs)
}

/// A button that runs a closure. press: the toolbar's press feedback (90 ms to 0.94, back on a spring of 0.2 s;
/// Reduce Motion: none). right: what a right-click does (the Arrange list). hoverInk: the hover, a round fill of
/// that ink at 0.10 (80 ms in, 150 out), 0.16 pressed. onHover: the map's zoom readout, whose text brightens
/// instead.
final class Press: NSButton {
    var act: (() -> Void)?, right: ((NSEvent) -> Void)?, press = false, hoverInk: NSColor?, onHover: ((Bool) -> Void)?,
        live: (() -> Bool)?  // live: may Return press it now
    /// What it stands on at rest; the hover and the press lie over it. nil: nothing.
    var ground: NSColor? {
        didSet {
            wantsLayer = true
            layer!.cornerCurve = .continuous
            layer!.cornerRadius = min(bounds.width, bounds.height) / 2
            layer!.removeAnimation(forKey: "hover")
            layer!.backgroundColor = ground?.cgColor
        }
    }
    override func layout() {
        super.layout()
        if ground != nil {
            layer?.cornerCurve = .continuous
            layer?.cornerRadius = min(bounds.width, bounds.height) / 2
        }
    }
    convenience init(title: String, _ act: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.act = act
        target = self
        action = #selector(fire)
        if #available(macOS 26.0, *) { borderShape = .capsule }  // as round as every other button of the app
    }
    @objc func fire() {
        haptic(.press)
        act?()
    }  // every key of the app: toolbar, play keys, mini, focus bar, toasts
    func dress(_ symbol: String, _ name: String) {
        guard toolTip != name else { return }
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
        toolTip = name
        setAccessibilityLabel(name)
    }
    // Chrome is often in front: the first click is the click
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty, hoverInk != nil || onHover != nil {
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
    }
    // The last word of the tracking area: a menu opened from this button ate the pointer's way out, and the
    // highlight stayed.
    private var over = false
    #if HOOKS
        var isHoveredForTest: Bool { over }
    #endif
    /// Clears transient hover and press state before detaching a reused button so it never reopens highlighted.
    func resetHover() {
        over = false
        guard let l = layer else { return }
        l.removeAnimation(forKey: "hover")
        l.removeAnimation(forKey: "press")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.backgroundColor = ground?.cgColor
        l.transform = CATransform3DIdentity
        l.opacity = 1
        CATransaction.commit()
    }
    override func mouseEntered(with e: NSEvent) {
        over = true
        fill(0.10, Tokens.hoverIn)
        onHover?(true)
    }
    override func mouseExited(with e: NSEvent) {
        over = false
        fill(0, Tokens.hoverOut)
        onHover?(false)
    }
    func fill(_ a: CGFloat, _ d: Double) {
        guard let ink = hoverInk, let l = layer else { return }
        // a see-through ground gets stronger: mixed with black it turned solid, and the label on it was gone
        let to =
            (ground.map {
                a == 0
                    ? $0
                    : $0.alphaComponent < 1
                        ? $0.withAlphaComponent(min(1, $0.alphaComponent + a / 2)) : mix(.black, over: $0, a)
            } ?? ink.withAlphaComponent(a)).cgColor
        let from = l.presentation()?.backgroundColor ?? l.backgroundColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.cornerRadius = min(bounds.width, bounds.height) / 2  // more than half the width draws a pointed oval
        l.backgroundColor = to
        if d > 0.002 {
            let f = CABasicAnimation(keyPath: "backgroundColor")
            f.fromValue = from
            f.toValue = to
            f.duration = d
            f.timingFunction = easeOut
            l.add(f, forKey: "hover")
        } else {
            l.removeAnimation(forKey: "hover")
        }
        CATransaction.commit()
    }
    /// Return in a text field is the field's: a toast's Try Again must not take it from the switcher or a
    /// rename. Not under a modal panel, and a state card's button not while a toast offers Try Again: one
    /// Return, one button.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        window?.firstResponder is NSText || live?() == false ? false : super.performKeyEquivalent(with: e)
    }
    override func mouseDown(with e: NSEvent) {
        if hoverInk != nil { fill(0.16, Tokens.press) }
        defer {
            if hoverInk != nil {
                fill(
                    over && bounds.contains(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
                        ? 0.10 : 0, Tokens.hoverOut)
            }
        }
        guard press, let l = layer else { return super.mouseDown(with: e) }
        if calm {  // Reduce Motion: no scale, the press still answers at once, by opacity
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            l.opacity = 0.6
            CATransaction.commit()
            super.mouseDown(with: e)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            l.opacity = 1
            CATransaction.commit()
            return
        }
        let down = scaled(l, 0.94)
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: l.presentation()?.transform ?? CATransform3DIdentity)
        a.toValue = NSValue(caTransform3D: down)
        a.duration = Tokens.press
        a.timingFunction = easeOut
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        l.add(a, forKey: "press")
        super.mouseDown(with: e)  // the button's own tracking: it returns at the mouse-up
        let b = Tokens.spring("transform", Tokens.pressBack)
        b.fromValue = NSValue(caTransform3D: l.presentation()?.transform ?? down)
        b.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        l.add(b, forKey: "press")
    }
    override func rightMouseDown(with e: NSEvent) { if let right { right(e) } else { super.rightMouseDown(with: e) } }
}
/// A scale of a view's layer about its middle, whatever its anchor point: AppKit puts the anchor of a view's layer
/// at a corner.
func scaled(_ l: CALayer, _ s: CGFloat) -> CATransform3D {
    let c = CGPoint(x: l.bounds.width * (0.5 - l.anchorPoint.x), y: l.bounds.height * (0.5 - l.anchorPoint.y))
    return CATransform3DConcat(
        CATransform3DConcat(CATransform3DMakeTranslation(-c.x, -c.y, 0), CATransform3DMakeScale(s, s, 1)),
        CATransform3DMakeTranslation(c.x, c.y, 0))
}

extension CanvasView {
    /// The line just above the toolbar: 16 points from the left, 8 above the 36 point toolbar.
    static let aboveBar: CGFloat = 16 + 36 + 8

    /// A glass line: the text (13 medium, since regular grey on glass goes flat), and a button when there is an
    /// action. The toast and the coach line wear it. Widths come from fittingSize; the label's cell needs 5
    /// points more than its intrinsic width (measured), else the last word truncates.
    func pill(
        _ text: String, actions: [(title: String, act: () -> Void)] = [], enter: Bool = false,
        close: (() -> Void)? = nil
    ) -> NSView {
        let label = textLabel(text, Tokens.pill, ink.withAlphaComponent(Tokens.inkPrimary))
        let buttons = actions.enumerated().map { idx, a -> Press in
            let b = Press(title: a.title, a.act)
            b.isBordered = false
            b.font = Tokens.font((Tokens.pill.size, .semibold, 0))
            b.contentTintColor = NSColor(cgColor: Tokens.onAccent(self))
            b.hoverInk = ink
            if enter && idx == 0 { b.keyEquivalent = "\r" }  // Return triggers only the primary action
            b.live = { [weak self] in
                self?.modal == nil && self?.fan == nil && self?.newWindowPopover == nil
                    && self?.tabDrawerPopover == nil && self?.wipeCompareOverlay == nil
            }
            b.press = true
            b.wantsLayer = true  // Try Again answers the press like the toolbar's buttons
            return b
        }
        let lw = label.fittingSize.width.rounded(.up)
        let bw = buttons.map { $0.fittingSize.width.rounded(.up) + 20 }
        let fixedW = 16 + bw.reduce(0) { $0 + 12 + $1 } + (close == nil ? 16 : 8 + 24 + 6)
        let rawW = lw + fixedW
        let dockW = leftDockClearance() + rightDockClearance()
        let maxW = bounds.width > 0 ? max(180, bounds.width - 32 - dockW) : rawW
        let shownLW = max(40, min(lw, maxW - fixedW))
        let w = max(fixedW + shownLW, min(rawW, maxW))
        let (panel, content) = glass(NSSize(width: w, height: 36), radius: Tokens.Radius.toolbar)
        label.frame = NSRect(x: 16, y: 9, width: shownLW, height: 18)
        content.addSubview(label)
        var x = 16 + shownLW
        for (b, w) in zip(buttons, bw) {
            b.frame = NSRect(x: x + 12, y: 6, width: w, height: 24)
            b.ground = NSColor(cgColor: Tokens.accentFill(self))
            content.addSubview(b)
            x += 12 + w
        }
        if let close {  // last in the line, round as the bar's end
            let b = Press(title: "", close)
            b.isBordered = false
            b.imagePosition = .imageOnly
            b.press = true
            b.wantsLayer = true
            b.hoverInk = ink
            b.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
            b.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            b.dress("xmark", Copy.Toast.dismiss)
            b.frame = NSRect(x: w - 30, y: 6, width: 24, height: 24)
            content.addSubview(b)
        }
        panel.setAccessibilityElement(true)
        panel.setAccessibilityRole(.group)
        panel.setAccessibilityLabel(text)  // the button stays its own element inside
        return panel
    }

    /// The toast. Above the coach line while that shows. Newest wins; gone after 6 s, 10 s when it has a button
    /// (time to reach it). VoiceOver reads it out. It rises 8 points from the toolbar on panel.open's spring
    /// while it fades in (120 ms); it sinks 4 points back as it fades out in 100 ms. Reduce Motion: the fades
    /// only.
    func showToast(_ text: String, action: String? = nil, _ act: (() -> Void)? = nil) {
        let pairs: [(String, () -> Void)] = action.map { [($0, { act?() })] } ?? []
        showToast(text, actions: pairs)
    }

    func showToast(_ text: String, actions: [(String, () -> Void)]) {
        // The old toast sinks and fades while the new one rises, with no blink; 80 ms, so the two texts do
        // not overlap for long.
        hideToast(replaced: true)
        let wrapped = actions.map { title, fn in
            (
                title,
                { [weak self] in
                    self?.hideToast()
                    fn()
                }
            )
        }
        let p = pill(
            text,
            actions: wrapped, enter: true,
            close: { [weak self] in
                log("toast: dismissed")
                if text == Copy.Toast.stageManager { self?.stageManagerSeen = true }
                self?.hideToast()
            })
        addSubview(p)
        toast = p
        layoutToastAndCoach()
        rise(p)
        toastActs = !actions.isEmpty
        layoutClock()  // the clock steps aside while a toast shows
        NSAccessibility.post(
            element: p, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        log("toast: \(unnamed(text))")
        // The pointer resting on the toast keeps it (Try Again is 10 s to reach, and a hand on the button
        // must not lose it): look again each second. Sticky applies per toast (e.g. Stage Manager).
        let isSticky = text == Copy.Toast.stageManager
        if isSticky { p.setAccessibilityIdentifier("stageManager") }
        scheduleToastExpire(p, delay: actions.isEmpty ? 6 : 10, sticky: isSticky)
    }
    private func scheduleToastExpire(_ p: NSView, delay: TimeInterval, sticky: Bool = false) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak p] in
            guard let self, let p, self.toast === p else { return }
            if (sticky && self.stageManagerCame)
                || p.frame.contains(self.convert(self.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
            {
                self.scheduleToastExpire(p, delay: 1, sticky: sticky)
            } else {
                self.hideToast()
            }
        }
    }
    func hideToast(replaced: Bool = false) {
        guard let p = toast else { return }
        toast = nil
        layoutClock()
        sink(p, replaced ? Tokens.stripHide : Tokens.panelClose)  // quick cross-exit when replaced
    }

    /// How a small panel comes: up 8 points on panel.open's spring while it fades in (150 ms). Reduce Motion:
    /// the fade only.
    func rise(_ p: NSView) {
        p.alphaValue = 0
        NSAnimationContext.runAnimationGroup {
            $0.duration = Tokens.tileAppearFade
            $0.timingFunction = easeOut
            p.animator().alphaValue = 1
        }
        if !calm, let l = p.layer {
            let a = Tokens.spring("position.y", Tokens.panelOpen)
            a.isAdditive = true
            a.fromValue = -4
            a.toValue = 0
            l.add(a, forKey: "rise")
        }
    }
    /// And how it goes: 4 points back as it fades. It is gone at the end.
    func sink(_ p: NSView, _ d: Double, to: CGFloat = -4, _ then: @escaping () -> Void = {}) {
        if !calm, let l = p.layer {
            let a = CABasicAnimation(keyPath: "position.y")
            a.isAdditive = true
            a.fromValue = 0
            a.toValue = to
            a.duration = d
            a.timingFunction = easeOut
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            l.add(a, forKey: "sink")
        }
        NSAnimationContext.runAnimationGroup({
            $0.duration = d
            $0.timingFunction = easeOut
            p.animator().alphaValue = 0
        }) {
            p.removeFromSuperview()
            then()
        }
    }

    // MARK: the coach line (DESIGN
    // md section 7, "The hint line goes"): it goes after your first click into a window and your first jump,
    // and never shows after 3 launches. Key coachDone.
    func startCoach() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "coachDone") else { return }
        let n = d.integer(forKey: "coachLaunches") + 1
        d.set(n, forKey: "coachLaunches")
        if n > 3 { return d.set(true, forKey: "coachDone") }
        showCoach()
    }
    func showCoach() {
        let from = coach?.alphaValue ?? 0
        coach?.removeFromSuperview()  // made again (a new ink, new keys): it goes on from what you see
        let p = pill(Copy.coach())
        p.alphaValue = from
        p.isHidden = shownState != .ok  // a state card says what to do first
        addSubview(p, positioned: .below, relativeTo: toolbar)  // under a modal's blur too
        coach = p
        layoutToastAndCoach()
        NSAnimationContext.runAnimationGroup {
            $0.duration = Tokens.hoverOut
            $0.timingFunction = easeOut
            p.animator().alphaValue = inside == nil ? 1 : 0
        }
    }
    /// step: "coachClicked" (goIn) or "coachJumped" (jump). Kept across launches; when both are done the line
    /// fades (300 ms) for good.
    func coachStep(_ step: String) {
        let d = UserDefaults.standard
        guard let c = coach, !d.bool(forKey: step) else { return }
        d.set(true, forKey: step)
        guard d.bool(forKey: "coachClicked"), d.bool(forKey: "coachJumped") else { return }
        d.set(true, forKey: "coachDone")
        coach = nil
        log("coach: done, the line goes")
        NSAnimationContext.runAnimationGroup({
            $0.duration = Tokens.time(0.3)
            $0.timingFunction = easeOut
            c.animator().alphaValue = 0
        }) { c.removeFromSuperview() }
    }
    /// Repaints an existing pill surface (toast or coach) on live theme switches without recreating it.
    func restylePill(_ panel: NSView, _ th: Theme) {
        var content = panel.subviews.first
        var system = false
        if #available(macOS 26.0, *), let g = panel as? NSGlassEffectView {
            content = g.contentView
            system = true
        }
        content?.wantsLayer = true
        content?.layer?.cornerRadius = Tokens.Radius.toolbar
        content?.layer?.backgroundColor = solidMaterials ? Tokens.solid(light: th.light).cgColor : nil
        if let content { machine(content, th, system: system) }
        for sub in content?.subviews ?? [] {
            if let l = sub as? NSTextField {
                l.textColor = th.ink(Tokens.inkPrimary)
            } else if let b = sub as? Press {
                b.hoverInk = th.ink
                if b.image != nil {
                    b.contentTintColor = th.ink(Tokens.inkSecondary)
                } else {
                    b.ground = NSColor(cgColor: Tokens.accentFill(self))
                    b.contentTintColor = NSColor(cgColor: Tokens.onAccent(self))
                }
            }
        }
    }

    /// Positions the toast and coach line clear of a left/right Dock, bottom-left MiniPlayer,
    /// bottom-center PickBar/ZoneActionBar/WorkingScopeChip, and clamped inside canvas bounds.
    func layoutToastAndCoach() {
        let isTop = Settings.shared.string(.toolbarPlace) != "Left"
        let minX = 16 + leftDockClearance()
        let rightClear = rightDockClearance()
        var baseY: CGFloat = isTop ? 16 : CanvasView.aboveBar
        if let m = mini, !m.held, m.frame.minX < minX + 320, m.frame.minY < baseY + 48 {
            baseY = max(baseY, m.frame.maxY + 8)
        }
        if isTop {
            let maxW = max(toast?.frame.width ?? 0, coach?.frame.width ?? 0)
            if maxW > 0 {
                let rightReach = minX + maxW + 8
                for bar in [pickBar, zoneActionBarView, workingScopeChipView] {
                    guard let bar, !bar.isHidden, !bar.frame.isEmpty else { continue }
                    if bar.frame.minX < rightReach, bar.frame.maxX > minX - 8, bar.frame.minY < baseY + 48 {
                        baseY = max(baseY, bar.frame.maxY + 8)
                    }
                }
            }
        }
        let topClear = max(notchOverlap, fullScreenMenuReveal)
        if let c = coach {
            let x = max(16, min(minX, bounds.maxX - c.frame.width - 16 - rightClear))
            let maxY = max(16, bounds.maxY - c.frame.height - 16 - topClear)
            let pt = NSPoint(x: x.rounded(), y: min(baseY, maxY).rounded())
            if c.frame.origin != pt { c.setFrameOrigin(pt) }
        }
        if let p = toast {
            let coachOffset = coach.map { $0.isHidden ? 0 : $0.frame.height + 8 } ?? 0
            let x = max(16, min(minX, bounds.maxX - p.frame.width - 16 - rightClear))
            let maxY = max(16, bounds.maxY - p.frame.height - 16 - topClear)
            let pt = NSPoint(x: x.rounded(), y: min(baseY + coachOffset, maxY).rounded())
            if p.frame.origin != pt { p.setFrameOrigin(pt) }
        }
    }
}

/// A toast for the log: what it quotes is a name you gave or a page's title, and a log goes into a report.
func unnamed(_ text: String) -> String { String(text.prefix { !"\"\u{201C}".contains($0) }) }
