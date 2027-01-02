// The launch pill (DESIGN.md section 9): at a start your windows are pictures of themselves for about 3 seconds. This
// line at the foot of the canvas says so and counts the ones that are live. Its ring turns while it waits, fills as they
// come, and closes into a tick. It takes no clicks: a window under it is still the window's.
import AppKit

final class LaunchPill: NSView {
    var ids: Set<CGWindowID>  // the windows it waits for: those you saw at the start, less any that is gone
    private(set) var done = 0
    private let ring = CALayer(), arc = CAShapeLayer(), tick = CAShapeLayer()
    private let count: NSTextField

    init(_ ids: Set<CGWindowID>, ink: NSColor) {
        self.ids = ids
        let face = ink.withAlphaComponent(Tokens.inkPrimary)
        let label = textLabel(Copy.Launch.waking(ids.count), Tokens.pill, face)
        count = textLabel("", Tokens.pill, ink.withAlphaComponent(Tokens.inkSecondary))
        let lw = label.fittingSize.width.rounded(.up) + 1
        // one window needs no count; the numbers are tabular, so the widest text is the last one
        count.stringValue = ids.count > 1 ? Copy.Launch.count(ids.count, ids.count) : ""
        let cw = ids.count > 1 ? count.fittingSize.width.rounded(.up) + 1 : 0
        let size = NSSize(width: 14 + 16 + 10 + lw + (cw > 0 ? 10 + cw : 0) + 16, height: 36)
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        let (panel, content) = glass(size, radius: Tokens.Radius.toolbar)
        addSubview(panel)
        label.frame = NSRect(x: 40, y: 9, width: lw, height: 18)
        count.frame = NSRect(x: 40 + lw + 10, y: 9, width: cw, height: 18)
        content.addSubview(label)
        content.addSubview(count)
        let box = CGRect(x: 0, y: 0, width: 16, height: 16)
        let circle = CGMutablePath()  // from the top, clockwise
        circle.addArc(
            center: CGPoint(x: 8, y: 8), radius: 7, startAngle: .pi / 2, endAngle: -1.5 * .pi, clockwise: true)
        let check = CGMutablePath()
        check.addLines(between: [CGPoint(x: 4.8, y: 7.9), CGPoint(x: 7.1, y: 5.6), CGPoint(x: 11.3, y: 10.4)])
        let track = CAShapeLayer()
        for (l, path, colour) in [
            (track, circle, ink.withAlphaComponent(0.16)), (arc, circle, Tokens.accent), (tick, check, face),
        ] {
            l.path = path
            l.fillColor = nil
            l.strokeColor = colour.cgColor
            l.lineWidth = 2
            l.lineCap = .round
            l.lineJoin = .round
            l.frame = box
            l.actions = Chrome.still("strokeEnd")
        }
        tick.strokeEnd = 0
        ring.addSublayer(arc)
        ring.bounds = box
        ring.position = CGPoint(x: 8, y: 8)
        let host = NSView(frame: NSRect(x: 14, y: 10, width: 16, height: 16))
        host.wantsLayer = true
        for l in [track, ring, tick] { host.layer!.addSublayer(l) }
        content.addSubview(host)
        if !calm {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = -2 * Double.pi
            turn.duration = 0.9
            turn.repeatCount = .greatestFiniteMagnitude
            ring.add(turn, forKey: "turn")
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(label.stringValue)
        step(0)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    /// n of them are live. All: the ring closes and the tick is drawn in it.
    func step(_ n: Int) {
        done = n
        let all = n >= ids.count
        if !count.stringValue.isEmpty { count.stringValue = Copy.Launch.count(n, ids.count) }
        setAccessibilityValue(Double(n) / Double(max(ids.count, 1)))
        // never an empty ring: 0 of 5 still turns
        stroke(arc, max(0.14, CGFloat(n) / CGFloat(max(ids.count, 1))), Tokens.pillStep, after: 0)
        if all { stroke(tick, 1, Tokens.pillTick, after: Tokens.pillStep * 0.6) }
    }
    private func stroke(_ l: CAShapeLayer, _ to: CGFloat, _ d: Double, after: Double) {
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = l.presentation()?.strokeEnd ?? l.strokeEnd
        a.toValue = to
        a.duration = d
        a.beginTime = after > 0 ? CACurrentMediaTime() + after : 0
        a.fillMode = .backwards
        a.timingFunction = easeOut
        l.strokeEnd = to
        l.add(a, forKey: "stroke")
    }
}

extension CanvasView {
    /// Decides when a still-hidden LaunchPill should auto-reveal: after 2.2 s if any visible waking tile still
    /// lacks a screenshot preview, or after 6.0 s as a fallback for genuine stalls.
    static func shouldAutoRevealLaunchPill(missingSneakCount: Int, elapsed: Double) -> Bool {
        missingSneakCount > 0 ? elapsed >= 2.2 : elapsed >= 6.0
    }
    func startLaunchPill() {
        let due = loaders.filter {
            isWaking($0) && !$0.layer.isHidden && cam.toView($0.layer.frame).intersects(bounds)
        }
        guard launchPill == nil else { return }
        guard !due.isEmpty else {
            startFirstRunHint()
            return
        }
        // Never overlap LaunchPill with the first-run help pill; hide the hint while windows wake up.
        if let hint = firstRunHint {
            firstRunHint = nil
            hint.removeFromSuperview()
        }
        let p = LaunchPill(Set(due.map(\.expect)), ink: ink)
        let leftClear = Shelf.edge + leftDockClearance()
        let rightClear = Shelf.edge + rightDockClearance()
        let centeredX = ((bounds.width - p.frame.width) / 2).rounded()
        let x = min(max(centeredX, leftClear), max(leftClear, bounds.maxX - rightClear - p.frame.width))
        p.setFrameOrigin(NSPoint(x: x.rounded(), y: 28))
        p.autoresizingMask = [.minXMargin, .maxXMargin]  // the way into full screen comes after this
        p.alphaValue = 0
        addSubview(p)
        launchPill = p
        // Keep the launch pill invisible during fast startups; reveal at 2.2 s only if any visible waking tile
        // still lacks a screenshot preview, or on click.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self, weak p] in
            guard let self, let p, self.launchPill === p else { return }
            let missing = (self.loaders + self.tiles.values).filter { t in
                self.isWaking(t) && p.ids.contains(t.id != 0 ? t.id : t.expect)
                    && t.sneak == nil && t.layer.contents == nil && !t.layer.isHidden
                    && self.cam.toView(t.layer.frame).intersects(self.bounds)
            }.count
            if Self.shouldAutoRevealLaunchPill(missingSneakCount: missing, elapsed: 2.2) {
                self.revealLaunchPillIfNeeded()
            }
        }
        // Fallback reveal for genuine stalls even when screenshots are already showing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self, weak p] in
            guard let self, let p, self.launchPill === p else { return }
            if Self.shouldAutoRevealLaunchPill(missingSneakCount: 0, elapsed: 6.0) {
                self.revealLaunchPillIfNeeded()
            }
        }
        // Every wait ends: a window that is gone leaves at 10 s (showSaved), and nothing holds this line longer.
        DispatchQueue.main.asyncAfter(deadline: .now() + 14) { [weak self, weak p] in
            if let self, let p, self.launchPill === p { self.endLaunchPill() }
        }
    }
    func revealLaunchPillIfNeeded() {
        guard let p = launchPill, p.alphaValue < 0.01 else { return }
        rise(p)
    }
    /// A waking window is live (finishWaking), or gone before it was (cleanupWakingState): then it is not counted.
    func launchStep(gone: Tile? = nil) {
        guard let p = launchPill else { return }
        if let g = gone { p.ids.remove(g.id != 0 ? g.id : g.expect) }
        guard !p.ids.isEmpty else { return endLaunchPill() }
        let left = (loaders + tiles.values).filter { isWaking($0) && p.ids.contains($0.id != 0 ? $0.id : $0.expect) }
        p.step(p.ids.count - left.count)
        guard left.isEmpty else { return }
        launchPill = nil
        if p.alphaValue < 0.01 {
            p.removeFromSuperview()
            startFirstRunHint()
            return
        }
        NSAccessibility.post(
            element: p, notification: .announcementRequested,
            userInfo: [.announcement: Copy.Launch.ready, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.pillStay) { [weak self] in
            guard let self else { return }
            self.sink(p, Tokens.hoverOut)
            DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.time(Tokens.hoverOut)) { [weak self] in
                self?.startFirstRunHint()
            }
        }
    }
    func endLaunchPill() {
        guard let p = launchPill else { return }
        launchPill = nil
        if p.alphaValue < 0.01 {
            p.removeFromSuperview()
            startFirstRunHint()
            return
        }
        sink(p, Tokens.hoverOut)
        DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.time(Tokens.hoverOut)) { [weak self] in
            self?.startFirstRunHint()
        }
    }

    /// Shows the dismissible first-run help pill in `LaunchPill`'s exact slot once waking finishes.
    /// Gates on `!subviews.contains(where: { $0 is LaunchPill })` so it never overlaps a still-fading `LaunchPill`.
    func startFirstRunHint() {
        guard launchPill == nil,
            !subviews.contains(where: { $0 is LaunchPill }),
            firstRunHint == nil,
            !Settings.shared.bool(.firstRunHintSeen),
            shownState == .ok,
            modal == nil,
            !zenMode
        else { return }
        let p = FirstRunHintPill(
            ink: ink,
            onTour: { [weak self] in
                self?.dismissFirstRunHint(permanent: true)
                self?.openOnboarding()
            },
            onShortcuts: { [weak self] in
                self?.openShortcuts()
            },
            onBrowsers: { [weak self] in
                self?.openBrowserPicker()
            },
            onDismiss: { [weak self] in
                self?.dismissFirstRunHint(permanent: true)
            })
        addSubview(p)
        firstRunHint = p
        layoutFirstRunHint()
        rise(p)
        setGlassActive(p, fly == nil && !outOfSight, allowHideLayer: false)
        NSAccessibility.post(
            element: p, notification: .announcementRequested,
            userInfo: [
                .announcement: "Quick start tips available",
                .priority: NSAccessibilityPriorityLevel.low.rawValue,
            ])
    }

    func layoutFirstRunHint() {
        guard let p = firstRunHint else { return }
        let leftClear = Shelf.edge + leftDockClearance()
        let rightClear = Shelf.edge + rightDockClearance()
        let maxW = max(200, bounds.width - leftClear - rightClear)
        p.setCompact(bounds.width < 920 || p.fullWidth > maxW)
        let w = min(p.frame.width, maxW)
        let centeredX = ((bounds.width - w) / 2).rounded()
        let x = min(max(centeredX, leftClear), max(leftClear, bounds.maxX - rightClear - w))
        var y: CGFloat = 28
        let h = p.frame.height
        let lo = x - 8
        let hi = x + w + 8
        for bar in [playBar, pickBar, toast, coach] {
            guard let bar, !bar.isHidden, bar.alphaValue > 0.01,
                bar.frame.minX < hi, bar.frame.maxX > lo,
                bar.frame.maxY + 8 > y, bar.frame.minY < y + h + 8
            else { continue }
            y = bar.frame.maxY + 8
        }
        let maxY = max(Shelf.edge, bounds.height - topSafeInset() - h)
        p.setFrameOrigin(NSPoint(x: x.rounded(), y: min(y, maxY).rounded()))
    }

    func handleFirstRunHintEscape() -> Bool {
        guard firstRunHint != nil else { return false }
        dismissFirstRunHint(permanent: true)
        return true
    }

    func dismissFirstRunHint(permanent: Bool) {
        if permanent { Settings.shared.set(.firstRunHintSeen, true) }
        guard let p = firstRunHint else { return }
        firstRunHint = nil
        sink(p, Tokens.panelClose)
    }

    func paintFirstRunHint(_ th: Theme) {
        guard let old = firstRunHint else { return }
        old.removeFromSuperview()
        firstRunHint = nil
        startFirstRunHint()
    }

    /// Opens the single glass card listing installed browsers with enabled/disabled toggles.
    func openBrowserPicker() {
        let rowsCount = BrowserPickerModel.installedRows().count
        let visibleRows = min(max(rowsCount, 1), 6)
        let cardW = min(460, max(320, bounds.width - 32))
        let cardH = CGFloat(158 + visibleRows * 42)
        let size = NSSize(width: cardW, height: cardH)
        let (panel, content) = glass(size, radius: Tokens.Radius.sheet)
        panel.setAccessibilityElement(false)
        panel.setAccessibilityRole(.sheet)
        panel.setAccessibilityLabel(Copy.BrowserPicker.title)
        let view = BrowserPickerCardView(
            ink: ink, size: size,
            onDone: { [weak self] in self?.closeModal() })
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
        openModal(.sheet, panel)
        modal?.backdrop.onClick = { [weak self] in self?.closeModal() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        view.focusInitialRow(in: window)
        log("browsers: picker open")
    }
}

