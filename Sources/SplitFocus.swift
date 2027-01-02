// A split: two windows side by side. It is a stack of two (Stacks.swift) whose cards lie beside each other, left one
// first, so on the canvas it is one thing: it moves, arranges and comes apart as a stack does. Open, it fills the screen
// with a seam between the halves (`SplitSeamView`), which cycles the ratio, swaps them and goes out. Its windows keep the
// size of a half, so going in and out asks the browsers for nothing.
import CoreMedia
import AppKit

/// The left half's share. Your hand gives any; the button goes round the three that the seam is drawn to.
struct SplitRatio: RawRepresentable, Hashable, CaseIterable {
    let rawValue: CGFloat
    static let even = SplitRatio(0.50), wideLeft = SplitRatio(0.65), wideRight = SplitRatio(0.35)
    static let allCases = [even, wideLeft, wideRight]

    private init(_ v: CGFloat) { rawValue = v }
    /// nil: no share a hand can give (a saved file).
    init?(rawValue v: CGFloat) {
        guard (0.05...0.95).contains(v) else { return nil }
        self.init(v)
    }
    var label: String {
        let l = Int((rawValue * 100).rounded())
        return "\(l) / \(100 - l)"
    }
    func next() -> SplitRatio {
        let all = SplitRatio.allCases
        let i = all.firstIndex(of: self) ?? 0
        return all[(i + 1) % all.count]
    }
}

struct SplitPair: Equatable {
    var left: CGWindowID, right: CGWindowID
    /// The size and your scale each window had before, which it gets back when the two come apart.
    var leftWas: CGSize, rightWas: CGSize
    var leftZoom: CGFloat, rightZoom: CGFloat
    var ratio: SplitRatio

    func has(_ id: CGWindowID) -> Bool { id == left || id == right }
    func was(_ id: CGWindowID) -> CGSize { id == left ? leftWas : rightWas }
    func zoom(_ id: CGWindowID) -> CGFloat { id == left ? leftZoom : rightZoom }
    func same(_ p: SplitPair) -> Bool { pile == p.pile }
    var pile: [CGWindowID] { [left, right] }
    var turned: SplitPair {
        SplitPair(
            left: right, right: left, leftWas: rightWas, rightWas: leftWas, leftZoom: rightZoom, rightZoom: leftZoom,
            ratio: ratio)
    }
}
extension SplitPair {
    /// Kept in "splits", beside "stacks", with one of the three ratios: older versions know no other, and a split they
    /// cannot read is lost with the sizes of its windows. The ratio itself is in "splitShares".
    var saved: [Double] {
        let near = SplitRatio.allCases.min { abs($0.rawValue - ratio.rawValue) < abs($1.rawValue - ratio.rawValue) }!
        return [
            Double(left), Double(right), near.rawValue, leftWas.width, leftWas.height, rightWas.width, rightWas.height,
            leftZoom, rightZoom,
        ]
    }
    private var key: String { "\(left)-\(right)" }
    static func shares(_ all: [SplitPair]) -> [String: Double] {
        Dictionary(all.map { ($0.key, Double($0.ratio.rawValue)) }) { a, _ in a }
    }
    static func read(_ rows: [[Double]]?, _ shares: [String: Double]?) -> [SplitPair] {
        (rows ?? []).compactMap {
            guard var p = SplitPair(saved: $0) else { return nil }
            p.ratio = shares?[p.key].flatMap { SplitRatio(rawValue: $0) } ?? p.ratio
            return p
        }
    }
    static func keep(_ all: [SplitPair]) {
        UserDefaults.standard.set(all.map(\.saved), forKey: "splits")
        UserDefaults.standard.set(shares(all), forKey: "splitShares")
    }
    static func kept() -> [SplitPair] {
        read(
            UserDefaults.standard.array(forKey: "splits") as? [[Double]],
            UserDefaults.standard.dictionary(forKey: "splitShares") as? [String: Double])
    }
    /// nil: a value nothing here wrote.
    init?(saved v: [Double]) {
        guard v.count == 9, v.allSatisfy(\.isFinite), let l = CGWindowID(exactly: v[0]),
            let r = CGWindowID(exactly: v[1]),
            let ratio = SplitRatio(rawValue: v[2]), v[3..<7].allSatisfy({ $0 >= 64 && $0 < 20_000 }),
            v[7...].allSatisfy({ scales.contains(CGFloat($0)) })
        else { return nil }
        self.init(
            left: l, right: r, leftWas: CGSize(width: v[3], height: v[4]), rightWas: CGSize(width: v[5], height: v[6]),
            leftZoom: v[7], rightZoom: v[8], ratio: ratio)
    }
}

/// The 6 pt seam between the halves of an open split. Its handle is always there, in the middle: it grows under the
/// pointer, a drag moves the seam, a click goes to the next ratio. The bar with the buttons comes under it, so that no
/// button lies where your hand takes hold; during a drag the ratio stands there alone.
final class SplitSeamView: NSView {
    static let seamWidth: CGFloat = 6
    static let viewWidth: CGFloat = 524
    static let titlePillMaxWidth: CGFloat = 152
    static let titlePillHeight: CGFloat = 28
    static let topExclusion: CGFloat = 14
    /// From the middle down to the bar: half the handle, its air, the titles and theirs.
    static let barDrop: CGFloat = 80
    var onRatioChange: ((SplitRatio) -> Void)?
    var onSwap: (() -> Void)?
    var onExit: (() -> Void)?
    /// The side, and where in this view its eye is: the glass grows out of it.
    var onHide: ((Bool, NSPoint) -> Void)?
    /// Quick-close for the left (`true`) or right (`false`) split window.
    var onCloseSide: ((Bool) -> Void)?
    var onToggleLinkedScroll: (() -> Void)?
    var onReloadBoth: (() -> Void)?
    var onMore: ((NSView) -> Void)?
    private var menuOpen = false
    /// open: shows the menu and comes back when it has closed.
    func whileMenu(_ open: () -> Void) {
        menuOpen = true
        hideWork?.cancel()
        open()
        menuOpen = false
        last = nil  // the rest begins now
        look()
    }
    /// The press, before the seam moves; and the end of one that moved nothing.
    var onDragStart: (() -> Void)?, onDragCancel: (() -> Void)?
    var onDragMove: ((CGFloat) -> Void)?
    var onDragEnd: ((CGFloat, CGFloat) -> Void)?

    private let bar = CALayer()
    private let grip = CALayer()
    private let line = CALayer()
    private let pill = NSView()
    private let chip = NSView()
    private let chipLabel = textLabel("", Tokens.caption, .white)
    private let leftTitlePill = NSView()
    private let rightTitlePill = NSView()
    private let leftTitleLabel = textLabel("", Tokens.caption, .white)
    private let rightTitleLabel = textLabel("", Tokens.caption, .white)
    private let leftCloseBtn = Press()
    private let rightCloseBtn = Press()
    private let ratioBtn = Press()
    private let swapBtn = Press()
    private let linkedScrollBtn = Press()
    private let reloadBtn = Press()
    private let exitBtn = Press()
    private let moreBtn = Press()
    private let moreActiveDot = CALayer()
    private let leftEye = Press(), rightEye = Press(), lines = [CALayer(), CALayer()]
    private var leftTitleText = "", rightTitleText = ""
    private(set) var shown = false
    private(set) var linkedScrollOn = false
    private var dragging = false
    private var dragOffsetX: CGFloat = 0
    private var dragMoved = false
    private var dragSamples: [(x: CGFloat, t: Double)] = []
    private var last: NSPoint?, movedAt = 0.0, hideWork: DispatchWorkItem?, dwellWork: DispatchWorkItem?,
        breadcrumbWork: DispatchWorkItem?
    private var dragStartX: CGFloat = 0
    private var ratio: SplitRatio = .even
    private var hiddenSides: (Bool, Bool)?
    #if HOOKS
        var testRatioLabel: String { ratioBtn.attributedTitle.string }
        var testButtons: [Press] {
            [leftEye, ratioBtn, swapBtn, linkedScrollBtn, reloadBtn, exitBtn, rightEye, moreBtn]
        }
        var testPill: NSView { pill }
        var testLeftTitlePill: NSView { leftTitlePill }
        var testRightTitlePill: NSView { rightTitlePill }
        var testLeftTitle: String { leftTitleLabel.stringValue }
        var testRightTitle: String { rightTitleLabel.stringValue }
        var testLeftCloseBtn: Press { leftCloseBtn }
        var testRightCloseBtn: Press { rightCloseBtn }
        var testLinkedScrollBtn: Press { linkedScrollBtn }
        var testReloadBtn: Press { reloadBtn }
        var testMoreBtn: Press { moreBtn }
        var testHasPollingTimer: Bool { false }
        func testTriggerCycle() { cycleTapped() }
        func testSetShown(_ on: Bool) {
            shown = on
            updateChrome()
        }
    #endif

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer!.zPosition = 5
        let handleActions: [String: CAAction] = [
            "frame": NSNull(), "position": NSNull(), "bounds": NSNull(),
            "opacity": NSNull(), "backgroundColor": NSNull(), "borderColor": NSNull(),
            "hidden": NSNull(),
        ]
        bar.actions = handleActions
        layer!.addSublayer(bar)
        grip.cornerRadius = 1.75
        grip.cornerCurve = .continuous
        grip.actions = handleActions
        line.cornerRadius = 1
        line.actions = handleActions
        line.opacity = 0
        layer!.addSublayer(line)
        grip.opacity = Hold.rest.opacity
        layer!.addSublayer(grip)

        pill.wantsLayer = true
        pill.layer!.cornerRadius = 15
        pill.layer!.cornerCurve = .continuous
        pill.layer!.borderWidth = Tokens.hairline
        pill.layer!.shadowColor = NSColor.black.cgColor
        pill.layer!.shadowRadius = 10
        pill.layer!.shadowOffset = CGSize(width: 0, height: -2)
        pill.alphaValue = 0
        pill.isHidden = true
        pill.setAccessibilityElement(false)
        pill.setAccessibilityRole(.group)
        pill.setAccessibilityLabel("Split controls")
        for l in lines { pill.layer!.addSublayer(l) }

        for (tp, label, closeBtn, isLeft) in [
            (leftTitlePill, leftTitleLabel, leftCloseBtn, true),
            (rightTitlePill, rightTitleLabel, rightCloseBtn, false),
        ] {
            tp.wantsLayer = true
            tp.layer!.cornerRadius = Self.titlePillHeight / 2
            tp.layer!.cornerCurve = .continuous
            tp.layer!.borderWidth = Tokens.hairline
            tp.layer!.shadowColor = NSColor.black.cgColor
            tp.layer!.shadowRadius = 8
            tp.layer!.shadowOffset = CGSize(width: 0, height: -2)
            tp.alphaValue = 0
            tp.isHidden = true
            tp.setAccessibilityElement(false)
            tp.setAccessibilityRole(.group)
            tp.setAccessibilityLabel(isLeft ? "Left split window" : "Right split window")
            label.lineBreakMode = .byTruncatingTail
            label.usesSingleLineMode = true
            tp.addSubview(label)
            closeBtn.isBordered = false
            closeBtn.imagePosition = .imageOnly
            closeBtn.symbolConfiguration = .init(pointSize: 9.5, weight: .semibold)
            closeBtn.press = true
            closeBtn.wantsLayer = true
            closeBtn.target = closeBtn
            closeBtn.action = #selector(Press.fire)
            let closeDesc = isLeft ? "Close left window" : "Close right window"
            closeBtn.dress("xmark", closeDesc)
            closeBtn.setAccessibilityRole(.button)
            closeBtn.setAccessibilityLabel(closeDesc)
            closeBtn.act = { [weak self] in
                haptic(.press)
                self?.onCloseSide?(isLeft)
            }
            tp.addSubview(closeBtn)
            addSubview(tp)
        }

        let acts: [(Press, () -> Void)] = [
            (leftEye, { [weak self] in self?.eyeTapped(left: true) }),
            (ratioBtn, { [weak self] in self?.cycleTapped() }),
            (swapBtn, { [weak self] in self?.swapTapped() }),
            (linkedScrollBtn, { [weak self] in self?.linkedScrollTapped() }),
            (reloadBtn, { [weak self] in self?.reloadTapped() }),
            (exitBtn, { [weak self] in self?.exitTapped() }),
            (moreBtn, { [weak self] in self?.moreTapped() }),
            (rightEye, { [weak self] in self?.eyeTapped(left: false) }),
        ]
        for (b, act) in acts {
            b.isBordered = false
            b.imagePosition = b === ratioBtn ? .noImage : .imageOnly
            b.symbolConfiguration = .init(pointSize: 10.5, weight: .semibold)
            b.press = true
            b.wantsLayer = true
            b.target = b
            b.action = #selector(Press.fire)
            b.act = act
            pill.addSubview(b)
        }
        ratioBtn.toolTip = Copy.Split.ratio
        ratioBtn.setAccessibilityRole(.button)
        ratioBtn.setAccessibilityLabel("Split ratio")
        ratioBtn.setAccessibilityValue(ratio.label)
        swapBtn.dress("arrow.left.arrow.right", Copy.Split.swap)
        swapBtn.setAccessibilityRole(.button)
        linkedScrollBtn.dress("link", Self.linkedScrollTooltip())
        linkedScrollBtn.setAccessibilityRole(.checkBox)
        linkedScrollBtn.setAccessibilityLabel("Linked scroll")
        linkedScrollBtn.setAccessibilityValue(0)
        reloadBtn.dress("arrow.clockwise", Self.reloadBothTooltip())
        reloadBtn.setAccessibilityRole(.button)
        reloadBtn.setAccessibilityLabel("Reload both windows")
        exitBtn.dress("xmark", Copy.Split.leave)
        exitBtn.setAccessibilityRole(.button)
        moreBtn.dress("ellipsis", Copy.Tip.more)
        moreBtn.setAccessibilityRole(.button)
        moreBtn.setAccessibilityLabel(Copy.Tip.more)
        moreActiveDot.cornerRadius = 2.5
        moreActiveDot.isHidden = true
        moreActiveDot.actions = Chrome.still("frame", "hidden", "backgroundColor")
        pill.layer!.addSublayer(moreActiveDot)
        for hiddenBtn in [leftEye, linkedScrollBtn, reloadBtn, rightEye] {
            hiddenBtn.isHidden = true
        }
        addSubview(pill)
        chip.wantsLayer = true
        chip.layer!.cornerRadius = 13
        chip.layer!.cornerCurve = .continuous
        chip.alphaValue = 0
        chip.setAccessibilityElement(false)
        chipLabel.alignment = .center
        chipLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        chip.addSubview(chipLabel)
        addSubview(chip)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Split divider")
        relayout()
        paintTheme()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    override func hitTest(_ p: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.01 else { return nil }
        let local = convert(p, from: superview)
        if !pill.isHidden, pill.alphaValue > 0.1, pill.frame.contains(local) {
            return pill.hitTest(local)
        }
        for tp in [leftTitlePill, rightTitlePill] where !tp.isHidden && tp.alphaValue > 0.1 && tp.frame.contains(local)
        {
            return tp.hitTest(local)
        }
        return takes(local) ? self : nil
    }
    /// The line, `wide` across, the center pill, and flanking title pills while out: one box round all would take
    /// the pointer from the pages above, below, and beside the divider controls. When `!shown`, narrow the seam hit
    /// width to the actual gap so adjacent pane scrollbars stay untouched. p: in this view.
    override func resetCursorRects() {
        super.resetCursorRects()
        guard !isHidden, alphaValue > 0.01 else { return }
        let handleW: CGFloat = shown ? 22 : max(SplitSeamView.seamWidth * scale, 12)
        let handleH: CGFloat =
            shown ? max(0, bounds.height - Self.topExclusion) : min(88, max(0, bounds.height - Self.topExclusion))
        let handleY: CGFloat = shown ? bounds.minY : max(bounds.minY, bounds.midY - handleH / 2)
        addCursorRect(
            NSRect(x: bounds.midX - handleW / 2, y: handleY, width: handleW, height: handleH),
            cursor: .resizeLeftRight)
        let seamW: CGFloat = max(SplitSeamView.seamWidth * scale, 8)
        addCursorRect(
            NSRect(
                x: bounds.midX - seamW / 2, y: bounds.minY, width: seamW,
                height: max(0, bounds.height - Self.topExclusion)),
            cursor: .resizeLeftRight)
    }

