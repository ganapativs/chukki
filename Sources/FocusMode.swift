// Focus: one window fills your screen, edge to edge, and nothing else is on it. Only the focus mark on its title,
// Control-Option-Return and the menus start it; a click on the title does not. The window gets your screen's size,
// and its own size back when focus ends. At the top edge its title comes out, with the way out of focus; at the
// bottom edge the toolbar and the map.
import AppKit

/// What your hand did in an event, for a pointer this app has to put back itself. The first event after a jump
/// carries the jump's own distance, thousands of points when the two displays are between: that is not your hand,
/// and neither is any step over 200 points.
func handStep(_ dx: CGFloat, _ dy: CGFloat, jumped: Bool) -> CGPoint {
    jumped || hypot(dx, dy) > 200 ? .zero : CGPoint(x: dx, y: dy)
}

/// Dual-tone top-center Focus Mode grabber (iOS Home Indicator optics).
/// Sits inside the empty 8 pt seam above browser tab favicons with zero idle timers or blur sampling.
final class FocusGrabberView: NSView {
    static let hitSize = NSSize(width: 96, height: 8)
    static let canvasHitHeight: CGFloat = 10
    static let pillSize = NSSize(width: 48, height: 3.5)

    private let pillLayer = CALayer()
    private let fillClipLayer = CALayer()
    private let fillLayer = CALayer()
    var onActivate: (() -> Void)?
    var interactive = false
    private var restingOpacity: Float = 0.38
    private var isDwelling = false
    private var isApproached = false
    private var accessibilityTitle = "Show Focus Controls"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.zPosition = 6

        pillLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        pillLayer.cornerRadius = Self.pillSize.height / 2
        pillLayer.cornerCurve = .continuous
        pillLayer.opacity = restingOpacity
        pillLayer.actions = [
            "position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(),
            "borderColor": NSNull(), "shadowOpacity": NSNull(), "transform": NSNull(),
            "opacity": NSNull(),
        ]

        fillClipLayer.cornerRadius = Self.pillSize.height / 2
        fillClipLayer.cornerCurve = .continuous
        fillClipLayer.masksToBounds = true
        fillClipLayer.actions = ["bounds": NSNull(), "position": NSNull()]

        fillLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        fillLayer.opacity = 0
        fillLayer.actions = ["transform": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull()]

        fillClipLayer.addSublayer(fillLayer)
        pillLayer.addSublayer(fillClipLayer)
        layer?.addSublayer(pillLayer)
        layoutPill()
        restyle(light: Settings.shared.theme.light)
        toolTip = accessibilityTitle
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func layoutPill() {
        let pillX = ((bounds.width - Self.pillSize.width) / 2).rounded()
        let pillY = bounds.height - 6.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.bounds = CGRect(origin: .zero, size: Self.pillSize)
        pillLayer.position = CGPoint(
            x: pillX + Self.pillSize.width / 2, y: pillY + Self.pillSize.height / 2)
        fillClipLayer.frame = pillLayer.bounds
        fillLayer.bounds = fillClipLayer.bounds
        fillLayer.position = CGPoint(
            x: fillClipLayer.bounds.midX, y: fillClipLayer.bounds.midY)
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        layoutPill()
    }

    func configure(label: String) {
        guard accessibilityTitle != label else { return }
        accessibilityTitle = label
        toolTip = label
    }

    /// Applies dual-tone Home Indicator optics to any pill or seam handle layer (zero blur, high contrast aware).
    static func applyDualToneStyle(to l: CALayer, light: Bool, solid: Bool = solidMaterials) {
        if light {
            l.backgroundColor = hex(0x1C1C1F, solid ? 0.84 : 0.54).cgColor
            l.borderWidth = (highContrast || solid) ? 1.0 : 0.5
            l.borderColor =
                highContrast
                ? NSColor.black.withAlphaComponent(0.65).cgColor
                : NSColor.white.withAlphaComponent(solid ? 0.86 : 0.76).cgColor
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = solid ? 0 : 0.12
            l.shadowRadius = 1.5
            l.shadowOffset = CGSize(width: 0, height: -0.5)
        } else {
            l.backgroundColor = NSColor.white.withAlphaComponent(solid ? 0.90 : 0.68).cgColor
            l.borderWidth = (highContrast || solid) ? 1.0 : 0.5
            l.borderColor = NSColor.black.withAlphaComponent(highContrast || solid ? 0.85 : 0.48).cgColor
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = solid ? 0 : 0.25
            l.shadowRadius = 2.0
            l.shadowOffset = CGSize(width: 0, height: -1.0)
        }
    }

    func restyle(light: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Self.applyDualToneStyle(to: pillLayer, light: light)
        fillLayer.backgroundColor =
            light ? hex(0x1D1D1F, 0.92).cgColor : NSColor.white.withAlphaComponent(0.96).cgColor
        CATransaction.commit()
    }

    private func animatePill(toOpacity targetOpacity: Float, transform: CATransform3D, duration: Double) {
        let dur = calm ? Tokens.time(duration) : duration
        let fromOpacity = pillLayer.presentation()?.opacity ?? pillLayer.opacity
        let fromTransform = pillLayer.presentation()?.transform ?? pillLayer.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.opacity = targetOpacity
        pillLayer.transform = transform
        if !calm {
            let op = CABasicAnimation(keyPath: "opacity")
            op.fromValue = fromOpacity
            op.toValue = targetOpacity
            op.duration = dur
            op.timingFunction = Tokens.uiEaseOut
            pillLayer.add(op, forKey: "pillOpacity")

            let tr = CABasicAnimation(keyPath: "transform")
            tr.fromValue = NSValue(caTransform3D: fromTransform)
            tr.toValue = NSValue(caTransform3D: transform)
            tr.duration = dur
            tr.timingFunction = Tokens.uiEaseOut
            pillLayer.add(tr, forKey: "pillTransform")
        } else {
            pillLayer.removeAnimation(forKey: "pillOpacity")
            pillLayer.removeAnimation(forKey: "pillTransform")
        }
        CATransaction.commit()
    }

    func setRest(breadcrumb: Bool) {
        restingOpacity = breadcrumb ? 0.92 : 0.38
        isApproached = false
        guard !isDwelling else { return }
        cancelFill()
        animatePill(toOpacity: restingOpacity, transform: CATransform3DIdentity, duration: 0.18)
    }

    func setApproach(nudgeX: CGFloat) {
        guard !isDwelling else { return }
        isApproached = true
        let tr = calm ? CATransform3DIdentity : CATransform3DMakeTranslation(nudgeX, 0, 0)
        animatePill(toOpacity: 0.92, transform: tr, duration: 0.12)
    }

    func clearApproach() {
        guard isApproached, !isDwelling else { return }
        isApproached = false
        animatePill(toOpacity: restingOpacity, transform: CATransform3DIdentity, duration: 0.14)
    }

    func startDwell(duration: Double) {
        isDwelling = true
        let tr = calm ? CATransform3DIdentity : CATransform3DMakeScale(1.33, 1.25, 1)
        animatePill(toOpacity: 1.0, transform: tr, duration: 0.13)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.removeAnimation(forKey: "dwellFill")
        if calm {
            fillLayer.opacity = 0.85
            fillLayer.transform = CATransform3DIdentity
        } else {
            fillLayer.opacity = 1.0
            fillLayer.transform = CATransform3DIdentity
            let grow = CABasicAnimation(keyPath: "transform.scale.x")
            grow.fromValue = 0.001
            grow.toValue = 1.0
            grow.duration = max(duration, 0.05)
            grow.timingFunction = CAMediaTimingFunction(name: .linear)
            fillLayer.add(grow, forKey: "dwellFill")
        }
        CATransaction.commit()
    }

    private func cancelFill() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.removeAnimation(forKey: "dwellFill")
        fillLayer.opacity = 0
        fillLayer.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    func cancelDwell() {
        guard isDwelling else { return }
        isDwelling = false
        cancelFill()
        animatePill(toOpacity: isApproached ? 0.92 : restingOpacity, transform: CATransform3DIdentity, duration: 0.12)
    }

    override func mouseDown(with e: NSEvent) {
        if !calm {
            animatePill(toOpacity: 1.0, transform: CATransform3DMakeScale(0.94, 0.94, 1), duration: 0.06)
        }
        onActivate?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { accessibilityTitle }
    override func accessibilityPerformPress() -> Bool {
        onActivate?()
        return true
    }
}

extension CanvasView {
    private static var snapInFlight = Set<UInt64>()