/// Sleek, dismissible first-run help pill sharing `LaunchPill`'s bottom-center visual slot and Chukki glass tokens.
final class FirstRunHintPill: NSView {
    private let onTour: () -> Void
    private let onShortcuts: () -> Void
    private let onBrowsers: () -> Void
    private let onDismiss: () -> Void
    private let panelView: NSView
    private let contentView: NSView
    private let promptLabel: NSTextField
    private let sepLayer = CALayer()
    private let tourBtn: Press
    private let keysBtn: Press
    private let browsersBtn: Press
    private let closeBtn: Press
    private let promptW: CGFloat
    private let tourW: CGFloat
    private let keysW: CGFloat
    private let browsersW: CGFloat
    private(set) var compact = false
    let fullWidth: CGFloat

    init(
        ink: NSColor,
        onTour: @escaping () -> Void,
        onShortcuts: @escaping () -> Void,
        onBrowsers: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.onTour = onTour
        self.onShortcuts = onShortcuts
        self.onBrowsers = onBrowsers
        self.onDismiss = onDismiss

        let primary = ink.withAlphaComponent(Tokens.inkPrimary)
        let secondary = ink.withAlphaComponent(Tokens.inkSecondary)
        promptLabel = textLabel(Copy.FirstRunHint.prompt, Tokens.pill, primary)
        promptW = promptLabel.fittingSize.width.rounded(.up) + 2

        tourBtn = FirstRunHintPill.makePillButton(
            title: Copy.FirstRunHint.tour, ink: ink, primary: primary, action: onTour)
        keysBtn = FirstRunHintPill.makePillButton(
            title: Copy.FirstRunHint.shortcuts, toolTip: Copy.FirstRunHint.shortcuts, ink: ink, primary: primary,
            action: onShortcuts)
        browsersBtn = FirstRunHintPill.makePillButton(
            title: Copy.FirstRunHint.browsers, ink: ink, primary: primary, action: onBrowsers)
        closeBtn = Press(title: "", onDismiss)
        closeBtn.isBordered = false
        closeBtn.imagePosition = .imageOnly
        closeBtn.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: Copy.FirstRunHint.dismiss)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        closeBtn.contentTintColor = secondary
        closeBtn.hoverInk = ink
        closeBtn.press = true
        closeBtn.wantsLayer = true
        closeBtn.toolTip = Copy.FirstRunHint.dismiss
        closeBtn.setAccessibilityLabel(Copy.FirstRunHint.dismiss)

