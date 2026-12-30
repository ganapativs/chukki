// PageCutout: pin a live cropped slice of any tile as a floating mini-card on the canvas.
// Drives directly from the source tile's existing IOSurface/layer.contents via contentsRect (0 extra SCStreams).
import AppKit

/// Persisted metadata for one pinned live page cutout.
struct PageCutout: Codable, Equatable, Identifiable {
    let id: UUID
    var tileID: CGWindowID
    var identityKey: String
    /// Normalized crop rect in window space (0...1, origin top-left, y down).
    var normRect: CGRect
    var title: String
    /// Resting frame in CanvasView coordinates (nil until first placed).
    var frame: CGRect?
    var keepAspect: Bool

    static let minCropPoints = CGSize(width: 80, height: 60)
    static let minCardSize = CGSize(width: 120, height: 72)
    static let maxCardSize = CGSize(width: 480, height: 360)

    /// Clamps a normalized crop rect into [0, 1] x [0, 1] with non-degenerate dimensions.
    static func clampNormRect(_ r: CGRect) -> CGRect {
        let minSide: CGFloat = 0.02
        let x = min(max(r.minX.isFinite ? r.minX : 0, 0), 1 - minSide)
        let y = min(max(r.minY.isFinite ? r.minY : 0, 0), 1 - minSide)
        let rawW = r.width.isFinite ? r.width : minSide
        let rawH = r.height.isFinite ? r.height : minSide
        let w = min(max(rawW, minSide), 1 - x)
        let h = min(max(rawH, minSide), 1 - y)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Converts an AppKit y-up selection rect inside `container` to a y-down normalized [0, 1] crop rect.
    /// Returns nil when the dragged rectangle is smaller than `minSize` points.
    static func normalizeCropRect(_ viewRect: CGRect, in container: CGRect, minSize: CGSize = minCropPoints) -> CGRect?
    {
        guard container.width > 1, container.height > 1 else { return nil }
        let clipped = viewRect.standardized.intersection(container)
        guard !clipped.isNull, clipped.width >= minSize.width, clipped.height >= minSize.height else { return nil }
        let nx = (clipped.minX - container.minX) / container.width
        let nw = clipped.width / container.width
        let nh = clipped.height / container.height
        // AppKit origin is bottom-left (y up); normalized cutout coordinates are top-left (y down).
        let ny = (container.maxY - clipped.maxY) / container.height
        return clampNormRect(CGRect(x: nx, y: ny, width: nw, height: nh))
    }

    /// Composes the cutout's normalized crop (y down) into CALayer.contentsRect space (y up),
    /// reusing `miniContentsRect` so stage-padded or bubble-cropped surfaces stay exact with 0 extra streams.
    static func contentsRect(for normRect: CGRect, tileContentsRect: CGRect) -> CGRect {
        miniContentsRect(videoPart: clampNormRect(normRect), tileContentsRect: tileContentsRect)
    }

    /// Stable session-restore key combining normalized browser/profile identity when known, else the window ID.
    static func identityKey(tileID: CGWindowID, bundleID: String?, profile: String?, title: String) -> String {
        let b = (bundleID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let p = (profile ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !b.isEmpty, !t.isEmpty {
            return "win:\(b)|\(p)|\(t)"
        }
        return "tile:\(tileID)"
    }

    /// Cutouts auto-hide whenever the source tile is missing, closing, or concealed.
    static func shouldShow(tilePresent: Bool, tileClosing: Bool, tileConcealed: Bool) -> Bool {
        tilePresent && !tileClosing && !tileConcealed
    }

    /// Computes a clamped resting card frame preserving aspect ratio inside `bounds`.
    static func clampedCardFrame(_ proposed: CGRect, aspect: CGFloat, in bounds: CGRect, margin: CGFloat = 20) -> CGRect
    {
        let safeAspect = max(0.25, min(aspect.isFinite && aspect > 0 ? aspect : 1.5, 4.0))
        var w = min(max(proposed.width, minCardSize.width), maxCardSize.width)
        var h = min(max(w / safeAspect, minCardSize.height), maxCardSize.height)
        if w / h > safeAspect { w = min(maxCardSize.width, max(minCardSize.width, h * safeAspect)) }
        let usable = bounds.insetBy(dx: margin, dy: margin)
        let maxW = max(minCardSize.width, usable.width)
        let maxH = max(minCardSize.height, usable.height)
        if w > maxW {
            w = maxW
            h = max(minCardSize.height, min(maxH, w / safeAspect))
        }
        if h > maxH {
            h = maxH
            w = max(minCardSize.width, min(maxW, h * safeAspect))
        }
        let x = min(max(proposed.minX, usable.minX), max(usable.minX, usable.maxX - w))
        let y = min(max(proposed.minY, usable.minY), max(usable.minY, usable.maxY - h))
        return CGRect(x: x.rounded(), y: y.rounded(), width: w.rounded(), height: h.rounded())
    }
}

/// Persists pinned cutouts as JSON in UserDefaults. Injectable defaults keep tests isolated.
final class PageCutoutStore {
    static let defaultKey = "pageCutouts"
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    func load() -> [PageCutout] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([PageCutout].self, from: data)) ?? []
    }

    func save(_ cutouts: [PageCutout]) {
        if cutouts.isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(cutouts) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Per-CanvasView state kept outside CanvasView.swift so this feature owns all of its storage cleanly.
private final class PageCutoutHost {
    var store = PageCutoutStore()
    var cutouts: [UUID: PageCutout] = [:]
    var order: [UUID] = []
    var views: [UUID: PageCutoutView] = [:]
    var cropOverlay: CutoutCropOverlay?
    var pendingRestore: [PageCutout] = []
    var loadedFromStore = false
}

private let cutoutHosts = NSMapTable<CanvasView, PageCutoutHost>.weakToStrongObjects()

private func cutoutHost(for canvas: CanvasView) -> PageCutoutHost {
    if let h = cutoutHosts.object(forKey: canvas) { return h }
    let h = PageCutoutHost()
    cutoutHosts.setObject(h, forKey: canvas)
    return h
}

/// Interactive drag-crop overlay placed over a single tile in CanvasView coordinates.
/// Uses a flat even-odd scrim mask (no live blur), crisp accent border, corner handles, and live dimensions chip.
final class CutoutCropOverlay: NSView {
    let tileID: CGWindowID
    let targetRect: CGRect
    let closeBtn = Press()
    var onCommit: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    var onTooSmall: (() -> Void)?

    private let scrimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let handleLayers: [CAShapeLayer] = (0..<4).map { _ in CAShapeLayer() }
    private let badgeLayer = CALayer()
    private let badgeText = CATextLayer()
    private var dragStart: CGPoint?
    private var selection: CGRect = .zero

    var currentSelectionRect: CGRect { selection.standardized.intersection(targetRect) }

    #if HOOKS
        var testSelection: CGRect { selection }
        var testBadgeString: String { badgeText.string as? String ?? "" }
    #endif

    init(frame: CGRect, tileID: CGWindowID, targetRect: CGRect) {
        self.tileID = tileID
        self.targetRect = targetRect
        super.init(frame: frame)
        wantsLayer = true
        layer!.zPosition = 40

        scrimLayer.fillRule = .evenOdd
        scrimLayer.actions = Chrome.still("path", "fillColor")
        layer!.addSublayer(scrimLayer)

        borderLayer.fillColor = nil
        borderLayer.actions = Chrome.still("path", "strokeColor", "lineWidth", "hidden")
        borderLayer.isHidden = true
        layer!.addSublayer(borderLayer)

        for h in handleLayers {
            h.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            h.cornerRadius = 1.5
            h.borderWidth = 1.5
            h.actions = Chrome.still("position", "hidden", "backgroundColor", "borderColor")
            h.isHidden = true
            layer!.addSublayer(h)
        }

        badgeLayer.cornerRadius = 12
        badgeLayer.cornerCurve = .continuous
        badgeLayer.actions = Chrome.still("position", "bounds", "hidden", "backgroundColor")
        badgeLayer.isHidden = true
        badgeText.font = Tokens.font((11, .semibold, 0))
        badgeText.fontSize = 11
        badgeText.alignmentMode = .center
        badgeText.contentsScale = 2
        badgeText.actions = Chrome.still("string", "bounds", "position", "foregroundColor")
        badgeLayer.addSublayer(badgeText)
        layer!.addSublayer(badgeLayer)

        restyle(Settings.shared.theme)
        closeBtn.isBordered = false
        closeBtn.imagePosition = .imageOnly
        closeBtn.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        closeBtn.dress("xmark", "Cancel cutout")
        closeBtn.contentTintColor = .white
        closeBtn.hoverInk = .white
        closeBtn.press = true
        closeBtn.wantsLayer = true
        closeBtn.layer!.cornerRadius = 13
        closeBtn.layer!.cornerCurve = .continuous
        closeBtn.layer!.backgroundColor = NSColor(white: 0.08, alpha: 0.72).cgColor
        closeBtn.layer!.borderWidth = highContrast ? 1 : 0.5
        closeBtn.layer!.borderColor = NSColor(white: 1, alpha: highContrast ? 0.55 : 0.24).cgColor
        closeBtn.toolTip = "Cancel cutout (Esc)"
        closeBtn.setAccessibilityLabel("Cancel cutout")
        closeBtn.target = closeBtn
        closeBtn.action = #selector(Press.fire)
        closeBtn.act = { [weak self] in self?.onCancel?() }
        addSubview(closeBtn)
        positionCloseButton()
        updateShapes()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Drag over the window to pin a live cutout. Press Escape to cancel.")
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    private func positionCloseButton() {
        let vis = targetRect.intersection(bounds)
        let box = vis.isNull || vis.width < 40 || vis.height < 40 ? bounds : vis
        closeBtn.frame = NSRect(x: box.maxX - 38, y: box.maxY - 38, width: 26, height: 26)
    }

    override func layout() {
        super.layout()
        positionCloseButton()
    }

    override func resetCursorRects() {
        addCursorRect(targetRect.intersection(bounds), cursor: .crosshair)
    }

    func restyle(_ theme: Theme) {
        let accent = Tokens.accent.cgColor
        scrimLayer.fillColor = NSColor(white: 0, alpha: 0.45).cgColor
        borderLayer.strokeColor = accent
        borderLayer.lineWidth = highContrast ? 2.5 : 1.5
        for h in handleLayers {
            h.backgroundColor = NSColor.white.cgColor
            h.borderColor = accent
        }
        badgeLayer.backgroundColor = Tokens.accentFill(self)
        badgeText.foregroundColor = Tokens.onAccent(self)
    }

    private func updateShapes() {
        let outer = CGMutablePath()
        outer.addRect(targetRect.intersection(bounds))
        let clipped = selection.standardized.intersection(targetRect)
        let valid = !clipped.isNull && clipped.width > 1 && clipped.height > 1
        if valid {
            outer.addRect(clipped)
            borderLayer.path = CGPath(rect: clipped, transform: nil)
            borderLayer.isHidden = false
            let corners = [
                CGPoint(x: clipped.minX, y: clipped.minY),
                CGPoint(x: clipped.maxX, y: clipped.minY),
                CGPoint(x: clipped.minX, y: clipped.maxY),
                CGPoint(x: clipped.maxX, y: clipped.maxY),
            ]
            for (h, p) in zip(handleLayers, corners) {
                h.position = p
                h.isHidden = false
            }
            let text = "\(Int(clipped.width.rounded())) \u{00D7} \(Int(clipped.height.rounded()))"
            badgeText.string = text
            let tw = (text as NSString).size(withAttributes: [.font: Tokens.font((11, .semibold, 0))]).width.rounded(
                .up)
            let bw = max(68, tw + 20)
            let bh: CGFloat = 24
            var bx = clipped.maxX - bw
            var by = clipped.minY - bh - 8
            if by < bounds.minY + 12 { by = clipped.minY + 8 }
            bx = min(max(bx, bounds.minX + 12), bounds.maxX - bw - 12)
            badgeLayer.bounds = CGRect(x: 0, y: 0, width: bw, height: bh)
            badgeLayer.position = CGPoint(x: bx + bw / 2, y: by + bh / 2)
            badgeText.bounds = CGRect(x: 0, y: 0, width: bw, height: 15)
            badgeText.position = CGPoint(x: bw / 2, y: bh / 2)
            badgeLayer.isHidden = false
        } else {
            borderLayer.isHidden = true
            for h in handleLayers { h.isHidden = true }
            badgeLayer.isHidden = true
        }
        scrimLayer.path = outer
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard targetRect.contains(p) else {
            onCancel?()
            return
        }
        dragStart = p
        selection = CGRect(origin: p, size: .zero)
        updateShapes()
    }

    override func mouseDragged(with e: NSEvent) {
        guard let start = dragStart else { return }
        let p = convert(e.locationInWindow, from: nil)
        selection = CGRect(
            x: min(start.x, p.x), y: min(start.y, p.y),
            width: abs(p.x - start.x), height: abs(p.y - start.y)
        ).intersection(targetRect)
        updateShapes()
    }

    override func mouseUp(with e: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        commitIfValid()
    }

    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 53:  // Escape
            onCancel?()
        case 36, 76:  // Return / Enter
            commitIfValid()
        default:
            super.keyDown(with: e)
        }
    }

    func commitIfValid() {
        let hadDrag = selection.width > 1 || selection.height > 1
        guard let norm = PageCutout.normalizeCropRect(selection, in: targetRect) else {
            selection = .zero
            updateShapes()
            if hadDrag { onTooSmall?() }
            return
        }
        haptic(.land)
        onCommit?(norm)
    }

    func setSelectionForTest(_ r: CGRect) {
        selection = r.intersection(targetRect)
        updateShapes()
    }
}

/// Floating live mini-card displaying a cropped slice of an existing tile's IOSurface.
/// Matches MiniPlayer's shell geometry and reuses Chrome's pre-baked 9-slice shadow (no live blur).
final class PageCutoutView: NSView {
    static let halo: CGFloat = 6, edge: CGFloat = 8, cornerEdge: CGFloat = 14, radius: CGFloat = 12
    static let barGap: CGFloat = 4, barHeight: CGFloat = 26, headerPad: CGFloat = 30

    var cutout: PageCutout
    private weak var canvas: CanvasView?
    let picture = CALayer()
    private let shadowLayer = CALayer()
    private let bar = NSView()
    private let liveDot = CALayer()
    private let titleLabel = NSTextField(labelWithString: "")
    private let divider = NSView()
    private let goBtn = Press()
    private let cropBtn = Press()
    private let closeBtn = Press()
    private var hoverOutWork: DispatchWorkItem?
    private var barShown = false
    private var grab: (start: CGPoint, originFrame: CGRect, dx: CGFloat, dy: CGFloat)?
    private var moved = false
    private var trail: [(t: Double, p: CGPoint)] = []
    private var lastShadowPic = CGRect.null

    #if HOOKS
        var testBarShown: Bool { barShown }
        var testPictureRect: CGRect { picture.contentsRect }
        var testHasContents: Bool { picture.contents != nil }
    #endif

    init(cutout: PageCutout, canvas: CanvasView, frame: CGRect) {
        self.cutout = cutout
        self.canvas = canvas
        super.init(frame: frame)
        wantsLayer = true
        layer!.zPosition = 20

        shadowLayer.contents = Chrome.shadow
        shadowLayer.contentsScale = 2
        let sc = (Chrome.margin + Chrome.radius) / Chrome.side
        shadowLayer.contentsCenter = CGRect(x: sc, y: sc, width: 2 / Chrome.side, height: 2 / Chrome.side)
        shadowLayer.actions = Chrome.still("position", "bounds", "opacity", "hidden")
        layer!.addSublayer(shadowLayer)

        picture.cornerRadius = PageCutoutView.radius
        picture.cornerCurve = .continuous
        picture.masksToBounds = true
        picture.borderWidth = Tokens.hairline
        picture.contentsGravity = .resize
        // Rule 7 (how-it-works.md): linear for magnification; trilinear only when downscaled < 60%.
        picture.magnificationFilter = .linear
        picture.minificationFilter = .linear
        picture.minificationFilterBias = -0.75
        picture.actions = Chrome.still("position", "bounds", "contentsRect", "contents", "borderColor", "borderWidth")
        layer!.addSublayer(picture)

        bar.wantsLayer = true
        bar.layer!.cornerRadius = PageCutoutView.barHeight / 2
        bar.layer!.cornerCurve = .continuous
        bar.layer!.borderWidth = Tokens.hairline
        bar.layer!.shadowColor = NSColor.black.cgColor
        bar.layer!.shadowOpacity = 0.3
        bar.layer!.shadowRadius = 8
        bar.layer!.shadowOffset = CGSize(width: 0, height: -2)
        bar.alphaValue = 0

        liveDot.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
        liveDot.cornerRadius = 3
        liveDot.actions = Chrome.still("backgroundColor")
        bar.layer!.addSublayer(liveDot)

        titleLabel.font = Tokens.font((11, .medium, 0))
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.stringValue = cutout.title
        bar.addSubview(titleLabel)

        divider.wantsLayer = true
        bar.addSubview(divider)

        let actions: [(Press, String, String, () -> Void)] = [
            (goBtn, "arrow.up.right.square", "Go to window", { [weak self] in self?.jumpToSource() }),
            (cropBtn, "crop", "Adjust crop", { [weak self] in self?.recrop() }),
            (closeBtn, "xmark", "Close cutout", { [weak self] in self?.dismiss() }),
        ]
        for (btn, sym, tip, act) in actions {
            btn.isBordered = false
            btn.imagePosition = .imageOnly
            btn.press = true
            btn.wantsLayer = true
            btn.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
            btn.dress(sym, tip)
            btn.target = btn
            btn.action = #selector(Press.fire)
            btn.act = act
            bar.addSubview(btn)
        }
        addSubview(bar)

        restyle(Settings.shared.theme)
        layoutParts()
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        )
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Live cutout of \(cutout.title)")
    }
    deinit {
        hoverOutWork?.cancel()
    }
    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        layoutParts()
    }

