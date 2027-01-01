// Mini player: a window that plays a video and goes out of view stays in sight as a small live picture in a corner
// of the canvas. It is the tile's own capture, cut to the video, so it works for every site. As the Mac's own: drag
// or flick it to a corner, drag an edge or pinch to size it, the controls show under the pointer, a right-click has
// them all. A click goes to the window.
import AppKit

final class MiniPlayer: NSView {
    let tile: Tile, picture = CALayer(), controls = NSView(), pipBar = NSView()
    private let shadowLayer = CALayer()
    private(set) var closer: Press!, player: Press!
    private static let shadowMargin: CGFloat = 44, shadowSide = 2 * (shadowMargin + radius) + 2
    /// Pre-baked 9-slice drop shadow matching `radius=12, blur=18, offset=(0,-6), alpha=0.4` so 60 fps corner video
    /// never triggers a live offscreen CoreAnimation shadow blur pass.
    private static let shadowImage: CGImage? = {
        let k: CGFloat = 2
        let side = Int(shadowSide * k)
        let inner = (shadowSide - 2 * shadowMargin) * k
        guard let c = Backgrounds.context(side, side) else { return nil }
        let rect = CGRect(x: shadowMargin * k, y: shadowMargin * k, width: inner, height: inner)
        let shape = CGPath(roundedRect: rect, cornerWidth: radius * k, cornerHeight: radius * k, transform: nil)
        c.setShadow(
            offset: CGSize(width: 0, height: -6 * k), blur: 18 * k, color: NSColor(white: 0, alpha: 0.4).cgColor)
        c.addPath(shape)
        c.setFillColor(NSColor.black.cgColor)
        c.fillPath()
        c.setShadow(offset: .zero, blur: 0, color: nil)
        c.setBlendMode(.clear)
        c.addPath(shape)
        c.fillPath()
        return c.makeImage()
    }()
    private weak var canvas: CanvasView?
    private(set) var pipBarShown = false
    private var pipMore: Press?, pipGo: Press?, pipHide: Press?, pipGrip: NSImageView?, pipDivider: NSView?
    private var cornerCasings: [CAShapeLayer] = []
    private(set) var cornerCues: [CAShapeLayer] = []
    private let cornerDirs: [(dx: CGFloat, dy: CGFloat)] = [(-1, -1), (1, -1), (-1, 1), (1, 1)]
    private var hoverOutWork: DispatchWorkItem?, hovered = false
    private var pipEnterWork: DispatchWorkItem?, pendingPipEnterPoint: CGPoint?
    private var activeResize: (dx: CGFloat, dy: CGFloat)?
    private(set) var optionHover = false, dragCursorPushed = false
    private var drawn = 0, lateOnes = 0, since = 0.0  // frames of this drag, for its row
    var letGoAt = 0.0  // when a drag of it ended (endPress)
    private var grab: (at: CGPoint, frame: CGRect, x: CGFloat, y: CGFloat, option: Bool, carried: Bool)?,
        dragged = false,
        onPipBar = false,
        trail: [(t: Double, p: CGPoint)] = []  // x, y: the edge in the hand, -1, 0 or 1
    private var lastPipShadowSize = CGSize.zero, lastShadowPicRect = CGRect.null, lastCornerPicRect = CGRect.null,
        lastCornerRadius: CGFloat = -1
    var placed = CGRect.null  // where it belongs; a drag and its way back are the hand's
    var held: Bool { grab != nil }
    var pausedHere = false  // paused by its own button: it stays until you close it
    private var askedAt = 0.0  // the button was pressed then: Chrome's sound mark follows 2 to 4 s later
    private var pipBarSlideGen: UInt64 = 0
    static let halo: CGFloat = 6, edge: CGFloat = 8, cornerEdge: CGFloat = 14, radius: CGFloat = 12,
        pipHeader: CGFloat = 30, pipBarGap: CGFloat = 4, pipBarHeight: CGFloat = 26, pipBarGripWidth: CGFloat = 42

    enum PipHitZone: Equatable {
        case outside
        case pipBar
        case pipBridge
        case resize(dx: CGFloat, dy: CGFloat)
        case videoBody

        var resizeDirection: (dx: CGFloat, dy: CGFloat)? {
            if case .resize(let dx, let dy) = self { return (dx, dy) }
            return nil
        }
    }

    /// Pure spatial hit classifier shared by `hitTest`, `mouseDown`, `handlePipMove`, `resetCursorRects`,
    /// `takesPointer(at:)`, and `pointerEvent` (`pipInside`). Covers the exterior `halo` (6 pt) + interior
    /// resize edges (`inset`, 8 pt normal / 10 pt enter hysteresis) and corners (`corner`, 14 pt normal / 16 pt
    /// enter hysteresis), the visible `pipBar`, and the 4 pt bridge below `pipBar`, while excluding empty wings.
    static func classifyHit(
        local p: CGPoint, bounds: CGRect, isPip: Bool, pipBarFrame: CGRect, pipBarVisible: Bool,
        inset: CGFloat = edge, corner: CGFloat = cornerEdge
    ) -> PipHitZone {
        let h = halo
        let topPad = isPip ? pipHeader : h
        let pic = CGRect(
            x: h, y: h,
            width: max(0, bounds.width - 2 * h),
            height: max(0, bounds.height - h - topPad))
        guard pic.width > 0, pic.height > 0 else { return .outside }
        if isPip, pipBarVisible, !pipBarFrame.isEmpty {
            let barHit = CGRect(
                x: pipBarFrame.minX - 2, y: pipBarFrame.minY,
                width: pipBarFrame.width + 4, height: pipBarFrame.height + 2)
            if barHit.contains(p) { return .pipBar }
            let bridge = CGRect(
                x: pipBarFrame.minX - 2, y: pic.maxY,
                width: pipBarFrame.width + 4, height: max(0, pipBarFrame.minY - pic.maxY))
            if bridge.contains(p) { return .pipBridge }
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
        return .videoBody
    }

    /// Crisp 6-dot (3x2) tactile drag-grip template image for the floating PiP header pill.
    private static let gripImage: NSImage = {
        let size = NSSize(width: 14, height: 8)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            let d: CGFloat = 2.2
            for col in 0..<3 {
                for row in 0..<2 {
                    let x = CGFloat(col) * 5 + 0.9
                    let y = CGFloat(row) * 4 + 0.9
                    NSBezierPath(ovalIn: NSRect(x: x, y: y, width: d, height: d)).fill()
                }
            }
            return true
        }
        img.isTemplate = true
        return img
    }()

    var isPip: Bool { tile === canvas?.pip }
    /// Video bounds in local coordinates, inset by the exterior resize halo (and floating PiP header band above).
    var pipPictureRect: CGRect {
        let h = MiniPlayer.halo
        let top = isPip ? MiniPlayer.pipHeader : h
        return CGRect(
            x: h, y: h,
            width: max(0, bounds.width - 2 * h),
            height: max(0, bounds.height - h - top))
    }
    /// Video bounds in `view` coordinates (excludes the exterior halo and floating PiP header band).
    func pipPictureFrame(in view: NSView) -> CGRect { convert(pipPictureRect, to: view) }

