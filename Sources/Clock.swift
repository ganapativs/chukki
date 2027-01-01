// Clock: time and date on the toolbar's line, bottom left, on one baseline. Light monospaced digits; a changed
// digit rolls up (360 ms ease-out), "am" fades over 120 ms; Reduce Motion: no roll. It is gone at 90% zoom and
// over, with the pointer in a tile, a modal panel, a toast, or a tile near it.
import AppKit

final class Clock {
    let layer = CALayer(), date = CATextLayer()
    // digits clip a rolling digit at their own edge, so it never crosses the date
    private let digits = CALayer(), period = CATextLayer()
    private var cells: [CATextLayer] = [], shown = "", weightKey = highContrast, timer: Timer?
    private var envObservers: [NSObjectProtocol] = []
    private var startedOnce = false
    private var paused = false
    var isTimerActive: Bool { timer != nil }
    // light goes faint on Halftone and on a picture at thin
    private var font: NSFont { .monospacedDigitSystemFont(ofSize: 28, weight: highContrast ? .regular : .light) }
    // "AM" and the date: one size, as one line
    private let small = NSFont.systemFont(ofSize: 13, weight: .medium), h: CGFloat = 34
    private let time = DateFormatter(), day = DateFormatter()

    init() {
        time.setLocalizedDateFormatFromTemplate("jmm")
        day.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        layer.anchorPoint = .zero
        layer.actions = ["position": NSNull(), "bounds": NSNull()]
        layer.opacity = 0
        layer.zPosition = 0
        date.font = small
        date.fontSize = 13
        date.contentsScale = max(NSScreen.main?.backingScaleFactor ?? 2, 1)
        date.anchorPoint = .zero
        date.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        period.font = small
        period.fontSize = 13
        period.contentsScale = max(NSScreen.main?.backingScaleFactor ?? 2, 1)
        period.anchorPoint = .zero
        period.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        digits.anchorPoint = .zero
        digits.actions = ["bounds": NSNull(), "position": NSNull()]
        digits.masksToBounds = true  // a rolling digit is cut at the digits' edge, as on a split-flap
        layer.addSublayer(date)
        layer.addSublayer(period)
        layer.addSublayer(digits)
    }
    deinit {
        timer?.invalidate()
        envObservers.forEach {
            NotificationCenter.default.removeObserver($0)
            NSWorkspace.shared.notificationCenter.removeObserver($0)
        }
    }
    func setBackingScale(_ scale: CGFloat) {
        let s = max(scale, 1)
        date.contentsScale = s
        period.contentsScale = s
        for c in cells { c.contentsScale = s }
    }
    /// Every minute on the minute; the first at the next one.
    func start(ink: NSColor) {
        startedOnce = true
        timer?.invalidate()
        timer = nil
        if envObservers.isEmpty {
            let refresh: (Notification) -> Void = { [weak self] _ in
                guard let self else { return }
                self.time.setLocalizedDateFormatFromTemplate("jmm")
                self.day.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
                self.shown = ""
                if !self.paused { self.tick(animated: false) }
            }
            for name in [NSLocale.currentLocaleDidChangeNotification, Notification.Name.NSSystemTimeZoneDidChange] {
                envObservers.append(
                    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: refresh))
            }
            envObservers.append(
                NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: refresh))
        }
        paint(ink)
        guard !paused else { return }
        scheduleTimer()
    }
    func setPaused(_ pause: Bool) {
        guard paused != pause else { return }
        paused = pause
        if pause {
            timer?.invalidate()
            timer = nil
        } else if startedOnce {
            scheduleTimer()
        }
    }
    private func scheduleTimer() {
        timer?.invalidate()
        tick(animated: false)
        let next = ceil(Date().timeIntervalSinceReferenceDate / 60) * 60
        let t = Timer(fire: Date(timeIntervalSinceReferenceDate: next + 0.05), interval: 60, repeats: true) {
            [weak self] _ in self?.tick(animated: true)
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func paint(_ ink: NSColor) {
        for c in cells { c.foregroundColor = ink.withAlphaComponent(Tokens.inkPrimary).cgColor }
        date.foregroundColor = ink.withAlphaComponent(Tokens.onCanvas(Tokens.inkSecondary)).cgColor
        period.foregroundColor = date.foregroundColor
        self.ink = ink
        if !cells.isEmpty, weightKey != highContrast {
            weightKey = highContrast
            cells.forEach { $0.font = font }
            shown = ""
            tick(animated: false)
        }  // Increase Contrast: a heavier digit, a new width
    }
    private var ink = NSColor.white
    /// The new time: only the characters that changed roll. The day period ("am") is cut out and fades on its own.
    func tick(animated: Bool) {
        let now = Date()
        let s = time.string(from: now)
        date.string = day.string(from: now).localizedCapitalized
        guard s != shown else { return }
        let am = [time.amSymbol, time.pmSymbol].compactMap { $0 }.first { !$0.isEmpty && s.contains($0) } ?? ""
        let old = Array(chars)
        let new = Array(
            am.isEmpty ? s : s.replacingOccurrences(of: am, with: "").trimmingCharacters(in: .whitespacesAndNewlines))
        let w = ("0" as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if cells.count != new.count {
            cells.forEach { $0.removeFromSuperlayer() }
            cells = new.indices.map { _ in cell() }
        }  // 9:59 to 10:00: a new width, no roll
        var x: CGFloat = 0
        var n = 0  // n: how many digits changed so far, for the stagger
        for (i, ch) in new.enumerated() {
            let c = cells[i]
            let same = i < old.count && old[i] == ch && old.count == new.count
            // the colon: its own width and 2 points
            let cw = ch.isNumber ? w : ceil((String(ch) as NSString).size(withAttributes: [.font: font]).width) + 2
            c.frame = CGRect(x: x, y: 0, width: cw, height: h)
            x += cw
            guard !same else { continue }
            if animated, i < old.count, old.count == new.count {
                let gone = cell()
                gone.string = String(old[i])
                gone.frame = c.frame
                roll(gone, from: 0, to: h * 0.5, fade: (1, 0), delay: Double(n) * 0.04) { gone.removeFromSuperlayer() }
                c.string = String(ch)
                roll(c, from: -h * 0.5, to: 0, fade: (0, 1), delay: Double(n) * 0.04 + 0.06, then: nil)
                n += 1
            } else {
                c.string = String(ch)
            }
        }
        if (period.string as? String ?? "") != am {
            if animated {
                let f = CATransition()
                f.type = .fade
                f.duration = Tokens.calmFade
                f.timingFunction = easeOut
                period.add(f, forKey: "fade")
            }
            period.string = am
        }
        let pw = am.isEmpty ? 0 : ceil((am as NSString).size(withAttributes: [.font: small]).width) + 2
        let ph: CGFloat = 16
        let dw =
            ((date.string as? String ?? "") as NSString).size(withAttributes: [.font: small]).width.rounded(.up) + 4
        let line = h - font.ascender
        let up = (Shelf.rest / 2 - line - font.capHeight / 2).rounded()
        let day = am.isEmpty ? x + 10 : x + 4 + pw + 8  // the digits' middle is the toolbar's
        // The digits' baseline, to the pixel. Rounding each to a whole point left "AM" half a point low and
        // the date half a point high.
        let foot = ((up + line - ph + small.ascender) * 2).rounded() / 2
        digits.frame = CGRect(x: 0, y: up, width: x, height: h)
        period.frame = CGRect(x: x + 4, y: foot, width: pw, height: ph)
        date.frame = CGRect(x: day, y: foot, width: dw, height: ph)
        layer.bounds = CGRect(x: 0, y: 0, width: day + dw, height: Shelf.rest)
        CATransaction.commit()
        shown = s
        chars = new
    }
    private var chars: [Character] = []
    /// The baselines of the digits, "AM" and the date (clockCheck).
    var feet: [CGFloat] { [digits.frame.maxY - font.ascender] + [period, date].map { $0.frame.maxY - small.ascender } }
    private func cell() -> CATextLayer {
        let c = CATextLayer()
        c.font = font
        c.fontSize = 28
        c.contentsScale = date.contentsScale
        c.alignmentMode = .center
        c.foregroundColor = ink.withAlphaComponent(Tokens.inkPrimary).cgColor
        c.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "opacity": NSNull()]
        digits.addSublayer(c)
        return c
    }
    private func roll(
        _ l: CALayer, from: CGFloat, to: CGFloat, fade: (Float, Float), delay: Double, then: (() -> Void)?
    ) {
        CATransaction.begin()
        CATransaction.setCompletionBlock(then)
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = fade.0
        o.toValue = fade.1
        let g = CAAnimationGroup()
        g.animations = [o]
        if !calm {
            let y = CABasicAnimation(keyPath: "transform.translation.y")
            y.fromValue = from
            y.toValue = to
            g.animations!.append(y)
        }
        g.duration = calm ? Tokens.calmFade : 0.28
        g.timingFunction = easeOut
        g.beginTime = CACurrentMediaTime() + (calm ? 0 : delay)
        g.fillMode = .backwards
        g.isRemovedOnCompletion = true
        l.opacity = fade.1
        l.add(g, forKey: "roll")
        CATransaction.commit()
    }
}

/// How much of the clock shows in a view at `scale` with the nearest window `gap` points from it: none from 90%
/// zoom up or with a window within 8 points, all from 72% down with 32 points of room.
func clockPart(scale: CGFloat, gap: CGFloat) -> CGFloat {
    let part = { (v: CGFloat) -> CGFloat in
        let u = min(max(v, 0), 1)
        return u * u * (3 - 2 * u)
    }
    return min(part((0.9 - scale) / 0.18), part((gap - 8) / 24))
}

#if HOOKS
    var clockTurns = 0
    var clockGrows = false  // main thread
#endif

extension CanvasView {
    private static var cachedFlyClockGap:
        (
            owner: ObjectIdentifier, t0: Double, to: Camera, at: CGPoint, width: CGFloat, gap: CGFloat
        )?

    /// The clock: right of the toolbar, on its line. It is part of the zoom: it grows and fades with the view
    /// itself, frame by frame, as the last window leaves its corner, and goes the same way back. Judging it by
    /// the landing made it come over the page as the flight out of focus began, and go again if a test changed
    /// its mind. At rest and in a pan it is there or not. Each change starts from what you see.
    func layoutClock(zooming: Bool = false) {
        guard let bar = toolbar else { return }
        let clockOn = HotSettings.shared.clock
        let l = timeClock.layer
        guard clockOn else {
            // Do not attach, start timers, register observers, or scan tile gaps while Clock is off.
            timeClock.setPaused(true)
            if l.superlayer != nil, l.opacity != 0 {
                l.removeAllAnimations()
                l.opacity = 0
            }
            return
        }
        if l.superlayer == nil {
            layer!.addSublayer(l)
            timeClock.start(ink: ink)
        }
        let isTop = HotSettings.shared.toolbarPlace != "Left"
        let at =
            isTop
            ? CGPoint(x: Shelf.edge + leftDockClearance(), y: bounds.height - topSafeInset() - 36)
            : CGPoint(x: bar.frame.maxX + 16, y: bar.frame.minY)
        let end = at.x + l.bounds.width + 24
        if l.position != at { l.position = at }
        if outOfSight {
            timeClock.setPaused(true)
            return
        }
        let clockRect = CGRect(origin: at, size: l.bounds.size)
        var k =
            !zenMode && inside == nil && modal == nil && toast == nil && !isFocusedOrSingleTileView()
                && cam.scale < 0.9
                && end
                    < (isTop
                        ? bar.frame.minX
                        : (pickBar?.frame.minX ?? zoneActionBarView?.frame.minX ?? workingScopeChipView?.frame.minX
                            ?? widgets.last?.frame.minX ?? bounds.maxX))
            ? clockPart(scale: cam.scale, gap: clockGap(clockRect, cam)) : 0
        // A flight that ends with a window on its place: the clock does not come for the moment it is free
        // on the way (one zoom, one direction). Cache `fly.to` gap once per flight.
        if k > CGFloat(l.opacity), let f = fly {
            let owner = ObjectIdentifier(self)
            let toGap: CGFloat
            if let hit = Self.cachedFlyClockGap,
                hit.owner == owner, hit.t0 == f.t0, hit.to == f.to, hit.at == at, hit.width == l.bounds.width
            {
                toGap = hit.gap
            } else {
                toGap = clockGap(clockRect, f.to)
                Self.cachedFlyClockGap = (owner, f.t0, f.to, at, l.bounds.width, toGap)
            }
            if clockPart(scale: f.to.scale, gap: toGap) == 0 {
                k = CGFloat(l.opacity)
            }
        }
        if !zooming, k > 0 { k = 1 }
        // Pause the per-minute clock timer while disabled, hidden at >= 90% zoom, or out of sight; unpausing ticks
        // immediately without animation so the displayed minute is always current on return.
        timeClock.setPaused(!clockOn || outOfSight || k <= 0.004)
        guard abs(CGFloat(l.opacity) - k) > 0.004 || (k != CGFloat(l.opacity) && (k == 0 || k == 1)) else { return }
        #if HOOKS
            if (k > CGFloat(l.opacity)) != clockGrows {
                clockGrows.toggle()
                clockTurns += 1
            }  // One zoom, one direction.
        #endif
        let size = calm ? 1 : 0.9 + 0.1 * k
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if zooming {
            // During active zoom/flight frames, update layer properties directly without creating 120 Hz CABasicAnimations.
            if l.animationKeys() != nil { l.removeAllAnimations() }
            l.opacity = Float(k)
            l.transform = CATransform3DMakeScale(size, size, 1)
            return
        }
        let seen = l.presentation()
        for (key, from, to) in [
            ("opacity", CGFloat(seen?.opacity ?? l.opacity), k),
            ("transform.scale", seen?.transform.m11 ?? l.transform.m11, size),
        ] {
            let a = Tokens.spring(key, Tokens.panelOpen)
            a.fromValue = from
            a.toValue = to
            l.add(a, forKey: key)
        }
        l.opacity = Float(k)
        l.transform = CATransform3DMakeScale(size, size, 1)
    }
    /// From the clock to the nearest window in view v, its name strip too. Zero allocations.
    private func clockGap(_ c: CGRect, _ v: Camera) -> CGFloat {
        var least = CGFloat.infinity
        for t in tiles.values {
            guard t.layer.opacity > 0, !t.layer.isHidden else { continue }
            let f = v.toView(t.layer.frame)
            let d = hypot(
                max(f.minX - c.maxX, c.minX - f.maxX, 0),
                max(f.minY - c.maxY, c.minY - f.maxY - CanvasView.header, 0))
            if d < least { least = d }
        }
        for t in outMarks {
            guard t.layer.opacity > 0, !t.layer.isHidden else { continue }
            let f = v.toView(t.layer.frame)
            let d = hypot(
                max(f.minX - c.maxX, c.minX - f.maxX, 0),
                max(f.minY - c.maxY, c.minY - f.maxY - CanvasView.header, 0))
            if d < least { least = d }
        }
        return least
    }
}