    private func layoutParts() {
        let h = PageCutoutView.halo
        let pic = CGRect(
            x: h, y: h,
            width: max(0, bounds.width - 2 * h),
            height: max(0, bounds.height - h - PageCutoutView.headerPad))
        picture.frame = pic
        if pic != lastShadowPic {
            lastShadowPic = pic
            shadowLayer.frame = pic.insetBy(dx: -Chrome.margin, dy: -Chrome.margin)
            updateMinificationFilter()
        }
        let buttonsW: CGFloat = 3 * 22 + 4
        let maxTitleW = max(24, min(140, pic.width - buttonsW - 36))
        let measured = (titleLabel.stringValue as NSString).size(withAttributes: [.font: titleLabel.font!]).width
        let tw = min(maxTitleW, measured.rounded(.up) + 2)
        let barW = min(max(120, 10 + 6 + 6 + tw + 8 + 1 + 4 + buttonsW + 4), max(120, pic.width))
        let barX = (pic.midX - barW / 2).rounded()
        let barY = (pic.maxY + PageCutoutView.barGap).rounded()
        bar.frame = NSRect(x: barX, y: barY, width: barW, height: PageCutoutView.barHeight)
        liveDot.position = CGPoint(x: 13, y: PageCutoutView.barHeight / 2)
        let labelW = max(0, barW - (22 + 8 + 1 + 4 + buttonsW + 4))
        titleLabel.frame = NSRect(x: 22, y: 6, width: labelW, height: 14)
        var x = barW - 4 - buttonsW
        divider.frame = NSRect(x: x - 5, y: 6, width: 1, height: 14)
        for btn in [goBtn, cropBtn, closeBtn] {
            btn.frame = NSRect(x: x, y: 2, width: 22, height: 22)
            x += 23
        }
        bar.layer?.shadowPath = CGPath(
            roundedRect: bar.bounds, cornerWidth: PageCutoutView.barHeight / 2,
            cornerHeight: PageCutoutView.barHeight / 2, transform: nil)
    }