    /// Clamps a freely placed MiniPlayer/PiP origin inside `bounds`, respecting dock/notch insets and `margin`.
    static func clampedFreeOrigin(
        _ origin: CGPoint, size: CGSize, in bounds: CGRect,
        topInset: CGFloat = 0, leftInset: CGFloat = 0, rightInset: CGFloat = 0, margin: CGFloat = 8
    ) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return origin }
        let minX = leftInset + margin
        let maxX = max(minX, bounds.width - size.width - rightInset - margin)
        let minY = margin
        let maxY = max(minY, bounds.height - size.height - topInset - margin)
        return CGPoint(x: min(max(origin.x, minX), maxX), y: min(max(origin.y, minY), maxY))
    }

    /// Maps a clamped free origin into `[0, 1] x [0, 1]` over the usable span so window resizes preserve placement.
    static func normalizedFreeOrigin(
        _ origin: CGPoint, size: CGSize, in bounds: CGRect,
        topInset: CGFloat = 0, leftInset: CGFloat = 0, rightInset: CGFloat = 0, margin: CGFloat = 8
    ) -> CGPoint {
        let clamped = clampedFreeOrigin(
            origin, size: size, in: bounds, topInset: topInset, leftInset: leftInset, rightInset: rightInset,
            margin: margin)
        let minX = leftInset + margin
        let maxX = max(minX, bounds.width - size.width - rightInset - margin)
        let minY = margin
        let maxY = max(minY, bounds.height - size.height - topInset - margin)
        let spanX = maxX - minX
        let spanY = maxY - minY
        return CGPoint(x: spanX > 0 ? (clamped.x - minX) / spanX : 0, y: spanY > 0 ? (clamped.y - minY) / spanY : 0)
    }

    /// Reconstructs a clamped origin inside `bounds` from a normalized `[0, 1] x [0, 1]` free position.
    static func resolvedFreeOrigin(
        normalized: CGPoint, size: CGSize, in bounds: CGRect,
        topInset: CGFloat = 0, leftInset: CGFloat = 0, rightInset: CGFloat = 0, margin: CGFloat = 8
    ) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let nx = normalized.x.isFinite ? min(max(normalized.x, 0), 1) : 0
        let ny = normalized.y.isFinite ? min(max(normalized.y, 0), 1) : 0
        let minX = leftInset + margin
        let maxX = max(minX, bounds.width - size.width - rightInset - margin)
        let minY = margin
        let maxY = max(minY, bounds.height - size.height - topInset - margin)
        return CGPoint(x: (minX + nx * (maxX - minX)).rounded(), y: (minY + ny * (maxY - minY)).rounded())
    }

    /// True when `canvasPoint` (in `CanvasView` coordinates) falls on an interactive region of this `MiniPlayer`
    /// (video, 6 pt exterior resize halo, or visible `pipBar` + bridge), excluding transparent header wings.
    func takesPointer(at canvasPoint: CGPoint) -> Bool {
        guard !isHidden, alphaValue > 0.01 else { return false }
        let local =
            superview.map { convert(canvasPoint, from: $0) }
            ?? CGPoint(x: canvasPoint.x - frame.minX, y: canvasPoint.y - frame.minY)
        return Self.classifyHit(
            local: local, bounds: bounds, isPip: isPip, pipBarFrame: pipBar.frame,
            pipBarVisible: pipBarShown || pipBar.alphaValue > 0.05) != .outside
    }

    init(_ t: Tile, _ c: CanvasView) {
        tile = t
        canvas = c
        super.init(frame: .zero)
        wantsLayer = true
        layer!.masksToBounds = false
        let sc = (MiniPlayer.shadowMargin + MiniPlayer.radius) / MiniPlayer.shadowSide
        shadowLayer.contents = MiniPlayer.shadowImage
        shadowLayer.contentsScale = 2
        shadowLayer.contentsCenter = CGRect(
            x: sc, y: sc, width: 2 / MiniPlayer.shadowSide, height: 2 / MiniPlayer.shadowSide)
        shadowLayer.actions = Chrome.still(
            "bounds", "position", "frame", "contents", "opacity", "hidden", "transform")
        layer!.addSublayer(shadowLayer)
        picture.cornerRadius = MiniPlayer.radius
        picture.cornerCurve = .continuous
        picture.masksToBounds = true
        picture.backgroundColor = .black
        picture.borderWidth = highContrast ? 1 : Tokens.hairline
        picture.borderColor = NSColor(white: 1, alpha: highContrast ? 0.6 : 0.22).cgColor
        picture.contentsGravity = .resizeAspect
        // Linear avoids per-frame GPU mipmap generation at 60 fps on a corner video box.
        picture.minificationFilter = .linear
        picture.actions = Chrome.still("contents", "contentsRect", "bounds", "position", "transform")
        layer!.addSublayer(picture)
        for _ in cornerDirs {
            let casing = CAShapeLayer()
            casing.fillColor = nil
            casing.lineCap = .round
            casing.lineJoin = .round
            casing.lineWidth = highContrast ? 4.0 : 3.5
            casing.opacity = 0
            casing.isHidden = true
            casing.zPosition = 2
            casing.actions = Chrome.still("path", "bounds", "position", "hidden", "strokeColor", "lineWidth", "opacity")
            layer!.addSublayer(casing)
            cornerCasings.append(casing)

            let cue = CAShapeLayer()
            cue.fillColor = nil
            cue.lineCap = .round
            cue.lineJoin = .round
            cue.lineWidth = highContrast ? 2.5 : 2.0
            cue.opacity = 0
            cue.isHidden = true
            cue.zPosition = 3
            cue.actions = Chrome.still("path", "bounds", "position", "hidden", "strokeColor", "lineWidth", "opacity")
            layer!.addSublayer(cue)
            cornerCues.append(cue)
        }
        controls.wantsLayer = true
        controls.alphaValue = 0
        addSubview(controls)
        closer = knob("xmark", Copy.Mini.close, 28) { [weak self] in self?.close() }
        _ = knob("square.and.arrow.up", Copy.Mini.share, 28) { [weak self] in
            if let s = self { s.canvas?.share([s.tile], from: s.controls.subviews[1]) }
        }
        _ = knob("pip.exit", Copy.Mini.go, 28) { [weak self] in self?.go() }
        controls.isHidden = t === c.pip  // a page's small window has its own
        player = knob("pause.fill", Copy.Mini.pause, 44) { [weak self] in self?.playPause() }
        if t === c.pip {
            pipBar.wantsLayer = true
            pipBar.layer!.cornerRadius = MiniPlayer.pipBarHeight / 2
            pipBar.layer!.cornerCurve = .continuous
            pipBar.layer!.borderWidth = Tokens.hairline
            pipBar.layer!.shadowOpacity = 0.3
            pipBar.layer!.shadowRadius = 8
            pipBar.layer!.shadowOffset = CGSize(width: 0, height: -2)
            pipBar.alphaValue = 0
            let grip = NSImageView(
                frame: NSRect(x: 0, y: 0, width: MiniPlayer.pipBarGripWidth, height: MiniPlayer.pipBarHeight))
            grip.imageScaling = .scaleNone
            grip.image = MiniPlayer.gripImage
            grip.image?.accessibilityDescription = Copy.Mini.move
            grip.toolTip = Copy.Mini.move
            pipBar.addSubview(grip)
            pipGrip = grip
            let div = NSView(frame: NSRect(x: 42, y: 6, width: 1, height: 14))
            div.wantsLayer = true
            pipBar.addSubview(div)
            pipDivider = div
            let more = Press(title: "") { [weak self] in
                guard let self, let c = self.canvas else { return }
                let m = c.pipSizeMenu(self)
                m.withIcons.popUp(
                    positioning: nil, at: NSPoint(x: 0, y: -4), in: self.pipMore ?? self.pipBar)
            }
            more.frame = NSRect(x: 45, y: 2, width: 24, height: 22)
            more.isBordered = false
            more.imagePosition = .imageOnly
            more.press = true
            more.wantsLayer = true
            more.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
            more.dress("ellipsis", Copy.Mini.size)
            pipBar.addSubview(more)
            pipMore = more
            let goBtn = Press(title: "") { [weak self] in self?.canvas?.goPipSourceWindow() }
            goBtn.frame = NSRect(x: 70, y: 2, width: 24, height: 22)
            goBtn.isBordered = false
            goBtn.imagePosition = .imageOnly
            goBtn.press = true
            goBtn.wantsLayer = true
            goBtn.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
            goBtn.dress("pip.exit", Copy.Mini.go)
            pipBar.addSubview(goBtn)
            pipGo = goBtn
            let hide = Press(title: "") { [weak self] in self?.close() }
            hide.frame = NSRect(x: 70, y: 2, width: 24, height: 22)
            hide.isBordered = false
            hide.imagePosition = .imageOnly
            hide.press = true
            hide.wantsLayer = true
            hide.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            hide.dress("xmark", Copy.Mini.close)
            pipBar.addSubview(hide)
            pipHide = hide
            addSubview(pipBar)
        }
        restyle(Settings.shared.theme)
        let opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: opts, owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Copy.Mini.label(c.title(t)))  // its buttons are elements of their own inside
    }
    deinit {
        hoverOutWork?.cancel()
        pipEnterWork?.cancel()
        popDragCursorIfNeeded()
    }
    required init?(coder: NSCoder) { nil }

    override func accessibilityChildren() -> [Any]? {
        var items: [Any] = []
        if !controls.isHidden {
            for sub in controls.subviews {
                items += sub.subviews.filter { $0 is NSButton && !$0.isHidden }
            }
        }
        if isPip {
            items += pipBar.subviews.filter { $0 is NSButton && !$0.isHidden }
        }
        return items.isEmpty ? nil : items
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions: [NSAccessibilityCustomAction] = []
        if !isPip || canvas?.pipSourceTile() != nil {
            actions.append(
                NSAccessibilityCustomAction(name: Copy.Mini.go) { [weak self] in
                    guard let self else { return false }
                    if self.isPip { self.canvas?.goPipSourceWindow() } else { self.go() }
                    return true
                })
        }
        for (name, width) in [(Copy.Mini.small, 280), (Copy.Mini.medium, 400), (Copy.Mini.large, 560)] {
            actions.append(
                NSAccessibilityCustomAction(name: name) { [weak self] in
                    guard let self, let c = self.canvas else { return false }
                    if self.isPip {
                        c.pipWide = CGFloat(width)
                    } else {
                        c.miniWide = CGFloat(width)
                    }
                    c.saveMini()
                    c.settled = false
                    self.settle(.zero, Tokens.panelOpen)
                    return true
                })
        }
        actions.append(
            NSAccessibilityCustomAction(name: "Move to next corner") { [weak self] in
                guard let self, let c = self.canvas else { return false }
                c.setMiniFreePosition(nil, isPip: self.isPip)
                let cur = UserDefaults.standard.object(forKey: "miniCorner") as? Int ?? 3
                let next = (cur + 1) % 4
                UserDefaults.standard.set(next, forKey: "miniCorner")
                self.settle(.zero, Tokens.panelOpen)
                return true
            })
        actions.append(
            NSAccessibilityCustomAction(name: Copy.Mini.close) { [weak self] in
                self?.close()
                return true
            })
        return actions
    }
    /// A white symbol on a dark round plate: it reads on any picture.
    private func knob(_ symbol: String, _ name: String, _ d: CGFloat, _ act: @escaping () -> Void) -> Press {
        let plate = NSView(frame: NSRect(x: 0, y: 0, width: d, height: d))
        let b = Press(title: "", act)
        plate.wantsLayer = true
        plate.layer!.cornerRadius = d / 2
        plate.layer!.backgroundColor = NSColor(white: 0, alpha: solidMaterials || highContrast ? 0.85 : 0.55).cgColor
        b.frame = plate.bounds
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.contentTintColor = .white
        b.press = true
        b.wantsLayer = true
        b.hoverInk = .white
        b.symbolConfiguration = .init(pointSize: d == 44 ? 18 : 12, weight: .semibold)
        b.dress(symbol, name)
        plate.addSubview(b)
        controls.addSubview(plate)
        return b
    }
    /// The button shows what it does next.
    func showState() {
        guard CACurrentMediaTime() - askedAt > 5 else { return }
        let on = tile.media == .audio
        if on { pausedHere = false }
        paint(on)
    }
    private func paint(_ playing: Bool) {
        let n = playing ? Copy.Mini.pause : Copy.Mini.play
        player.dress(playing ? "pause.fill" : "play.fill", n)
    }

    /// Applies theme, Increase Contrast, and Reduce Transparency styling across the video rim, corner resize cues,
    /// floating PiP pill, and non-PiP control plates.
    func restyle(_ th: Theme) {
        let light = th.light
        picture.borderWidth = highContrast ? 1 : Tokens.hairline
        picture.borderColor =
            NSColor(
                white: light ? 0 : 1,
                alpha: highContrast ? (light ? 0.45 : 0.6) : (light ? 0.14 : 0.22)
            ).cgColor
        let plateAlpha: CGFloat = solidMaterials || highContrast ? 0.85 : 0.55
        for plate in controls.subviews {
            plate.layer?.backgroundColor = NSColor(white: 0, alpha: plateAlpha).cgColor
        }
        for i in cornerCues.indices {
            cornerCasings[i].lineWidth = highContrast ? 4.0 : 3.5
            cornerCues[i].lineWidth = highContrast ? 2.5 : 2.0
        }
        updateCornerCues(animated: false, light: light)
        guard pipBar.superview === self, let l = pipBar.layer else { return }
        let alpha: CGFloat = solidMaterials || highContrast ? (light ? 0.96 : 0.94) : (light ? 0.88 : 0.80)
        l.backgroundColor = NSColor(white: light ? 0.98 : 0.10, alpha: alpha).cgColor
        l.borderWidth = highContrast ? 1 : Tokens.hairline
        l.borderColor =
            NSColor(white: light ? 0 : 1, alpha: highContrast ? (light ? 0.36 : 0.50) : (light ? 0.14 : 0.20)).cgColor
        l.shadowOpacity = light ? 0.18 : 0.35
        pipDivider?.layer?.backgroundColor = NSColor(white: light ? 0 : 1, alpha: light ? 0.14 : 0.18).cgColor
        pipGrip?.contentTintColor = NSColor(white: light ? 0.10 : 1, alpha: light ? 0.72 : 0.80)
        let tint = NSColor(white: light ? 0.10 : 1, alpha: 0.92)
        for b in [pipMore, pipGo, pipHide].compactMap({ $0 }) {
            b.contentTintColor = tint
            b.hoverInk = th.ink
        }
    }

    /// Builds a corner resize bracket concentric with `picture`'s rounded border at `out = 2 pt` outside `pic`.
    /// Tracks Apple's continuous corner curve (`CALayerCornerCurve.continuous`) at any radius without clamping to 16 pt,
    /// falling back to a circular arc only on pill-shaped extremes where `1.5287 * rad` would reach half a side.
    static func cornerCuePath(for pic: CGRect, dx: CGFloat, dy: CGFloat, radius r: CGFloat) -> CGPath {
        let out: CGFloat = 2
        let effR = max(0, min(r, min(pic.width, pic.height) * 0.5))
        let outerW = pic.width + 2 * out
        let outerH = pic.height + 2 * out
        let minOuter = min(outerW, outerH)
        let rad = max(4, min(effR + out, minOuter * 0.5))
        let xEdge = dx < 0 ? pic.minX - out : pic.maxX + out
        let yEdge = dy < 0 ? pic.minY - out : pic.maxY + out
        let span = 1.528665 * rad
        let path = CGMutablePath()
        if span <= minOuter * 0.46 {
            let desiredArm = max(3, min(8, 11 - rad * 0.18))
            let arm = min(desiredArm, max(0, minOuter * 0.46 - span))
            func pt(_ alongX: CGFloat, _ alongY: CGFloat) -> CGPoint {
                CGPoint(x: xEdge - dx * alongX, y: yEdge - dy * alongY)
            }
            if arm > 0.25 {
                path.move(to: pt(0, span + arm))
                path.addLine(to: pt(0, span))
            } else {
                path.move(to: pt(0, span))
            }
            path.addCurve(
                to: pt(0.074911 * rad, 0.631494 * rad),
                control1: pt(0, 1.088490 * rad),
                control2: pt(0, 0.868407 * rad))
            path.addCurve(
                to: pt(0.631494 * rad, 0.074911 * rad),
                control1: pt(0.169060 * rad, 0.372824 * rad),
                control2: pt(0.372824 * rad, 0.169060 * rad))
            path.addCurve(
                to: pt(span, 0),
                control1: pt(0.868407 * rad, 0),
                control2: pt(1.088490 * rad, 0))
            if arm > 0.25 {
                path.addLine(to: pt(span + arm, 0))
            }
            return path
        }
        let arm = max(0, min(6, minOuter * 0.48 - rad))
        let start = CGPoint(x: xEdge, y: yEdge - dy * (rad + arm))
        let cornerPt = CGPoint(x: xEdge, y: yEdge)
        let end = CGPoint(x: xEdge - dx * (rad + arm), y: yEdge)
        path.move(to: start)
        path.addArc(tangent1End: cornerPt, tangent2End: end, radius: rad)
        path.addLine(to: end)
        return path
    }

    private func isCornerActive(_ dir: (dx: CGFloat, dy: CGFloat)) -> Bool {
        guard let a = activeResize else { return false }
        if a.dx != 0 && a.dy != 0 { return a.dx == dir.dx && a.dy == dir.dy }
        if a.dx != 0 { return a.dx == dir.dx }
        if a.dy != 0 { return a.dy == dir.dy }
        return false
    }

    private func updateCornerCues(animated: Bool, light: Bool = HotSettings.shared.themeLight) {
        let movingDrag = held && activeResize == nil
        let show = !movingDrag && (hovered || held || activeResize != nil)
        // Video frames are frequently dark regardless of canvas theme; keep white brackets with dark casing.
        let idleStroke = NSColor(white: 1, alpha: highContrast ? 0.95 : 0.88).cgColor
        let casingStroke = NSColor(white: 0, alpha: 0.48).cgColor
        let accentStroke = Tokens.accent.cgColor
        for (i, dir) in cornerDirs.enumerated() {
            let active = show && isCornerActive(dir)
            let targetOpacity: Float = !show ? 0 : (active ? 0.95 : 0.45)
            let cue = cornerCues[i]
            let casing = cornerCasings[i]
            cue.strokeColor = active ? accentStroke : idleStroke
            casing.strokeColor = casingStroke
            if targetOpacity > 0 {
                cue.isHidden = false
                casing.isHidden = false
            }
            if animated && cue.opacity != targetOpacity {
                let dur = targetOpacity > cue.opacity ? Tokens.hoverIn : Tokens.hoverOut
                CATransaction.begin()
                if targetOpacity == 0 {
                    CATransaction.setCompletionBlock { [weak cue, weak casing] in
                        if cue?.opacity == 0 { cue?.isHidden = true }
                        if casing?.opacity == 0 { casing?.isHidden = true }
                    }
                }
                for l in [cue, casing] {
                    let a = CABasicAnimation(keyPath: "opacity")
                    a.fromValue = l.presentation()?.opacity ?? l.opacity
                    a.toValue = l === cue ? targetOpacity : targetOpacity * 0.75
                    a.duration = dur
                    a.timingFunction = easeOut
                    l.add(a, forKey: "cueFade")
                }
                CATransaction.commit()
            }
            cue.opacity = targetOpacity
            casing.opacity = targetOpacity * 0.75
            if targetOpacity == 0, !animated || calm {
                cue.isHidden = true
                casing.isHidden = true
            }
        }
    }

    private func syncPipBarLayout() {
        guard pipBar.superview === self else { return }
        let pic = pipPictureRect
        let hasGo = canvas?.pipSourceTile() != nil
        pipGo?.isHidden = !hasGo
        pipHide?.frame = NSRect(x: hasGo ? 95 : 70, y: 2, width: 24, height: 22)
        let bw: CGFloat = hasGo ? 123 : 98
        let bh = MiniPlayer.pipBarHeight
        pipBar.frame = NSRect(
            x: ((bounds.width - bw) / 2).rounded(),
            y: pic.maxY + MiniPlayer.pipBarGap,
            width: bw,
            height: bh)
        if (pipBarShown || pipBar.alphaValue > 0.01), pipBar.bounds.size != lastPipShadowSize {
            lastPipShadowSize = pipBar.bounds.size
            pipBar.layer?.shadowPath = CGPath(
                roundedRect: pipBar.bounds, cornerWidth: bh / 2, cornerHeight: bh / 2, transform: nil)
        }
    }

    private func popDragCursorIfNeeded() {
        guard dragCursorPushed else { return }
        dragCursorPushed = false
        NSCursor.pop()
    }

    /// Aborts any active move or resize drag cleanly (lost mouse-up, app resign/hide, Space switch, or `endMini()`),
    /// popping `NSCursor.closedHand`, resetting transform/lift, and clearing resize state.
    func cancelDrag() {
        hoverOutWork?.cancel()
        hoverOutWork = nil
        pipEnterWork?.cancel()
        pipEnterWork = nil
        pendingPipEnterPoint = nil
        let wasHeld = grab != nil
        let wasMoving = grab.map { $0.x == 0 && $0.y == 0 } ?? false
        let wasDragged = dragged
        grab = nil
        dragged = false
        onPipBar = false
        activeResize = nil
        popDragCursorIfNeeded()
        if wasHeld {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.setAffineTransform(.identity)
            CATransaction.commit()
            applyDragLift(false, animated: false)
            if wasMoving && wasDragged, superview != nil, let c = canvas {
                let f = c.miniFrame(self)
                placed = f
                frame = f
            }
            updateCornerCues(animated: false)
            window?.invalidateCursorRects(for: self)
        }
    }

    private func applyDragLift(_ on: Bool, animated: Bool = true) {
        let liftPic = on ? CATransform3DMakeScale(1.015, 1.015, 1) : CATransform3DIdentity
        let barDy = on ? max(2, (pipPictureRect.height * 0.0075).rounded()) : 0
        let liftBar = on ? CATransform3DMakeTranslation(0, barDy, 0) : CATransform3DIdentity
        guard animated, !calm else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for l in [picture, shadowLayer] {
                l.removeAnimation(forKey: "dragLift")
                l.transform = liftPic
            }
            if let bl = pipBar.layer {
                bl.removeAnimation(forKey: "dragLift")
                bl.transform = liftBar
            }
            CATransaction.commit()
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Tokens.lift)
        CATransaction.setAnimationTimingFunction(easeOut)
        for l in [picture, shadowLayer] {
            let a = CABasicAnimation(keyPath: "transform")
            a.fromValue = l.presentation()?.transform ?? l.transform
            a.toValue = liftPic
            a.duration = Tokens.lift
            a.timingFunction = easeOut
            l.transform = liftPic
            l.add(a, forKey: "dragLift")
        }
        if pipBar.superview === self, let bl = pipBar.layer {
            let a = CABasicAnimation(keyPath: "transform")
            a.fromValue = bl.presentation()?.transform ?? bl.transform
            a.toValue = liftBar
            a.duration = Tokens.lift
            a.timingFunction = easeOut
            bl.transform = liftBar
            bl.add(a, forKey: "dragLift")
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let pic = pipPictureRect
        picture.frame = pic
        controls.frame = pic
        // a window has round corners of its own: past them it is black
        let rawR = isPip ? 18 * pic.width / max(tile.size.width, 1) : MiniPlayer.radius
        let r = min(rawR, min(pic.width, pic.height) * 0.5)
        picture.cornerRadius = r
        let p = controls.subviews
        let top = pic.height - 36
        p[0].setFrameOrigin(NSPoint(x: 8, y: top))
        p[2].setFrameOrigin(NSPoint(x: pic.width - 36, y: top))
        p[1].setFrameOrigin(NSPoint(x: pic.width - 70, y: top))
        p[3].setFrameOrigin(NSPoint(x: ((pic.width - 44) / 2).rounded(), y: ((pic.height - 44) / 2).rounded()))
        syncPipBarLayout()
        if pic != lastCornerPicRect || abs(r - lastCornerRadius) > 0.05 {
            lastCornerPicRect = pic
            lastCornerRadius = r
            for (i, dir) in cornerDirs.enumerated() {
                let path = Self.cornerCuePath(for: pic, dx: dir.dx, dy: dir.dy, radius: r)
                cornerCasings[i].path = path
                cornerCues[i].path = path
            }
        }
        if pic != lastShadowPicRect {
            lastShadowPicRect = pic
            shadowLayer.frame = pic.insetBy(dx: -MiniPlayer.shadowMargin, dy: -MiniPlayer.shadowMargin)
        }
        CATransaction.commit()
        if isPip, canvas?.pipInside == true { canvas?.syncPipHand(in: self) }
        if !held { window?.invalidateCursorRects(for: self) }
    }
    override func resetCursorRects() {
        guard #available(macOS 15.0, *) else { return }
        let h = MiniPlayer.halo
        let e = MiniPlayer.edge
        let c = MiniPlayer.cornerEdge
        let pic = pipPictureRect
        guard pic.width > 0, pic.height > 0 else { return }
        let outer = pic.insetBy(dx: -h, dy: -h)
        // Option-hover turns the entire PiP surface (edges and corners included) into a move grab, excluding pipBar.
        if isPip, optionHover {
            if pipBarShown, pipBar.superview === self {
                let belowBarH = max(0, min(outer.maxY, pipBar.frame.minY) - outer.minY)
                if belowBarH > 0 {
                    addCursorRect(
                        NSRect(x: outer.minX, y: outer.minY, width: outer.width, height: belowBarH),
                        cursor: .openHand)
                }
                let topBandH = max(0, outer.maxY - pipBar.frame.minY)
                if topBandH > 0 {
                    let leftW = max(0, pipBar.frame.minX - 2 - outer.minX)
                    if leftW > 0 {
                        addCursorRect(
                            NSRect(x: outer.minX, y: pipBar.frame.minY, width: leftW, height: topBandH),
                            cursor: .openHand)
                    }
                    let rightStart = pipBar.frame.maxX + 2
                    let rightW = max(0, outer.maxX - rightStart)
                    if rightW > 0 {
                        addCursorRect(
                            NSRect(x: rightStart, y: pipBar.frame.minY, width: rightW, height: topBandH),
                            cursor: .openHand)
                    }
                }
                addCursorRect(
                    NSRect(
                        x: pipBar.frame.minX, y: pipBar.frame.minY,
                        width: MiniPlayer.pipBarGripWidth, height: pipBar.frame.height),
                    cursor: .openHand)
            } else {
                addCursorRect(outer, cursor: .openHand)
            }
            return
        }
        let cw = min(h + c, pic.width * 0.45)
        let ch = min(h + c, pic.height * 0.45)
        let ew = h + e
        let eEff = min(e, min(pic.width, pic.height) * 0.25)
        // Four 20x20 pt corner resize targets (6 pt exterior + 14 pt interior), excluding revealed top buttons.
        let excludedButtons: [NSRect] =
            (!isPip && !controls.isHidden && controls.alphaValue > 0.05)
            ? controls.subviews.prefix(3).map { $0.convert($0.bounds, to: self) } : []
        func addResizeRect(_ r: NSRect, cursor: NSCursor) {
            guard r.width > 0, r.height > 0 else { return }
            var pieces = [r]
            for ex in excludedButtons {
                var next: [NSRect] = []
                for p in pieces {
                    let hit = p.intersection(ex)
                    if hit.isNull || hit.width <= 0 || hit.height <= 0 {
                        next.append(p)
                        continue
                    }
                    if hit.minX > p.minX {
                        next.append(NSRect(x: p.minX, y: p.minY, width: hit.minX - p.minX, height: p.height))
                    }
                    if hit.maxX < p.maxX {
                        next.append(NSRect(x: hit.maxX, y: p.minY, width: p.maxX - hit.maxX, height: p.height))
                    }
                    if hit.minY > p.minY {
                        next.append(NSRect(x: hit.minX, y: p.minY, width: hit.width, height: hit.minY - p.minY))
                    }
                    if hit.maxY < p.maxY {
                        next.append(NSRect(x: hit.minX, y: hit.maxY, width: hit.width, height: p.maxY - hit.maxY))
                    }
                }
                pieces = next
            }
            for piece in pieces where piece.width > 0.5 && piece.height > 0.5 {
                addCursorRect(piece, cursor: cursor)
            }
        }
        addResizeRect(
            NSRect(x: outer.minX, y: outer.minY, width: cw, height: ch),
            cursor: .frameResize(position: .bottomLeft, directions: .all))
        addResizeRect(
            NSRect(x: outer.maxX - cw, y: outer.minY, width: cw, height: ch),
            cursor: .frameResize(position: .bottomRight, directions: .all))
        addResizeRect(
            NSRect(x: outer.minX, y: outer.maxY - ch, width: cw, height: ch),
            cursor: .frameResize(position: .topLeft, directions: .all))
        addResizeRect(
            NSRect(x: outer.maxX - cw, y: outer.maxY - ch, width: cw, height: ch),
            cursor: .frameResize(position: .topRight, directions: .all))
        // Four 14 pt edge resize targets between corners.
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
            if isPip, pipBarShown, pipBar.superview === self {
                let leftSpan = max(0, pipBar.frame.minX - 2 - (outer.minX + cw))
                if leftSpan > 0 {
                    addCursorRect(
                        NSRect(x: outer.minX + cw, y: outer.maxY - ew, width: leftSpan, height: ew),
                        cursor: .frameResize(position: .top, directions: .all))
                }
                let barSpanStart = max(outer.minX + cw, pipBar.frame.minX - 2)
                let barSpanEnd = min(outer.maxX - cw, pipBar.frame.maxX + 2)
                if barSpanEnd > barSpanStart, eEff > 0 {
                    addCursorRect(
                        NSRect(x: barSpanStart, y: pic.maxY - eEff, width: barSpanEnd - barSpanStart, height: eEff),
                        cursor: .frameResize(position: .top, directions: .all))
                }
                let rightStart = max(outer.minX + cw, pipBar.frame.maxX + 2)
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
        if isPip, pipBarShown, pipBar.superview === self {
            addCursorRect(
                NSRect(
                    x: pipBar.frame.minX, y: pipBar.frame.minY,
                    width: MiniPlayer.pipBarGripWidth, height: pipBar.frame.height),
                cursor: .openHand)
        }
    }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? {
        let local =
            superview.map { $0.convert(p, to: self) }
            ?? CGPoint(x: p.x - frame.minX, y: p.y - frame.minY)
        let zone = Self.classifyHit(
            local: local, bounds: bounds, isPip: isPip, pipBarFrame: pipBar.frame,
            pipBarVisible: pipBarShown || pipBar.alphaValue > 0.05)
        switch zone {
        case .outside:
            return nil
        case .pipBar:
            let h = super.hitTest(p)
            return h is Press ? h : self
        case .pipBridge:
            return self
        case .resize:
            // Non-PiP corner controls sit near the top corners of `picture`; keep them clickable when revealed.
            if !isPip, controls.alphaValue > 0.05, let h = super.hitTest(p), h is Press { return h }
            return self
        case .videoBody:
            let h = super.hitTest(p)
            return h == nil || h is Press ? h : self
        }
    }  // a plain view over it would keep the first press for itself while Chrome is in front
    override func mouseEntered(with e: NSEvent) {
        hoverOutWork?.cancel()
        hoverOutWork = nil
        if isPip {
            handlePipMove(e)
        } else {
            hovered = true
            updateCornerCues(animated: true)
            mark(1)
        }
    }
    override func mouseMoved(with e: NSEvent) {
        if isPip {
            handlePipMove(e)
        } else if !held {
            let local = convert(e.locationInWindow, from: nil)
            let zone = Self.classifyHit(
                local: local, bounds: bounds, isPip: false, pipBarFrame: .zero, pipBarVisible: false)
            hovered = zone != .outside
            updateActiveZone(zone, option: false)
        }
    }
    override func mouseExited(with e: NSEvent) {
        pipEnterWork?.cancel()
        pipEnterWork = nil
        pendingPipEnterPoint = nil
        if isPip {
            if canvas?.pipInside != true, !held { scheduleHoverOut() }
        } else {
            hovered = false
            activeResize = nil
            updateCornerCues(animated: true)
            mark(0)
        }
    }
    func scheduleHoverOut() {
        hoverOutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.held, self.canvas?.pipInside != true else { return }
            self.hoverOutWork = nil
            self.setPipBar(false)
        }
        hoverOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }
    func updateActiveZone(_ zone: PipHitZone, option: Bool) {
        let nextDir = option ? nil : zone.resizeDirection
        let dirChanged = activeResize?.dx != nextDir?.dx || activeResize?.dy != nextDir?.dy
        let optChanged = optionHover != option
        activeResize = nextDir
        optionHover = option
        if dirChanged { updateCornerCues(animated: true) }
        if optChanged, !held { window?.invalidateCursorRects(for: self) }
    }
    /// Syncs Option-hover state on `.flagsChanged` even when the pointer stays stationary over the PiP.
    func updateOptionModifier(_ option: Bool, atScreenPoint screenPt: CGPoint) {
        guard isPip, !held, let c = canvas else { return }
        let vp = c.viewPoint(screenPt)
        let local = convert(vp, from: c)
        let barVis = pipBarShown || pipBar.alphaValue > 0.05
        let zone = Self.classifyHit(
            local: local, bounds: bounds, isPip: true, pipBarFrame: pipBar.frame, pipBarVisible: barVis)
        if zone == .outside {
            if optionHover { updateActiveZone(.outside, option: false) }
            return
        }
        updateActiveZone(zone, option: option)
        if !option, NSEvent.pressedMouseButtons == 0,
            c.window?.isOnActiveSpace == true, NSApp.isActive || c.familyFront
        {
            let enterZone = Self.classifyHit(
                local: local, bounds: bounds, isPip: true, pipBarFrame: pipBar.frame, pipBarVisible: barVis,
                inset: MiniPlayer.edge + 2, corner: MiniPlayer.cornerEdge + 2)
            if enterZone == .videoBody {
                schedulePipEnter(at: vp)
            } else {
                cancelPipEnter()
            }
        } else if option {
            cancelPipEnter()
        }
    }
    private func cancelPipEnter() {
        pipEnterWork?.cancel()
        pipEnterWork = nil
        pendingPipEnterPoint = nil
    }
    private func schedulePipEnter(at viewPoint: CGPoint) {
        pendingPipEnterPoint = viewPoint
        guard pipEnterWork == nil, canvas?.pipInside != true else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pipEnterWork = nil
            guard let c = self.canvas, !self.held, !self.optionHover,
                c.pipInside != true, !NSEvent.modifierFlags.contains(.option),
                let pt = self.pendingPipEnterPoint
            else { return }
            let local = self.convert(pt, from: c)
            let zone = Self.classifyHit(
                local: local, bounds: self.bounds, isPip: true, pipBarFrame: self.pipBar.frame,
                pipBarVisible: self.pipBarShown || self.pipBar.alphaValue > 0.05,
                inset: MiniPlayer.edge + 2, corner: MiniPlayer.cornerEdge + 2)
            if zone == .videoBody {
                c.enterPip(at: pt, in: self)
            }
        }
        pipEnterWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }
    func setPipBar(_ show: Bool) {
        hoverOutWork?.cancel()
        hoverOutWork = nil
        if !show { cancelPipEnter() }
        let cuesChanged: Bool
        if show {
            cuesChanged = !hovered
            hovered = true
        } else {
            cuesChanged = hovered || activeResize != nil || optionHover
            hovered = false
            activeResize = nil
            optionHover = false
        }
        if cuesChanged { updateCornerCues(animated: true) }
        guard pipBar.superview === self else { return }
        guard show != pipBarShown else { return }
        pipBarShown = show
        pipBarSlideGen &+= 1
        let gen = pipBarSlideGen
        if show { syncPipBarLayout() }
        window?.invalidateCursorRects(for: self)
        let dur = show ? Tokens.hoverIn : Tokens.hoverOut
        if !calm, let l = pipBar.layer {
            let curOffset = (l.presentation()?.position.y ?? l.position.y) - l.position.y
            l.removeAnimation(forKey: "pipBarSlide")
            let slide = CABasicAnimation(keyPath: "position.y")
            slide.isAdditive = true
            slide.fromValue = curOffset != 0 ? curOffset : (show ? -3.0 : 0.0)
            slide.toValue = show ? 0.0 : -3.0
            slide.duration = dur
            slide.timingFunction = easeOut
            if !show {
                slide.fillMode = .forwards
                slide.isRemovedOnCompletion = false
            }
            l.add(slide, forKey: "pipBarSlide")
        }
        NSAnimationContext.runAnimationGroup(
            {
                $0.duration = dur
                $0.timingFunction = easeOut
                pipBar.animator().alphaValue = show ? 1 : 0
            },
            completionHandler: { [weak self] in
                guard let self, self.pipBarSlideGen == gen, !self.pipBarShown else { return }
                if self.pipBar.alphaValue < 0.01 {
                    self.pipBar.layer?.removeAnimation(forKey: "pipBarSlide")
                }
            })
        if !show {
            DispatchQueue.main.asyncAfter(deadline: .now() + dur + 0.08) { [weak self] in
                guard let self, self.pipBarSlideGen == gen, !self.pipBarShown else { return }
                self.pipBar.layer?.removeAnimation(forKey: "pipBarSlide")
            }
        }
    }
    private func handlePipMove(_ e: NSEvent) {
        guard let c = canvas, !held else { return }
        hoverOutWork?.cancel()
        hoverOutWork = nil
        let local = convert(e.locationInWindow, from: nil)
        let option = e.modifierFlags.contains(.option)
        let zone = Self.classifyHit(
            local: local, bounds: bounds, isPip: true, pipBarFrame: pipBar.frame,
            pipBarVisible: pipBarShown || pipBar.alphaValue > 0.05)
        if zone == .outside {
            if c.pipInside != true { scheduleHoverOut() }
            return
        }
        setPipBar(true)
        updateActiveZone(zone, option: option)
        // Enter native 120 fps cursor passthrough only inside the inset video body (2 pt hysteresis), never on
        // Option-hover (Option-drag moves the PiP from anywhere on the video without pausing).
        let enterZone = Self.classifyHit(
            local: local, bounds: bounds, isPip: true, pipBarFrame: pipBar.frame,
            pipBarVisible: pipBarShown || pipBar.alphaValue > 0.05,
            inset: MiniPlayer.edge + 2, corner: MiniPlayer.cornerEdge + 2)
        if enterZone == .videoBody, !option, let sv = superview {
            schedulePipEnter(at: convert(local, to: sv))
        } else {
            cancelPipEnter()
        }
    }
    private func mark(_ a: CGFloat) {
        NSAnimationContext.runAnimationGroup {
            $0.duration = a == 1 ? Tokens.hoverIn : Tokens.hoverOut
            $0.timingFunction = easeOut
            controls.animator().alphaValue = a
        }
    }
    override func scrollWheel(with e: NSEvent) {}  // not the canvas's: the view must not move under it
    override func magnify(with e: NSEvent) {
        guard let c = canvas else { return }
        if tile === c.pip {
            c.pipWide *= 1 + e.magnification
        } else {
            c.miniWide *= 1 + e.magnification
        }
        placed = c.miniFrame(self)
        frame = placed
        if e.phase == .ended || e.phase == .cancelled {
            c.saveMini()
            c.settled = false
        }
    }
    override func rightMouseDown(with e: NSEvent) {
        guard let c = canvas else { return }
        let m = tile === c.pip ? c.pipSizeMenu(self) : c.miniMenu(self)
        log("menu: mini")
        NSMenu.popUpContextMenu(m.withIcons, with: e, for: self)
        letGoAt = CACurrentMediaTime()
    }
    override func mouseDown(with e: NSEvent) {
        // caught on its way: from where you see it
        if let l = layer, let p = l.presentation(), l.animationKeys()?.contains("throwX") == true {
            l.removeAnimation(forKey: "throwX")
            l.removeAnimation(forKey: "throwY")
            setFrameOrigin(p.frame.origin)
        }
        let p = convert(e.locationInWindow, from: nil)
        let option = e.modifierFlags.contains(.option)
        let zone = Self.classifyHit(
            local: p, bounds: bounds, isPip: isPip, pipBarFrame: pipBar.frame,
            pipBarVisible: pipBarShown || pipBar.alphaValue > 0.05)
        onPipBar = isPip && (zone == .pipBar || zone == .pipBridge)
        let resizeDir: (dx: CGFloat, dy: CGFloat)? = (onPipBar || option) ? nil : zone.resizeDirection
        grab = (e.locationInWindow, frame, resizeDir?.dx ?? 0, resizeDir?.dy ?? 0, option, false)
        activeResize = resizeDir
        updateCornerCues(animated: true)
        dragged = false
        trail = [(e.timestamp, e.locationInWindow)]
    }
    override func mouseDragged(with e: NSEvent) {
        guard let g = grab, let c = canvas else { return }
        let d = CGPoint(x: e.locationInWindow.x - g.at.x, y: e.locationInWindow.y - g.at.y)
        guard dragged || hypot(d.x, d.y) > 4 else { return }
        if !dragged {
            dragged = true
            drawn = 0
            lateOnes = 0
            since = CACurrentMediaTime()
            if g.x == 0, g.y == 0 {
                if !dragCursorPushed {
                    dragCursorPushed = true
                    NSCursor.closedHand.push()
                }
                applyDragLift(true)
            }
        }
        trail = trail.suffix(5) + [(e.timestamp, e.locationInWindow)]
        c.wake()  // the frame moves it (follow), not the event
    }
    /// Hands off a native browser drag started inside an adopted floating PiP directly into a smooth MiniPlayer
    /// move drag so dragging the PiP across the canvas snaps it to whichever corner you drop it in.
    func beginCarriedMoveDrag(fromScreen screenPt: CGPoint) {
        guard let c = canvas, let w = window else { return }
        if let l = layer, let p = l.presentation(), l.animationKeys()?.contains("throwX") == true {
            l.removeAnimation(forKey: "throwX")
            l.removeAnimation(forKey: "throwY")
            setFrameOrigin(p.frame.origin)
        }
        let appKitScreen = NSPoint(x: screenPt.x, y: mainTop() - screenPt.y)
        let winPt = w.convertPoint(fromScreen: appKitScreen)
        let now = CACurrentMediaTime()
        grab = (winPt, frame, 0, 0, false, true)
        onPipBar = false
        activeResize = nil
        dragged = true
        drawn = 0
        lateOnes = 0
        since = now
        trail = [(now, winPt)]
        if !dragCursorPushed {
            dragCursorPushed = true
            NSCursor.closedHand.push()
        }
        applyDragLift(true)
        updateCornerCues(animated: true)
        c.wake()
    }
    /// Once a frame while it is in your hand (tick), in that frame's one commit, at the pointer's place then.
    /// Setting the view's frame on each mouse event made the drag rough: events come at their own times, so a
    /// frame showed two steps and the next one none. A move is the layer's transform only; the view gets its
    /// frame when you let go.
    func follow(late: Bool, at overrideWindowPoint: CGPoint? = nil) {
        guard let g = grab, dragged, let c = canvas, let w = window else { return }
        let p = overrideWindowPoint ?? w.convertPoint(fromScreen: NSEvent.mouseLocation)
        if overrideWindowPoint == nil {
            if g.carried {
                if !c.handHolds() {
                    finishDrag(atWindowPoint: p, timestamp: CACurrentMediaTime())
                    return
                }
            } else if NSEvent.pressedMouseButtons & 1 == 0 {
                cancelDrag()
                return
            }
        }
        drawn += 1
        if late, drawn > 1 { lateOnes += 1 }
        if g.carried {
            trail = trail.suffix(5) + [(CACurrentMediaTime(), p)]
        }
        let d = CGPoint(x: p.x - g.at.x, y: p.y - g.at.y)
        guard g.x != 0 || g.y != 0 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer!.setAffineTransform(CGAffineTransform(translationX: d.x, y: d.y))
            CATransaction.commit()
            return
        }
        // An edge: the shape stays, the opposite side stays where it is, measured on pure video dimensions
        // excluding the exterior resize halo and floating PiP header band.
        let h = MiniPlayer.halo
        let topPad = tile === c.pip ? MiniPlayer.pipHeader : h
        let picW = max(1, g.frame.width - 2 * h)
        let picH = max(1, g.frame.height - h - topPad)
        let wide = max(
            g.x == 0 ? -.infinity : picW + g.x * d.x,
            g.y == 0 ? -.infinity : (picH + g.y * d.y) * picW / picH)
        let picShape = picW / picH
        if tile === c.pip {
            c.pipWide = wide
        } else {
            c.miniWide = MiniPlayer.wide(of: wide, shape: picShape)
        }
        let s = c.miniFrame(self).size
        let right: Bool
        let up: Bool
        if c.miniFreePosition(isPip: isPip) != nil {
            right = g.frame.midX > c.bounds.midX
            up = g.frame.midY > c.bounds.midY
        } else {
            let corner = UserDefaults.standard.object(forKey: "miniCorner") as? Int ?? 3
            right = corner & 1 == 1
            up = corner & 2 == 2
        }
        let anchorRight = g.x < 0 || (g.x == 0 && right)
        let anchorTop = g.y < 0 || (g.y == 0 && up)
        frame = NSRect(
            x: anchorRight ? g.frame.maxX - s.width : g.frame.minX,
            y: anchorTop ? g.frame.maxY - s.height : g.frame.minY,
            width: s.width, height: s.height)
    }
    override func mouseUp(with e: NSEvent) {
        guard let g = grab else { return }
        let wasOnBar = onPipBar
        guard dragged, canvas != nil else {
            grab = nil
            onPipBar = false
            popDragCursorIfNeeded()
            applyDragLift(false)
            activeResize = nil
            updateCornerCues(animated: true)
            let p = convert(e.locationInWindow, from: nil)
            let isResizeOrOption = g.x != 0 || g.y != 0 || g.option
            if let c = canvas, tile === c.pip {
                let pic = pipPictureRect
                if !wasOnBar, !isResizeOrOption, pic.contains(p), pic.width > 0, pic.height > 0 {
                    c.pipClick((p.x - pic.minX) / pic.width, 1 - (p.y - pic.minY) / pic.height)
                }
                if frame.origin != placed.origin { settle(.zero) }  // caught on its way, and not dragged
            } else {
                if !isResizeOrOption {
                    go()
                } else if frame.origin != placed.origin {
                    settle(.zero)
                }
            }
            return
        }
        finishDrag(atWindowPoint: e.locationInWindow, timestamp: e.timestamp)
    }
    func finishDrag(atWindowPoint endPt: CGPoint, timestamp: Double) {
        guard let g = grab, let c = canvas else { return }
        grab = nil
        onPipBar = false
        dragged = false
        popDragCursorIfNeeded()
        applyDragLift(false)
        activeResize = nil
        updateCornerCues(animated: true)
        letGoAt = CACurrentMediaTime()  // endPress
        if g.x == 0, g.y == 0 {  // where you see it is where it is
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer!.setAffineTransform(.identity)
            setFrameOrigin(NSPoint(x: g.frame.minX + endPt.x - g.at.x, y: g.frame.minY + endPt.y - g.at.y))
            CATransaction.commit()
        }
        log(
            "mini: \(g.x == 0 && g.y == 0 ? "dragged" : "sized") \(drawn) frames in \(Int((CACurrentMediaTime() - since) * 1000)) ms, \(lateOnes) late"
        )
        // Free placement: calm drops stay right where released; flicks gently project and clamp inside bounds.
        // Only move drags update free position (or resize drags preserve it without snapping to a corner).
        var v = CGPoint.zero
        if g.x == 0, g.y == 0 {
            if let a = trail.first(where: { timestamp - $0.t < 0.1 }), timestamp - a.t > 0.005 {
                v = CGPoint(x: (endPt.x - a.p.x) / (timestamp - a.t), y: (endPt.y - a.p.y) / (timestamp - a.t))
            }
            let flicked = hypot(v.x, v.y) > 120
            let projected =
                flicked
                ? CGPoint(x: frame.origin.x + v.x * 0.16, y: frame.origin.y + v.y * 0.16)
                : frame.origin
            let topInset = c.notchOverlap
            let leftInset = c.leftDockClearance()
            let rightInset = c.rightDockClearance()
            let target = MiniPlayer.clampedFreeOrigin(
                projected, size: frame.size, in: c.bounds,
                topInset: topInset, leftInset: leftInset, rightInset: rightInset)
            let norm = MiniPlayer.normalizedFreeOrigin(
                target, size: frame.size, in: c.bounds,
                topInset: topInset, leftInset: leftInset, rightInset: rightInset)
            c.setMiniFreePosition(norm, isPip: isPip)
            haptic(.land)
            c.saveMini()
            c.settled = false
            settle(v)
            log("mini: placed at \(Int(target.x)),\(Int(target.y)), \(Int(frame.width))x\(Int(frame.height))")
        } else {
            if c.miniFreePosition(isPip: isPip) != nil {
                let topInset = c.notchOverlap
                let leftInset = c.leftDockClearance()
                let rightInset = c.rightDockClearance()
                let target = MiniPlayer.clampedFreeOrigin(
                    frame.origin, size: frame.size, in: c.bounds,
                    topInset: topInset, leftInset: leftInset, rightInset: rightInset)
                let norm = MiniPlayer.normalizedFreeOrigin(
                    target, size: frame.size, in: c.bounds,
                    topInset: topInset, leftInset: leftInset, rightInset: rightInset)
                c.setMiniFreePosition(norm, isPip: isPip)
            }
            haptic(.snap)
            c.saveMini()
            c.settled = false
            settle(v)
            log(
                "mini: resized at \(Int(frame.minX)),\(Int(frame.minY)), \(Int(frame.width))x\(Int(frame.height))"
            )
        }
    }
    /// The bars came or went: to its place beside them.
    func makeRoom() {
        if !held, superview != nil, let c = canvas, c.miniFrame(self).origin != placed.origin {
            settle(.zero, Tokens.panelOpen)
        }
    }  // in step with the map that pushes it
    /// To its place, from where it is, with the hand's speed v.
    private func settle(_ v: CGPoint, _ spring: Tokens.Spring = Tokens.miniMove) {
        guard let c = canvas else { return }
        var from = frame.origin
        if let l = layer, l.animation(forKey: "throwY") != nil, let p = l.presentation() {
            from.x += p.position.x - l.position.x
            from.y += p.position.y - l.position.y
        }  // turned round on its way: from where you see it
        placed = c.miniFrame(self)
        frame = placed
        c.layoutCaptureOverlays()
        c.layoutToastAndCoach()
        guard !calm else { return }
        for (key, by, speed) in [("X", from.x - placed.minX, v.x), ("Y", from.y - placed.minY, v.y)] {
            let a = Tokens.spring("position.\(key.lowercased())", hypot(v.x, v.y) > 400 ? Tokens.miniThrow : spring)
            a.isAdditive = true
            a.fromValue = by
            a.toValue = 0
            if abs(by) > 1 { (a as? CASpringAnimation)?.initialVelocity = min(max(speed / -by, -30), 30) }
            layer!.add(a, forKey: "throw\(key)")
        }
    }
    /// The size is kept as the width of a 16:9 picture of the same area, so a tall video does not fill the screen.
    static func wide(of width: CGFloat, shape k: CGFloat) -> CGFloat {
        let safeK = k.isFinite && k > 0.05 ? k : 16.0 / 9.0
        return width / (safeK * 9 / 16).squareRoot()
    }
    static func size(_ wide: CGFloat, shape k: CGFloat, in b: CGSize) -> CGSize {
        let safeK = k.isFinite && k > 0.05 ? k : 16.0 / 9.0
        let maxW = b.width > 0 ? max(240, b.width * 0.6) : max(wide, 240)
        let w = min(max(wide, 240), maxW) * (safeK * 9 / 16).squareRoot()
        let maxH = b.height > 0 ? b.height * 0.7 : w / safeK
        let h = max(1, min(w / safeK, maxH))
        return CGSize(width: max(1, (h * safeK).rounded()), height: h.rounded())
    }
    func go() {
        guard let c = canvas else { return }
        log("mini: to window \(tile.id)")
        c.endMini()
        c.leaveTile()
        c.jump(to: tile)
    }
    func close() {
        guard let c = canvas else { return }
        c.miniClosed.insert(tile.id)
        c.endMini()
        c.settled = false
        log("mini: closed")
    }
    /// Routes through the same page-button play/pause path as PlayBar so pausing a video never toggles another app's
    /// music, falling back to the Mac's media key only when no track button exists.
    func playPause() {
        pausedHere = player.toolTip == Copy.Mini.pause
        paint(!pausedHere)
        askedAt = CACurrentMediaTime()
        tile.quietAt = askedAt
        if let c = canvas {
            c.toggleVideoPlayback(for: tile)
        }
        log("mini: \(pausedHere ? "pause" : "play")")
    }
}