        let gap: CGFloat = 6
        let h: CGFloat = 36
        tourW = max(46, tourBtn.fittingSize.width.rounded(.up) + 14)
        keysW = max(56, keysBtn.fittingSize.width.rounded(.up) + 14)
        browsersW = max(68, browsersBtn.fittingSize.width.rounded(.up) + 14)
        let cw: CGFloat = 24
        let divW: CGFloat = 1
        fullWidth = 14 + promptW + 10 + divW + 10 + tourW + gap + keysW + gap + browsersW + gap + cw + 10

        let g = glass(NSSize(width: fullWidth, height: h), radius: Tokens.Radius.toolbar)
        panelView = g.panel
        contentView = g.content
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: fullWidth, height: h)))
        wantsLayer = true
        panelView.autoresizingMask = [.width, .height]
        addSubview(panelView)

        contentView.addSubview(promptLabel)
        sepLayer.backgroundColor = ink.withAlphaComponent(highContrast ? 0.45 : 0.16).cgColor
        contentView.layer?.addSublayer(sepLayer)
        for btn in [tourBtn, keysBtn, browsersBtn, closeBtn] { contentView.addSubview(btn) }
        layoutParts()

        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityRoleDescription(Copy.FirstRunHint.label)
    }
    required init?(coder: NSCoder) { nil }

    func setCompact(_ isCompact: Bool) {
        guard compact != isCompact else { return }
        compact = isCompact
        layoutParts()
    }

    private func layoutParts() {
        let gap: CGFloat = 6
        let h: CGFloat = 36
        let cw: CGFloat = 24
        let divW: CGFloat = 1
        let totalW: CGFloat
        var x: CGFloat
        if compact {
            promptLabel.isHidden = true
            sepLayer.isHidden = true
            totalW = 10 + tourW + gap + keysW + gap + browsersW + gap + cw + 10
            x = 10
        } else {
            promptLabel.isHidden = false
            sepLayer.isHidden = false
            totalW = fullWidth
            x = 14
            promptLabel.frame = NSRect(x: x, y: 9, width: promptW, height: 18)
            x += promptW + 10
            sepLayer.frame = CGRect(x: x, y: 10, width: divW, height: 16)
            x += divW + 10
        }
        frame.size = NSSize(width: totalW, height: h)
        panelView.frame = bounds
        contentView.frame = bounds
        for (btn, w) in [(tourBtn, tourW), (keysBtn, keysW), (browsersBtn, browsersW)] {
            btn.frame = NSRect(x: x, y: 6, width: w, height: 24)
            x += w + gap
        }
        closeBtn.frame = NSRect(x: x, y: 6, width: cw, height: 24)
    }

    override func cancelOperation(_ sender: Any?) {
        onDismiss()
    }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 {
            onDismiss()
        } else {
            super.keyDown(with: e)
        }
    }

    private static func makePillButton(
        title: String, toolTip: String? = nil, ink: NSColor, primary: NSColor, action: @escaping () -> Void
    ) -> Press {
        let b = Press(title: title, action)
        b.isBordered = false
        b.font = Tokens.font(Tokens.caption)
        b.contentTintColor = primary
        b.hoverInk = ink
        b.press = true
        b.wantsLayer = true
        b.ground = ink.withAlphaComponent(highContrast ? 0.22 : 0.10)
        b.layer?.cornerRadius = 12  // after the ground, which takes the radius from a size still zero
        b.layer?.borderWidth = highContrast ? 1 : Tokens.hairline
        b.layer?.borderColor = ink.withAlphaComponent(highContrast ? 0.5 : 0.12).cgColor
        b.toolTip = toolTip ?? title
        b.setAccessibilityLabel(toolTip ?? title)
        return b
    }

    func triggerTour() { onTour() }
    func triggerShortcuts() { onShortcuts() }
    func triggerBrowsers() { onBrowsers() }
    func triggerDismiss() { onDismiss() }
}