    func restyle(_ theme: Theme) {
        let light = theme.light
        let ink = theme.ink
        shadowLayer.isHidden = solidMaterials
        shadowLayer.opacity = light ? 0.28 : 0.65
        picture.borderWidth = highContrast ? 1.0 : Tokens.hairline
        picture.borderColor = ink.withAlphaComponent(highContrast ? 0.5 : (light ? 0.14 : 0.18)).cgColor
        bar.layer?.backgroundColor = Tokens.hudFill(light: light).cgColor
        bar.layer?.borderColor = ink.withAlphaComponent(highContrast ? 0.5 : (light ? 0.14 : 0.18)).cgColor
        bar.layer?.borderWidth = highContrast ? 1.0 : Tokens.hairline
        bar.layer?.shadowOpacity = solidMaterials ? 0 : (light ? 0.16 : 0.35)
        liveDot.backgroundColor = (Tokens.tileColour(named: "Green") ?? Tokens.accent).cgColor
        titleLabel.textColor = ink.withAlphaComponent(Tokens.inkPrimary)
        divider.layer?.backgroundColor = ink.withAlphaComponent(0.16).cgColor
        for b in [goBtn, cropBtn, closeBtn] {
            b.contentTintColor = ink.withAlphaComponent(b === closeBtn ? Tokens.inkSecondary : Tokens.inkPrimary)
            b.hoverInk = ink
        }
    }

