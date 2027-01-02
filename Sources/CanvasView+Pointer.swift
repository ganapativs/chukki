// CanvasView pointer: in and out of a tile, and following the real pointer.
import AppKit

/// Every pointer jump of this app. macOS drops the hand's moves for 0.25 s after a jump (its local events
/// suppression interval). CGAssociateMouseAndMouseCursorPosition ends that only for the app in front, and at a
/// window's edge Chrome is in front, not this app. So the interval itself is set to 0 for this app, once: the hand
/// is free 11 ms after a jump instead of 264 ms (do=holdtest). The call is deprecated, not gone; it is found by
/// name, and a test row fails if it is missing.
#if HOOKS
    var warpHook: ((CGPoint) -> Void)?
    var cursorHook: (() -> CGPoint?)?
#endif
func liveCursorLocation() -> CGPoint? {
    #if HOOKS
        if let hook = cursorHook { return hook() }
    #endif
    return CGEvent(source: nil)?.location
}
func warp(_ p: CGPoint, from preRead: CGPoint? = nil) {
    hand?.aim(nil)  // the next frame, or goIn, says where it is then
    lastWarpTo = p
    #if HOOKS
        if let hook = warpHook {
            lastWarpFrom = nil
            hook(p)
            lastWarp = CACurrentMediaTime()
            return
        }
    #endif
    lastWarpFrom = preRead ?? CGEvent(source: nil)?.location
    let t0 = CACurrentMediaTime()
    CGWarpMouseCursorPosition(p)
    slow("warp: the jump", t0)
    // Skip synchronous CGAssociateMouseAndMouseCursorPosition(1) when suppression interval 0 already succeeded.
    if !noJumpFreezeOK {
        let t1 = CACurrentMediaTime()
        CGAssociateMouseAndMouseCursorPosition(1)
        slow("warp: the hand joined again", t1)
    }
    lastWarp = CACurrentMediaTime()
}
// Main thread: where you last saw the pointer, always a point of your screen: in a tile where it is drawn, never on
// the hidden display.
var seenAt = CGPoint.zero
var lastWarp = 0.0  // main thread: when the pointer last jumped, cleared once landed (!isWarpInFlight)
var lastWarpFrom: CGPoint?  // main thread: cursor position right before warp(), used to distinguish cross-display warps
var lastWarpTo = CGPoint.zero  // main thread: target screen/stage coordinate of the most recent warp()
private let noJumpFreezeOK: Bool = {
    guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSetLocalEventsSuppressionInterval") else {
        log("pointer: CGSetLocalEventsSuppressionInterval not found, a jump may hold the pointer for 0.25 s")
        return false
    }
    let e = unsafeBitCast(f, to: (@convention(c) (Double) -> Int32).self)(0)
    if e != 0 {
        log("pointer: the jump freeze could not be turned off, error \(e)")
        return false
    }
    return true
}()

/// Notification-driven cache of visible auxiliary titled `NSWindow` frames (Settings, alerts) ordered in front of
/// the canvas window so `underPointer(at, tiles: false)` performs zero `NSApp.windows` / `orderedIndex` WindowServer
/// IPC calls and zero heap allocations during 120 Hz `.mouseMoved`.
private final class AuxTitledWindowCache {
    static let shared = AuxTitledWindowCache()
    private struct Entry {
        weak var window: NSWindow?
        var frame: NSRect
        var inFrontOfCanvas: Bool
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private weak var canvasWindow: NSWindow?
    private var started = false
    private var observers: [NSObjectProtocol] = []

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func ensureStarted(canvasWindow cw: NSWindow?) {
        if cw !== canvasWindow {
            canvasWindow = cw
            seedFromCurrentWindows()
        }
        guard !started else { return }
        started = true
        let nc = NotificationCenter.default
        for name in [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeOcclusionStateNotification,
        ] {
            observers.append(
                nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                    guard let self, let win = n.object as? NSWindow else { return }
                    self.handleWindowEvent(win, name: name)
                })
        }
        observers.append(
            nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] n in
                guard let self, let win = n.object as? NSWindow else { return }
                self.entries[ObjectIdentifier(win)] = nil
            })
        seedFromCurrentWindows()
    }

    private func auxInFront(_ aux: NSWindow, of cw: NSWindow) -> Bool {
        aux.level > cw.level || aux.parent === cw || cw.attachedSheet === aux
            || aux.orderedIndex < cw.orderedIndex
    }

    private func seedFromCurrentWindows() {
        entries.removeAll(keepingCapacity: true)
        guard let cw = canvasWindow else { return }
        for win in NSApp.windows
        where win !== cw && win.styleMask.contains(.titled) && win.isVisible && !win.isMiniaturized {
            entries[ObjectIdentifier(win)] = Entry(
                window: win, frame: win.frame, inFrontOfCanvas: win.isKeyWindow || auxInFront(win, of: cw))
        }
    }

    private func handleWindowEvent(_ win: NSWindow, name: Notification.Name) {
        guard win.styleMask.contains(.titled) else { return }
        if win === canvasWindow {
            if name == NSWindow.didBecomeKeyNotification || name == NSWindow.didBecomeMainNotification {
                for k in Array(entries.keys) {
                    guard var e = entries[k], let aux = e.window else {
                        entries[k] = nil
                        continue
                    }
                    e.inFrontOfCanvas = auxInFront(aux, of: win)
                    entries[k] = e
                }
            }
            return
        }
        let key = ObjectIdentifier(win)
        guard win.isVisible, !win.isMiniaturized else {
            entries[key] = nil
            return
        }
        let cw = canvasWindow
        let becameFront =
            name == NSWindow.didBecomeKeyNotification || name == NSWindow.didBecomeMainNotification
            || (name == NSWindow.didChangeOcclusionStateNotification && entries[key] == nil)
        let front = becameFront || (cw.map { auxInFront(win, of: $0) } ?? true)
        entries[key] = Entry(window: win, frame: win.frame, inFrontOfCanvas: front)
    }

    func containsInFront(_ at: CGPoint, of cw: NSWindow?, in view: CanvasView) -> Bool {
        guard let cw else { return false }
        ensureStarted(canvasWindow: cw)
        guard !entries.isEmpty else { return false }
        var stale: [ObjectIdentifier]?
        for (k, e) in entries {
            guard let aux = e.window, aux.isVisible, !aux.isMiniaturized else {
                if stale == nil { stale = [] }
                stale!.append(k)
                continue
            }
            if e.inFrontOfCanvas || aux.level > cw.level {
                if view.convert(cw.convertFromScreen(e.frame), from: nil).contains(at) {
                    stale?.forEach { entries[$0] = nil }
                    return true
                }
            }
        }
        stale?.forEach { entries[$0] = nil }
        return false
    }
}

extension CanvasView {
    /// Window IDs excluded from `lookMenus()` overlap checks (e.g. detached tab tear-off drags).
    static var ignoredOverlapIDs = Set<CGWindowID>()
    private static var resumeChecking = Set<ObjectIdentifier>()
    private static var topAsked = false  // main thread: one question about the window on top at a time
    private static let topQueue = DispatchQueue(label: "chukki.top", qos: .userInteractive)

    /// The answer about one spot is good for the spot the pointer is at now: one panel holds both.
    static func sameSpot(_ panels: [CGRect], _ asked: CGPoint, _ now: CGPoint) -> Bool {
        panels.contains { $0.contains(asked) && $0.contains(now) }
    }
    /// Pure cache-validity rule for `cachedTopWindowIsCanvas`: misses immediately whenever any foreign overlay
    /// panel exists over the canvas, or when the cached probe is older than `maxAge` (0.08 s) or farther than `tolerance` (8 pt).
    static func cachedTopWindowHit(
        cache: (number: Int, point: CGPoint, at: Double), at screenPt: NSPoint, windowNumber me: Int,
        panelsEmpty: Bool, now: Double, maxAge: Double = 0.08, tolerance: CGFloat = 8
    ) -> Bool? {
        guard panelsEmpty else { return nil }
        guard now - cache.at <= maxAge, hypot(cache.point.x - screenPt.x, cache.point.y - screenPt.y) <= tolerance
        else { return nil }
        return cache.number == me
    }

    /// Returns whether the canvas window was topmost near `screenPt` from the recent off-main cache, or `nil` on a miss.
    /// Always misses when any foreign overlay panel is visible over the canvas so Spotlight/Raycast/screenshot overlays
    /// are never bypassed by a stale cached hit.
    func cachedTopWindowIsCanvas(
        at screenPt: NSPoint, maxAge: Double = 0.08, tolerance: CGFloat = 8
    ) -> Bool? {
        guard panels.isEmpty else { return nil }
        guard let me = window?.windowNumber else { return false }
        return Self.cachedTopWindowHit(
            cache: topWindowCache, at: screenPt, windowNumber: me, panelsEmpty: true,
            now: CACurrentMediaTime(), maxAge: maxAge, tolerance: tolerance)
    }

    /// Pure throttling predicate for pixel-exact WindowServer hit-test probes while inside a tile or PiP.
    static func shouldProbeTopWindow(
        now: Double, lastProbeAt: Double, lastProbePoint: CGPoint, currentPoint: CGPoint,
        inFlight: Bool, pressedButtons: Int, force: Bool = false,
        minInterval: Double = 0.020, minMove: CGFloat = 2
    ) -> Bool {
        guard !inFlight, pressedButtons == 0, currentPoint != .zero else { return false }
        if force { return true }
        return hypot(currentPoint.x - lastProbePoint.x, currentPoint.y - lastProbePoint.y) >= minMove
            && now - lastProbeAt >= minInterval
    }

    /// Pure exit gate for a WindowServer hit-test result: only exits on a real foreign window while no button is
    /// held and the cursor has not drifted far from the probed point.
    static func shouldExitForTopWindow(
        topWindow: Int, canvasWindow: Int, pressedButtons: Int, askedAt: CGPoint,
        currentSeenAt: CGPoint, maxDrift: CGFloat = 32
    ) -> Bool {
        topWindow > 0 && topWindow != canvasWindow && pressedButtons == 0
            && hypot(currentSeenAt.x - askedAt.x, currentSeenAt.y - askedAt.y) <= maxDrift
    }

    /// Pure hysteresis guard after exiting onto a foreign floating overlay (e.g. Notification Center banner) so
    /// small hover gaps like a dismiss button never snap the pointer back into the tile underneath.
    static func isInForeignOverlayGrace(
        at p: CGPoint, now: Double, lastHitAt: Double, lastHitPoint: CGPoint,
        grace: Double = 0.28, radius: CGFloat = 32
    ) -> Bool {
        lastHitAt > 0 && now - lastHitAt < grace && hypot(p.x - lastHitPoint.x, p.y - lastHitPoint.y) < radius
    }

    func noteForeignOverlayHit(at cgPoint: CGPoint, now: Double = CACurrentMediaTime()) {
        foreignOverlayHitAt = now
        foreignOverlayHitPoint = cgPoint
    }

    func clearForeignOverlayGrace() {
        foreignOverlayGraceWork?.cancel()
        foreignOverlayGraceWork = nil
        foreignOverlayHitAt = 0
    }