    override func cursorUpdate(with e: NSEvent) {
        let local = convert(e.locationInWindow, from: nil)
        let overControl =
            (!pill.isHidden && pill.alphaValue > 0.1 && pill.frame.contains(local))
            || (!leftTitlePill.isHidden && leftTitlePill.alphaValue > 0.1 && leftTitlePill.frame.contains(local))
            || (!rightTitlePill.isHidden && rightTitlePill.alphaValue > 0.1 && rightTitlePill.frame.contains(local))
        if !overControl, takes(local) {
            NSCursor.resizeLeftRight.set()
        } else {
            super.cursorUpdate(with: e)
        }
    }

    func takes(_ p: NSPoint, wide: CGFloat? = nil) -> Bool {
        let inHandleBand = abs(p.y - bounds.midY) <= 44
        let width =
            wide
            ?? (shown
                ? 22
                : (inHandleBand ? max(SplitSeamView.seamWidth * scale, 12) : max(SplitSeamView.seamWidth * scale, 8)))
        if abs(p.x - bounds.midX) <= width / 2
            && bounds.minY...max(bounds.minY, bounds.maxY - Self.topExclusion) ~= p.y
        {
            return true
        }
        for v in [pill, leftTitlePill, rightTitlePill] where !v.isHidden && v.alphaValue > 0.05 {
            if v.frame.contains(p) { return true }
        }
        return false
    }

    private static func shortcutPrefix() -> String {
        (Settings.shared.withCommand || isVoiceOverEnabledCached()) ? "⌃⌥⌘" : "⌃⌥"
    }
    private static func linkedScrollTooltip() -> String { "Linked scroll (\(shortcutPrefix())⇧L)" }
    private static func reloadBothTooltip() -> String { "Reload both windows (\(shortcutPrefix())⇧R)" }

    func paintTheme() {
        let light = Settings.shared.theme.light
        let ink = Settings.shared.theme.ink
        let surface = Tokens.hudFill(light: light).cgColor
        let edgeColor =
            highContrast
            ? ink.withAlphaComponent(0.50).cgColor
            : ink.withAlphaComponent(light ? 0.14 : 0.18).cgColor
        let edgeWidth: CGFloat = highContrast ? 1 : Tokens.hairline
        bar.backgroundColor = (light ? NSColor(white: 0.92, alpha: 0.85) : NSColor(white: 0.04, alpha: 0.92)).cgColor
        // Match FocusGrabberView dual-tone optics on the center seam handle.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        FocusGrabberView.applyDualToneStyle(to: grip, light: light)
        CATransaction.commit()
        line.backgroundColor = ink.withAlphaComponent(highContrast ? 0.8 : 0.34).cgColor
        chipLabel.textColor = ink
        for container in [pill, leftTitlePill, rightTitlePill, chip] {
            container.layer?.backgroundColor = surface
            container.layer?.borderColor = edgeColor
            container.layer?.borderWidth = edgeWidth
            container.layer?.shadowOpacity = solidMaterials ? 0 : (light ? 0.16 : 0.42)
        }
        for b in [leftEye, ratioBtn, swapBtn, reloadBtn, exitBtn, moreBtn, rightEye] {
            b.contentTintColor = ink.withAlphaComponent(b === exitBtn ? Tokens.inkSecondary : Tokens.inkPrimary)
            b.hoverInk = ink
            if b.ground != nil { b.ground = ink.withAlphaComponent(Tokens.keyCapFill) }
        }
        linkedScrollBtn.toolTip = Self.linkedScrollTooltip()
        reloadBtn.toolTip = Self.reloadBothTooltip()
        paintLinkedScrollState()
        for label in [leftTitleLabel, rightTitleLabel] {
            label.textColor = ink.withAlphaComponent(Tokens.inkPrimary)
        }
        for btn in [leftCloseBtn, rightCloseBtn] {
            btn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
            btn.hoverInk = ink
        }
        for l in lines { l.backgroundColor = ink.withAlphaComponent(0.16).cgColor }
        setRatio(ratio, force: true)
    }

    private func linkedGreen() -> NSColor {
        Tokens.tileColour(named: "Green") ?? hex(0x2CC76F)
    }

    private func paintLinkedScrollState() {
        let ink = Settings.shared.theme.ink
        if linkedScrollOn {
            let g = linkedGreen()
            linkedScrollBtn.ground = g.withAlphaComponent(0.18)
            linkedScrollBtn.contentTintColor = g
            linkedScrollBtn.layer?.borderWidth = highContrast ? 1 : 0
            linkedScrollBtn.layer?.borderColor = g.cgColor
        } else {
            linkedScrollBtn.ground = nil
            linkedScrollBtn.contentTintColor = ink.withAlphaComponent(Tokens.inkSecondary)
            linkedScrollBtn.layer?.borderWidth = 0
        }
        linkedScrollBtn.hoverInk = ink
        linkedScrollBtn.setAccessibilityValue(linkedScrollOn ? 1 : 0)
        syncMoreStatusDot()
    }

    private func syncMoreStatusDot() {
        let anyHidden = (hiddenSides?.0 ?? false) || (hiddenSides?.1 ?? false)
        let active = linkedScrollOn || anyHidden
        moreActiveDot.isHidden = !active
        moreActiveDot.backgroundColor = (linkedScrollOn ? linkedGreen() : Tokens.accent).cgColor
    }

    func setLinkedScroll(_ on: Bool) {
        linkedScrollOn = on
        paintLinkedScrollState()
    }

    func setTitles(left: String, right: String) {
        let changed = left != leftTitleText || right != rightTitleText
        leftTitleText = left
        rightTitleText = right
        leftTitleLabel.stringValue = left
        rightTitleLabel.stringValue = right
        leftTitlePill.setAccessibilityLabel(left.isEmpty ? "Left split window" : left)
        rightTitlePill.setAccessibilityLabel(right.isEmpty ? "Right split window" : right)
        let leftCloseLabel = left.isEmpty ? "Close left window" : "Close left window: \(left)"
        let rightCloseLabel = right.isEmpty ? "Close right window" : "Close right window: \(right)"
        leftCloseBtn.setAccessibilityLabel(leftCloseLabel)
        leftCloseBtn.toolTip = leftCloseLabel
        rightCloseBtn.setAccessibilityLabel(rightCloseLabel)
        rightCloseBtn.toolTip = rightCloseLabel
        if changed { relayout() }
    }

    /// How the handle looks: at rest, a moment after the split opens, under the pointer, in your hand.
    enum Hold {
        case rest, hint, near, held
        var opacity: Float { self == .rest ? 0.8 : self == .hint ? 0.92 : 1 }
        var size: CGSize {
            switch self {
            case .rest, .hint: CGSize(width: 3.5, height: 48)
            case .near: CGSize(width: 5, height: 56)
            case .held: CGSize(width: 5, height: 72)
            }
        }
    }
    private(set) var hold = Hold.rest
    private func setHold(_ h: Hold) {
        guard h != hold else { return }
        hold = h
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // from where it is now: a pointer that comes and goes quickly turns it round on its way
        let d = h == .held ? 0.08 : h == .rest ? Tokens.time(0.18) : Tokens.hoverOut
        for (l, key, to) in [
            (grip, "opacity", h.opacity as Any), (line, "opacity", h.opacity == 1 ? Float(1) : 0),
            (grip, "bounds.size", NSValue(size: h.size)), (grip, "cornerRadius", h.size.width / 2),
        ] as [(CALayer, String, Any)] {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = (l.presentation() ?? l).value(forKeyPath: key)
            a.duration = d
            a.timingFunction = Tokens.uiEaseOut
            l.setValue(to, forKeyPath: key)
            if calm, key != "opacity" { l.removeAnimation(forKey: key) } else { l.add(a, forKey: key) }
        }
        CATransaction.commit()
    }