    private func updateMinificationFilter() {
        let pixels = window?.backingScaleFactor ?? 2
        let want: CALayerContentsFilter
        if let s = picture.contents as? IOSurface {
            let srcPx = CGFloat(s.width) * picture.contentsRect.width
            want = (picture.frame.width * pixels >= 0.6 * srcPx) ? .linear : .trilinear
        } else {
            want = .linear
        }
        if picture.minificationFilter != want { picture.minificationFilter = want }
    }

    /// Updates live image contents directly from the source tile's existing IOSurface/CGImage.
    /// Zero extra capture streams and zero offscreen cropping.
    func sync(from tile: Tile?, concealed: Bool) {
        let visible = PageCutout.shouldShow(
            tilePresent: tile != nil, tileClosing: tile?.closing ?? false, tileConcealed: concealed)
        guard visible, let tile else {
            isHidden = true
            return
        }
        isHidden = false
        picture.contents = tile.layer.contents
        picture.contentsRect = PageCutout.contentsRect(for: cutout.normRect, tileContentsRect: tile.layer.contentsRect)
        updateMinificationFilter()
        let title = canvas?.title(tile, profile: false) ?? cutout.title
        if !title.isEmpty, title != cutout.title {
            cutout.title = title
            titleLabel.stringValue = title
            setAccessibilityLabel("Live cutout of \(title)")
            layoutParts()
        }
    }