    private func scheduleForeignOverlayGraceRecheck(for t: Tile, edge: Bool) {
        foreignOverlayGraceWork?.cancel()
        let now = CACurrentMediaTime()
        let delay = max(0.02, 0.28 - (now - foreignOverlayHitAt)) + 0.01
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.foreignOverlayGraceWork = nil
            guard self.inside == nil, self.away === t, NSEvent.pressedMouseButtons == 0,
                let curP = CGEvent(source: nil)?.location
            else { return }
            self.backIn(t, curP, edge: edge, syncFallback: false)
        }
        foreignOverlayGraceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func verifyBackInAsync(_ t: Tile, at screenPt: NSPoint, edge: Bool) {
        guard !topWindowFetching, let w = window, w.isVisible else { return }
        let me = w.windowNumber
        topWindowFetching = true
        let pt = CGPoint(x: screenPt.x, y: screenPt.y)
        let top = mainTop()
        let areas = realScreenAreas()
        Self.topQueue.async { [weak self] in
            let n = NSWindow.windowNumber(at: screenPt, belowWindowWithWindowNumber: 0)
            let hasCapture = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? [])
                .contains { isInteractiveScreenCaptureWindow($0, screenAreas: areas) }
            let now = CACurrentMediaTime()
            DispatchQueue.main.async {
                guard let self else { return }
                self.topWindowFetching = false
                self.topWindowCache = (number: n, point: pt, at: now)
                if n > 0 && n != me {
                    self.noteForeignOverlayHit(at: CGPoint(x: pt.x, y: top - pt.y), now: now)
                    return
                }
                guard !hasCapture, CACurrentMediaTime() >= self.shotGuardUntil, !shotKeysDown(),
                    NSEvent.pressedMouseButtons == 0, n == me, self.inside == nil, self.away === t,
                    let curP = CGEvent(source: nil)?.location
                else { return }
                if Self.isInForeignOverlayGrace(
                    at: curP, now: now, lastHitAt: self.foreignOverlayHitAt, lastHitPoint: self.foreignOverlayHitPoint)
                {
                    self.scheduleForeignOverlayGraceRecheck(for: t, edge: edge)
                    return
                }
                self.clearForeignOverlayGrace()
                self.backIn(t, curP, edge: edge, syncFallback: false)
            }
        }
    }

    private func logTopWindowOwner(_ winNum: Int) {
        DispatchQueue.global(qos: .utility).async {
            let who =
                ((CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(max(winNum, 0)))
                    as? [[String: Any]])?
                    .first?[kCGWindowOwnerName as String] as? String) ?? "?"
            log("panel: window \(winNum) of \(who) lies over the page")
        }
    }

    private func handleForeignTopWindow(_ winNum: Int, now: Double) -> Bool {
        let isOwn = NSApp.windows.contains { $0.windowNumber == winNum && $0 !== self.window }
        if !isOwn { noteForeignOverlayHit(at: seenAt, now: now) }
        logTopWindowOwner(winNum)
        return isOwn
    }

    private func probeTopWindowAt(
        _ asked: CGPoint, force: Bool, onHit: @escaping (Int, Double) -> Void
    ) {
        guard let w = window, w.isVisible, asked != .zero else { return }
        let me = w.windowNumber
        let now = CACurrentMediaTime()
        guard
            Self.shouldProbeTopWindow(
                now: now, lastProbeAt: topProbeAt, lastProbePoint: topProbePoint, currentPoint: asked,
                inFlight: Self.topAsked, pressedButtons: NSEvent.pressedMouseButtons, force: force)
        else { return }
        Self.topAsked = true
        topProbeAt = now
        topProbePoint = asked
        let at = NSPoint(x: asked.x, y: mainTop() - asked.y)
        Self.topQueue.async { [weak self] in
            let n = NSWindow.windowNumber(at: at, belowWindowWithWindowNumber: 0)
            let doneAt = CACurrentMediaTime()
            DispatchQueue.main.async {
                Self.topAsked = false
                guard let self else { return }
                self.topWindowCache = (number: n, point: CGPoint(x: at.x, y: at.y), at: doneAt)
                guard
                    Self.shouldExitForTopWindow(
                        topWindow: n, canvasWindow: me, pressedButtons: NSEvent.pressedMouseButtons,
                        askedAt: asked, currentSeenAt: seenAt)
                else { return }
                onHit(n, doneAt)
            }
        }
    }

    func probeTopWindow(over t: Tile, force: Bool = false) {
        probeTopWindowAt(seenAt, force: force) { [weak self] n, doneAt in
            guard let self, self.inside === t, let p = CGEvent(source: nil)?.location else { return }
            let isOwn = self.handleForeignTopWindow(n, now: doneAt)
            self.goOut(t, p, why: isOwn ? "own window" : "other window")
        }
    }

    private func probeTopWindowForPip(at asked: CGPoint) {
        probeTopWindowAt(asked, force: false) { [weak self] n, doneAt in
            guard let self, self.pipInside else { return }
            _ = self.handleForeignTopWindow(n, now: doneAt)
            self.leavePip(to: seenAt)
        }
    }

    /// Pure off-stage exit warp resolver: when the live cursor is already on a real display, only warps if an
    /// in-flight stage warp must be cancelled (returning `cursor`, never stale `seenAt`). Returns `nil` when no warp
    /// is needed so exits never snap the pointer backwards to a stale position.
    static func resolveOffStageExitWarp(
        cursor: CGPoint, stageBounds: Area, lastWarp: Double, lastWarpTo: CGPoint,
        lastWarpFrom: CGPoint?, now: Double
    ) -> CGPoint? {
        guard !stageBounds.isEmpty, !stageBounds.contains(cursor) else { return nil }
        if isWarpInFlight(
            at: cursor, lastWarp: lastWarp, lastWarpTo: lastWarpTo, now: now,
            lastWarpFrom: lastWarpFrom, stageBounds: stageBounds),
            stageBounds.contains(lastWarpTo)
        {
            return cursor
        }
        return nil
    }

    /// The pointer comes back from the hidden display, to the spot where you see it: only your hand moves the
    /// pointer you see.
    func leaveTile(why: String = #function, yours: Bool = false) {
        topWindowCache = (0, .zero, -99)
        guard let t = inside else {
            if !yours { hold = holdStep(hold, .end) }
            return
            // you asked to leave (a key, a gesture, the overview): moving over the window again does
            // not go in, and no 2 s look takes you back
        }
        let cur = CGEvent(source: nil)?.location
        if let cur, !stageBounds.isEmpty, !stageBounds.contains(cur) {
            let cancel = Self.resolveOffStageExitWarp(
                cursor: cur, stageBounds: stageBounds, lastWarp: lastWarp,
                lastWarpTo: lastWarpTo, lastWarpFrom: lastWarpFrom, now: CACurrentMediaTime())
            endInside(why: why, to: cancel ?? cur, yours: yours)
            if let cancel { warp(cancel) }
            seenAt = cur
            return
        }
        let to = cur.flatMap { onCanvas(t, $0) }
        endInside(why: why, to: to, yours: yours)
        if let to {
            warp(to, from: cur)
            seenAt = to
        }
    }
    /// True while a recent `warp(_:)` to `lastWarpTo` has not yet landed in WindowServer.
    /// Cross-display warps (where `lastWarpFrom` and `lastWarpTo` lie on opposite sides of `stageBounds`) settle as
    /// soon as `p` reaches the target display side so fast (> 4 pt/frame) hand motion does not hold `warpInFlight`
    /// for 60 ms; same-display warps use `settleRadius`.
    static func isWarpInFlight(
        at p: CGPoint, lastWarp: Double, lastWarpTo: CGPoint, now: Double,
        lastWarpFrom: CGPoint? = nil, stageBounds: Area? = nil,
        window: Double = 0.06, settleRadius: CGFloat = 4
    ) -> Bool {
        guard lastWarp > 0, now - lastWarp < window else { return false }
        if let stage = stageBounds, !stage.isEmpty {
            let pOnStage = stage.contains(p)
            let toOnStage = stage.contains(lastWarpTo)
            if pOnStage != toOnStage { return true }
            if let from = lastWarpFrom, stage.contains(from) != toOnStage {
                return false
            }
        }
        return hypot(p.x - lastWarpTo.x, p.y - lastWarpTo.y) > settleRadius
    }

    /// True when `p` slipped off-stage through the shared display-join corner onto the opposite real-display
    /// corner far (`> 120 pt`) from the visible cursor `seenAt`.
    static func isDisplayCornerSlip(
        at p: CGPoint, seenAt: CGPoint, stageBounds: Area, realRects: [CGRect]
    ) -> Bool {
        guard seenAt != .zero, hypot(p.x - seenAt.x, p.y - seenAt.y) > 120,
            !stageBounds.isEmpty, !stageBounds.contains(p)
        else { return false }
        let stageCorners = stageBounds.each.flatMap { s in
            [
                CGPoint(x: s.minX, y: s.minY), CGPoint(x: s.maxX, y: s.minY),
                CGPoint(x: s.minX, y: s.maxY), CGPoint(x: s.maxX, y: s.maxY),
            ]
        }
        for real in realRects {
            let corners = [
                CGPoint(x: real.minX, y: real.minY), CGPoint(x: real.maxX, y: real.minY),
                CGPoint(x: real.minX, y: real.maxY), CGPoint(x: real.maxX, y: real.maxY),
            ]
            for c in corners where hypot(p.x - c.x, p.y - c.y) <= 24 {
                if stageCorners.contains(where: { hypot(c.x - $0.x, c.y - $0.y) <= 4 }) {
                    return true
                }
            }
        }
        return false
    }

    /// Captures the visible screen coordinate of the cursor in `t` before a stage, crop, size, or camera transition.
    func currentScreenPointerForReanchor(_ t: Tile) -> CGPoint? {
        guard inside === t else { return nil }
        if let p = liveCursorLocation(), stageBounds.contains(p),
            !Self.isWarpInFlight(
                at: p, lastWarp: lastWarp, lastWarpTo: lastWarpTo, now: CACurrentMediaTime(),
                lastWarpFrom: lastWarpFrom, stageBounds: stageBounds),
            let q = onCanvas(t, p, atStage: p)
        {
            return q
        }
        if seenAt != .zero { return seenAt }
        return liveCursorLocation().flatMap { onCanvas(t, $0) }
    }

    /// Warps the real pointer into `t`'s current stage rect so the visible cursor stays anchored at `keep`,
    /// preserves `seenAt = keep`, and immediately re-aims `hand` against the final `HandMap`.
    @discardableResult
    func reanchorPointerPreservingSeenAt(_ t: Tile, keep: CGPoint) -> CGPoint? {
        guard inside === t, keep != .zero, let r = place(t), r.width > 4, r.height > 4,
            let raw = onStage(t, keep)
        else { return nil }
        let q = CGPoint(
            x: min(max(raw.x, r.minX + 2), r.maxX - 2),
            y: min(max(raw.y, r.minY + 2), r.maxY - 2))
        warp(q)
        seenAt = keep
        let map = handMap(t, r)
        let pos = map.onGlass(map.drawn(q))
        if let hand {
            hand.setPosition(pos)
        } else {
            cursor.position = pos
        }
        cursor.isHidden = false
        hand?.aim(map)
        return q
    }

    /// Exits `inside` cleanly while keeping the cursor pinned at its visible screen point `seenAt` (`yours: true`),
    /// used before display or slot mutations shift the stage geometry under the pointer.
    func releaseInsidePreservingSeenAt(why: String) {
        guard let t = inside else { return }
        if let cur = liveCursorLocation(), !stageBounds.isEmpty, !stageBounds.contains(cur) {
            let cancel = Self.resolveOffStageExitWarp(
                cursor: cur, stageBounds: stageBounds, lastWarp: lastWarp,
                lastWarpTo: lastWarpTo, lastWarpFrom: lastWarpFrom, now: CACurrentMediaTime())
            endInside(why: why, to: cancel ?? cur, yours: true)
            if let cancel { warp(cancel) }
            seenAt = cur
            return
        }
        let keep = currentScreenPointerForReanchor(t) ?? (seenAt != .zero ? seenAt : nil)
        endInside(why: why, to: keep, yours: true)
        if let keep {
            warp(keep)
            seenAt = keep
        }
    }

    /// Where the pointer at stage point p is drawn on your screen (screen points), 2 points inside the canvas.
    func onCanvas(_ t: Tile, _ p: CGPoint, seen: Bool = true, atStage: CGPoint? = nil) -> CGPoint? {
        guard let r = place(t), let win = window else { return nil }
        // Never feed an off-stage real-screen point into stage-relative `drawn()`, which would clamp to `(2, 2)`.
        if !stageBounds.isEmpty, !stageBounds.contains(p) {
            if seen && t === inside, let hs = hand?.seen(at: atStage) {
                let q = win.convertPoint(
                    toScreen: convert(
                        CGPoint(x: min(max(hs.x, 2), bounds.maxX - 2), y: min(max(hs.y, 2), bounds.maxY - 2)), to: nil))
                return CGPoint(x: q.x, y: mainTop() - q.y)
            }
            return seenAt != .zero && !stageBounds.contains(seenAt) ? seenAt : p
        }
        let at = (seen && t === inside ? hand?.seen(at: atStage) : nil) ?? drawn(p, t, r)
        let q = win.convertPoint(
            toScreen: convert(
                CGPoint(x: min(max(at.x, 2), bounds.maxX - 2), y: min(max(at.y, 2), bounds.maxY - 2)), to: nil))
        return CGPoint(x: q.x, y: mainTop() - q.y)
    }
    /// Every end of "the pointer is in a window" comes here, and its row says why (exitWhys). inside's didSet
    /// writes why=unknown for any other. `to`: where goOut puts the pointer, for the same row. yours: the
    /// window stays yours (goOut); otherwise nothing is.
    func endInside(why: String, to: CGPoint? = nil, yours: Bool = false) {
        guard let t = inside else { return }
        let w = exitWord(why)
        pageDown = nil  // a press that ends outside is no click
        pageDownDragCount = nil
        forwardingPageScroll = false
        logBar(
            "out: window \(t.id) why=\(w)\(exitWhys.contains(w) ? "" : " (not in exitWhys)")\(to.map { " to \(Int($0.x)),\(Int($0.y))" } ?? "")",
            stageIDs)
        // Clear cached system overlay frames for the exited tile so stale rects never hold future visits.
        clearOverlayPopupFrames(for: t.id)
        exiting = true
        hold = holdStep(hold, yours ? .out : .end)
        exiting = false
        layoutRing()
        syncPointerActive()
        cursor.isHidden = true  // Hidden with the warp, not one tick later, so no frame shows two pointers.
    }
    /// Out of tile t not by your ask (another app in front, the system's screenshot): `leave` takes the pointer
    /// out and keeps the spot. Back in front within 20 s with no hand moving the pointer, it goes back into the
    /// window at that spot, no click.
    func leaveForAWhile(_ t: Tile, _ p: CGPoint, leave: () -> Void) {
        let uv = place(t).map { r in
            (min(max((p.x - r.minX) / r.width, 0), 1), min(max((p.y - r.minY) / r.height, 0), 1))
        }  // no place: yours, with no spot to go back to
        leave()
        let parked = seenAt != .zero ? seenAt : (CGEvent(source: nil)?.location ?? .zero)
        hold = holdStep(
            hold,
            .paused(
                t,
                uv.map {
                    Spot(u: $0.0, v: $0.1, at: parked, since: CACurrentMediaTime())
                }))  // at: where `leave` put the pointer
    }
    func held(_ t: Tile) -> Bool {
        Tile.lock.lock()
        defer { Tile.lock.unlock() }
        return t.holdTill == .max
    }  // its window is still out of its place (full screen)
    /// Back into the window `leaveForAWhile` left, if nothing else happened since (see there). Called when this
    /// app or Chrome comes to the front, and every 2 s. Checks motion guard first and runs the screencapture
    /// `CGWindowListCopyWindowInfo` query off the main thread so it never stalls a 120 Hz frame.
    func resumeTile() {
        guard fly == nil, steering == nil, drag == nil, resizing == nil else { return }
        guard case .away(let t, let s?) = hold else { return }
        guard CACurrentMediaTime() - s.since < 20 else {
            hold = holdStep(hold, .spotDone)
            return
        }  // another app stayed in front: forget the spot, and the window list below every 2 s
        guard !shotCornerActive, shotThumbnailRects.isEmpty,
            CACurrentMediaTime() >= shotThumbnailGraceUntil,
            CACurrentMediaTime() >= shotGuardUntil, !shotKeysDown(),
            NSEvent.pressedMouseButtons == 0
        else {
            return
        }
        // Run 30: this app came to the front before its Space was on screen. Not yet: wait (the Space
        // change and the 2 s look ask again). Over: forget the spot.
        if window?.isOnActiveSpace != true || !(NSApp.isActive || familyFront) || held(t) { return }
        let ownerKey = ObjectIdentifier(self)
        guard Self.resumeChecking.insert(ownerKey).inserted else { return }
        let tileID = t.id
        let me = window?.windowNumber ?? 0
        let nsPt = NSEvent.mouseLocation
        let areas = realScreenAreas()
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let hasCapture = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? [])
                .contains { isInteractiveScreenCaptureWindow($0, screenAreas: areas) }
            let canvasOnTop = me > 0 && NSWindow.windowNumber(at: nsPt, belowWindowWithWindowNumber: 0) == me
            DispatchQueue.main.async {
                Self.resumeChecking.remove(ownerKey)
                guard let self, !hasCapture, canvasOnTop,
                    self.shotThumbnailRects.isEmpty,
                    CACurrentMediaTime() >= self.shotThumbnailGraceUntil,
                    CACurrentMediaTime() >= self.shotGuardUntil, !shotKeysDown(),
                    NSEvent.pressedMouseButtons == 0,
                    self.fly == nil, self.steering == nil, self.drag == nil, self.resizing == nil,
                    case .away(let curTile, let curSpot?) = self.hold, curTile.id == tileID, curSpot == s,
                    self.window?.isOnActiveSpace == true, NSApp.isActive || self.familyFront, !self.held(curTile)
                else { return }
                self.topWindowCache = (number: me, point: CGPoint(x: nsPt.x, y: nsPt.y), at: CACurrentMediaTime())
                let p = CGEvent(source: nil)?.location ?? .zero
                self.hold = holdStep(self.hold, .spotDone)
                guard hypot(p.x - curSpot.at.x, p.y - curSpot.at.y) < 40, self.tiles[curTile.id] === curTile,
                    curTile.staged, curTile.paused != .minimized, self.modal == nil, self.newWindowPopover == nil
                else { return }  // minimized: its window is in the Dock
                log("resume: back in window \(curTile.id) after a moment out you did not ask for")
                // Re-enter at the pointer's actual current screen location so the visible cursor never jumps back.
                self.backIn(curTile, p, edge: true)
            }
        }
    }
    /// The window left its place under your click (you dragged it by its tabs): it goes back. Not a page in full
    /// screen: it fills its display, and no look brings a page back (stageIt). Looked for, its tile would say "still
    /// opening" to every click until the full screen ends.
    func lookAgain(_ t: Tile) {
        guard tiles[t.id] === t, page?.id != t.id else { return }
        t.staged = false
        stageIt(t)
    }
    /// True when `goIn` can warp and aim the cursor immediately before running full-canvas `updateLOD(force: true)`
    /// because the target tile already owns a live unpaused stream.
    static func shouldDeferLODOnGoIn(hasActiveStream: Bool, paused: Paused?, lod: LOD) -> Bool {
        hasActiveStream && paused == nil && lod.fps > 0 && lod.res > 0
    }
    /// Broadened `goIn` deferral used on Space-return and suspended tiles: defers full-canvas `updateLOD(force: true)`
    /// to the next main turn for any unpaused tile while waking only the target tile right after `warp(target)`.
    static func shouldDeferSuspendedLODOnGoIn(paused: Paused?) -> Bool {
        paused == nil
    }

    // The pointer goes into the tile: the real pointer jumps to the same point of the real window on the stage.
    // u, v = where in the tile, 0...1 from its top-left. From then on every move, click, scroll and key is
    // Chrome's own.
    func goIn(_ t: Tile, u: CGFloat, v: CGFloat, click allowed: Bool = true, fly: Bool = true) {
        guard !shotCornerActive, CACurrentMediaTime() >= shotGuardUntil, !shotKeysDown() else { return }
        guard t.paused != .concealed else { return }  // a page you cannot see gets no pointer (Conceal.swift)
        guard t.staged, let r = place(t) else {
            log("in: window \(t.id) is not at its place on the stage yet: no way in")
            guard t.window != nil else { return showToast(Copy.Toast.stillOpening) }
            if launchPill != nil { revealLaunchPillIfNeeded() }
            // you go in as soon as it is there (reached): after a lid close that is a moment. Only a longer wait says so
            let now = CACurrentMediaTime()
            goInSoon = (t.id, u, v, now, cam)
            if now - t.stageAt > 1 { stageIt(t) }
            return DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, let w = self.goInSoon, w.at == now else { return }
                self.showToast(Copy.Toast.stillOpening)
            }
        }
        goInSoon = nil
        clearContextDropRing()
        clearOverviewFocus()
        coachStep("coachClicked")  // Toast.swift
        // At any zoom a click is a click in the page, and the view stays. The title, a key, the map and the
        // focus mark fly. In the last 5% of a flight (fly.near) it is a click too: the flight lands, and
        // whenFocused sends it after the activation.
        let click = allowed && (self.fly.map { $0.near } ?? true)
        // Earlier in a flight (four fingers, then a quick click): the view goes on to where it was going,
        // the window gets the keyboard, and the pointer stays in your hand and goes in at the landing
        // (tick). Where the window will not be under your hand then (a flight into another window), the
        // flight bends to it.
        guard click || !fly else {
            let f = cam.toView(t.layer.frame)
            let p = CGPoint(x: f.minX + u * f.width, y: f.maxY - v * f.height)
            if self.fly.map({ $0.to.toView(t.layer.frame).contains(p) }) == true { focusOn(t) } else { jump(to: t) }
            // no click is lost: it goes to the point of the page you clicked when the view has landed
            // (frame)
            if allowed { flightClick = (t, u, v, CACurrentMediaTime()) }
            return
        }
        let t0 = CACurrentMediaTime()
        defer { slow("way in", t0) }
        Tile.noteDirectInput(scroll: false, at: t0)
        shotPreservingWideTileID = nil
        let focusChangedHere = focus !== t
        let preWarpFrom: CGPoint? = (seenAt != .zero && !stageBounds.contains(seenAt)) ? seenAt : nil
        // Coalesce quitHeld + fadeBars once across hold and focus transitions inside goIn.
        inGoIn = true
        pageDown = nil
        pageDownDragCount = nil
        grab = nil
        capBaselinePending = true
        // before focusOn: its pass gives this tile its full rate, at once at rest, at 95% of a flight
        // (tick)
        hold = holdStep(hold, .enter(t))
        syncPointerActive()
        Backgrounds.stopParallaxSpring()
        let deferLOD =
            Self.shouldDeferLODOnGoIn(hasActiveStream: t.hasActiveStream, paused: t.paused, lod: t.lod)
            || Self.shouldDeferSuspendedLODOnGoIn(paused: t.paused)
        focusOn(t, deferLOD: deferLOD, knownYours: true, verifyFocus: !click, deferBars: true, reuseActiveFront: !click)
        let focusCompleted = !inGoIn
        inGoIn = false
        if !focusChangedHere || !focusCompleted { quitHeld() }
        guard t.paused == nil else {
            fadeBars()
            hold = holdStep(hold, .out)
            syncPointerActive()
            return
        }
        let liveRect = place(t) ?? r
        let target = spot(t, u, v, in: liveRect)
        wake()
        let pos = drawn(target, t, liveRect)
        if let hand {
            hand.setPosition(pos)
        } else {
            cursor.position = pos
        }
        cursor.isHidden = false  // before the jump: no frame without a pointer
        resetTransparentCursorToArrow()
        warp(target, from: preWarpFrom)
        let targetHz = page?.id == t.id ? min(effectiveMaxHz, 60) : effectiveMaxHz
        if deferLOD, !Tile.held, !t.rests,
            t.lod.fps == 0 || t.lod.fps < targetHz || t.lod.res < 1.0 || t.offSpaceSlow
        {
            let wasSlow = t.offSpaceSlow
            if wasSlow { t.offSpaceSlow = false }
            let targetLOD = LOD(res: 1.0, fps: targetHz)
            t.wanted = targetLOD
            if !t.setLOD(targetLOD, priority: true), wasSlow, t.lod != targetLOD {
                t.offSpaceSlow = true
            }
        }
        hand?.aim(handMap(t, liveRect))
        inAt = CACurrentMediaTime()
        if let q = onCanvas(t, target, seen: false) { seenAt = q }
        // Defer bar fade until right after cursor warp + aim so cursor lands in < 2 ms.
        fadeBars()
        logBar(
            "in: window \(t.id) at \(Int(target.x - liveRect.minX)),\(Int(target.y - liveRect.minY)) zoom \(Int(cam.scale * 100))% click=\(click)",
            stageIDs)
        if click { sendClick(t, u: u, v: v) }
        if deferLOD {
            DispatchQueue.main.async { [weak self] in
                guard let self, !Tile.quitting else { return }
                self.updateLOD(force: true)
                self.deferUnstagedLaunchStreams()
            }
        }
    }
    /// Narrower 2 pt edge band in Near-Full so brushing a scrollbar or sidebar does not bounce out of the tile;
    /// Overview and Split keep the 4 pt band for resize grips and Focus/PageFull keep their own rules.
    func pageEdgeBand(for t: Tile) -> CGFloat {
        !fills(t) && splitPair == nil && cam.near(tileView(t)) ? nearFullEdgeBand : edgeBand
    }
    /// Adds 2 pt of entry hysteresis over the exit band so re-entering never lands on the tab-strip exit edge.
    static func backInBand(edgeBand: CGFloat) -> CGFloat { edgeBand + 2 }
    /// A point of the window on the stage, never on Chrome's resize border.
    private func spot(_ t: Tile, _ u: CGFloat, _ v: CGFloat, in r: CGRect) -> CGPoint {
        let x = min(max(u, 0), 1) * r.width
        let y = min(max(v, 0), 1) * r.height
        if page?.id == t.id {
            return CGPoint(
                x: r.minX + min(max(x, 1), max(1, r.width - 2)),
                y: r.minY + min(max(y, 1), max(1, r.height - 2)))
        }
        let whole = edgeToEdge(t)
        let e = Self.backInBand(edgeBand: pageEdgeBand(for: t))
        return CGPoint(
            x: r.minX + (whole ? edgeIn(x, r.width) : min(max(x, e), r.width - e)),
            y: r.minY + (whole ? edgeIn(y, r.height) : min(max(y, e), r.height - e)))
    }
    /// True when a `foreignOver` click blocker is another Chukki tile sharing the same stage slot on the first
    /// attempt, warranting one re-raise + 100 ms click retry instead of silently dropping the user's click.
    static func shouldRetrySameSlotClickBlocker(
        blockerID: CGWindowID?,
        targetID: CGWindowID,
        sameSlotTileIDs: Set<CGWindowID>,
        attempt: Int
    ) -> Bool {
        guard attempt == 0, let blockerID, blockerID != targetID else { return false }
        return sameSlotTileIDs.contains(blockerID)
    }

    /// Your click at that point of the page, as soon as the window has the keyboard.
    /// Overlaps the off-main `foreignOverInfo` check with `whenFocused` so the click fires immediately upon focus,
    /// and retries once (100 ms later after re-raising `t`) if another Chukki tile on the same stage slot lies over it.
    func sendClick(_ t: Tile, u: CGFloat, v: CGFloat, attempt: Int = 0) {
        let initialPid = t.shown != nil ? t.pid : nil
        let initialTarget = place(t).map { spot(t, u, v, in: $0) }
        let tileOwnerPID = t.pid
        let deferOverlapUntilRaised = sharesPlace(t)
        let sameSlotIDs = Set(tiles.values.filter { $0 !== t && samePlace($0, t) }.map(\.id))
        let handleBlocker: ((description: String, blockerID: CGWindowID?)) -> Void = { [weak self, weak t] hit in
            guard let self, let t else { return }
            if Self.shouldRetrySameSlotClickBlocker(
                blockerID: hit.blockerID, targetID: t.id, sameSlotTileIDs: sameSlotIDs, attempt: attempt)
            {
                log(
                    "in: window \(t.id): same-slot sibling \(hit.description) lies over click, re-raising and retrying once"
                )
                if let ax = t.ax {
                    focusQueue.async { AXUIElementPerformAction(ax, kAXRaiseAction as CFString) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self, weak t] in
                    guard let self, let t, self.inside === t else { return }
                    self.sendClick(t, u: u, v: v, attempt: attempt + 1)
                }
                return
            }
            log("in: window \(t.id): \(hit.description) lies over the click on the stage, no click sent")
        }
        let lock = NSLock()
        var overlapDone = false
        var overlapResult: (description: String, blockerID: CGWindowID?)?
        var focusDone = false
        var focusReady = false
        var dispatched = false
        let tryDispatch = { [weak self] in
            lock.lock()
            guard !dispatched, focusDone, overlapDone else {
                lock.unlock()
                return
            }
            dispatched = true
            let ready = focusReady
            let other = overlapResult
            lock.unlock()
            DispatchQueue.main.async {
                guard let self else { return }
                guard ready, self.inside === t, let r = self.place(t) else {
                    return log("in: window \(t.id) did not get the focus, or the pointer left it: no click sent")
                }
                if let other {
                    return handleBlocker(other)
                }
                let target = self.spot(t, u, v, in: r)
                self.madeClick(at: target) { self.inside === t }
            }
        }
        if !deferOverlapUntilRaised, let target = initialTarget {
            DispatchQueue.global(qos: .userInteractive).async {
                let other = foreignOverInfo(t.id, pid: initialPid, tileOwnerPID: tileOwnerPID, at: target)
                lock.lock()
                overlapResult = other
                overlapDone = true
                lock.unlock()
                tryDispatch()
            }
        } else {
            overlapDone = true
        }
        whenFocused(t) { [weak self] ready in
            if deferOverlapUntilRaised, ready, let self, self.inside === t, let r = self.place(t) {
                let target = self.spot(t, u, v, in: r)
                let postPid = t.shown != nil ? t.pid : nil
                DispatchQueue.global(qos: .userInteractive).async {
                    let other = foreignOverInfo(t.id, pid: postPid, tileOwnerPID: tileOwnerPID, at: target)
                    DispatchQueue.main.async {
                        guard self.inside === t else {
                            return log(
                                "in: window \(t.id) did not get the focus, or the pointer left it: no click sent")
                        }
                        if let other {
                            return handleBlocker(other)
                        }
                        self.madeClick(at: target) { self.inside === t }
                    }
                }
                return
            }
            lock.lock()
            focusReady = ready
            focusDone = true
            lock.unlock()
            tryDispatch()
        }
    }
    /// After your press on the canvas, or a menu. A click brings this app to the front as you let go; a drag
    /// and a right-click do not, so this app thinks it is active while the Mac still says Chrome is. So the
    /// front is asked for. The small video gives it back at once: you were typing in a window and go on there.
    /// True when `endPress()` may reactivate Chukki after a click or drag release. Never reactivates while the
    /// pointer is already inside a tile or while a `bringFront()` raise is in flight for the clicked tile.
    static func shouldEndPressReactivate(appActive: Bool, frontIsSelf: Bool, inside: Bool, raising: Int) -> Bool {
        appActive && !frontIsSelf && !inside && raising == 0
    }
    func endPress() {
        guard
            Self.shouldEndPressReactivate(
                appActive: NSApp.isActive,
                frontIsSelf: NSWorkspace.shared.frontmostApplication == .current,
                inside: inside != nil,
                raising: raising)
        else { return }
        NSApp.activate(ignoringOtherApps: true)
        guard mini?.letGoAt ?? 0 > CACurrentMediaTime() - 0.5, let t = focus, !isConcealed(t) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if self.focus === t, self.modal == nil, self.newWindowPopover == nil, self.renaming == nil, NSApp.isActive {
                t.app?.activate()
            }
        }
    }
    /// Pure step-gating rule for synthetic clicks: `.mouseMoved` and `.leftMouseDown` require `still()`, while
    /// `.leftMouseUp` MUST always fire once `.leftMouseDown` was posted so leaving a tile mid-click never leaves
    /// the browser with a stuck left button.
    static func shouldPostMadeClickStep(type: CGEventType, still: Bool, downPosted: Bool) -> Bool {
        switch type {
        case .leftMouseUp:
            return downPosted
        default:
            return still
        }
    }

    private final class MadeClickState: @unchecked Sendable {
        private let lock = NSLock()
        private var _downPosted = false
        private var _upPosted = false
        var downPosted: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _downPosted
        }
        func markDown() {
            lock.lock()
            _downPosted = true
            lock.unlock()
        }
        /// Atomically claims the single paired `.leftMouseUp` delivery once `.leftMouseDown` has been posted.
        func claimUp() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard _downPosted, !_upPosted else { return false }
            _upPosted = true
            return true
        }
    }

    /// A click made by this app at p (screen points): move, down 4 ms later, up 16 ms after that (spaced enough
    /// so macOS never coalesces down and up). `still` is asked before move and down; once `.leftMouseDown` is
    /// posted, `.leftMouseUp` is always paired so the target browser is never left holding a stuck drag.
    func madeClick(
        at p: CGPoint,
        delays: [Double] = [0, 0.004, 0.020],
        post: ((CGEventType, CGPoint) -> Void)? = nil,
        while still: @escaping () -> Bool
    ) {
        let state = MadeClickState()
        let postFallbackUp: () -> Void = { [weak self] in
            guard state.claimUp() else { return }
            if let post {
                post(.leftMouseUp, p)
                return
            }
            guard
                let e = CGEvent(
                    mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)
            else { return }
            e.post(tap: .cghidEventTap)
            if let self, self.inside == nil, !self.stageBounds.isEmpty, seenAt != .zero,
                !self.stageBounds.contains(seenAt)
            {
                warp(seenAt)
            }
        }
        for (i, type) in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp].enumerated() {
            let delay = i < delays.count ? delays[i] : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                let stillNow = still()
                guard Self.shouldPostMadeClickStep(type: type, still: stillNow, downPosted: state.downPosted) else {
                    return
                }
                if let post {
                    if type == .leftMouseDown { state.markDown() }
                    if type == .leftMouseUp, !state.claimUp() { return }
                    post(type, p)
                    return
                }
                if type == .leftMouseUp, !stillNow {
                    postFallbackUp()
                    return
                }
                guard
                    let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
                else { return }
                if let hand {
                    hand.putAsync(p) {
                        if type == .leftMouseDown { state.markDown() }
                        if type == .leftMouseUp, !state.claimUp() { return }
                        e.post(tap: .cghidEventTap)
                    }
                    // If `hand.aim(nil)` cancelled `putAsync` mid-flight during a tile exit, pair the mouse-up directly.
                    if type == .leftMouseUp {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
                            postFallbackUp()
                        }
                    }
                } else {
                    if type == .leftMouseDown { state.markDown() }
                    if type == .leftMouseUp, !state.claimUp() { return }
                    e.post(tap: .cghidEventTap)
                }
            }
        }
    }

    /// Over the edge the pointer comes onto the canvas, but the window stays yours: back over it, it goes
    /// straight in with no click. Only a click outside or the overview clears `away`; a jump makes the window
    /// it goes to yours (focusOn). Not while the view flies, or the pointer you see would ride along with the
    /// tile. In and out use the same line (inPage): with 6 in and 4 out the pointer crossed a band of 10 points
    /// twice at each edge. Returns whether the pointer went in. edge: a scroll at the window's edge is the
    /// page's too.
    /// Pure grace check after releasing to a physical screen edge for Dock, Menu Bar, Hot Corners, or Universal Control:
    /// suppresses `backIn` for 0.4 s while the cursor stays within 6 pt of the released edge.
    static func isInEdgeReleaseGrace(
        at p: CGPoint, now: Double, releasedAt: Double, edgeX: CGFloat?, edgeY: CGFloat?,
        grace: Double = 0.4, margin: CGFloat = 6
    ) -> Bool {
        guard now - releasedAt < grace else { return false }
        if let x = edgeX, abs(p.x - x) <= margin { return true }
        if let y = edgeY, abs(p.y - y) <= margin { return true }
        return false
    }

    /// Header strip parts whose click acts on the focused tile without releasing focus.
    static func headerActionKeepsFocus(_ part: String) -> Bool {
        ["shot", "rec", "recBadge", "more", "state", "title"].contains(part)
    }

    /// True when a left-click lands in the narrow decorative gutter right outside a Near-Full tile (and not on
    /// another tile), so brushing the edge and clicking does not drop focus and make the next scroll pan the canvas.
    static func shouldKeepNearFullFocusOnMarginClick(
        isNearFull: Bool, tileViewRect: CGRect, clickViewPoint: CGPoint, onOtherTile: Bool, margin: CGFloat = 28
    ) -> Bool {
        isNearFull && !onOtherTile && !tileViewRect.contains(clickViewPoint)
            && tileViewRect.insetBy(dx: -margin, dy: -margin).contains(clickViewPoint)
    }

    private func isOnFocusedHeaderAction(at pt: CGPoint) -> Bool {
        guard let t = away ?? focus, headerTile(at: pt) === t else { return false }
        return Self.headerActionKeepsFocus(headerPart(t, pt))
    }

    /// Extended edge-pin guard after `goOutAtExactEdge`: while the cursor stays pinned within `<= 3 pt` of the
    /// released physical display edge (waiting for macOS auto-hidden Dock, Menu Bar, or Hot Corner, which can take
    /// 0.5-0.7 s), keep `backIn` suppressed up to `maxHold` (5 s). Cleared immediately once the pointer moves inward.
    static func isPinnedToReleasedEdge(
        at p: CGPoint, now: Double, releasedAt: Double, edgeX: CGFloat?, edgeY: CGFloat?,
        maxHold: Double = 5.0, pinMargin: CGFloat = 3
    ) -> Bool {
        guard releasedAt > 0, now - releasedAt < maxHold else { return false }
        if let x = edgeX, abs(p.x - x) <= pinMargin { return true }
        if let y = edgeY, abs(p.y - y) <= pinMargin { return true }
        return false
    }

    /// Pure pre-entry screenshot/button/edge gate shared by `backIn` and tests.
    /// Foreign floating overlays are rejected via live `NSWindow.windowNumber(at:) == me` rather than stale `panels`.
    static func mayAttemptBackIn(
        at p: CGPoint, now: Double, shotGuardUntil: Double, shotKeysHeld: Bool, pressedButtons: Int,
        edgeReleaseAt: Double, edgeX: CGFloat?, edgeY: CGFloat?, shotCornerActive: Bool = false,
        shotThumbnailActive: Bool = false, panelRescueActive: Bool = false, foreignOverlayGrace: Bool = false
    ) -> Bool {
        !shotCornerActive && !shotThumbnailActive && !panelRescueActive && !foreignOverlayGrace
            && now >= shotGuardUntil && !shotKeysHeld && pressedButtons == 0
            && !isInEdgeReleaseGrace(at: p, now: now, releasedAt: edgeReleaseAt, edgeX: edgeX, edgeY: edgeY)
            && !isPinnedToReleasedEdge(at: p, now: now, releasedAt: edgeReleaseAt, edgeX: edgeX, edgeY: edgeY)
    }

    /// Pure scroll re-entry guard near recent foreign overlays (e.g. Notification Center two-finger swipe dismiss).
    static func shouldBlockScrollReentryForForeignOverlay(
        inForeignGrace: Bool, liveTopWindow: Int, canvasWindow: Int
    ) -> Bool {
        inForeignGrace || (canvasWindow > 0 && liveTopWindow > 0 && liveTopWindow != canvasWindow)
    }

    @discardableResult func backIn(
        _ t: Tile, _ p: CGPoint, edge: Bool = false, syncFallback: Bool = true, ignoreThumbnail: Bool = false,
        ignoreForeignGrace: Bool = false
    ) -> Bool {
        let now = CACurrentMediaTime()
        if ignoreForeignGrace {
            clearForeignOverlayGrace()
        }
        let inForeignGrace =
            !ignoreForeignGrace
            && Self.isInForeignOverlayGrace(
                at: p, now: now, lastHitAt: foreignOverlayHitAt, lastHitPoint: foreignOverlayHitPoint)
        guard
            Self.mayAttemptBackIn(
                at: p, now: now, shotGuardUntil: shotGuardUntil, shotKeysHeld: shotKeysDown(),
                pressedButtons: NSEvent.pressedMouseButtons,
                edgeReleaseAt: edgeReleaseAt, edgeX: edgeReleaseX, edgeY: edgeReleaseY,
                shotCornerActive: shotCornerActive,
                shotThumbnailActive: !ignoreThumbnail
                    && (!shotThumbnailRects.isEmpty || now < shotThumbnailGraceUntil),
                panelRescueActive: now < panelRescueUntil,
                foreignOverlayGrace: inForeignGrace)
        else {
            if inForeignGrace { scheduleForeignOverlayGraceRecheck(for: t, edge: edge) }
            return false
        }
        let f = screenRect(t)
        let band = Self.backInBand(edgeBand: pageEdgeBand(for: t))
        guard f.contains(p),
            edge || page?.id == t.id
                || (edgeToEdge(t) ? !atCorner(p, of: f, shown(t)) : inPage(p, of: f, shown(t), band: band)),
            let w = window,
            // the cheap test first: this runs on every move while away is set
            w.isOnActiveSpace, drag == nil, tiles[t.id] === t, t.staged, t.paused == nil, modal == nil,
            newWindowPopover == nil,
            fly == nil,
            NSApp.isActive || familyFront
        else { return false }
        let at = convert(w.convertPoint(fromScreen: NSPoint(x: p.x, y: mainTop() - p.y)), from: nil)
        // Past the tile's bottom edge the toolbar came back; the toolbar lies over the tile, so the move
        // onto it went back in and the toolbar faded away again. Over a bar you stay on the canvas.
        // not under another tile, Settings, the toolbar or the map (under())
        guard underPointer(at).1 === t, opener(at: at) == nil else { return false }
        // Verify the canvas window is topmost without stalling the main thread on .mouseMoved (async off-main cache
        // keeps Stage Manager, Mission Control, Notification Center, and Spotlight safe).
        let nsPt = NSPoint(x: p.x, y: mainTop() - p.y)
        let bypassTopCache = foreignOverlayHitAt > 0 && now - foreignOverlayHitAt < 2.0
        if !bypassTopCache, let hit = cachedTopWindowIsCanvas(at: nsPt, maxAge: 0.04, tolerance: 2) {
            guard hit else { return false }
        } else if syncFallback {
            let n = NSWindow.windowNumber(at: nsPt, belowWindowWithWindowNumber: 0)
            topWindowCache = (number: n, point: CGPoint(x: nsPt.x, y: nsPt.y), at: CACurrentMediaTime())
            guard n == w.windowNumber else {
                if n > 0 { noteForeignOverlayHit(at: p, now: now) }
                return false
            }
        } else {
            verifyBackInAsync(t, at: nsPt, edge: edge)
            return false
        }
        log("back in: window \(t.id), no click outside it since the pointer left it")
        goIn(t, u: (p.x - f.minX) / f.width, v: (p.y - f.minY) / f.height, click: false, fly: false)
        return inside === t
    }
    // The pointer left the window on the stage, not by your ask (its edge, a finger touch, a system key, a
    // Space change, Settings over it). It comes onto the canvas at the point where it was drawn, with no jump
    // and no push away from the edge, and the window stays yours (away): the keyboard stays, and a move or a
    // scroll over it goes back in.
    func goOut(_ t: Tile, _ p: CGPoint, why: String = #function) {
        // grabHeader's mouse-up is on its way: that no button is down is its doing, and carry needs the pointer in here
        if grab?.id == t.id, ["edge", "bar", "own window", "other window"].contains(why), handHolds() { return }
        let f = screenRect(t)
        topWindowCache = (0, .zero, -99)
        if !stageBounds.isEmpty, !stageBounds.contains(p) {
            let cancel = Self.resolveOffStageExitWarp(
                cursor: p, stageBounds: stageBounds, lastWarp: lastWarp,
                lastWarpTo: lastWarpTo, lastWarpFrom: lastWarpFrom, now: CACurrentMediaTime())
            endInside(why: why, to: cancel ?? p, yours: true)
            if let cancel { warp(cancel) }
            seenAt = p
            return
        }
        guard var to = onCanvas(t, p) else { return endInside(why: why, yours: true) }
        // For 1.5 ms after an added move, Hand.seen is the last frame's place, still inside for a fast
        // hand: the pointer landed in the window and went in again. p is past the edge.
        if why == "edge", inPage(to, of: f, shown(t), band: pageEdgeBand(for: t)), let q = onCanvas(t, p, seen: false) {
            to = q
        }
        if why == "edge" { to = outward(to, of: f) }
        endInside(why: why, to: to, yours: true)
        warp(to, from: p)
        seenAt = to
    }

    enum EdgeReleaseDecision: Equatable {
        case none
        case armDwell
        case release(why: String)
    }

    /// True when a PageFull tile's stage rect `r` is flush with its hidden display `d` on an edge and `at` sits
    /// within 1 pt of that flush `bounds` edge, where the cursor cannot push past `d` by 5 pt.
    static func isAtFlushPageEdge(at: CGPoint, bounds: CGRect, place r: CGRect, stage d: CGRect) -> Bool {
        let flushLeft = abs(r.minX - d.minX) <= 1 && at.x <= bounds.minX + 1.05
        let flushRight = abs(r.maxX - d.maxX) <= 1 && at.x >= bounds.maxX - 1.05
        let flushTop = abs(r.minY - d.minY) <= 1 && at.y >= bounds.maxY - 1.05
        let flushBottom = abs(r.maxY - d.maxY) <= 1 && at.y <= bounds.minY + 1.05
        return flushLeft || flushRight || flushTop || flushBottom
    }

    /// Stage-reachable physical edge release rule: preserves Focus Mode's top-edge Focus Bar (`immersed && !headUp`),
    /// releases immediately on top push once `headUp` is visible, and releases on bottom/left/right (or non-immersed
    /// top) after pushing `past >= 5 pt` (or sitting within `<= 1 pt` of a flush PageFull stage edge) for `>= 120 ms`.
    static func edgeReleaseDecision(
        at: CGPoint, bounds: CGRect, past: CGFloat, immersed: Bool, headUp: Bool, dwellElapsed: Double?,
        flushEdge: Bool = false
    ) -> EdgeReleaseDecision {
        let isTop = at.y >= bounds.maxY - (flushEdge ? 1.05 : 0.5)
        if isTop {
            if headUp { return .release(why: "top") }
            if immersed { return .none }
        }
        let nearFlushEdge =
            flushEdge
            && (at.x <= bounds.minX + 1.05 || at.x >= bounds.maxX - 1.05
                || at.y <= bounds.minY + 1.05 || at.y >= bounds.maxY - 1.05)
        guard past >= 5 || nearFlushEdge else { return .none }
        if let elapsed = dwellElapsed, elapsed >= 0.12 {
            return .release(why: isTop ? "top" : "edge")
        }
        return .armDwell
    }

    /// Computes the exact warp point for edge release: snaps onto `screenFrame` edges ONLY when full-screen or the
    /// canvas window's edge is within 2 pt of the physical display edge, preventing cursor teleport when windowed.
    static func exactEdgeReleasePoint(
        clampedScreenPoint: CGPoint, at: CGPoint, bounds: CGRect, windowScreenRect: CGRect,
        screenFrame: CGRect, fullScreen: Bool
    ) -> (point: CGPoint, edgeX: CGFloat?, edgeY: CGFloat?) {
        var to = clampedScreenPoint
        var ex: CGFloat?
        var ey: CGFloat?
        if at.x <= bounds.minX + 1.05 {
            if fullScreen || abs(windowScreenRect.minX - screenFrame.minX) <= 2 { to.x = screenFrame.minX }
            ex = to.x
        } else if at.x >= bounds.maxX - 1.05 {
            if fullScreen || abs(windowScreenRect.maxX - screenFrame.maxX) <= 2 { to.x = screenFrame.maxX - 1 }
            ex = to.x
        }
        if at.y <= bounds.minY + 1.05 {
            if fullScreen || abs(windowScreenRect.maxY - screenFrame.maxY) <= 2 { to.y = screenFrame.maxY - 1 }
            ey = to.y
        } else if at.y >= bounds.maxY - 1.05 {
            if fullScreen || abs(windowScreenRect.minY - screenFrame.minY) <= 2 { to.y = screenFrame.minY }
            ey = to.y
        }
        return (to, ex, ey)
    }

    /// Releases the pointer right onto the exact physical display boundary (without the 2 pt interior inset) when
    /// flush with the screen edge so macOS Dock auto-hide, Menu Bar, Hot Corners, and Universal Control trigger
    /// natively while `backIn` observes a brief 0.4 s edge grace.
    func goOutAtExactEdge(_ t: Tile, _ p: CGPoint, at: CGPoint, why: String) {
        guard let win = window else { return goOut(t, p, why: why) }
        let clampedX = min(max(at.x, bounds.minX), bounds.maxX)
        let clampedY = min(max(at.y, bounds.minY), bounds.maxY)
        let q = win.convertPoint(toScreen: convert(CGPoint(x: clampedX, y: clampedY), to: nil))
        let screenFrame = realScreenFrame(visible: false)
        let res = Self.exactEdgeReleasePoint(
            clampedScreenPoint: CGPoint(x: q.x, y: mainTop() - q.y), at: at, bounds: bounds,
            windowScreenRect: flipY(win.frame), screenFrame: screenFrame,
            fullScreen: win.styleMask.contains(.fullScreen))
        edgeReleaseAt = CACurrentMediaTime()
        edgeReleaseX = res.edgeX
        edgeReleaseY = res.edgeY
        edgeDwellStart = 0
        edgePast = 0
        topWindowCache = (0, .zero, -99)
        endInside(why: why, to: res.point, yours: true)
        warp(res.point)
        seenAt = res.point
        // Warping to Y = 0 above a below-notch fullscreen window puts the pointer outside Chukki's window where
        // local .mouseMoved stops firing; arm the reveal watch so MenuBarAgent's auto-hide bar is caught promptly.
        if res.edgeY == screenFrame.minY, win.styleMask.contains(.fullScreen) {
            refreshFullScreenMenuReveal(animated: true)
            armFullScreenMenuRevealWatch(for: 2.0)
        }
    }

    /// Warps a cursor that crossed onto the hidden virtual stage back to the nearest real-display point (using
    /// `seenAt + delta` only for in-flight warps within 50 ms so screenshot corner drags never teleport).
    func clampPointerOffStage(
        _ p: CGPoint, delta: CGPoint = .zero, jumped: Bool = false, warpAt: Double? = nil
    ) {
        let realRects = cachedRealScreenRects()
        let wAt = warpAt ?? lastWarp
        let recoveryWindow = (jumped && !stageBounds.contains(lastWarpTo)) ? 0.25 : 0.05
        let to: CGPoint
        if jumped, wAt > 0, CACurrentMediaTime() - wAt < recoveryWindow, seenAt != .zero,
            let b = realRects.first(where: { $0.contains(seenAt) && !stageBounds.contains(seenAt) })
        {
            let d = handStep(delta.x, delta.y, jumped: true)
            to = CGPoint(
                x: min(max(seenAt.x + d.x, b.minX + 1), b.maxX - 2),
                y: min(max(seenAt.y + d.y, b.minY + 1), b.maxY - 2))
        } else if let nearest = nearestRealPoint(to: p, in: realRects) {
            to = nearest
        } else {
            let b = realScreenFrame(visible: false)
            to = CGPoint(
                x: min(max(p.x, b.minX + 1), b.maxX - 2),
                y: min(max(p.y, b.minY + 1), b.maxY - 2))
        }
        log(
            "pointer: on the hidden display with no window holding it, back to \(Int(to.x)),\(Int(to.y))"
        )
        warp(to)
        seenAt = to
    }

    /// True when taking a macOS screenshot should suppress Chukki's floating top/bottom chrome (only when exiting a
    /// tile or PiP, or already suppressed — never hiding already-visible canvas chrome on `Cmd+Shift+3/4/5`).
    static func shouldSuppressBarsForScreenshot(wasInside: Bool, alreadySuppressed: Bool) -> Bool {
        wasInside || alreadySuppressed
    }

    /// Only `Cmd+Shift+5` (`.toolbar`) needs Chukki activated so its HUD stays on the real display; `Cmd+Shift+3/4`
    /// leave the active browser frontmost so open menus and dropdowns stay visible in the capture.
    static func shouldActivateAppForScreenshot(kind: ShotKeyKind) -> Bool {
        kind == .toolbar
    }

    func clearShotPreservedWide() {
        guard let wid = shotPreservingWideTileID else { return }
        shotPreservingWideTileID = nil
        guard inside?.id != wid, let tile = tiles[wid], !systemSheetOver.contains(wid) else { return }
        if tile.reach != nil { setReach(tile, nil) }
        setWide(tile, false)
        wideTill = 0
    }

    func stopShotCornerGuard() {
        let wasActive = shotCornerActive || shotCornerTimer != nil || shotSuppressesBars
        shotCornerTimer?.cancel()
        shotCornerTimer = nil
        shotCornerActive = false
        shotSuppressesBars = false
        clearShotPreservedWide()
        if wasActive { fadeBars() }
    }

    func stopShotThumbnailWatch(clearRects: Bool = true) {
        shotThumbnailTimer?.cancel()
        shotThumbnailTimer = nil
        shotThumbnailWatchUntil = 0
        shotThumbnailGraceUntil = 0
        if clearRects { shotThumbnailRects = [] }
    }

    /// Watches briefly (~5 Hz) after a screenshot for macOS's bottom-right floating preview thumbnail so the user
    /// can move to it, click, or drag it without leaving or unfocusing the tile.
    func armShotThumbnailWatch(grace: Double = 0.8, watch: Double = 7.5) {
        let now = CACurrentMediaTime()
        shotThumbnailWatchUntil = max(shotThumbnailWatchUntil, now + watch)
        if grace > 0 { shotThumbnailGraceUntil = max(shotThumbnailGraceUntil, now + grace) }
        guard shotThumbnailTimer == nil else { return }
        var checking = false
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(80), repeating: .milliseconds(200), leeway: .milliseconds(40))
        timer.setEventHandler { [weak self] in
            guard let self, !Tile.quitting, !self.systemAsleep, !self.sessionInactive, !self.isLockedOrSaver else {
                self?.stopShotThumbnailWatch()
                return
            }
            guard !checking else { return }
            checking = true
            let realFrames = self.cachedRealScreenRects()
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                let thumbs = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? [])
                    .compactMap { screenCaptureThumbnailFrame($0, screenFrames: realFrames) }
                DispatchQueue.main.async {
                    checking = false
                    guard let self else { return }
                    let wasEmpty = self.shotThumbnailRects.isEmpty
                    self.shotThumbnailRects = thumbs
                    if wasEmpty, !thumbs.isEmpty {
                        log("shot: thumbnail visible (\(thumbs.count))")
                    }
                    let now = CACurrentMediaTime()
                    if !thumbs.isEmpty {
                        self.shotThumbnailWatchUntil = max(self.shotThumbnailWatchUntil, now + 1.5)
                    } else if now >= self.shotThumbnailWatchUntil && !self.shotCornerActive {
                        self.stopShotThumbnailWatch()
                    }
                }
            }
        }
        shotThumbnailTimer = timer
        timer.resume()
    }

    /// Clears lingering screenshot guard state once Chukki itself receives a real mouse press (proving no
    /// interactive macOS screenshot crosshair is intercepting input), unless screenshot keys are actively held.
    func clearStaleShotGuardOnCanvasClick(shotKeysHeld: Bool = shotKeysDown()) {
        guard !shotKeysHeld else { return }
        let now = CACurrentMediaTime()
        let wasGuarded =
            shotCornerActive || shotCornerTimer != nil || now < shotGuardUntil || now < shotProbeUntil
        shotGuardUntil = 0
        shotProbeUntil = 0
        shotThumbnailGraceUntil = 0
        shotSuppressesBars = false
        clearShotPreservedWide()
        if shotThumbnailRects.isEmpty { stopShotThumbnailWatch() }
        capWas = true
        capBaselinePending = true
        if shotCornerActive || shotCornerTimer != nil {
            stopShotCornerGuard()
        } else if wasGuarded {
            fadeBars()
        }
    }

    /// Clears screenshot guard state when Escape is pressed outside a tile (cancelling `Cmd+Shift+4/5`).
    @discardableResult
    func clearShotGuardOnEscape(shotKeysHeld: Bool = shotKeysDown()) -> Bool {
        guard !shotKeysHeld else { return false }
        let now = CACurrentMediaTime()
        let wasActive = shotCornerActive || shotCornerTimer != nil || now < shotGuardUntil || now < shotProbeUntil
        guard wasActive else { return false }
        shotGuardUntil = 0
        shotProbeUntil = 0
        shotSuppressesBars = false
        clearShotPreservedWide()
        stopShotThumbnailWatch()
        if shotCornerActive || shotCornerTimer != nil {
            stopShotCornerGuard()
        } else {
            fadeBars()
        }
        return true
    }

    /// Exits tile/PiP focus cleanly when a macOS screenshot starts, clears any auto-reentry hold so the pointer
    /// never snaps back onto the hidden stage before the user selects or drags the bottom-right thumbnail,
    /// and activates Chukki so the HUD and thumbnail always stay on the real display.
    func exitTileForScreenshot(at p: CGPoint?, kind: ShotKeyKind) {
        let now = CACurrentMediaTime()
        let wasInside = inside != nil || pipInside
        if let t = inside, t.wide, kind != .toolbar {
            shotPreservingWideTileID = t.id
            if kind == .instant {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.clearShotPreservedWide()
                }
            }
        }
        shotSuppressesBars = Self.shouldSuppressBarsForScreenshot(
            wasInside: wasInside, alreadySuppressed: shotSuppressesBars)
        let guardDur: Double = kind == .instant ? 0.6 : 1.2
        shotGuardUntil = max(shotGuardUntil, now + guardDur)
        armShotCornerGuard(probeOnly: kind == .instant)
        armShotThumbnailWatch(grace: 1.5, watch: 8.5)
        if pipInside { leavePip() }
        if let t = inside {
            if let p {
                goOut(t, p, why: "screenshot")
            } else {
                leaveTile(why: "screenshot", yours: false)
                hold = .away(t, nil)
            }
        } else if hold != .free {
            // Already outside a tile with a stale paused spot: release auto-reentry to `.free`.
            hold = holdStep(hold, .clickOutside)
        }
        // When exiting from inside a tile, `.away(t, nil)` stays preserved behind active shot guards
        // (`shotCornerActive`, `shotGuardUntil`, `shotThumbnailRects`) so Focus Mode continuity resumes after shot.
        if Self.shouldActivateAppForScreenshot(kind: kind), !outOfSight, window?.isOnActiveSpace == true {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Runs a lightweight 120 Hz corner clamp ONLY while an interactive macOS screenshot (`Cmd+Shift+3/4/5`) is
    /// starting or active (even when out of sight), self-cancelling to 0 idle wakeups as soon as capture ends.
    func armShotCornerGuard(probeOnly: Bool = false) {
        if !probeOnly {
            shotCornerActive = true
        } else {
            armShotThumbnailWatch(grace: 1.5, watch: 8.5)
        }
        if inside == nil, shotSuppressesBars { fadeBars() }
        guard shotCornerTimer == nil else { return }
        shotCornerCheckAt = CACurrentMediaTime()
        var checking = false
        var sawActiveCapture = false
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(8), repeating: .milliseconds(8), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self, !Tile.quitting, !self.stageBounds.isEmpty,
                !self.systemAsleep, !self.sessionInactive, !self.isLockedOrSaver
            else {
                self?.stopShotCornerGuard()
                return
            }
            let now = CACurrentMediaTime()
            let cmdShiftHeld = NSEvent.modifierFlags.isSuperset(of: [.command, .shift])
            let liveKind = cmdShiftHeld ? shotKeyKind() : .none
            if liveKind == .interactive || liveKind == .toolbar {
                self.shotCornerActive = true
                self.shotGuardUntil = max(self.shotGuardUntil, now + 1.0)
            } else if liveKind == .instant {
                self.shotGuardUntil = max(self.shotGuardUntil, now + 0.35)
            }
            if self.inside != nil || self.pipInside {
                if now >= self.shotGuardUntil, now >= self.shotProbeUntil, liveKind == .none, !cmdShiftHeld {
                    self.stopShotCornerGuard()
                }
                return
            }
            if liveKind == .none, escapeKeyDown() {
                self.shotGuardUntil = 0
                self.shotProbeUntil = 0
                self.stopShotCornerGuard()
                return
            }
            if let p = CGEvent(source: nil)?.location, self.stageBounds.contains(p) {
                if Self.isWarpInFlight(
                    at: p, lastWarp: lastWarp, lastWarpTo: lastWarpTo, now: now,
                    lastWarpFrom: lastWarpFrom, stageBounds: self.stageBounds),
                    !self.stageBounds.contains(lastWarpTo)
                {
                    return
                }
                // Always clamp to the nearest real-display point so active screenshot drags stay pinned to the edge.
                self.clampPointerOffStage(p, jumped: false)
            }
            if !checking, now - self.shotCornerCheckAt >= 0.12 {
                checking = true
                self.shotCornerCheckAt = now
                let areas = realScreenAreas()
                DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                    let active = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? [])
                        .contains { isInteractiveScreenCaptureWindow($0, screenAreas: areas) }
                    DispatchQueue.main.async {
                        checking = false
                        guard let self else { return }
                        if active { sawActiveCapture = true }
                        self.shotCornerActive = active
                        let stillHoldingMods = NSEvent.modifierFlags.isSuperset(of: [.command, .shift])
                        if !active, sawActiveCapture, !stillHoldingMods {
                            self.shotGuardUntil = 0
                            self.shotProbeUntil = 0
                            self.armShotThumbnailWatch(grace: 1.5, watch: 8.5)
                            self.stopShotCornerGuard()
                        } else if !active, !stillHoldingMods, CACurrentMediaTime() >= self.shotGuardUntil,
                            CACurrentMediaTime() >= self.shotProbeUntil, !shotKeysDown()
                        {
                            self.armShotThumbnailWatch(grace: 1.5, watch: 8.5)
                            self.stopShotCornerGuard()
                        }
                    }
                }
            } else if !self.shotCornerActive, !cmdShiftHeld, now >= self.shotGuardUntil, now >= self.shotProbeUntil,
                liveKind == .none
            {
                self.stopShotCornerGuard()
            }
        }
        shotCornerTimer = timer
        timer.resume()
    }

    /// You went to another desktop and Chrome is still the front app: it has windows on the hidden display, so
    /// macOS sees no reason to change it, and your keys would go to a window you cannot see. The app whose
    /// window is on top there gets the front, as after any swipe.
    func handOver() {
        guard window?.isOnActiveSpace == false, familyFront,
            let front = NSWorkspace.shared.frontmostApplication,
            let screen = window?.screen
        else { return }
        // Never steal focus away while Touch ID / password unlock (Safari Private Browsing) is active.
        if isSystemAuthApp(front) { return }
        let frontPid = front.processIdentifier
        let here = flipY(screen.frame)
        let myPid = getpid()
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let list =
                (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]])
                ?? []
            if list.contains(where: { w in
                let owner = w[kCGWindowOwnerName as String] as? String
                let pid = w[kCGWindowOwnerPID as String] as? pid_t
                let bid = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
                return isSystemAuthOwner(name: owner, bundleID: bid)
            }) {
                return
            }
            let top = list.first { w in
                (w[kCGWindowLayer as String] as? Int) == 0 && (w[kCGWindowOwnerPID as String] as? pid_t) != myPid
                    && wsFrame(w).map { $0.intersection(here).width > 100 } == true
            }
            let pid = top?[kCGWindowOwnerPID as String] as? pid_t
            guard pid != frontPid,
                let app = pid.map({ NSRunningApplication(processIdentifier: $0) })
                    ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
            else { return }  // an empty desktop: the Finder's
            DispatchQueue.main.async {
                guard let self, self.window?.isOnActiveSpace == false, self.familyFront else { return }
                log(
                    "space: the canvas is away and Chrome still had the front, it goes to \(app.localizedName ?? "the app there")"
                )
                app.activate()
            }
        }
    }
    /// The point of the real window that is drawn at p on your screen: the way back of onCanvas.
    func onStage(_ t: Tile, _ p: CGPoint) -> CGPoint? {
        guard let r = place(t) else { return nil }
        let f = screenRect(t)
        let x = p.x - f.minX
        let y = p.y - f.minY
        let k = cam.scale * t.zoom
        let kx = r.width > 0 && f.width > 0 ? f.width / r.width : k
        let ky = r.height > 0 && f.height > 0 ? f.height / r.height : k
        let whole = edgeToEdge(t)
        return CGPoint(
            x: r.minX + (whole ? edgeIn(x / kx, r.width) : x / kx),
            y: r.minY + (whole ? edgeIn(y / ky, r.height) : y / ky))
    }
    /// Where the pointer in tile t is drawn on the canvas (view points, y up), from where the real one is on
    /// its place r of the stage. Accepts a pre-read `stagePoint` from `frame()` to avoid redundant cursor IPC.
    func drawnPointer(_ t: Tile, _ r: CGRect, stagePoint: CGPoint? = nil) -> CGPoint {
        let p: CGPoint
        if let stagePoint {
            p = stagePoint
        } else {
            let m = NSEvent.mouseLocation
            p = CGPoint(x: m.x, y: mainTop() - m.y)
        }
        #if HOOKS
            steps.add(p)
        #endif
        let h = handMap(t, r)
        return h.onGlass(h.drawn(p))
    }
    /// Not at or past the canvas's own edge, where there is nothing to go out to. Half a point in: the last row
    /// of a window that fills the screen is that edge.
    func onView(_ at: CGPoint) -> Bool { bounds.insetBy(dx: 0.5, dy: 0.5).contains(at) }
    func drawn(_ p: CGPoint, _ t: Tile, _ r: CGRect) -> CGPoint {
        handMap(t, r).drawn(p)
    }
    func handMap(_ t: Tile, _ r: CGRect) -> HandMap {
        let base =
            page?.id == t.id && pageWideCrop != nil
            ? (stageBounds.at(CGPoint(x: r.midX, y: r.midY)) ?? r)
            : stageRect(t)
        // Disable 4/3 edgeOut stretch whenever a menu spills past the tile so drawn cursor stays 1:1 with spillFrame.
        let useEdgeOut = edgeToEdge(t) && t.reach == nil && !menuOverflow.isNonZero
        return HandMap(
            r: r, v: cam.toView(t.layer.frame), b: bounds, k: cam.scale * t.zoom, whole: useEdgeOut,
            stage: base.map { d in t.reach?.union(d) ?? d } ?? .zero)
    }
    /// The pointer at stage point p, drawn at `at`, is past the part of the window that is Chrome's.
    /// In PageFull Chrome has no resize corners, so bottom-left Play and bottom-right Exit-Fullscreen stay clickable.
    func pastEdge(_ t: Tile, _ p: CGPoint, _ r: CGRect, _ at: CGPoint) -> Bool {
        if page?.id == t.id { return !r.contains(p) }
        let v = cam.toView(t.layer.frame)
        let k = shown(t)
        return edgeToEdge(t)
            ? !r.contains(p) || atCorner(at, of: v, k) : !inPage(at, of: v, k, band: pageEdgeBand(for: t))
    }
    /// How large t is shown now.
    func shown(_ t: Tile) -> CGFloat { cam.scale * t.zoom }
    /// DESIGN.md 8: the toolbar and the map fade out while the pointer is in a tile that covers them, and back
    /// when it leaves (out 140 ms, in 150 ms, ease-out). Called on a change of `inside` and at rest, never per
    /// frame. alphaValue and a slide of 16 points: both stay in VoiceOver's list and keep their keys. They come
    /// out when the pointer leaves the window onto the canvas (inside is nil, nothing covers them), and stay
    /// while it is within 64 points of one. Shown 24 points away, the toolbar would lie over Chrome's new-tab
    /// button.
    func nearBars(_ at: CGPoint) -> Bool {
        func hit(_ v: NSView?) -> Bool {
            guard let v, !v.isHidden, v.alphaValue > 0.5 || (barsNear && (v === toolbar || v === zenPill)) else {
                return false
            }
            let pad: CGFloat = (v === toolbar && Settings.shared.string(.toolbarPlace) != "Left") ? 24 : 64
            return v.frame.insetBy(dx: -pad, dy: -pad).contains(at)
        }
        return hit(toolbar) || hit(map) || hit(playBar) || hit(zenPill)
    }
    /// Returns true when `tileRect` intersects `barFrame` and its visible clipped area covers at least 45%
    /// of `bounds` (42% hysteresis while already hidden) so the top-center pill clears out during zoom-in.
    static func isTileCoveringTopBarForZoom(
        tileRect: CGRect, barFrame: CGRect, bounds: CGRect, alreadyHidden: Bool
    ) -> Bool {
        guard bounds.width > 0, bounds.height > 0, !barFrame.isEmpty, tileRect.intersects(barFrame) else {
            return false
        }
        let visible = tileRect.intersection(bounds)
        guard !visible.isNull, !visible.isEmpty else { return false }
        let share = (visible.width * visible.height) / (bounds.width * bounds.height)
        return share >= (alreadyHidden ? 0.42 : 0.45)
    }
    /// Pure visibility rule for floating bars across zoom-in flights, Focus Mode frame 0,
    /// screenshot guards, and hover overrides.
    static func shouldHideCenterToolbar(
        isTopBar: Bool, immersedOrSplit: Bool, deferred: Bool, hideForShot: Bool,
        insideTileRect: CGRect?, zoomCovered: Bool, barFrame: CGRect, barsNear: Bool,
        splitReveal: Bool = false
    ) -> Bool {
        if deferred || hideForShot { return true }
        if immersedOrSplit { return !(splitReveal && isTopBar && barsNear) }
        if barHidden(insideTileRect, bar: barFrame) && !barsNear { return true }
        if isTopBar && zoomCovered && !barsNear { return true }
        return false
    }
    /// Checks whether any visible non-hidden tile covers the top-center bar at camera `c`.
    func topBarHiddenByZoom(camera c: Camera) -> Bool {
        guard Settings.shared.string(.toolbarPlace) != "Left",
            let bar = zenMode ? zenPill : toolbar
        else { return false }
        let barFrame = bar.frame
        guard !barFrame.isEmpty, !bounds.isEmpty else { return false }
        for t in tiles.values where !t.closing && !isHiddenCard(t) && !t.layer.isHidden && t.layer.opacity > 0 {
            let body = c.toView(t.layer.frame)
            let withStrip = CGRect(
                x: body.minX, y: body.minY, width: body.width, height: body.height + CanvasView.header)
            if Self.isTileCoveringTopBarForZoom(
                tileRect: withStrip, barFrame: barFrame, bounds: bounds,
                alreadyHidden: lastZoomHidToolbar)
            {
                return true
            }
        }
        return false
    }
    func viewPoint(_ p: CGPoint) -> CGPoint {
        window.map { convert($0.convertPoint(fromScreen: NSPoint(x: p.x, y: mainTop() - p.y)), from: nil) } ?? p
    }
    /// True when exiting a tile near the Top-Center Command Pill (or bottom-left vertical-tab corner for `Left`)
    /// should defer Command Pill reveal so overshooting into browser tabs never pops the pill over the tab strip.
    static func shouldDeferToolbarOnTileExit(
        isTopBar: Bool, tileViewRect: CGRect, barFrame: CGRect, exitPoint: CGPoint
    ) -> Bool {
        if !isTopBar {
            return tileViewRect.intersects(barFrame) && exitPoint.x < 96 && exitPoint.y < 72
        }
        let topOverlap = tileViewRect.insetBy(dx: 0, dy: -36).intersects(barFrame)
        return topOverlap && exitPoint.y >= barFrame.minY - 24
    }
    static let topToolbarDefer: Double = 0.22
    static let leftToolbarDefer: Double = 0.20
    func deferToolbarReveal(delay: Double? = nil, anchorX: CGFloat? = nil) {
        toolbarDelay?.cancel()
        toolbarDeferred = true
        if let anchorX { toolbarDeferAnchorX = anchorX }
        let isTop = Settings.shared.string(.toolbarPlace) != "Left"
        let wait = delay ?? (isTop ? Self.topToolbarDefer : Self.leftToolbarDefer)
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.toolbarDelay = nil
            if isTop, self.inside == nil, let bar = self.toolbar {
                let pt = self.viewPoint(liveCursorLocation() ?? seenAt)
                // Along the top header strip, reveal only when resting over the center pill itself so right-side
                // tile header controls stay unobstructed and hovering them never drops the center pill.
                if pt.y >= bar.frame.minY - 24 && !bar.frame.insetBy(dx: -24, dy: -24).contains(pt) {
                    return
                }
                if bar.frame.insetBy(dx: -24, dy: -24).contains(pt),
                    self.topBarHiddenByZoom(camera: self.fly?.to ?? self.cam)
                {
                    self.barsNear = true
                }
            }
            self.toolbarDeferred = false
            self.fadeBars()
        }
        toolbarDelay = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }
    func cancelToolbarDefer() {
        toolbarDelay?.cancel()
        toolbarDelay = nil
        if toolbarDeferred {
            toolbarDeferred = false
            fadeBars()
        }
    }
    func fadeBars() {
        let c = fly?.to ?? cam
        // judged by the landing: the bars go as the flight starts
        let tile = inside.map { c.toView(spillOf === $0 ? $0.layer.frame.union(spill.frame) : $0.layer.frame) }
        let enteringFull = full.flatMap { f in tiles[f.id].map { c.near(tileView($0)) } } == true
        let isFull = immersed || enteringFull || splitPair != nil
        let splitReveal = splitPair != nil && !immersed && !enteringFull
        // Keep floating chrome hidden while an interactive macOS screenshot exited a tile or PiP so leaving a tile
        // for Cmd+Shift+3/4/5 never pops Chukki's top bar into the capture, while keeping already-visible canvas bars.
        let hideForShot =
            shotSuppressesBars && (shotCornerActive || CACurrentMediaTime() < shotGuardUntil || shotKeysDown())
        if !isFull {
            hideHead()
            solid(false)
        }
        let pages = (Array(tiles.values) + loaders).map { c.toView($0.layer.frame) }
        if !outOfSight, let b = playBar, b.small != playSmall { b.place() }
        let isTopBar = Settings.shared.string(.toolbarPlace) != "Left"
        if isTopBar, toolbar != nil { layoutToolbar() }
        // Hide/restore WorkingScopeChip, ZoneActionBar, and PickBar in lockstep with focus/near-full/split/fan/zen.
        if workingScopeChipView != nil || activeWorkingScope != nil { layoutWorkingScopeChip() }
        if zoneActionBarView != nil || selectedZoneID != nil { layoutZoneActionBar() }
        if pickBar != nil || !chosen.isEmpty { layoutPickBar() }
        let zoomCovered = isTopBar && topBarHiddenByZoom(camera: c)
        lastZoomHidToolbar = zoomCovered
        if zenMode {
            layoutZen()
            if let pill = zenPill {
                pill.isHidden = false
                backBar(pill, over: isFull || pages.contains { barHidden($0, bar: pill.frame) })
                let to: CGFloat =
                    Self.shouldHideCenterToolbar(
                        isTopBar: isTopBar, immersedOrSplit: isFull, deferred: false, hideForShot: hideForShot,
                        insideTileRect: tile, zoomCovered: zoomCovered, barFrame: pill.frame, barsNear: barsNear,
                        splitReveal: splitReveal)
                    ? 0 : 1
                if to == 0 { pill.stopPulse() }  // each update starts it again
                if pill.alphaValue != to {
                    if to == 1 { setGlassActive(pill, !outOfSight, allowHideLayer: false) }
                    slide(pill, in: to == 1, by: isTopBar ? 12 : -12) { [weak self] in
                        guard let self else { return }
                        if to == 0, pill.alphaValue < 0.01 { setGlassActive(pill, false) }
                        if to == 1, !calm, !ProcessInfo.processInfo.isLowPowerModeEnabled, !self.outOfSight {
                            pill.update(
                                music: self.playing.contains(where: \.on),
                                locked: !self.lock.isEmpty, theme: Settings.shared.theme)
                        }
                    }
                } else {
                    setGlassActive(pill, to > 0.01 && !outOfSight, allowHideLayer: to <= 0.01)
                }
            }
            for v in [toolbar, map, playBar] as [NSView?] {
                guard let v, v.layer?.animation(forKey: "zenCollapse") == nil else { continue }
                v.isHidden = true
                v.alphaValue = 0
                setGlassActive(v, false)
            }
            layoutClock()
            placeMeter()
            mini?.makeRoom()
            playBar?.hear()
            if filterLensBar != nil { layoutFilterLensBar() }
            syncFocusGrabber()
            return
        }
        let showMap = Settings.shared.bool(.showMap)
        let singleFocused = isFocusedOrSingleTileView(camera: c)
        var toolbarVisChanged = false
        for v in [toolbar, map, playBar] {
            guard let v else { continue }
            if v === map && (!showMap || tiles.isEmpty || singleFocused) {
                mapFadeGenState &+= 1
                mapHiddenForEmpty = true
                overMap(nil)
                if !v.isHidden || v.alphaValue > 0 {
                    v.isHidden = true
                    v.alphaValue = 0
                    setGlassActive(v, false)
                    layoutShelf()
                }
                continue
            }
            if v.isHidden {
                if v === map {
                    mapFadeGenState &+= 1
                    mapHiddenForEmpty = false
                }
                v.isHidden = false
            }
            if v.layer?.animation(forKey: "zenCollapse") != nil {
                v.layer?.removeAnimation(forKey: "zenCollapse")
                if let l = v.layer, !CATransform3DEqualToTransform(l.transform, CATransform3DIdentity) {
                    l.transform = CATransform3DIdentity
                }
            }
            // Any window, not only the one in the middle.
            backBar(v, over: isFull || pages.contains { barHidden($0, bar: v.frame) })
            let deferred = v === toolbar && toolbarDeferred
            let to: CGFloat =
                Self.shouldHideCenterToolbar(
                    isTopBar: isTopBar && v === toolbar, immersedOrSplit: isFull, deferred: deferred,
                    hideForShot: hideForShot, insideTileRect: tile, zoomCovered: zoomCovered,
                    barFrame: v.frame, barsNear: barsNear, splitReveal: splitReveal) ? 0 : 1
            guard v.alphaValue != to else {
                setGlassActive(v, to > 0.01 && !outOfSight, allowHideLayer: to <= 0.01)
                continue
            }
            if v === toolbar { toolbarVisChanged = true }
            if to == 1 { setGlassActive(v, !outOfSight, allowHideLayer: false) }
            let slideBy: CGFloat = (v === map || (v === toolbar && isTopBar)) ? 12 : -12
            slide(v, in: to == 1, by: slideBy) { [weak self] in
                if to == 0, v.alphaValue < 0.01 { setGlassActive(v, false) }
                if v === self?.playBar { self?.playBar?.hear() }
                if v === self?.toolbar { self?.relayoutVisibleTileLabels() }
            }  // FocusMode.swift
        }
        if inside != nil { overMap(nil) }
        placeMeter()
        mini?.makeRoom()
        playBar?.hear()
        if filterLensBar != nil { layoutFilterLensBar() }
        layoutClock()
        syncFocusGrabber()
        if toolbarVisChanged { relayoutVisibleTileLabels() }
    }

    private func syncPointerActive() {
        let prevInside = lastActiveInside
        let prevHovered = lastActiveHovered
        let curInside = inside
        let curHovered = hovered
        guard prevInside !== curInside || prevHovered !== curHovered else { return }
        lastActiveInside = curInside
        lastActiveHovered = curHovered
        if let old = prevInside, old !== curInside, old !== curHovered { old.setPointerActive(false) }
        if let old = prevHovered, old !== curInside, old !== curHovered { old.setPointerActive(false) }
        if let cur = curInside, cur !== prevInside, cur !== prevHovered { cur.setPointerActive(true) }
        if let cur = curHovered, cur !== prevInside, cur !== prevHovered { cur.setPointerActive(true) }
    }

    /// Unified zero-allocation hit-test across all floating canvas HUD overlays and chrome.
    /// `toastCrossOnly`: when true (pointer tracking), non-actionable toasts only claim their dismiss button so
    /// moving across passive toast text does not eject the pointer from a live tile.
    func hitOverlayBar(at p: NSPoint, toastCrossOnly: Bool = false, ignoreQuickPeek: Bool = false) -> Bool {
        func barHit(_ v: NSView?) -> Bool {
            guard let v, !v.isHidden, v.alphaValue > 0.01 else { return false }
            return v.frame.contains(p)
        }
        if headZone?.contains(p) == true { return true }
        if splitSeam.map({ !$0.isHidden && $0.alphaValue > 0.01 && $0.takes($0.convert(p, from: self)) }) == true {
            return true
        }
        if barHit(toolbar)
            || (focusGrabber.map { $0.interactive && !$0.isHidden && $0.alphaValue > 0.01 && $0.frame.contains(p) }
                == true)
            || barHit(playBar) || barHit(coach) || barHit(pickBar)
            || barHit(fpsBox) || barHit(zenPill)
            || barHit(newWindowPopover) || barHit(tabDrawerPopover) || barHit(captureCard) || barHit(recordingPill)
            || barHit(filterLensBar) || barHit(firstRunHint) || barHit(launchPill)
            || barHit(cutoutCropOverlay()) || barHit(wipeCompareOverlay)
            || (!ignoreQuickPeek && barHit(quickPeekOverlay))
        {
            return true
        }
        if let t = toast, !t.isHidden, t.alphaValue > 0.01 {
            if !toastCrossOnly || toastActs {
                if t.frame.contains(p) { return true }
            } else if t.frame.insetBy(dx: -4, dy: -4).contains(p),
                let cross = t.descendants.last(where: { $0 is Press }),
                cross.convert(cross.bounds, to: self).insetBy(dx: -4, dy: -4).contains(p)
            {
                return true
            }
        }
        if hitPageCutout(at: p) || hitPageWatchBadge(at: p) { return true }
        return false
    }

    /// What is under view point `at` (under(), Geometry.swift), and the tile when it is one. own: a titled
    /// window of this app (Settings) in front of the canvas. Zero-allocation fast path for both `tiles == false`
    /// and `tiles == true` (`mouseMoved` and `pointer()` at up to 120 Hz).
    func underPointer(_ at: CGPoint, tiles: Bool = true, ignoreQuickPeek: Bool = false) -> (Under, Tile?) {
        if AuxTitledWindowCache.shared.containsInFront(at, of: window, in: self)
            || (mini?.takesPointer(at: at) == true)
        {
            return (.own, nil)
        }
        if (map.map { !$0.isHidden && $0.alphaValue > 0.01 && $0.frame.contains(at) } == true)
            || (headRim?.contains(at) == true)
            || hitOverlayBar(at: at, toastCrossOnly: true, ignoreQuickPeek: ignoreQuickPeek)
        {
            return (.bar, nil)
        }
        guard tiles else { return (.empty, nil) }
        let ordered = zOrdered
        var i = ordered.count - 1
        while i >= 0 {
            let t = ordered[i]
            if t.layer.opacity > 0, !t.layer.isHidden, (fan == nil || fanned(t.id)),
                cam.toView(t.layer.frame).contains(at)
            {
                return (.tile(i), t)
            }
            i -= 1
        }
        if !loaders.isEmpty {
            for t in loaders.reversed()
            where t.expect != 0 && t.card == .zero && !t.layer.isHidden && t.layer.opacity > 0
                && !savedLoaderHidden.contains(ObjectIdentifier(t))
                && cam.toView(t.layer.frame).contains(at)
            {
                return (.tile(0), t)
            }
        }
        return (.empty, nil)
    }

    /// True when the active left-button hold inside a browser tile started a native CoreDrag (e.g. dragging an
    /// image, link, or file out of Chrome), identified by `NSPasteboard(name: .drag).changeCount` advancing since
    /// `.leftMouseDown` so normal text selections and scrollbar drags stay inside the tile.
    static func isBrowserDragActive(
        pressedButtons: Int, dropping: Bool, pageDownDragCount: Int?, currentDragCount: Int
    ) -> Bool {
        guard pressedButtons != 0 else { return false }
        if dropping { return true }
        guard let start = pageDownDragCount else { return false }
        return currentDragCount != start
    }

    private func isActiveTileDrag() -> Bool {
        let buttons = NSEvent.pressedMouseButtons
        guard buttons != 0 else { return false }
        if dropping { return true }
        guard let start = pageDownDragCount else { return false }
        return Self.isBrowserDragActive(
            pressedButtons: buttons, dropping: false, pageDownDragCount: start,
            currentDragCount: NSPasteboard(name: .drag).changeCount)
    }

    /// mine: the event is for a window of this app (the local monitor); else it went to another app (the global one).
    func pointer(_ e: NSEvent, mine: Bool = false, delta: CGPoint? = nil) {
        pointerEvent(
            type: e.type, mine: mine, delta: delta ?? CGPoint(x: e.deltaX, y: e.deltaY),
            modifiers: e.modifierFlags, windowPoint: mine ? e.locationInWindow : .zero, preReadStage: nil,
            sourcePID: e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0)
    }

    #if HOOKS
        func testPointerEvent(
            type: NSEvent.EventType, mine: Bool = true, delta: CGPoint = .zero,
            modifiers: NSEvent.ModifierFlags = [], windowPoint: CGPoint = .zero, preReadStage: CGPoint?
        ) {
            pointerEvent(
                type: type, mine: mine, delta: delta, modifiers: modifiers,
                windowPoint: windowPoint, preReadStage: preReadStage)
        }
    #endif

    private func pointerEvent(
        type: NSEvent.EventType, mine: Bool, delta: CGPoint, modifiers: NSEvent.ModifierFlags,
        windowPoint: CGPoint, preReadStage: CGPoint?, sourcePID: Int64 = 0
    ) {
        if pipBusy { return }  // Pip.swift: the pointer is in the small window for a click and comes back by itself
        if !mine, type == .flagsChanged, modifiers.isSuperset(of: [.command, .shift]),
            !stages.isEmpty, !systemAsleep, !sessionInactive, !isLockedOrSaver
        {
            let shotKind = shotKeyKind()
            if shotKind != .none {
                exitTileForScreenshot(at: CGEvent(source: nil)?.location, kind: shotKind)
            } else if outOfSight {
                shotProbeUntil = max(shotProbeUntil, CACurrentMediaTime() + 0.8)
                armShotCornerGuard(probeOnly: true)
            }
        }
        // While Chukki is out of sight and no tile or PiP owns the pointer, skip global clicks/modifiers from other
        // apps before querying CGEvent.location (`lastHand.note` already ran in the monitor callback).
        if !mine, inside == nil, !pipInside, outOfSight { return }
        syncPointerActive()
        let t0 = CACurrentMediaTime()
        defer { slow("pointer", t0) }
        // where it is now, not where the event was: a move queued before a warp out of a tile still says
        // the stage. No stage (lid closed): no tile holds the pointer
        guard !stageBounds.isEmpty, var p = preReadStage ?? CGEvent(source: nil)?.location else {
            let keepTile = inside.map { tiles[$0.id] === $0 && !$0.closing } ?? false
            endInside(why: "no stage", yours: keepTile)
            return
        }
        let warpInFlight = Self.isWarpInFlight(
            at: p, lastWarp: lastWarp, lastWarpTo: lastWarpTo, now: t0,
            lastWarpFrom: lastWarpFrom, stageBounds: stageBounds)
        let jumped = lastWarp > 0  // no move since the last jump
        let warpAt = lastWarp
        if !warpInFlight,
            type == .mouseMoved || type == .leftMouseDragged || type == .leftMouseUp || type == .rightMouseDragged
                || type == .rightMouseUp
        {
            lastWarp = 0
        }
        // over the line where two windows' parts of the hidden display meet: back to its own. Right after a
        // jump it is the old place, and the next move says the new one
        // a menu of this window reaches over the next part: the pointer goes along
        let onMenu = popups.contains { $0.frame.insetBy(dx: -8, dy: -8).contains(p) }
        let part = inside.flatMap { t -> CGRect? in
            if page?.id == t.id, let crop = pageWideCrop {
                // Leave 16 pt of horizontal slack on the wide stage so edge pushes reach `edgeReleaseDecision`.
                let stage = stageBounds.at(CGPoint(x: crop.midX, y: crop.midY)) ?? crop
                return crop.insetBy(dx: -16, dy: 0).intersection(stage)
            }
            return stageRect(t)
        }
        let room = onMenu ? part.flatMap { stageBounds.at(CGPoint(x: $0.midX, y: $0.midY)) } : part
        if let i = inside, let d = room, !d.contains(p), stageBounds.contains(p) {
            // a drag from another app sends no move that ends the jump
            if warpInFlight, type != .leftMouseDragged || t0 - inAt < 0.3 { return }
            // On a 2-place stage, let a fast rightward/leftward flick (or external/browser file drag) past the tile's
            // visible edge exit cleanly instead of clamping and warping backwards to the inter-place seam.
            let allowFlickExit: Bool = {
                guard !onMenu, NSEvent.pressedMouseButtons == 0 || isActiveTileDrag(), !held(i), let pr = place(i)
                else {
                    return false
                }
                let drawnAt = drawn(p, i, pr)
                return pastEdge(i, p, pr, drawnAt) && onView(drawnAt)
            }()
            if !allowFlickExit {
                p = CGPoint(x: min(max(p.x, d.minX + 1), d.maxX - 2), y: min(max(p.y, d.minY + 1), d.maxY - 2))
                warp(p)
                lastWarp = 0  // not a jump: the next crossing, in a drag too, comes back at once
                hand?.aim(place(i).map { handMap(i, $0) })
            }
        } else if let d = room, p.x >= d.minX, p.y >= d.minY {
            p = CGPoint(x: min(p.x, d.maxX - 1), y: min(p.y, d.maxY - 1))
        }  // past its outer edges lies no display: a hand that pushes there is at the edge
        // Live pointer inside a floating browser PiP (Google Meet): map 1:1 to canvas cursor and let macOS
        // deliver native hover, CSS tooltips, popups, clicks, right-clicks, and scrolling directly to Chrome.
        if pipInside, warpInFlight, stageBounds.contains(lastWarpTo) {
            return
        }
        if pipInside, let m = mini, m.tile === pip, let pf = pipStageFrame, stageBounds.contains(p),
            window?.isOnActiveSpace == true, NSApp.isActive || familyFront
        {
            if type == .leftMouseDown {
                pipDragGen &+= 1
                pipDragDown = (p, pf)
                pipDragCheckAt = 0
            } else if type == .leftMouseDragged, let down = pipDragDown, let t = pip,
                hypot(p.x - down.at.x, p.y - down.at.y) >= 3, t0 - pipDragCheckAt >= 0.03, !pipDragChecking
            {
                pipDragCheckAt = t0
                pipDragChecking = true
                let gen = pipDragGen
                let tid = t.id
                let pressAt = down.at
                let startFrame = down.frame
                let curP = p
                DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                    let live = pipWindowFrame(tid)
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.pipDragChecking = false
                        guard self.pipDragGen == gen, let live, self.pip === t, let activeDown = self.pipDragDown,
                            activeDown.at == pressAt, activeDown.frame == startFrame,
                            Self.shouldCancelPipWindowDrag(
                                pressAt: pressAt, currentAt: curP, startFrame: startFrame, liveFrame: live)
                        else { return }
                        self.pipDragDown = nil
                        self.cancelPipWindowDrag(tile: t, startFrame: startFrame, at: curP)
                    }
                }
            } else if type == .leftMouseUp, let down = pipDragDown {
                let gen = pipDragGen
                pipDragDown = nil
                if let t = pip {
                    let tid = t.id
                    let pressAt = down.at
                    let startFrame = down.frame
                    let curP = p
                    DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                        let live = pipWindowFrame(tid)
                        DispatchQueue.main.async {
                            guard let self, self.pipDragGen == gen, let live, self.pip === t,
                                Self.shouldCancelPipWindowDrag(
                                    pressAt: pressAt, currentAt: curP, startFrame: startFrame, liveFrame: live)
                            else { return }
                            self.pinPipToStageFrame(startFrame, tile: t)
                        }
                    }
                }
            }
            let vf = m.pipPictureFrame(in: self)
            let k = vf.width / max(pf.width, 1)
            let at = hand?.seen(at: p) ?? CGPoint(x: vf.minX + (p.x - pf.minX) * k, y: vf.maxY - (p.y - pf.minY) * k)
            if hand == nil { cursor.position = at }
            if !m.pipBarShown { m.setPipBar(true) }
            if let w = window {
                let q = w.convertPoint(toScreen: convert(at, to: nil))
                seenAt = CGPoint(x: q.x, y: mainTop() - q.y)
            }
            let local = m.convert(at, from: self)
            let leaveZone = MiniPlayer.classifyHit(
                local: local, bounds: m.bounds, isPip: true, pipBarFrame: m.pipBar.frame,
                pipBarVisible: true, inset: MiniPlayer.edge, corner: MiniPlayer.cornerEdge)
            if NSEvent.pressedMouseButtons == 0,
                leaveZone != .videoBody || modifiers.contains(.option),
                !holdsPointer(popups, p, place: pf)
            {
                let keepChrome = leaveZone != .outside
                leavePip(to: seenAt, keepBar: keepChrome)
                if keepChrome {
                    m.updateActiveZone(leaveZone, option: modifiers.contains(.option))
                }
            } else if type == .mouseMoved, NSEvent.pressedMouseButtons == 0 {
                probeTopWindowForPip(at: seenAt)
            }
            return
        }
        if pipInside { leavePip() }
        // "In a tile" means on the stage: a display change or a wake can move the stage away from under the
        // pointer.
        guard let t = inside, tiles[t.id] === t, let r = place(t), stageBounds.contains(p) else {
            if let cur = inside {
                let keepTile = tiles[cur.id] === cur && !cur.closing
                if !stageBounds.contains(p), warpInFlight, stageBounds.contains(lastWarpTo) {
                    return
                }
                if !stageBounds.contains(p) {
                    let realRects = cachedRealScreenRects()
                    if Self.isDisplayCornerSlip(at: p, seenAt: seenAt, stageBounds: stageBounds, realRects: realRects) {
                        let keep = seenAt
                        endInside(why: "edge", to: keep, yours: keepTile)
                        warp(keep)
                        seenAt = keep
                        return
                    }
                } else if seenAt != .zero, !stageBounds.contains(seenAt) {
                    let keep = seenAt
                    endInside(why: "off the stage", to: keep, yours: keepTile)
                    warp(keep)
                    seenAt = keep
                    return
                }
                endInside(why: "off the stage", yours: keepTile)
            }  // its didSet is not run on every move over the canvas
            if !stageBounds.contains(p) {
                seenAt = p
                // Once the pointer moves > 6 pt inward away from the released physical edge, clear edge-pin state
                // immediately so later visits to the tile edge are not held by a stale 5 s Dock/Menu Bar pin.
                if edgeReleaseX != nil || edgeReleaseY != nil {
                    let nearX = edgeReleaseX.map { abs(p.x - $0) <= 6 } ?? false
                    let nearY = edgeReleaseY.map { abs(p.y - $0) <= 6 } ?? false
                    if !nearX, !nearY {
                        edgeReleaseX = nil
                        edgeReleaseY = nil
                        edgeReleaseAt = 0
                    }
                }
            }
            // a fast hand crossed the one point where the two displays meet, or a jump out of a tile
            // has not landed yet: clamp back to the nearest real display corner (or warp-in-flight spot).
            if stageBounds.contains(p) {
                if warpInFlight, !stageBounds.contains(lastWarpTo) { return }
                clampPointerOffStage(p, delta: delta, jumped: jumped, warpAt: warpAt)
            } else if mine, type == .leftMouseDown {
                let pt = convert(windowPoint, from: nil)
                // Only dismiss from the monitor when clicking another bar; empty-canvas and tile clicks are
                // dismissed AND consumed inside mouseDown/rightMouseDown so clicks never bleed through.
                if let pop = newWindowPopover, !pop.frame.contains(pt),
                    onBars(pt) || mini?.takesPointer(at: pt) == true,
                    toolButtons.first.map({ $0.convert($0.bounds, to: self).contains(pt) }) != true
                {
                    closeNewWindowPopover(animated: true)
                }
                if let pop = tabDrawerPopover, !pop.frame.contains(pt),
                    onBars(pt) || mini?.takesPointer(at: pt) == true
                {
                    closeTabDrawer(animated: true, restoreFocus: false)
                }
                barPressed =
                    onBars(pt) || mini?.takesPointer(at: pt) == true || isOnFocusedHeaderAction(at: pt)
            } else if mine, type == .leftMouseUp || type == .rightMouseDown {
                let wasBar = barPressed
                if type == .leftMouseUp {
                    barPressed = false
                    if pressMode.isBar { pressMode = .idle }
                }
                let pt = convert(windowPoint, from: nil)
                if type == .rightMouseDown, let pop = newWindowPopover, !pop.frame.contains(pt),
                    onBars(pt) || mini?.takesPointer(at: pt) == true,
                    toolButtons.first.map({ $0.convert($0.bounds, to: self).contains(pt) }) != true
                {
                    closeNewWindowPopover(animated: true)
                }
                if type == .rightMouseDown, let pop = tabDrawerPopover, !pop.frame.contains(pt) {
                    closeTabDrawer(animated: true, restoreFocus: false)
                }
                let nearFullMarginClick: Bool = {
                    guard type == .leftMouseUp, let a = away, cam.near(tileView(a)) else { return false }
                    return Self.shouldKeepNearFullFocusOnMarginClick(
                        isNearFull: true, tileViewRect: cam.toView(a.layer.frame),
                        clickViewPoint: pt, onOtherTile: underPointer(pt).1 != nil)
                }()
                // the end of a drag by the browser's header is no click outside, whoever saw it first (endLostPress)
                if !onMap, !wasBar, type == .rightMouseDown || !pressOver, drag?.carried != true, !onBars(pt),
                    mini?.takesPointer(at: pt) != true, !isOnFocusedHeaderAction(at: pt), !nearFullMarginClick
                {
                    hold = holdStep(hold, .clickOutside)
                    // a click on the canvas outside the window: it is no longer yours, and no 2 s look
                    // takes you back. Not a click in another app, on another desktop, or on the PlayBar
                }
            } else if type == .mouseMoved {
                let pt = viewPoint(p)
                if window?.styleMask.contains(.fullScreen) == true,
                    pt.y >= bounds.maxY - 120 || fullScreenMenuReveal > 0
                {
                    refreshFullScreenMenuReveal(animated: true)
                    armFullScreenMenuRevealWatch(for: 0.9)
                }
                let returnedToTile = away.map { backIn($0, p, syncFallback: false) } ?? false
                if !returnedToTile {
                    if let seam = splitSeam, !seam.isHidden, seam.alphaValue > 0.01 {
                        let sp = seam.convert(pt, from: self)
                        if seam.takes(sp) || seam.shown { seam.pointer(at: sp) }
                    }
                    if !(foreignOverlayHitAt > 0 && CACurrentMediaTime() - foreignOverlayHitAt < 0.5),
                        immersed
                            || focusGrabber.map({ $0.interactive && !$0.isHidden && $0.alphaValue > 0.01 }) == true
                    {
                        dwell(pt)
                    }
                    if toolbarDeferred {
                        if HotSettings.shared.toolbarPlace != "Left" {
                            guard let bar = toolbar else {
                                cancelToolbarDefer()
                                return
                            }
                            if pt.y < bar.frame.minY - 36 {
                                cancelToolbarDefer()
                            } else if abs(pt.x - toolbarDeferAnchorX) > 12 {
                                deferToolbarReveal(anchorX: pt.x)
                            }
                        } else if pt.x >= 96 || pt.y >= 72 {
                            cancelToolbarDefer()
                        }
                    } else if barsNear, !nearBars(pt) {
                        barsNear = false
                        fadeBars()
                    }
                }
            } else if type == .flagsChanged {
                let pureOpt = QuickPeekPolicy.isPureOptionHeld(modifiers)
                updateQuickPeek(
                    at: viewPoint(p), optionHeld: pureOpt, rawOptionHeld: modifiers.contains(.option))
                let cmdCtrl = !modifiers.intersection([.command, .control]).isEmpty
                let curShortcutMod = !modifiers.intersection([.command, .control, .option, .function]).isEmpty
                let prevShortcutMod = lastShortcutModHeld
                lastShortcutModHeld = curShortcutMod
                if !cmdCtrl {
                    keysSent = false
                    shotKeysSent = false
                }
                if let m = mini, m.isPip, !m.held {
                    m.updateOptionModifier(modifiers.contains(.option), atScreenPoint: p)
                }
                if Self.shouldProbeStrayPanelsOnModifierChange(
                    prevHasShortcutMod: prevShortcutMod, curHasShortcutMod: curShortcutMod,
                    hasStage: !stages.isEmpty, familyFrontOrInside: inside != nil || away != nil || familyFront)
                {
                    scheduleShortcutStrayBurst()
                }
                if cmdCtrl || modifiers.contains(.function),
                    (focus != nil || away != nil || modifiers.contains(.shift) || modifiers.contains(.function)),
                    NSApp.isActive || familyFront
                {
                    topWindowCache = (0, .zero, -99)
                    wake(force: true)
                    checkSystemAndShotKeysNow()
                }
            }
            return
        }
        if type == .flagsChanged {  // a shortcut may open another app's panel: looks for it (bringHome)
            let cmdCtrl = !modifiers.intersection([.command, .control]).isEmpty
            let curShortcutMod = !modifiers.intersection([.command, .control, .option, .function]).isEmpty
            let prevShortcutMod = lastShortcutModHeld
            lastShortcutModHeld = curShortcutMod
            if !cmdCtrl {
                keysSent = false
                shotKeysSent = false
            }
            if !modifiers.intersection([.command, .control, .option]).isEmpty {
                topWindowCache = (0, .zero, -99)
            }
            // Wake on Command, Control, or Function (Fn+E Emoji Picker); plain Shift while typing stays asleep.
            if cmdCtrl || modifiers.contains(.function) {
                wake(force: true)
                checkSystemAndShotKeysNow()
            }
            if Self.shouldProbeStrayPanelsOnModifierChange(
                prevHasShortcutMod: prevShortcutMod, curHasShortcutMod: curShortcutMod,
                hasStage: !stages.isEmpty, familyFrontOrInside: inside != nil || away != nil || familyFront)
            {
                scheduleShortcutStrayBurst()
                lookSoon = max(lookSoon, t0 + 1)
                wakeLookTimer(urgent: true)
            }
            return
        }
        // the canvas draws this pointer per tick: the link runs while it moves, and sleeps when it rests
        wake()
        let endedDrop = dropping && (NSEvent.pressedMouseButtons == 0 || type == .leftMouseUp)
        if endedDrop {
            dropping = false
            pageDown = nil
            pageDownDragCount = nil
            grab = nil
            wideTill = min(wideTill, t0 + 0.25)
            lookSoon = max(lookSoon, t0 + 0.35)
            wakeLookTimer(urgent: true)
        }
        if let q = onCanvas(t, p, atStage: p) { seenAt = q }
        // Taken from p, not a second read of the pointer: between the two reads it moved, and one move was
        // both past the edge and still inside, so it went out and in again.
        let q = hand?.paced(p) ?? p
        let at = drawn(q, t, r)
        // The drawn pointer stays on your screen, as at any screen edge: where the tile reaches the
        // canvas's edge or past it there is nothing to go out to. Without this the pointer went out at the
        // window's edge, landed 2 points inside the canvas and so inside the tile, and the next move took
        // it in again, in and out on every move.
        let flushPageEdge =
            page?.id == t.id
            && (stageBounds.at(CGPoint(x: r.midX, y: r.midY)).map {
                Self.isAtFlushPageEdge(at: at, bounds: bounds, place: r, stage: $0)
            } ?? false)
        // Half a point: the last row of a window that fills the screen is the screen's edge, not a way out;
        // a mouse-up always ends its press below.
        if (!onView(at) || flushPageEdge), !held(t),
            !holdsPointer(popups, p, place: r, overlayFrames: activeOverlayPopupFrames(for: t.id)),
            type != .leftMouseUp
        {
            // held: in full screen the window covers the hidden display and the pointer may be anywhere
            // on it.
            let past = max(bounds.minX - at.x, at.x - bounds.maxX, bounds.minY - at.y, at.y - bounds.maxY, 0.01)
            // External drag or browser-initiated drag out to the screen edge: release right to the physical edge.
            if isActiveTileDrag() { return goOutAtExactEdge(t, p, at: at, why: "drag") }
            if type == .mouseMoved, NSEvent.pressedMouseButtons == 0 {
                let elapsed = edgeDwellStart > 0 ? t0 - edgeDwellStart : nil
                switch Self.edgeReleaseDecision(
                    at: at, bounds: bounds, past: past, immersed: immersed, headUp: headUp, dwellElapsed: elapsed,
                    flushEdge: flushPageEdge)
                {
                case .release(let why):
                    return goOutAtExactEdge(t, p, at: at, why: why)
                case .armDwell:
                    if edgeDwellStart == 0 {
                        edgeDwellStart = t0
                        let stamp = t0
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                            guard let self, self.inside === t, self.edgeDwellStart == stamp,
                                NSEvent.pressedMouseButtons == 0,
                                let curP = CGEvent(source: nil)?.location, let curR = self.place(t)
                            else { return }
                            let curQ = hand?.paced(curP) ?? curP
                            let curAt = self.drawn(curQ, t, curR)
                            let curPast = max(
                                self.bounds.minX - curAt.x, curAt.x - self.bounds.maxX,
                                self.bounds.minY - curAt.y, curAt.y - self.bounds.maxY, 0)
                            let curFlush =
                                self.page?.id == t.id
                                && (self.stageBounds.at(CGPoint(x: curR.midX, y: curR.midY)).map {
                                    Self.isAtFlushPageEdge(at: curAt, bounds: self.bounds, place: curR, stage: $0)
                                } ?? false)
                            if case .release(let why) = Self.edgeReleaseDecision(
                                at: curAt, bounds: self.bounds, past: curPast, immersed: self.immersed,
                                headUp: self.headUp, dwellElapsed: 0.12, flushEdge: curFlush)
                            {
                                self.goOutAtExactEdge(t, curP, at: curAt, why: why)
                            }
                        }
                    }
                    // Suppress pullBack's 30 ms edgeHome warp while edge dwell is armed so the 120 ms timer can fire.
                    return
                case .none:
                    edgeDwellStart = 0
                }
            } else {
                edgeDwellStart = 0
            }
            dwell(at)  // FocusMode.swift
            if !onView(at) {
                if type == .leftMouseDown || type == .rightMouseDown {
                    pressedPage()
                    if type == .leftMouseDown, !r.contains(p), let q = edgeHome(t) {
                        log(
                            "pointer: a press while your hand pushed past the edge, the click goes where you see the pointer"
                        )
                        return madeClick(at: q) { self.inside === t }
                    }
                }
                return pullBack(t, past: past)
            }
        }
        edgePast = 0
        edgeDwellStart = 0
        // Settings lay over the tile, the real pointer stayed on the stage, and every click was Chrome's.
        // On another window of this app the pointer comes out too, at the same spot, so the click is that
        // window's.
        if type == .mouseMoved {
            if !immersed, barsNear, !nearBars(at) {
                barsNear = false
                fadeBars()
            }  // over the window they only go: out comes from the canvas
            let u = underPointer(at, tiles: false).0
            // Only leave the tile for a bar or mini player when the user actually moved onto it; a PlayBar or
            // MiniPlayer appearing or settling under a stationary pointer must never kick the pointer out.
            let movedDist = hypot(delta.x, delta.y)
            let miniHit = mini?.takesPointer(at: at) == true
            if (u == .own && (!miniHit || movedDist > 0.5)) || (u == .bar && movedDist > 0.5) {
                if u == .bar,
                    focusGrabber.map({
                        $0.interactive && !$0.isHidden && $0.alphaValue > 0.01 && $0.frame.contains(at)
                    }) == true
                {
                    dwell(at)
                } else if u == .bar, let seam = splitSeam, !seam.isHidden, seam.alphaValue > 0.01 {
                    let sp = seam.convert(at, from: self)
                    if seam.takes(sp) { seam.pointer(at: sp) }
                }
                return goOut(t, p, why: u == .own ? "own window" : "bar")
            }
            dwell(at)  // Before the panel: out on another app's window the bars go too.
            // Any floating macOS or third-party overlay (Notification Center, Screenshot HUD/thumbnail,
            // Control Center, Menu Bar, notch utility, etc.) is detected pixel-exactly via WindowServer.
            if !shotThumbnailRects.isEmpty,
                shotThumbnailRects.contains(where: { $0.insetBy(dx: -8, dy: -8).contains(seenAt) })
            {
                return goOut(t, p, why: "screenshot")
            }
            probeTopWindow(over: t)
        }
        // a press may open a menu: a look now and up to 12 Hz for 0.5 s
        if [.leftMouseDown, .rightMouseDown, .leftMouseUp].contains(type) {
            // No guess. A guessed wide picture made 2 new streams per tab click at the part-of-stage
            // rate. The menu's own evidence (the look, AX notices) makes the picture wide, already
            // grown: one new stream for a menu, none for a tab click. Cost: a menu shows up to 33 ms
            // later.
            if type == .rightMouseDown {
                wideTill = CACurrentMediaTime() + 1.5
                setWide(t, true)
            }  // review: a right press always opens a menu; its stream change overlaps Chrome drawing it
            lookSoon = CACurrentMediaTime() + 0.5
            wakeLookTimer(urgent: true)
            lookMenus()
            if type != .leftMouseUp { pressedPage() }
            if type == .leftMouseDown {
                pageDown = (p, t.region ?? r)
                pageDownDragCount = NSPasteboard(name: .drag).changeCount
                grab = nil
            }
        }
        if endedDrop, type == .leftMouseUp { return }
        let down = type == .leftMouseUp ? pageDown : nil
        if type == .leftMouseUp { pageDownDragCount = nil }
        if type == .leftMouseUp, let d = down {
            pageDown = nil
            if hypot(p.x - d.at.x, p.y - d.at.y) < 6, popups.isEmpty, activeOverlayPopupFrames(for: t.id).isEmpty {
                clickFocus(t)
            }
        }  // a drag selects text or clicking over an open popup/IME overlay never hijacks focus
        if type == .leftMouseUp {  // you may have dragged the real window by its tab strip: put it back at its place
            // A full-screen page owns the whole display (and may be center-cropped while wide); never snap it to a crop.
            guard page?.id != t.id else { return }
            // Only ask Chrome for its window geometry when the press could have moved the window (top 100 pt chrome
            // header, a drag > 4 pt, or an active header grab/pull), avoiding cross-process AX IPC on normal page clicks.
            let mayHaveMovedWindow =
                grab != nil || pulled == t.id
                || down.map { $0.at.y <= $0.frame.minY + 100 || hypot(p.x - $0.at.x, p.y - $0.at.y) > 4 } == true
            if mayHaveMovedWindow, popups.isEmpty, activeOverlayPopupFrames(for: t.id).isEmpty, let ax = t.ax {
                axQueue.async {
                    if let f = axFrame(ax), !near(f, r) {
                        DispatchQueue.main.async {
                            if self.page?.id != t.id, self.popups.isEmpty,
                                self.activeOverlayPopupFrames(for: t.id).isEmpty, let q = self.place(t)
                            {
                                self.move(ax, to: q) { t.lookBack() }
                            }
                        }
                    }
                }
            }
            // grabHeader's mouse-up, and your button is still down: the rest of the drag is the canvas's
            if let g = grab, g.id == t.id, handHolds(), sourcePID == Int64(getpid()) {
                let from = drawn(g.at, t, r)
                goOut(t, p, why: "header")
                carry(t, from: from)
            }
            guard mayHaveMovedWindow else { return }
            // place(t) now, not r: the places may have changed since. At once; the look below is for a
            // move that Chrome's own drag undid. Skip while popups/menus are open so top-toolbar clicks
            // (Extensions, Profile, Downloads, Address bar) never auto-close Chrome's popover.
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.popups.isEmpty, self.activeOverlayPopupFrames(for: t.id).isEmpty,
                    let pid = t.pid
                else { return }
                let known = t.ax
                // Chrome is busy with your click, so the question waits here, not on the main
                // thread (it cost 5.6 ms of pointer time there).
                axQueue.async {
                    // not one on its way into full screen: Chrome's notice may not be here yet, and a window
                    // looked for now is asked out of it
                    guard let ax = axWindow(t.id, pid: pid, known: known), let f = axFrame(ax), !near(f, r),
                        axFull(ax) != true
                    else { return }
                    DispatchQueue.main.async {
                        guard self.popups.isEmpty, self.activeOverlayPopupFrames(for: t.id).isEmpty else { return }
                        self.lookAgain(t)
                    }
                }
            }
        }
        // Loop 1 review CM11: a press past the edge before the look let the pointer out lands on the bare
        // stage. Only a row for now: does it happen in a normal run?
        if type == .leftMouseDown, !r.contains(p),
            !holdsPointer(popups, p, place: r, overlayFrames: activeOverlayPopupFrames(for: t.id))
        {
            log(
                "pointer: a press at \(Int(p.x - r.minX)),\(Int(p.y - r.minY)) past window \(t.id)'s edge, before the look let the pointer out"
            )
        }
        // held: the window is in full screen for a moment and larger than its place
        let dragOut = isActiveTileDrag()
        guard pastEdge(t, q, r, at), NSEvent.pressedMouseButtons == 0 || dragOut, !held(t) else { return }
        // Chrome's own menus and lists are small windows that can reach past the window's edge, so the
        // pointer may go there. An open Chrome menu of this tile (layer 101) holds the pointer in the tile
        // until it closes, else your first click on the canvas only closes it. Use the 0.2 s look's list
        // first, a list of its own only when it has nothing.
        guard !holdsPointer(popups, p, place: r, overlayFrames: activeOverlayPopupFrames(for: t.id)) else { return }
        // An active external or browser-initiated drag exits immediately past the tile's edge without waiting
        // for `lookSoon` so dragging an image/link or screenshot across Split Focus or Overview never stalls.
        if dragOut { return goOut(t, p, why: "drag") }
        // The way out waited for a fresh window list off the main thread. For those 1 to 3 moves the real
        // pointer ran on over the hidden display, stopped at that display's edge, and came out wherever it
        // had got to (clamped to your screen's bottom edge). With no menu of this window at the last look
        // (0.2 s old at most) and no press in the last 0.5 s that could have opened one, it goes out now,
        // in this same move.
        if popups.isEmpty, t0 > lookSoon { return goOut(t, p, why: "edge") }
        // The list of the menu look is up to 1/30 s old when a menu is open, 0.2 s else. So a fresh look
        // runs before the pointer goes out, off the main thread (lookMenus ends it). This list on the main
        // thread made a move past the edge cost up to 21 ms, a dropped frame or two.
        lookMenus()
    }

    /// Your hand while another app has the mouse: a look at where the pointer is, per frame in a window and by
    /// this timer. Reuses `stagePoint` from `frame()` and skips synthetic `NSEvent.mouseEvent` allocation.
    func followHand(stagePoint: CGPoint? = nil) {
        guard let p = stagePoint ?? CGEvent(source: nil)?.location, p != handWas else { return }
        let prev = handWas
        handWas = p
        let moveDelta = prev == .zero ? CGPoint.zero : CGPoint(x: p.x - prev.x, y: p.y - prev.y)
        guard inside != nil || stageBounds.contains(p) else {
            seenAt = p
            return
        }  // over another app too: a pointer lost on the hidden display comes back here
        let down = NSEvent.pressedMouseButtons != 0
        pointerEvent(
            type: down ? .leftMouseDragged : .mouseMoved, mine: false, delta: moveDelta,
            modifiers: NSEvent.modifierFlags, windowPoint: .zero, preReadStage: p)
    }
    /// Dynamic cadence for `lookTimer`: 40 Hz (25 ms) while dragging a browser header, 10 Hz during active menu/
    /// screenshot chords, 5 Hz during post-click/popup burst or fallback without `Hand`, 2 Hz during active
    /// interaction with no popup open, and 0.5 Hz when idle or outside a tile.
    static func lookTimerInterval(
        inside: Bool, fastMenu: Bool, lookSoon: Bool, hasPopups: Bool, inputIdle: Double, hasHand: Bool,
        headerDrag: Bool = false
    ) -> Double {
        guard inside else { return 2.0 }
        if headerDrag { return 0.025 }
        if fastMenu { return 0.1 }
        if lookSoon { return 0.2 }
        if !hasPopups && inputIdle > 1.5 { return 2.0 }
        if hasPopups || !hasHand { return 0.2 }
        return 0.5
    }

    /// Pulls `lookTimer` out of its backed-off/idle cadence without fighting the active 0.5 s / 0.2 s cadence.
    /// Scroll and pointer motion only wake a throttled idle timer, while explicit clicks, modifiers, and AX menu
    /// pokes pass `urgent: true` for immediate popup detection.
    func wakeLookTimer(urgent: Bool = false) {
        let now = CACurrentMediaTime()
        let soon = now <= lookSoon
        let ceiling = urgent ? 0.12 : (soon ? 0.22 : 0.55)
        guard inside != nil, let t = lookTimer, t.fireDate.timeIntervalSinceNow > ceiling else { return }
        t.fireDate = Date(timeIntervalSinceNow: (urgent || soon) ? 0.05 : 0.2)
    }
    func startLooks() -> Timer {
        // Outside a tile (and not inside PiP), 2 s safety fallback catches a pointer lost on the hidden display
        // while local monitors handle normal canvas motion. Inside a tile or floating PiP, keep active polling so
        // PiP drag cancellation always fires promptly.
        let baseInterval = (inside == nil && !pipInside) ? 2.0 : 0.2
        let l = Timer.scheduledTimer(withTimeInterval: baseInterval, repeats: true) { [weak self] timer in
            guard let s = self else { return }
            if s.inside == nil {
                if s.pipInside {
                    s.followHand()
                    timer.fireDate = Date(timeIntervalSinceNow: 0.1)
                } else if !s.outOfSight {
                    s.followHand()
                }
                return
            }
            let now = CACurrentMediaTime()
            let inputIdle = Tile.cachedInputIdle(at: now).input
            // While Hand is running, frame() and 20 Hz armHandWatch handle active cursor motion; fall back here when
            // link ticks are quiet so a lost stage cursor is still caught on every timer tick.
            if hand == nil || now - s.lastTick > 0.05 {
                s.followHand()
            }
            // Check Cmd+Shift+3/4/5 via cheap keyState without polling CGWindowList while Cmd is held.
            let headerDrag =
                (NSEvent.pressedMouseButtons & 1 != 0)
                && (s.pageDown.map({ $0.at.y <= $0.frame.minY + 100 }) ?? false)
            let fastMenu =
                s.popups.contains(where: { $0.layer == 101 }) || s.inside?.reach != nil || shotKeysDown()
            let hasPopups = !s.popups.isEmpty || s.inside?.wide == true || s.inside?.reach != nil
            let nextInterval = Self.lookTimerInterval(
                inside: s.inside != nil, fastMenu: fastMenu, lookSoon: now <= s.lookSoon,
                hasPopups: hasPopups, inputIdle: inputIdle, hasHand: hand != nil, headerDrag: headerDrag)
            if abs(nextInterval - baseInterval) > 0.01 {
                timer.fireDate = Date(timeIntervalSinceNow: nextInterval)
            }
            // a window list asks the window server; mid-flight nothing over the tile can change
            guard s.fly == nil else { return }
            s.lookMenus()
        }
        l.tolerance = inside == nil ? 0.5 : 0.04
        RunLoop.main.add(l, forMode: .common)
        return l
    }
    /// Something lies over the tile's window, or not any more (Tile.wide). foreign: another app's window does,
    /// so the picture shows other apps' windows until nothing lies over it. Only wakes stream setup when the
    /// resolved capture source (`part`) or browser-only filter (`alone`) actually changes.
    func setWide(_ t: Tile, _ w: Bool, _ why: [String] = [], foreign: Bool = false) {
        let prevPart = t.part
        let prevAlone = t.alone
        let prevForeign = t.foreign
        let prevWide = t.wide
        if !w {
            t.foreign = false
        } else if foreign, !t.foreign {
            t.foreign = true
        }
        t.wide = w
        // Ignore same-process popups when neither the resolved capture source nor the filter mode changed.
        let foreignChanged = t.foreign != prevForeign && (w || prevWide)
        guard t.part != prevPart || t.alone != prevAlone || foreignChanged else { return }
        streamsCheckDue = true
        wake()
        if prevWide != w {
            log("capture: window \(t.id) \(w ? "part of the stage, over it: \(Set(why).sorted())" : "its own surface")")
        }
    }
    /// Another app's panel on the hidden display, where nobody sees it. Such an app opens on the active
    /// display, and Chrome with the keyboard makes that the hidden one; macOS lets no other app change it
    /// (CGSSetActiveMenuBarDisplayIdentifier returns 0 and does nothing). So the panel is moved to your screen,
    /// at the same place there, no wider than it.
    /// True when a modifier press or release involving a shortcut modifier (Cmd/Ctrl/Opt/Fn, never plain Shift)
    /// should run a short off-main stray-panel rescue burst so OS-level floating shortcut panels appear within ~30 ms.
    static func shouldProbeStrayPanelsOnModifierChange(
        prevHasShortcutMod: Bool, curHasShortcutMod: Bool, hasStage: Bool, familyFrontOrInside: Bool
    ) -> Bool {
        hasStage && familyFrontOrInside && (prevHasShortcutMod || curHasShortcutMod)
    }

    private static let overlayPopupFramesLock = NSLock()
    private static var overlayPopupFrames: [CGWindowID: [CGRect]] = [:]
    private static let rescuedPanelCacheLock = NSLock()
    private static var rescuedPanelAXCache: [CGWindowID: (pid: pid_t, ax: AXUIElement)] = [:]
    private static var heldModStrayTimer: DispatchSourceTimer?

    func activeOverlayPopupFrames(for tileID: CGWindowID) -> [CGRect] {
        Self.overlayPopupFramesLock.lock()
        defer { Self.overlayPopupFramesLock.unlock() }
        return Self.overlayPopupFrames[tileID] ?? []
    }

    private func setOverlayPopupFrames(_ frames: [CGRect], for tileID: CGWindowID) {
        Self.overlayPopupFramesLock.lock()
        if frames.isEmpty {
            Self.overlayPopupFrames.removeValue(forKey: tileID)
        } else {
            Self.overlayPopupFrames[tileID] = frames
        }
        Self.overlayPopupFramesLock.unlock()
    }

    private func clearOverlayPopupFrames(for tileID: CGWindowID) {
        Self.overlayPopupFramesLock.lock()
        Self.overlayPopupFrames.removeValue(forKey: tileID)
        Self.overlayPopupFramesLock.unlock()
    }

    private static func cachedRescuedPanelAX(id: CGWindowID, pid: pid_t) -> AXUIElement? {
        rescuedPanelCacheLock.lock()
        let entry = rescuedPanelAXCache[id]
        rescuedPanelCacheLock.unlock()
        guard let entry, entry.pid == pid else { return nil }
        if axWindowID(entry.ax) == id { return entry.ax }
        rescuedPanelCacheLock.lock()
        rescuedPanelAXCache.removeValue(forKey: id)
        rescuedPanelCacheLock.unlock()
        return nil
    }

    private static func storeRescuedPanelAX(_ ax: AXUIElement, id: CGWindowID, pid: pid_t) {
        rescuedPanelCacheLock.lock()
        if rescuedPanelAXCache.count > 64 { rescuedPanelAXCache.removeAll(keepingCapacity: true) }
        rescuedPanelAXCache[id] = (pid: pid, ax: ax)
        rescuedPanelCacheLock.unlock()
    }

    /// True when 2+ shortcut modifiers or Option are held so global shortcut overlays opened mid-hold are caught.
    static func shouldRunHeldModifierStrayPoll(flags: NSEvent.ModifierFlags) -> Bool {
        if flags.contains(.option) { return true }
        var count = 0
        if flags.contains(.command) { count += 1 }
        if flags.contains(.control) { count += 1 }
        if flags.contains(.shift) { count += 1 }
        if flags.contains(.function) { count += 1 }
        return count >= 2
    }

    /// Runs a self-cancelling off-main stray probe while shortcut modifiers remain held inside a tile or
    /// family-front window (25 ms for the first 250 ms, then 100 ms up to 2 s; skipped during mouse drags).
    private func ensureHeldModStrayPoll() {
        guard Self.heldModStrayTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let startedAt = CACurrentMediaTime()
        var lastProbeAt = 0.0
        timer.schedule(deadline: .now() + .milliseconds(25), repeating: .milliseconds(25), leeway: .milliseconds(5))
        var checking = false
        timer.setEventHandler { [weak self] in
            let tickNow = CACurrentMediaTime()
            guard let self, !Tile.quitting, !self.stages.isEmpty, !self.stageBounds.isEmpty,
                !self.systemAsleep, !self.sessionInactive, !self.isLockedOrSaver,
                self.inside != nil || self.away != nil || self.familyFront,
                tickNow - startedAt <= 2.0,
                Self.shouldRunHeldModifierStrayPoll(flags: NSEvent.modifierFlags)
            else {
                Self.heldModStrayTimer?.cancel()
                Self.heldModStrayTimer = nil
                return
            }
            if NSEvent.pressedMouseButtons != 0 { return }
            let elapsed = tickNow - startedAt
            let minGap = elapsed < 0.25 ? 0.0 : 0.10
            guard !checking, tickNow - lastProbeAt >= minGap else { return }
            lastProbeAt = tickNow
            checking = true
            let gen = self.strayBurstGen
            let hidden = self.stageBounds
            let pids = Set(self.tiles.values.compactMap(\.pid))
            let insideTile = self.inside
            let tileMap = insideTile.flatMap { t in self.place(t).map { self.handMap(t, $0) } }
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []
                let strays = strayPanels(list, on: hidden, not: pids)
                DispatchQueue.main.async {
                    checking = false
                    guard let self, self.strayBurstGen == gen, !strays.isEmpty, !Tile.quitting else { return }
                    let now = CACurrentMediaTime()
                    self.strayAt = self.strayAt.filter { $0.value > now }
                    let hits = strays.filter { s in
                        now > self.strayAt[s.id] ?? 0
                            && (s.auth || self.inside !== insideTile || tileMap == nil
                                || !Self.canCaptureThirdPartyInTile(
                                    frame: s.frame, layer: s.layer, tileMap: tileMap!))
                    }
                    guard !hits.isEmpty else { return }
                    self.strayBurstGen &+= 1
                    Self.heldModStrayTimer?.cancel()
                    Self.heldModStrayTimer = nil
                    for s in hits {
                        self.strayAt[s.id] = now + 0.5
                        self.bringHome(s.id, s.pid, s.frame, s.name)
                    }
                }
            }
        }
        Self.heldModStrayTimer = timer
        timer.resume()
    }

    /// Pure keyDown classifier for triggering `scheduleShortcutStrayBurst`, covering third-party clipboard and
    /// launcher chords (`Cmd+Shift+*`, `Opt+Space`, `Ctrl+Space`, `Cmd+Space`, and Function-key chords).
    static func shouldTriggerShortcutStrayBurst(flags: NSEvent.ModifierFlags, keyCode: UInt16) -> Bool {
        let mods = flags.intersection([.command, .control, .option, .shift, .function])
        if mods.isSuperset(of: [.command, .shift]) { return true }
        if keyCode == 49, mods.contains(.option) || mods.contains(.control) || mods.contains(.command) {
            return true
        }
        return !mods.intersection([.command, .control, .function]).isEmpty
    }

    /// Runs short coalesced off-main stray-panel probes after a shortcut modifier press, release, or modified keyDown
    /// so non-activating OS-level floating panels opened on the hidden display are rescued to the real screen fast.
    func scheduleShortcutStrayBurst() {
        guard !Tile.quitting, !stages.isEmpty, !stageBounds.isEmpty, !systemAsleep,
            !sessionInactive, !isLockedOrSaver
        else { return }
        strayBurstGen &+= 1
        let gen = strayBurstGen
        if Self.shouldRunHeldModifierStrayPoll(flags: NSEvent.modifierFlags),
            inside != nil || away != nil || familyFront
        {
            ensureHeldModStrayPoll()
        }
        for delay in [0.0, 0.012, 0.030, 0.070, 0.150] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.strayBurstGen == gen, !Tile.quitting, !self.stages.isEmpty,
                    !self.stageBounds.isEmpty, !self.systemAsleep, !self.sessionInactive, !self.isLockedOrSaver
                else { return }
                let hidden = self.stageBounds
                let pids = Set(self.tiles.values.compactMap(\.pid))
                let insideTile = self.inside
                let tileMap = insideTile.flatMap { t in self.place(t).map { self.handMap(t, $0) } }
                DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []
                    let strays = strayPanels(list, on: hidden, not: pids)
                    let liveStageKeys = Set(strays.map { StrayWindowKey(pid: $0.pid, id: $0.id) })
                    DispatchQueue.main.async {
                        guard let self, self.strayBurstGen == gen, !Tile.quitting else { return }
                        let now = CACurrentMediaTime()
                        self.pruneUnreachableStrays(liveKeys: liveStageKeys, now: now)
                        guard !strays.isEmpty else { return }
                        self.strayAt = self.strayAt.filter { $0.value > now }
                        let hits = strays.filter { s in
                            !self.isStraySuppressed(StrayWindowKey(pid: s.pid, id: s.id), now: now)
                                && now > self.strayAt[s.id] ?? 0
                                && (s.auth || self.inside !== insideTile || tileMap == nil
                                    || !Self.canCaptureThirdPartyInTile(
                                        frame: s.frame, layer: s.layer, tileMap: tileMap!))
                        }
                        guard !hits.isEmpty else { return }
                        self.strayBurstGen &+= 1
                        for s in hits {
                            self.strayAt[s.id] = now + 0.5
                            self.bringHome(s.id, s.pid, s.frame, s.name, auth: s.auth)
                        }
                    }
                }
            }
        }
    }

    /// Pure decision for whether `bringHome` should leave the active tile immediately before AX confirmation:
    /// only system auth prompts (`auth == true`) leave immediately; third-party strays defer `leaveTile` until
    /// `strayAXQueue` confirms a movable AX window exists so unreachable menu-bar helpers never kick the user out.
    static func shouldLeaveTileBeforeStrayAX(auth: Bool) -> Bool { auth }

    /// Suppresses retrying a stray panel only after 3 consecutive AX failures, expiring after 5 s so a single
    /// transient AX timeout never strands a launcher or clipboard panel on the hidden display.
    static let strayFailureThreshold = 3
    static let strayBlacklistTTL: Double = 5.0

    func isStraySuppressed(_ key: StrayWindowKey, now: Double = CACurrentMediaTime()) -> Bool {
        guard let rec = unreachableStrays[key] else { return false }
        if now >= rec.until {
            unreachableStrays.removeValue(forKey: key)
            return false
        }
        return rec.failures >= Self.strayFailureThreshold
    }

    func recordStrayFailure(_ key: StrayWindowKey, now: Double = CACurrentMediaTime()) {
        let prev = unreachableStrays[key]
        let count = (prev.map { now < $0.until ? $0.failures : 0 } ?? 0) + 1
        unreachableStrays[key] = (failures: count, until: now + Self.strayBlacklistTTL)
    }

    func pruneUnreachableStrays(liveKeys: Set<StrayWindowKey>, now: Double = CACurrentMediaTime()) {
        unreachableStrays = unreachableStrays.filter { liveKeys.contains($0.key) && now < $0.value.until }
    }

    func bringHome(
        _ id: CGWindowID, _ pid: pid_t, _ f: CGRect, _ name: String,
        auth: Bool = false,
        then: ((Bool) -> Void)? = nil
    ) {
        let key = StrayWindowKey(pid: pid, id: id)
        if !auth, isStraySuppressed(key) {
            then?(false)
            return
        }
        if Self.shouldLeaveTileBeforeStrayAX(auth: auth) {
            panelRescueUntil = max(panelRescueUntil, CACurrentMediaTime() + 0.35)
            topWindowCache = (0, .zero, -99)
            leaveTile(why: "other window", yours: true)
        }
        let s = realScreenFrame(visible: false)
        let to = homeFrame(f, from: stageBounds.at(CGPoint(x: f.midX, y: f.midY)) ?? f, to: s)
        let sizeMatches = abs(to.width - f.width) <= 2 && abs(to.height - f.height) <= 2
        strayAXQueue.async { [weak self] in
            let ax =
                Self.cachedRescuedPanelAX(id: id, pid: pid)
                ?? axWindowWithTimeout(id, pid: pid, timeout: strayAXTimeout)
            guard let ax else {
                log("panel: \(name)'s window \(id) on the hidden display cannot be reached")
                DispatchQueue.main.async {
                    if !auth { self?.recordStrayFailure(key) }
                    then?(false)
                }
                return
            }
            AXUIElementSetMessagingTimeout(ax, strayAXTimeout)
            Self.storeRescuedPanelAX(ax, id: id, pid: pid)
            let ok = Self.applyMoveSync(ax, to: to, sizeMatches: sizeMatches, sizeFirst: !sizeMatches)
            DispatchQueue.main.async {
                if ok {
                    self?.unreachableStrays.removeValue(forKey: key)
                    if !Self.shouldLeaveTileBeforeStrayAX(auth: auth) {
                        self?.panelRescueUntil = max(self?.panelRescueUntil ?? 0, CACurrentMediaTime() + 0.35)
                        self?.leaveTile(why: "other window", yours: true)
                    }
                    self?.topWindowCache = (0, .zero, -99)
                } else if !auth {
                    self?.recordStrayFailure(key)
                }
                then?(ok)
            }
            if ok {
                log(
                    "panel: \(name)'s window \(id) came from the hidden display, \(Int(f.width))x\(Int(f.height)) to \(Int(to.minX)),\(Int(to.minY)) \(Int(to.width))x\(Int(to.height))"
                )
            }
        }
    }
    /// Command-Space belongs to a third-party launcher. Leave the tile immediately, cancel stray burst races, and
    /// rescue the panel straight onto the real screen via cached AX. Only fall back to tagged private-state
    /// re-toggle if AX cannot reach or move the panel off the hidden display.
    func launcherHere() {
        strayBurstGen &+= 1
        panelRescueUntil = max(panelRescueUntil, CACurrentMediaTime() + 0.35)
        leaveTile(why: "system key")
        guard !launching else { return }
        launching = true
        let hidden = stageBounds
        let pids = Set(tiles.values.compactMap(\.pid))
        let old = straysSeen
        let look = {
            strayPanels(
                (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? [], on: hidden, not: pids
            ).first { !$0.auth && !old.contains($0.id) }
        }
        let finish: () -> Void = { [weak self] in
            DispatchQueue.main.async { self?.launching = false }
        }
        let probeDelays: [Double] = [0.0, 0.010, 0.025, 0.060, 0.120]
        func probe(index: Int) {
            guard !Tile.quitting, index < probeDelays.count else {
                finish()
                return
            }
            let wait = index == 0 ? 0.0 : probeDelays[index] - probeDelays[index - 1]
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, !Tile.quitting else {
                    finish()
                    return
                }
                guard let panel = look() else {
                    probe(index: index + 1)
                    return
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else {
                        finish()
                        return
                    }
                    self.bringHome(panel.id, panel.pid, panel.frame, panel.name) { ok in
                        DispatchQueue.global(qos: .userInteractive).async {
                            let stillOnStage =
                                !ok
                                || ((CGWindowListCopyWindowInfo([.optionIncludingWindow], panel.id) as? [[String: Any]])?
                                    .first.flatMap(wsFrame).map { hidden.contains(CGPoint(x: $0.midX, y: $0.midY)) }
                                    ?? false)
                            if !stillOnStage {
                                finish()
                                return
                            }
                            let endWait = CACurrentMediaTime() + 0.5
                            while spaceDown(), CACurrentMediaTime() < endWait { usleep(5_000) }
                            var closed = false
                            if !spaceDown() {
                                pressCommandSpace()
                                let closeEnd = CACurrentMediaTime() + 0.25
                                while CACurrentMediaTime() < closeEnd {
                                    if !onScreen(panel.id) {
                                        closed = true
                                        break
                                    }
                                    usleep(5_000)
                                }
                            }
                            if closed {
                                usleep(20_000)
                                pressCommandSpace()
                            }
                            log(
                                "panel: \(panel.name) opened on the hidden display, \(closed ? "opened again" : "it did not close")"
                            )
                            finish()
                        }
                    }
                }
            }
        }
        probe(index: 0)
    }
    /// The address bar's list made the picture a part of the stage, cut at the window's place, while the window
    /// itself sat some points lower, so the page jumped down in the tile. The part follows the real window, and
    /// the window goes back to its place when no button is down and no menu is open (a move closes Chrome's
    /// lists), at most every 2 s.
    func followFrame(_ t: Tile, _ f: CGRect?, _ r: CGRect, menus: Bool) {
        // A full-screen page owns the whole display (and may be center-cropped while wide); never drag or lookAway.
        guard page?.id != t.id else { return }
        if !dropping, let f, let d = pageDown, t.staged, !held(t), NSEvent.pressedMouseButtons & 1 == 1,
            let p = CGEvent(source: nil)?.location, handTakes(f, hand: p)
        {
            return grabHeader(t, r, pressed: d.at, hand: p)
        }
        guard let o = t.region else { return }  // nil: the window shares its place and shows alone
        guard let f, !near(f, r), abs(f.minX - r.minX) < 80, abs(f.minY - r.minY) < 80, abs(f.width - r.width) <= 2,
            abs(f.height - r.height) <= 2, t.staged, !held(t)
        else {
            // you drag it by its browser's header: it goes back when you let go. Until then the tile shows it whole, not
            // the bare hidden display beside it
            if let f, !near(f, r), t.staged, !held(t), NSEvent.pressedMouseButtons & 1 == 1 {
                t.lookAway()
                pulled = t.id
            } else if pulled == t.id, f.map({ near($0, r) }) == true {
                t.lookBack()
                pulled = 0
            }
            if o != r, f.map({ near($0, r) }) ?? true {
                t.region = r
                streamsCheckDue = true
                wake()
            }  // back at its place
            return
        }
        let g = CGRect(origin: f.origin, size: r.size)
        if g != o {
            log(
                "stage: window \(t.id) is \(Int(f.minX - r.minX)),\(Int(f.minY - r.minY)) off its place, its stage picture follows it"
            )
            t.region = g
            streamsCheckDue = true
            wake()
        }
        guard !menus, NSEvent.pressedMouseButtons == 0, let ax = t.ax, CACurrentMediaTime() > homeAt else { return }
        homeAt = CACurrentMediaTime() + 2
        move(ax, to: r) {}
    }
    /// Your press in the page took the window along to f. One that moved by itself (the address list, 12 points at the
    /// press) counts from its new place: a selection there that drifts down was taken for a drag.
    func handTakes(_ f: CGRect, hand p: CGPoint) -> Bool {
        guard let d = pageDown else { return false }
        if goesWithHand(f, from: d.frame, press: d.at, hand: p) { return true }
        if hypot(f.minX - d.frame.minX, f.minY - d.frame.minY) >= 4 { pageDown?.frame = f }
        return false
    }
    /// You drag the browser's window by its own header: from here on you drag the tile. The window's own move says so,
    /// not what lies under the press: the browser knows best which parts of its header are for dragging, and a tab among
    /// others or a selection never moves the window. The browser gets a mouse-up, so its drag ends some points from the window's
    /// place; pointer() sees that mouse-up, brings the window home and calls carry. If it never comes, the window goes
    /// home at your own mouse-up. Following the browser's drag to its end does not work: 42 points above the window the
    /// hidden display ends, and with it the way up.
    func grabHeader(_ t: Tile, _ r: CGRect, pressed: CGPoint, hand p: CGPoint) {
        t.lookAway()  // no gap beside the window meanwhile
        pulled = t.id
        guard grab == nil else { return }
        grab = (t.id, pressed)
        if lock.contains(.positions) { return lockedTry(.positions) }
        guard !fills(t), splitPair == nil else { return }  // it fills your screen: there is nowhere to drag it
        log("header: window \(t.id) goes with your hand, the drag goes on as the canvas's")
        pageDown = nil
        if t.region != nil, t.region != r {
            t.region = r
            streamsCheckDue = true
        }
        // the session's own source: handHolds() must go on to say what your finger does
        let up = CGEvent(
            mouseEventSource: CGEventSource(stateID: .combinedSessionState), mouseType: .leftMouseUp,
            mouseCursorPosition: p, mouseButton: .left)
        if let hand { hand.put(p) { up?.post(tap: .cghidEventTap) } } else { up?.post(tap: .cghidEventTap) }
    }
    /// The canvas takes over a drag that began in the browser's header, as if you had pressed the name strip. from:
    /// where you saw the pointer at the press, so the tile hangs at the point you took it by.
    func carry(_ t: Tile, from: CGPoint) {
        fly = nil
        hover(nil)
        showPlate(nil, nil)
        pressMode = .tile(t, header: true)
        dragged = true
        downAt = convert(from, to: nil)
        lastDrag = downAt
        lastPull = downAt
        dragBegin(t, tear: fanned(t.id) || (NSEvent.modifierFlags.contains(.option) && pile(t) != nil))
        drag?.carried = true
        wake()
    }
    /// Your finger is on the button, whatever mouse-up this app sent.
    func handHolds() -> Bool { CGEventSource.buttonState(.hidSystemState, button: .left) }
    /// The button that drags is down.
    var dragHeld: Bool { NSEvent.pressedMouseButtons & 1 == 1 || drag?.carried == true && handHolds() }
    /// Chrome's menus reach past any edge of the window: the view you work in moves aside as far as it
    /// must to keep them on screen (tileView), and back when they close.
    func setAside(_ t: Tile, _ overflow: MenuOverflow) {
        let changed =
            abs(overflow.left - menuOverflow.left) > 1
            || abs(overflow.right - menuOverflow.right) > 1
            || abs(overflow.top - menuOverflow.top) > 1
            || abs(overflow.bottom - menuOverflow.bottom) > 1
        guard changed else { return }
        let there = (fly?.to ?? cam).near(tileView(t))
        // When looking at the canvas instead of this window, leave its menu where it is.
        menuOverflow = there ? overflow : .zero
        let to = tileView(t)
        aside = menuOverflow.isNonZero ? to : nil
        asideTileID = menuOverflow.isNonZero ? t.id : nil
        if there, !(fly?.to ?? cam).near(to) { glide(to: to) }
    }
    /// Shared visibility predicate between stray-panel rescue (`movingHomeIDs` / `bringHome`) and in-tile stage
    /// capture (`over`): excludes compact pills, high layers, and wide/thin global launcher or clipboard overlays
    /// so they are rescued home to the real display instead of captured inside a tile.
    static func canCaptureThirdPartyInTile(frame: CGRect, layer: Int, tileMap: HandMap) -> Bool {
        guard layer <= 101, frame.width > 60, frame.height > 60 else { return false }
        if frame.width >= 440 || (layer >= 8 && frame.height <= 80) { return false }
        return tileMap.shows(frame)
    }
    /// Chrome's full-screen top toolbar (layer 0, <= 120 pt) and Esc toast (layer 999) belong inside the video's
    /// full-screen Space and should not flip `t.wide` mid-playback.
    static func isPageFullHelperOverlay(sameOwner: Bool, layer: Int, height: CGFloat) -> Bool {
        sameOwner && (layer == 999 || (layer == 0 && height <= 120))
    }

    /// Pure screenshot-trigger rule using per-window-ID baselines so capture windows that already existed before
    /// entering a tile never cause a `why=screenshot` kick-out loop while genuinely new capture overlays or new
    /// `Cmd+Shift+3/4/5` chords still trigger immediately.
    static func evaluateCaptureStart(
        keys: Bool, keysWas: Bool, capIDs: Set<CGWindowID>,
        seenIDs: inout Set<CGWindowID>, baselinePending: inout Bool, capWas: Bool
    ) -> Bool {
        if baselinePending {
            baselinePending = false
            seenIDs = capIDs
            return keys && !keysWas
        }
        let hasNewCap = !capIDs.subtracting(seenIDs).isEmpty
        seenIDs = capIDs
        return shotStarts(keys, keysWas, hasNewCap, capWas && !hasNewCap)
    }

    /// True for standalone macOS desktop shell overlays (Siri, Spotlight, Control Center, Notification Center,
    /// Dock, SystemUIServer) that are never child menus/sheets of a browser tile and must never expand stage capture
    /// or trigger `setAside` camera shifts.
    static func isSystemDesktopShellOverlay(owner: String, bundleID: String?) -> Bool {
        let lowOwner = owner.lowercased()
        if [
            "siri", "spotlight", "control center", "control centre", "notification center", "notification centre",
            "dock", "systemuiserver",
        ].contains(lowOwner) {
            return true
        }
        guard let bid = bundleID?.lowercased() else { return false }
        return bid == "com.apple.siri" || bid == "com.apple.siri.launcher" || bid == "com.apple.spotlight"
            || bid == "com.apple.controlcenter" || bid == "com.apple.notificationcenterui"
            || bid == "com.apple.dock" || bid == "com.apple.systemuiserver"
    }

    /// True for macOS Input Method / Emoji & Symbols overlays (`CharacterPalette`, `EmojiFunctionRowIM`,
    /// `CursorUIViewService`, `TextInputUIMacHelper`, or any bundle under `/Input Methods/`).
    static func isSystemInputMethodOverlay(owner: String, path: String, bundleID: String?) -> Bool {
        if path.contains("/Input Methods/") { return true }
        if let bid = bundleID?.lowercased() {
            if bid == "com.apple.characterpaletteim" || bid == "com.apple.emojifunctionrowim"
                || bid == "com.apple.textinputuimachelper" || bid == "com.apple.cursoruiviewservice"
                || bid.hasPrefix("com.apple.inputmethod.")
            {
                return true
            }
        }
        let lowOwner = owner.lowercased()
        return lowOwner == "emoji & symbols" || lowOwner == "characterpalette"
            || lowOwner == "emojifunctionrowim" || lowOwner == "cursoruiviewservice"
    }

    /// Resolves the target tile for `lookMenus()`: prefers `inside`, falling back to keyboard-focused `keysTile`
    /// so Emoji Picker / IMK overlays are captured even when the pointer is parked outside the focused tile.
    static func menuLookTargetTile(inside: Tile?, keysTile: Tile?) -> Tile? {
        inside ?? keysTile
    }

    /// One look at a time, off the main thread.
    func lookMenus() {
        if looking {
            lookAgain = true
            return
        }  // an AX menu notice during a look is not dropped: one more look when this one ends
        guard let t = Self.menuLookTargetTile(inside: inside, keysTile: keysTile), let r = place(t) else { return }
        looking = true
        let pid = t.pid
        let isPageFull = page?.id == t.id
        let pids = Set(tiles.values.compactMap(\.pid))
        let ids = Set(tiles.keys)
        let hidden = stageBounds
        // all of it, not its own part: a menu at the line to the next part opens over that one
        let stage = hidden.at(CGPoint(x: r.midX, y: r.midY)) ?? r
        let tid = t.id
        let tileMap = handMap(t, r)
        let ignoredOverlaps = Self.ignoredOverlapIDs
        let draggingLeft = (NSEvent.pressedMouseButtons & 1) != 0
        // the menus of the tile's own process: Chrome's, or X's
        let here = window?.screen.map { flipY($0.frame) } ?? .zero
        let realFrames = cachedRealScreenRects()
        let screenAreas = realScreenAreas()
        let probeAt = seenAt
        let canvasWinNum = (window?.isVisible == true && pageExiting == nil) ? (window?.windowNumber ?? 0) : 0
        let screenTop = mainTop()
        DispatchQueue.global(qos: .userInteractive).async {
            let topAtSeen =
                (canvasWinNum > 0 && probeAt != .zero)
                ? NSWindow.windowNumber(
                    at: NSPoint(x: probeAt.x, y: screenTop - probeAt.y), belowWindowWithWindowNumber: 0)
                : 0
            // Only inspect the tile's window and windows above it; anything below cannot occlude it.
            let list =
                (CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .optionIncludingWindow], tid)
                    as? [[String: Any]]) ?? []
            let shotKind = shotKeyKind()
            let keys = shotKind != .none
            let capIDs = Set(
                list.compactMap { w -> CGWindowID? in
                    guard isInteractiveScreenCaptureWindow(w, screenAreas: screenAreas) else { return nil }
                    return (w[kCGWindowNumber as String] as? CGWindowID) ?? 0
                })
            let cap = !capIDs.isEmpty
            // menuReach drops what is no menu (full screen's strips across the whole stage).
            let browserPopups = popupsOf(pid, not: ids, in: list)
            // Chrome's full-screen notice ("Press Esc to exit full screen", 449x50 pt) would grow the
            // picture, and the hold that full screen sets came after the grow. So the picture grows
            // only while the tile's own window is at its place, judged from this same list.
            let own = list.first { ($0[kCGWindowNumber as String] as? CGWindowID) == t.id }
            let real = own.flatMap(wsFrame)
            let home = real.map { near($0, r) } ?? false
            let gone = own == nil
            // Identify stray panels before scanning `over` so third-party launchers/clipboard shelves being moved
            // off the hidden display never flip the tile into stage-capture mode.
            let strays = strayPanels(list, on: hidden, not: pids)
            let movingHomeIDs = Set(
                strays.filter {
                    $0.auth || !Self.canCaptureThirdPartyInTile(frame: $0.frame, layer: $0.layer, tileMap: tileMap)
                }.map(\.id))
            var appCache: [pid_t: (path: String, bundleID: String?)] = [:]
            // What lies over the window and is not in its own surface: Chrome's menus and lists,
            // system XPC sheets (Open/Save file picker, AutoFill, Passkey, Input Methods, Dictation),
            // and compact third-party popovers that stay inside the tile.
            var alien = false
            var systemOverlayPopups: [(frame: CGRect, layer: Int)] = []
            var imkOverlayFrames: [CGRect] = []
            var hasSystemSheet = false
            let me = getpid()
            let searchAreaForIM = r.insetBy(dx: -300, dy: -300)
            let over = list.compactMap { w -> String? in
                guard let n = w[kCGWindowNumber as String] as? CGWindowID, !ids.contains(n),
                    !ignoredOverlaps.contains(n), !movingHomeIDs.contains(n),
                    let o = w[kCGWindowOwnerPID as String] as? pid_t, o != me,
                    ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0, let b = wsFrame(w),
                    // under 0: the desktop and wallpaper of every display
                    b.intersects(r.insetBy(dx: 1, dy: 1))
                        || (o != pid && stage.contains(CGPoint(x: b.midX, y: b.midY))
                            && b.intersects(searchAreaForIM)),
                    ((w[kCGWindowLayer as String] as? Int) ?? 0) >= 0,
                    let ownerName = w[kCGWindowOwnerName as String] as? String,
                    ownerName != "Window Server", ownerName != "WindowManager"
                else { return nil }  // the menu bar, the recording dot
                let intersectsTile = b.intersects(r.insetBy(dx: 1, dy: 1))
                let layer = (w[kCGWindowLayer as String] as? Int) ?? 0
                // Exclude macOS interactive screenshot overlays and empty system backdrops from tile stage-capture.
                if isInteractiveScreenCaptureWindow(w, screenAreas: screenAreas)
                    || isEmptySystemBackdrop(w, screenAreas: screenAreas)
                {
                    return nil
                }
                // Skips link bubbles, window buttons, small hover tooltips (layer != 101, <= 40 pt tall), and
                // Chrome tab hover preview cards (<= 300x160 near the top edge, already inside stage capture) so
                // hovering tabs/links never flips wideTill or forces 5 Hz lookTimer polling.
                if o == pid, layer != 101, b.height <= 40 { return nil }
                if o == pid, layer == 0, b.width <= 300, b.height <= 160, b.minY <= r.minY + 60 { return nil }
                // Ignore huge browser-owned fullscreen/backdrop helper surfaces (e.g. layer 500 across the whole stage).
                if o == pid, layer >= 500, b.width > r.width * 1.5 || b.height > r.height * 1.5 { return nil }
                if isPageFull, Self.isPageFullHelperOverlay(sameOwner: o == pid, layer: layer, height: b.height) {
                    return nil
                }
                // Ignore a detached browser tab window during left-button tab tear-off drag so setWide never churns mid-drag,
                // without ignoring anchored extension/profile popups when dragging scrollbars or selecting text inside them.
                // Pending tear-off IDs are already excluded above via `ignoredOverlaps`.
                if draggingLeft, o == pid, layer == 0, b.width >= 800 && b.height >= 500 {
                    return nil
                }
                if o != pid {
                    let info =
                        appCache[o]
                        ?? {
                            let app = NSRunningApplication(processIdentifier: o)
                            let path = processExecutablePath(o, runningAppPath: { _ in app?.bundleURL?.path }) ?? ""
                            let v = (path, app?.bundleIdentifier)
                            appCache[o] = v
                            return v
                        }()
                    let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
                    if Self.isSystemDesktopShellOverlay(owner: owner, bundleID: info.bundleID) { return nil }
                    let isInputMethod = Self.isSystemInputMethodOverlay(
                        owner: owner, path: info.path, bundleID: info.bundleID)
                    if !intersectsTile && !isInputMethod { return nil }
                    let isAuth = isSystemAuthOwner(name: owner, bundleID: info.bundleID)
                    // Exclude non-auth, non-IME system status-bar overlays at layer > 1000 (e.g. MenuBarAgent).
                    if layer > 1000, !isAuth, !isInputMethod { return nil }
                    // Always preserve system XPC services (Open/Save panel, AutoFill, Passkey, Dictation, Emoji,
                    // Input Methods) and system auth prompts over the tile.
                    let isSystemOverlay =
                        info.path.hasPrefix("/System/") || isInputMethod || isAuth
                    if isSystemOverlay {
                        systemOverlayPopups.append((b, layer))
                        if isInputMethod { imkOverlayFrames.append(b) }
                        if isOpenSavePanelOwner(name: owner, path: info.path, bundleID: info.bundleID) {
                            hasSystemSheet = true
                        }
                    } else {
                        // Ignore tiny third-party HUDs/tooltips, high-layer overlays, and panels extending beyond
                        // the tile view so unrelated utility overlays never thrash stage capture.
                        guard Self.canCaptureThirdPartyInTile(frame: b, layer: layer, tileMap: tileMap) else {
                            return nil
                        }
                    }
                    alien = true
                }
                return
                    "\(w[kCGWindowOwnerName as String] as? String ?? "?") layer \(layer) \(Int(b.width))x\(Int(b.height)) at \(Int(b.minX - r.minX)),\(Int(b.minY - r.minY))"
            }
            let mine = browserPopups + systemOverlayPopups
            let shapedMine = effectivePopups(mine)
            let searchArea = r.insetBy(dx: -300, dy: -300)
            let quickLookCandidates: [(id: CGWindowID, pid: pid_t, frame: CGRect)] = list.compactMap { w in
                guard ((w[kCGWindowLayer as String] as? Int) ?? 0) == 9,
                    let wid = w[kCGWindowNumber as String] as? CGWindowID, !ids.contains(wid),
                    let ownerPID = w[kCGWindowOwnerPID as String] as? pid_t, ownerPID != me,
                    ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0,
                    let f = wsFrame(w), f.width >= 250, f.height >= 250, f.intersects(searchArea)
                else { return nil }
                // Skip Quick Look's transparent surrounding or decoupled square shadow wrapper.
                let isShadowWrapper =
                    shapedMine.contains {
                        $0.layer == 9 && f.contains($0.frame) && f.width > $0.frame.width + 40
                            && f.height > $0.frame.height + 40
                    }
                    || (abs(f.width - f.height) <= 4 && f.width >= 900
                        && mine.contains { $0.layer == 9 && $0.frame != f })
                guard !isShadowWrapper else { return nil }
                if ownerPID == pid { return (wid, ownerPID, f) }
                let info =
                    appCache[ownerPID]
                    ?? {
                        let app = NSRunningApplication(processIdentifier: ownerPID)
                        let path = processExecutablePath(ownerPID, runningAppPath: { _ in app?.bundleURL?.path }) ?? ""
                        let v = (path, app?.bundleIdentifier)
                        appCache[ownerPID] = v
                        return v
                    }()
                return info.path.hasPrefix("/System/") ? (wid, ownerPID, f) : nil
            }
            if !quickLookCandidates.isEmpty { hasSystemSheet = true }
            let reachMine = shapedMine.filter { !isClampableQuickLook($0, inside: r) }
            let g =
                home
                ? menuReach(
                    place: r, popups: reachMine.map(\.frame), stage: stage,
                    ahead: browserPopups.filter { $0.layer == 101 && $0.frame.intersects(r) }.map(\.frame)) : nil
            let overflow: MenuOverflow =
                g.map { g in
                    let visible = reachMine.compactMap { $0.frame.intersects(g) ? $0.frame.intersection(g) : nil }
                    return MenuOverflow(
                        left: max(0, r.minX - (visible.map(\.minX).min() ?? r.minX)),
                        right: max(0, (visible.map(\.maxX).max() ?? r.maxX) - r.maxX),
                        top: max(0, r.minY - (visible.map(\.minY).min() ?? r.minY)),
                        bottom: max(0, (visible.map(\.maxY).max() ?? r.maxY) - r.maxY))
                } ?? .zero
            let foreign = alien
            let ncOnStage = Set(
                list.compactMap { w -> CGWindowID? in
                    guard let id = w[kCGWindowNumber as String] as? CGWindowID,
                        let owner = (w[kCGWindowOwnerName as String] as? String)?.lowercased(),
                        owner == "notification center" || owner == "notification centre"
                            || owner == "notificationcenter" || owner == "notificationcentre",
                        (w[kCGWindowLayer as String] as? Int ?? 0) > 0,
                        (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                        !isEmptySystemBackdrop(w, screenAreas: screenAreas),
                        let b = wsFrame(w), hidden.contains(CGPoint(x: b.midX, y: b.midY))
                    else { return nil }
                    return id
                })
            let liveThumbs = list.compactMap { screenCaptureThumbnailFrame($0, screenFrames: realFrames) }
            let panels = list.compactMap { w -> CGRect? in
                if let thumb = screenCaptureThumbnailFrame(w, screenFrames: realFrames) {
                    return thumb
                }
                guard let o = w[kCGWindowOwnerPID as String] as? pid_t, o != me,
                    let owner = w[kCGWindowOwnerName as String] as? String,
                    owner != "Window Server", owner != "WindowManager", owner != "Dock",
                    (w[kCGWindowLayer as String] as? Int ?? 0) > 0,
                    (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                    !isEmptySystemBackdrop(w, screenAreas: screenAreas),
                    let b = wsFrame(w), b.intersects(here)
                else { return nil }
                return b
            }
            DispatchQueue.main.async {
                self.looking = false
                if self.inside === t {
                    self.setOverlayPopupFrames(imkOverlayFrames, for: t.id)
                    if self.panels != panels {
                        self.panels = panels
                        self.topWindowCache = (0, .zero, -99)
                    }
                } else if self.inside == nil, self.keysTile === t {
                    self.setOverlayPopupFrames(imkOverlayFrames, for: t.id)
                    if !imkOverlayFrames.isEmpty {
                        self.wideTill = max(self.wideTill, CACurrentMediaTime() + 0.6)
                        self.setWide(t, true, ["emoji"], foreign: true)
                    }
                    self.panels = []
                } else {
                    self.clearOverlayPopupFrames(for: t.id)
                    self.panels = []
                }
                self.straysSeen = Set(strays.map(\.id))
                let liveStageKeys = Set(strays.map { StrayWindowKey(pid: $0.pid, id: $0.id) })
                let strayNow = CACurrentMediaTime()
                self.pruneUnreachableStrays(liveKeys: liveStageKeys, now: strayNow)
                let newNCBanner = !ncOnStage.subtracting(self.ncBannersSeen).isEmpty
                self.ncBannersSeen = ncOnStage
                if hasSystemSheet {
                    self.systemSheetOver.insert(t.id)
                } else {
                    self.systemSheetOver.remove(t.id)
                }
                let liveQLIDs = Set(quickLookCandidates.map(\.id))
                self.clampedQuickLookAt = self.clampedQuickLookAt.filter { liveQLIDs.contains($0.key) }
                let qlNow = CACurrentMediaTime()
                for q in quickLookCandidates {
                    let prev = self.clampedQuickLookAt[q.id]
                    let firstSeen = prev?.firstSeen ?? qlNow
                    let lastClamped = prev?.lastClamped ?? 0
                    guard qlNow - firstSeen < 0.6, qlNow - lastClamped >= 0.06 else { continue }
                    guard let to = clampOverlayIntoTile(q.frame, inside: r) else {
                        if prev == nil { self.clampedQuickLookAt[q.id] = (firstSeen, 0) }
                        continue
                    }
                    self.clampedQuickLookAt[q.id] = (firstSeen, qlNow)
                    strayAXQueue.async {
                        guard let ax = axWindowWithTimeout(q.id, pid: q.pid, timeout: strayAXTimeout) else { return }
                        self.move(ax, to: to) {
                            log(
                                "menu: clamped Quick Look \(q.id) inside window \(t.id) to \(Int(to.minX)),\(Int(to.minY))"
                            )
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                self.lookMenus()
                            }
                        }
                    }
                }
                // A screen recording pushed the pointer out about 20 times in 8 s (why=screenshot),
                // because the recording keeps the tool's window up. So only a window that is new
                // since the last look starts a screenshot, and only a new press of the keys: held,
                // Command-Shift-4 pushed the pointer out 4 times in 1 s, each look after the way
                // back in seeing the keys still down.
                let shot = Self.evaluateCaptureStart(
                    keys: keys, keysWas: self.keysWas, capIDs: capIDs,
                    seenIDs: &self.capSeenIDs, baselinePending: &self.capBaselinePending, capWas: self.capWas)
                self.capWas = cap
                self.keysWas = keys
                let checkNow = CACurrentMediaTime()
                self.strayAt = self.strayAt.filter { $0.value > checkNow }
                for s in strays
                where !self.isStraySuppressed(StrayWindowKey(pid: s.pid, id: s.id), now: checkNow)
                    && checkNow > self.strayAt[s.id] ?? 0
                    && (s.auth || self.inside !== t
                        || !Self.canCaptureThirdPartyInTile(
                            frame: s.frame, layer: s.layer, tileMap: self.handMap(t, r)))
                {
                    self.strayAt[s.id] = CACurrentMediaTime() + 0.5
                    self.bringHome(s.id, s.pid, s.frame, s.name, auth: s.auth)
                }
                defer {
                    if self.lookAgain {
                        self.lookAgain = false
                        self.lookMenus()
                    }
                }
                guard self.inside === t else { return }
                if topAtSeen > 0 {
                    self.topWindowCache = (
                        number: topAtSeen, point: CGPoint(x: probeAt.x, y: screenTop - probeAt.y),
                        at: CACurrentMediaTime()
                    )
                }
                if canvasWinNum > 0, self.pageExiting == nil,
                    Self.shouldExitForTopWindow(
                        topWindow: topAtSeen, canvasWindow: canvasWinNum,
                        pressedButtons: NSEvent.pressedMouseButtons, askedAt: probeAt, currentSeenAt: seenAt),
                    let curP = CGEvent(source: nil)?.location
                {
                    let isOwn = self.handleForeignTopWindow(topAtSeen, now: CACurrentMediaTime())
                    return self.goOut(t, curP, why: isOwn ? "own window" : "other window")
                }
                self.popups = mine  // pointer() reads this, not a window list of its own on every move
                self.followFrame(t, real, r, menus: !mine.isEmpty)
                self.setAside(t, overflow)
                // Command-W in a tile; the tile goes within 0.3 s, not at the next 2 s
                // look
                if gone { self.pollFast = max(self.pollFast, CACurrentMediaTime() + 1) }

                if shot, let p = CGEvent(source: nil)?.location {
                    log("screenshot: the system's screenshot started, pointer back on the canvas")
                    self.exitTileForScreenshot(at: p, kind: shotKind)
                    return
                }
                if !liveThumbs.isEmpty, self.shotThumbnailRects.isEmpty {
                    // Only track the thumbnail rect so moving onto it releases cleanly without interrupting clicks or typing.
                    self.shotThumbnailRects = liveThumbs
                    self.armShotThumbnailWatch(grace: 0, watch: 8.0)
                    log("shot: thumbnail detected while in tile \(t.id) (\(liveThumbs.count))")
                }
                if newNCBanner {
                    log("panel: Notification Center appeared on the hidden display, pointer back on the canvas")
                    return self.leaveTile(why: "other window", yours: true)
                }
                // The pointer past the window's edge with no menu there (pointer() asked this
                // look), or a menu that held it has closed: out. There is no hold at the edge,
                // since a hold made the pointer stick around the border.
                if let q = CGEvent(source: nil)?.location, stage.contains(q) {
                    let pq = hand?.paced(q) ?? q
                    let at = self.drawn(pq, t, r)
                    if self.pastEdge(t, pq, r, at), self.onView(at),
                        NSEvent.pressedMouseButtons == 0, !self.held(t),
                        !holdsPointer(mine, q, place: r, overlayFrames: imkOverlayFrames)
                    {
                        return self.goOut(t, q, why: "edge")
                    }
                }
                let lookNow = CACurrentMediaTime()
                let activeDrop = self.dropping && NSEvent.pressedMouseButtons != 0
                if activeDrop {
                    self.wideTill = max(self.wideTill, lookNow + 0.6)
                }
                if !over.isEmpty {
                    self.wideTill = max(self.wideTill, lookNow + 0.5)
                }  // half a second of give: a submenu closes and the next one opens
                else if !activeDrop, g == nil, t.reach != nil {
                    self.wideTill = min(self.wideTill, lookNow + 0.15)
                    // When the grown menus have all closed and nothing is over the page, one
                    // stream change goes back to the window alone 150 ms later (a bubble the
                    // pick opens still comes in that time). No shrink now and swap 0.5 s later.
                }
                let wantWide = activeDrop || lookNow < self.wideTill
                let wantForeign = activeDrop || foreign || (wantWide && t.foreign && over.isEmpty)
                let wideWhy = activeDrop && over.isEmpty ? ["drag"] : over
                self.setWide(t, wantWide, wideWhy, foreign: wantForeign)
                // A submenu 18 pt over the window got its own ahead box and grew the grown picture
                // again (a stream change). A grown picture that holds every menu stays.
                let k = g.flatMap { n in
                    t.reach.flatMap { c in mine.allSatisfy { !$0.frame.intersects(n) || c.contains($0.frame) } ? c : nil
                    } ?? n
                }
                if k != t.reach, k != nil || !t.wide || !over.isEmpty {
                    if k != nil {
                        log(
                            "menu: Chrome's small windows at window \(t.id), place \(r): \(mine.filter { $0.frame.intersects(r.insetBy(dx: -300, dy: -300)) }.map { "\($0.frame) layer \($0.layer)" })"
                        )
                    }
                    self.setReach(t, k)
                }  // Reach goes with wide: one new stream, no shrink first.
            }
        }
    }

}