    /// Brief 1.8 s entry breadcrumb on the center seam handle when opening Split Focus (zero idle timers).
    func showBreadcrumb() {
        breadcrumbWork?.cancel()
        breadcrumbWork = nil
        guard !shown, hold == .rest else { return }
        setHold(.hint)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.breadcrumbWork = nil
            if self.hold == .hint { self.setHold(.rest) }
        }
        breadcrumbWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    /// Resets transient hover/drag/work-item state before detaching so the cached seam reopens clean without reallocating.
    func resetForReuse() {
        hideWork?.cancel()
        hideWork = nil
        dwellWork?.cancel()
        dwellWork = nil
        breadcrumbWork?.cancel()
        breadcrumbWork = nil
        shown = false
        dragging = false
        dragMoved = false
        dragSamples.removeAll(keepingCapacity: true)
        last = nil
        movedAt = 0
        for v in [pill, leftTitlePill, rightTitlePill] {
            v.layer?.removeAllAnimations()
            v.alphaValue = 0
            v.isHidden = true
        }
        for b in [
            leftEye, ratioBtn, swapBtn, linkedScrollBtn, reloadBtn, exitBtn, moreBtn, rightEye, leftCloseBtn,
            rightCloseBtn,
        ] {
            b.resetHover()
        }
        chip.alphaValue = 0
        setHold(.rest)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        var track = NSRect(x: pill.frame.minX, y: 0, width: pill.frame.width, height: bounds.height)
        if shown {
            if !leftTitleText.isEmpty { track = track.union(leftTitlePill.frame) }
            if !rightTitleText.isEmpty { track = track.union(rightTitlePill.frame) }
            track.origin.y = 0
            track.size.height = bounds.height
        }
        addTrackingArea(
            NSTrackingArea(
                rect: track,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways], owner: self))
        window?.invalidateCursorRects(for: self)
    }
    /// The bar shows while your pointer moves on the line, and goes when it leaves or has rested there for 1.5 s: the line is
    /// where a hand between two pages comes to rest. On its buttons 5 s: they
    /// are the middle of the line. p: in this view; nil: not here.
    func pointer(at p: NSPoint?, _ now: Double = CACurrentMediaTime()) {
        guard !menuOpen else { return }  // the bar stays under its own menu
        let seamWide: CGFloat? = shown ? 28 : nil
        let here = p.flatMap { takes($0, wide: seamWide) ? $0 : nil }
        if let here, last.map({ hypot($0.x - here.x, $0.y - here.y) >= 1 }) ?? true {
            last = here
            movedAt = now
        }
        if here == nil { last = nil }
        if !dragging { setHold(here != nil ? .near : hold == .hint ? .hint : .rest) }
        let onControls =
            here.map {
                pill.frame.contains($0)
                    || (!leftTitlePill.isHidden && leftTitlePill.frame.contains($0))
                    || (!rightTitlePill.isHidden && rightTitlePill.frame.contains($0))
            } ?? false
        let stay = onControls && shown ? 5.0 : 1.5
        let on = !dragging && here != nil && now - movedAt < stay
        // Live cross-through 160 ms stationary dwell: prevents accidental cockpit flashes while moving pointer
        // across the seam between split panes. Headless unit calls (`window == nil`) and drags remain immediate.
        if on, !shown, window != nil {
            if dwellWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.dwellWork = nil
                    guard !self.shown, !self.dragging else { return }
                    let cur = self.window.map {
                        self.convert($0.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
                    }
                    guard let cur, self.takes(cur) else { return }
                    self.shown = true
                    self.scheduleAutoHide(on: true, delay: 1.5)
                    self.updateChrome()
                }
                dwellWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
            }
            return
        }
        if !on {
            dwellWork?.cancel()
            dwellWork = nil
        }
        scheduleAutoHide(on: on, delay: stay)
        guard on != shown else { return }
        shown = on
        updateChrome()
    }
    /// Single cancellable one-shot rest timer (replaces repeating 0.2 s polling Timer).
    private func scheduleAutoHide(on: Bool, delay: TimeInterval) {
        hideWork?.cancel()
        hideWork = nil
        guard on, window != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hideWork = nil
            self.look()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    /// Where it really is: into a window it jumps to the hidden display, and then no exit is told.
    private func look() {
        pointer(at: window.map { convert($0.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil) })
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            hideWork?.cancel()
            hideWork = nil
            dwellWork?.cancel()
            dwellWork = nil
            breadcrumbWork?.cancel()
            breadcrumbWork = nil
        }
    }

    override func mouseEntered(with e: NSEvent) { pointer(at: convert(e.locationInWindow, from: nil)) }
    override func mouseMoved(with e: NSEvent) { pointer(at: convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { pointer(at: nil) }
    override func mouseDown(with e: NSEvent) {
        dragging = true
        dragStartX = e.locationInWindow.x
        dragOffsetX = convert(e.locationInWindow, from: nil).x - bounds.midX
        dragMoved = false
        dragSamples = [(e.locationInWindow.x, e.timestamp)]
        setHold(.held)
        onDragStart?()
        NSCursor.resizeLeftRight.set()
        haptic(.press)
    }
    override func mouseDragged(with e: NSEvent) {
        guard dragging, let sv = superview, sv.bounds.width > 1 else { return }
        let x = e.locationInWindow.x
        let t = e.timestamp
        dragSamples.append((x, t))
        if dragSamples.count > 5 { dragSamples.removeFirst(dragSamples.count - 5) }
        while dragSamples.count > 1, let first = dragSamples.first, t - first.t > 0.08 {
            dragSamples.removeFirst()
        }
        if let onDragMove {
            if !dragMoved && abs(x - dragStartX) >= 3 {
                dragMoved = true
                dragOffsetX += x - dragStartX  // it starts from where it is, not with a jump of these 3 points
                pointer(at: nil)  // the buttons go, the ratio stands alone
                setChip(true)
            }
            guard dragMoved else { return }
            let desiredX = sv.convert(e.locationInWindow, from: nil).x - dragOffsetX
            onDragMove(desiredX)
            return
        }
        let frac = (x - rim) / (sv.bounds.width - 2 * rim)
        let snapped: SplitRatio = frac < 0.425 ? .wideRight : frac > 0.575 ? .wideLeft : .even
        if snapped != ratio {
            ratio = snapped
            haptic(.snap)
            onRatioChange?(snapped)
        }
    }
    override func mouseUp(with e: NSEvent) {
        let moved = abs(e.locationInWindow.x - dragStartX)
        let local = convert(e.locationInWindow, from: nil)
        dragging = false
        if dragMoved, let onDragEnd, let sv = superview {
            dragMoved = false
            let t = e.timestamp
            let x = e.locationInWindow.x
            dragSamples.append((x, t))
            while dragSamples.count > 1, let first = dragSamples.first, t - first.t > 0.08 {
                dragSamples.removeFirst()
            }
            let rawVX: CGFloat = {
                guard let first = dragSamples.first, let last = dragSamples.last, last.t - first.t > 0.004 else {
                    return 0
                }
                return (last.x - first.x) / CGFloat(last.t - first.t)
            }()
            let vx = min(max(rawVX, -3500), 3500)
            dragSamples.removeAll(keepingCapacity: true)
            let desiredX = sv.convert(e.locationInWindow, from: nil).x - dragOffsetX
            onDragEnd(desiredX, vx)
            last = nil
            setChip(false)
            look()
            return
        }
        dragMoved = false
        dragSamples.removeAll(keepingCapacity: true)
        if moved < 4, abs(local.y - bounds.midY) <= 22 {
            let next = ratio.next()
            ratio = next
            haptic(.snap)
            onRatioChange?(next)
        } else {
            onDragCancel?()
        }
        last = nil  // a press is a move: the rest begins now
        look()
    }

    func cancelDrag() {
        guard dragging || dragMoved else { return }
        dragging = false
        dragMoved = false
        dragSamples.removeAll(keepingCapacity: true)
        last = nil
        setChip(false)
        look()
    }
    private func setChip(_ on: Bool) {
        NSAnimationContext.runAnimationGroup {
            $0.duration = on ? Tokens.hoverReveal : Tokens.hoverOut
            $0.timingFunction = Tokens.uiEaseOut
            chip.animator().alphaValue = on ? 1 : 0
        }
    }
    // VoiceOver: a step of 5 parts of 100
    override func accessibilityValue() -> Any? { ratio.label }
    override func accessibilityPerformIncrement() -> Bool { step(0.05) }
    override func accessibilityPerformDecrement() -> Bool { step(-0.05) }
    private func step(_ d: CGFloat) -> Bool {
        guard let r = SplitRatio(rawValue: ratio.rawValue + d), let onRatioChange else { return false }
        onRatioChange(r)
        return true
    }

    private func eyeTapped(left: Bool) {
        let f = (left ? leftEye : rightEye).frame
        onHide?(left, pill.convert(NSPoint(x: f.midX, y: f.midY), to: self))
    }
    /// The eye says what a click does, as on a title; that of a hidden side stands on a ground.
    func setHidden(_ left: Bool, _ right: Bool) {
        if let prev = hiddenSides, prev.0 == left, prev.1 == right { return }
        hiddenSides = (left, right)
        for (b, isLeft, on) in [(leftEye, true, left), (rightEye, false, right)] {
            let label = Copy.Split.eye(left: isLeft, hidden: on)
            b.dress(on ? "eye" : "eye.slash", label)
            b.setAccessibilityRole(.checkBox)
            b.setAccessibilityLabel(label)
            b.setAccessibilityValue(on ? 1 : 0)
            b.ground = on ? Settings.shared.theme.ink.withAlphaComponent(Tokens.keyCapFill) : nil
        }
        syncMoreStatusDot()
    }
    @objc private func cycleTapped() {
        let next = ratio.next()
        ratio = next
        haptic(.snap)
        if shown { scheduleAutoHide(on: true, delay: 5.0) }
        onRatioChange?(next)
    }
    @objc private func swapTapped() {
        haptic(.change)
        onSwap?()
    }
    @objc private func linkedScrollTapped() {
        haptic(.change)
        onToggleLinkedScroll?()
    }
    @objc private func reloadTapped() {
        haptic(.press)
        playReloadSpin()
        onReloadBoth?()
    }
    /// Rotates `l` about its visual center regardless of AppKit's bottom-left `(0, 0)` view-layer anchor.
    static func centeredRotationTransform(_ l: CALayer, angle: CGFloat) -> CATransform3D {
        let cx = l.bounds.width * (0.5 - l.anchorPoint.x)
        let cy = l.bounds.height * (0.5 - l.anchorPoint.y)
        return CATransform3DConcat(
            CATransform3DConcat(
                CATransform3DMakeTranslation(-cx, -cy, 0),
                CATransform3DMakeRotation(angle, 0, 0, 1)),
            CATransform3DMakeTranslation(cx, cy, 0))
    }
    private func playReloadSpin() {
        guard let l = reloadBtn.layer else { return }
        if calm {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0.6
            a.toValue = 1.0
            a.duration = Tokens.time(0.18)
            a.timingFunction = easeOut
            l.add(a, forKey: "reloadPulse")
            return
        }
        // Keyframes traverse full -2π around button center (single 0 -> -2π matrix interpolates as identity).
        let spin = CAKeyframeAnimation(keyPath: "transform")
        let steps: [CGFloat] = [0, -.pi / 2, -.pi, -3 * .pi / 2, -2 * .pi]
        spin.values = steps.map { NSValue(caTransform3D: Self.centeredRotationTransform(l, angle: $0)) }
        spin.duration = Tokens.time(0.26)
        spin.timingFunction = easeOut
        l.add(spin, forKey: "reloadSpin")
    }
    @objc private func exitTapped() {
        haptic(.press)
        onExit?()
    }
    @objc private func moreTapped() {
        haptic(.press)
        onMore?(pill)
    }

    func setRatio(_ r: SplitRatio, force: Bool = false) {
        let same = r == ratio && ratioBtn.attributedTitle.string == r.label
        ratio = r
        guard force || !same else { return }
        ratioBtn.attributedTitle = NSAttributedString(
            string: r.label,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: Settings.shared.theme.ink.withAlphaComponent(Tokens.inkPrimary),
            ])
        ratioBtn.setAccessibilityValue(r.label)
        chipLabel.stringValue = r.label
        if !same && !force && !calm && !dragging, let l = ratioBtn.layer {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.45
            fade.toValue = 1.0
            fade.duration = Tokens.time(0.11)
            fade.timingFunction = Tokens.uiEaseOut
            l.add(fade, forKey: "ratioFade")
            // Detent micro-pulse 1.0 -> 1.06 -> 1.0 on the exact frame of the haptic snap.
            let pulse = CAKeyframeAnimation(keyPath: "transform")
            let cx = l.bounds.width * (0.5 - l.anchorPoint.x)
            let cy = l.bounds.height * (0.5 - l.anchorPoint.y)
            let s106 = CATransform3DConcat(
                CATransform3DConcat(
                    CATransform3DMakeTranslation(-cx, -cy, 0),
                    CATransform3DMakeScale(1.06, 1.06, 1)),
                CATransform3DMakeTranslation(cx, cy, 0))
            pulse.values = [
                NSValue(caTransform3D: CATransform3DIdentity),
                NSValue(caTransform3D: s106),
                NSValue(caTransform3D: CATransform3DIdentity),
            ]
            pulse.keyTimes = [0, 0.42, 1.0]
            pulse.duration = Tokens.time(0.15)
            pulse.timingFunction = Tokens.uiEaseOut
            l.add(pulse, forKey: "ratioPulse")
        }
    }

    func setOriginX(_ x: CGFloat) {
        guard frame.origin.x != x else { return }
        frame.origin.x = x
    }

    override func layout() {
        super.layout()
        relayout()
    }
    /// How large the halves are shown, the gap between them with them; the room beside them (splitRim).
    var scale: CGFloat = 1 { didSet { if scale != oldValue { relayout() } } }
    var rim: CGFloat = 0
    func relayout() {
        let sw = SplitSeamView.seamWidth * scale
        bar.frame = CGRect(x: bounds.midX - sw / 2, y: 0, width: sw, height: bounds.height)
        grip.position = CGPoint(x: bounds.midX, y: bounds.midY)
        grip.bounds.size = hold.size
        line.frame = CGRect(x: bounds.midX - 1, y: 0, width: 2, height: max(0, bounds.height - Self.topExclusion))
        // Curated 4-button primary pill ([50/50] [⇄] [⋯] [×]) slimmed from 270 -> 164 pt; secondary tools live in `⋯`.
        let size = NSSize(width: 164, height: 30)
        pill.frame = NSRect(
            x: (bounds.width - size.width) / 2, y: bounds.midY - Self.barDrop - size.height, width: size.width,
            height: size.height)
        chip.frame = NSRect(
            x: bounds.midX - 42, y: bounds.midY - Hold.held.size.height / 2 - 12 - 26, width: 84, height: 26)
        chipLabel.frame = NSRect(x: 0, y: 5, width: 84, height: 16)
        pill.layer?.shadowPath = CGPath(
            roundedRect: pill.bounds, cornerWidth: 15, cornerHeight: 15, transform: nil)
        for (b, x, w) in [
            (ratioBtn, 8, 60), (swapBtn, 72, 26), (moreBtn, 102, 26), (exitBtn, 132, 24),
        ] as [(Press, CGFloat, CGFloat)] {
            b.frame = NSRect(x: x, y: 3, width: w, height: 24)
        }
        moreActiveDot.frame = CGRect(x: moreBtn.frame.maxX - 6, y: moreBtn.frame.maxY - 6, width: 5, height: 5)
        lines[0].frame = CGRect(x: 69.5, y: 8, width: 1, height: 14)
        lines[1].frame = CGRect(x: 129.5, y: 8, width: 1, height: 14)

        // Stack title pills 6 pt above the central control pill, mirrored across bounds.midX with a 6 pt seam gap
        // so both rounded endcaps stay inside SplitSeamView's 524 pt bounds.
        let tpH = Self.titlePillHeight
        let tpY = (pill.frame.maxY + 6).rounded()
        let seamGap: CGFloat = 6
        let font = Tokens.font(Tokens.caption)
        for (tp, label, closeBtn, text, isLeft) in [
            (leftTitlePill, leftTitleLabel, leftCloseBtn, leftTitleText, true),
            (rightTitlePill, rightTitleLabel, rightCloseBtn, rightTitleText, false),
        ] {
            let textW = (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
            let maxW = min(Self.titlePillMaxWidth, max(54, bounds.midX - seamGap / 2 - 4))
            let w = min(maxW, max(54, 12 + textW + 4 + 22 + 4))
            let x = isLeft ? (bounds.midX - seamGap / 2 - w).rounded() : (bounds.midX + seamGap / 2).rounded()
            tp.frame = NSRect(x: x, y: tpY, width: w, height: tpH)
            tp.layer?.shadowPath = CGPath(
                roundedRect: tp.bounds, cornerWidth: tpH / 2, cornerHeight: tpH / 2, transform: nil)
            let labelW = max(16, w - 12 - 22 - 8)
            if isLeft {
                label.alignment = .right
                label.frame = NSRect(x: 10, y: (tpH - 14) / 2, width: labelW, height: 14)
                closeBtn.frame = NSRect(x: w - 25, y: 3, width: 22, height: 22)
            } else {
                label.alignment = .left
                closeBtn.frame = NSRect(x: 3, y: 3, width: 22, height: 22)
                label.frame = NSRect(x: 28, y: (tpH - 14) / 2, width: labelW, height: 14)
            }
        }
    }

    private func updateChrome() {
        let show = shown
        let targets: [(NSView, Bool)] = [
            (pill, show),
            (leftTitlePill, show && !leftTitleText.isEmpty),
            (rightTitlePill, show && !rightTitleText.isEmpty),
        ]
        for (view, want) in targets where want { view.isHidden = false }
        if !show {
            hideWork?.cancel()
            hideWork = nil
        }
        updateTrackingAreas()
        let dur = calm ? Tokens.time(Tokens.hoverIn) : (show ? Tokens.barIn : Tokens.hoverOut)
        // Origin-anchored scale(0.96 -> 1.0) materialization on center pill reveal (skipped under Reduce Motion).
        if show, !calm, let l = pill.layer {
            let cx = l.bounds.width * (0.5 - l.anchorPoint.x)
            let cy = l.bounds.height * (0.5 - l.anchorPoint.y)
            let fromT = CATransform3DConcat(
                CATransform3DConcat(
                    CATransform3DMakeTranslation(-cx, -cy, 0),
                    CATransform3DMakeScale(0.96, 0.96, 1)),
                CATransform3DMakeTranslation(cx, cy, 0))
            let scaleAnim = CABasicAnimation(keyPath: "transform")
            scaleAnim.fromValue = NSValue(caTransform3D: fromT)
            scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            scaleAnim.duration = dur
            scaleAnim.timingFunction = Tokens.uiEaseOut
            l.add(scaleAnim, forKey: "seamScaleIn")
        }
        NSAnimationContext.runAnimationGroup({
            $0.duration = dur
            $0.timingFunction = Tokens.uiEaseOut
            for (view, want) in targets {
                view.animator().alphaValue = want ? 1 : 0
            }
        }) { [weak self] in
            guard let self else { return }
            if !self.shown {
                for v in [self.pill, self.leftTitlePill, self.rightTitlePill] { v.isHidden = true }
                self.updateTrackingAreas()
            } else {
                if self.leftTitleText.isEmpty { self.leftTitlePill.isHidden = true }
                if self.rightTitleText.isEmpty { self.rightTitlePill.isHidden = true }
            }
        }
    }
}

/// How far ahead of the seam a browser is asked, from how fast the seam goes.
struct SeamLead {
    /// From the ask to the frame that shows it, 33 ms at best, and the time between two pictures of a heavy page.
    static let time: CGFloat = 0.07
    private(set) var x: CGFloat = 0
    private var v: CGFloat = 0, t = 0.0, asked: CGFloat = 0
    /// The seam is at x: points to the right it will have gone when the picture comes, less than 0 to the left.
    mutating func at(_ x: CGFloat, _ now: Double) -> CGFloat {
        let dt = CGFloat(now - t)
        v = t == 0 || dt > 0.1 ? 0 : v + ((x - self.x) / max(dt, 0.004) - v) * 0.35
        if t != 0, dt > 0.04 { v = 0 }  // it stood still
        (self.x, t) = (x, now)
        asked = min(max(v * Self.time, -160), 160)
        return asked
    }
    /// It has stood still for a moment, and the last ask was ahead of it.
    func rests(_ now: Double) -> Bool { abs(asked) >= 1 && now - t > 0.05 }
}

/// The seam in your hand or on its way, over two live pages. It moves on every frame, a page draws 25 to 60 new sizes a
/// second: so the page that grows is laid out ahead of the seam, the one that shrinks behind it, each lies still at its own
/// side of the screen, and the seam slides over their inner edges. No half is ever wider than its picture.
struct SeamJoin {
    static let patience = 0.3  // how long the seam waits for a page that does not draw
    var x: CGFloat, hand: CGFloat  // where it is drawn, and where it should be
    var lag: CGFloat = 0  // hand - x: the page that grows had yet to draw
    var drawn: [CGWindowID: CGFloat] = [:]  // how wide the picture is that a half shows, in points; none: no live page
    var held = false  // on its way by itself, and it waits
    var since: Double?  // it has waited since then
    var gaveUp = false  // a page does not draw: the seam goes without it, until it does
    var land: Double?  // it comes to rest, then at the latest
    init(x: CGFloat) { (self.x, hand) = (x, x) }

    /// The place nearest to x with a picture for all of each half. w: both halves and the seam.
    func reach(_ x: CGFloat, _ p: SplitPair, _ w: CGFloat) -> CGFloat {
        let bar = SplitSeamView.seamWidth / 2
        return min(max(x, drawn[p.right].map { w - $0 - bar } ?? x), drawn[p.left].map { $0 + bar } ?? .infinity)
    }
    /// One frame. After a wait it catches up with your hand in a few frames, not in one.
    mutating func step(_ p: SplitPair, _ w: CGFloat, _ now: Double) {
        let waits = held || abs(reach(hand, p, w) - hand) > 1.5
        since = waits ? since ?? now : nil
        gaveUp = waits && (gaveUp || now - (since ?? now) > Self.patience)
        let free = abs(lag) < 0.5 ? hand : hand - lag * (gaveUp ? 0.85 : 0.7)
        x = gaveUp ? free : reach(free, p, w)
        lag = hand - x
    }
}

/// The sizes of the halves go to their browsers, and each page sets its pace: a new size goes out once it has drawn the one
/// before the last. A browser that gets a size before it has drawn the one before starts over, and a page that took too long
/// drew nothing until the hand came to rest. The newest wins.
enum SeamPace {
    struct Order {
        let id: CGWindowID, width: CGFloat, queue: DispatchQueue, set: () -> Void
    }
    private struct Lane {
        var next: Order?, busy = false, at = 0.0, n = 0, drawn = 0
        var sent: [(n: Int, width: CGFloat)] = []
    }
    static let most = 2  // sizes under way
    static let patience = 0.1  // for a page that does not draw at all
    private static let lock = NSLock()
    private static var lanes: [CGWindowID: Lane] = [:]
    static func start() { lock.withLock { lanes = [:] } }
    static func ask(_ orders: [Order]) {
        lock.withLock { for o in orders { lanes[o.id, default: Lane()].next = o } }
        go()
    }
    /// A picture of this window came, so wide.
    static func drew(_ id: CGWindowID, _ width: CGFloat) {
        lock.withLock {
            guard let l = lanes[id], let hit = l.sent.last(where: { abs($0.width - width) < 1 }) else { return }
            lanes[id]?.drawn = max(l.drawn, hit.n)
        }
        go()
    }
    /// What is asked from here on comes after every size of the seam: the orders go out under the lock.
    static func stop() { lock.withLock { for id in lanes.keys { lanes[id]?.next = nil } } }
    /// Each frame too, for a page that does not draw.
    static func go(_ now: Double = CACurrentMediaTime()) {
        lock.lock()
        defer { lock.unlock() }
        for (id, var l) in lanes {
            guard !l.busy, let o = l.next else { continue }
            if l.sent.last?.width == o.width {
                l.next = nil
            } else if l.n - l.drawn < most || now - l.at > patience {
                (l.next, l.busy, l.at, l.n) = (nil, true, now, l.n + 1)
                l.sent = l.sent.suffix(7) + [(l.n, o.width)]
                o.queue.async {
                    let t0 = CACurrentMediaTime()
                    o.set()
                    SeamRun.count(CACurrentMediaTime() - t0)
                    lock.withLock { lanes[id]?.busy = false }
                    go()
                }
            }
            lanes[id] = l
        }
    }
}

/// Debug Mode: how many sizes the browsers took while the seam moved, how long each took them, and how many of them each
/// half showed you. one: the frames on which the seam moved, apart: those with a page that had given up drawing.
enum SeamRun {
    private static let lock = NSLock()
    private static var n = 0, sum = 0.0, most = 0.0, from = 0.0, last = 0.0
    private static var widths: [CGWindowID: (n: Int, last: CGFloat)] = [:]  // main thread, and the next line
    private static var one: [Double] = [], apart = 0, ahead: [CGFloat] = []
    /// A browser got a size from the seam a moment ago. By time, so that it can never stay on.
    static var moving: Bool { lock.withLock { CACurrentMediaTime() - last < 0.5 } }
    static func start() { lock.withLock { if from == 0 { (n, sum, most, from) = (0, 0, 0, CACurrentMediaTime()) } } }
    static func count(_ s: Double) {
        lock.withLock { (n, sum, most, last) = (n + 1, sum + s, max(most, s), CACurrentMediaTime()) }
    }
    static func shown(_ id: CGWindowID, _ w: CGFloat) {
        let was = widths[id] ?? (0, 0)
        if was.last != w { widths[id] = (was.n + 1, w) }
    }
    /// ahead: how far the hand is from the seam, in points.
    static func step(_ ahead: CGFloat, paged: Bool, _ now: Double) {
        if paged { one.append(now) } else { apart += 1 }
        Self.ahead.append(abs(ahead))
    }
    static func end() {
        defer { (one, apart, ahead) = ([], 0, []) }
        let seen = widths.sorted { $0.key < $1.key }.map { "window \($0.key) showed \($0.value.n)" }
        widths = [:]
        let (n, sum, most, from) = lock.withLock {
            defer { (Self.from, Self.last) = (0, 0) }
            return (Self.n, Self.sum, Self.most, Self.from)
        }
        guard n > 0, from > 0, hooks || Perf.on else { return }
        func part(_ v: [Double], _ p: Double) -> Double { v.isEmpty ? 0 : v.sorted()[Int(Double(v.count - 1) * p)] }
        func middle(_ v: [Double]) -> Double { part(v, 0.5) }
        let gaps = zip(one.dropFirst(), one).map { ($0 - $1) * 1000 }.filter { $0 < 200 }  // not the hand's own rests
        log(
            String(
                format: "split: the seam moved for %.2f s, the browsers took %d sizes, %.1f ms each, %.1f at most; ",
                CACurrentMediaTime() - from, n, sum / Double(n) * 1000, most * 1000) + seen.joined(separator: ", ")
                + String(
                    format: "; %d steps, %.0f ms apart in the middle, 95%% under %.0f, %d without the pages; "
                        + "%d behind your hand for a page, %.0f points at most", one.count, middle(gaps),
                    part(gaps, 0.95), apart, ahead.filter { $0 > 1.5 }.count, ahead.max() ?? 0))
    }
}

private final class SplitLookupEntry {
    weak var owner: CanvasView?
    var splits: [SplitPair] = []
    var byTile: [CGWindowID: Int] = [:]
    var linkedScroll = false
    var forwardingScroll = false
    var scrollRemainder: CGFloat = 0
    var onLinkedScrollForwarded: ((CGWindowID, CGFloat) -> Void)?
    init(owner: CanvasView) { self.owner = owner }
}
private var splitLookupCache: [ObjectIdentifier: SplitLookupEntry] = [:]

private func splitLookupEntry(for view: CanvasView) -> SplitLookupEntry {
    let key = ObjectIdentifier(view)
    if let hit = splitLookupCache[key], hit.owner === view { return hit }
    splitLookupCache = splitLookupCache.filter { $0.value.owner != nil }
    let fresh = SplitLookupEntry(owner: view)
    splitLookupCache[key] = fresh
    return fresh
}

/// Lightweight value snapshot used to select a Split-with-Last partner without touching live AppKit state.
struct SplitCandidate: Equatable {
    let id: CGWindowID
    let closing: Bool
    let concealed: Bool
    let hasWindow: Bool
    let used: Double
    let inSameSplit: Bool
}

/// Pure selector for One-Tap Split-with-Last (`⌃⌥⇧D`). Picks the most recently focused eligible tile from
/// `history` (falling back to highest `used` timestamp if history has no eligible match).
func pickLastSplitPartner(
    current: CGWindowID?,
    history: [CGWindowID],
    tiles: [SplitCandidate]
) -> CGWindowID? {
    var eligibleByID: [CGWindowID: SplitCandidate] = [:]
    eligibleByID.reserveCapacity(tiles.count)
    for t in tiles {
        guard t.id != current, !t.closing, !t.concealed, t.hasWindow, !t.inSameSplit else { continue }
        eligibleByID[t.id] = t
    }
    guard !eligibleByID.isEmpty else { return nil }
    for id in history.reversed() where eligibleByID[id] != nil {
        return id
    }
    return eligibleByID.values.min { a, b in
        a.used != b.used ? a.used > b.used : a.id < b.id
    }?.id
}

extension CanvasView {
    /// Whether proportional linked scrolling is active for the open split pair.
    var linkedScrollEnabled: Bool {
        get { splitLookupEntry(for: self).linkedScroll }
        set {
            splitLookupEntry(for: self).linkedScroll = newValue
            splitSeam?.setLinkedScroll(newValue)
        }
    }

    #if HOOKS
        func setLinkedScrollHook(_ hook: ((CGWindowID, CGFloat) -> Void)?) {
            splitLookupEntry(for: self).onLinkedScrollForwarded = hook
        }
    #endif

    /// Scales a scroll delta proportionally between two split panes of differing heights.
    static func scaledLinkedScrollDelta(deltaY: CGFloat, fromHeight: CGFloat, toHeight: CGFloat) -> CGFloat {
        guard deltaY.isFinite, fromHeight.isFinite, toHeight.isFinite, fromHeight > 0, toHeight > 0 else {
            return 0
        }
        return (deltaY * (toHeight / fromHeight))
    }

    /// Toggles linked scrolling (`⌃⌥⇧L`) for the open split pair with haptic + VoiceOver feedback.
    @discardableResult
    func toggleLinkedScroll() -> Bool {
        let next = !linkedScrollEnabled
        linkedScrollEnabled = next
        haptic(.change)
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [
                .announcement: next ? "Linked scroll on" : "Linked scroll off",
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        return next
    }

    /// Magic tag stamped on synthetic linked-scroll CGEvents so `activeInputMonitors` ignores echoes.
    static let linkedScrollEventTag: Int64 = 0x4348_4B53  // "CHKS"

    /// Reloads both panes of the open split (`⌃⌥⇧R`) in any browser using standard `⌘R` posted off-main.
    /// Raises each pane's AX window before posting `⌘R` (sequenced on same-PID splits so both panes reload).
    func reloadBothSplitPanes() {
        guard let p = splitPair ?? aimedSplit else { return }
        let targets = [tiles[p.left], tiles[p.right]].compactMap { $0 }.filter { !isConcealed($0) }
        haptic(.press)
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [
                .announcement: "Reloading both windows",
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        let jobs: [(pid: pid_t, ax: AXUIElement?)] = targets.compactMap { t in
            guard let pid = t.pid else { return nil }
            return (pid, t.ax)
        }
        guard !jobs.isEmpty else { return }
        let samePID = jobs.count > 1 && jobs[0].pid == jobs[1].pid
        let activeAX = inside?.ax
        axQueue.async {
            for (idx, job) in jobs.enumerated() {
                if let ax = job.ax {
                    AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
                    AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                    if samePID { Thread.sleep(forTimeInterval: 0.04) }
                }
                if let down = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: true),
                    let up = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: false)
                {
                    down.flags = .maskCommand
                    up.flags = .maskCommand
                    down.postToPid(job.pid)
                    up.postToPid(job.pid)
                }
                if samePID && idx == 0 { Thread.sleep(forTimeInterval: 0.06) }
            }
            // Restore originally focused pane as main window when same-PID split finished reloading both.
            if samePID, let activeAX {
                Thread.sleep(forTimeInterval: 0.04)
                AXUIElementSetAttributeValue(activeAX, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(activeAX, kAXRaiseAction as CFString)
            }
        }
    }

    /// Forwards a vertical scroll delta proportionally to the twin split pane, guarded against re-entrancy loops.
    @discardableResult
    func forwardLinkedScroll(deltaY: CGFloat, from source: Tile, precise: Bool = true) -> CGFloat {
        let entry = splitLookupEntry(for: self)
        guard entry.linkedScroll, !entry.forwardingScroll else { return 0 }
        guard let pair = splitPair ?? split(of: source), pair.has(source.id) else { return 0 }
        let twinID = pair.left == source.id ? pair.right : pair.left
        guard let twin = tiles[twinID], !isConcealed(twin) else { return 0 }
        let fromH = (source.want ?? source.size).height
        let toH = (twin.want ?? twin.size).height
        let scaled = Self.scaledLinkedScrollDelta(deltaY: deltaY, fromHeight: fromH, toHeight: toH)
        guard scaled != 0 else { return 0 }
        entry.forwardingScroll = true
        defer { entry.forwardingScroll = false }
        if let hook = entry.onLinkedScrollForwarded {
            hook(twin.id, scaled)
        } else if let pid = twin.pid {
            let whole: Int32
            if precise {
                entry.scrollRemainder += scaled
                whole = Int32(entry.scrollRemainder.rounded(.towardZero))
                guard whole != 0 else { return scaled }
                entry.scrollRemainder -= CGFloat(whole)
            } else {
                whole = Int32(scaled > 0 ? max(1, scaled.rounded()) : min(-1, scaled.rounded()))
            }
            if let ev = CGEvent(
                scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 1,
                wheel1: whole, wheel2: 0, wheel3: 0)
            {
                if let dest = place(twin), dest.width > 0, dest.height > 0 {
                    ev.location = CGPoint(x: dest.midX, y: dest.midY)
                }
                ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
                ev.setIntegerValueField(.eventSourceUserData, value: Self.linkedScrollEventTag)
                ev.postToPid(pid)
            }
        }
        return scaled
    }

    private func splitIndex(for id: CGWindowID) -> Int? {
        guard !splits.isEmpty else { return nil }
        let entry = splitLookupEntry(for: self)
        if entry.splits != splits {
            entry.splits = splits
            var map: [CGWindowID: Int] = Dictionary(minimumCapacity: splits.count * 2)
            for (i, p) in splits.enumerated() {
                map[p.left] = i
                map[p.right] = i
            }
            entry.byTile = map
        }
        return entry.byTile[id]
    }

    // MARK: what is a split
    /// The split t is a half of, open or on the canvas: while its two windows are a stack of their own. O(1) lookup.
    func split(of t: Tile) -> SplitPair? {
        guard let idx = splitIndex(for: t.id), idx < splits.count else { return nil }
        let p = splits[idx]
        guard tiles[p.left] != nil, tiles[p.right] != nil else { return nil }
        if pileLookup.isEmpty, !piles.isEmpty { rebuildPileLookup() }
        guard let info = pileLookup[p.left], info.depth == 0, info.pile < piles.count,
            piles[info.pile].count == 2, piles[info.pile][0] == p.left, piles[info.pile][1] == p.right
        else { return nil }
        return p
    }
    /// t is a half of the split that is open.
    func inSplit(_ t: Tile) -> Bool { splitPair?.has(t.id) == true }
    /// A card you do not see whole: under the top of a stack. The right half of a split is not.
    func isHiddenCard(_ t: Tile) -> Bool { isUnder(t) && split(of: t) == nil }

    /// The halves' sizes with the split open. Always uses `focusSize` so notched MacBooks clamp height to
    /// `CanvasView.tileSize` instead of asking browsers for the notch row and leaving black bars.
    func halves(_ r: SplitRatio) -> (left: CGSize, right: CGSize) {
        let s = focusSize
        let w = max(200, s.width)
        let h = max(200, s.height)
        // browsers stop at about 500 points: on a small screen the narrow half takes that much, up to an even split
        let all = w - SplitSeamView.seamWidth
        let least = leastHalf(all)
        let l = min(max((all * r.rawValue).rounded(), least), all - least)
        return (CGSize(width: l, height: h), CGSize(width: all - l, height: h))
    }
    private func leastHalf(_ all: CGFloat) -> CGFloat { min(500, (all / 2).rounded()) }
    /// Where the right half's middle is, for a left half at `left` shown at `zoom`: beside it, tops in line.
    private func beside(_ left: CGPoint, _ l: CGSize, _ r: CGSize, zoom: CGFloat) -> CGPoint {
        CGPoint(
            x: left.x + (l.width / 2 + SplitSeamView.seamWidth + r.width / 2) * zoom,
            y: left.y + (l.height - r.height) / 2 * zoom)
    }
    /// The right half's middle and scale, from where the left one lies now (pileLook).
    func besideLeft(_ p: SplitPair) -> (at: CGPoint, zoom: CGFloat)? {
        guard let l = tiles[p.left], let r = tiles[p.right] else { return nil }
        return (beside(l.layer.position, l.want ?? l.size, r.want ?? r.size, zoom: l.zoom), l.zoom)
    }
    /// What a window takes on the canvas: a split all of it, anything else its own frame.
    func block(_ t: Tile) -> CGRect {
        guard let p = split(of: t), let l = tiles[p.left], let r = tiles[p.right], let at = besideLeft(p)?.at else {
            return t.layer.frame
        }
        let frame = { (c: CGPoint, s: CGSize) in
            CGRect(
                x: c.x - s.width * l.zoom / 2, y: c.y - s.height * l.zoom / 2, width: s.width * l.zoom,
                height: s.height * l.zoom)
        }
        return frame(l.layer.position, l.want ?? l.size).union(frame(at, r.want ?? r.size))
    }
    /// The left half's middle for a split whose middle is `mid`.
    func leftSpot(_ p: SplitPair, mid: CGPoint, zoom: CGFloat) -> CGPoint {
        guard let l = tiles[p.left].map({ $0.want ?? $0.size }), let r = tiles[p.right].map({ $0.want ?? $0.size })
        else { return mid }
        return CGPoint(
            x: mid.x - (SplitSeamView.seamWidth + r.width) / 2 * zoom, y: mid.y + max(0, r.height - l.height) / 2 * zoom
        )
    }

    /// A half's place on the canvas while the split is open, for what is kept and for undo (centres).
    func restSpot(_ t: Tile) -> CGPoint? {
        guard splitSeam != nil, let p = splitPair, p.has(t.id), let l = tiles[p.left], let r = tiles[p.right] else {
            return nil
        }
        let left = leftSpot(p, mid: splitState.mid, zoom: splitState.zoom)
        return t === l ? left : beside(left, l.want ?? l.size, r.want ?? r.size, zoom: splitState.zoom)
    }

    // MARK: made and undone
    /// The splits as they should be: one whose windows are no stack of their own is over. A window that is in a split no
    /// more gets the size it had before, one that is new in it the size of a half.
    func setSplits(_ new: [SplitPair]) {
        let old = splits
        splits = new.filter { piles.contains($0.pile) }
        guard splits != old else { return }
        for p in old where !splits.contains(where: p.same) {
            for id in p.pile {
                guard let t = tiles[id], split(of: t) == nil else { continue }
                fitted[id] = nil
                if full?.id == id {
                    full?.was = p.was(id)
                } else {
                    setSize(t, zoom: p.zoom(id), centre: t.layer.position)
                    sizeLanded(t, p.was(id), immediate: true)
                }
            }
        }
        for p in splits where !old.contains(p) { askHalves(p) }
    }
    func askHalves(_ p: SplitPair) {
        let s = halves(p.ratio)
        if let l = tiles[p.left], l.want != s.left { sizeLanded(l, s.left, immediate: true) }
        if let r = tiles[p.right], r.want != s.right { sizeLanded(r, s.right, immediate: true) }
    }
    /// The size and the scale that are t's own, not those of a half. Not split(of:): a half you just pulled out, or whose
    /// other one left a moment ago, is in no stack any more and has still the size of a half.
    func unsplit(_ t: Tile) -> (size: CGSize, zoom: CGFloat) {
        let p = splits.first { $0.has(t.id) }
        return (p?.was(t.id) ?? sizeKept(t), p?.zoom(t.id) ?? ownZoom(t))
    }
    func newPair(_ l: Tile, _ r: Tile, _ ratio: SplitRatio) -> SplitPair {
        let (a, b) = (unsplit(l), unsplit(r))
        return SplitPair(
            left: l.id, right: r.id, leftWas: a.size, rightWas: b.size, leftZoom: a.zoom, rightZoom: b.zoom,
            ratio: ratio)
    }
    /// An open split, a window in focus and an open stack are passing looks: they end before the canvas changes.
    func endLooks() {
        if splitPair != nil { endSplitPair(animated: false) }
        endFull()
        gather(follow: false)
    }
    /// A closed split larger than your screen gets this screen's halves: it came from a larger one and lay over its
    /// neighbours. On a larger screen it keeps its size until you open it, for the same reason.
    func fitHalves() {
        guard !places.isEmpty else { return }
        let s = focusSize
        for p in splits where splitPair?.same(p) != true {
            guard let l = tiles[p.left].map(sizeKept), let r = tiles[p.right].map(sizeKept) else { continue }
            if l.width + SplitSeamView.seamWidth + r.width > s.width + 2 || max(l.height, r.height) > s.height + 2 {
                askHalves(p)
            }
        }
    }
    /// Detaches the active split seam while caching the view instance so subsequent split opens skip reallocating
    /// its buttons, SF Symbols, and tracking areas.
    func detachSplitSeam() {
        guard let seam = splitSeam else { return }
        seam.resetForReuse()
        seam.removeFromSuperview()
        splitSeam = nil
    }
    /// a and b become a split on the canvas, a on the left, around `mid` or the nearest free spot. before, was: the
    /// places and the stacks from before the drag that did it. out: the window that a leaves or b takes the place of in a
    /// split that stays where it is, and where it goes (exchange).
    @discardableResult func makeSplit(
        _ a: Tile, _ b: Tile, _ ratio: SplitRatio = .even, mid: CGPoint, zoom z: CGFloat? = nil,
        before: [CGWindowID: CGPoint]? = nil, was: [[CGWindowID]]? = nil,
        out: (tile: Tile, at: CGPoint, zoom: CGFloat)? = nil
    ) -> SplitPair? {
        guard a !== b, free(.arrange), free(.sizes) else { return nil }
        guard page == nil else {
            showToast(Copy.Toast.pageStays)
            return nil
        }
        endLooks()
        let (at, p0, s0, z0) = (before ?? centres(), was ?? piles, splits, zooms())
        let pair = newPair(a, b, ratio)
        let zoom = z ?? ownZoom(a)
        (fitted[a.id], fitted[b.id]) = (nil, nil)
        piles = without(piles, [a.id, b.id]) + [pair.pile]
        setSplits(splits + [pair])
        let s = halves(ratio)
        let r = splitRoom(a, b, ratio, mid: mid, zoom: zoom)
        let spot = leftSpot(pair, mid: out == nil ? CGPoint(x: r.midX, y: r.midY) : mid, zoom: zoom)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let out { setSize(out.tile, zoom: out.zoom, centre: out.at) }
        seatHalf(a, spot, zoom, s.left)
        if let r = besideLeft(pair) { seatHalf(b, r.at, zoom, s.right) }
        CATransaction.commit()
        // each on a place of its own: a half under the other one is not painted by its browser, and kept its old layout
        if let moved = separateSplitSlots(a, b), moved.staged {
            moved.staged = false
            stageIt(moved)
        }
        raise(a)
        settlePiles(Tokens.pileStack)
        layoutZones()
        undoPiles(out == nil ? "Split" : "Swap", p0, at, s0, z0)
        savePlaces()
        log("split: made of \(a.id) | \(b.id) ratio=\(ratio.label)")
        return pair
    }
    /// What a split of a and b takes on the canvas: around `mid`, or the nearest spot with no other window.
    func splitRoom(_ a: Tile, _ b: Tile, _ ratio: SplitRatio = .even, mid: CGPoint, zoom: CGFloat) -> CGRect {
        let s = halves(ratio)
        let size = CGSize(
            width: (s.left.width + SplitSeamView.seamWidth + s.right.width) * zoom, height: s.left.height * zoom)
        let mine = drag.map { g in [g.tile] + g.mates.map(\.0) } ?? []
        let others = (Array(tiles.values) + loaders).filter { t in
            t !== a && t !== b && !mine.contains { $0 === t }
        }
        let c = freeSpot(near: mid, clearOf: others.map(\.layer.frame), size: size)
        return CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
    }
    /// A half goes to its place on the stack's spring, in its new shape at once: the part of its picture that fits.
    private func seatHalf(_ t: Tile, _ c: CGPoint, _ zoom: CGFloat, _ size: CGSize) {
        let from = t.layer.position
        setSize(t, zoom: zoom, centre: c, moving: true)
        springMove(t, by: CGPoint(x: from.x - t.layer.position.x, y: from.y - t.layer.position.y), Tokens.pileStack)
        holdPart(t, size)
    }
    /// Non-overlapping side-by-side stage rects for an open split sharing a single hidden-display place.
    static func splitSinglePlaceRects(
        place: CGRect, leftSize: CGSize, rightSize: CGSize, seam: CGFloat = SplitSeamView.seamWidth
    ) -> (left: CGRect, right: CGRect) {
        let left = CGRect(origin: place.origin, size: leftSize)
        let right = CGRect(
            origin: CGPoint(x: place.minX + leftSize.width + seam, y: place.minY),
            size: rightSize)
        return (left, right)
    }
    /// Stage rect for one half of `sp` when only a single hidden-display place is available.
    func splitSinglePlaceRect(for t: Tile, in sp: SplitPair, place: CGRect) -> CGRect {
        let leftSize = tiles[sp.left].map { $0.want ?? $0.size } ?? halves(sp.ratio).left
        let rects = Self.splitSinglePlaceRects(place: place, leftSize: leftSize, rightSize: t.size)
        return t.id == sp.left ? CGRect(origin: rects.left.origin, size: t.size) : rects.right
    }
    /// Moves one half of an open split off a shared stage slot onto the least-crowded non-pinned alternate slot.
    /// Returns the moved tile when its slot changed.
    @discardableResult
    func separateSplitSlots(_ a: Tile, _ b: Tile) -> Tile? {
        let n = places.count
        guard n >= 2, samePlace(a, b) else { return nil }
        let (move, keep) = isPinnedLive(b) ? (a, b) : (b, a)
        let pins = Set(pinnedLive.compactMap { tiles[$0].map { $0.slot % n } })
        let use = Dictionary(grouping: tiles.values.filter { $0 !== move }, by: { $0.slot % n }).mapValues(\.count)
        let next =
            (0..<n).filter { $0 != keep.slot % n }.min {
                (pins.contains($0) ? 1 : 0, use[$0] ?? 0) < (pins.contains($1) ? 1 : 0, use[$1] ?? 0)
            } ?? move.slot
        guard next != move.slot else { return nil }
        move.slot = next
        return move
    }
    /// Both halves live: each has its own non-overlapping rect on the hidden display and keeps stage-part capture.
    /// When `places.count == 1` (after narrowStage or Live Windows = 1), both halves sit side-by-side inside
    /// `places[0]` so neither occludes the other and Split Focus opens immediately without a display swap.
    func liveHalves(_ a: Tile, _ b: Tile) {
        guard !places.isEmpty else { return }
        if places.count == 1 {
            for u in tiles.values where u !== a && u !== b && samePlace(u, a) { u.region = nil }
            for t in [a, b] {
                t.slot = 0
                let dest = place(t)
                let moved = t.region?.origin != dest?.origin
                if t.staged { t.region = dest }
                if t.staged, page?.id != t.id, moved, t.ax != nil {
                    t.staged = false
                    stageIt(t)
                }
            }
            streamsCheckDue = true
            return
        }
        if let moved = separateSplitSlots(a, b), moved.staged, page?.id != moved.id {
            moved.staged = false
            stageIt(moved)
        }
        for t in [a, b] where t.staged {
            for u in tiles.values where u !== t && samePlace(u, t) { u.region = nil }
            t.region = place(t)
        }
        streamsCheckDue = true
    }

    // MARK: open and closed
    /// The two windows a split is made of: the two you selected, else the top two of the stack you work in, else the
    /// window you work in and the one before it.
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
    /// With a single hidden-display place (after a page's full screen narrowed the stage, or with Live Windows = 1),
    /// both halves sit side-by-side non-overlapping inside `places[0]` while `setLive()` lazily restores 2 overview
    /// slots at rest without blocking Split Focus.
    func splitHasRoom() -> Bool {
        guard !places.isEmpty else {
            showToast(Copy.Toast.stillOpening)
            return false
        }
        if places.count == 1, stageNarrow { setLive() }
        return true
    }
    /// Open Split (`⌃⌥D`): the split you point at or work in opens, or a new one is made and opens. Again: out.
    func focusSplitPair(_ ratio: SplitRatio = .even) {
        if splitPair != nil { return endSplitPair() }
        if let t = chosen.isEmpty ? aimed : pickedStack, let p = split(of: t) { return openSplit(p, on: t) }
        guard let (a, b) = resolveSplitCandidates() else {
            return showToast(Copy.Toast.splitNeedsWindows)
        }
        guard page == nil else { return showToast(Copy.Toast.pageStays) }
        guard splitHasRoom() else { return }
        if let p = makeSplit(a, b, ratio, mid: a.layer.position) { openSplit(p, on: a) }
    }
    /// One-Tap Split-with-Last (`⌃⌥⇧D`): exits cleanly if inside a split, else immediately pairs `current`
    /// (`inside ?? pointed() ?? focus`) with the most recently focused eligible tile into a 50/50 Split.
    func toggleSplitWithLast() {
        if splitPair != nil {
            endSplitPair()
            if isVoiceOverEnabledCached(), let target = window ?? NSApp {
                NSAccessibility.post(
                    element: target, notification: .announcementRequested,
                    userInfo: [
                        .announcement: "Exited split",
                        .priority: NSAccessibilityPriorityLevel.high.rawValue,
                    ])
            }
            return
        }
        let eligible: (Tile) -> Bool = { t in
            !t.closing && !self.isConcealed(t) && t.window != nil && t.paused != .minimized
        }
        let preferred = [inside, pointed(), focus].compactMap { $0 }.first(where: eligible)
        let current = preferred ?? ordered.filter(eligible).max(by: { $0.used < $1.used })
        guard let current else {
            showToast(Copy.Toast.splitLastNeedsWindow)
            return
        }
        let currentSplit = split(of: current)
        let candidates = ordered.map { t in
            SplitCandidate(
                id: t.id,
                closing: t.closing,
                concealed: isConcealed(t),
                hasWindow: t.window != nil && t.paused != .minimized,
                used: t.used,
                inSameSplit: currentSplit?.has(t.id) == true)
        }
        guard let partnerID = pickLastSplitPartner(current: current.id, history: history.list, tiles: candidates),
            let partner = tiles[partnerID]
        else {
            if let currentSplit {
                openSplit(currentSplit, on: current)
            } else {
                showToast(Copy.Toast.splitLastNeedsWindow)
            }
            return
        }
        guard page == nil else {
            showToast(Copy.Toast.pageStays)
            return
        }
        guard splitHasRoom() else { return }
        leaveTile()
        if let p = makeSplit(current, partner, .even, mid: current.layer.position) {
            openSplit(p, on: current)
            if isVoiceOverEnabledCached(), let target = window ?? NSApp {
                NSAccessibility.post(
                    element: target, notification: .announcementRequested,
                    userInfo: [
                        .announcement: "Split with \(baseName(partner))",
                        .priority: NSAccessibilityPriorityLevel.high.rawValue,
                    ])
            }
        }
    }
    /// The view flies to a split on the canvas, and its halves fill the screen. t: the half that gets the keyboard.
    func openSplit(_ p: SplitPair, on t: Tile) {
        guard let a = tiles[p.left], let b = tiles[p.right] else { return }
        guard page == nil else { return showToast(Copy.Toast.pageStays) }
        guard splitHasRoom() else { return }
        guard inLockedView(a) || inLockedView(b) else { return lockedTry(.pan) }
        if inSplit(t) {
            focusOn(t)
            focus = t
            return
        }
        if splitPair != nil { endSplitPair(stay: true) }
        endRename(commit: true)
        hideNearShade()
        let home = lookout ?? fan?.from ?? fly?.to ?? steering?.to ?? cam
        endFull(skipNearShade: true)
        gather(follow: false)
        choose([])
        leaveTile()
        haptic(.change)
        splitState.gen += 1
        let gen = splitState.gen
        let preMid: CGPoint = {
            let r = block(a)
            return CGPoint(x: r.midX, y: r.midY)
        }()
        (splitState.from, splitState.zoom) = (home, a.zoom)
        askHalves(p)  // your screen may have another size than when it was last open
        // Re-center the pair around `preMid` after `askHalves(p)` updates `want` so `splitState.mid`, `splitView(a)`,
        // and `endSplitPair` share exact geometry with zero landing jump.
        let newLeft = leftSpot(p, mid: preMid, zoom: a.zoom)
        if hypot(newLeft.x - a.layer.position.x, newLeft.y - a.layer.position.y) > 0.5 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            setSize(a, zoom: a.zoom, centre: newLeft)
            if let rPos = besideLeft(p) { setSize(b, zoom: rPos.zoom, centre: rPos.at) }
            CATransaction.commit()
        }
        let r = block(a)
        splitState.mid = CGPoint(x: r.midX, y: r.midY)
        // Hide Overview strips/shadows immediately and pre-size concealed halves to their target split ratio so
        // `openSplit`'s camera flight lands pixel-for-pixel onto `layoutSplitPair` with zero background gap or snap.
        let halfSizes = halves(p.ratio)
        let preLeftCenter = leftSpot(p, mid: splitState.mid, zoom: a.zoom)
        let preRightCenter = beside(preLeftCenter, halfSizes.left, halfSizes.right, zoom: a.zoom)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (u, targetSize, center) in [(a, halfSizes.left, preLeftCenter), (b, halfSizes.right, preRightCenter)] {
            u.strip.isHidden = true
            u.shadow.isHidden = true
            if isConcealed(u) || u.paused == .concealed {
                let scaled = CGSize(
                    width: (targetSize.width * u.zoom).rounded(), height: (targetSize.height * u.zoom).rounded())
                u.layer.bounds = CGRect(origin: .zero, size: scaled)
                u.layer.position = CGPoint(x: center.x.rounded(), y: center.y.rounded())
                u.layer.cornerRadius = Chrome.radius * u.zoom
                for l in u.layer.sublayers ?? [] { l.frame = u.layer.bounds }
                fitSneak(u)
                u.frost?.fit(u.layer.bounds, zoom: u.zoom)
            }
        }
        CATransaction.commit()
        let other = t === a ? b : a
        // on top at its place, before the other half takes the keyboard: a browser keeps one front window for both
        if let ax = other.ax { focusQueue.async { AXUIElementPerformAction(ax, kAXRaiseAction as CFString) } }
        glide(to: splitView(a), deferLOD: true)
        splitPair = p  // after its own flight: any later one ends it (glide)
        liveHalves(a, b)
        lookout = home  // a tap goes back to the view you came from
        focusOn(t)
        focus = t  // also while its window is not at its place yet
        layoutRing()
        if !t.staged || t.ax == nil || t.app == nil {
            pausedLooks()
            fadeBars()
            updateLOD(force: true)
        }
        enqueueOnLanded { [weak self] in
            // the pair as it is now: you may have swapped it on the way
            guard let self, self.splitState.gen == gen, let p = self.splitPair else { return }
            self.layoutSplitPair(p, animated: false, enterSolid: true)
            self.fadeBars()
        }
        log("split: enter \(p.left) | \(p.right) ratio=\(p.ratio.label)")
    }
    /// The view a split fills, from where its left half lies now, at the scale it has.
    private func splitView(_ left: Tile) -> Camera {
        let r = block(left)
        let k = reach / left.zoom
        let m = splitRim
        return Camera(scale: k, offset: CGPoint(x: m.x - r.minX * k, y: m.y - r.minY * k))
    }
    /// The room left and below an open split where `reach` ends before it fills the screen: a very wide one.
    private var splitRim: CGPoint {
        let (k, s) = (reach, focusSize)
        return k == 1 ? .zero : CGPoint(x: (bounds.width - s.width * k) / 2, y: (bounds.height - s.height * k) / 2)
    }
    /// Analytical spring driving both split panes and the center seam on a single 120 Hz clock with zero gap.
    struct SplitGlide {
        var x: CGFloat
        var velocity: CGFloat
        var targetX: CGFloat
        var leftOrigin: CGPoint
        var totalW: CGFloat
        var height: CGFloat
        var k: CGFloat
        var rimX: CGFloat
        var leftID: CGWindowID
        var rightID: CGWindowID
        var response: Double
        var damping: Double
        var lastAt: Double

        mutating func step(dt rawDT: Double) -> Bool {
            let dt = min(max(rawDT, 1.0 / 240.0), 1.0 / 20.0)
            let w = 2 * Double.pi / max(response, 0.05)
            let dx = Double(x - targetX)
            let v0 = Double(velocity)
            let nextX: Double
            let nextV: Double
            if damping >= 0.999 {
                let e = exp(-w * dt)
                let b = v0 + w * dx
                nextX = Double(targetX) + (dx + b * dt) * e
                nextV = (v0 - w * b * dt) * e
            } else {
                let wd = w * sqrt(max(1 - damping * damping, 1e-6))
                let e = exp(-damping * w * dt)
                let c = (v0 + damping * w * dx) / wd
                nextX = Double(targetX) + e * (dx * cos(wd * dt) + c * sin(wd * dt))
                nextV = e * (v0 * cos(wd * dt) - (damping * w * c + wd * dx) * sin(wd * dt))
            }
            if abs(nextX - Double(targetX)) < 0.25 && abs(nextV) < 4.0 {
                x = targetX
                velocity = 0
                return true
            }
            x = CGFloat(nextX)
            velocity = CGFloat(nextV)
            return false
        }

        static func paneRects(
            x: CGFloat, leftOrigin: CGPoint, totalW: CGFloat, height: CGFloat,
            seamWidth: CGFloat = SplitSeamView.seamWidth
        ) -> (left: CGRect, right: CGRect, seamCenterX: CGFloat) {
            let leftW = min(max(1, (x - seamWidth / 2).rounded()), max(1, totalW - seamWidth - 1))
            let rightW = max(1, totalW - seamWidth - leftW)
            let left = CGRect(x: leftOrigin.x, y: leftOrigin.y, width: leftW, height: height)
            let right = CGRect(x: leftOrigin.x + leftW + seamWidth, y: leftOrigin.y, width: rightW, height: height)
            return (left, right, leftW + seamWidth / 2)
        }

        static func rubberBand(
            _ value: CGFloat, min lo: CGFloat, max hi: CGFloat, span: CGFloat, constant: CGFloat = 0.35
        ) -> CGFloat {
            let safeSpan = max(span, 1)
            if value < lo {
                let over = lo - value
                return lo - (over * safeSpan * constant) / (safeSpan + constant * over)
            }
            if value > hi {
                let over = value - hi
                return hi + (over * safeSpan * constant) / (safeSpan + constant * over)
            }
            return value
        }

        static func project(x: CGFloat, velocity: CGFloat, decelerationRate: CGFloat = 0.992) -> CGFloat {
            x + (velocity / 1000) * decelerationRate / (1 - decelerationRate)
        }

        static func nearestRatio(
            forX x: CGFloat, wideRightX: CGFloat, evenX: CGFloat, wideLeftX: CGFloat
        ) -> SplitRatio {
            let candidates: [(SplitRatio, CGFloat)] = [
                (.wideRight, abs(x - wideRightX)),
                (.even, abs(x - evenX)),
                (.wideLeft, abs(x - wideLeftX)),
            ]
            return candidates.min(by: { $0.1 < $1.1 })?.0 ?? .even
        }
    }

    /// A half shows its picture as large as it is, from the top left. What is past the half is cut off. Where the browser
    /// has not drawn yet, a column near the picture's right edge fills the gap, and the edge itself stays at the edge: a
    /// page goes on in its own colour. Never scaled: a page that grows and shrinks under the hand looks like a photo.
    /// right: the right half while the seam moves. It lies still at the right of the screen, and the seam slides over its left.
    func halfPart(_ pic: (rect: CGRect, size: CGSize), into box: CGSize, right: Bool = false) -> (
        rect: CGRect, center: CGRect, scale: CGFloat
    ) {
        let k = pic.size.height / max(box.height, 1)  // pixels a point
        let share = box.width * k / max(pic.size.width, 1)
        guard share > 1.001, pic.size.width > 64 else {
            let w = min(share, 1)
            return (part(pic.rect, CGRect(x: right ? 1 - w : 0, y: 0, width: w, height: 1)), Tile.unitRect, k)
        }
        return (pic.rect, CGRect(x: 1 - 24 / pic.size.width, y: 0, width: 1 / pic.size.width, height: 1), k)
    }

    private func splitRatioCenterX(_ ratio: SplitRatio) -> CGFloat {
        halves(ratio).left.width + SplitSeamView.seamWidth / 2
    }

    func isSplitGliding(_ t: Tile) -> Bool {
        (splitState.glide != nil || splitState.draggingSeam || splitState.join != nil) && inSplit(t)
    }

    /// Applies exact coupled geometry to both split panes and the center seam inside a single disabled-action commit.
    func applySplitGeometry(
        x: CGFloat, left lt: Tile, right rt: Tile, leftOrigin: CGPoint, totalW: CGFloat, height: CGFloat,
        k: CGFloat, rimX: CGFloat, updateSeamTracking: Bool
    ) {
        let g = SplitGlide.paneRects(x: x, leftOrigin: leftOrigin, totalW: totalW, height: height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (t, rect) in [(lt, g.left), (rt, g.right)] {
            t.layer.removeAnimation(forKey: "morphSize")
            t.layer.removeAnimation(forKey: "morphIn")
            t.layer.removeAnimation(forKey: "position")
            t.layer.removeAnimation(forKey: "bounds.size")
            t.shadow.removeAnimation(forKey: "morphSize")
            if !CATransform3DEqualToTransform(t.layer.transform, CATransform3DIdentity) {
                t.layer.transform = CATransform3DIdentity
            }
            if directTile === t { endDirect(keep: false) }
            t.layer.bounds = CGRect(origin: .zero, size: rect.size)
            t.layer.position = CGPoint(x: rect.midX, y: rect.midY)
            t.layer.cornerRadius = Chrome.radius * t.zoom
            for l in t.layer.sublayers ?? [] { l.frame = t.layer.bounds }
            fitSneak(t)
            t.frost?.fit(t.layer.bounds, zoom: t.zoom)
            if isWaking(t) { fitWakeLine(t) }
            if let pic = pictureWhole(t.layer.contents, t) {
                let h = halfPart(pic, into: rect.size, right: t === rt && t.room != nil)
                t.layer.contentsScale = h.scale
                t.cut(to: h.rect, center: h.center)
            }
        }
        if let seam = splitSeam {
            seam.setOriginX((rimX + g.seamCenterX * k - SplitSeamView.viewWidth / 2).rounded())
            if updateSeamTracking { seam.updateTrackingAreas() }
        }
        layoutRing()
        CATransaction.commit()
    }

    /// The seam in your hand, or on its way, is at x. The browser whose half grows is asked for the width it will have when the
    /// picture comes, or for the last one at once (toward); the other one for the width of now. exact: it comes to rest there.
    func followSeam(
        _ x: CGFloat, exact: Bool = false, toward end: CGFloat? = nil, now: Double = CACurrentMediaTime()
    ) {
        guard splitState.join != nil, let p = splitPair, let lt = tiles[p.left], let rt = tiles[p.right] else { return }
        let g = seamTrack(p)
        func within(_ x: CGFloat) -> CGFloat { min(max(x, g.ends.lowerBound), g.ends.upperBound) }
        let x = within(x)  // no browser gets narrower for you
        splitState.join?.hand = x
        let ahead = splitState.lead.at(x, now)
        let to = within(exact ? x : end ?? x + ahead)
        let halves = [max(x, to), min(x, to)].map {
            SplitGlide.paneRects(x: $0, leftOrigin: g.left, totalW: g.w, height: g.h)
        }
        SeamPace.ask(
            [(lt, halves[0].left.size), (rt, halves[1].right.size)].compactMap { t, size in
                guard t.room != nil, let ax = t.ax else { return nil }
                return SeamPace.Order(id: t.id, width: size.width, queue: Self.pidAXQueue(for: t.pid ?? 0)) {
                    axSet(ax, size: size)
                }
            })
    }

    /// The seam moves and this half's browser has drawn: its picture is shown at once, unless your hand turned and the half
    /// is wider than it by now. True: nothing else is to be done with it.
    func showHalf(_ t: Tile, _ surface: IOSurface, _ buffer: CMSampleBuffer?) -> Bool {
        guard let j = splitState.join, t.room != nil, let whole = pictureWhole(surface, t) else { return false }
        let box = t.layer.bounds.size
        let width = whole.size.width / max(whole.size.height / max(box.height, 1), 0.01)
        SeamPace.drew(t.id, width)
        guard j.gaveUp || width > box.width - 1.5 else { return true }
        if j.drawn[t.id] != width {
            splitState.join?.drawn[t.id] = width
            // not for the page that shrinks: nothing waits for it
            if width > j.drawn[t.id] ?? 0 { splitState.join?.since = nil }
            SeamRun.shown(t.id, width)
        }
        let h = halfPart(whole, into: box, right: t.id == splitPair?.right)
        t.layer.contentsScale = h.scale
        t.setDisplayedContents(surface, sampleBuffer: buffer, rect: h.rect, center: h.center)
        return true
    }

    /// Each frame: the seam goes to your hand, as far as the pages reach.
    func drawSeam(now: Double) {
        guard var j = splitState.join else { return }
        guard let p = splitPair, let lt = tiles[p.left], let rt = tiles[p.right], lt.room != nil || rt.room != nil
        else { return splitState.join = nil }
        let g = seamTrack(p)
        let was = j.x
        j.step(p, g.w, now)
        splitState.join = j
        if j.x != was {
            SeamRun.step(j.lag, paged: !j.gaveUp, now)
            applySplitGeometry(
                x: j.x, left: lt, right: rt, leftOrigin: g.left, totalW: g.w, height: g.h, k: g.k, rimX: g.rim,
                updateSeamTracking: false)
        }
        // at rest once both pages have the width of their halves
        guard let rest = j.land, splitState.glide == nil, !splitState.draggingSeam else { return }
        let fits = { (t: Tile) in (j.drawn[t.id] ?? 0) - t.layer.bounds.width < 1.5 }
        guard now >= rest || j.lag == 0 && fits(lt) && fits(rt) else { return }
        splitState.join = nil
        applySplitGeometry(
            x: j.hand, left: lt, right: rt, leftOrigin: g.left, totalW: g.w, height: g.h, k: g.k, rimX: g.rim,
            updateSeamTracking: true)
        landHalves()
    }

    func stepSplitGlide(now: Double) {
        defer { drawSeam(now: now) }
        if splitState.join != nil { SeamPace.go() }
        // the hand holds still: no event comes, and the last ask was ahead of it
        if splitState.draggingSeam, splitState.lead.rests(now) { followSeam(splitState.lead.x, exact: true, now: now) }
        guard var g = splitState.glide else { return }
        guard let p = splitPair, let lt = tiles[p.left], let rt = tiles[p.right],
            p.left == g.leftID, p.right == g.rightID
        else {
            splitState.glide = nil
            return
        }
        let (dt, was) = (now - g.lastAt, g)
        g.lastAt = now
        let done = g.step(dt: dt)
        if let j = splitState.join {
            // Where it goes, the page that grows has its last width already. Until that is drawn the seam's clock stands
            // still: one that ran on had it most of the way there by then, and it leapt.
            let w = g.totalW
            splitState.join?.held = !j.gaveUp && abs(j.reach(g.x, p, w) - g.x) > 0.5
            if splitState.join?.held == true {
                g = was
                g.lastAt = now
            }
            let ends = splitState.join?.held != true && done
            splitState.glide = ends ? nil : g
            followSeam(g.x, exact: ends, toward: g.targetX, now: now)
            if ends { splitState.join?.land = now + SeamJoin.patience + 0.1 }
            return
        }
        splitState.glide = done ? nil : g
        applySplitGeometry(
            x: g.x, left: lt, right: rt, leftOrigin: g.leftOrigin, totalW: g.totalW, height: g.height,
            k: g.k, rimX: g.rimX, updateSeamTracking: done)
        if done { landHalves() }
    }

    // MARK: the seam in your hand
    /// Where an open split lies: its left end on the canvas and in the view, its width and height, its scale, and how far
    /// the seam goes to each side.
    private func seamTrack(_ p: SplitPair) -> (
        left: CGPoint, w: CGFloat, h: CGFloat, k: CGFloat, rim: CGFloat, ends: ClosedRange<CGFloat>
    ) {
        let s = halves(p.ratio)
        let w = s.left.width + SplitSeamView.seamWidth + s.right.width
        let all = w - SplitSeamView.seamWidth
        let least = leastHalf(all) + SplitSeamView.seamWidth / 2
        return (
            CGPoint(x: (splitState.mid.x - w / 2).rounded(), y: (splitState.mid.y - s.left.height / 2).rounded()), w,
            s.left.height, max(reach, 0.001), splitRim.x, least...(w - least)
        )
    }
    /// The seam is drawn to the three ratios: within `near` points of one it lies closer to it than your hand does, with
    /// no step where that begins. on: it is as good as there.
    static func drawn(_ x: CGFloat, to spots: [CGFloat], near: CGFloat) -> (x: CGFloat, on: CGFloat?) {
        guard let e = spots.min(by: { abs($0 - x) < abs($1 - x) }), abs(e - x) < near else { return (x, nil) }
        let d = x - e
        return (e + d * abs(d) / near, abs(d) < near / 3 ? e : nil)
    }
    /// The press on the seam: both halves' pictures get room for any ratio, once, before it moves. Two windows on one
    /// place of the hidden display would lie over each other there: those take their size at the end.
    func beginSplitSeamDrag() {
        guard let p = splitPair, let lt = tiles[p.left], let rt = tiles[p.right] else { return }
        guard places.count > 1, !inLiveResize, page == nil, !samePlace(lt, rt) else { return }
        let widest = seamTrack(p).ends.upperBound - SplitSeamView.seamWidth / 2
        var new: [Tile] = []
        for t in [lt, rt] where t.room == nil {
            guard t.staged, t.ax != nil, t.paused == nil, t.part != nil, t.hasActiveStream, !t.isRecording,
                let r = t.region
            else {
                continue
            }
            cancelCoalescedResize(t.id)
            t.want = nil
            t.room = CGRect(origin: r.origin, size: CGSize(width: widest, height: r.height))
            t.setLOD(LOD(res: t.lod.res, fps: effectiveMaxHz), priority: true)
            new.append(t)
        }
        splitState.lead = SeamLead()
        guard lt.room != nil || rt.room != nil else { return }
        if splitState.join == nil { splitState.join = SeamJoin(x: lt.layer.bounds.width + SplitSeamView.seamWidth / 2) }
        for t in new { splitState.join?.drawn[t.id] = t.layer.bounds.width }
        splitState.join?.land = nil
        SeamPace.start()
        SeamRun.start()
        // once: a click on the handle comes here at the press and again at the release
        guard !new.isEmpty else { return }
        // On top at their places on the hidden display, for Chrome stops painting a window under another. Only then: a raise
        // takes the browser 50 ms, and the first new size waits behind it.
        for t in focus === lt ? [rt, lt] : [lt, rt] {  // the one with the keyboard last
            guard t.room != nil, let ax = t.ax else { continue }
            let id = t.id
            Self.pidAXQueue(for: t.pid ?? 0).async {
                guard let over = Self.cover(of: id) else { return }
                log("split: window \(id) lay under window \(over) on the hidden display")
                AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
            }
        }
        if window != nil, NSWorkspace.shared.frontmostApplication != .current {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    /// The window that lies over all of this one.
    private static func cover(of id: CGWindowID) -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let all = list.compactMap { w -> (id: CGWindowID, at: CGRect)? in
            guard w[kCGWindowLayer as String] as? Int == 0, let id = w[kCGWindowNumber as String] as? CGWindowID,
                let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b)
            else { return nil }
            return (id, r)
        }  // front to back
        guard let me = all.firstIndex(where: { $0.id == id }) else { return nil }
        return all[..<me].first { $0.at.contains(all[me].at.insetBy(dx: 2, dy: 2)) }?.id
    }
    /// The seam rests: the windows keep the size their halves have.
    func landHalves() {
        guard let p = splitPair, splitState.glide == nil, !splitState.draggingSeam else { return }
        if splitState.stale {
            splitState.stale = false
            return layoutSplitPair(p, animated: false)
        }
        SeamPace.stop()
        splitState.join = nil
        let s = halves(p.ratio)
        for (id, size) in [(p.left, s.left), (p.right, s.right)] {
            guard let t = tiles[id] else { continue }
            if t.room != nil { t.want = size }  // asked in any case: it has a size of the moment
            sizeLanded(t, size, immediate: true)
        }
        if places.count == 1, let lt = tiles[p.left], let rt = tiles[p.right] { liveHalves(lt, rt) }
        SeamRun.end()
    }

    func dragSplitSeam(to viewX: CGFloat) {
        guard var p = splitPair, let lt = tiles[p.left], let rt = tiles[p.right] else { return }
        if !splitState.draggingSeam { beginSplitSeamDrag() }
        splitState.draggingSeam = true
        splitState.glide = nil
        let g = seamTrack(p)
        let raw = SplitGlide.rubberBand(
            (viewX - g.rim) / g.k, min: g.ends.lowerBound, max: g.ends.upperBound, span: g.w * 0.25)
        let to = Self.drawn(raw, to: SplitRatio.allCases.map(splitRatioCenterX), near: 12 / g.k)
        if splitState.join != nil {
            followSeam(to.x)
        } else {
            applySplitGeometry(
                x: to.x, left: lt, right: rt, leftOrigin: g.left, totalW: g.w, height: g.h, k: g.k, rimX: g.rim,
                updateSeamTracking: false)
        }
        if to.on != splitState.spot {
            splitState.spot = to.on
            if to.on != nil { haptic(.snap) }
        }
        p.ratio = seamRatio(to.x, g.w, g.ends)
        splitPair = p
        splitSeam?.setRatio(p.ratio)
    }
    private func seamRatio(_ x: CGFloat, _ w: CGFloat, _ ends: ClosedRange<CGFloat>) -> SplitRatio {
        let x = min(max(x, ends.lowerBound), ends.upperBound)
        if let r = SplitRatio.allCases.first(where: { abs(splitRatioCenterX($0) - x) < 1 }) { return r }
        return SplitRatio(rawValue: (x - SplitSeamView.seamWidth / 2) / (w - SplitSeamView.seamWidth)) ?? .even
    }

    /// The seam stays where you leave it, or where a throw takes it; close to one of the three ratios it goes there. A
    /// faster throw looks further for one.
    func endSplitSeamDrag(at viewX: CGFloat, velocityX: CGFloat) {
        splitState.draggingSeam = false
        splitState.spot = nil
        guard let p = splitPair, let lt = tiles[p.left], let rt = tiles[p.right] else { return }
        let g = seamTrack(p)
        let spots = SplitRatio.allCases.map(splitRatioCenterX)
        let raw = SplitGlide.rubberBand(
            (viewX - g.rim) / g.k, min: g.ends.lowerBound, max: g.ends.upperBound, span: g.w * 0.25)
        let now = Self.drawn(raw, to: spots, near: 12 / g.k).x
        let v = velocityX / g.k
        let thrown = min(max(SplitGlide.project(x: now, velocity: v), g.ends.lowerBound), g.ends.upperBound)
        let near = SplitGlide.nearestRatio(
            forX: thrown, wideRightX: spots[2], evenX: spots[0], wideLeftX: spots[1])
        let pull = 12 / g.k + abs(v) * 0.04
        let target = abs(splitRatioCenterX(near) - thrown) < pull ? near : seamRatio(thrown, g.w, g.ends)
        keepRatio(target, of: p)
        let x = splitRatioCenterX(target)
        if calm {
            splitState.glide = nil
            applySplitGeometry(
                x: x, left: lt, right: rt, leftOrigin: g.left, totalW: g.w, height: g.h, k: g.k, rimX: g.rim,
                updateSeamTracking: true)
            landHalves()
        } else {
            splitState.join?.lag = 0  // from where you see it
            splitState.glide = SplitGlide(
                x: splitState.join?.x ?? now, velocity: v, targetX: x, leftOrigin: g.left, totalW: g.w, height: g.h,
                k: g.k, rimX: g.rim,
                leftID: lt.id, rightID: rt.id, response: 0.22, damping: 1, lastAt: CACurrentMediaTime())
            wake(force: true)
        }
        savePlaces()
    }
    private func keepRatio(_ r: SplitRatio, of p: SplitPair) {
        var q = p
        q.ratio = r
        splits = splits.map { $0.same(p) ? q : $0 }
        splitPair = q
        splitSeam?.setRatio(r)
    }

    /// A press that moved nothing, Escape, another app in front: the seam goes back to the ratio that is kept.
    func cancelSplitSeamDrag() {
        splitSeam?.cancelDrag()
        let moved = splitState.draggingSeam
        splitState.draggingSeam = false
        splitState.spot = nil
        guard let p = splitPair, let lt = tiles[p.left], let rt = tiles[p.right],
            moved || lt.room != nil || rt.room != nil, splitState.glide == nil
        else { return }
        if let kept = splits.first(where: { $0.same(p) }), kept.ratio != p.ratio { keepRatio(kept.ratio, of: p) }
        let g = seamTrack(p)
        applySplitGeometry(
            x: splitRatioCenterX(splitPair?.ratio ?? p.ratio), left: lt, right: rt, leftOrigin: g.left, totalW: g.w,
            height: g.h, k: g.k, rimX: g.rim, updateSeamTracking: true)
        landHalves()
    }

    func releaseCachedSplitSeamIfIdle() {
        guard splitSeam == nil, splitPair == nil else { return }
        splitState.cachedSeam = nil
    }

    #if HOOKS
        func testStepSplitGlide(dt: Double) -> Bool {
            guard var g = splitState.glide, let p = splitPair, let lt = tiles[p.left], let rt = tiles[p.right] else {
                return true
            }
            let done = g.step(dt: dt)
            splitState.glide = done ? nil : g
            applySplitGeometry(
                x: g.x, left: lt, right: rt, leftOrigin: g.leftOrigin, totalW: g.totalW, height: g.height,
                k: g.k, rimX: g.rimX, updateSeamTracking: done)
            if done { landHalves() }
            return done
        }
    #endif

    /// Another ratio, or the halves the other way round: the open split and the one on the canvas are the same.
    private func change(_ p: SplitPair) {
        guard let was = splitPair else { return }
        piles = piles.map { $0 == was.pile ? p.pile : $0 }
        splits = splits.map { $0.same(was) ? p : $0 }
        splitPair = p
        guard splitSeam != nil else { return }  // still on the way in: the landing lays it out
        layoutSplitPair(p, animated: true)
        savePlaces()
    }
    func setSplitRatio(_ ratio: SplitRatio) {
        guard var p = splitPair else { return }
        p.ratio = ratio
        change(p)
    }
    /// The split a key or the menu bar means: the open one, the selected one, else the one you point at or work in.
    var aimedSplit: SplitPair? { splitPair ?? (chosen.isEmpty ? aimed : pickedStack).flatMap(split) }
    /// The halves change sides, open or on the canvas. of: a half, from its menu.
    func swapSplitPair(of t: Tile? = nil) {
        guard let p = t.flatMap(split) ?? aimedSplit else { return showToast(Copy.Toast.noSplit) }
        guard page == nil else { return showToast(Copy.Toast.pageStays) }
        let q = p.turned
        if splitPair?.same(p) == true {
            change(q)
        } else {
            // each window of an uneven one gets the other width
            guard free(.arrange), p.ratio == .even || free(.sizes), let l = tiles[p.left], let r = tiles[p.right]
            else { return }
            leaveTile()
            let (b, p0, s0, z) = (centres(), piles, splits, zooms())
            let (room, zoom) = (block(l), l.zoom)
            piles = piles.map { $0 == p.pile ? q.pile : $0 }
            splits = splits.map { $0.same(p) ? q : $0 }
            askHalves(q)
            let to = leftSpot(q, mid: CGPoint(x: room.midX, y: room.midY), zoom: zoom)
            glideTiles([r.id: to], from: nil)
            layPiles(Tokens.arrange, after: [:])  // both at once
            dressStrips()
            layoutMap()
            layoutZones()
            undoPiles(Copy.key("swapSplit").title, p0, b, s0, z)
            savePlaces()
        }
        haptic(.change)
        log("split: swapped \(p.right) | \(p.left)")
    }
    /// The eyes on the seam's bar, after a window of the open split was hidden, shown or changed sides.
    func paintSeamEyes() {
        guard let seam = splitSeam, let p = splitPair, let l = tiles[p.left], let r = tiles[p.right] else { return }
        seam.setHidden(isConcealed(l), isConcealed(r))
    }

    /// Out of the split: it lies on the canvas as one, and the view goes back to where you came from. stay: the view
    /// stays on it, for a hand that pinches on.
    func endSplitPair(animated: Bool = true, stay: Bool = false) {
        guard let p = splitPair else { return }
        if inside != nil, !stay || inside.map(inSplit) == true {
            leaveTile(why: "overview")
        }
        let open = splitSeam != nil
        splitPair = nil
        splitState.glide = nil
        splitState.draggingSeam = false
        linkedScrollEnabled = false
        splitState.gen += 1
        SeamPace.stop()
        splitState.join = nil
        // left with the seam in motion: the windows have a size of the moment, and get back the one that is kept
        let kept = halves(splits.first { $0.same(p) }?.ratio ?? p.ratio)
        for (id, size) in [(p.left, kept.left), (p.right, kept.right)] {
            guard let t = tiles[id] else { continue }
            if t.room != nil {
                t.room = nil
                t.want = size
            }
            sizeLanded(t, size, immediate: true)
        }
        SeamRun.end()
        detachSplitSeam()
        solid(false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let l = tiles[p.left], let r = tiles[p.right] {
            if open {
                dropHold(l)
                dropHold(r)
                fitted[l.id] = nil
                setSize(l, zoom: splitState.zoom, centre: leftSpot(p, mid: splitState.mid, zoom: splitState.zoom))
                fitted[r.id] = nil
                if let b = besideLeft(p) { setSize(r, zoom: b.zoom, centre: b.at) }
                fitPicture(l)
                fitPicture(r)
                // the same picture on the screen as a moment ago: the way out starts from it
                cam = splitView(l)
                fly = nil
                steering = nil
            }
            for t in [l, r] {
                t.strip.isHidden = false
                if !isHiddenCard(t) { t.shadow.isHidden = false }
            }
        } else if let t = tiles[p.left] ?? tiles[p.right] {
            dropHold(t)
            fitted[t.id] = nil
            setSize(t, zoom: open ? splitState.zoom : t.zoom, centre: splitState.mid)
            t.strip.isHidden = isHiddenCard(t)
            cam = adaptCamera(viewHome ?? splitState.from)
        }
        apply()
        layoutRing()
        CATransaction.commit()
        if !stay {
            let scopeTarget: Camera? =
                (workingScopeContains(p.left) || workingScopeContains(p.right))
                ? adaptedWorkingScopeCamera() : nil
            let dest = adaptCamera(viewHome ?? scopeTarget ?? splitState.from)
            let isDestTileView = tiles.values.contains { !$0.closing && dest.near(tileView($0)) }
            let preLookout = lookout
            if animated {
                glide(to: dest)
                // Preserve pre-split lookout when returning to a tileView so `glide` never captures `splitView(l)`.
                if isDestTileView { lookout = preLookout }
            } else {
                cam = dest
                fly = nil
                if !isDestTileView { lookout = nil }
                apply()
            }
        }
        if places.count == 1 {
            if let l = tiles[p.left] { l.region = focus === l ? place(l) : (sharesPlace(l) ? nil : place(l)) }
            if let r = tiles[p.right] {
                r.region = focus === r ? place(r) : (sharesPlace(r) ? nil : place(r))
                if r.staged, r.ax != nil {
                    r.staged = false
                    stageIt(r)
                }
            }
        }
        settlePiles()
        pausedLooks()
        fadeBars()
        savePlaces()
        log("split: exit")
    }

    /// The open split at the window's own scale, edge to edge, with the seam over the gap.
    func layoutSplitPair(_ p: SplitPair, animated: Bool, enterSolid: Bool = false) {
        guard let lt = tiles[p.left], let rt = tiles[p.right] else {
            endSplitPair(animated: false)
            return
        }
        // Only your hand moves a seam you hold: a screen that settled half a second after the press took it away.
        if splitState.draggingSeam, !animated {
            splitState.stale = true
            return
        }
        let s = halves(p.ratio)
        let w = s.left.width + SplitSeamView.seamWidth + s.right.width
        let left = CGPoint(x: (splitState.mid.x - w / 2).rounded(), y: (splitState.mid.y - s.left.height / 2).rounded())
        let k = reach
        let m = splitRim
        let targetX = s.left.width + SplitSeamView.seamWidth / 2
        let existingSeam = splitSeam
        let isSameSides =
            existingSeam != nil && existingSeam?.isHidden == false && lt.layer.frame.midX < rt.layer.frame.midX
        let prevX =
            splitState.glide?.x
            ?? (existingSeam.map { ($0.frame.midX - m.x) / max(k, 0.001) } ?? targetX)
        let canGlide = animated && !calm && isSameSides && abs(prevX - targetX) > 0.5
        if canGlide {
            lt.morphHold = nil
            rt.morphHold = nil
        } else {
            dropHold(lt)
            dropHold(rt)
        }
        // The window's size comes with the first picture of that size (takeSize). Until then each half shows the old
        // picture cut to fit, not stretched. Defer AX resizes while the canvas window is in live resize.
        // A glide takes the windows along (followHalf) and asks for their size at its end.
        if canGlide { beginSplitSeamDrag() }
        if !inLiveResize, lt.room == nil, rt.room == nil { askHalves(p) }
        if !inLiveResize, places.count == 1 { liveHalves(lt, rt) }
        let isSwap = animated && !calm && existingSeam != nil && !isSameSides
        let wasLeftPos = lt.layer.position
        let wasRightPos = rt.layer.position
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for t in [lt, rt] {
            // what the canvas shows it at is lent meanwhile (ownZoom)
            fitted[t.id] = splitState.zoom == 1 ? nil : (splitState.zoom, 1)
            t.layer.isHidden = false
            t.shadow.isHidden = true  // edge to edge: it fell on the other half
            t.strip.isHidden = true
            t.tilt = 0
            t.layer.transform = CATransform3DIdentity
            t.shadow.transform = CATransform3DIdentity
            t.zoom = 1
        }
        let nextCam = Camera(scale: k, offset: CGPoint(x: m.x - left.x * k, y: m.y - left.y * k))
        let wantMaxScale = max(nearReach, k / (focus?.zoom ?? 1))
        let needsApply =
            cam != nextCam || fly != nil || steering != nil || stripScale != k
            || (!held && Camera.maxScale != wantMaxScale) || (held && wantMaxScale > Camera.maxScale)
        cam = nextCam
        fly = nil
        steering = nil
        if needsApply { apply() }
        // Keep camera, tile zoom/bounds, seam frame, frost/sneak sublayers, and solid(true) inside ONE atomic
        // disabled-actions CATransaction so neither live nor hidden splits ever flash half-sized over the canvas.

        let frame = NSRect(
            x: m.x + targetX * k - SplitSeamView.viewWidth / 2, y: m.y,
            width: SplitSeamView.viewWidth, height: s.left.height * k)
        func insertSeam(_ v: SplitSeamView) {
            if let above = [toolbar, zenPill, focusGrabber].compactMap({ $0 }).first(where: { $0.superview === self }) {
                addSubview(v, positioned: .below, relativeTo: above)
            } else {
                addSubview(v)
            }
        }
        let seam: SplitSeamView
        let isNewlyShown = splitSeam == nil || splitSeam?.isHidden == true
        if let existing = splitSeam {
            seam = existing
        } else if let cached = splitState.cachedSeam {
            seam = cached
            if seam.superview !== self { insertSeam(seam) }
            splitSeam = seam
        } else {
            let v = SplitSeamView(frame: frame)
            v.onRatioChange = { [weak self] r in self?.setSplitRatio(r) }
            v.onSwap = { [weak self] in self?.swapSplitPair() }
            v.onExit = { [weak self] in self?.endSplitPair() }
            v.onHide = { [weak self, weak v] left, at in
                guard let self, let v, let p = self.splitPair, let t = self.tiles[left ? p.left : p.right] else {
                    return
                }
                self.toggleConcealed([t], at: v.convert(at, to: self))
            }
            v.onCloseSide = { [weak self] left in
                guard let self, let p = self.splitPair, let t = self.tiles[left ? p.left : p.right] else { return }
                self.requestClose([t])
            }
            v.onToggleLinkedScroll = { [weak self] in self?.toggleLinkedScroll() }
            v.onReloadBoth = { [weak self] in self?.reloadBothSplitPanes() }
            v.onMore = { [weak self] bar in self?.splitSeamMoreMenu(from: bar) }
            v.onDragStart = { [weak self] in self?.beginSplitSeamDrag() }
            v.onDragCancel = { [weak self] in self?.cancelSplitSeamDrag() }
            v.onDragMove = { [weak self] x in self?.dragSplitSeam(to: x) }
            v.onDragEnd = { [weak self] x, vx in self?.endSplitSeamDrag(at: x, velocityX: vx) }
            insertSeam(v)
            splitState.cachedSeam = v
            splitSeam = v
            seam = v
        }
        if seam.onDragMove == nil { seam.onDragMove = { [weak self] x in self?.dragSplitSeam(to: x) } }
        if seam.onDragEnd == nil {
            seam.onDragEnd = { [weak self] x, vx in self?.endSplitSeamDrag(at: x, velocityX: vx) }
        }
        if !canGlide {
            if seam.frame != frame { seam.frame = frame }
        } else if seam.frame.size != frame.size || seam.frame.origin.y != frame.origin.y {
            seam.frame = NSRect(x: seam.frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height)
        }
        seam.scale = k
        seam.rim = m.x
        seam.setRatio(p.ratio)
        seam.setLinkedScroll(linkedScrollEnabled)
        let titleFor = { (t: Tile) -> String in
            if self.isConcealed(t) { return self.tileNames[String(t.id)] ?? Copy.Strip.hiddenTitle }
            let raw = self.baseName(t)
            return raw.isEmpty ? Copy.Strip.fallback(t.number) : withoutDots(raw)
        }
        seam.setTitles(left: titleFor(lt), right: titleFor(rt))
        paintSeamEyes()
        if seam.isHidden { seam.isHidden = false }
        if canGlide {
            let v0 = splitState.glide?.velocity ?? 0
            splitState.glide = SplitGlide(
                x: prevX, velocity: v0, targetX: targetX, leftOrigin: left, totalW: w, height: s.left.height,
                k: k, rimX: m.x, leftID: lt.id, rightID: rt.id, response: 0.24, damping: 1.0,
                lastAt: CACurrentMediaTime())
            applySplitGeometry(
                x: prevX, left: lt, right: rt, leftOrigin: left, totalW: w, height: s.left.height,
                k: k, rimX: m.x, updateSeamTracking: false)
            wake(force: true)
        } else {
            splitState.glide = nil
            applySplitGeometry(
                x: targetX, left: lt, right: rt, leftOrigin: left, totalW: w, height: s.left.height,
                k: k, rimX: m.x, updateSeamTracking: true)
            if lt.room != nil || rt.room != nil { landHalves() }
            if isSwap {
                springMove(
                    lt, by: CGPoint(x: wasLeftPos.x - lt.layer.position.x, y: wasLeftPos.y - lt.layer.position.y),
                    Tokens.arrange)
                springMove(
                    rt, by: CGPoint(x: wasRightPos.x - rt.layer.position.x, y: wasRightPos.y - rt.layer.position.y),
                    Tokens.arrange)
            }
        }
        if enterSolid { solid(true) }
        layoutRing()
        CATransaction.commit()
        if isNewlyShown {
            seam.showBreadcrumb()
            syncFocusGrabber(breadcrumb: true)
        }
    }

    /// Curated `⋯` tools menu for the Split Seam pill: holds Hide Left/Right, Linked Scroll, Reload Both,
    /// Wipe Compare, and Close Left/Right so the primary seam pill stays calm at 4 controls.
    func splitSeamMoreMenu(from anchor: NSView) {
        guard let p = splitPair, let lt = tiles[p.left], let rt = tiles[p.right] else {
            moreMenu(from: anchor)
            return
        }
        let m = NSMenu(title: "Split Tools")
        let leftName = isConcealed(lt) ? Copy.Strip.hiddenTitle : baseName(lt)
        let rightName = isConcealed(rt) ? Copy.Strip.hiddenTitle : baseName(rt)

        let hideL = m.addItem(
            withTitle: isConcealed(lt) ? "Show Left (\(leftName))" : "Hide Left (\(leftName))",
            action: #selector(splitMenuHideLeft), keyEquivalent: "")
        hideL.target = self
        hideL.image = NSImage(
            systemSymbolName: isConcealed(lt) ? "eye" : "eye.slash", accessibilityDescription: nil)

        let hideR = m.addItem(
            withTitle: isConcealed(rt) ? "Show Right (\(rightName))" : "Hide Right (\(rightName))",
            action: #selector(splitMenuHideRight), keyEquivalent: "")
        hideR.target = self
        hideR.image = NSImage(
            systemSymbolName: isConcealed(rt) ? "eye" : "eye.slash", accessibilityDescription: nil)

        m.addItem(.separator())

        let linked = m.addItem(
            withTitle: "Linked Scroll", action: #selector(splitMenuLinkedScroll), keyEquivalent: "")
        linked.target = self
        linked.state = linkedScrollEnabled ? .on : .off
        linked.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)

        let reload = m.addItem(
            withTitle: "Reload Both Windows", action: #selector(splitMenuReloadBoth), keyEquivalent: "")
        reload.target = self
        reload.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)

        let wipe = m.addItem(
            withTitle: "Wipe Compare\u{2026}", action: #selector(splitMenuWipeCompare), keyEquivalent: "")
        wipe.target = self
        wipe.isEnabled = !isConcealed(lt) && !isConcealed(rt)
        wipe.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)

        m.addItem(.separator())

        let closeL = m.addItem(
            withTitle: "Close Left Window", action: #selector(splitMenuCloseLeft), keyEquivalent: "")
        closeL.target = self
        closeL.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)

        let closeR = m.addItem(
            withTitle: "Close Right Window", action: #selector(splitMenuCloseRight), keyEquivalent: "")
        closeR.target = self
        closeR.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)

        let rect = anchor.convert(anchor.bounds, to: self)
        let show = { _ = m.withIcons.popUp(positioning: nil, at: CGPoint(x: rect.midX, y: rect.minY - 6), in: self) }
        if let seam = splitSeam { seam.whileMenu(show) } else { show() }
    }

    @objc private func splitMenuHideLeft() {
        if let p = splitPair, let lt = tiles[p.left] { toggleConcealed([lt]) }
    }
    @objc private func splitMenuHideRight() {
        if let p = splitPair, let rt = tiles[p.right] { toggleConcealed([rt]) }
    }
    @objc private func splitMenuLinkedScroll() { _ = toggleLinkedScroll() }
    @objc private func splitMenuReloadBoth() { reloadBothSplitPanes() }
    @objc private func splitMenuWipeCompare() { startWipeCompareFromSplit() }
    @objc private func splitMenuCloseLeft() {
        if let p = splitPair, let lt = tiles[p.left] { requestClose([lt]) }
    }
    @objc private func splitMenuCloseRight() {
        if let p = splitPair, let rt = tiles[p.right] { requestClose([rt]) }
    }
}