    func setBarVisible(_ show: Bool, animated: Bool = true) {
        hoverOutWork?.cancel()
        hoverOutWork = nil
        guard barShown != show else { return }
        barShown = show
        let duration = animated ? (show ? Tokens.hoverIn : Tokens.hoverOut) : 0.001
        NSAnimationContext.runAnimationGroup {
            $0.duration = duration
            $0.timingFunction = easeOut
            bar.animator().alphaValue = show ? 1 : 0
        }
    }

    override func mouseEntered(with e: NSEvent) {
        setBarVisible(true)
    }

    override func mouseMoved(with e: NSEvent) {
        hoverOutWork?.cancel()
        hoverOutWork = nil
        if !barShown { setBarVisible(true) }
    }

    override func mouseExited(with e: NSEvent) {
        hoverOutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.setBarVisible(false) }
        hoverOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    private func resizeEdge(at p: CGPoint) -> (dx: CGFloat, dy: CGFloat) {
        let h = PageCutoutView.halo
        let pic = CGRect(
            x: h, y: h,
            width: max(0, bounds.width - 2 * h),
            height: max(0, bounds.height - h - PageCutoutView.headerPad))
        guard pic.insetBy(dx: -h, dy: -h).contains(p) else { return (0, 0) }
        let e = PageCutoutView.edge
        let c = PageCutoutView.cornerEdge
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if p.x - pic.minX <= e { dx = -1 } else if pic.maxX - p.x <= e { dx = 1 }
        if p.y - pic.minY <= e { dy = -1 } else if pic.maxY - p.y <= e { dy = 1 }
        if dx == 0, dy == 0 {
            if p.x - pic.minX <= c, p.y - pic.minY <= c { return (-1, -1) }
            if pic.maxX - p.x <= c, p.y - pic.minY <= c { return (1, -1) }
            if p.x - pic.minX <= c, pic.maxY - p.y <= c { return (-1, 1) }
            if pic.maxX - p.x <= c, pic.maxY - p.y <= c { return (1, 1) }
        }
        return (dx, dy)
    }