/// Pure testable state helper for the 1-card Browser Picker.
enum BrowserPickerModel {
    static func installedRows() -> [BrowserDescriptor] {
        BrowserRegistry.shared.allInstalledBrowsers()
    }
    static func toggle(_ bundleID: String, enabled: Bool) -> Bool {
        BrowserRegistry.shared.setBrowserEnabled(bundleID, enabled: enabled)
    }
}

/// Single glass card listing installed browsers with checkboxes wired directly to `BrowserRegistry`.
final class BrowserPickerCardView: NSView {
    private var ink: NSColor
    private let onDone: () -> Void
    private var rows: [BrowserDescriptor] = []
    private var orderedCheckboxes: [NSButton] = []
    private var checkboxes: [String: NSButton] = [:]
    private var rowBoxes: [String: NSView] = [:]
    private var focusedIndex = 0
    private let noteLabel: NSTextField

    init(ink: NSColor, size: NSSize = NSSize(width: 420, height: 340), onDone: @escaping () -> Void) {
        self.ink = ink
        self.onDone = onDone
        self.noteLabel = textLabel(
            Copy.BrowserPicker.subtitle, Tokens.caption, ink.withAlphaComponent(Tokens.inkSecondary))
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        // Outer glass() already draws machine()'s 1 pt High Contrast border.
        build()
    }
    required init?(coder: NSCoder) { nil }