    /// In Focus Mode the bottom edge belongs exclusively to the macOS Dock and Chrome pages; only resting
    /// stationary at the top edge for 0.25 s (or 0.22 s directly on the top-center grabber) reveals the Focus Bar.
    static let topEdgeDwell: CFTimeInterval = 0.25
    static let focusGrabberDwell: CFTimeInterval = 0.22

    enum TopEdgeDwellAction: Equatable { case none, cancel, arm(anchorX: CGFloat), keep }
    enum TopGrabberMode: Equatable { case hidden, focusBar, commandPill }

    /// Pure top offset for the Focus Mode grabber: clears the hardware notch (or revealed full-screen menu bar),
    /// while sitting flush at `0` on notchless displays with the menu bar hidden.
    static func focusGrabberTopOffset(
        fullScreen: Bool, notchOverlap: CGFloat, menuReveal: CGFloat = 0
    ) -> CGFloat {
        max(notchOverlap, fullScreen ? menuReveal : 0)
    }

    /// Centered `96 × 8 pt` hit zone (or `96 × 10 pt` above tile labels in normal zoomed-in mode)
    /// hugging the top edge inside the empty margin above browser chrome.
    static func focusGrabberFrame(bounds: CGRect, topOffset: CGFloat, canvasMode: Bool = false) -> CGRect {
        let width = FocusGrabberView.hitSize.width
        let height = canvasMode ? FocusGrabberView.canvasHitHeight : FocusGrabberView.hitSize.height
        return CGRect(
            x: ((bounds.width - width) / 2).rounded(),
            y: bounds.height - topOffset - height,
            width: width, height: height)
    }

    static func topGrabberMode(
        immersed: Bool, headUp: Bool, pageFull: Bool, splitOpen: Bool, modalOpen: Bool, hideForShot: Bool,
        isTopBar: Bool, topBarHiddenByTile: Bool, enteringFull: Bool,
        indicatorEnabled: Bool = true, overlayBlocks: Bool = false, menuRevealActive: Bool = false
    ) -> TopGrabberMode {
        guard indicatorEnabled, !pageFull, !modalOpen, !hideForShot, !overlayBlocks, !menuRevealActive else {
            return .hidden
        }
        if splitOpen { return isTopBar && topBarHiddenByTile ? .commandPill : .hidden }
        if immersed { return headUp ? .hidden : .focusBar }
        if isTopBar && !enteringFull && topBarHiddenByTile { return .commandPill }
        return .hidden
    }

    static func shouldShowFocusGrabber(
        immersed: Bool, headUp: Bool, pageFull: Bool, splitOpen: Bool, modalOpen: Bool, hideForShot: Bool
    ) -> Bool {
        topGrabberMode(
            immersed: immersed, headUp: headUp, pageFull: pageFull, splitOpen: splitOpen, modalOpen: modalOpen,
            hideForShot: hideForShot, isTopBar: false, topBarHiddenByTile: false, enteringFull: false) == .focusBar
    }

    /// Pure top-edge Focus Bar dwell decision: requires stationary rest within `stillTolerance` pt at the top
    /// 2 pt edge so sweeping horizontally across Chrome's top tab bar never pops the Focus Bar or macOS Menu Bar.
    static func topEdgeDwellStep(
        at: CGPoint, bounds: CGRect, immersed: Bool, headUp: Bool, dwellAt: Double, anchorX: CGFloat,
        stillTolerance: CGFloat = 12
    ) -> TopEdgeDwellAction {
        guard immersed, at.y >= bounds.maxY - 2, at.x >= bounds.minX - 60, at.x <= bounds.maxX + 60 else {
            return dwellAt != 0 ? .cancel : .none
        }
        if dwellAt < 0 || headUp { return .none }
        if dwellAt == 0 || abs(at.x - anchorX) > stillTolerance {
            return .arm(anchorX: at.x)
        }
        return .keep
    }

    /// Extended dwell step that recognizes both the centered grabber (`0.22 s`) and the full top `2 pt` edge
    /// (`0.25 s`, Focus Mode only). In normal zoomed-in mode (`commandGrabber: true`), only the centered grabber arms dwell.
    static func focusTopDwellStep(
        at: CGPoint, bounds: CGRect, grabberZone: CGRect?, immersed: Bool, headUp: Bool, dwellAt: Double,
        anchorX: CGFloat, stillTolerance: CGFloat = 12, commandGrabber: Bool = false,
        menuRevealActive: Bool = false
    ) -> (action: TopEdgeDwellAction, onGrabber: Bool) {
        if menuRevealActive {
            return (dwellAt != 0 ? .cancel : .none, false)
        }
        let onGrabber = (immersed || commandGrabber) && (grabberZone?.contains(at) == true)
        let onTopEdge = immersed && at.y >= bounds.maxY - 2 && at.x >= bounds.minX - 60 && at.x <= bounds.maxX + 60
        guard onGrabber || onTopEdge else {
            return (dwellAt != 0 ? .cancel : .none, false)
        }
        if dwellAt < 0 || (immersed && headUp) { return (.none, onGrabber) }
        if dwellAt == 0 || abs(at.x - anchorX) > stillTolerance {
            return (.arm(anchorX: at.x), onGrabber)
        }
        return (.keep, onGrabber)
    }

    /// The window in focus; the rest of the canvas is not seen.
    func fills(_ t: Tile) -> Bool { full?.id == t.id }
    /// It has your screen's size by now, and the view lies on it: the pointer's way to its edges (edgeOut).
    /// Allows `notchOverlap` on notched MacBooks when full-screen `CanvasView.bounds.height` spans the display
    /// while `t.size.height` sits below the notch (and 0 in windowed mode).
    func edgeToEdge(_ t: Tile) -> Bool {
        // PageFull fills the hidden display directly without Chrome resize borders, so skip 4/3 edge remapping.
        if page?.id == t.id { return false }
        let notch = notchOverlap
        return fills(t) && (t.size.width + 2) * reach >= bounds.width
            && (t.size.height + 2) * reach >= bounds.height - notch
            && immersed
    }
    /// The window the view is locked to, judged by where the view is going: no scroll moves the canvas until
    /// you leave it.
    var locked: Tile? {
        focus.flatMap { t in (fills(t) || (inside ?? away) === t) && (fly?.to ?? cam).near(tileView(t)) ? t : nil }
    }
    var immersed: Bool { full != nil && (locked.map(fills) ?? false) }
    /// True once the focused tile has reached `focusSize` and settled in Focus Mode, even on large displays where
    /// `reach` caps at 2.5 and `edgeToEdge` remains false.
    func focusFilled(_ t: Tile) -> Bool {
        let target = focusSize
        let sizeSettled =
            t.want == nil
            || (abs(t.size.width - target.width) <= 2 && abs(t.size.height - target.height) <= 2)
        return fills(t) && immersed && t.sizing == nil && sizeSettled
            && t.size.width + 2 >= target.width && t.size.height + 2 >= target.height
    }