    override func mouseDown(with e: NSEvent) {
        guard let sv = superview else { return }
        let local = convert(e.locationInWindow, from: nil)
        let r = resizeEdge(at: local)
        let sp = sv.convert(e.locationInWindow, from: nil)
        grab = (sp, frame, r.dx, r.dy)
        moved = false
        trail = [(CACurrentMediaTime(), sp)]
    }

    override func mouseDragged(with e: NSEvent) {
        guard let g = grab, let sv = superview else { return }
        let p = sv.convert(e.locationInWindow, from: nil)
        let dx = p.x - g.start.x
        let dy = p.y - g.start.y
        if hypot(dx, dy) >= 3 { moved = true }
        guard moved else { return }
        let now = CACurrentMediaTime()
        trail.append((now, p))
        if trail.count > 6 { trail.removeFirst(trail.count - 6) }
        if g.dx == 0, g.dy == 0 {
            let next = CGRect(
                x: g.originFrame.minX + dx, y: g.originFrame.minY + dy, width: g.originFrame.width,
                height: g.originFrame.height)
            let picAspect = max(0.25, g.originFrame.width / max(1, g.originFrame.height))
            frame = PageCutout.clampedCardFrame(next, aspect: picAspect, in: sv.bounds)
            return
        }
        var f = g.originFrame
        if g.dx < 0 {
            f.origin.x += dx
            f.size.width -= dx
        } else if g.dx > 0 {
            f.size.width += dx
        }
        if g.dy < 0 {
            f.origin.y += dy
            f.size.height -= dy
        } else if g.dy > 0 {
            f.size.height += dy
        }
        let aspect =
            cutout.keepAspect ? (g.originFrame.width / max(1, g.originFrame.height)) : (f.width / max(1, f.height))
        frame = PageCutout.clampedCardFrame(f, aspect: aspect, in: sv.bounds)
        layoutParts()
    }

    override func mouseUp(with e: NSEvent) {
        guard let g = grab, let sv = superview else { return }
        grab = nil
        if !moved {
            jumpToSource()
            return
        }
        if g.dx == 0, g.dy == 0, !calm, trail.count >= 2, let first = trail.first, let last = trail.last {
            let dt = last.t - first.t
            if dt > 0.008 {
                let vx = (last.p.x - first.p.x) / dt
                let vy = (last.p.y - first.p.y) / dt
                // Exponential projection matching Apple's 0.998 deceleration rate.
                let factor: CGFloat = 0.22
                let targetOrigin = CGPoint(x: frame.minX + vx * factor, y: frame.minY + vy * factor)
                let projected = CGRect(origin: targetOrigin, size: frame.size)
                let clamped = PageCutout.clampedCardFrame(
                    projected, aspect: frame.width / max(1, frame.height), in: sv.bounds)
                if clamped.origin != frame.origin {
                    let from = frame.origin
                    frame = clamped
                    if let l = layer {
                        let a = Tokens.spring("position", Tokens.miniThrow)
                        a.fromValue = NSValue(point: from)
                        a.toValue = NSValue(point: clamped.origin)
                        l.add(a, forKey: "throw")
                    }
                }
            }
        }
        cutout.frame = frame
        canvas?.persistCutoutFrame(cutout)
        haptic(.land)
    }

