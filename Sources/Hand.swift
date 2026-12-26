// The pointer you see in a window, drawn by a thread of its own, at the speed of your hand.
import AppKit
import IOKit.hidsystem

/// From a point of the hidden display to the point of the canvas where you see it: the window's place r there, its
/// frame v on the canvas, the zoom k.
struct HandMap: Equatable {
    // stage: the hidden display, for Pace
    var r: CGRect, v: CGRect, b: CGRect, k: CGFloat, whole: Bool, stage = CGRect.zero
    func drawn(_ p: CGPoint) -> CGPoint {
        let x = p.x - r.minX
        let y = p.y - r.minY
        return CGPoint(
            x: v.minX + (whole ? edgeOut(x, r.width) : x) * k, y: v.maxY - (whole ? edgeOut(y, r.height) : y) * k)
    }
    /// Another app's panel at f on the hidden display lies in the window, and you see all of it there. Zoomed in you
    /// see a part of the window, and a popover at its bottom is in the part you do not see.
    func shows(_ f: CGRect) -> Bool {
        r.insetBy(dx: -2, dy: -2).contains(f)
            && [f.origin, CGPoint(x: f.maxX, y: f.maxY)].allSatisfy { b.insetBy(dx: -2, dy: -2).contains(drawn($0)) }
    }
    /// A push at the screen's edge runs the real one past it until warp() has it back: you see it stay at the edge.
    // on the hidden display, past your screen's bottom right corner
    func holds(_ p: CGPoint) -> Bool { p.x >= stage.minX && p.y >= stage.minY }
    func onGlass(_ at: CGPoint) -> CGPoint {
        CGPoint(x: min(max(at.x, b.minX + 1), b.maxX - 1), y: min(max(at.y, b.minY + 1), b.maxY - 1))
    }
}