    /// The focus mark, Control-Option-Return, the menus. Again: near full, as a click on the title.
    func focusWindow(_ t: Tile) {
        if fills(t) {
            endFull(skipNearShade: true)
            return jump(to: t)
        }
        if inSplit(t) { return endSplitPair() }
        if let p = split(of: t) { return openSplit(p, on: t) }
        // hidden: near full, still under its frost. A new size needs a page that draws, and no key shows it by accident
        if t.paused == .concealed { return jump(to: t) }
        guard t.staged, t.window != nil, !places.isEmpty else { return showToast(Copy.Toast.stillOpening) }
        // Stay on the live split view when switching directly to another tile so Overview never flashes for 1 frame.
        if splitPair != nil { endSplitPair(stay: true) }
        enterFull(t)
        jump(to: t)
    }
    /// Settings > Canvas > "A click opens the window in focus" (off by default). The page has had the click by
    /// now. false: nothing to do, the caller goes on as usual.
    @discardableResult func clickFocus(_ t: Tile) -> Bool {
        guard HotSettings.shared.clickFocus, t.staged, t.window != nil, !places.isEmpty, !fills(t), page == nil,
            modal == nil, fan == nil, tiles[t.id] === t, inLockedView(t), !inSplit(t)
        else { return false }
        log("focus: by a click on window \(t.id)")
        leaveTile()
        focusWindow(t)
        return true
    }
    private func recordTileSnap(_ snap: TileSnap, for id: CGWindowID, forFocus: Bool) {
        guard let t = tiles[id], t.paused != .concealed else { return }
        if forFocus { t.focusSnap = snap } else { t.canvasSnap = snap }
        snapOrder.removeAll { $0 == id }
        snapOrder.append(id)
        while snapOrder.count > 4 {
            let old = snapOrder.removeFirst()
            tiles[old]?.canvasSnap = nil
            tiles[old]?.focusSnap = nil
        }
        trimTileSnapBudget(keep: t)
    }
    func captureTileSnap(_ t: Tile) -> TileSnap? {
        guard t.sizing == nil, t.morphHold == nil else { return nil }
        let (src, rect) = latestSurface(for: t)
        guard let (img, w, h) = copyPicture(src, contentsRect: rect) else { return nil }
        let snap = TileSnap(
            image: img, px: (w, h), size: t.size, title: t.tabTitle ?? "", appName: t.appName,
            at: CACurrentMediaTime())
        snapOrder.removeAll { $0 == t.id }
        snapOrder.append(t.id)
        while snapOrder.count > 4 {
            let old = snapOrder.removeFirst()
            tiles[old]?.canvasSnap = nil
            tiles[old]?.focusSnap = nil
        }
        trimTileSnapBudget(keep: t)
        return snap
    }
    /// Refreshes `canvasSnap` or `focusSnap` asynchronously on `Backgrounds.queue` so `enterFull`/`endFull` never
    /// lock a 30 MB Retina IOSurface or copy pixels on the main thread.
    func scheduleTileSnap(_ t: Tile, forFocus: Bool, minAge: Double = 1.5) {
        guard !SystemPressure.isActive(), t.sizing == nil, t.morphHold == nil else { return }
        let now = CACurrentMediaTime()
        if let cur = forFocus ? t.focusSnap : t.canvasSnap,
            snapMatches(cur, target: t.size, tile: t)
        {
            Tile.lock.lock()
            let lastPic = t.lastPicture
            Tile.lock.unlock()
            // Skip copying a 30 MB Retina surface when the tile has received no new frame since the cached snap.
            if now - cur.at < minAge || (lastPic > 0 && lastPic <= cur.at) {
                return
            }
        }
        let (latest, rect) = latestSurface(for: t)
        guard let src = latest else { return }
        let snapSize = t.size
        let snapTitle = t.tabTitle ?? ""
        let snapApp = t.appName
        let id = t.id
        let key = (UInt64(id) << 1) | (forFocus ? 1 : 0)
        guard Self.snapInFlight.insert(key).inserted else { return }
        let surf = src as? IOSurface
        surf?.incrementUseCount()
        let copyWork = { [weak self] in
            let copy = copyPicture(src, contentsRect: rect)
            surf?.decrementUseCount()
            DispatchQueue.main.async {
                Self.snapInFlight.remove(key)
                guard let self, let (img, w, h) = copy, let tile = self.tiles[id], tile === t else { return }
                let snap = TileSnap(
                    image: img, px: (w, h), size: snapSize, title: snapTitle, appName: snapApp,
                    at: CACurrentMediaTime())
                self.recordTileSnap(snap, for: id, forFocus: forFocus)
            }
        }
        // after the flight, also the one that this call begins (fly is not set yet at enterFull and endFull)
        Backgrounds.queue.asyncAfter(deadline: .now() + 0.35, execute: copyWork)
    }
    func dropTileSnaps(_ id: CGWindowID) {
        Self.snapInFlight.remove(UInt64(id) << 1)
        Self.snapInFlight.remove((UInt64(id) << 1) | 1)
        cancelCoalescedResize(id)
        snapOrder.removeAll { $0 == id }
        tiles[id]?.canvasSnap = nil
        tiles[id]?.focusSnap = nil
        tiles[id]?.morphHold = nil
    }
    func clearAllTileSnaps() {
        for id in snapOrder {
            tiles[id]?.canvasSnap = nil
            tiles[id]?.focusSnap = nil
        }
        snapOrder.removeAll()
    }
    func snapMatches(_ snap: TileSnap, target: CGSize, tile t: Tile) -> Bool {
        // Match the active display's capture scale so 1x 4K snapshots match cleanly while Retina and 4K Focus stay sharp.
        guard abs(snap.size.width - target.width) < 6, abs(snap.size.height - target.height) < 6,
            CACurrentMediaTime() - snap.at < 180,
            // as many pixels as the real picture will have, or it is a blur until that one comes
            CGFloat(snap.px.w) >= target.width * tileCaptureScale * 0.95
        else { return false }
        if let app = t.appName, snap.appName == app { return true }
        return !snap.title.isEmpty && snap.title == (t.tabTitle ?? "")
    }
    func startOptimisticMorph(_ t: Tile, target: CGSize, snap: TileSnap) {
        let old = t.size
        let isLarge =
            max(target.width / max(old.width, 1), old.width / max(target.width, 1)) > 1.25
            || max(target.height / max(old.height, 1), old.height / max(target.height, 1)) > 1.25
        guard isLarge else { return }
        t.morphGen += 1
        let gen = t.morphGen
        let expanding = target.width >= old.width
        t.morphHold = MorphHold(
            gen: gen, target: target, snap: snap.image, expanding: expanding, firstSig: nil, at: CACurrentMediaTime(),
            last: t.morphHold?.last ?? latestSurface(for: t).0)
        let a = t.layer.presentation()?.frame ?? t.layer.frame
        let c = t.layer.position
        let n = CGSize(width: target.width * t.zoom, height: target.height * t.zoom)
        let b = CGRect(
            x: (c.x - n.width / 2).rounded(), y: (c.y - n.height / 2).rounded(), width: n.width, height: n.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        t.layer.removeAnimation(forKey: "morphSize")
        t.layer.removeAnimation(forKey: "morphIn")
        t.layer.removeAnimation(forKey: "bounds.size")
        t.layer.removeAnimation(forKey: "position")
        t.shadow.removeAnimation(forKey: "morphSize")
        if directTile === t { endDirect(keep: false) }
        t.setDisplayedContents(snap.image, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
        frameTile(t, b, moving: true)
        CATransaction.commit()
        if !calm, a.width > 1, a.height > 1 {
            let sx = max(a.width / max(b.width, 1), 0.05)
            let sy = max(a.height / max(b.height, 1), 0.05)
            let fromScale = CATransform3DMakeScale(sx, sy, 1)
            let sizeAnim = CABasicAnimation(keyPath: "transform")
            sizeAnim.fromValue = NSValue(caTransform3D: fromScale)
            sizeAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            sizeAnim.duration = Tokens.time(0.22)
            sizeAnim.timingFunction = easeOut
            t.layer.add(sizeAnim, forKey: "morphSize")
            let sAnim = CABasicAnimation(keyPath: "transform")
            sAnim.fromValue = NSValue(caTransform3D: fromScale)
            sAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            sAnim.duration = Tokens.time(0.22)
            sAnim.timingFunction = easeOut
            t.shadow.add(sAnim, forKey: "morphSize")
            let fadeIn = CABasicAnimation(keyPath: "opacity")
            fadeIn.fromValue = 0.6
            fadeIn.toValue = 1
            fadeIn.duration = Tokens.time(0.12)
            fadeIn.timingFunction = easeOut
            t.layer.add(fadeIn, forKey: "morphIn")
        }
        // Liveness ceiling: wait past flight + deferred AX + reflow before releasing the optimistic hold,
        // and never discard a pending `t.sizing` frame without committing it via `sized(t, late: true)`.
        func checkHold() {
            guard self.tiles[t.id] === t, t.morphHold?.gen == gen else { return }
            if self.fly != nil || self.steering != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, self.tiles[t.id] === t, t.morphHold?.gen == gen else { return }
                    self.releaseMorphHold(t, gen: gen)
                }
                return
            }
            self.releaseMorphHold(t, gen: gen)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            guard self != nil else { return }
            checkHold()
        }
    }
    /// Ends a hold before its answer: the way back out began, or another shape is wanted.
    func dropHold(_ t: Tile) {
        guard let hold = t.morphHold else { return }
        t.morphHold = nil
        t.morphGen += 1
        t.layer.removeAnimation(forKey: "morphSize")
        t.layer.removeAnimation(forKey: "morphIn")
        t.shadow.removeAnimation(forKey: "morphSize")
        if t.sizing == nil {
            backToReal(t, hold)
        }
    }
    /// The tile takes its new frame now with the part of its old picture that fits it, and keeps that until the window
    /// has answered.
    func holdPart(_ t: Tile, _ target: CGSize) {
        guard t.want != nil, let p = t.morphHold?.snap ?? latestSurface(for: t).0 else {
            return
        }
        let all = pictureWhole(p, t) ?? (CGRect(x: 0, y: 0, width: 1, height: 1), t.size)
        startOptimisticMorph(
            t, target: target, snap: TileSnap(image: p, px: (0, 0), size: target, title: "", appName: nil, at: 0))
        guard t.morphHold?.target == target else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        t.layer.contentsRect = part(all.rect, fillPart(all.size, into: target))
        CATransaction.commit()
    }
    private func releaseMorphHold(_ t: Tile, gen: Int) {
        guard tiles[t.id] === t, let hold = t.morphHold, hold.gen == gen else { return }
        // the page still lays itself out: its size is not known, and a guess would show its old shape stretched
        if t.want != nil, t.sizing == nil, CACurrentMediaTime() - hold.at < 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.releaseMorphHold(t, gen: gen)
            }
            return
        }
        t.morphHold = nil
        if let w = t.sizing {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sized(t, late: true)
            if let p = w.last { show(t, p) }
            fitPicture(t)
            CATransaction.commit()
        } else {
            backToReal(t, hold)
        }
    }
    /// No picture of the new size came: the tile has its real size and its newest real picture again, in one commit.
    private func backToReal(_ t: Tile, _ hold: MorphHold) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setSize(t, centre: t.layer.position)
        if let p = hold.last { show(t, p) }
        fitPicture(t)
        CATransaction.commit()
    }
    /// Internal only for `focusWindow(_:)` and `jump(to:)`; callers must use `focusWindow(_:)` or `jump(to:)` so
    /// Focus Mode never enters a split-brain state without updating camera and focus.
    func enterFull(_ t: Tile) {
        endRename(commit: true)
        if isCutoutCropActive { cancelCutoutCrop() }
        if splitPair != nil { endSplitPair(stay: true) }
        endFull(skipNearShade: true)
        hideNearShade()
        // still on its way out of a page's full screen: resizeWindow refuses it, and its want would stay
        // for good
        guard page?.id != t.id else { return }
        // A stacked window entering full screen must come to top, leave any open fan, and restore its own zoom
        // first so siblings never overlap the full-screen window and 4-finger tap exits cleanly.
        let fanBefore = fan
        if isUnder(t) { bringTop(t) }
        if fan != nil { gather(follow: false) }
        if let fb = fanBefore, lookout == nil || lookout?.near(fb.home) == true {
            lookout = fb.from
        }
        if let f = fitted.removeValue(forKey: t.id) { setSize(t, zoom: f.own, centre: t.layer.position) }
        raise(t)
        scheduleTileSnap(t, forFocus: false)
        let target = focusSize
        if let snap = t.focusSnap, snapMatches(snap, target: target, tile: t) {
            startOptimisticMorph(t, target: target, snap: snap)
        }
        full = (t.id, t.want ?? t.size)
        log("focus: window \(t.id) fills the screen, its own size \(Int(t.size.width))x\(Int(t.size.height))")
        sizeLanded(t, target, immediate: true)
        layoutRing()
    }
    /// The canvas has another size: it went to another screen, or into full screen. The view of a window in it fills that
    /// too. The browser follows at the end of a drag of the canvas's edge.
    func refill(_ t: Tile) {
        if !inLiveResize, fills(t), page?.id != t.id { sizeLanded(t, focusSize, immediate: true) }
        let nextCam = tileView(t)
        if !nextCam.near(cam) {
            cam = nextCam
            apply()
        }
        layoutHeadBar()
        refilled = (t.id, cam)
    }
    /// The window whose view the canvas shows, at rest.
    var viewed: Tile? {
        focus.flatMap {
            !Tile.quitting && fly == nil && steering == nil && (page == nil || page?.id == $0.id)
                && cam.near(tileView($0)) ? $0 : nil
        }
    }
    /// Focus is over, whatever ended it: the window gets its own size back immediately so it morphs with the
    /// exit flight instead of snapping after landing. `skipNearShade` skips a wasted blur when the caller immediately
    /// calls `glide(to:)` or `jump(to:)`.
    func endFull(skipNearShade: Bool = false) {
        guard let f = full else { return }
        full = nil
        dwellAt = 0
        dwellAnchorX = 0
        log("focus: over for window \(f.id)")
        hideHead()
        syncFocusGrabber()
        if page?.id != f.id {
            solid(false)
            if !skipNearShade { updateNearShade() }
        }
        if let t = tiles[f.id] {
            if page?.id == f.id {
                page?.was = f.was
                askPageOut(t)
            } else {
                // Cancel an in-flight entry morph before reversing so rapid double-taps smoothly morph back.
                dropHold(t)
                scheduleTileSnap(t, forFocus: true)
                if let snap = t.canvasSnap, snapMatches(snap, target: f.was, tile: t) {
                    startOptimisticMorph(t, target: f.was, snap: snap)
                }
                sizeLanded(t, f.was, immediate: true)
                if pile(t) != nil { layPiles() }
            }
        }
        layoutRing()
    }
    /// The size to keep for the next start: not the screen's, when the window is in focus or was until a moment ago.
    func sizeKept(_ t: Tile) -> CGSize {
        full.flatMap { $0.id == t.id ? $0.was : nil } ?? page.flatMap { $0.id == t.id ? $0.was : nil }
            ?? (resizing?.tile === t ? shrunk : nil) ?? t.want ?? t.size
    }
    /// Resizes Chrome for focus entry/exit. When `immediate` is true, starts on axQueue right away so Chrome
    /// delivers its new aspect-ratio frame during the flight rather than causing a double-jump after landing.
    func sizeLanded(_ t: Tile, _ s: CGSize, immediate: Bool = false) {
        let cap = (fills(t) || split(of: t) != nil) ? CanvasView.tileSize : CanvasView.workSize
        let clamped = CGSize(
            width: min(max(s.width, 64), cap.width).rounded(),
            height: min(max(s.height, 64), cap.height).rounded())
        guard abs(t.size.width - clamped.width) > 2 || abs(t.size.height - clamped.height) > 2 || t.want != nil else {
            return
        }
        t.want = clamped
        func go() {
            guard t.want == clamped, tiles[t.id] === t else { return }
            let later = places.isEmpty || t.ax == nil  // no hidden display for now (lid closed)
            if later || (!immediate && (fly.map({ !$0.near }) ?? false)) {
                DispatchQueue.main.asyncAfter(deadline: .now() + (later ? 0.5 : 0.03), execute: go)
            } else {
                resizeWindow(t, to: clamped)
            }
        }
        DispatchQueue.main.async(execute: go)
    }

    /// A pinch that ends near 100% with one window under the pointer (or center) filling most of the view: it
    /// goes into that window, as a click on its title does.
    func catchPinch(_ c: Camera, at p: CGPoint? = nil) -> Bool {
        func tileAt(_ pt: CGPoint) -> Tile? {
            let w = c.toWorld(pt)
            let vis = stacked.filter { !isHiddenCard($0) }
            return frontmost(w, vis.map(\.layer.frame)).map { vis[$0] }
        }
        let hit = p.flatMap(tileAt) ?? tileAt(CGPoint(x: bounds.midX, y: bounds.midY))
        guard let t = hit, c.scale * t.zoom >= 0.85, t.staged, t.paused == nil else { return false }
        let fullFrame = c.toView(t.layer.frame)
        let s = fullFrame.intersection(bounds)
        guard !s.isNull, bounds.width > 0, bounds.height > 0, fullFrame.width > 0 else { return false }
        let areaShare = (s.width * s.height) / (bounds.width * bounds.height)
        let heightShare = s.height / bounds.height
        let widthVisible = s.width / fullFrame.width
        guard areaShare >= 0.55 || (heightShare >= 0.80 && widthVisible >= 0.50) else { return false }
        log("pinch: into window \(t.id)")
        jump(to: t)
        return true
    }

    /// Top edge only: after resting stationary for 0.25 s at the top 2 pt edge (or 0.22 s on the top-center
    /// grabber) the unified Focus Bar slides down. In normal zoomed-in mode, hovering the centered grabber reveals
    /// the top Command Pill without touching far-left titles or far-right tile buttons.
    func dwell(_ at: CGPoint) {
        if window?.styleMask.contains(.fullScreen) == true, at.y >= bounds.maxY - 120 || fullScreenMenuReveal > 0 {
            refreshFullScreenMenuReveal(animated: true)
            armFullScreenMenuRevealWatch(for: 0.9)
        }
        if let h = headZone, at.y < h.minY - 28 || (!h.contains(at) && at.y < bounds.maxY - 4) { hideHead() }
        let activeGrabber = focusGrabber.flatMap { $0.interactive && !$0.isHidden && $0.alphaValue > 0.01 ? $0 : nil }
        let commandGrabber = !immersed && activeGrabber != nil
        if let g = activeGrabber, !immersed || !headUp, dwellAt == 0 {
            let dx = at.x - bounds.midX
            if abs(dx) <= 160 && at.y >= g.frame.minY - 36 && at.y <= g.frame.maxY + 12 {
                g.setApproach(nudgeX: max(-5, min(5, dx * 0.04)))
            } else {
                g.clearApproach()
            }
        }
        let grabberZone = activeGrabber?.frame
        let step = Self.focusTopDwellStep(
            at: at, bounds: bounds, grabberZone: grabberZone, immersed: immersed, headUp: headUp,
            dwellAt: dwellAt, anchorX: dwellAnchorX, commandGrabber: commandGrabber,
            menuRevealActive: fullScreenMenuReveal > 0)
        switch step.action {
        case .none, .keep:
            return
        case .cancel:
            dwellAt = 0
            dwellAnchorX = 0
            focusGrabber?.cancelDwell()
            if focusGrabberSettleWork != nil, let g = focusGrabber, !g.isHidden {
                focusGrabberSettleWork?.cancel()
                focusGrabberSettleWork = nil
                g.setRest(breadcrumb: false)
            }
            return
        case .arm(let anchorX):
            dwellAnchorX = anchorX
            let now = CACurrentMediaTime()
            dwellAt = now
            let delay = step.onGrabber ? Self.focusGrabberDwell : Self.topEdgeDwell
            if step.onGrabber {
                focusGrabber?.startDwell(duration: delay)
            } else {
                focusGrabber?.cancelDwell()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let s = self, s.dwellAt == now, s.modal == nil,
                    NSEvent.pressedMouseButtons == 0, s.window?.isOnActiveSpace == true,
                    NSApp.isActive || s.familyFront
                else { return }
                if s.immersed {
                    guard !s.headUp, let t = s.focus else { return }
                    UserDefaults.standard.set(2, forKey: "focusHints")
                    s.showHead(t)
                } else if s.topGrabberMode == .commandPill {
                    s.revealTopCommandBar()
                }
            }
        }
    }
    /// A press in the page: the bars go, and do not come for this visit to the edge.
    func pressedPage() {
        hideHead()
        focusGrabber?.cancelDwell()
        if dwellAt != 0 {
            dwellAt = -1
            dwellAnchorX = 0
        }
    }
    /// A press in the last points at the top with the title out, beside it: it is the page's (a tab of Chrome's
    /// lies there).
    func pressedRim(_ p: CGPoint) { if headRim?.contains(p) == true, headZone?.contains(p) != true { pressedPage() } }
    /// Your hand pushes past the edge of the screen: the pointer you see stays at the edge (drawnPointer) and
    /// slides along it, while the real one runs on over the hidden display. It comes back once in 30 ms, at
    /// once when your hand turns round, and when it stops. A jump on every move cost about 5 ms each and ate
    /// what your hand did along the edge.
    func pullBack(_ t: Tile, past: CGFloat) {
        let turned = past < edgePast - 2
        edgePast = past
        if turned || past > 40 {
            edgeHome(t)
            return
        }
        guard !edgeWaits else { return }
        edgeWaits = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let s = self else { return }
            s.edgeWaits = false
            if s.inside === t {
                if s.edgeDwellStart == 0, s.edgePast > 0 { s.edgeHome(t) }
            } else {
                s.edgePast = 0
            }
        }
    }
    @discardableResult func edgeHome(_ t: Tile) -> CGPoint? {
        edgePast = 0
        guard let r = place(t),
            let d =
                (page?.id == t.id && pageWideCrop != nil
                    ? stageBounds.at(CGPoint(x: r.midX, y: r.midY)) ?? r : stageRect(t)),
            var p = CGEvent(source: nil)?.location, stageBounds.contains(p)
        else { return nil }
        // as pointer() does: a push can stand past the last display
        p = CGPoint(x: min(p.x, d.maxX - 1), y: min(p.y, d.maxY - 1))
        let at = drawn(p, t, r)
        let b = bounds.insetBy(dx: 1, dy: 1)
        let k = cam.scale * t.zoom * (edgeToEdge(t) ? 4 / 3 : 1)  // 4 / 3: edgeOut's step at the edge
        guard !onView(at) else { return nil }
        let home = CGPoint(
            x: p.x + (min(max(at.x, b.minX), b.maxX) - at.x) / k, y: p.y - (min(max(at.y, b.minY), b.maxY) - at.y) / k)
        warp(home)
        hand?.aim(handMap(t, r))
        return home
    }
    /// Updates direct-scanout layer flags for one tile: drops rounded-corner masking and marks opaque only for a
    /// single live full-screen Focus tile with no pause, frost, or active veil so Presenter/CALayer can scan out
    /// directly even on launch-restored tiles whose `t.veil` remains attached at opacity 0.
    func syncFocusTileScanout(_ t: Tile) {
        let veilClear = t.veil.map { $0.opacity < 0.01 && ($0.animationKeys()?.isEmpty ?? true) } ?? true
        let directScanout =
            bg.isHidden && splitPair == nil && (page != nil ? t.id == page?.id : t === focus) && t.paused == nil
            && t.frost == nil && veilClear
        let wantRadius: CGFloat = directScanout ? 0 : Chrome.radius * t.zoom
        if t.layer.cornerRadius != wantRadius { t.layer.cornerRadius = wantRadius }
        if t.layer.masksToBounds != !directScanout { t.layer.masksToBounds = !directScanout }
        if t.layer.isOpaque != directScanout { t.layer.isOpaque = directScanout }
    }

    /// At rest in focus mode there is black behind the window, as in the Mac's full screen: the theme showed in
    /// the window's round corners, light ones on a dark page with Paper. The canvas's layers are not drawn
    /// then.
    func solid(_ on: Bool) {
        // Hold off snapping the canvas background to black while the entry cinema curtain is still fading in.
        if on, pageGlidePending != nil { return }
        guard bg.isHidden != on else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        bg.isHidden = on
        layer?.backgroundColor = on ? .black : nil
        layer?.isOpaque = on || !glassOn
        layGlass()  // macOS blurs nothing behind black
        syncWindowBackdrop()
        for t in tiles.values {
            let kept =
                page != nil ? t.id == page?.id : (splitPair == nil ? t === focus : inSplit(t))
            let other = on && !kept
            if other {
                t.layer.isHidden = true
                t.shadow.isHidden = true
                t.strip.isHidden = true
            } else if on {
                if page != nil {
                    t.strip.isHidden = true
                    t.shadow.isHidden = true
                }
            } else if !t.closing {
                let under = isHiddenCard(t)
                t.layer.isHidden = under && (pile(t)?.firstIndex(of: t) ?? 0) > 3
                t.shadow.isHidden = t.layer.isHidden
                t.strip.isHidden = under
            }
            syncFocusTileScanout(t)
            t.layer.backgroundColor =
                on && kept
                ? .black
                : (t.layer.contents == nil ? Tokens.placeholder(light: HotSettings.shared.themeLight).cgColor : nil)
        }
        // Hide placeholder and moved-out cards behind opaque Focus, Split, and PageFull surfaces.
        for l in loaders {
            l.layer.isHidden = on
            if l.card == .zero {
                l.shadow.isHidden = on
                l.strip.isHidden = on || savedLoaderHidden.contains(ObjectIdentifier(l))
            }
        }
        layoutRing()
        syncSteadyLightForDirectScanout()
        syncFocusGrabber(breadcrumb: on && immersed && page == nil && splitPair == nil)
    }
    /// The pointer is back on the page, not on a bar: the Focus Bar goes after a moment unless it rests at the top edge.
    func linger() {
        let now = CACurrentMediaTime()
        barsAt = now
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let s = self, s.barsAt == now, s.inside != nil, s.immersed || s.headUp, let w = s.window
            else { return }
            let y = mainTop() - w.frame.minY - seenAt.y
            if y < s.bounds.maxY - 8 { s.hideHead() }
            if s.headUp { s.linger() }
        }
    }
    /// The window's title, out of the top edge, for as long as the pointer is on it.
    func showHead(_ t: Tile) {
        guard !headUp, immersed, focus === t else { return }
        refreshFullScreenMenuReveal(animated: false)
        // Rebuild the Focus Bar if a stale exiting bar belonged to a different tile.
        let reuse = focusBarTileID == t.id ? focusBar : nil
        if let old = focusBar, reuse == nil { old.removeFromSuperview() }
        let bar = reuse ?? headView(t)
        focusBarTileID = t.id
        if bar.superview == nil {
            bar.alphaValue = 0
            addSubview(bar)
            focusBar = bar
        }
        layoutHeadBar()
        headUp = true
        headGenState &+= 1
        syncFocusGrabber()
        setGlassActive(bar, true)
        layoutCaptureOverlays()
        log("title: over the page")
        slide(bar, in: true, by: 14)
        linger()
    }
    func hideHead() {
        guard headUp, let b = focusBar else { return }
        headUp = false
        headGenState &+= 1
        let gen = headGenState
        syncFocusGrabber()
        layoutCaptureOverlays()
        log("title: gone")
        let finish: () -> Void = { [weak self] in
            if self?.headGenState == gen, self?.headUp == false, self?.focusBar === b {
                b.layer?.removeAnimation(forKey: "edge")
                b.removeFromSuperview()
                self?.focusBar = nil
                self?.focusBarTileID = 0
                self?.focusBarShotBtn = nil
                self?.focusBarRecBtn = nil
                self?.focusBarPlayBtn = nil
            }
        }
        slide(b, in: false, by: 14, then: finish)
        // Occluded or off-screen windows may not flush NSAnimationContext completions; guarantee cleanup.
        DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.barOut + 0.06, execute: finish)
    }
    /// After a Focus Bar menu closes while `inside == nil`, schedule a 0.6 s auto-hide if the pointer sits outside
    /// `headZone`, since `linger()` only runs while `inside != nil`.
    func focusBarMenuEnded(at screenPoint: CGPoint? = nil, delay: Double = 0.6) {
        guard headUp, inside == nil else { return }
        let at = viewPoint(screenPoint ?? liveCursorLocation() ?? seenAt)
        guard headZone?.contains(at) != true else { return }
        let now = CACurrentMediaTime()
        barsAt = now
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.barsAt == now, self.headUp, self.inside == nil else { return }
            let cur = self.viewPoint(screenPoint ?? liveCursorLocation() ?? seenAt)
            if self.headZone?.contains(cur) != true {
                self.hideHead()
            }
        }
    }
    /// Scales around `(0.5, anchorY)` in normalized bounds and shifts vertically by `dy` without
    /// mutating `layer.anchorPoint` (AppKit keeps view-layer anchors at `(0, 0)`).
    static func anchoredSlideTransform(_ l: CALayer, scale: CGFloat, dy: CGFloat, anchorY: CGFloat) -> CATransform3D {
        let px = l.bounds.width * (0.5 - l.anchorPoint.x)
        let py = l.bounds.height * (anchorY - l.anchorPoint.y)
        return CATransform3DConcat(
            CATransform3DConcat(
                CATransform3DMakeTranslation(-px, -py, 0),
                CATransform3DMakeScale(scale, scale, 1)),
            CATransform3DMakeTranslation(px, py + dy, 0))
    }
    /// Reveals or hides a floating chrome bar with a compositor transform (vertical slide + subtle
    /// origin-anchored scale) and opacity fade. Reversals turn from the live presentation layer.
    func slide(_ v: NSView, in show: Bool, by: CGFloat, then: @escaping () -> Void = {}) {
        v.wantsLayer = true
        let viewKey = ObjectIdentifier(v)
        let gen = (slideGen[viewKey] ?? 0) &+ 1
        slideGen[viewKey] = gen
        let dur = show ? Tokens.barIn : Tokens.barOut
        let useTransform = !calm && abs(by) >= 0.01
        if !useTransform {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            v.layer?.removeAnimation(forKey: "edge")
            v.layer?.transform = CATransform3DIdentity
            CATransaction.commit()
        } else if let l = v.layer {
            let anchorY: CGFloat = by > 0 ? 1 : 0
            let offTransform = Self.anchoredSlideTransform(
                l, scale: 0.97, dy: by * 0.7, anchorY: anchorY)
            let toTransform = show ? CATransform3DIdentity : offTransform
            let shownOpacity = l.presentation()?.opacity ?? Float(v.alphaValue)
            let fromTransform: CATransform3D =
                shownOpacity > 0.01
                ? (l.presentation()?.transform ?? l.transform)
                : (show ? offTransform : CATransform3DIdentity)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if show { l.transform = CATransform3DIdentity }
            let a = show ? Tokens.spring("transform", Tokens.panelOpen) : CABasicAnimation(keyPath: "transform")
            a.fromValue = NSValue(caTransform3D: fromTransform)
            a.toValue = NSValue(caTransform3D: toTransform)
            if !show {
                a.duration = dur
                a.timingFunction = Tokens.uiEaseOut
                a.fillMode = .forwards
                a.isRemovedOnCompletion = false
            }
            l.add(a, forKey: "edge")
            CATransaction.commit()
        }
        var completed = false
        let finish: () -> Void = { [weak self, weak v] in
            guard !completed else { return }
            completed = true
            guard let self, self.slideGen[viewKey] == gen else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if !show || calm || abs(by) < 0.01 {
                v?.layer?.removeAnimation(forKey: "edge")
                v?.layer?.transform = CATransform3DIdentity
            }
            CATransaction.commit()
            if !show { self.slideGen.removeValue(forKey: viewKey) }
            then()
        }
        NSAnimationContext.runAnimationGroup(
            {
                $0.duration = calm ? Tokens.calmFade : dur
                $0.timingFunction = Tokens.uiEaseOut
                v.animator().alphaValue = show ? 1 : 0
            },
            completionHandler: finish)
        // Guarantee completion even when an occluded or offscreen window skips CA callbacks.
        DispatchQueue.main.asyncAfter(deadline: .now() + (calm ? Tokens.calmFade : dur) + 0.08, execute: finish)
    }
    /// The title and the rim around it up to the screen's edge. The page's tabs on both sides of it stay yours.
    var headZone: CGRect? {
        headUp
            ? focusBar.map {
                CGRect(
                    x: $0.frame.minX - 6, y: $0.frame.minY - 6, width: $0.frame.width + 12,
                    height: bounds.maxY - $0.frame.minY + 6)
            } : nil
    }
    /// With the title out, the last 4 points at the top: the pointer is the canvas's there, so one more push
    /// goes on to the Mac's menu bar.
    var headRim: CGRect? { headUp ? CGRect(x: 0, y: bounds.maxY - 4, width: bounds.width, height: 4) : nil }
    /// Pure top offset for centered Focus chrome: clears `notchOverlap` on notched full-screen displays, reserves
    /// menu-bar height on notchless full-screen displays, and clears any revealed full-screen titlebar strip.
    static func focusHeadBarTopOffset(
        fullScreen: Bool, safeAreaTop: CGFloat, notchOverlap: CGFloat,
        menuBarHeight: CGFloat = NSStatusBar.system.thickness,
        menuReveal: CGFloat = 0
    ) -> CGFloat {
        let base: CGFloat =
            notchOverlap > 0 ? notchOverlap : (fullScreen && safeAreaTop == 0 ? menuBarHeight + 6 : 0)
        return max(base, fullScreen ? menuReveal : 0)
    }
    /// Menu-bar and camera-notch clearance reserved at the top edge in Focus Mode for centered top chrome.
    var focusHeadBarTopOffset: CGFloat {
        Self.focusHeadBarTopOffset(
            fullScreen: window?.styleMask.contains(.fullScreen) == true,
            safeAreaTop: window?.screen?.safeAreaInsets.top ?? 0,
            notchOverlap: notchOverlap,
            menuReveal: fullScreenMenuReveal)
    }
    var focusGrabberTopOffset: CGFloat {
        Self.focusGrabberTopOffset(
            fullScreen: window?.styleMask.contains(.fullScreen) == true,
            notchOverlap: notchOverlap,
            menuReveal: fullScreenMenuReveal)
    }
    var topGrabberMode: TopGrabberMode {
        let hideForShot =
            shotSuppressesBars && (shotCornerActive || CACurrentMediaTime() < shotGuardUntil || shotKeysDown())
        let c = fly?.to ?? cam
        let enteringFull = full.flatMap { f in tiles[f.id].map { c.near(tileView($0)) } } == true
        let isTopBar = Settings.shared.string(.toolbarPlace) != "Left"
        let activeTopBar = zenMode ? zenPill : toolbar
        let topBarHiddenByTile: Bool
        if !immersed && !enteringFull && isTopBar, let bar = activeTopBar {
            if splitPair != nil {
                topBarHiddenByTile = splitSeam != nil && !barsNear
            } else {
                let tile = inside.map { c.toView(spillOf === $0 ? $0.layer.frame.union(spill.frame) : $0.layer.frame) }
                topBarHiddenByTile = Self.shouldHideCenterToolbar(
                    isTopBar: true, immersedOrSplit: false, deferred: !zenMode && toolbarDeferred,
                    hideForShot: false, insideTileRect: tile, zoomCovered: topBarHiddenByZoom(camera: c),
                    barFrame: bar.frame, barsNear: barsNear)
            }
        } else {
            topBarHiddenByTile = false
        }
        return Self.topGrabberMode(
            immersed: immersed, headUp: headUp, pageFull: page != nil, splitOpen: splitPair != nil,
            modalOpen: modal != nil, hideForShot: hideForShot, isTopBar: isTopBar,
            topBarHiddenByTile: topBarHiddenByTile, enteringFull: enteringFull,
            indicatorEnabled: Settings.shared.bool(.topGrabber),
            overlayBlocks: wipeCompareOverlay != nil || isCutoutCropActive,
            menuRevealActive: fullScreenMenuReveal > 0)
    }
    func revealTopCommandBar() {
        guard !immersed, page == nil, modal == nil,
            Settings.shared.string(.toolbarPlace) != "Left"
        else { return }
        toolbarDelay?.cancel()
        toolbarDelay = nil
        toolbarDeferred = false
        barsNear = true
        dwellAt = 0
        dwellAnchorX = 0
        focusGrabber?.cancelDwell()
        fadeBars()
    }
    func activateTopGrabber() {
        switch topGrabberMode {
        case .focusBar:
            if let t = focus { showHead(t) }
        case .commandPill:
            revealTopCommandBar()
        case .hidden:
            break
        }
    }
    func layoutFocusGrabber() {
        guard let g = focusGrabber else { return }
        let canvasMode = topGrabberMode == .commandPill && splitPair == nil
        var target = Self.focusGrabberFrame(
            bounds: bounds, topOffset: focusGrabberTopOffset, canvasMode: canvasMode)
        // In Near-Full Focus (!immersed, single tile), vertically center the grabber cleanly inside the top lane
        // above the tile body (never jammed at the top edge and never sitting over browser tabs).
        if canvasMode, !immersed {
            let camNow = fly?.to ?? cam
            if let t = centred
                ?? tiles.values.first(where: {
                    !$0.closing && !isHiddenCard($0) && camNow.near(tileView($0))
                })
            {
                let laneBottom = camNow.toView(t.layer.frame).maxY
                let laneTop = bounds.height - max(notchOverlap, fullScreenMenuReveal)
                if laneTop - laneBottom >= 8 {
                    target.origin.y = ((laneTop + laneBottom - target.height) / 2).rounded()
                }
            }
        }
        if g.frame != target {
            g.frame = target
            relayoutVisibleTileLabels()
        }
    }
    func syncFocusGrabber(breadcrumb: Bool = false) {
        let mode = topGrabberMode
        if mode != .hidden {
            focusGrabberGen &+= 1
            let isNew = focusGrabber == nil
            let g =
                focusGrabber
                ?? {
                    let v = FocusGrabberView(
                        frame: Self.focusGrabberFrame(
                            bounds: bounds, topOffset: focusGrabberTopOffset,
                            canvasMode: mode == .commandPill && splitPair == nil))
                    v.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
                    v.onActivate = { [weak self] in self?.activateTopGrabber() }
                    focusGrabber = v
                    return v
                }()
            g.configure(label: mode == .focusBar ? "Show Focus Controls" : "Show Canvas Toolbar")
            if g.superview == nil {
                g.alphaValue = 0
                addSubview(g)
            }
            let wasHidden = g.isHidden
            let wasInteractive = g.interactive
            layoutFocusGrabber()
            if isNew { g.restyle(light: Settings.shared.theme.light) }
            g.interactive = true
            g.isHidden = false
            if !wasInteractive || wasHidden || isNew {
                layoutCaptureOverlays()
                relayoutVisibleTileLabels()
            }
            if isNew || wasHidden || breadcrumb {
                g.cancelDwell()
                if g.alphaValue < 0.99 {
                    let dur = calm ? Tokens.calmFade : Tokens.barIn
                    NSAnimationContext.runAnimationGroup {
                        $0.duration = dur
                        $0.timingFunction = Tokens.uiEaseOut
                        g.animator().alphaValue = 1
                    }
                }
                if breadcrumb || isNew {
                    focusGrabberSettleWork?.cancel()
                    g.setRest(breadcrumb: true)
                    let work = DispatchWorkItem { [weak self, weak g] in
                        guard let self, let g, self.focusGrabber === g, !g.isHidden, self.dwellAt == 0 else { return }
                        self.focusGrabberSettleWork = nil
                        g.setRest(breadcrumb: false)
                    }
                    focusGrabberSettleWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
                } else {
                    g.setRest(breadcrumb: false)
                }
            }
        } else {
            focusGrabberSettleWork?.cancel()
            focusGrabberSettleWork = nil
            guard let g = focusGrabber else { return }
            let wasInteractive = g.interactive
            g.interactive = false
            g.cancelDwell()
            if wasInteractive {
                layoutCaptureOverlays()
                relayoutVisibleTileLabels()
            }
            focusGrabberGen &+= 1
            let gen = focusGrabberGen
            let keepCached =
                (immersed && headUp)
                || (!immersed && Settings.shared.string(.toolbarPlace) != "Left"
                    && (lastZoomHidToolbar || splitPair != nil) && barsNear)
            let removeAfterFade = !keepCached || page != nil
            let finish: () -> Void = { [weak self, weak g] in
                guard let self, let g, self.focusGrabberGen == gen else { return }
                g.isHidden = true
                if removeAfterFade {
                    g.removeFromSuperview()
                    if self.focusGrabber === g { self.focusGrabber = nil }
                }
            }
            if g.alphaValue > 0.01 {
                let dur = calm ? Tokens.calmFade : Tokens.barOut
                NSAnimationContext.runAnimationGroup(
                    {
                        $0.duration = dur
                        $0.timingFunction = Tokens.uiEaseOut
                        g.animator().alphaValue = 0
                    },
                    completionHandler: finish)
                DispatchQueue.main.asyncAfter(deadline: .now() + dur + 0.05, execute: finish)
            } else {
                finish()
            }
        }
    }
    /// Synchronizes the Focus Bar's compact play/pause control with the active `PlayBar` track and disables it
    /// when the track cannot be reached directly.
    func syncFocusBarPlayState() {
        guard let btn = focusBarPlayBtn else { return }
        guard let pb = playBar else {
            btn.isEnabled = false
            btn.alphaValue = 0.35
            return
        }
        let playingNow = pb.track.on
        let reachable = reaches(pb.track)
        let tip = pb.track.title.isEmpty ? Copy.Tip.nowPlaying : "\(pb.track.title) - \(Copy.Tip.nowPlaying)"
        btn.isEnabled = reachable
        btn.alphaValue = reachable ? 1 : 0.35
        btn.toolTip = tip
        btn.setAccessibilityLabel(tip)
        btn.image = NSImage(
            systemSymbolName: playingNow ? "pause.fill" : "play.fill",
            accessibilityDescription: Copy.Tip.nowPlaying)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        btn.contentTintColor = playingNow ? Tokens.accent : ink
    }
    /// Aligns the Focus Bar at the exact same `centeredTopSafeInset()` as Overview's Command Pill (`16 pt` below
    /// top safe area / notch / menu bar reveal) for zero muscle-memory jump across modes.
    func layoutHeadBar() {
        layoutFocusGrabber()
        guard let bar = focusBar else { return }
        let origin = NSPoint(
            x: ((bounds.width - bar.frame.width) / 2).rounded(),
            y: Self.topToolbarOriginY(
                boundsHeight: bounds.height, barHeight: bar.frame.height,
                centeredTopInset: centeredTopSafeInset()))
        if bar.frame.origin != origin { bar.setFrameOrigin(origin) }
    }

    /// Unified Top Focus Bar: Exit focus (Press[0]), window name + menu (Press[1]), compact Now Playing toggle
    /// when audio is present, consolidated `⋯` overflow, and Close.
    private func headView(_ t: Tile) -> NSView {
        let id = t.id
        let out = textLabel(Copy.Tip.exitFocus, Tokens.nameStrip, ink)
        let name = textLabel(baseName(t), Tokens.nameStrip, ink)
        let ow = out.fittingSize.width.rounded(.up)
        let ew = 30 + ow + 12
        let hasAudio = playBar != nil
        let audioW: CGFloat = hasAudio ? 30 : 0
        let recHere = activeVideoRecorder?.tileID == id
        let recW: CGFloat = recHere ? 66 : 26
        let shotW: CGFloat = 26
        let backW: CGFloat = 26
        let moreW: CGFloat = 26
        let icon = t.appIcon ?? t.app?.icon
        let iconW: CGFloat = icon != nil ? 22 : 0
        let rest = 4 + ew + 8 + 10 + iconW + 4 + 12 + 12 + audioW + shotW + recW + backW + 8 + moreW + 4 + 26 + 6
        let nw = max(min(name.fittingSize.width.rounded(.up), 220, bounds.width - 32 - rest), 0)
        let W = rest + nw
        let (bar, content) = glass(NSSize(width: W, height: 34), radius: 17)
        if !solidMaterials {
            content.layer?.backgroundColor =
                Tokens.solid(light: Settings.shared.theme.light).withAlphaComponent(0.72).cgColor
        }  // any page lies under it, a white one under white ink too: 6 to 1 at least
        func button(_ x: CGFloat, _ w: CGFloat, _ tip: String, _ symbol: String?, _ act: @escaping () -> Void) -> Press
        {
            let b = Press(title: "", act)
            b.frame = NSRect(x: x, y: 3, width: w, height: 28)
            b.isBordered = false
            b.press = true
            b.hoverInk = ink
            b.toolTip = tip
            b.setAccessibilityLabel(tip)
            if let symbol {
                b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
                b.imagePosition = .imageOnly
                b.symbolConfiguration = .init(pointSize: 11, weight: .medium)
            }
            content.addSubview(b)
            return b
        }
        func mark(_ symbol: String, _ x: CGFloat, _ w: CGFloat, _ size: CGFloat) {
            let v = NSImageView(frame: NSRect(x: x, y: 9, width: w, height: 16))
            v.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            v.symbolConfiguration = .init(pointSize: size, weight: .medium)
            v.contentTintColor = ink
            content.addSubview(v)
        }
        func groupDivider(_ x: CGFloat) {
            let d = NSView(frame: NSRect(x: x, y: 10, width: 1, height: 14))
            d.wantsLayer = true
            d.layer?.backgroundColor = ink.withAlphaComponent(0.14).cgColor
            content.addSubview(d)
        }
        let cap = NSView(frame: NSRect(x: 4, y: 3, width: ew, height: 28))
        cap.wantsLayer = true
        cap.layer!.cornerRadius = 14
        cap.layer!.cornerCurve = .continuous
        cap.layer!.backgroundColor = ink.withAlphaComponent(Tokens.keyCapFill).cgColor
        content.addSubview(cap)
        mark("arrow.down.right.and.arrow.up.left", 12, 16, 11)
        out.frame = NSRect(x: 4 + 28, y: 9, width: ow, height: 16)
        content.addSubview(out)
        _ = button(4, ew, Copy.tip(Copy.Tip.exitFocus, "focus"), nil) { [weak self] in
            if let s = self, let t = s.tiles[id] { s.focusWindow(t) }
        }  // Press[0]: tests click it (WebTest.swift)
        groupDivider(4 + ew + 4)
        let nx = 4 + ew + 8
        if let icon {
            let iv = NSImageView(frame: NSRect(x: nx + 10, y: 9, width: 16, height: 16))
            iv.image = icon
            iv.imageScaling = .scaleProportionallyUpOrDown
            content.addSubview(iv)
        }
        name.frame = NSRect(x: nx + 10 + iconW, y: 9, width: nw, height: 16)
        content.addSubview(name)
        mark("chevron.down", nx + 10 + iconW + nw + 4, 12, 8)
        let menu = button(nx, 10 + iconW + nw + 4 + 12 + 10, title(t), nil) { [weak self] in
            guard let s = self, let t = s.tiles[id], let b = s.focusBar else { return }
            log("menu: window \(id), its title in focus")
            s.tileMenu(t).withIcons.popUp(
                positioning: nil, at: CGPoint(x: b.frame.minX + nx, y: b.frame.minY - 6), in: s)
        }  // Press[1]: tests click it (WebTest.swift)
        menu.setAccessibilityRole(.menuButton)
        var rx = W - 30
        let closeB = button(rx, 26, Copy.Tip.close, "xmark") { [weak self] in
            if let s = self, let t = s.tiles[id] { s.requestClose(t) }
        }
        closeB.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        rx -= moreW + 2
        _ = button(rx, moreW, Copy.Tip.more, "ellipsis") { [weak self] in
            guard let s = self, let b = s.focusBar else { return }
            s.moreMenu(from: b)
        }
        groupDivider(rx - 4)
        rx -= backW + 8
        let backB = button(rx, backW, Copy.tip(Copy.Tip.backToCanvas, "all"), "rectangle.3.group") { [weak self] in
            self?.overview()
        }
        backB.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
        rx -= recW
        let recBtn = button(
            rx, recW,
            recHere
                ? Copy.tip(
                    Copy.Capture.stripRecordingTip(
                        CaptureStorage.formattedDuration(activeVideoRecorder?.elapsedSeconds ?? 0)),
                    "recordVideo")
                : Copy.tip(Copy.Capture.recordWindow, "recordVideo"),
            recHere ? "stop.circle.fill" : "record.circle"
        ) { [weak self] in
            if let s = self, let t = s.tiles[id] { s.toggleWindowRecording(for: t) }
        }
        focusBarRecBtn = recBtn
        styleFocusBarRecButton(recBtn, tileID: id)
        if !recHere { recBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary) }
        rx -= shotW
        let shotBtn = button(
            rx, shotW, Copy.tip(Copy.Capture.screenshotWindow, "screenshot"),
            t.shotConfirmed ? "checkmark" : "camera"
        ) { [weak self] in
            if let s = self, let t = s.tiles[id] { s.captureWindowScreenshot(for: t) }
        }
        focusBarShotBtn = shotBtn
        shotBtn.contentTintColor =
            t.shotConfirmed
            ? Tokens.semanticText(named: "Green", light: Settings.shared.theme.light)
            : ink.withAlphaComponent(Tokens.inkSecondary)
        if let pb = playBar {
            rx -= audioW
            let pbBtn = button(
                rx, audioW, pb.track.title.isEmpty ? Copy.Tip.nowPlaying : "\(pb.track.title) - \(Copy.Tip.nowPlaying)",
                pb.track.on ? "pause.fill" : "play.fill"
            ) { [weak self] in
                guard let s = self, let pb = s.playBar, s.reaches(pb.track) else { return }
                s.playPause(pb.track)
                s.syncFocusBarPlayState()
            }
            focusBarPlayBtn = pbBtn
            syncFocusBarPlayState()
        } else {
            focusBarPlayBtn = nil
        }
        // In full screen on a notchless display the Mac's menu bar drops over the canvas top when the pointer reaches
        // the edge, so the Focus Bar sits just below it.
        let menuBar = focusHeadBarTopOffset
        bar.setFrameOrigin(NSPoint(x: ((bounds.width - W) / 2).rounded(), y: bounds.height - menuBar - 6 - 34))
        bar.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        bar.setAccessibilityElement(true)
        bar.setAccessibilityRole(.group)
        bar.setAccessibilityLabel(title(t))
        return bar
    }
    /// The first two times a window is in focus: how to get the tools and how to leave. Never again once you
    /// were at an edge.
    func focusTip() {
        let d = UserDefaults.standard
        let n = d.integer(forKey: "focusHints")
        guard n < 2, immersed else { return }
        d.set(n + 1, forKey: "focusHints")
        showToast(Copy.Toast.focusMode)
    }
}