/// Composes a window-normalized crop `videoPart` (0...1, y down) into `CALayer.contentsRect` space (0...1, y up),
/// preserving the tile's own `contentsRect` when the capture surface includes stage padding or a status bubble.
func miniContentsRect(videoPart r: CGRect, tileContentsRect cr: CGRect) -> CGRect {
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    let base: CGRect = {
        let hit = cr.intersection(unit)
        return hit.isNull || hit.width < 0.05 || hit.height < 0.05 ? unit : hit
    }()
    let rx = min(max(r.minX, 0), 1)
    let ry = min(max(r.minY, 0), 1)
    let rw = min(max(r.width, 0), 1 - rx)
    let rh = min(max(r.height, 0), 1 - ry)
    let yUp = 1 - (ry + rh)
    return CGRect(
        x: base.minX + rx * base.width,
        y: base.minY + yUp * base.height,
        width: rw * base.width,
        height: rh * base.height
    )
}

/// Pure gate for auto-popping MiniPlayer when a window plays audio off-view.
/// Always allows floating PiP; requires a detected valid video crop box for non-PiP auto-MiniPlayer so an
/// unrelated foreground website is never shown whole, suppresses decorative sidebar Canvas loops & card grids on
/// dedicated music players (`hasSongCover == true`), and rejects edge-pinned narrow portrait panels on general pages
/// while keeping centered Shorts/Reels/TikTok working.
func shouldAllowAutoMini(
    hasSongCover: Bool, isPip: Bool, videoPart: CGRect, tileSize: CGSize, isWeb: Bool = true
) -> Bool {
    if isPip { return true }
    let tw = max(tileSize.width, 1)
    let th = max(tileSize.height, 1)
    let r = videoPart
    guard !r.isNull, r.width > 0, r.height > 0 else { return false }
    let w = r.width * tw
    let h = r.height * th
    let aspect = w / max(h, 1)
    let area = r.width * r.height
    guard w >= 240, h >= 135, (0.4...2.6).contains(aspect) else { return false }
    if !isWeb, r.minX <= 0.01, r.minY <= 0.01, r.width >= 0.98, r.height >= 0.98 { return false }
    if hasSongCover {
        return aspect >= 1.15 && r.width >= 0.45 && area >= 0.25
    }
    if aspect < 0.7 && (r.minX > 0.55 || r.maxX < 0.45) && r.width < 0.42 { return false }
    return true
}