    override func rightMouseDown(with e: NSEvent) {
        let m = NSMenu()
        let go = NSMenuItem(title: "Go to Window", action: #selector(menuGo), keyEquivalent: "")
        go.target = self
        let crop = NSMenuItem(title: "Adjust Crop\u{2026}", action: #selector(menuCrop), keyEquivalent: "")
        crop.target = self
        let aspect = NSMenuItem(title: "Keep Aspect Ratio", action: #selector(menuAspect), keyEquivalent: "")
        aspect.state = cutout.keepAspect ? .on : .off
        aspect.target = self
        let close = NSMenuItem(title: "Close Cutout", action: #selector(menuClose), keyEquivalent: "")
        close.target = self
        for item in [go, crop, aspect, NSMenuItem.separator(), close] { m.addItem(item) }
        NSMenu.popUpContextMenu(m, with: e, for: self)
    }

    @objc private func menuGo() { jumpToSource() }
    @objc private func menuCrop() { recrop() }
    @objc private func menuAspect() {
        cutout.keepAspect.toggle()
        canvas?.persistCutoutFrame(cutout)
    }
    @objc private func menuClose() { dismiss() }

    private func jumpToSource() {
        guard let canvas, let tile = canvas.tiles[cutout.tileID], !tile.closing else { return }
        canvas.jump(to: tile)
    }

    private func recrop() {
        guard let canvas, let tile = canvas.tiles[cutout.tileID], !tile.closing else { return }
        let id = cutout.id
        canvas.startCutoutCrop(for: tile) { [weak canvas] norm in
            canvas?.updatePageCutout(id, normRect: norm)
        }
    }

    private func dismiss() {
        canvas?.removePageCutout(cutout.id)
    }
}

extension CanvasView {
    /// Starts the drag-crop overlay over `tile`. Releasing a drag (>= 80x60 pt) pins a floating live cutout.
    func startCutoutCrop(for tile: Tile, onCommit: ((CGRect) -> Void)? = nil) {
        cancelCutoutCrop()
        guard tiles[tile.id] === tile, !tile.closing, !isConcealed(tile), tile.paused != .concealed else { return }
        let targetRect = cam.toView(tile.layer.frame).intersection(bounds)
        guard !targetRect.isNull, targetRect.width >= PageCutout.minCropPoints.width,
            targetRect.height >= PageCutout.minCropPoints.height
        else { return }
        let overlay = CutoutCropOverlay(frame: bounds, tileID: tile.id, targetRect: targetRect)
        overlay.onCommit = { [weak self, weak tile] norm in
            guard let self else { return }
            let sourceRect = overlay.currentSelectionRect
            self.cancelCutoutCrop()
            if let onCommit {
                onCommit(norm)
            } else if let tile {
                _ = self.addPageCutout(
                    tileID: tile.id, normRect: norm, title: self.title(tile, profile: false),
                    fromCropRect: sourceRect.isEmpty ? nil : sourceRect)
            }
        }
        overlay.onCancel = { [weak self] in self?.cancelCutoutCrop() }
        overlay.onTooSmall = { [weak self] in
            self?.showToast("Drag a larger area (at least 80 \u{00D7} 60 pt).")
        }
        addSubview(overlay)
        window?.makeFirstResponder(overlay)
        cutoutHost(for: self).cropOverlay = overlay
    }

    func cancelCutoutCrop() {
        let host = cutoutHost(for: self)
        guard let overlay = host.cropOverlay else { return }
        host.cropOverlay = nil
        overlay.removeFromSuperview()
        if modal == nil, newWindowPopover == nil { window?.makeFirstResponder(self) }
    }

    var isCutoutCropActive: Bool {
        cutoutHost(for: self).cropOverlay != nil
    }

    /// Pins a live cutout backed directly by the source tile's existing IOSurface (0 extra SCStreams).
    @discardableResult
    func addPageCutout(
        tileID: CGWindowID, normRect: CGRect, title: String? = nil, frame: CGRect? = nil,
        fromCropRect: CGRect? = nil
    ) -> PageCutout? {
        guard let tile = tiles[tileID], !tile.closing else { return nil }
        let host = cutoutHost(for: self)
        let clampedNorm = PageCutout.clampNormRect(normRect)
        let label = (title?.isEmpty == false ? title! : self.title(tile, profile: false))
        let identity = PageCutout.identityKey(
            tileID: tileID, bundleID: tile.app?.bundleIdentifier, profile: tile.profile, title: label)
        let sourceW = max(1, tile.size.width * clampedNorm.width)
        let sourceH = max(1, tile.size.height * clampedNorm.height)
        let aspect = sourceW / sourceH
        let defaultW = min(280, max(PageCutout.minCardSize.width, sourceW * 0.5))
        let defaultH = defaultW / aspect
        let offset = CGFloat(host.order.count % 5) * 18
        let rawFrame =
            frame
            ?? CGRect(
                x: bounds.maxX - defaultW - 24 - offset,
                y: bounds.minY + 24 + offset,
                width: defaultW + 2 * PageCutoutView.halo,
                height: defaultH + PageCutoutView.halo + PageCutoutView.headerPad)
        let cardFrame = PageCutout.clampedCardFrame(rawFrame, aspect: aspect, in: bounds)
        let cutout = PageCutout(
            id: UUID(), tileID: tileID, identityKey: identity, normRect: clampedNorm, title: label,
            frame: cardFrame, keepAspect: true)
        host.cutouts[cutout.id] = cutout
        host.order.append(cutout.id)
        let view = PageCutoutView(cutout: cutout, canvas: self, frame: cardFrame)
        view.sync(from: tile, concealed: isConcealed(tile) || tile.paused == .concealed)
        addSubview(view)
        host.views[cutout.id] = view
        if !calm, let cropRect = fromCropRect, let l = view.layer {
            let dx = cropRect.midX - cardFrame.midX
            let dy = cropRect.midY - cardFrame.midY
            let sx = max(0.35, min(2.0, cropRect.width / max(1, cardFrame.width)))
            let sy = max(0.35, min(2.0, cropRect.height / max(1, cardFrame.height)))
            let cx = cardFrame.width / 2
            let cy = cardFrame.height / 2
            let start = CATransform3DTranslate(
                CATransform3DScale(CATransform3DMakeTranslation(dx + cx, dy + cy, 0), sx, sy, 1),
                -cx, -cy, 0)
            let a = Tokens.spring("transform", Tokens.miniMove)
            a.fromValue = NSValue(caTransform3D: start)
            a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            l.add(a, forKey: "appearFromCrop")
        }
        host.store.save(host.order.compactMap { host.cutouts[$0] })
        haptic(.land)
        return cutout
    }

    func updatePageCutout(_ id: UUID, normRect: CGRect) {
        let host = cutoutHost(for: self)
        guard var cutout = host.cutouts[id] else { return }
        cutout.normRect = PageCutout.clampNormRect(normRect)
        host.cutouts[id] = cutout
        if let v = host.views[id] {
            v.cutout = cutout
            let t = tiles[cutout.tileID]
            v.sync(from: t, concealed: t.map { isConcealed($0) || $0.paused == .concealed } ?? false)
        }
        host.store.save(host.order.compactMap { host.cutouts[$0] })
    }

    func removePageCutout(_ id: UUID) {
        let host = cutoutHost(for: self)
        host.cutouts[id] = nil
        host.order.removeAll { $0 == id }
        host.views.removeValue(forKey: id)?.removeFromSuperview()
        host.store.save(host.order.compactMap { host.cutouts[$0] })
    }

    /// Updates every floating cutout from its source tile's existing IOSurface and auto-hides closed/concealed ones.
    /// Zero timers: called whenever a source tile presents a frame or the canvas resizes.
    func syncPageCutouts() {
        let host = cutoutHost(for: self)
        guard !host.order.isEmpty else { return }
        for id in host.order {
            guard let cutout = host.cutouts[id], let v = host.views[id] else { continue }
            let tile = tiles[cutout.tileID]
            let hidden = tile.map { isConcealed($0) || $0.paused == .concealed } ?? true
            v.sync(from: tile, concealed: hidden)
        }
    }

    func restylePageCutouts(_ theme: Theme) {
        let host = cutoutHost(for: self)
        host.cropOverlay?.restyle(theme)
        for v in host.views.values { v.restyle(theme) }
    }

    /// Restores persisted cutouts matching currently open tiles. Keeps unmatched entries pending so cutouts
    /// whose tiles finish arriving after the first `updateLOD()` still restore automatically.
    func restorePageCutouts(using store: PageCutoutStore? = nil) {
        let host = cutoutHost(for: self)
        if let store {
            host.store = store
            host.loadedFromStore = false
        }
        if !host.loadedFromStore {
            host.loadedFromStore = true
            host.pendingRestore = host.store.load()
        }
        guard !host.pendingRestore.isEmpty else { return }
        var remaining: [PageCutout] = []
        for saved in host.pendingRestore {
            guard host.cutouts[saved.id] == nil else { continue }
            let matchedTile =
                tiles[saved.tileID]
                ?? tiles.values.first { t in
                    PageCutout.identityKey(
                        tileID: t.id, bundleID: t.app?.bundleIdentifier, profile: t.profile,
                        title: title(t, profile: false)) == saved.identityKey
                }
            guard let tile = matchedTile else {
                remaining.append(saved)
                continue
            }
            var restored = saved
            restored.tileID = tile.id
            let frame = PageCutout.clampedCardFrame(
                restored.frame ?? CGRect(x: bounds.maxX - 280, y: 24, width: 256, height: 180),
                aspect: max(
                    0.25,
                    (tile.size.width * restored.normRect.width) / max(1, tile.size.height * restored.normRect.height)),
                in: bounds)
            restored.frame = frame
            host.cutouts[restored.id] = restored
            host.order.append(restored.id)
            let view = PageCutoutView(cutout: restored, canvas: self, frame: frame)
            view.sync(from: tile, concealed: isConcealed(tile) || tile.paused == .concealed)
            addSubview(view)
            host.views[restored.id] = view
        }
        host.pendingRestore = remaining
    }

    fileprivate func persistCutoutFrame(_ cutout: PageCutout) {
        let host = cutoutHost(for: self)
        guard host.cutouts[cutout.id] != nil else { return }
        host.cutouts[cutout.id] = cutout
        host.store.save(host.order.compactMap { host.cutouts[$0] })
    }

    func pageCutoutsCount() -> Int { cutoutHost(for: self).order.count }
    func pageCutoutView(id: UUID) -> PageCutoutView? { cutoutHost(for: self).views[id] }

    func hitPageCutout(at p: NSPoint) -> Bool {
        let host = cutoutHost(for: self)
        if let crop = host.cropOverlay, !crop.isHidden, crop.alphaValue > 0.01, crop.frame.contains(p) {
            return true
        }
        guard !host.views.isEmpty else { return false }
        for view in host.views.values where !view.isHidden && view.alphaValue > 0.01 && view.frame.contains(p) {
            return true
        }
        return false
    }
    func cutoutCropOverlay() -> CutoutCropOverlay? { cutoutHost(for: self).cropOverlay }
}
