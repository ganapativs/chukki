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
    func startLaunchPill() {
        let due = loaders.filter {
            isWaking($0) && !$0.layer.isHidden && cam.toView($0.layer.frame).intersects(bounds)
        }
        guard launchPill == nil, !due.isEmpty else { return }
        let p = LaunchPill(Set(due.map(\.expect)), ink: ink)
        p.setFrameOrigin(NSPoint(x: ((bounds.width - p.frame.width) / 2).rounded(), y: 28))
        p.autoresizingMask = [.minXMargin, .maxXMargin]  // the way into full screen comes after this
        addSubview(p)
        launchPill = p
        rise(p)
        // Every wait ends: a window that is gone leaves at 10 s (showSaved), and nothing holds this line longer.
        DispatchQueue.main.asyncAfter(deadline: .now() + 14) { [weak self, weak p] in
            if let self, let p, self.launchPill === p { self.endLaunchPill() }
        }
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
        NSAccessibility.post(
            element: p, notification: .announcementRequested,
            userInfo: [.announcement: Copy.Launch.ready, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.pillStay) { [weak self] in
            self?.sink(p, Tokens.hoverOut)
        }
    }
    func endLaunchPill() {
        guard let p = launchPill else { return }
        launchPill = nil
        sink(p, Tokens.hoverOut)
    }
}
