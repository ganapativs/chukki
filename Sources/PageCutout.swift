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
    /// Session-only marker for cutouts created from private/incognito windows (never persisted to disk).
    var isPrivate: Bool = false

    private enum CodingKeys: String, CodingKey {
        case id, tileID, identityKey, normRect, title, frame, keepAspect
    }

    init(
        id: UUID, tileID: CGWindowID, identityKey: String, normRect: CGRect, title: String,
        frame: CGRect? = nil, keepAspect: Bool = true, isPrivate: Bool = false
    ) {
        self.id = id
        self.tileID = tileID
        self.identityKey = identityKey
        self.normRect = normRect
        self.title = title
        self.frame = frame
        self.keepAspect = keepAspect
        self.isPrivate = isPrivate
    }

    static let minCropPoints = CGSize(width: 80, height: 60)
    static let minPictureSize = CGSize(width: 120, height: 48)
    static let maxPictureSize = CGSize(width: 520, height: 380)
    static let minAspect: CGFloat = 0.2
    static let maxAspect: CGFloat = 8.0
    static let cardPadW: CGFloat = 2 * PageCutoutView.halo
    static let cardPadH: CGFloat = PageCutoutView.halo + PageCutoutView.headerPad
    static let minCardSize = CGSize(
        width: minPictureSize.width + cardPadW, height: minPictureSize.height + cardPadH)
    static let maxCardSize = CGSize(
        width: maxPictureSize.width + cardPadW, height: maxPictureSize.height + cardPadH)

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

    /// True pixel aspect ratio of the cropped region inside a window of `tileSize`, clamped to `0.2...8.0`.
    static func sourceAspect(normRect: CGRect, tileSize: CGSize) -> CGFloat {
        let clamped = clampNormRect(normRect)
        let tw = tileSize.width.isFinite && tileSize.width > 0 ? tileSize.width : 1
        let th = tileSize.height.isFinite && tileSize.height > 0 ? tileSize.height : 1
        let raw = (tw * clamped.width) / max(1, th * clamped.height)
        guard raw.isFinite, raw > 0 else { return 1.5 }
        return max(minAspect, min(raw, maxAspect))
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

    /// Converts a y-down normalized [0, 1] crop rect back into AppKit y-up view coordinates inside `container`.
    static func denormalizeCropRect(_ normRect: CGRect, in container: CGRect) -> CGRect {
        let n = clampNormRect(normRect)
        return CGRect(
            x: container.minX + n.minX * container.width,
            y: container.maxY - n.maxY * container.height,
            width: n.width * container.width,
            height: n.height * container.height)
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

    /// Computes a clamped resting outer card frame whose INNER picture rect matches `aspect` (`0.2...8.0`)
    /// inside `bounds` minus `margin`. Applying the ratio to the inner rect prevents wide/tall crops from squashing
    /// once `halo` and `headerPad` are subtracted.
    static func clampedCardFrame(_ proposed: CGRect, aspect: CGFloat, in bounds: CGRect, margin: CGFloat = 20) -> CGRect
    {
        let safeAspect = max(minAspect, min(aspect.isFinite && aspect > 0 ? aspect : 1.5, maxAspect))
        let usable = bounds.insetBy(dx: margin, dy: margin)
        let availPicW = max(1, usable.width - cardPadW)
        let availPicH = max(1, usable.height - cardPadH)
        let maxW = min(maxPictureSize.width, availPicW)
        let maxH = min(maxPictureSize.height, availPicH)
        let wMax = max(1, min(maxW, maxH * safeAspect))
        let wMin = min(wMax, max(minPictureSize.width, minPictureSize.height * safeAspect))
        let rawPicW = proposed.width.isFinite ? proposed.width - cardPadW : wMin
        let picW = min(max(rawPicW, wMin), wMax)
        let picH = picW / safeAspect
        let w = (picW.rounded() + cardPadW)
        let h = (picH.rounded() + cardPadH)
        let propX = proposed.minX.isFinite ? proposed.minX : usable.minX
        let propY = proposed.minY.isFinite ? proposed.minY : usable.minY
        let x = min(max(propX, usable.minX), max(usable.minX, usable.maxX - w))
        let y = min(max(propY, usable.minY), max(usable.minY, usable.maxY - h))
        return CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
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
    /// Generation token bumped on every crop start/cancel so deferred post-flight mounts abort cleanly.
    var cropGen: UInt64 = 0
    var pendingCropTileID: CGWindowID?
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
    /// Full unclipped tile rect in view coordinates so crop normalization stays exact even if Pan/Zoom is locked.
    let fullTileRect: CGRect
    let closeBtn = Press()
    var onCommit: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    var onTooSmall: (() -> Void)?

    private let scrimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let handleLayers: [CAShapeLayer] = (0..<4).map { _ in CAShapeLayer() }
    private let badgeLayer = CALayer()
    private let badgeText = CATextLayer()
    private let cuePill = NSView()
    private let cueLabel = NSTextField(labelWithString: "Drag to crop \u{00B7} Esc to cancel")
    private var cueDismissed = false
    private var dragStart: CGPoint?
    private var selection: CGRect = .zero

    var currentSelectionRect: CGRect { selection.standardized.intersection(targetRect) }

    #if HOOKS
        var testSelection: CGRect { selection }
        var testBadgeString: String { badgeText.string as? String ?? "" }
    #endif

    init(
        frame: CGRect, tileID: CGWindowID, targetRect: CGRect, fullTileRect: CGRect? = nil,
        initialSelection: CGRect? = nil
    ) {
        self.tileID = tileID
        self.targetRect = targetRect
        self.fullTileRect = fullTileRect ?? targetRect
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

        cuePill.wantsLayer = true
        cuePill.layer!.cornerRadius = 12
        cuePill.layer!.cornerCurve = .continuous
        cuePill.layer!.borderWidth = Tokens.hairline
        cueLabel.font = Tokens.font((11.5, .medium, 0))
        cueLabel.alignment = .center
        cuePill.addSubview(cueLabel)
        addSubview(cuePill)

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
        if let initialSelection {
            selection = initialSelection.standardized.intersection(targetRect)
        }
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
        let cw: CGFloat = 204
        let ch: CGFloat = 24
        let topSafe = (superview as? CanvasView)?.centeredTopSafeInset() ?? 16
        let cy = min(box.maxY - ch - 12, bounds.height - topSafe - ch - 4)
        cuePill.frame = NSRect(x: ((bounds.width - cw) / 2).rounded(), y: max(12, cy.rounded()), width: cw, height: ch)
        cueLabel.frame = NSRect(x: 10, y: 4, width: cw - 20, height: 16)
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
        let bg = Tokens.hudFill(light: theme.light)
        cuePill.layer?.backgroundColor = bg.cgColor
        cuePill.layer?.borderColor = theme.ink.withAlphaComponent(highContrast ? 0.5 : 0.16).cgColor
        cuePill.layer?.borderWidth = highContrast ? 1.0 : Tokens.hairline
        cueLabel.textColor = theme.ink.withAlphaComponent(Tokens.inkPrimary)
    }

    private func updateShapes() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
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
        if !cueDismissed {
            cueDismissed = true
            NSAnimationContext.runAnimationGroup({
                $0.duration = Tokens.time(0.12)
                $0.timingFunction = Tokens.uiEaseOut
                cuePill.animator().alphaValue = 0
            }) { [weak self] in
                self?.cuePill.isHidden = true
            }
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
        guard let norm = PageCutout.normalizeCropRect(selection, in: fullTileRect) else {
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
    static let buttonSymbols = ["crop", "pip.exit", "xmark"]

    enum CutoutHitZone: Equatable {
        case outside
        case bar
        case bridge
        case resize(dx: CGFloat, dy: CGFloat)
        case body

        var resizeDirection: (dx: CGFloat, dy: CGFloat)? {
            if case .resize(let dx, let dy) = self { return (dx, dy) }
            return nil
        }
    }

    /// Spatial hit classifier shared by `hitTest`, `takesPointer(at:)`, `mouseDown`, and `resetCursorRects`.
    /// Covers the exterior resize halo, interior edges/corners, visible floating pill, and the 4 pt bridge below it,
    /// while excluding transparent header wings left and right of the pill.
    static func classifyHit(
        local p: CGPoint, bounds: CGRect, barFrame: CGRect, barVisible: Bool,
        inset: CGFloat = edge, corner: CGFloat = cornerEdge
    ) -> CutoutHitZone {
        let h = halo
        let pic = CGRect(
            x: h, y: h,
            width: max(0, bounds.width - 2 * h),
            height: max(0, bounds.height - h - headerPad))
        guard pic.width > 0, pic.height > 0 else { return .outside }
        if barVisible, !barFrame.isEmpty {
            let barHit = CGRect(
                x: barFrame.minX - 2, y: barFrame.minY,
                width: barFrame.width + 4, height: barFrame.height + 2)
            if barHit.contains(p) { return .bar }
            let bridge = CGRect(
                x: barFrame.minX - 2, y: pic.maxY,
                width: barFrame.width + 4, height: max(0, barFrame.minY - pic.maxY))
            if bridge.contains(p) { return .bridge }
        }
        let outer = pic.insetBy(dx: -h, dy: -h)
        guard outer.contains(p) else { return .outside }
        let leftDist = p.x - pic.minX
        let rightDist = pic.maxX - p.x
        let bottomDist = p.y - pic.minY
        let topDist = pic.maxY - p.y
        let c = min(corner, min(pic.width, pic.height) * 0.35)
        let e = min(inset, min(pic.width, pic.height) * 0.25)
        let nearLeftC = leftDist < c
        let nearRightC = rightDist < c
        let nearBottomC = bottomDist < c
        let nearTopC = topDist < c
        if nearLeftC && nearBottomC { return .resize(dx: -1, dy: -1) }
        if nearRightC && nearBottomC { return .resize(dx: 1, dy: -1) }
        if nearLeftC && nearTopC { return .resize(dx: -1, dy: 1) }
        if nearRightC && nearTopC { return .resize(dx: 1, dy: 1) }
        if leftDist < e { return .resize(dx: -1, dy: 0) }
        if rightDist < e { return .resize(dx: 1, dy: 0) }
        if bottomDist < e { return .resize(dx: 0, dy: -1) }
        if topDist < e { return .resize(dx: 0, dy: 1) }
        return .body
    }

    var cutout: PageCutout
    private weak var canvas: CanvasView?
    let picture = CALayer()
    private let shadowLayer = CALayer()
    private let bar = NSView()
    private let liveDot = CALayer()
    private let titleLabel = NSTextField(labelWithString: "")
    private let divider = NSView()
    private let cropBtn = Press()
    private let goBtn = Press()
    private let closeBtn = Press()
    private var hoverOutWork: DispatchWorkItem?
    private var barShown = false
    private var sourcePaused = false
    private var barSlideGen: UInt64 = 0
    private var dragCursorPushed = false
    private var grab: (start: CGPoint, originFrame: CGRect, dx: CGFloat, dy: CGFloat)?
    private var moved = false
    private var trail: [(t: Double, p: CGPoint)] = []
    private var lastShadowPic = CGRect.null
    private var lastBarShadowSize = CGSize.zero
    private var lastSourceSize: CGSize = .zero

    #if HOOKS
        var testBarShown: Bool { barShown }
        var testBarFrame: CGRect { bar.frame }
        var testBarButtons: [Press] { [cropBtn, goBtn, closeBtn] }
        var testBarButtonSymbols: [String] { [cropBtn, goBtn, closeBtn].map { $0.identifier?.rawValue ?? "" } }
        var testPictureRect: CGRect { picture.contentsRect }
        var testPictureFrame: CGRect { picture.frame }
        var testHasContents: Bool { picture.contents != nil }
        func testToggleAspect() { menuAspect() }
        func testRecrop() { recrop() }
    #endif

    /// True when `canvasPoint` falls on the cutout picture, resize halo, or visible pill (plus bridge),
    /// excluding the transparent header wings left and right of the pill.
    func takesPointer(at canvasPoint: CGPoint) -> Bool {
        guard !isHidden, alphaValue > 0.01 else { return false }
        let local =
            superview.map { convert(canvasPoint, from: $0) }
            ?? CGPoint(x: canvasPoint.x - frame.minX, y: canvasPoint.y - frame.minY)
        return Self.classifyHit(
            local: local, bounds: bounds, barFrame: bar.frame,
            barVisible: barShown || bar.alphaValue > 0.05) != .outside
    }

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
        liveDot.actions = Chrome.still("backgroundColor", "position", "hidden")
        bar.layer!.addSublayer(liveDot)

        titleLabel.font = Tokens.font((11, .medium, 0))
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.stringValue = cutout.title
        bar.addSubview(titleLabel)

        divider.wantsLayer = true
        bar.addSubview(divider)

        // Match MiniPlayer.pipBar button order, sizing (24x22), and symbol weights.
        let actions: [(Press, String, String, CGFloat, () -> Void)] = [
            (cropBtn, "crop", "Adjust crop", 11, { [weak self] in self?.recrop() }),
            (goBtn, "pip.exit", "Go to window", 10.5, { [weak self] in self?.jumpToSource() }),
            (closeBtn, "xmark", "Close cutout", 10, { [weak self] in self?.dismiss() }),
        ]
        for (btn, sym, tip, ptSize, act) in actions {
            btn.identifier = NSUserInterfaceItemIdentifier(sym)
            btn.isBordered = false
            btn.imagePosition = .imageOnly
            btn.press = true
            btn.wantsLayer = true
            btn.symbolConfiguration = .init(pointSize: ptSize, weight: .semibold)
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
        popDragCursorIfNeeded()
    }
    required init?(coder: NSCoder) { nil }

    private func popDragCursorIfNeeded() {
        guard dragCursorPushed else { return }
        dragCursorPushed = false
        NSCursor.pop()
    }

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    override func hitTest(_ p: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.01 else { return nil }
        let local =
            superview.map { $0.convert(p, to: self) }
            ?? CGPoint(x: p.x - frame.minX, y: p.y - frame.minY)
        let zone = Self.classifyHit(
            local: local, bounds: bounds, barFrame: bar.frame,
            barVisible: barShown || bar.alphaValue > 0.05)
        switch zone {
        case .outside:
            return nil
        case .bar:
            let h = super.hitTest(p)
            return h is Press ? h : self
        case .bridge, .resize, .body:
            return self
        }
    }

    override func resetCursorRects() {
        guard #available(macOS 15.0, *) else { return }
        let h = PageCutoutView.halo
        let e = PageCutoutView.edge
        let c = PageCutoutView.cornerEdge
        let pic = picture.frame
        guard pic.width > 0, pic.height > 0 else { return }
        let outer = pic.insetBy(dx: -h, dy: -h)
        let cw = min(h + c, pic.width * 0.45)
        let ch = min(h + c, pic.height * 0.45)
        let ew = h + e
        let eEff = min(e, min(pic.width, pic.height) * 0.25)
        addCursorRect(
            NSRect(x: outer.minX, y: outer.minY, width: cw, height: ch),
            cursor: .frameResize(position: .bottomLeft, directions: .all))
        addCursorRect(
            NSRect(x: outer.maxX - cw, y: outer.minY, width: cw, height: ch),
            cursor: .frameResize(position: .bottomRight, directions: .all))
        addCursorRect(
            NSRect(x: outer.minX, y: outer.maxY - ch, width: cw, height: ch),
            cursor: .frameResize(position: .topLeft, directions: .all))
        addCursorRect(
            NSRect(x: outer.maxX - cw, y: outer.maxY - ch, width: cw, height: ch),
            cursor: .frameResize(position: .topRight, directions: .all))
        let midW = max(0, outer.width - 2 * cw)
        let midH = max(0, outer.height - 2 * ch)
        if midH > 0 {
            addCursorRect(
                NSRect(x: outer.minX, y: outer.minY + ch, width: ew, height: midH),
                cursor: .frameResize(position: .left, directions: .all))
            addCursorRect(
                NSRect(x: outer.maxX - ew, y: outer.minY + ch, width: ew, height: midH),
                cursor: .frameResize(position: .right, directions: .all))
        }
        if midW > 0 {
            addCursorRect(
                NSRect(x: outer.minX + cw, y: outer.minY, width: midW, height: ew),
                cursor: .frameResize(position: .bottom, directions: .all))
            if barShown, bar.superview === self {
                let leftSpan = max(0, bar.frame.minX - 2 - (outer.minX + cw))
                if leftSpan > 0 {
                    addCursorRect(
                        NSRect(x: outer.minX + cw, y: outer.maxY - ew, width: leftSpan, height: ew),
                        cursor: .frameResize(position: .top, directions: .all))
                }
                let barSpanStart = max(outer.minX + cw, bar.frame.minX - 2)
                let barSpanEnd = min(outer.maxX - cw, bar.frame.maxX + 2)
                if barSpanEnd > barSpanStart, eEff > 0 {
                    addCursorRect(
                        NSRect(x: barSpanStart, y: pic.maxY - eEff, width: barSpanEnd - barSpanStart, height: eEff),
                        cursor: .frameResize(position: .top, directions: .all))
                }
                let rightStart = max(outer.minX + cw, bar.frame.maxX + 2)
                let rightSpan = max(0, outer.maxX - cw - rightStart)
                if rightSpan > 0 {
                    addCursorRect(
                        NSRect(x: rightStart, y: outer.maxY - ew, width: rightSpan, height: ew),
                        cursor: .frameResize(position: .top, directions: .all))
                }
            } else {
                addCursorRect(
                    NSRect(x: outer.minX + cw, y: outer.maxY - ew, width: midW, height: ew),
                    cursor: .frameResize(position: .top, directions: .all))
            }
        }
        let bodyRect = pic.insetBy(dx: eEff, dy: eEff)
        if bodyRect.width > 0, bodyRect.height > 0 {
            addCursorRect(bodyRect, cursor: .openHand)
        }
        if barShown, bar.superview === self {
            let gripW = max(0, divider.frame.minX)
            if gripW > 0 {
                addCursorRect(
                    NSRect(x: bar.frame.minX, y: bar.frame.minY, width: gripW, height: bar.frame.height),
                    cursor: .openHand)
            }
        }
    }

    override func layout() {
        super.layout()
        layoutParts()
    }

    fileprivate func layoutParts() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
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
        // Match MiniPlayer.pipBar: 24x22 buttons, 1 pt gap (25 pt pitch), 2 pt after divider, 4 pt trailing pad.
        let buttonsW: CGFloat = 3 * 24 + 2
        let minButtonsOnly: CGFloat = 12 + 1 + 2 + buttonsW + 4
        let chromeRightW: CGFloat = 6 + 1 + 2 + buttonsW + 4
        let maxTitleW = max(0, min(140, pic.width - 22 - chromeRightW))
        let measured = (titleLabel.stringValue as NSString).size(withAttributes: [.font: titleLabel.font!]).width
        let tw = min(maxTitleW, measured.rounded(.up) + 2)
        let barW = min(max(120, 22 + tw + chromeRightW), max(minButtonsOnly, pic.width))
        let barX = (pic.midX - barW / 2).rounded()
        let barY = (pic.maxY + PageCutoutView.barGap).rounded()
        bar.frame = NSRect(x: barX, y: barY, width: barW, height: PageCutoutView.barHeight)
        var x = barW - 4 - buttonsW
        divider.frame = NSRect(x: x - 3, y: 6, width: 1, height: 14)
        for btn in [cropBtn, goBtn, closeBtn] {
            btn.frame = NSRect(x: x, y: 2, width: 24, height: 22)
            x += 25
        }
        let labelW = max(0, divider.frame.minX - 6 - 22)
        titleLabel.isHidden = labelW < 12
        titleLabel.frame = NSRect(x: 22, y: 6, width: labelW, height: 14)
        let showDot = divider.frame.minX >= 18
        liveDot.isHidden = !showDot
        liveDot.position = CGPoint(x: 13, y: PageCutoutView.barHeight / 2)
        if bar.bounds.size != lastBarShadowSize {
            lastBarShadowSize = bar.bounds.size
            bar.layer?.shadowPath = CGPath(
                roundedRect: bar.bounds, cornerWidth: PageCutoutView.barHeight / 2,
                cornerHeight: PageCutoutView.barHeight / 2, transform: nil)
        }
        if grab == nil { window?.invalidateCursorRects(for: self) }
    }

    func restyle(_ theme: Theme) {
        let light = theme.light
        let ink = theme.ink
        shadowLayer.isHidden = solidMaterials
        shadowLayer.opacity = light ? 0.28 : 0.65
        picture.borderWidth = highContrast ? 1.0 : Tokens.hairline
        picture.borderColor = ink.withAlphaComponent(highContrast ? 0.5 : (light ? 0.14 : 0.18)).cgColor
        // Match MiniPlayer.pipBar surface, border, divider, and button ink.
        let alpha: CGFloat = solidMaterials || highContrast ? (light ? 0.96 : 0.94) : (light ? 0.88 : 0.80)
        bar.layer?.backgroundColor = NSColor(white: light ? 0.98 : 0.10, alpha: alpha).cgColor
        bar.layer?.borderColor =
            NSColor(white: light ? 0 : 1, alpha: highContrast ? (light ? 0.36 : 0.50) : (light ? 0.14 : 0.20)).cgColor
        bar.layer?.borderWidth = highContrast ? 1.0 : Tokens.hairline
        bar.layer?.shadowOpacity = solidMaterials ? 0 : (light ? 0.18 : 0.35)
        applyLiveDotColor()
        titleLabel.textColor = NSColor(white: light ? 0.10 : 1, alpha: Tokens.inkPrimary)
        divider.layer?.backgroundColor = NSColor(white: light ? 0 : 1, alpha: light ? 0.14 : 0.18).cgColor
        let tint = NSColor(white: light ? 0.10 : 1, alpha: 0.92)
        for b in [cropBtn, goBtn, closeBtn] {
            b.contentTintColor = tint
            b.hoverInk = ink
        }
    }

    private func applyLiveDotColor() {
        let key = sourcePaused ? "Orange" : "Green"
        liveDot.backgroundColor = (Tokens.tileColour(named: key) ?? Tokens.accent).cgColor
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

    /// Updates live image contents directly from the source tile's newest IOSurface/CGImage
    /// (including active Metal `directTile` frames). Zero extra capture streams and zero offscreen cropping.
    func sync(from tile: Tile?, concealed: Bool) {
        let visible = PageCutout.shouldShow(
            tilePresent: tile != nil, tileClosing: tile?.closing ?? false, tileConcealed: concealed)
        guard visible, let tile else {
            isHidden = true
            return
        }
        isHidden = false
        let (src, rect): (Any?, CGRect) =
            canvas?.latestSurface(for: tile) ?? (tile.layer.contents, tile.layer.contentsRect)
        picture.contents = src
        picture.contentsRect = PageCutout.contentsRect(for: cutout.normRect, tileContentsRect: rect)
        updateMinificationFilter()
        // Adapt rendered card frame transiently when source tile aspect changes (e.g. Split/side-drag)
        // without overwriting persisted `cutout.frame`.
        if cutout.keepAspect, grab == nil, tile.size != lastSourceSize, tile.size.width > 1, tile.size.height > 1,
            let sv = superview
        {
            lastSourceSize = tile.size
            let aspect = PageCutout.sourceAspect(normRect: cutout.normRect, tileSize: tile.size)
            let adapted = PageCutout.clampedCardFrame(frame, aspect: aspect, in: sv.bounds)
            if adapted != frame {
                frame = adapted
                layoutParts()
            }
        }
        let title =
            cutout.isPrivate
            ? "\(BrowserRegistry.shared.privateLabel(for: tile.app?.bundleIdentifier)) Window"
            : (canvas?.title(tile, profile: false) ?? cutout.title)
        let pausedNow = tile.paused != nil
        let pausedChanged = pausedNow != sourcePaused
        if pausedChanged {
            sourcePaused = pausedNow
            applyLiveDotColor()
        }
        let titleChanged = !title.isEmpty && title != cutout.title
        if titleChanged {
            cutout.title = title
            titleLabel.stringValue = title
        }
        if pausedChanged || titleChanged {
            setAccessibilityLabel("\(sourcePaused ? "Paused" : "Live") cutout of \(cutout.title)")
            if titleChanged { layoutParts() }
        }
    }

    func setBarVisible(_ show: Bool, animated: Bool = true) {
        hoverOutWork?.cancel()
        hoverOutWork = nil
        guard barShown != show else { return }
        barShown = show
        barSlideGen &+= 1
        let gen = barSlideGen
        window?.invalidateCursorRects(for: self)
        let dur = animated ? (show ? Tokens.hoverIn : Tokens.hoverOut) : 0.001
        if animated, !calm, let l = bar.layer {
            let curOffset = (l.presentation()?.position.y ?? l.position.y) - l.position.y
            l.removeAnimation(forKey: "cutoutBarSlide")
            let slide = CABasicAnimation(keyPath: "position.y")
            slide.isAdditive = true
            slide.fromValue = curOffset != 0 ? curOffset : (show ? -4.0 : 0.0)
            slide.toValue = show ? 0.0 : -4.0
            slide.duration = dur
            slide.timingFunction = easeOut
            if !show {
                slide.fillMode = .forwards
                slide.isRemovedOnCompletion = false
            }
            l.add(slide, forKey: "cutoutBarSlide")
        } else if let l = bar.layer {
            l.removeAnimation(forKey: "cutoutBarSlide")
        }
        NSAnimationContext.runAnimationGroup(
            {
                $0.duration = dur
                $0.timingFunction = easeOut
                bar.animator().alphaValue = show ? 1 : 0
            },
            completionHandler: { [weak self] in
                guard let self, self.barSlideGen == gen, !self.barShown else { return }
                if self.bar.alphaValue < 0.01 {
                    self.bar.layer?.removeAnimation(forKey: "cutoutBarSlide")
                }
            })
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

    private func currentAspect() -> CGFloat {
        if cutout.keepAspect, let tile = canvas?.tiles[cutout.tileID] {
            return PageCutout.sourceAspect(normRect: cutout.normRect, tileSize: tile.size)
        }
        let picW = max(1, frame.width - PageCutout.cardPadW)
        let picH = max(1, frame.height - PageCutout.cardPadH)
        return max(PageCutout.minAspect, min(picW / picH, PageCutout.maxAspect))
    }

    override func mouseDown(with e: NSEvent) {
        guard let sv = superview else { return }
        layer?.removeAnimation(forKey: "throw")
        let local = convert(e.locationInWindow, from: nil)
        let zone = Self.classifyHit(
            local: local, bounds: bounds, barFrame: bar.frame,
            barVisible: barShown || bar.alphaValue > 0.05)
        let dir = zone.resizeDirection ?? (0, 0)
        let sp = sv.convert(e.locationInWindow, from: nil)
        grab = (sp, frame, dir.dx, dir.dy)
        moved = false
        trail = [(CACurrentMediaTime(), sp)]
    }

    override func mouseDragged(with e: NSEvent) {
        guard let g = grab, let sv = superview else { return }
        let p = sv.convert(e.locationInWindow, from: nil)
        let dx = p.x - g.start.x
        let dy = p.y - g.start.y
        if !moved, hypot(dx, dy) >= 3 {
            moved = true
            if g.dx == 0, g.dy == 0, !dragCursorPushed {
                dragCursorPushed = true
                NSCursor.closedHand.push()
            }
        }
        guard moved else { return }
        let now = CACurrentMediaTime()
        trail.append((now, p))
        if trail.count > 6 { trail.removeFirst(trail.count - 6) }
        if g.dx == 0, g.dy == 0 {
            let next = CGRect(
                x: g.originFrame.minX + dx, y: g.originFrame.minY + dy, width: g.originFrame.width,
                height: g.originFrame.height)
            frame = PageCutout.clampedCardFrame(next, aspect: currentAspect(), in: sv.bounds)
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
        let clamped: CGRect
        let usable = sv.bounds.insetBy(dx: 20, dy: 20)
        // Bound resized dimensions to the room between the anchored opposite edge and canvas margin so
        // resizing toward an edge never pushes the anchored edge sideways.
        let maxAvailW: CGFloat =
            g.dx < 0
            ? max(PageCutout.minCardSize.width, g.originFrame.maxX - usable.minX)
            : (g.dx > 0 ? max(PageCutout.minCardSize.width, usable.maxX - g.originFrame.minX) : usable.width)
        let maxAvailH: CGFloat =
            g.dy < 0
            ? max(PageCutout.minCardSize.height, g.originFrame.maxY - usable.minY)
            : (g.dy > 0 ? max(PageCutout.minCardSize.height, usable.maxY - g.originFrame.minY) : usable.height)
        let availPicW = max(1, maxAvailW - PageCutout.cardPadW)
        let availPicH = max(1, maxAvailH - PageCutout.cardPadH)
        if cutout.keepAspect {
            let aspect = currentAspect()
            let propW = f.width - PageCutout.cardPadW
            let propH = f.height - PageCutout.cardPadH
            var drivenW: CGFloat
            if g.dx != 0, g.dy != 0 {
                drivenW = max(propW, propH * aspect)
            } else if g.dx != 0 {
                drivenW = propW
            } else {
                drivenW = propH * aspect
            }
            drivenW = min(drivenW, availPicW, availPicH * aspect)
            let drivenH = drivenW / aspect
            let proposed = CGRect(
                x: f.minX, y: f.minY,
                width: drivenW + PageCutout.cardPadW,
                height: drivenH + PageCutout.cardPadH)
            clamped = PageCutout.clampedCardFrame(proposed, aspect: aspect, in: sv.bounds)
        } else {
            let propW = min(availPicW, max(PageCutout.minPictureSize.width, f.width - PageCutout.cardPadW))
            let propH = min(availPicH, max(PageCutout.minPictureSize.height, f.height - PageCutout.cardPadH))
            let freeAspect = max(PageCutout.minAspect, min(propW / max(1, propH), PageCutout.maxAspect))
            let proposed = CGRect(
                x: f.minX, y: f.minY,
                width: propW + PageCutout.cardPadW,
                height: propH + PageCutout.cardPadH)
            clamped = PageCutout.clampedCardFrame(proposed, aspect: freeAspect, in: sv.bounds)
        }
        // Keep the opposite edge or corner anchored when resizing from left/bottom/corners.
        let anchoredX: CGFloat =
            g.dx < 0
            ? g.originFrame.maxX - clamped.width
            : (g.dx > 0 ? g.originFrame.minX : g.originFrame.midX - clamped.width / 2)
        let anchoredY: CGFloat =
            g.dy < 0
            ? g.originFrame.maxY - clamped.height
            : (g.dy > 0 ? g.originFrame.minY : g.originFrame.midY - clamped.height / 2)
        let finalX = min(max(anchoredX, usable.minX), max(usable.minX, usable.maxX - clamped.width))
        let finalY = min(max(anchoredY, usable.minY), max(usable.minY, usable.maxY - clamped.height))
        frame = CGRect(x: finalX.rounded(), y: finalY.rounded(), width: clamped.width, height: clamped.height)
        layoutParts()
    }

    override func mouseUp(with e: NSEvent) {
        guard let g = grab, let sv = superview else { return }
        grab = nil
        popDragCursorIfNeeded()
        if !moved {
            jumpToSource()
            return
        }
        if g.dx == 0, g.dy == 0, !calm, e.timestamp > 0, trail.count >= 2, let first = trail.first,
            let last = trail.last
        {
            let dt = last.t - first.t
            // Require a real drag interval and clamp throw speed so brief/stalled drags never launch cards across the screen.
            if dt >= 0.016, dt < 0.25 {
                let rawVx = (last.p.x - first.p.x) / dt
                let rawVy = (last.p.y - first.p.y) / dt
                let speed = hypot(rawVx, rawVy)
                let maxSpeed: CGFloat = 1400
                let scale = speed > maxSpeed ? maxSpeed / speed : 1
                // Exponential projection matching Apple's 0.998 deceleration rate, capped at 280 pt.
                let factor: CGFloat = 0.22
                var dxThrow = rawVx * scale * factor
                var dyThrow = rawVy * scale * factor
                let throwDist = hypot(dxThrow, dyThrow)
                if throwDist > 280 {
                    dxThrow *= 280 / throwDist
                    dyThrow *= 280 / throwDist
                }
                let targetOrigin = CGPoint(x: frame.minX + dxThrow, y: frame.minY + dyThrow)
                let projected = CGRect(origin: targetOrigin, size: frame.size)
                let clamped = PageCutout.clampedCardFrame(projected, aspect: currentAspect(), in: sv.bounds)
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
        window?.invalidateCursorRects(for: self)
        haptic(.land)
    }

    func cancelDrag() {
        guard grab != nil || dragCursorPushed else { return }
        grab = nil
        moved = false
        trail.removeAll(keepingCapacity: true)
        popDragCursorIfNeeded()
        if let sv = superview {
            frame = PageCutout.clampedCardFrame(frame, aspect: currentAspect(), in: sv.bounds)
            cutout.frame = frame
            canvas?.persistCutoutFrame(cutout)
            window?.invalidateCursorRects(for: self)
        }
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
        if cutout.keepAspect, let canvas, let tile = canvas.tiles[cutout.tileID], let sv = superview {
            let aspect = PageCutout.sourceAspect(normRect: cutout.normRect, tileSize: tile.size)
            let next = PageCutout.clampedCardFrame(frame, aspect: aspect, in: sv.bounds)
            frame = next
            cutout.frame = next
            layoutParts()
        }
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
        let existing = cutout.normRect
        canvas.startCutoutCrop(for: tile, initialNormRect: existing, preferTileView: true) { [weak canvas] norm in
            canvas?.updatePageCutout(id, normRect: norm)
        }
    }

    private func dismiss() {
        canvas?.removePageCutout(cutout.id)
    }
}

extension CanvasView {
    /// Starts the drag-crop overlay over `tile`. Releasing a drag (>= 80x60 pt) pins a floating live cutout.
    /// Exits Focus/Split/Fan when needed and glides to the source tile before mounting when off-screen, occluded,
    /// or when `preferTileView` is requested (e.g. Adjust Crop).
    func startCutoutCrop(
        for tile: Tile, initialNormRect: CGRect? = nil, preferTileView: Bool = false,
        onCommit: ((CGRect) -> Void)? = nil
    ) {
        cancelCutoutCrop()
        guard tiles[tile.id] === tile, !tile.closing, !isConcealed(tile), tile.paused != .concealed else { return }
        if inside != nil { leaveTile(why: "cutout") }
        endRename(commit: true, restoreFocus: false)
        closeNewWindowPopover(animated: false, restoreFocus: false)
        closeTabDrawer(animated: false, restoreFocus: false)
        dismissQuickPeek(animated: false)
        dismissWipeCompare()
        let inOtherFull = full != nil && full?.id != tile.id
        let inOtherSplit = splitPair != nil && splitPair?.has(tile.id) != true
        let inOtherFan = fan != nil && !fanned(tile.id)
        if isUnder(tile) { bringTop(tile) }
        let viewRect = cam.toView(tile.layer.frame)
        let clipped = viewRect.intersection(bounds)
        let hasEnough =
            !clipped.isNull
            && clipped.width >= PageCutout.minCropPoints.width
            && clipped.height >= PageCutout.minCropPoints.height
        // Require the tile to be unclipped so crop normalization matches full window coordinates without skew.
        let unclipped =
            hasEnough
            && viewRect.width > 1 && viewRect.height > 1
            && clipped.width >= viewRect.width - 2
            && clipped.height >= viewRect.height - 2
        let needsTileView = preferTileView && !cam.near(tileView(tile))
        let needsNavigation = inOtherFull || inOtherSplit || inOtherFan || !unclipped || needsTileView
        guard needsNavigation else {
            mountCutoutCrop(for: tile, initialNormRect: initialNormRect, onCommit: onCommit)
            return
        }
        if inOtherFull { endFull(skipNearShade: true) }
        if inOtherSplit { endSplitPair(animated: false, stay: true) }
        if inOtherFan { gather(follow: false) }
        let dest = tileView(tile)
        glide(to: dest)
        let host = cutoutHost(for: self)
        host.cropGen &+= 1
        let gen = host.cropGen
        if fly == nil && steering == nil {
            let postClip = cam.toView(tile.layer.frame).intersection(bounds)
            guard !postClip.isNull, postClip.width >= PageCutout.minCropPoints.width,
                postClip.height >= PageCutout.minCropPoints.height
            else { return }
            mountCutoutCrop(for: tile, initialNormRect: initialNormRect, onCommit: onCommit)
            return
        }
        host.pendingCropTileID = tile.id
        pollCutoutCropLanding(
            tile: tile, dest: dest, gen: gen, deadline: CACurrentMediaTime() + 1.5,
            initialNormRect: initialNormRect, onCommit: onCommit)
    }

    private func pollCutoutCropLanding(
        tile: Tile, dest: Camera, gen: UInt64, deadline: Double,
        initialNormRect: CGRect?, onCommit: ((CGRect) -> Void)?
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self, weak tile] in
            guard let self else { return }
            let host = cutoutHost(for: self)
            guard host.cropGen == gen else { return }
            guard let tile, self.tiles[tile.id] === tile, !tile.closing,
                !self.isConcealed(tile), tile.paused != .concealed
            else {
                host.pendingCropTileID = nil
                return
            }
            if let f = self.fly, !f.to.near(dest) {
                host.pendingCropTileID = nil
                return
            }
            if self.fly != nil || self.steering != nil {
                if CACurrentMediaTime() >= deadline {
                    host.pendingCropTileID = nil
                    return
                }
                self.pollCutoutCropLanding(
                    tile: tile, dest: dest, gen: gen, deadline: deadline,
                    initialNormRect: initialNormRect, onCommit: onCommit)
                return
            }
            host.pendingCropTileID = nil
            guard self.cam.near(dest) else { return }
            self.mountCutoutCrop(for: tile, initialNormRect: initialNormRect, onCommit: onCommit)
        }
    }

    private func mountCutoutCrop(for tile: Tile, initialNormRect: CGRect?, onCommit: ((CGRect) -> Void)?) {
        let host = cutoutHost(for: self)
        host.pendingCropTileID = nil
        guard tiles[tile.id] === tile, !tile.closing, !isConcealed(tile), tile.paused != .concealed else { return }
        let fullRect = cam.toView(tile.layer.frame)
        let targetRect = fullRect.intersection(bounds)
        guard !targetRect.isNull, targetRect.width >= PageCutout.minCropPoints.width,
            targetRect.height >= PageCutout.minCropPoints.height
        else { return }
        // Hide all floating cutouts while cropping so none can sit over the source tile.
        for v in host.views.values { v.isHidden = true }
        let initialSelection = initialNormRect.map { PageCutout.denormalizeCropRect($0, in: fullRect) }
        let overlay = CutoutCropOverlay(
            frame: bounds, tileID: tile.id, targetRect: targetRect, fullTileRect: fullRect,
            initialSelection: initialSelection)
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
        host.cropOverlay = overlay
        syncFocusGrabber()
    }

    func cancelCutoutCrop() {
        let host = cutoutHost(for: self)
        host.cropGen &+= 1
        host.pendingCropTileID = nil
        let hadOverlay = host.cropOverlay != nil
        if let overlay = host.cropOverlay {
            host.cropOverlay = nil
            overlay.removeFromSuperview()
        }
        // Always restore floating cutouts whose source tile is still visible and unconcealed.
        syncPageCutouts()
        if hadOverlay {
            syncFocusGrabber()
            if modal == nil, newWindowPopover == nil { window?.makeFirstResponder(self) }
        }
    }

    var isCutoutCropActive: Bool {
        cutoutHost(for: self).cropOverlay != nil
    }

    /// Deduplicated source tile IDs (newest-first) backing active non-closing, non-concealed cutouts.
    /// Does not depend on `view.isHidden` so `Adjust Crop` temporarily hiding cutouts never churns stage slots.
    func activeCutoutSourceIDs() -> [CGWindowID] {
        guard let host = cutoutHosts.object(forKey: self), !host.order.isEmpty else { return [] }
        var seen = Set<CGWindowID>()
        var out: [CGWindowID] = []
        for id in host.order.reversed() {
            guard let c = host.cutouts[id], seen.insert(c.tileID).inserted,
                let tile = tiles[c.tileID], !tile.closing, !isConcealed(tile), tile.paused != .concealed
            else { continue }
            out.append(c.tileID)
        }
        return out
    }

    /// O(1) check used by `Presenter` and `updateLOD` so tiles backing a visible cutout never bypass `showPictures()`.
    func hasVisibleCutout(for tileID: CGWindowID) -> Bool {
        guard let host = cutoutHosts.object(forKey: self), !host.order.isEmpty else { return false }
        return host.order.contains { id in
            guard let c = host.cutouts[id], c.tileID == tileID, let v = host.views[id] else { return false }
            return !v.isHidden
        }
    }

    private func persistCutouts(_ host: PageCutoutHost) {
        host.store.save(
            host.order.compactMap { id -> PageCutout? in
                guard let c = host.cutouts[id], !c.isPrivate else { return nil }
                return c
            } + host.pendingRestore)  // and those whose windows are not here yet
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
        let isPriv = tile.incognito
        let label =
            isPriv
            ? "\(BrowserRegistry.shared.privateLabel(for: tile.app?.bundleIdentifier)) Window"
            : (title?.isEmpty == false ? title! : self.title(tile, profile: false))
        let identity =
            isPriv
            ? "tile:\(tileID)"
            : PageCutout.identityKey(
                tileID: tileID, bundleID: tile.app?.bundleIdentifier, profile: tile.profile, title: label)
        let aspect = PageCutout.sourceAspect(normRect: clampedNorm, tileSize: tile.size)
        let sourceW = max(1, tile.size.width * clampedNorm.width)
        let defaultPicW = min(320, max(PageCutout.minPictureSize.width, sourceW * 0.5))
        let defaultPicH = defaultPicW / aspect
        let offset = CGFloat(host.order.count % 5) * 18
        let rawFrame =
            frame
            ?? CGRect(
                x: bounds.maxX - (defaultPicW + PageCutout.cardPadW) - 24 - offset,
                y: bounds.minY + 24 + offset,
                width: defaultPicW + PageCutout.cardPadW,
                height: defaultPicH + PageCutout.cardPadH)
        let cardFrame = PageCutout.clampedCardFrame(rawFrame, aspect: aspect, in: bounds)
        let cutout = PageCutout(
            id: UUID(), tileID: tileID, identityKey: identity, normRect: clampedNorm, title: label,
            frame: cardFrame, keepAspect: true, isPrivate: isPriv)
        host.cutouts[cutout.id] = cutout
        host.order.append(cutout.id)
        if directTile === tile { _ = tile.clearDirectFeed() }
        let view = PageCutoutView(cutout: cutout, canvas: self, frame: cardFrame)
        view.sync(from: tile, concealed: isConcealed(tile) || tile.paused == .concealed)
        if host.cropOverlay != nil || page != nil || zenMode { view.isHidden = true }
        addSubview(view)
        host.views[cutout.id] = view
        if !calm, let cropRect = fromCropRect, let l = view.layer {
            // Map the dragged crop onto the inner picture rect with uniform scale so nothing stretches mid-flight.
            let picInCanvas = CGRect(
                x: cardFrame.minX + PageCutoutView.halo,
                y: cardFrame.minY + PageCutoutView.halo,
                width: max(1, cardFrame.width - PageCutout.cardPadW),
                height: max(1, cardFrame.height - PageCutout.cardPadH))
            let dx = cropRect.midX - picInCanvas.midX
            let dy = cropRect.midY - picInCanvas.midY
            let s = max(
                0.35, min(2.0, min(cropRect.width / picInCanvas.width, cropRect.height / picInCanvas.height)))
            let anchorX = picInCanvas.midX - cardFrame.minX
            let anchorY = picInCanvas.midY - cardFrame.minY
            var start = CATransform3DIdentity
            start = CATransform3DTranslate(start, dx + anchorX, dy + anchorY, 0)
            start = CATransform3DScale(start, s, s, 1)
            start = CATransform3DTranslate(start, -anchorX, -anchorY, 0)
            let a = Tokens.spring("transform", Tokens.miniMove)
            a.fromValue = NSValue(caTransform3D: start)
            a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            l.add(a, forKey: "appearFromCrop")
        }
        persistCutouts(host)
        haptic(.land)
        syncCutoutLiveSlots()
        return cutout
    }

    func updatePageCutout(_ id: UUID, normRect: CGRect) {
        let host = cutoutHost(for: self)
        guard var cutout = host.cutouts[id] else { return }
        cutout.normRect = PageCutout.clampNormRect(normRect)
        if let v = host.views[id] {
            if let t = tiles[cutout.tileID] {
                let aspect = PageCutout.sourceAspect(normRect: cutout.normRect, tileSize: t.size)
                let cur = v.frame
                let curPicW = max(PageCutout.minPictureSize.width, cur.width - PageCutout.cardPadW)
                let curPicH = max(PageCutout.minPictureSize.height, cur.height - PageCutout.cardPadH)
                let area = curPicW * curPicH
                let targetPicW = sqrt(area * aspect)
                let targetPicH = targetPicW / aspect
                let proposed = CGRect(
                    x: cur.midX - (targetPicW + PageCutout.cardPadW) / 2,
                    y: cur.midY - (targetPicH + PageCutout.cardPadH) / 2,
                    width: targetPicW + PageCutout.cardPadW,
                    height: targetPicH + PageCutout.cardPadH)
                let next = PageCutout.clampedCardFrame(proposed, aspect: aspect, in: bounds)
                cutout.frame = next
                v.frame = next
            }
            v.cutout = cutout
            v.layoutParts()
            let t = tiles[cutout.tileID]
            v.sync(from: t, concealed: t.map { isConcealed($0) || $0.paused == .concealed } ?? false)
            if host.cropOverlay != nil || page != nil { v.isHidden = true }
        }
        host.cutouts[id] = cutout
        persistCutouts(host)
    }

    func removePageCutout(_ id: UUID) {
        let host = cutoutHost(for: self)
        host.cutouts[id] = nil
        host.order.removeAll { $0 == id }
        host.views.removeValue(forKey: id)?.removeFromSuperview()
        persistCutouts(host)
        syncCutoutLiveSlots()
    }

    /// Updates every floating cutout from its source tile's existing IOSurface and auto-hides closed/concealed ones.
    /// Also cancels an active or pending crop overlay if its source tile disappears, closes, or conceals.
    /// Zero timers: called whenever a source tile presents a frame, closes, conceals, or the canvas resizes.
    func syncPageCutouts() {
        let host = cutoutHost(for: self)
        if let pendingID = host.pendingCropTileID {
            let src = tiles[pendingID]
            let srcHidden = src.map { isConcealed($0) || $0.paused == .concealed } ?? true
            if src == nil || src?.closing == true || srcHidden {
                host.cropGen &+= 1
                host.pendingCropTileID = nil
            }
        }
        if let overlay = host.cropOverlay {
            let src = tiles[overlay.tileID]
            let srcHidden = src.map { isConcealed($0) || $0.paused == .concealed } ?? true
            if src == nil || src?.closing == true || srcHidden {
                cancelCutoutCrop()
                return
            }
            // Keep all floating cutouts hidden while cropping so none overlap the target tile.
            for v in host.views.values where !v.isHidden { v.isHidden = true }
            return
        }
        guard !host.order.isEmpty else { return }
        // Hide floating cutouts during Page Full and Zen Mode so none clutter full-screen video or Zen canvas.
        if page != nil || zenMode {
            for v in host.views.values where !v.isHidden { v.isHidden = true }
            return
        }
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
        let prevCount = host.order.count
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
            let aspect = PageCutout.sourceAspect(normRect: restored.normRect, tileSize: tile.size)
            let frame = PageCutout.clampedCardFrame(
                restored.frame ?? CGRect(x: bounds.maxX - 280, y: 24, width: 256, height: 180),
                aspect: aspect,
                in: bounds)
            restored.frame = frame
            host.cutouts[restored.id] = restored
            host.order.append(restored.id)
            if directTile === tile { _ = tile.clearDirectFeed() }
            let view = PageCutoutView(cutout: restored, canvas: self, frame: frame)
            view.sync(from: tile, concealed: isConcealed(tile) || tile.paused == .concealed)
            if host.cropOverlay != nil || page != nil || zenMode { view.isHidden = true }
            addSubview(view)
            host.views[restored.id] = view
        }
        host.pendingRestore = remaining
        if host.order.count > prevCount { syncCutoutLiveSlots() }
    }

    fileprivate func persistCutoutFrame(_ cutout: PageCutout) {
        let host = cutoutHost(for: self)
        guard host.cutouts[cutout.id] != nil else { return }
        host.cutouts[cutout.id] = cutout
        persistCutouts(host)
    }

    func pageCutoutsCount() -> Int { cutoutHost(for: self).order.count }
    func pageCutoutView(id: UUID) -> PageCutoutView? { cutoutHost(for: self).views[id] }

    func hitPageCutout(at p: NSPoint) -> Bool {
        let host = cutoutHost(for: self)
        if let crop = host.cropOverlay, !crop.isHidden, crop.alphaValue > 0.01, crop.frame.contains(p) {
            return true
        }
        guard !host.views.isEmpty else { return false }
        for view in host.views.values where view.takesPointer(at: p) {
            return true
        }
        return false
    }
    func cutoutCropOverlay() -> CutoutCropOverlay? { cutoutHost(for: self).cropOverlay }

    func cancelPageCutoutDrags() {
        let host = cutoutHost(for: self)
        for v in host.views.values { v.cancelDrag() }
    }
}