/// Relative moves through the HID system, as a mouse makes them: macOS adds them to your hand's, so none of those
/// is lost (a jump drops what the hand does for 11 ms). By name: deprecated, not gone. nil: no such call.
final class HIDMoves {
    private typealias Post =
        @convention(c) (io_connect_t, UInt32, IOGPoint, UnsafeRawPointer, UInt32, UInt32, UInt32) -> kern_return_t
    private var conn: io_connect_t = 0
    private let post: Post
    init?() {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOHIDPostEvent") else { return nil }
        post = unsafeBitCast(sym, to: Post.self)
        guard
            IOServiceOpen(
                IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass)), mach_task_self_,
                UInt32(kIOHIDParamConnectType), &conn) == KERN_SUCCESS
        else { return nil }
    }
    deinit { IOServiceClose(conn) }
    /// With a button down it is a drag's move: a selection in the page goes on.
    @discardableResult func move(_ dx: Int32, _ dy: Int32) -> Bool {
        let down = { (b: CGMouseButton) in CGEventSource.buttonState(.combinedSessionState, button: b) }
        var d = NXEventData()
        d.mouseMove.dx = dx
        d.mouseMove.dy = dy
        return post(
            conn, UInt32(down(.left) ? NX_LMOUSEDRAGGED : down(.right) ? NX_RMOUSEDRAGGED : NX_MOUSEMOVED),
            IOGPoint(x: 0, y: 0), &d, UInt32(kNXEventDataVersion), 0, UInt32(kIOHIDSetRelativeCursorPosition))
            == KERN_SUCCESS
    }
}
/// The hand's pace in a window that is drawn smaller or larger than it is. The real pointer is on the real window,
/// full size on the hidden display, so in a window drawn at 46% the pointer you see went 46 points for 100 of your
/// hand. The rest of each move is added to it, 117 points here, so you see 100.
struct Pace {
    // the point of the page under the pointer you see; where the real pointer is once the last addition is in
    var at: CGPoint, due: CGPoint
    init(_ p: CGPoint) {
        at = p
        due = p
    }
    /// The real pointer is at p: what your hand did since, at its own speed on the glass.
    mutating func take(_ p: CGPoint, _ k: CGFloat) {
        let h = CGPoint(x: p.x - due.x, y: p.y - due.y)
        if hypot(h.x, h.y) > 200 {
            at = p
        } else {
            at.x += h.x / k
            at.y += h.y / k
        }  // over 200 points in a frame: a jump, not a hand (handStep)
        due = p
    }
    /// What to add, whole points; the rest waits for the next move. At the hidden display's edge the real
    /// pointer stops short: the one you see stops there too.
    mutating func owed(_ stage: CGRect) -> (dx: Int32, dy: Int32) {
        func axis(_ at: inout CGFloat, _ due: inout CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> Int32 {
            at = due <= lo || due >= hi ? due : min(max(at, lo), hi)
            let d = (at - due).rounded()
            due += d
            return Int32(d)
        }
        return (
            axis(&at.x, &due.x, stage.minX + 1, stage.maxX - 2), axis(&at.y, &due.y, stage.minY + 1, stage.maxY - 2)
        )
    }
}

/// The main thread drew the pointer and waits for macOS: 10 to 60 ms each time Chrome comes to the front (the
/// activation, AppKit's own answer to it), and the pointer stood still as long. This thread reads where your hand
/// is and moves the picture, whatever the main thread does. The picture lives in a layer context of its own: a
/// commit from here of the window's own layers could run a view's drawing off the main thread. Asleep when no
/// window has the pointer; with the hand at rest the display link stops too.
final class Hand: NSObject {
    let layer = CALayer(), host = CALayerHost()
    private let context: CAContext, lock = NSLock(), moved: () -> Void
    // map, pace, quiet, moves: under lock; link, rest, restTap, was, still: this thread's
    private var map: HandMap?, loop: CFRunLoop?, link: CADisplayLink!, rest: Timer!
    private var restTap: CFMachPort?, restingNow = false
    // Dedicated serial queue for put() so usleep and CGEvent polling never block the main thread.
    private let putQueue = DispatchQueue(label: "chukki.hand.put", qos: .userInteractive)
    private var putGen: UInt64 = 0, activePutToken: UInt64 = 0
    // quiet: until then nothing is added (a click this app makes); sentAt: the last addition; taken: macOS was
    // seen to take one; misses: those it did not, before that; putting: true while put() sleeps outside lock
    private var pace: Pace?, quiet = 0.0, moves: HIDMoves?, sentAt = 0.0, taken = false, misses = 0, putting = false
    private var pendingCursor: (contents: Any?, size: CGSize, anchor: CGPoint, scale: CGFloat)?
    private var pendingScale: CGFloat?
    #if HOOKS
        var landed: [Double] = []  // ms, this thread's; the test reads it at rest
    #endif
    private var was = CGPoint.zero, lastStage = CGPoint.zero, still = 0, stillSince = 0.0, at: CGPoint?,
        scale: CGFloat = 2
    /// moved: your hand moves again after a rest, on the main thread.
    init?(_ view: NSView, moved: @escaping () -> Void) {
        guard NSClassFromString("CAContext") != nil, NSClassFromString("CALayerHost") != nil,
            let c = CAContext(cgsConnection: CGSMainConnectionID(), options: [:]), c.contextId != 0
        else { return nil }
        context = c
        self.moved = moved
        super.init()
        c.layer = layer
        host.contextId = c.contextId
        link = view.displayLink(target: self, selector: #selector(beat(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        link.isPaused = true
        rest = Timer(fire: .distantFuture, interval: 1.0 / 20, repeats: true) { [weak self] _ in self?.look() }
        rest.tolerance = 0.01
        let t = Thread { [self] in
            link.add(to: .current, forMode: .common)
            RunLoop.current.add(rest, forMode: .common)
            // Passive listen-only tap wakes Hand on pointer moves/drags with 0 idle wakeups/s, and on stationary
            // scrollWheel events stamps Tile's lock-free scroll timestamp + wakes CanvasView.link without waking
            // Hand's own cursor-drawing link.
            let mask: CGEventMask =
                (1 << CGEventType.mouseMoved.rawValue) | (1 << CGEventType.leftMouseDragged.rawValue)
                | (1 << CGEventType.rightMouseDragged.rawValue) | (1 << CGEventType.otherMouseDragged.rawValue)
                | (1 << CGEventType.scrollWheel.rawValue)
            let me = Unmanaged.passUnretained(self).toOpaque()
            if let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask,
                callback: { _, type, event, refcon in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let h = Unmanaged<Hand>.fromOpaque(refcon).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        if h.restingNow, let port = h.restTap { CGEvent.tapEnable(tap: port, enable: true) }
                    } else if type == .scrollWheel {
                        Tile.noteDirectInput(scroll: true)
                        h.wakeScrollFromTap()
                    } else {
                        Tile.noteDirectInput(scroll: false)
                        h.wakeFromTap()
                    }
                    return Unmanaged.passUnretained(event)
                }, userInfo: me)
            {
                restTap = tap
                let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
                CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: false)
            }
            lock.lock()
            loop = CFRunLoopGetCurrent()
            let due = map != nil
            let queuedCursor = pendingCursor
            pendingCursor = nil
            let queuedScale = pendingScale
            pendingScale = nil
            lock.unlock()
            if let sc = queuedScale {
                scale = sc
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.contentsScale = sc
                CATransaction.commit()
            }
            if let c = queuedCursor {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                scale = c.scale
                layer.contentsScale = c.scale
                layer.contents = c.contents
                layer.bounds.size = c.size
                layer.anchorPoint = c.anchor
                CATransaction.commit()
                CATransaction.flush()
            }
            if due { run(true) }
            CFRunLoopRun()
        }
        t.name = "chukki.hand"
        t.qualityOfService = .userInteractive
        t.start()
        // Open the IOHIDSystem service off the main thread so launch never blocks on synchronous IOServiceOpen IPC.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let hid = HIDMoves()
            self.lock.lock()
            self.moves = hid
            self.lock.unlock()
        }
    }
    /// Tears down the display link, idle timer, passive event tap, and dedicated run loop so multiple canvases never leak.
    func stop() {
        lock.lock()
        let l = loop
        loop = nil
        map = nil
        putGen &+= 1
        lock.unlock()
        guard let l else { return }
        CFRunLoopPerformBlock(l, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self else { return }
            self.link.invalidate()
            self.rest.invalidate()
            if let tap = self.restTap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
                self.restTap = nil
            }
            CFRunLoopStop(l)
        }
        CFRunLoopWakeUp(l)
    }
    /// Caps the hand display link to the current display's refresh rate (e.g. 60 Hz on a 60 Hz 4K monitor).
    func setPreferredRate(_ hz: Float) {
        let clamped = max(min(hz, 120), 60)
        lock.lock()
        let l = loop
        lock.unlock()
        guard let l else {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: clamped, maximum: clamped, preferred: clamped)
            return
        }
        CFRunLoopPerformBlock(l, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.link.preferredFrameRateRange = CAFrameRateRange(
                minimum: clamped, maximum: clamped, preferred: clamped)
        }
        CFRunLoopWakeUp(l)
    }
    /// Which window has the pointer, each frame and at each way in; nil: none, or the real pointer is about to
    /// jump (warp).
    func aim(_ m: HandMap?) {
        lock.lock()
        let wasMap = map
        let begins = m != nil && m != wasMap
        let ends = m == nil && wasMap != nil
        let l = loop  // a new map draws again, also with the hand at rest: the view moved under it
        map = m
        if m == nil {
            at = nil
            pace = nil
            putGen &+= 1
        }
        lock.unlock()
        if begins || ends, let l {
            CFRunLoopPerformBlock(l, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let active = self.map != nil
                self.lock.unlock()
                self.run(active)
            }
            CFRunLoopWakeUp(l)
        }
    }
    /// Where you see it; nil: not in a window. From where your hand is now (or pre-read stage point `stagePoint`),
    /// not from the last frame: up to 8 ms old, that one was still inside the window when a fast hand was past
    /// its edge, and the pointer went out and in again.
    var seen: CGPoint? { seen(at: nil) }
    /// The point of the hidden display under the pointer you see. In a window shown over 100% the real one runs ahead of
    /// it for a frame, and judged by that a fast hand was past an edge you had not seen it reach.
    func paced(_ p: CGPoint) -> CGPoint {
        lock.lock()
        defer { lock.unlock() }
        guard let m = map, m.k > 1, m.holds(p), moves != nil, var c = pace else { return p }
        if putting || CACurrentMediaTime() - sentAt < 0.0015 { return c.at }
        c.take(p, m.k)
        return c.at
    }
    func seen(at stagePoint: CGPoint?) -> CGPoint? {
        lock.lock()
        defer { lock.unlock() }
        guard let m = map else { return nil }
        // While put() warps/waits or an addition is on its way, return the last drawn position instead of
        // calling take() on the warped coordinates.
        if putting || CACurrentMediaTime() - sentAt < 0.0015, let at { return at }
        guard let p = stagePoint ?? CGEvent(source: nil)?.location, m.holds(p) else { return at }
        var c = pace ?? Pace(p)
        if moves == nil { c = Pace(p) } else { c.take(p, m.k) }
        return m.onGlass(m.drawn(c.at))
    }
    /// Updates cursor artwork strictly on the Hand thread's CAContext run loop so `layer` is never mutated
    /// cross-thread from the main thread while `beat()` commits `layer.position`. Buffers updates arriving
    /// before `loop` initializes so nothing is silently dropped at launch.
    func setCursor(contents: Any?, size: CGSize, anchor: CGPoint, scale: CGFloat) {
        lock.lock()
        guard let l = loop else {
            pendingCursor = (contents, size, anchor, scale)
            lock.unlock()
            return
        }
        lock.unlock()
        CFRunLoopPerformBlock(l, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.scale = scale
            self.layer.contentsScale = scale
            self.layer.contents = contents
            self.layer.bounds.size = size
            self.layer.anchorPoint = anchor
            CATransaction.commit()
            CATransaction.flush()
        }
        CFRunLoopWakeUp(l)
    }
    func setBackingScale(_ scale: CGFloat) {
        lock.lock()
        guard let l = loop else {
            pendingScale = scale
            lock.unlock()
            return
        }
        lock.unlock()
        CFRunLoopPerformBlock(l, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self, self.scale != scale else { return }
            self.scale = scale
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.layer.contentsScale = scale
            CATransaction.commit()
        }
        CFRunLoopWakeUp(l)
    }
    /// Current generation token for cancelling queued put() calls when leaving a tile.
    private func currentPutGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return putGen
    }
    /// An event this app sends at a place p of the hidden display, and with it the real pointer. The one you
    /// see stays in your hand, and what your hand does meanwhile counts. shown: it goes to p too (the tests'
    /// mouse). Runs `usleep` and `CGEvent` polling completely off the main thread on `putQueue` with an atomic
    /// generation token so clicks into tiles never stall the main thread.
    func putAsync(_ p: CGPoint, shown: Bool = false, _ post: @escaping () -> Void) {
        let expected = currentPutGeneration()
        putQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.putGen == expected else {
                self.lock.unlock()
                return
            }
            let waitBefore = self.sentAt
            self.lock.unlock()
            let now0 = CACurrentMediaTime()
            // an addition on its way lands first, or it reads as your hand going back
            if now0 - waitBefore < 0.0015 { usleep(1500) }
            self.lock.lock()
            guard self.putGen == expected else {
                self.lock.unlock()
                return
            }
            self.putting = true
            self.activePutToken &+= 1
            let token = self.activePutToken
            let k = self.map?.k ?? 1
            let now = CACurrentMediaTime()
            if self.pace != nil, let q = CGEvent(source: nil)?.location { self.pace!.take(q, k) }
            self.quiet = now + 0.06
            post()
            self.lock.unlock()
            while let q = CGEvent(source: nil)?.location, hypot(q.x - p.x, q.y - p.y) > 2,
                CACurrentMediaTime() - now < 0.003
            {
                usleep(100)
            }  // until it is there
            self.lock.lock()
            if self.activePutToken == token {
                if shown { self.pace = nil } else { self.pace?.due = p }
                self.putting = false
            }
            self.lock.unlock()
        }
    }
    /// Synchronous caller compatibility (`WebTest`, unit tests): invokes `post()` immediately and moves any
    /// settle wait off the main thread onto `putQueue` when aimed at a tile.
    func put(_ p: CGPoint, shown: Bool = false, _ post: () -> Void) {
        lock.lock()
        let hasMap = map != nil
        putting = true
        activePutToken &+= 1
        let token = activePutToken
        let k = map?.k ?? 1
        let now = CACurrentMediaTime()
        if pace != nil, let q = CGEvent(source: nil)?.location { pace!.take(q, k) }
        quiet = now + 0.06
        post()
        if !hasMap {
            if shown { pace = nil } else { pace?.due = p }
            putting = false
            lock.unlock()
            return
        }
        lock.unlock()
        putQueue.async { [weak self] in
            guard let self else { return }
            while let q = CGEvent(source: nil)?.location, hypot(q.x - p.x, q.y - p.y) > 2,
                CACurrentMediaTime() - now < 0.003
            {
                usleep(100)
            }
            self.lock.lock()
            if self.activePutToken == token {
                if shown { self.pace = nil } else { self.pace?.due = p }
                self.putting = false
            }
            self.lock.unlock()
        }
    }
    private func wakeScrollFromTap() {
        guard restingNow else { return }
        lock.lock()
        let on = map != nil
        lock.unlock()
        guard on else { return }
        DispatchQueue.main.async(execute: moved)
    }
    private func wakeFromTap() {
        guard restingNow else { return }
        lock.lock()
        let on = map != nil
        lock.unlock()
        guard on else { return run(false) }
        run(true)
        DispatchQueue.main.async(execute: moved)
    }
    private func run(_ on: Bool, resting: Bool = false) {
        still = 0
        stillSince = 0
        was = .zero
        restingNow = resting
        link.isPaused = !on
        if resting, let tap = restTap {
            rest.fireDate = .distantFuture
            CGEvent.tapEnable(tap: tap, enable: true)
        } else {
            if let tap = restTap { CGEvent.tapEnable(tap: tap, enable: false) }
            rest.fireDate = resting ? Date() : .distantFuture
        }
    }
    @objc private func beat(_ link: CADisplayLink) {
        // as the main thread's frames (CanvasView.tick); only this thread sleeps
        let early = link.timestamp + 0.004 - CACurrentMediaTime()
        if early > 0, early < 0.005 { usleep(UInt32(early * 1e6)) }
        lock.lock()
        guard !putting, let m = map, let p = CGEvent(source: nil)?.location else {
            if putting {
                lock.unlock()
                return
            }
            lock.unlock()
            return run(false)
        }
        // A jump to or from the hidden display is not in yet: read as a place in the window, the pointer
        // flashed up to 1194 points away (2 of 12 switches).
        guard m.holds(p) else { return lock.unlock() }
        var c = pace ?? Pace(p)
        var add: (dx: Int32, dy: Int32) = (0, 0)
        // At 1:1 scale (standard Retina or 100% Focus Mode), the real pointer already tracks the hand at glass speed,
        // so skip HID relative-move adjustments and center-button state IPC.
        // ponytail: a middle-button drag goes at the window's scale, an added move would end it; send
        // NX_OMOUSEDRAGGED with the button's number if somebody misses it
        let stageMoved = p != lastStage
        lastStage = p
        if abs(m.k - 1) < 0.01 || moves == nil || CGEventSource.buttonState(.combinedSessionState, button: .center) {
            c = Pace(p)
        } else {
            c.take(p, m.k)
            // On scaled-up 4K Focus Mode (k > 1), coalesce sub-0.75 pt residuals while moving so tiny jitter does not
            // fire 120 Hz IOHIDPostEvent calls while keeping cursor-to-page hit-test alignment within ~1.5 screen pt.
            let needPost =
                m.k <= 1 || !stageMoved || abs(c.at.x - c.due.x) >= 0.75 || abs(c.at.y - c.due.y) >= 0.75
            if needPost, CACurrentMediaTime() > quiet { add = c.owed(m.stage) }
        }
        var probeLands: (sent: Double, p: CGPoint, add: (dx: Int32, dy: Int32))?
        if add != (0, 0) {
            let tSent = CACurrentMediaTime()
            sentAt = tSent
            if moves?.move(add.dx, add.dy) != true {
                misses = 5
            } else if !taken {
                probeLands = (tSent, p, add)
            }
            if misses > 4 {
                moves = nil
                c = Pace(p)
                log("pointer: macOS takes no added moves: in a zoomed-out window it goes at the window's scale")
            }
        }
        pace = c
        let to = m.onGlass(m.drawn(c.at))
        at = to
        lock.unlock()
        // Probe HID landing outside `lock` so the main thread's `aim`/`seen` never block for up to 4 ms.
        if let probe = probeLands {
            let ok = lands(probe.p, probe.add, since: probe.sent)
            lock.lock()
            if ok {
                taken = true
            } else {
                pace?.due = probe.p
                misses += 1
                if misses > 4 {
                    moves = nil
                    pace = Pace(probe.p)
                    log("pointer: macOS takes no added moves: in a zoomed-out window it goes at the window's scale")
                }
            }
            lock.unlock()
        }
        if to == was {
            still += 1
            if still == 1 { stillSince = CACurrentMediaTime() }
            // Rest after 0.25 s stationary (rate-independent across 60 Hz 4K and 120 Hz ProMotion) so Hand does not
            // keep ticking for a full 1.0 s on 60 Hz displays.
            if CACurrentMediaTime() - stillSince >= 0.25 {
                run(false, resting: true)
                was = p
            }
            return
        }
        // Wake CanvasView on the exact frame motion resumes after >= 2 stationary frames (when CanvasView.link may
        // have already paused on 60 Hz monitors), preventing tile-exit or cursor-shape lag.
        let wokeMain = still >= 2
        still = 0
        stillSince = 0
        was = to
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.position = to
        CATransaction.commit()
        CATransaction.flush()
        if wokeMain { DispatchQueue.main.async(execute: moved) }
        #if HOOKS
            if add != (0, 0) {  // how soon macOS has an added move in
                let t = CACurrentMediaTime()
                while CGEvent(source: nil)?.location == p, CACurrentMediaTime() - t < 0.006 { usleep(50) }
                landed.append((CACurrentMediaTime() - t) * 1000)
            }
        #endif
    }
    /// Does macOS take an added move? Asked until one is seen to land, not after: measured 0.3 to 1.4 ms, a
    /// frame is 8.3.
    private func lands(_ p: CGPoint, _ add: (dx: Int32, dy: Int32), since sent: Double) -> Bool {
        while CACurrentMediaTime() - sent < 0.004 {
            if let q = CGEvent(source: nil)?.location,
                hypot(q.x - p.x - CGFloat(add.dx), q.y - p.y - CGFloat(add.dy)) < hypot(q.x - p.x, q.y - p.y)
            {
                return true
            }
            usleep(100)
        }
        return false
    }
    /// At rest: 120 looks a second at where the hand is, and no display link, so the screen may slow down.
    private func look() {
        lock.lock()
        let on = map != nil
        lock.unlock()
        guard on else { return run(false) }
        guard let p = CGEvent(source: nil)?.location, p != was else { return }
        run(true)
        DispatchQueue.main.async(execute: moved)
    }
}
// main thread, set once (CanvasView.init); nil: the classes are gone from macOS, and the main thread draws the
// pointer (frame)
var hand: Hand?