extension CanvasView {
    /// The part of the tile that is in the view, 0...1: at the landing when the view flies.
    private func inView(_ t: Tile) -> CGFloat {
        let r = (fly?.to ?? cam).toView(t.layer.frame)
        let area = r.width * r.height
        guard area > 0 else { return 0 }
        let s = r.intersection(bounds)
        return s.isNull ? 0 : s.width * s.height / area
    }
    /// Once a second, on the main thread (report). Remembers which window shows a moving picture while you see
    /// it (sound alone is music) and where in the window it moves (VideoPart.swift).
    func watchMini() {
        let now = CACurrentMediaTime()
        let away = outOfSight
        let busy = fly != nil || drag != nil
        for t in tiles.values {
            let fullVideo = page?.id == t.id
            let title = t.tabTitle ?? t.window?.title ?? ""
            let offView = away || inView(t) < 0.35
            var meta = t.videoWatchMeta
            let sizeChanged = !away && (meta.map { $0.size != t.size } ?? false)
            let titleChanged = !away && (meta.map { $0.title != title } ?? false)
            let contentChanged = sizeChanged || titleChanged
            if !away, contentChanged || meta == nil {
                meta = (title: title, size: t.size, offViewRetried: false)
                t.videoWatchMeta = meta
            }
            if titleChanged {
                invalidateStaleMediaForTitleChange(t, newPage: title)
            }
            if sizeChanged || titleChanged {
                t.videoPart = .null
                t.videoAt = 0
                if t === mini?.tile { settled = false }
            }
            let frontVideoEligible = t.media == .audio && (t.isWeb || t.frontAudio)
            Tile.lock.lock()
            if away {
                t.watched = false
            } else {
                if contentChanged || (t.media == .audio && !frontVideoEligible) {
                    t.video = VideoPart()
                    t.videoGen &+= 1
                }
                if offView, frontVideoEligible, !fullVideo, t.videoPart.isNull, t.video.quietRounds >= 10,
                    meta?.offViewRetried == false
                {
                    t.video = VideoPart()
                    t.videoGen &+= 1
                    t.videoWatchMeta = (title: title, size: t.size, offViewRetried: true)
                }
                // Stop 8 Hz IOSurface scans once the video box is stable (3 rounds) or an audio-only tab stays still
                // (10 s), and never scan while the video is in full screen or when audio comes from a background tab.
                t.watched = frontVideoEligible && !fullVideo && t.video.stableRounds < 3 && t.video.quietRounds < 10
            }
            let v = t.video
            if t.media == .quiet, now - t.quietAt > 10, t !== mini?.tile {
                t.video = VideoPart()
                t.videoGen &+= 1
            }
            Tile.lock.unlock()
            if contentChanged, t.media == .audio, t.lod.fps == 0 { settled = false }
            if !offView {
                miniClosed.remove(t.id)
                if !busy { lookProtected(t) }
            }
            if frontVideoEligible, v.rounds > 1 || (v.rounds >= 1 && !v.part.isNull) {
                if t.videoAt == 0 {
                    log("mini: window \(t.id) plays a video")
                    settled = false
                    wake()
                }
                t.videoAt = now
            } else if t.media == .audio && !frontVideoEligible {
                if t.videoAt > 0 || !t.videoPart.isNull {
                    t.videoAt = 0
                    t.videoPart = .null
                    if t === mini?.tile { settled = false }
                }
            } else if t.media == .quiet, t !== mini?.tile {
                if t.videoAt > 0 { videoHeld = t.id }
                t.videoAt = 0
            }
            if t.videoPart != v.part {
                t.videoPart = v.part
                if v.part.isNull {
                    log("mini: the video of window \(t.id) is none")
                } else {
                    log(
                        String(
                            format: "mini: the video of window %d is at %.3f,%.3f %.3fx%.3f", t.id, v.part.minX,
                            v.part.minY, v.part.width, v.part.height))
                }
                playBar?.newPicture(of: t.id)
                if t === mini?.tile { settled = false }
            }
        }
        if !busy && !away {
            discoverFloatingPipIfNeeded()
        }
        watchProtectedDesktopReturn()  // also out of sight: that is where you watch it
        mini?.showState()
        if !away, pickMini() !== mini?.tile { settled = false }  // the pass at rest changes it (updateLOD)
    }
    private func pickMini() -> Tile? {
        if let pip, !miniClosed.contains(pip.id) {
            if let src = pipSourceTile(), isConcealed(src) || src.paused == .concealed { return nil }
            return pip
        }
        guard Settings.shared.bool(.miniVideo), pipsOut.isEmpty else { return nil }
        let now = CACurrentMediaTime()
        // A pause leaves the picture for 10 s (Chrome takes the sound mark off the tab); a pause by its own
        // button, until you close it. Never show a recording call tab as an uncropped full-window mini player.
        let curMini = mini
        let can = tiles.values.filter { t in
            t.videoAt > 0
                && !t.videoPart.isNull
                && (t.isWeb || t.frontAudio || (curMini != nil && t === curMini?.tile && curMini!.pausedHere))
                && (t.media == .audio
                    || (curMini != nil && t === curMini?.tile && (curMini!.pausedHere || now - t.quietAt < 10)))
                && (t.media != .recording || !t.videoPart.isNull)
                && shouldAllowAutoMini(
                    hasSongCover: t.song?.cover != nil, isPip: t === pip, videoPart: t.videoPart, tileSize: t.size,
                    isWeb: t.isWeb)
                && !miniClosed.contains(t.id) && t.window != nil && t.staged && !t.closing && t.paused == nil
                && inView(t) < 0.35
        }
        return can.first { $0 === mini?.tile } ?? can.max { $0.videoAt < $1.videoAt }
    }
    /// The video's part of the window (units, y down), or all of it when its edges were not found or what they
    /// hold is small, very wide or very tall.
    func miniPart(_ t: Tile) -> CGRect {
        let r = t.videoPart
        let w = r.width * t.size.width
        let h = r.height * t.size.height
        return r.isNull || w < 240 || h < 135 || w / h > 2.6 || w / h < 0.4
            ? CGRect(x: 0, y: 0, width: 1, height: 1) : r
    }
    /// The pass at rest, before the rates are set.
    func updateMini() {
        let t = pickMini()
        if mini?.tile !== t { endMini() }
        guard let t else { return }
        if t === pip { parkPip() }
        let r = miniPart(t)
        let fresh = mini == nil
        if fresh {
            mini = MiniPlayer(t, self)
            mini!.picture.contents = t.layer.contents
            mini!.showState()
        }
        let m = mini!
        // Compose the window-normalized video crop with the tile's own contentsRect whenever m.picture is still
        // showing the uncropped tile surface (including while a fresh cropped MiniPlayer frame is pending).
        if fresh || (m.picture.contents as AnyObject?) === (t.layer.contents as AnyObject?) {
            m.picture.contentsRect = miniContentsRect(videoPart: r, tileContentsRect: t.layer.contentsRect)
        }
        let f = miniFrame(m)
        if m.placed != f, !m.held {
            m.placed = f
            m.frame = f
        }
        if t === pip { t.setLOD(LOD(res: miniLOD(t).res, fps: min(effectiveMaxHz, 60))) }
        guard fresh else { return }
        addSubview(m)
        rise(m)
        log("mini: shows window \(t.id)")
    }
    private static var pipWideCache: [ObjectIdentifier: (weak: WeakCanvasBox, value: CGFloat)] = [:]
    private final class WeakCanvasBox {
        weak var value: CanvasView?
        init(_ value: CanvasView) { self.value = value }
    }
    /// Direct picture width in `[160, maxW]` for floating PiP; kept separately from area-normalized `miniWide`.
    var pipWide: CGFloat {
        get {
            let key = ObjectIdentifier(self)
            if let hit = Self.pipWideCache[key], hit.weak.value === self, hit.value > 0 { return hit.value }
            let stored = UserDefaults.standard.double(forKey: "pipWide")
            let initial = stored > 0 ? CGFloat(stored) : 400
            Self.pipWideCache = Self.pipWideCache.filter { $0.value.weak.value != nil }
            Self.pipWideCache[key] = (WeakCanvasBox(self), initial)
            return initial
        }
        set {
            let floor: CGFloat = 160
            let cap = bounds.width > 0 ? max(floor, bounds.width * 0.6) : max(newValue, floor)
            let clamped = min(max(newValue, floor), cap)
            let key = ObjectIdentifier(self)
            Self.pipWideCache = Self.pipWideCache.filter { $0.value.weak.value != nil }
            Self.pipWideCache[key] = (WeakCanvasBox(self), clamped)
        }
    }
    /// Its size, as the width of a 16:9 picture; kept separately from floating PiP width (`pipWide`).
    var miniWide: CGFloat {
        get {
            if miniNow == 0 { miniNow = UserDefaults.standard.double(forKey: "miniWide") }
            return miniNow > 0 ? miniNow : 400
        }
        set {
            let floor: CGFloat = 240
            let cap = bounds.width > 0 ? max(floor, bounds.width * 0.6) : max(newValue, floor)
            miniNow = min(max(newValue, floor), cap)
        }
    }
    // when you let go, not at each step
    func saveMini() {
        if mini?.isPip == true {
            UserDefaults.standard.set(Double(pipWide), forKey: "pipWide")
        } else {
            UserDefaults.standard.set(Double(miniWide), forKey: "miniWide")
        }
    }
    static let pipFreePosKey = "pipFreePos"
    static let miniFreePosKey = "miniFreePos"