/// Resolves a process executable path via `NSRunningApplication`, falling back to `proc_pidpath` so headless
/// system XPC services (Open/Save panels, AutoFill/Passkey, Input Methods) are reliably recognized.
func processExecutablePath(
    _ pid: pid_t,
    runningAppPath: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleURL?.path },
    pidPath: (pid_t) -> String? = { p in
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(p, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
    }
) -> String? {
    if let path = runningAppPath(pid), !path.isEmpty { return path }
    if let path = pidPath(pid), !path.isEmpty { return path }
    return nil
}

/// Stable key for caching unreachable third-party stray windows `(pid, windowID)` until they disappear.
struct StrayWindowKey: Hashable {
    let pid: pid_t
    let id: CGWindowID
}

/// True when `frame` is a per-display auxiliary menu-bar host strip anchored at the top edge of `stage`
/// (e.g. third-party menu-bar utilities that spawn a full-width strip on every display with no AX window element).
func isMenuBarHostStrip(_ frame: CGRect, on stage: CGRect) -> Bool {
    stage.width > 0 && frame.height <= 48 && frame.width >= stage.width * 0.8 && frame.minY <= stage.minY + 4
}

/// Other apps' panels on the hidden display, where nobody sees them. Not macOS's own, but its password and Touch ID sheets.
func strayPanels(
    _ list: [[String: Any]], on hidden: Area, not pids: Set<pid_t>,
    app: (pid_t) -> (path: String?, bundleID: String?)? = { p in
        let running = NSRunningApplication(processIdentifier: p)
        let path = processExecutablePath(p, runningAppPath: { _ in running?.bundleURL?.path })
        let bid = running?.bundleIdentifier
        return path != nil || bid != nil ? (path, bid) : nil
    }
) -> [(id: CGWindowID, pid: pid_t, frame: CGRect, layer: Int, name: String, auth: Bool)] {
    let me = getpid()
    return list.compactMap { w in
        guard let n = w[kCGWindowNumber as String] as? CGWindowID,
            let o = w[kCGWindowOwnerPID as String] as? pid_t, o != me, !pids.contains(o),
            let l = w[kCGWindowLayer as String] as? Int,
            (w[kCGWindowAlpha as String] as? Double ?? 1) > 0, let b = wsFrame(w), b.width > 80, b.height > 28,
            // System authentication prompts (Touch ID / password unlock) belong on the visible screen
            // even though they live under /System/ and can appear at high security window layers.
            let stage = hidden.at(CGPoint(x: b.midX, y: b.midY)),
            let a = app(o),
            let name = w[kCGWindowOwnerName as String] as? String
        else { return nil }
        let auth = isSystemAuthOwner(name: name, bundleID: a.bundleID)
        if isOffscreenTestBundle(a.bundleID) { return nil }
        if !auth, isMenuBarHostStrip(b, on: stage) { return nil }
        if auth {
            guard (0...2000).contains(l) else { return nil }
        } else {
            guard (1...1000).contains(l), let path = a.path, !path.hasPrefix("/System/"),
                !path.contains("/Input Methods/")
            else { return nil }
        }
        return (n, o, b, l, name, auth)
    }
}