    func restyle(ink: NSColor) {
        self.ink = ink
        build()
    }

    override var acceptsFirstResponder: Bool { true }
    func focusInitialRow(in window: NSWindow?) {
        focusedIndex = 0
        if let first = orderedCheckboxes.first {
            window?.makeFirstResponder(first)
        } else {
            window?.makeFirstResponder(self)
        }
    }
    func handleArrow(delta: Int) {
        guard !orderedCheckboxes.isEmpty else { return }
        focusedIndex = (focusedIndex + delta + orderedCheckboxes.count) % orderedCheckboxes.count
        let cb = orderedCheckboxes[focusedIndex]
        window?.makeFirstResponder(cb)
        cb.setAccessibilityFocused(true)
    }
    func toggleFocused() {
        guard orderedCheckboxes.indices.contains(focusedIndex) else { return }
        orderedCheckboxes[focusedIndex].performClick(nil)
    }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 53, 36, 76:
            onDone()
        case 125:
            handleArrow(delta: 1)
        case 126:
            handleArrow(delta: -1)
        case 49:
            toggleFocused()
        default:
            super.keyDown(with: e)
        }
    }

    private func build() {
        subviews.forEach { $0.removeFromSuperview() }
        checkboxes.removeAll()
        rowBoxes.removeAll()
        orderedCheckboxes.removeAll()
        rows = BrowserPickerModel.installedRows()
        let primary = ink.withAlphaComponent(Tokens.inkPrimary)
        let secondary = ink.withAlphaComponent(Tokens.inkSecondary)
        let runningGreen = Tokens.tileColour(named: "Green") ?? hex(0x2CC76F)

        let title = textLabel(Copy.BrowserPicker.title, Tokens.sheetTitle, primary)
        title.frame = NSRect(x: 20, y: bounds.height - 44, width: bounds.width - 40, height: 24)
        addSubview(title)

        noteLabel.stringValue = Copy.BrowserPicker.subtitle
        noteLabel.textColor = secondary
        noteLabel.frame = NSRect(x: 20, y: bounds.height - 66, width: bounds.width - 40, height: 18)
        addSubview(noteLabel)

        let listTop = bounds.height - 76
        let listBottom: CGFloat = 58
        let listH = max(44, listTop - listBottom)
        if rows.isEmpty {
            let empty = textLabel(Copy.BrowserPicker.empty, Tokens.body, secondary)
            empty.frame = NSRect(x: 20, y: listTop - 32, width: bounds.width - 40, height: 22)
            addSubview(empty)
        } else {
            let rowStep: CGFloat = 42
            let contentH = max(listH, CGFloat(rows.count) * rowStep)
            let needsScroll = rows.count > 6
            let listHost: NSView
            if needsScroll {
                let scroll = NSScrollView(frame: NSRect(x: 16, y: listBottom, width: bounds.width - 32, height: listH))
                scroll.drawsBackground = false
                scroll.borderType = .noBorder
                scroll.hasVerticalScroller = true
                scroll.autohidesScrollers = true
                let doc = NSView(frame: NSRect(x: 0, y: 0, width: bounds.width - 32, height: contentH))
                scroll.documentView = doc
                addSubview(scroll)
                listHost = doc
            } else {
                let container = NSView(frame: NSRect(x: 16, y: listBottom, width: bounds.width - 32, height: listH))
                addSubview(container)
                listHost = container
            }
            let rowW = listHost.bounds.width
            var y = contentH - 38
            for b in rows {
                let rowBox = NSView(frame: NSRect(x: 0, y: y, width: rowW, height: 38))
                rowBox.wantsLayer = true
                rowBox.layer?.cornerRadius = Tokens.Radius.button
                rowBox.layer?.borderWidth = highContrast ? 1 : Tokens.hairline
                rowBox.layer?.borderColor = ink.withAlphaComponent(highContrast ? 0.45 : 0.10).cgColor
                listHost.addSubview(rowBox)
                rowBoxes[b.bundleID] = rowBox

                let icon = NSImageView(frame: NSRect(x: 10, y: 9, width: 20, height: 20))
                icon.image = NSWorkspace.shared.icon(forFile: b.url.path)
                rowBox.addSubview(icon)

                let isRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: b.bundleID).isEmpty
                let cbRightPad: CGFloat = isRunning ? 68 : 10
                let cb = NSButton(checkboxWithTitle: b.fullName, target: self, action: #selector(toggled(_:)))
                cb.identifier = NSUserInterfaceItemIdentifier(b.bundleID)
                cb.state = BrowserRegistry.shared.isBrowserEnabled(b.bundleID) ? .on : .off
                cb.attributedTitle = NSAttributedString(
                    string: b.fullName,
                    attributes: [.font: Tokens.font(Tokens.body), .foregroundColor: primary])
                cb.frame = NSRect(x: 38, y: 7, width: max(80, rowW - 38 - cbRightPad), height: 24)
                cb.setAccessibilityLabel(isRunning ? "\(b.fullName), running" : b.fullName)
                rowBox.addSubview(cb)
                checkboxes[b.bundleID] = cb
                orderedCheckboxes.append(cb)

                if isRunning {
                    let dot = CALayer()
                    dot.frame = CGRect(x: rowW - 62, y: 16, width: 6, height: 6)
                    dot.cornerRadius = 3
                    dot.backgroundColor = runningGreen.cgColor
                    rowBox.layer?.addSublayer(dot)
                    let runLbl = textLabel("Running", (10.5, .medium, 0), secondary, align: .right)
                    runLbl.frame = NSRect(x: rowW - 54, y: 11, width: 44, height: 15)
                    rowBox.addSubview(runLbl)
                }
                y -= rowStep
            }
            if needsScroll, let scroll = listHost.enclosingScrollView {
                listHost.scroll(NSPoint(x: 0, y: max(0, contentH - scroll.bounds.height)))
            }
        }

        let allBtn = Press(title: "All installed") { [weak self] in self?.enableAllInstalled() }
        allBtn.isBordered = false
        allBtn.font = Tokens.font(Tokens.caption)
        allBtn.attributedTitle = NSAttributedString(
            string: "All installed",
            attributes: [.font: Tokens.font(Tokens.caption), .foregroundColor: secondary])
        allBtn.hoverInk = ink
        allBtn.press = true
        allBtn.wantsLayer = true
        allBtn.frame = NSRect(x: 16, y: 20, width: 88, height: 24)
        allBtn.setAccessibilityLabel("Enable all installed browsers")
        addSubview(allBtn)

        let done = Press(title: Copy.BrowserPicker.done, onDone)
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        done.frame = NSRect(x: bounds.width - 92, y: 18, width: 72, height: 28)
        addSubview(done)
    }

    private func enableAllInstalled() {
        BrowserRegistry.shared.enableAllInstalledBrowsers()
        for (_, cb) in checkboxes { cb.state = .on }
        haptic(.change)
        noteLabel.stringValue = Copy.BrowserPicker.subtitle
        noteLabel.textColor = ink.withAlphaComponent(Tokens.inkSecondary)
    }

    @objc private func toggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let want = sender.state == .on
        if BrowserPickerModel.toggle(id, enabled: want) {
            haptic(.change)
            noteLabel.stringValue = Copy.BrowserPicker.subtitle
            noteLabel.textColor = ink.withAlphaComponent(Tokens.inkSecondary)
        } else {
            sender.state = .on
            haptic(.limit)
            if !calm, let l = rowBoxes[id]?.layer {
                let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
                shake.values = [0, -4, 4, -4, 4, -2, 0]
                shake.duration = 0.24
                l.add(shake, forKey: "keepOneShake")
            }
            noteLabel.stringValue = Copy.BrowserPicker.keepOne
            noteLabel.textColor = Tokens.danger(light: Settings.shared.theme.light)
            NSAccessibility.post(
                element: self, notification: .announcementRequested,
                userInfo: [
                    .announcement: Copy.BrowserPicker.keepOne,
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ])
        }
    }
}