    func miniFreePosition(isPip: Bool) -> CGPoint? {
        let key = isPip ? Self.pipFreePosKey : Self.miniFreePosKey
        guard let arr = UserDefaults.standard.array(forKey: key) as? [Double], arr.count == 2,
            arr[0].isFinite, arr[1].isFinite
        else { return nil }
        return CGPoint(x: min(max(arr[0], 0), 1), y: min(max(arr[1], 0), 1))
    }

    func setMiniFreePosition(_ norm: CGPoint?, isPip: Bool) {
        let key = isPip ? Self.pipFreePosKey : Self.miniFreePosKey
        if let norm, norm.x.isFinite, norm.y.isFinite {
            UserDefaults.standard.set([Double(min(max(norm.x, 0), 1)), Double(min(max(norm.y, 0), 1))], forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// In the free spot you dragged it to, or else the corner you left it in (bit 0: right, bit 1: top), clear of
    /// the Dock, the notch, and the frame-rate box. Uses structural presence and explicit hover-expand `want`
    /// rather than bar `alphaValue` so hovering the mini player never shifts it vertically.
    func miniFrame(_ m: MiniPlayer) -> CGRect {
        let r = miniPart(m.tile)
        let tw = max(m.tile.size.width, 1)
        let th = max(m.tile.size.height, 1)
        let h = MiniPlayer.halo
        let picSize: CGSize
        let s: CGSize
        if m.tile === pip {
            let maxW = bounds.width > 0 ? max(160, bounds.width * 0.6) : max(tw, 160)
            let maxH = bounds.height > 0 ? max(120, bounds.height * 0.7) : max(th, 120)
            let aspect = tw / th
            let targetW = min(max(pipWide, 160), maxW)
            let picH = max(1, min(targetW / aspect, maxH))
            let picW = min(maxW, max(130, (picH * aspect).rounded()))
            picSize = CGSize(width: picW, height: picH.rounded())
            s = CGSize(width: picSize.width + 2 * h, height: picSize.height + h + MiniPlayer.pipHeader)
        } else {
            picSize = MiniPlayer.size(miniWide, shape: (r.width * tw) / max(r.height * th, 1), in: bounds.size)
            s = CGSize(width: picSize.width + 2 * h, height: picSize.height + 2 * h)
        }
        if let norm = miniFreePosition(isPip: m.isPip) {
            let origin = MiniPlayer.resolvedFreeOrigin(
                normalized: norm, size: s, in: bounds,
                topInset: notchOverlap, leftInset: leftDockClearance(), rightInset: rightDockClearance())
            m.autoresizingMask = []
            return CGRect(origin: origin, size: s)
        }
        let c = UserDefaults.standard.object(forKey: "miniCorner") as? Int ?? 3
        let right = c & 1 == 1
        let up = c & 2 == 2
        let full = immersed
        let box: CGFloat = full && right && fpsBox != nil ? 40 : 0
        let hasPlayBar = !full && !zenMode && playBar != nil
        let playClear: CGFloat =
            hasPlayBar ? (playBar!.want == 1 ? shelfTop + 12 : Shelf.edge + Shelf.rest + 12) : 16
        let hasBottomLeftToolbar = !full && !zenMode && HotSettings.shared.toolbarPlace == "Left"
        let lowPic: CGFloat = (right ? playClear : (hasBottomLeftToolbar ? CanvasView.aboveBar : 16)) + box
        let rightClear = rightDockClearance()
        let leftClear = leftDockClearance()
        let notch = notchOverlap
        let baseTop: CGFloat =
            (right && fpsBox != nil && !full ? 52 : window?.styleMask.contains(.fullScreen) == true ? 16 : 40)
            + notch
        let hasTopRightMap =
            !full && !zenMode && right && Settings.shared.bool(.showMap) && map != nil && !tiles.isEmpty
        var topPic: CGFloat = max(
            baseTop,
            hasTopRightMap ? Shelf.edge + (mapWant == 1 ? 136 : Shelf.rest) + 12 + notch : 0)
        m.autoresizingMask = [right ? .minXMargin : .maxXMargin, up ? .minYMargin : .maxYMargin]
        let rawX = right ? bounds.width - s.width - 16 - rightClear + h : 16 + leftClear - h
        let clampedX = bounds.width > 0 ? min(max(rawX, 0), max(0, bounds.width - s.width)) : rawX
        if up, !full, !zenMode, HotSettings.shared.toolbarPlace != "Left",
            let tools = toolbar, !tools.isHidden, tools.alphaValue > 0.01,
            clampedX < tools.frame.maxX + 8, clampedX + s.width > tools.frame.minX - 8
        {
            topPic = max(topPic, (bounds.height - tools.frame.minY) + 8)
        }
        let rawY =
            up
            ? (m.tile === pip ? bounds.height - s.height - topPic : bounds.height - s.height - topPic + h)
            : lowPic - h
        let x = clampedX
        let y = bounds.height > 0 ? min(max(rawY, 0), max(0, bounds.height - s.height)) : rawY
        return CGRect(origin: CGPoint(x: x, y: y), size: s)
    }
    /// The rate and the sharpness its tile needs.
    func miniLOD(_ t: Tile) -> LOD {
        LOD(
            res: LOD.pick(
                zoom: (mini?.pipPictureRect.width ?? 400) / max(miniPart(t).width * t.size.width, 1), visible: 1
            ).res,
            fps: min(effectiveMaxHz, 60))
        // No video has more than 60 pictures a second; a page that draws 120 beside it cost the window
        // server a second full stream (800 Mpx/s).
    }
    func endMini() {
        guard let m = mini else { return }
        let wasPip = m.tile === pip
        let up = (UserDefaults.standard.object(forKey: "miniCorner") as? Int ?? 3) & 2 == 2
        m.cancelDrag()
        m.tile.miniCrop = nil
        leavePip()
        mini = nil
        if wasPip { m.tile.stop() }
        log("mini: gone")
        sink(m, Tokens.panelClose, to: up ? 4 : -4) { m.picture.contents = nil }
    }
    func miniMenu(_ m: MiniPlayer) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title: String, _ icon: String, _ a: Selector, _ tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: a, keyEquivalent: "")
            i.image = Copy.icon(icon)
            i.target = self
            i.tag = tag
            return i
        }
        let sizes = NSMenu(title: Copy.Mini.size)
        let names = [Copy.Mini.small, Copy.Mini.medium, Copy.Mini.large]
        for (n, w) in zip(names, [280, 400, 560]) {
            let i = item(n, "", #selector(miniSizeItem(_:)), w)
            i.state = abs(miniWide - CGFloat(w)) < 1 ? .on : .off
            sizes.addItem(i)
        }
        let size = NSMenuItem(title: Copy.Mini.size, action: nil, keyEquivalent: "")
        size.submenu = sizes
        size.image = Copy.icon("videoSize")
        let on = m.player.toolTip == Copy.Mini.pause
        for i in [
            item(on ? Copy.Mini.pause : Copy.Mini.play, on ? "videoPause" : "videoPlay", #selector(playPauseVideo)),
            item(Copy.Mini.go, "goVideo", #selector(goVideo)), size, .separator(),
            item(Copy.Strip.copyLink(1), "copyLink", #selector(copyLinkItem(_:)), Int(m.tile.id)),
            item(Copy.Strip.share, "share", #selector(shareItem(_:)), Int(m.tile.id)), .separator(),
            item(Copy.Mini.close, "closeWindow", #selector(closeVideo)),
        ] { menu.addItem(i) }
        return menu
    }
    @objc func miniSizeItem(_ i: NSMenuItem) {
        if mini?.isPip == true {
            pipWide = CGFloat(i.tag)
        } else {
            miniWide = CGFloat(i.tag)
        }
        saveMini()
        settled = false
    }
    /// In the corner: its own button. In its window: as the playing bar's button does.
    @objc func playPauseVideo() { if let mini { mini.playPause() } else if let t = videoTrack { playPause(t) } }
    /// Paused, its window is still the one to play again, as long as the playing bar keeps it.
    var videoTrack: Track? {
        (videoTile?.id ?? videoHeld).flatMap { id in playing.first { $0.tile == id && reaches($0) } }
    }
    @objc func closeVideo() { mini?.close() }
    /// The window that plays a video, in the corner or not: View > Go to Playing Video and its key.
    var videoTile: Tile? {
        mini.flatMap { $0.tile === pip ? nil : $0.tile }
            ?? tiles.values.filter { $0.videoAt > 0 }.max { ($0.videoAt, $0.soundAt) < ($1.videoAt, $1.soundAt) }
    }  // two that play: the one that began last
    @objc func goVideo() {
        if let m = mini, m.tile !== pip {
            m.go()
        } else if let t = videoTile {
            leaveTile()
            jump(to: t)
        }
    }
}
