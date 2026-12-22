// Test hooks (only with --hooks): real websites in the run's own test window, a steady scroll, and the same frame
// counters for a window on your real screen.
import AppKit
import ScreenCaptureKit

#if HOOKS
    // do=full keep: stageIt does not order a window out of full screen, like a Chrome that keeps it there (the strip's
    // word).
    var keepFull = false
    // the test window while it stands on your real screen for a native measure: the stage does not take it back
    var nativeTestID = CGWindowID(0)
#else
    let keepFull = false
    let nativeTestID: CGWindowID = 0
#endif

#if HOOKS  // the build you run holds none of this (build.sh checks its strings)
    extension CanvasView {
        /// do=handreal <seconds>: a hand that never rests, round a square of 80 points. One row: the
        /// longest time the pointer you SEE stood still (in a window the drawn one, the layer itself), and
        /// when.
        func testHandReal(_ secs: Double) {
            guard let h = HIDMoves(), secs > 0, secs <= 10 else { return log("do: handreal refused") }
            let t0 = CACurrentMediaTime()
            Thread.detachNewThread {
                var i = 0
                while CACurrentMediaTime() - t0 < secs {
                    let s = [(2, 0), (0, 2), (-2, 0), (0, -2)][i / 40 % 4]
                    h.move(Int32(s.0), Int32(s.1))
                    i += 1
                    Thread.sleep(forTimeInterval: 0.008)
                }
            }
            let o = cgPoint(.zero)
            // a view point as a screen point; the meter has a thread of its own: on the main one it
            // measured its own waits
            let stage = stageBounds
            Thread.detachNewThread {
                var was: CGPoint?
                var at = t0
                var gaps: [(ms: Int, at: Int, inside: Bool)] = []
                var far = 0.0
                var farIn = false
                while CACurrentMediaTime() - t0 < secs {
                    Thread.sleep(forTimeInterval: 0.001)
                    let now = CACurrentMediaTime()
                    let seen = hand?.seen
                    let real = CGEvent(source: nil)?.location ?? .zero
                    guard
                        let p = seen.map({ CGPoint(x: o.x + $0.x, y: o.y - $0.y) })
                            ?? (stage.contains(real) ? nil : real)
                    else { continue }  // between two windows' maps: what you see is the last one
                    guard p != was else { continue }
                    if let w = was {
                        let d = hypot(p.x - w.x, p.y - w.y)
                        if d > far {
                            far = d
                            farIn = seen != nil
                        }
                        if now - at > 0.025 {
                            gaps.append((Int((now - at) * 1000), Int((at - t0) * 1000), seen != nil))
                        }
                    }
                    was = p
                    at = now
                }
                let w = gaps.max { $0.ms < $1.ms }
                log(
                    "do: handreal \(secs) s: longest still \(w?.ms ?? 0) ms\(w.map { " at \($0.at) ms \($0.inside ? "in the window" : "on the canvas")" } ?? ""), \(gaps.count) over 25 ms, largest step \(Int(far)) pt \(farIn ? "in the window" : "on the canvas")"
                )
            }
        }
    }
    /// do=holdtest: how long the hand is held after a pointer jump, for each way to jump. The hand: relative
    /// moves through the HID system, as a mouse makes them (IOHIDPostEvent), which macOS holds like a real
    /// hand's. Near the middle of your screen only. One row per way: ms until the pointer moves, 5 tries
    /// ("never" = not within 0.8 s).
    func testHold() {
        guard let h = HIDMoves() else { return log("do: holdtest: no HID system") }
        func hand() -> Bool { h.move(3, 0) }
        func at() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }
        let b = CGDisplayBounds(CGMainDisplayID())
        let a = CGPoint(x: b.midX, y: b.midY)
        let home = at()
        let src = CGEventSource(stateID: .hidSystemState)
        src?.localEventsSuppressionInterval = 0
        let setI = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSetLocalEventsSuppressionInterval").map {
            unsafeBitCast($0, to: (@convention(c) (Double) -> Int32).self)
        }
        func tries(_ name: String, _ jump: () -> Void) {
            let r = (0..<5).map { _ -> String in
                CGWarpMouseCursorPosition(CGPoint(x: a.x - 90, y: a.y))
                Thread.sleep(forTimeInterval: 0.6)
                let t0 = CACurrentMediaTime()
                jump()
                let cost = (CACurrentMediaTime() - t0) * 1000
                while CACurrentMediaTime() - t0 < 0.8 {
                    _ = hand()
                    Thread.sleep(forTimeInterval: 0.008)
                    if at().x > a.x + 1 { return String(format: "%.0f/%.1f", (CACurrentMediaTime() - t0) * 1000, cost) }
                }
                return "never"
            }
            log("do: holdtest \(name): \(r.joined(separator: " "))")
        }
        CGWarpMouseCursorPosition(a)
        Thread.sleep(forTimeInterval: 0.6)
        let p0 = at()
        let k = hand()
        Thread.sleep(forTimeInterval: 0.05)
        log("do: holdtest the hand with no jump: \(at().x - p0.x) points, result \(k)")
        tries("app's jump") { warp(a) }
        tries("bare jump, interval 0") { CGWarpMouseCursorPosition(a) }
        tries("sent move") {
            CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: a, mouseButton: .left)?.post(
                tap: .cghidEventTap)
        }
        _ = setI?(0.25)
        tries("bare jump, interval 0.25") { CGWarpMouseCursorPosition(a) }
        _ = setI?(0)
        CGWarpMouseCursorPosition(home)
        log("do: holdtest done")
    }
    /// The top window at CG point q, of any app (front to back), as a click or a scroll finds it: layer 0 and
    /// up (a floating panel too), not see-through.
    func topWindow(at q: CGPoint) -> [String: Any]? {
        ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []).first { w in
            // The pointer itself is a Window Server window ("Cursor", layer 2147483630) and was taken
            // for a window over the canvas.
            (0..<Int(CGWindowLevelForKey(.cursorWindow))).contains((w[kCGWindowLayer as String] as? Int) ?? 0)
                && ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0
                && (wsFrame(w)?.contains(q) ?? false)
                // System notices (a calendar alert, Updates Available) stay at the top right, and
                // Notification Centre's one window covers the whole screen, so every do=mouse was
                // refused. A click passes through it where no notice is. Notices stack down the
                // right 400 points; the hook never clicks one.
                && !(["Notification Centre", "Notification Center", "NotificationCenter"].contains(
                    (w[kCGWindowOwnerName as String] as? String) ?? "") && q.x < (wsFrame(w)?.maxX ?? 0) - 400)
                // After a screen recording was stopped, Screenshot's full-screen window (layer 24)
                // stayed and the user's clicks went through it.
                && (w[kCGWindowOwnerName as String] as? String) != "Screenshot"
        }
    }

    extension CanvasView {
        /// The newest window that do=open made in this run; never one of yours.
        var testTile: Tile? { tiles.values.filter { $0.id > hookAfter }.max { $0.id < $1.id } }

        /// do=in: the pointer into the test window (CanvasView+Camera.swift). do=url <address>: the test
        /// window loads it (Chrome's address field by Accessibility, then Return while the test window is
        /// Chrome's focused one).
        func testURL(_ url: String) {
            // Only navigate a window opened by this test run (id > hookAfter), never one of the user's own.
            guard let t = (focus.flatMap { $0.id > hookAfter ? $0 : nil }) ?? testTile, let pid = t.pid else {
                return log("do: url refused: no test window")
            }
            let id = t.id
            let known = t.ax
            axQueue.async {
                guard let w = known ?? axMap(pid)[id] else {
                    return log("do: url: window \(id) not in Accessibility")
                }
                var field = addressField(w)
                if field == nil {
                    BrowserRegistry.shared.wakeBrowserAX(bundleID: t.app?.bundleIdentifier, pid: pid)
                    Thread.sleep(forTimeInterval: 0.25)
                    field = addressField(w)
                }
                guard let field else {
                    return log("do: url: no address field in window \(id)")
                }
                AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, url as CFString)
                Thread.sleep(forTimeInterval: 0.35)
                let focused = chromeFocused(pid)
                if focused != id {
                    AXUIElementSetAttributeValue(
                        AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                    AXUIElementPerformAction(w, kAXRaiseAction as CFString)
                    Thread.sleep(forTimeInterval: 0.2)
                    guard chromeFocused(pid) == id else {
                        return log("do: url: Return not sent, window \(id) is not focused (focused=\(focused ?? 0))")
                    }
                }
                for down in [true, false] {
                    CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: down)?.postToPid(pid)
                }
                log("do: url \(url) in window \(id)")
            }
        }

        /// do=scroll <dx> <dy> <seconds>: smooth trackpad-like scroll events, dx and dy points per frame of
        /// 120 a second, where the pointer is (the same events sent to Chrome's process scrolled the first
        /// page only). Only while the pointer is over the test window: checked at the start and 4 times a
        /// second, so a scroll never reaches a window of yours.
        func testScroll(dx: Int, dy: Int, seconds: Double) {
            guard let t = testTile else { return log("do: scroll refused: no test window") }
            let id = t.id
            let total = Int(seconds * 120)
            let under = {
                topWindow(at: CGEvent(source: nil)?.location ?? .zero)?[kCGWindowNumber as String] as? CGWindowID
            }  // the top window at the pointer
            guard under() == id else {
                return log(
                    "do: scroll refused: the pointer is not over window \(id) (it is over \(under().map(String.init) ?? "none"))"
                )
            }
            var n = 0
            var first = 0.0
            var last = 0.0
            // the real rate of the hand, in the log: fewer than 120 a second here is no fault of the
            // canvas
            var gap = 0.0
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
            timer.schedule(deadline: .now(), repeating: .nanoseconds(8_333_333), leeway: .nanoseconds(0))
            timer.setEventHandler {
                if n % 30 == 29, under() != id {
                    timer.cancel()
                    return log("do: scroll stopped after \(n) events: the pointer left window \(id)")
                }
                guard
                    let e = CGEvent(
                        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy),
                        wheel2: Int32(dx), wheel3: 0)
                else { return }
                e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                e.setIntegerValueField(.scrollWheelEventScrollPhase, value: n == 0 ? 1 : n >= total ? 4 : 2)
                e.post(tap: .cghidEventTap)
                let now = CACurrentMediaTime()
                if n == 0 { first = now } else { gap = max(gap, now - last) }
                last = now
                n += 1
                if n > total {
                    timer.cancel()
                    log(
                        "do: scroll sent \(n) events, \(Int((Double(n - 1) / (last - first)).rounded())) a second, longest gap \(Int(gap * 1000)) ms"
                    )
                }
            }
            timer.resume()
            log("do: scroll \(dx),\(dy) points a frame for \(seconds) s at the pointer, window \(id)")
        }

        /// do=meter on|off: the same meter over the tile you work in, as the canvas shows it on your
        /// screen: what your eyes get, the window server's misses included.
        func testMeter(_ on: Bool) {
            guard on else {
                NativeMeter.shared.stop()
                let now = threadTimes()
                let secs = CACurrentMediaTime() - meterCPU.at
                let top = now.map { ($0.value.0, $0.value.1 - (meterCPU.t[$0.key]?.1 ?? 0)) }.sorted { $0.1 > $1.1 }
                    .prefix(8)
                return log(
                    "do: meter off; cpu by thread, % of one core: "
                        + top.map { "\($0.0) \(Int(($0.1 / secs * 100).rounded()))" }.joined(separator: ", "))
            }
            meterCPU = (CACurrentMediaTime(), threadTimes())
            guard let t = focus ?? testTile else { return log("do: meter refused: no tile") }
            let r = screenRect(t)
            NativeMeter.shared.start(
                headWatch ? CGRect(x: r.minX, y: r.minY, width: r.width, height: 60) : r.insetBy(dx: 40, dy: 40),
                label: "canvas")
            log("do: meter on, tile \(t.id) at \(screenRect(t))")
        }
        /// do=native on|off: the test window goes to your real screen (the canvas must be windowed) and a
        /// meter counts its frames as the tile's stream does; off: back to the stage.
        func testNative(_ on: Bool) {
            guard let t = testTile, let ax = t.ax else { return log("do: native refused: no test window") }
            if !on {
                nativeTestID = 0
                NativeMeter.shared.stop()
                t.staged = false
                stageIt(t)
                return log("do: native off, window \(t.id) back to the stage")
            }
            nativeTestID = t.id
            let main = CGDisplayBounds(CGMainDisplayID())
            let size = CanvasView.tileSize
            var pos = CGPoint(x: main.minX + (main.width - size.width) / 2, y: main.minY + 40)
            axQueue.async {
                AXUIElementSetAttributeValue(ax, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &pos)!)
                AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                Thread.sleep(forTimeInterval: 0.5)
                guard let f = axFrame(ax) else { return log("do: native: no frame") }
                DispatchQueue.main.async {
                    t.app?.activate()
                    CGWarpMouseCursorPosition(CGPoint(x: f.midX, y: f.midY))
                    NativeMeter.shared.start(f)
                    log("do: native on, window \(t.id) at \(f) on your screen, the pointer on it")
                }  // do=scroll was refused because the pointer was over no window.
            }
        }
    }

    // MARK: driver hooks of tests/screen
    // sh. Only with --hooks: run(_:) is reached from the request files only.
    extension CanvasView {
        /// CG points (top-left origin) of view point p (y up), and back.

        /// A named spot of the view (y up): the toolbar's buttons, its padding, the map's zoom readout, the
        /// toast's and the coach line's text, an empty spot, and parts of the test tile (its strip's title,
        /// size, close, centre marks, its bottom-right corner).
        func namedSpot(_ name: String) -> CGPoint? {
            let tools = ["plus", "all", "arrange", "goto", "lock", "zen", "more"]
            let mid = { (v: NSView) in v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: self) }
            if let i = tools.firstIndex(of: name), toolButtons.indices.contains(i) { return mid(toolButtons[i]) }
            switch name {
            // near the screen's bottom edge under the toolbar (nearBars); not the last row, where an
            // auto-hidden Dock comes up
            case "below": return toolbar.map { CGPoint(x: $0.frame.midX, y: bounds.minY + 4) }
            // past the gear, inside the bar's edge
            case "pad": return toolbar.map { CGPoint(x: $0.frame.maxX - 4, y: $0.frame.midY) }
            case "lockarrow":
                return toolbar.flatMap { b in
                    b.descendants.compactMap { $0 as? Press }.first { p in
                        !toolButtons.contains(p) && p.frame.minX >= toolButtons[4].frame.maxX - 4
                            && p.frame.maxX <= toolButtons[5].frame.minX + 4
                    }
                }.map(mid)  // Lock.swift: the chevron beside the lock
            // the title over the page in focus: the way out, its menu, close
            case "leave": return focusBar.flatMap { b in b.descendants.first { $0 is Press } }.map(mid)
            case "barmenu": return focusBar.map { b in b.descendants.filter { $0 is Press }[1] }.map(mid)
            case "readout": return map.flatMap { m in m.descendants.first { $0 is Press } }.map(mid)
            case "mapblock":
                return testTile.flatMap { mapBlocks[$0.id] }.map {
                    mapBox.convert(CGPoint(x: $0.frame.midX, y: $0.frame.midY), to: self)
                }
            case "toast": return toast.map { CGPoint(x: $0.frame.minX + 24, y: $0.frame.midY) }
            // the bar: Arrange and Stack (2 or more), Colour, Share, Close, the way out
            case "arrangepicks", "stackpicks", "sharepicks", "closepicks", "donepicks":
                return pickBar.flatMap { b in
                    let a = b.descendants.compactMap { $0 as? Press }
                    let i = [
                        "arrangepicks": 0, "stackpicks": 1, "sharepicks": a.count - 3, "closepicks": a.count - 2,
                        "donepicks": a.count - 1,
                    ][name]!
                    return i < 2 && a.count < 6 ? nil : a[i]
                }.map(mid)
            case "out":
                return loaders.first { $0.expect > hookAfter && movedOut[$0.expect] != nil }.map {
                    let v = cam.toView($0.layer.frame)
                    return CGPoint(x: v.midX, y: v.midY)
                }  // the mark of a test window moved out
            // its cover
            case "play", "playcover": return playBar.map { CGPoint(x: $0.frame.minX + 18, y: $0.frame.minY + 18) }
            case "playkey", "playnext": return playBar.map { mid($0.keys[name == "playkey" ? 1 : 2]) }
            case "row", "rowkey", "rownext":
                return playBar?.rows.first.map { r in
                    name == "row" ? r.convert(CGPoint(x: 100, y: 22), to: self) : mid(r.keys[name == "rowkey" ? 0 : 1])
                }  // the first of the others that play
            case "songat20", "songat70":
                return playBar.map { b in
                    let r = b.songLine
                    return b.convert(
                        CGPoint(x: r.minX + r.width * CGFloat(Double(name.suffix(2))! / 100), y: r.midY), to: self)
                }  // the song's line
            // its picture, not a button
            case "mini": return mini.map { CGPoint(x: $0.frame.minX + $0.frame.width * 0.2, y: $0.frame.midY) }
            case "minix": return mini.map { mid($0.closer) }
            case "miniplay": return mini.map { mid($0.player) }
            case "miniedge": return mini.map { CGPoint(x: $0.frame.minX + 3, y: $0.frame.midY) }
            case "own1", "own2", "own3":
                return ordered.filter { $0.id > hookAfter && $0 !== testTile }.dropFirst(Int(name.suffix(1))! - 1).first
                    .map {
                        let v = cam.toView($0.layer.frame)
                        return CGPoint(x: v.midX, y: v.midY)
                    }  // another window that do=open made
            // the toast's Try Again or Shortcuts
            case "button": return toast.flatMap { $0.descendants.first { $0 is Press } }.map(mid)
            case "toastx": return toast.flatMap { $0.descendants.last { $0 is Press } }.map(mid)  // its cross
            case "coach": return coach.flatMap { $0.isHidden ? nil : CGPoint(x: $0.frame.minX + 24, y: $0.frame.midY) }
            case "empty":
                // The view's edges first (at 100% a tile leaves 16 to 24 points of air there), then a grid.
                let bars = [toolbar, map, toast, coach].compactMap { $0?.frame.insetBy(dx: -12, dy: -12) }
                let ys = (1..<12).map { bounds.height * CGFloat($0) / 12 }
                let spots =
                    ys.flatMap { [CGPoint(x: 8, y: $0), CGPoint(x: bounds.width - 8, y: $0)] }
                    + ys.flatMap { y in (1..<20).map { CGPoint(x: bounds.width * CGFloat($0) / 20, y: y) } }
                return spots.first { p in
                    tile(at: p) == nil && headerTile(at: p) == nil && !bars.contains { $0.contains(p) }
                }
            default:
                guard let t = testTile else { return nil }
                let v = cam.toView(t.layer.frame)
                let y = v.maxY + CanvasView.header / 2
                switch name {
                case "title": return CGPoint(x: v.minX + t.label.frame.minX + 12, y: y)
                case "close": return CGPoint(x: v.maxX - 16, y: y)
                case "more": return CGPoint(x: v.maxX - 38, y: y)
                case "focus": return CGPoint(x: v.maxX - 60, y: y)
                case "corner":
                    let e: CGFloat = full?.id == t.id ? 10 : 3
                    return CGPoint(x: v.maxX - e, y: v.minY + e)  // in focus it is a corner of the screen
                case "middle": return CGPoint(x: v.midX, y: v.midY)
                // a side: the real window's width (Sizes.swift sideBy)
                case "rside": return CGPoint(x: v.maxX - 2, y: v.midY)
                case "bside": return CGPoint(x: v.midX, y: v.minY + 2)
                // a pile's count, on its top card's strip
                case "badge": return t.badge.flatMap { $0.isHidden ? nil : CGPoint(x: v.minX + $0.frame.midX, y: y) }
                // a stack's handle, its part below the page
                case "opener": return openerRect(t).map { CGPoint(x: $0.midX, y: $0.minY + 5) }
                case "top":
                    return pile(t)?.first.map { u in
                        let w = cam.toView(u.layer.frame)
                        return CGPoint(x: w.minX + u.label.frame.minX + 12, y: w.maxY + CanvasView.header / 2)
                    }  // the title on the strip of the test window's pile top (an Option-drag there tears it off)
                default: return nil
                }
            }
        }

        /// No test goes near a corner of the real screen.
        func hotCorner(_ q: CGPoint) -> Bool {
            let b = CGDisplayBounds(CGMainDisplayID())
            let e: CGFloat = q.x < b.midX && q.y > b.midY ? 20 : 6
            return min(abs(q.x - b.minX), abs(q.x - b.maxX)) < e && min(abs(q.y - b.minY), abs(q.y - b.maxY)) < e
        }
        /// Where a hook may put the real pointer (CG point q): on the stage only in the test window's place
        /// (20 points of give) while the pointer is in it and no window but Chrome's menus is on top there;
        /// else in a window of this app, and on the canvas never over a tile that do=open did not make.
        /// pressing: a button is or goes down. A bare move may pass the edge of the test window's place
        /// with a tile of yours behind it: that is the way out.
        func hookMayPoint(_ q: CGPoint, pressing: Bool = true) -> String? {
            if hotCorner(q) { return "too near a corner of your screen: a hot corner may lock the Mac" }
            guard let t = testTile else { return "no test window" }
            // must be this app's. The canvas: no other tile there. Settings or a panel of this app: its
            // own.
            let top = topWindow(at: q)
            if stageBounds.contains(q) {
                guard inside === t, place(t).map({ $0.insetBy(dx: -20, dy: -20).contains(q) }) == true else {
                    return "on the hidden display, not in the test window"
                }
                // nothing at q (the gap), or the test window
                guard let top, (top[kCGWindowNumber as String] as? Int) != Int(t.id) else { return nil }
                if !pressing, place(t).map({ !$0.contains(q) }) == true { return nil }
                return (top[kCGWindowOwnerName as String] as? String) == "Google Chrome"
                    && ((top[kCGWindowLayer as String] as? Int) ?? 0) > 0
                    ? nil : "window \(top[kCGWindowNumber as String] as? Int ?? 0) is over the test window there"
            }
            // the tests' own panel (tests/screen/drag-source.swift)
            if top?[kCGWindowOwnerName as String] as? String == "dragsource" { return nil }
            guard let top, (top[kCGWindowOwnerPID as String] as? pid_t) == getpid() else {
                let b = top.flatMap(wsFrame) ?? .zero
                return
                    "not on a window of this app (\(top?[kCGWindowOwnerName as String] as? String ?? "none") window \(top?[kCGWindowNumber as String] as? Int ?? 0) \"\(top?[kCGWindowName as String] as? String ?? "")\" layer \(top?[kCGWindowLayer as String] as? Int ?? 0) at \(Int(b.minX)),\(Int(b.minY)) \(Int(b.width))x\(Int(b.height)) is there)"
            }
            // a modal panel and its backdrop take every point of the canvas
            guard (top[kCGWindowNumber as String] as? Int) == window?.windowNumber, modal == nil else { return nil }
            let p = viewPoint(q)
            if let o = tile(at: p) ?? headerTile(at: p), o.id <= hookAfter {
                return "over window \(o.id), not a window that do=open made"
            }
            return nil
        }

        /// do=mouse move|click|double|right|drag <tile|view|screen> <x> <y> | <name> [<x2> <y2> | <name2>]
        /// [cmd] [opt]: real mouse events to the system's event stream, 40 ms apart, so pointer(), backIn,
        /// hitTest, mouseDown and mouseUp run as for a hand. tile: parts of the test tile from its top left
        /// (past 0...1 too): in the tile its window on the stage, else the tile on the canvas. view: parts
        /// of the canvas from its top left, or a name (namedSpot). screen: CG points.
        func testMouse(_ a: [String], waited: Int = 0, tile: CGWindowID = 0) {
            let refuse = { (why: String) in
                log("do: mouse \(a.joined(separator: " ")) refused: \(why)\(waited > 0 ? ", after \(waited) ms" : "")")
            }
            let kinds = ["move", "click", "double", "right", "drag"]
            guard a.count >= 3, kinds.contains(a[0]), ["tile", "view", "screen"].contains(a[1]),
                let t = testTile ?? (a[2] == "out" ? outMarks.first { $0.expect > hookAfter } : nil),
                tile == 0 || t.id == tile
            else {
                return refuse(
                    "mouse \(kinds.joined(separator: "|")) tile|view|screen <x> <y>|<name> [<x2> <y2>|<name>] [cmd] [opt], with a test window"
                )
            }
            var rest = Array(a.dropFirst(2))
            var flags: CGEventFlags = []
            while let m = rest.last,
                let f: CGEventFlags = ["cmd": .maskCommand, "opt": .maskAlternate, "shift": .maskShift][m]
            {
                flags.insert(f)
                rest.removeLast()
            }
            func take() -> CGPoint? {  // one point of the frame from the front of rest, as a CG point
                guard let first = rest.first else { return nil }
                if let x = Double(first), rest.count > 1, let y = Double(rest[1]) {
                    rest.removeFirst(2)
                    let u = CGFloat(x)
                    let v = CGFloat(y)
                    switch a[1] {
                    case "screen": return CGPoint(x: u, y: v)
                    case "view": return cgPoint(CGPoint(x: bounds.width * u, y: bounds.height * (1 - v)))
                    default:
                        // at most 20 points past the window's edge on the stage: half the
                        // gap to the next place
                        if inside === t, let r = place(t) {
                            return CGPoint(
                                x: min(max(r.minX + u * r.width, r.minX - 20), r.maxX + 19),
                                y: min(max(r.minY + v * r.height, r.minY - 20), r.maxY + 19))
                        }
                        let s = screenRect(t)
                        return CGPoint(x: s.minX + u * s.width, y: s.minY + v * s.height)
                    }
                }
                guard a[1] == "view", let p = namedSpot(first) else { return nil }
                rest.removeFirst()
                return cgPoint(p)
            }
            guard let p = take() else { return refuse("no such point") }
            let drag = a[0] == "drag"
            let foreign = drag && topWindow(at: p)?[kCGWindowOwnerName as String] as? String == "dragsource"
            // A drag goes through every point after the first, 48 moves per stretch (out past the
            // window's edge and back).
            var path: [CGPoint] = []
            while drag, let n = take() { path.append(n) }
            let q = path.last
            if drag, q == nil { return refuse("drag needs a second point") }
            for x in [p] + path {
                guard let why = hookMayPoint(x, pressing: a[0] != "move") else { continue }
                // A system window (a Space or Stage Manager change) over the canvas for a moment:
                // wait for it, at most 2 s, as a hand would.
                if why.contains("(Window Server"), waited < 2000 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        self.testMouse(a, waited: waited + 250, tile: t.id)
                    }
                    return
                }  // the retry: the same test window, or refused
                return refuse(why)
            }
            if waited > 0 { log("do: mouse waited \(waited) ms for a Window Server window over the canvas") }
            var steps: [(CGEventType, CGPoint, Int64)] =
                (a[0] == "move" && a[1] == "view" ? [(.mouseMoved, CGPoint(x: p.x - 1, y: p.y), 0)] : []) + [
                    (.mouseMoved, p, 0)
                    // Two, as a hand ends a move: macOS drops a single long one now and then (1
                    // in 3 gave the canvas no event). Never onto a tile: the second would come
                    // after the way in and take the pointer out again.
                ]
            switch a[0] {
            case "click": steps += [(.leftMouseDown, p, 1), (.leftMouseUp, p, 1)]
            case "double":
                steps += [(.leftMouseDown, p, 1), (.leftMouseUp, p, 1), (.leftMouseDown, p, 2), (.leftMouseUp, p, 2)]
            case "right": steps += [(.rightMouseDown, p, 1), (.rightMouseUp, p, 1)]
            case "drag":
                steps.append((.leftMouseDown, p, 1))
                for (s, e) in zip([p] + path, path) {
                    for i in 1...48 {
                        let k = CGFloat(i) / 48
                        steps.append(
                            (.leftMouseDragged, CGPoint(x: s.x + (e.x - s.x) * k, y: s.y + (e.y - s.y) * k), 1))
                    }
                }
                steps.append((.leftMouseUp, q!, 1))
            default: break
            }
            log(
                "do: mouse \(a.joined(separator: " ")) at \(Int(p.x)),\(Int(p.y))\(q.map { " to \(Int($0.x)),\(Int($0.y))" } ?? ""), \(steps.count) events"
            )
            if stageBounds.contains(p) {  // What lies at that point, see-through windows too: a click there was lost.
                let l = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []).filter {
                    wsFrame($0)?.contains(p) == true && ($0[kCGWindowLayer as String] as? Int ?? 0) < 2_000_000_000
                }
                log(
                    "do: at that point: "
                        + l.prefix(5).map {
                            "\($0[kCGWindowOwnerName as String] ?? "?") \($0[kCGWindowNumber as String] ?? 0) layer \($0[kCGWindowLayer as String] ?? 0) alpha \($0[kCGWindowAlpha as String] ?? 1)"
                        }.joined(separator: ", "))
            }
            var stopped = false
            for (i, s) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + Double(i) * 0.04 - Double(min(max(i - 2, 0), max(steps.count - 4, 0)))
                        * (0.04 - 1.0 / 120) + (drag && i > 1 ? 0.2 : 0)
                    // A drag holds 0.2 s after the press: Chrome began no page drag (HTML5)
                    // with moves at once. The drags run at 120 a second, as a hand's.
                ) {
                    guard !stopped else { return }
                    // The view may have moved in the 40 ms since: every press is asked again.
                    // The drags and ups follow it, as a hand's do.
                    if s.0 == .leftMouseDown || s.0 == .rightMouseDown, let why = self.hookMayPoint(s.1) {
                        stopped = true
                        return log("do: mouse not sent from event \(i): \(why)")
                    }
                    var s = s
                    if foreign, self.inside === t, let r = self.place(t), case let f = self.screenRect(t) {
                        s.1 = CGPoint(
                            x: r.minX + (s.1.x - f.minX) * r.width / f.width,
                            y: r.minY + (s.1.y - f.minY) * r.height / f.height)
                    }  // the drag went into the window: the hand goes on there
                    guard
                        let e = CGEvent(
                            mouseEventSource: nil, mouseType: s.0, mouseCursorPosition: s.1,
                            mouseButton: [.rightMouseDown, .rightMouseUp].contains(s.0) ? .right : .left)
                    else { return }
                    e.setIntegerValueField(.mouseEventClickState, value: max(s.2, 1))
                    e.flags = flags
                    // As a hand's: pressure while the button is down, and the move from the
                    // last point. Chrome began no page drag without them.
                    if drag, s.0 != .mouseMoved {
                        e.setDoubleValueField(.mouseEventPressure, value: s.0 == .leftMouseUp ? 0 : 1)
                        if i > 0 {
                            e.setIntegerValueField(
                                .mouseEventDeltaX, value: Int64((s.1.x - steps[i - 1].1.x).rounded()))
                            e.setIntegerValueField(
                                .mouseEventDeltaY, value: Int64((s.1.y - steps[i - 1].1.y).rounded()))
                        }
                    }
                    if let hand, self.inside != nil {
                        hand.put(s.1, shown: true) { e.post(tap: .cghidEventTap) }
                    } else {
                        e.post(tap: .cghidEventTap)
                    }
                    if [.leftMouseUp, .rightMouseUp].contains(s.0) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            log(
                                "do: mouse done, front app \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"), this app active \(NSApp.isActive), key window \(NSApp.keyWindow != nil)"
                            )
                        }
                    }
                }
            }
        }

        /// do=press <key code> [cmd] [opt] [ctrl] [shift]: a real key with its modifier keys to the
        /// system's event stream (hot keys, menu keys, system keys). Only while this app is in front, or
        /// Chrome with the test window as its focused window: never a key into a window of yours.
        func testPress(_ a: [String]) {
            let mods: [String: (CGEventFlags, CGKeyCode)] = [
                "cmd": (.maskCommand, 55), "opt": (.maskAlternate, 58), "ctrl": (.maskControl, 59),
                "shift": (.maskShift, 56),
            ]
            guard let code = a.first.flatMap({ Int($0) }), a.dropFirst().allSatisfy({ mods[$0] != nil }) else {
                return log("do: press refused: press <key code> [cmd] [opt] [ctrl] [shift]")
            }
            let keys = a.dropFirst().compactMap { mods[$0] }
            let pid = testTile?.pid
            let ids = Set(tiles.keys)
            let test = inside?.id == testTile?.id ? inside?.id : nil
            // Any tile: after a jump to another window the hot keys are still this app's.
            let line = a.joined(separator: " ")
            axQueue.async {  // chromeFocused asks Chrome: off the main thread
                let front = NSWorkspace.shared.frontmostApplication
                let mine = front?.processIdentifier == getpid()
                let has = Set(a.dropFirst())
                // Escape alone also goes to a dialog of Chrome's (file picker, alert, permission
                // question, print) over the test window the pointer is in: it has the keys, and is
                // no tile.
                let dialog = { () -> Bool in
                    guard a == ["53"], let test, let pid, front?.processIdentifier == pid,
                        let f = chromeFocusedElement(pid).flatMap(axFrame), let w = axMap(pid)[test].flatMap(axFrame)
                    else { return false }
                    return w.contains(CGPoint(x: f.midX, y: f.midY))
                }
                guard
                    mine
                        || (front?.processIdentifier == pid
                            && pid.flatMap { chromeFocused($0) }.map(ids.contains) == true)
                        || dialog()
                else {
                    return log(
                        "do: press \(line) refused: the front app is \(front?.localizedName ?? "none"), not this app or Chrome with a tile's window"
                    )
                }
                // System keys act whatever app is in front: lock (ctrl cmd Q), log out (shift cmd
                // Q), Force Quit (opt cmd Esc). Cmd-Q only quits this app, never Chrome.
                if has.contains("cmd"),
                    code == 12 && (!mine && !quitKeyHeld || has.contains("ctrl") || has.contains("shift"))
                        || code == 53 && has.contains("opt")
                {  // With the quit key held by this app, Command-Q in Chrome quits this app.
                    return log("do: press \(line) refused: a system key, or a quit of another app")
                }
                // Before the keys: a row about their effect then comes after it.
                log("do: press \(line) sent, front app \(front?.localizedName ?? "none")")
                var f: CGEventFlags = []
                let post = { (k: CGKeyCode, down: Bool) in
                    let e = CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: down)
                    e?.flags = f
                    e?.post(tap: .cghidEventTap)
                    usleep(40_000)
                }
                for (m, k) in keys {
                    f.insert(m)
                    post(k, true)
                }
                // A real arrow key has both; the Control-arrow Space keys match only with fn
                // (symbolichotkeys 79: 0x840000).
                let arrow: CGEventFlags = (123...126).contains(code) ? [.maskSecondaryFn, .maskNumericPad] : []
                f.formUnion(arrow)
                post(CGKeyCode(code), true)
                usleep(40_000)
                post(CGKeyCode(code), false)
                f.subtract(arrow)
                for (m, k) in keys.reversed() {
                    f.remove(m)
                    post(k, false)
                }
            }
        }

        /// do=zoom <percent> [bl|br|r|below]: the view at that zoom with the test tile in its middle (else
        /// the view's middle), no flight. Places (as tests/screen.sh names them): bl = the tile's
        /// bottom-left corner under the toolbar, br = its bottom-right corner under the map, r = its right
        /// edge 24 points from the view's right, below = its bottom 60 points past the view's bottom.
        func testZoom(_ a: [String]) {
            guard let pct = a.first.flatMap({ Double($0) }), pct > 0, a.count < 3 else {
                return log("do: zoom refused: zoom <percent> [bl|br|r|below]")
            }
            if inside != nil { leaveTile() }
            var c = cam
            let s = min(max(CGFloat(pct / 100), Camera.minScale), Camera.maxScale)
            let f = testTile?.layer.frame
            c.scale = s
            c.look(
                at: f.map { CGPoint(x: $0.midX, y: $0.midY) } ?? cam.toWorld(CGPoint(x: bounds.midX, y: bounds.midY)),
                in: bounds.size)
            let put = { (w: CGPoint, v: CGPoint) in
                c.offset = CGPoint(x: (v.x - w.x * s).rounded(), y: (v.y - w.y * s).rounded())
            }  // world point w at view point v
            switch (a.count > 1 ? a[1] : "", f, toolbar, map) {
            case ("", _, _, _): break
            case ("bl", let f?, let b?, _):
                put(CGPoint(x: f.minX, y: f.minY), CGPoint(x: b.frame.minX + 40, y: b.frame.midY))
            case ("br", let f?, _, let m?):
                put(CGPoint(x: f.maxX, y: f.minY), CGPoint(x: m.frame.midX, y: m.frame.midY))
            case ("r", let f?, _, _): put(CGPoint(x: f.maxX, y: f.midY), CGPoint(x: bounds.maxX - 24, y: bounds.midY))
            case ("below", let f?, _, _): put(CGPoint(x: f.midX, y: f.minY), CGPoint(x: bounds.midX, y: -60))
            default: return log("do: zoom refused: \(a[1]) needs a test window, and bl|br|r|below")
            }
            cam = c
            apply()
            log("do: zoom \(Int(s * 100))%\(a.count > 1 ? " " + a[1] : "")")
        }

        /// do=pan <dx> <dy> <seconds> [cmd] [mid] [line]: scroll events on the canvas, as do=scroll sends
        /// them, only while no tile has the pointer and the canvas is the top window under it. cmd:
        /// Command-scroll (zoom). mid: no began phase (the rest of a gesture). line: a mouse wheel (no
        /// phase, line units).
        func testPan(_ a: [String]) {
            let n = a.prefix(3).compactMap { Double($0) }
            let flags = Set(a.dropFirst(3))
            guard n.count == 3, flags.isSubset(of: ["cmd", "mid", "line"]) else {
                return log("do: pan refused: pan <dx> <dy> <seconds> [cmd] [mid] [line]")
            }
            let me = CGWindowID(window?.windowNumber ?? 0)
            let total = Int(n[2] * 120)
            let line = flags.contains("line")
            let under = {
                topWindow(at: CGEvent(source: nil)?.location ?? .zero)?[kCGWindowNumber as String] as? CGWindowID
            }  // a floating window of another app counts
            guard inside == nil, under() == me else {
                return log("do: pan refused: the pointer is in a tile or not over the canvas")
            }
            var k = 0
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
            timer.schedule(deadline: .now(), repeating: .nanoseconds(8_333_333), leeway: .nanoseconds(0))
            timer.setEventHandler {
                if k % 30 == 29, under() != me {
                    timer.cancel()
                    return log("do: pan stopped after \(k) events: the pointer left the canvas")
                }
                guard
                    let e = CGEvent(
                        scrollWheelEvent2Source: nil, units: line ? .line : .pixel, wheelCount: 2, wheel1: Int32(n[1]),
                        wheel2: Int32(n[0]), wheel3: 0)
                else { return }
                if !line {
                    e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                    e.setIntegerValueField(
                        .scrollWheelEventScrollPhase, value: k == 0 && !flags.contains("mid") ? 1 : k >= total ? 4 : 2)
                }
                if flags.contains("cmd") { e.flags = .maskCommand }
                e.post(tap: .cghidEventTap)
                k += 1
                if k > total {
                    timer.cancel()
                    log("do: pan done, \(k) events")
                }
            }
            timer.resume()
            log("do: pan \(a.joined(separator: " ")) on the canvas")
        }

        /// do=pinch <factor> (H6): the zoom your pinch gives, in 36 steps over 0.3 s about the test tile
        /// (else the view's middle), then the fingers lift.
        func testPinch(_ f: Double?) {
            guard let f, f > 0, inside == nil, modal == nil else {
                return log("do: pinch refused: pinch <factor>, no tile with the pointer, no modal")
            }
            let p =
                testTile.map { cam.toView($0.layer.frame) }.map { CGPoint(x: $0.midX, y: $0.midY) }
                ?? CGPoint(x: bounds.midX, y: bounds.midY)
            let step = CGFloat(pow(f, 1.0 / 36))
            held = true
            rawL = nil
            for i in 0..<36 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) / 120) {
                    self.steer(CACurrentMediaTime()) { self.bandZoom(&$0, about: p, by: step) }
                    if i == 35 {
                        self.pinchEnded(p)
                        log(
                            "do: pinch done, zoom \(Int(((self.steering?.to ?? self.fly?.to ?? self.cam).scale) * 100))%"
                        )
                    }
                }
            }
            log("do: pinch \(f)")
        }

        /// do=menuitem <id>: the main menu's item with that id (Copy.keys), as a click on it: validated
        /// first. Close Window only for the test window.
        func testMenuItem(_ id: String) {
            func find(_ m: NSMenu?) -> NSMenuItem? {
                for i in m?.items ?? [] {
                    if i.representedObject as? String == id { return i }
                    if let s = find(i.submenu) { return s }
                }
                return nil
            }
            guard let i = find(NSApp.mainMenu), let act = i.action else {
                return log("do: menuitem \(id) refused: no item with an action")
            }
            if ["closeWindow", "moveOut"].contains(id),
                chosen.contains(where: { $0 <= hookAfter }) || (chosen.isEmpty && (focus == nil || focus !== testTile))
            {
                return log("do: menuitem \(id) refused: the window with the keyboard is not the test window")
            }
            i.menu?.update()
            guard i.isEnabled else { return log("do: menuitem \(id) refused: not enabled now") }
            log("do: menuitem \(id), \(i.title)")
            NSApp.sendAction(act, to: i.target, from: i)
        }

        /// do=fingers <n> <moving> | tap4 (H7): what the trackpad's thread does with that many fingers, by
        /// the same rule (fingersLeave, isTap4).
        func testFingers(_ a: [String]) {
            if a.first == "tap4" {
                let tap = isTap4(most: 4, moved: 0.01, held: 0.2)
                log("do: fingers tap4: \(tap ? "a tap, all windows" : "no tap")")
                if tap { onTap4?() }
                return
            }
            guard a.count == 2, let n = Int32(a[0]), let m = Int32(a[1]), m <= n else {
                return log("do: fingers refused: fingers <n> <moving> | tap4")
            }
            let leave = fingersLeave(m)
            log("do: fingers \(n) moving \(m): \(leave ? "leave" : "stay")")
            if leave { onFingers?(m) }
        }

        /// do=hand <dx> <dy> <steps>: a hand, not a jump: every 8 ms one move of (dx, dy) from where the
        /// pointer is then, so a jump this app makes (warp) carries on under it as under a real hand. One
        /// row at the end: how often the pointer changed between tile and canvas (flips), the largest step
        /// of the pointer you see (the drawn one in a tile, the real one on the canvas) beyond the hand's
        /// own step, at a flip and elsewhere, and the steps that moved nothing (a hold). Starts in the test
        /// tile or within 60 points of it; the path must end on the canvas window. Moves only, no press.
        /// do=stroke <points a second, x> <y> <seconds> [title|corner|empty]: a steady hand from its own
        /// thread, 125 moves a second as a mouse sends: in the tile, or with its title, its corner or the
        /// empty canvas held. The "steps:" row says how even the steps you see were.
        func testStroke(_ vx: Double, _ vy: Double, _ secs: Double, _ hold: String?) {
            guard secs <= 3, let t = testTile, let w = window, let cg = CGEvent(source: nil)?.location else {
                return log("do: stroke refused: no test window")
            }
            let r = screenRect(t)
            let p0 =
                hold == nil
                ? cg
                : hold == "empty"
                    ? namedSpot("empty").map { cgPoint($0) } ?? cg
                    : hold == "title"
                        ? CGPoint(x: r.minX + 60, y: r.minY - CanvasView.header * 0.5)
                        : CGPoint(x: r.maxX - 3, y: r.maxY - 3)
            let end = CGPoint(x: p0.x + vx * secs, y: p0.y + vy * secs)
            guard
                hold == nil
                    ? inside === t && place(t)?.insetBy(dx: 20, dy: 20).contains(end) == true
                    : inside == nil && flipY(w.frame).insetBy(dx: 40, dy: 40).contains(end)
            else { return log("do: stroke refused: the pointer or the path is at the wrong place") }
            steps = Steps()
            Thread.detachNewThread {
                func post(_ k: CGEventType, _ p: CGPoint) {
                    let e = CGEvent(mouseEventSource: nil, mouseType: k, mouseCursorPosition: p, mouseButton: .left)
                    if hold == "empty" { e?.flags = .maskAlternate }
                    e?.post(tap: .cghidEventTap)
                }  // an Option-drag moves the view
                if hold != nil {
                    post(.mouseMoved, p0)
                    usleep(60_000)
                    post(.leftMouseDown, p0)
                    usleep(60_000)
                }
                let t0 = CACurrentMediaTime()
                var n = 1.0
                while CACurrentMediaTime() - t0 < secs {
                    let wait = t0 + n * 0.008 - CACurrentMediaTime()
                    if wait > 0 { usleep(UInt32(wait * 1e6)) }
                    let s = CACurrentMediaTime() - t0
                    n += 1
                    post(hold == nil ? .mouseMoved : .leftMouseDragged, CGPoint(x: p0.x + vx * s, y: p0.y + vy * s))
                }
                if hold != nil { post(.leftMouseUp, end) }
                DispatchQueue.main.async { log(steps.row(hypot(vx, vy))) }
            }
        }
        func testHand(_ a: [String]) {
            guard a.count == 3 || (a.count == 4 && a[3] == "past"), let dx = Double(a[0]), let dy = Double(a[1]),
                let n = Int(a[2]), (1...600).contains(n), let t = testTile, let w = window
            else { return log("do: hand refused: hand <dx> <dy> <steps up to 600> [past], with a test window") }
            // The path may run past the canvas, where the screen's edge must stop the pointer you see.
            let past = a.count == 4
            func seen() -> CGPoint? {  // where you see the pointer, in screen points
                guard let p = CGEvent(source: nil)?.location else { return nil }
                guard inside === t, let r = place(t) else { return p }
                return cgPoint(hand?.seen ?? handMap(t, r).onGlass(drawn(p, t, r)))
            }
            guard let h = HIDMoves() else { return log("do: hand refused: no HID system") }
            let canvas = flipY(w.frame)
            let d = hypot(dx, dy)
            guard let s0 = seen(), screenRect(t).insetBy(dx: -60, dy: -60).contains(s0),
                past || canvas.contains(CGPoint(x: s0.x + dx * Double(n), y: s0.y + dy * Double(n))), modal == nil
            else {
                return log("do: hand refused: the pointer is not at the test window, or the path leaves the canvas")
            }
            var i = 0
            var flips = 0
            var atFlip = 0.0
            var between = 0.0
            var stalls = 0
            var run = 0
            var longest = 0
            var before = s0
            var wasIn = inside === t
            func step() {
                if i > 0, let now = seen() {
                    let isIn = inside === t
                    let moved = hypot(now.x - before.x, now.y - before.y)
                    if isIn != wasIn {
                        flips += 1
                        atFlip = max(atFlip, abs(moved - d))
                        run = 0
                    } else if moved < d * 0.25 {
                        stalls += 1
                        run += 1
                        longest = max(longest, run)
                    } else {
                        between = max(between, abs(moved - d))
                        run = 0
                    }
                    before = now
                    wasIn = isIn
                }
                guard i < n, testTile === t, let p = CGEvent(source: nil)?.location,
                    !hotCorner(CGPoint(x: p.x + dx, y: p.y + dy))
                else {
                    return log(
                        String(
                            format:
                                "do: hand %g,%g x %d: flips %d, worst step at a flip %.1f pt, worst step else %.1f pt, stalled steps %d (longest %d ms), ends %@",
                            dx, dy, i, flips, atFlip, between, stalls, longest * 8,
                            inside === t ? "in the window" : "on the canvas")
                            + (seen().map {
                                " seen at \(Int($0.x)),\(Int($0.y)) of \(Int(canvas.maxX)),\(Int(canvas.maxY))"
                            } ?? ""))
                }
                i += 1
                h.move(Int32(dx), Int32(dy))  // as a mouse moves, so a window's pace counts too (Hand.swift)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { step() }
            }
            step()
        }

        /// The app's own menus as they open and close: a menu left open takes the next click.
        func hookMenus() {
            for (n, w) in [
                (NSMenu.didBeginTrackingNotification, "open"), (NSMenu.didEndTrackingNotification, "closed"),
            ] {
                NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { _ in
                    log("menu: tracking \(w), \(NSApp.isActive ? "this app" : "another app") in front")
                }
            }
        }

        /// Points by which a menu of Chrome's goes past the window's place: past your screen's edge, in focus mode.
        func popout(_ t: Tile?) -> Int {
            guard let t, let r = place(t) else { return 0 }
            var most: CGFloat = 0
            for m in popups where m.layer == 101 {
                most = [
                    most, m.frame.maxX - r.maxX, m.frame.maxY - r.maxY, r.minX - m.frame.minX, r.minY - m.frame.minY,
                ].max()!
            }
            return Int(most)
        }
        /// do=probe: one row of state for the run script. What is wrong with the stacks on the screen now:
        /// cards of an open one that lie over each other (titles counted in) or past the view; windows that
        /// a test window's closed stack reaches, the top card itself left out.
        func stackFaults() -> Int {
            let box = { (t: Tile, head: Bool) -> CGRect in
                var r = self.cam.toView(t.layer.frame)
                if head { r.size.height += CanvasView.header }
                return r.insetBy(dx: 1, dy: 1)
            }
            if let f = fan {
                let r = f.pile.compactMap { tiles[$0] }.map { box($0, true) }
                return r.enumerated().reduce(0) { n, a in
                    n + (bounds.contains(a.element) ? 0 : 1)
                        + r[(a.offset + 1)...].filter { $0.intersects(a.element) }.count
                }
            }
            return piles.compactMap { p in p.compactMap { tiles[$0] } }.filter { ($0.first?.id ?? 0) > hookAfter }
                .reduce(0) { n, c in
                    let top = box(c[0], false)
                    let reach = c.dropFirst().prefix(3).map { box($0, false) }
                    return n
                        + tiles.values.filter { t in
                            !c.contains { $0 === t } && !isUnder(t) && t.window != nil && !box(t, true).intersects(top)
                                && reach.contains { $0.intersects(box(t, true)) }
                        }.count
                }
        }
        func testProbe() {
            let t = testTile
            let id = { (x: Tile?) in x.map { "\($0.id)" } ?? "nil" }
            let num = { (v: CGFloat) in String(format: "%.3f", v) }
            Tile.lock.lock()
            let got = t?.got ?? 0
            Tile.lock.unlock()
            let want = t.map { max(64, Int($0.size.width * 2 * $0.lod.res)) } ?? 0
            let s = t.map(screenRect)
            let q = CGEvent(source: nil)?.location ?? .zero
            let own = ordered.filter { $0.id > hookAfter }.map { "\($0.number)" }.joined(separator: ",")
            var row =
                "probe: inside=\(id(inside)) away=\(id(away)) resume=\(id(hold.spot == nil ? nil : away)) focus=\(id(focus)) test=\(id(t)) num=\(t.map { "\($0.number)" } ?? "-") own=\(own.isEmpty ? "-" : own) tiles=\(tiles.count) alive=\(Tile.alive) mem=\(footprintMB())"
            let hidden = mapOff
            mapOff = 0
            row += " scale=\(num(cam.scale)) offset=\(Int(cam.offset.x)),\(Int(cam.offset.y))"
            row +=
                " toolbar=\(num(toolbar?.alphaValue ?? -1)) map=\(num(map?.alphaValue ?? -1)) mapopen=\(num(mapPart))"
            row += " mapoff=\(num(hidden)) mapname=\(mapTile.map { String($0.id) } ?? "nil")"
            let landed: String? = hand.map { h in
                let s = h.landed.sorted()
                h.landed = []
                return s.isEmpty ? "none" : "\(s.count),\(num(CGFloat(s[s.count / 2]))),\(num(CGFloat(s.last!)))"
            }
            row += " land=\(landed ?? "nil")"
            row +=
                " view=\(s.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width)),\(Int($0.height))" } ?? "-") size=\(t.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "-")"
            row +=
                " frame=\(t.map { "\(Int($0.layer.bounds.width))x\(Int($0.layer.bounds.height))" } ?? "-") zoom=\(num(t?.zoom ?? 0)) corner=\(num((t?.layer.cornerRadius ?? 0) * cam.scale)) got=\(got) want=\(want) px=\(t.map { "\($0.px.w)x\($0.px.h)" } ?? "-") sizing=\(t?.sizing != nil)"
            row +=
                " fps=\(t?.lod.fps ?? 0) wide=\(t?.wide ?? false) reach=\(t?.reach != nil) spill=\(!spill.isHidden) popups=\(popups.count) menus=\(popups.filter { $0.layer == 101 }.count) popout=\(popout(t))"
            row +=
                " centre=\(num(CGFloat(t?.focusMark.opacity ?? -1))) halo=\(haloed.map { "\($0.id)" } ?? "nil") paused=\(t?.paused?.rawValue ?? "nil") note=\(t?.note?.replacingOccurrences(of: " ", with: "_") ?? "nil") press=\(resizing != nil ? "corner" : drag != nil ? "tile" : onMap ? "map" : "none") held=\(Tile.held) stale=\(tiles.values.filter { $0.paused == .stale }.count) mini=\(mini.map { "\($0.tile.id):\($0.tile.rate)" } ?? "nil") minibox=\(mini.map { [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height].map { String(Int($0)) }.joined(separator: ",") } ?? "nil") link=\(linkBoard.string(forType: .string)?.replacingOccurrences(of: "\n", with: ",") ?? "nil") picks=\(chosen.count) marks=\(tiles.values.filter { $0.mark != nil }.count)"
            row +=
                " play=\(playBar.map { b in "\([b.frame.minX, b.frame.minY, b.frame.width, b.frame.height].map { String(Int($0)) }.joined(separator: ","))" } ?? "nil") playopen=\(num(playBar?.part ?? 0)) playon=\(playBar?.track.on ?? false) playtile=\(playBar?.track.tile.map { "\($0)" } ?? "nil") playalpha=\(num(playBar?.alphaValue ?? -1)) dropping=\(dropping) eq=\(playBar.map { "\($0.eq.drawn)" } ?? "nil") eqlook=\(playBar.map { "\($0.eq.look.rawValue)/\($0.eq.smallLook.rawValue)" } ?? "nil") loud=\(num(CGFloat(playBar?.eq.loudest ?? 0))) playname=\((playBar?.track.title ?? "nil").replacingOccurrences(of: " ", with: "_")) playby=\((playBar?.track.by ?? "nil").replacingOccurrences(of: " ", with: "_")) cover=\(playBar?.track.tile.flatMap { tiles[$0]?.song?.cover } != nil)"
            row +=
                " rows=\(playBar?.rows.count ?? 0) rowname=\((playBar?.rows.first?.track.title ?? "nil").replacingOccurrences(of: " ", with: "_")) rowon=\(playBar?.rows.first?.track.on ?? false) artof=\((playBar?.track.tile.flatMap { tiles[$0]?.artOf } ?? "nil").replacingOccurrences(of: " ", with: "_")) songat=\(num(playBar.flatMap { songSpots[$0.track.key]?.part(CACurrentMediaTime()) } ?? -1)) fan=\(fan?.pile.count ?? 0) outcard=\(outMarks.first { $0.expect > hookAfter }.map { "\(Int($0.card.width))x\(Int($0.card.height))" } ?? "nil")"
            row +=
                " shade=\(num(shade.superlayer == nil || shade.isHidden ? 0 : CGFloat(shade.opacity))) handle=\(t?.opener.map { $0.isHidden ? 0 : Int($0.bounds.width) } ?? 0) stackbad=\(stackFaults()) owns=\(tiles.values.filter { $0.id > hookAfter }.sorted { $0.id < $1.id }.map { num(ownZoom($0)) }.joined(separator: ","))"
            row +=
                " shelf=\(widgets.map { v in [v.frame.minX, v.frame.minY, v.frame.width, v.frame.height].map { String(Int($0.rounded())) }.joined(separator: ",") }.joined(separator: "/"))"
            row +=
                " full=\(full.map { "\($0.id)" } ?? "nil") head=\(headUp) clockturns=\(clockTurns) seen=\(Int(seenAt.x)),\(Int(seenAt.y))"
            // The window's real frame and the stage part its picture shows, each from its place's top
            // left (0,0 = at its place), with its size.
            let real = t.flatMap { w in
                ((CGWindowListCopyWindowInfo([.optionIncludingWindow], w.id) as? [[String: Any]])?.first).flatMap(
                    wsFrame)
            }
            let at = t.flatMap(place)
            let off = { (f: CGRect?) in
                f.flatMap { f in
                    at.map { "\(Int(f.minX - $0.minX)),\(Int(f.minY - $0.minY)),\(Int(f.width))x\(Int(f.height))" }
                } ?? "-"
            }  // and its size: Chrome may change its own.
            row += " wshift=\(off(real)) pshift=\(off(t?.region))"
            row +=
                " modal=\(modal.map { "\($0.kind)" } ?? "nil") space=\(window?.isOnActiveSpace == true) fs=\(window?.styleMask.contains(.fullScreen) == true) front=\(NSWorkspace.shared.frontmostApplication?.localizedName?.replacingOccurrences(of: " ", with: "_") ?? "none")"
            row +=
                " pointer=\(Int(q.x)),\(Int(q.y)) onstage=\(stageBounds.contains(q)) tiles=\(tiles.count) places=\(places.count) shared=\(tiles.values.filter { $0.paused == .shared }.count) barover=\(inside.map { t in [toolbar, map, focusBar].contains { $0.map { $0.alphaValue > 0 && cam.toView(spillOf === t ? t.layer.frame.union(spill.frame) : t.layer.frame).intersects($0.frame) } ?? false } } ?? false) clock=\(timeClock.layer.opacity) toast=\(toast != nil) coach=\(coach.map { !$0.isHidden && $0.alphaValue > 0 } ?? false)"
            let others = NSApp.windows.filter { $0 !== window && $0.isVisible && $0.styleMask.contains(.titled) }
            let top = mainTop()  // Settings, an alert
            let line = { (l: CALayer?) -> String in  // a border: colour/strength/points on the screen
                guard let l, l.superlayer != nil, !l.isHidden, l.opacity > 0,
                    let c = l.borderColor.flatMap({ NSColor(cgColor: $0)?.usingColorSpace(.sRGB) })
                else { return "none" }
                let v = [c.redComponent, c.greenComponent, c.blueComponent].map {
                    String(format: "%02x", Int(($0 * 255).rounded()))
                }.joined()
                return "\(v)/\(num(c.alphaComponent))/\(num(l.borderWidth * self.cam.scale))"
            }
            row += " ring=\(line(ring)) edge=\(line(t?.layer)) mark=\(line(t?.mark))"
            if let b = t.flatMap({ mapBlocks[$0.id] }) {
                let r = mapRing.frame
                let f = b.frame
                row +=
                    " mapring=\(String(format: "%.1f/%.1f/%.1f/%.1f", f.minX - r.minX, r.maxX - f.maxX, f.minY - r.minY, r.maxY - f.maxY)) mapline=\(String(format: "%.1f", b.borderWidth))"
            }  // The map ring's gap to the block on each side.
            row +=
                " windows=\(others.count) wframe=\(others.first.map { "\(Int($0.frame.minX)),\(Int(top - $0.frame.maxY)),\(Int($0.frame.width)),\(Int($0.frame.height))" } ?? "-")"
            // last, it has spaces: the test window's page title (e2e-page.html counts clicks and keys
            // there)
            row += " title=\(t?.tabTitle ?? t?.window?.title ?? "")"
            log(row)
        }
    }

    // MARK: the request files (settings
    // request, film.request, shot.request) and the do= commands, with the demos only they start.
    extension CanvasView {
        /// The `do=` lines of settings.request, for checks by picture: each logs one "do:" row (and the
        /// action its own row, as by hand). The case labels below and their comments are the list
        func run(_ cmd: String) {
            let p = cmd.split(separator: " ").map(String.init)
            let t = p.count > 1 ? Int(p[1]).flatMap { n in ordered.first { $0.number == n } } : nil
            let refuse = { (why: String) in log("do: \(cmd) refused: \(why)") }
            // the text after the command, spaces kept
            let rest = p.isEmpty ? "" : cmd.dropFirst(p[0].count).trimmingCharacters(in: .whitespaces)
            switch p.first ?? "" {
            case "url": testURL(rest)
            case "scroll":
                let n = rest.split(separator: " ").compactMap { Double($0) }
                guard n.count == 3 else { return refuse("scroll <dx> <dy> <seconds>") }
                testScroll(dx: Int(n[0]), dy: Int(n[1]), seconds: n[2])
            case "native": testNative(rest == "on")
            case "meter": testMeter(rest == "on")
            // do=click <u> <v>: a click into the test window at that point (0...1 from its top left),
            // as your click on the tile
            case "click":
                let n = rest.split(separator: " ").compactMap { Double($0) }
                guard let t = testTile, n.count == 2 else { return refuse("click <u> <v>, with a test window") }
                let right = rest.hasSuffix("right")
                goIn(t, u: n[0], v: n[1], click: !right)
                log("do: click\(right ? " right" : "") window \(t.id) at \(n[0]),\(n[1])")
                if right, let r = place(t) {  // a right click there: Chrome's context menu (do=click <u> <v> right)
                    let p = CGPoint(x: r.minX + n[0] * r.width, y: r.minY + n[1] * r.height)
                    for (i, type) in [CGEventType.rightMouseDown, .rightMouseUp].enumerated() {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35 + Double(i) * 0.04) {
                            if self.inside === t {
                                CGEvent(
                                    mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .right)?
                                    .post(tap: .cghidEventTap)
                            }
                        }
                    }
                }
            // do=menukey <code>: one key press to an open Chrome menu of the test window (do=key needs
            // the window itself focused, a menu has the keys then)
            case "menukey":
                guard let t = testTile, inside === t, !popups.isEmpty, let pid = t.pid, let code = Int(rest) else {
                    return refuse("menukey <code>: in the test window, with its menu open")
                }
                for down in [true, false] {
                    CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)?.postToPid(pid)
                }
                log("do: menukey \(code) to window \(t.id)")
            // the pointer into the test window at its middle, as a move onto it does at 100%, with no
            // click in the page
            case "in":
                guard let t = testTile else { return refuse("in: no window that do=open made") }
                // in at the landing, as a hand: before it the window may be off your screen, and
                // the pointer was pulled to its edge or went out
                glide(to: tileView(t))
                func land() {
                    if fly != nil { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: land) }
                    goIn(t, u: 0.5, v: 0.6, click: false, fly: false)
                    log("do: in, window \(t.id)")
                }
                land()
            case "go":
                guard let t, (1...9).contains(t.number), t.staged else {
                    return refuse("go <jump number 1 to 9 of a window on the stage>")
                }
                hotKey(10 + t.number)
                log(
                    "do: go \(t.number), window \(t.id), flight \(fly.map { $0.long ? ($0.arc != 0 ? "long, arc" : "long") : "short" } ?? "none")"
                )
            case "open":  // a real Chrome window at the middle of the view, as Command-N does: a test's own window
                // Once: a second open kept the first test window out of do=close.
                if hookAfter == .max { hookAfter = max(lastMaxID, tiles.keys.max() ?? 0) }
                openWindow(profile: nil, incognito: rest == "incognito", at: CGPoint(x: bounds.midX, y: bounds.midY))
                log("do: open, a new Chrome \(rest == "incognito" ? "incognito " : "")window at the middle of the view")
            case "openbrowser":
                let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
                guard let bid = parts.first, !bid.isEmpty else {
                    return refuse("openbrowser <bundleID> [private]")
                }
                let priv = parts.count > 1 && parts[1].lowercased() == "private"
                if hookAfter == .max { hookAfter = max(lastMaxID, tiles.keys.max() ?? 0) }
                openWindow(
                    browserID: bid, profile: nil, incognito: priv,
                    at: CGPoint(x: bounds.midX, y: bounds.midY))
                log("do: openbrowser \(bid) \(priv ? "private" : "normal")")
            case "launcher":
                let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
                let sub = parts.first ?? "open"
                let arg = parts.count > 1 ? parts[1] : ""
                switch sub {
                case "close":
                    closeNewWindowPopover(animated: false)
                case "select":
                    newWindowPopover?.selectBrowser(arg)
                case "query":
                    newWindowPopover?.setQuery(arg)
                case "frame":
                    break
                default:
                    askNewWindow(at: CGPoint(x: bounds.midX, y: bounds.midY), fromBar: true)
                }
                let f = newWindowPopover?.frame ?? .zero
                log(
                    "launcher: open=\(newWindowPopover != nil) browser=\(newWindowPopover?.selectedBrowserID ?? "-") frame=(\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height))) maxY=\(Int(f.maxY)) minY=\(Int(f.minY))"
                )
            case "focusbrowser":
                let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
                guard let bid = parts.first, !bid.isEmpty else {
                    return refuse("focusbrowser <bundleID> [private|normal]")
                }
                let wantPriv: Bool? =
                    parts.count > 1
                    ? (parts[1].lowercased() == "private" ? true : (parts[1].lowercased() == "normal" ? false : nil))
                    : nil
                let matches = tiles.values.filter { t in
                    t.staged && t.app?.bundleIdentifier == bid && (wantPriv == nil || t.incognito == wantPriv)
                }
                guard let t = matches.sorted(by: { $0.id > $1.id }).first else {
                    return refuse("focusbrowser: no staged tile for \(bid) \(parts.count > 1 ? parts[1] : "any")")
                }
                leaveTile()
                jump(to: t)
                log(
                    "do: focusbrowser \(bid) id=\(t.id) priv=\(t.incognito) size=\(Int(t.size.width))x\(Int(t.size.height)) title=\(t.tabTitle ?? "")"
                )
            case "focusmode":
                guard let t = focus ?? testTile else { return refuse("focusmode: no tile") }
                if rest == "on", !fills(t) {
                    focusWindow(t)
                } else if rest == "off", fills(t) {
                    focusWindow(t)
                } else if rest.isEmpty {
                    focusWindow(t)
                }
                log(
                    "do: focusmode \(rest.isEmpty ? "toggle" : rest) id=\(t.id) full=\(fills(t)) size=\(Int(t.size.width))x\(Int(t.size.height))"
                )
            case "overview":
                overview()
                log("do: overview tiles=\(tiles.count)")
            case "stackids":
                let ids = rest.split(separator: " ").compactMap { CGWindowID($0) }
                let picked = ids.compactMap { tiles[$0] }
                guard picked.count >= 2 else { return refuse("stackids <id1> <id2> ...") }
                stack(Array(picked.dropFirst()), onto: picked[0])
                log("do: stackids \(picked.map(\.id))")
            case "fanid":
                guard let id = CGWindowID(rest), let t = tiles[id] else { return refuse("fanid <id>") }
                fanOut(t)
                log("do: fanid \(id)")
            case "diagtabs":
                let snapTiles = tiles.values.filter(\.staged).sorted(by: { $0.id < $1.id }).map { t in
                    (
                        t.id, t.app?.bundleIdentifier ?? chromeID, t.appName ?? "?", t.pid, t.ax,
                        t.tabTitle ?? "", t.incognito, t.media, t.size
                    )
                }
                let audioIDs = BrowserRegistry.shared.audioBundlePrefixes(
                    for: Set(snapTiles.map(\.1)).union(BrowserRegistry.shared.enabledBundleIDs))
                axQueue.async {
                    let audio = chromeAudioState(audioIDs)
                    for item in snapTiles {
                        guard let pid = item.3 else { continue }
                        let tabs = BrowserRegistry.shared.tabs(
                            for: item.0, windowTitle: item.5, ax: item.4, pid: pid, bundleID: item.1)
                        let stripFound = item.4.map { findTabStrip($0) != nil } ?? false
                        let ca = item.4.map { chromeWindowAudio($0, title: item.5) } ?? (false, false, nil)
                        log(
                            "diagtabs: \(item.2) id=\(item.0) priv=\(item.6) strip=\(stripFound) tabs=\(tabs.count) media=\(item.7) chromeAudio=(\(ca.0),\(ca.1)) out=\(audio.outputBundles.sorted().joined(separator: ",")) size=\(Int(item.8.width))x\(Int(item.8.height))"
                        )
                    }
                    log("diagtabs: done (\(snapTiles.count) staged tiles)")
                }
            case "diagax":
                let target = CGWindowID(rest).flatMap { tiles[$0] } ?? focus ?? testTile
                guard let t = target, let ax = t.ax else { return refuse("diagax [id]") }
                let tid = t.id
                let name = t.appName ?? "?"
                axQueue.async {
                    var q: [AXUIElement] = [ax]
                    var seen = 0
                    var hits: [String] = []
                    let needles = ["mute", "audio", "sound", "play", "pause", "speaker", "tab"]
                    while !q.isEmpty, seen < 250 {
                        let el = q.removeFirst()
                        seen += 1
                        let v = axValues(
                            el,
                            [
                                kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute,
                                "AXIdentifier", kAXChildrenAttribute,
                            ])
                        let role = v[0] as? String ?? ""
                        if role == "AXWebArea" || role == "AXMenuBar" || role == "AXMenu" { continue }
                        let title = v[1] as? String ?? ""
                        let desc = v[2] as? String ?? ""
                        let help = v[3] as? String ?? ""
                        let ident = v[4] as? String ?? ""
                        let joined = "\(title) \(desc) \(help) \(ident)".lowercased()
                        if [kAXButtonRole, kAXRadioButtonRole, kAXStaticTextRole].contains(role),
                            needles.contains(where: joined.contains)
                        {
                            hits.append(
                                "[\(role) t=\"\(title.prefix(40))\" d=\"\(desc.prefix(40))\" h=\"\(help.prefix(40))\" id=\"\(ident.prefix(40))\"]"
                            )
                        }
                        if let kids = v[5] as? [AXUIElement] { q.append(contentsOf: kids) }
                    }
                    let page = pageIn(ax)
                    let keyState = page.flatMap { keysIn($0)[1] }.flatMap(keyPlays).map { "\($0)" } ?? "nil"
                    log(
                        "diagax: \(name) id=\(tid) seen=\(seen) page=\(page != nil) keyPlays=\(keyState) hits=\(hits.count)"
                    )
                    for h in hits.prefix(20) { log("diagax:   \(h)") }
                }
            case "toolbar":
                let place = rest.lowercased() == "left" ? "Left" : "Top"
                Settings.shared.set("toolbarPlace", place)
                log("do: toolbar \(place)")
            case "zen":
                let want = rest.lowercased() == "on" ? true : (rest.lowercased() == "off" ? false : !zenMode)
                setZen(want)
                log("do: zen \(want ? "on" : "off")")
            case "playbar":
                switch rest.lowercased() {
                case "toggle":
                    guard let pb = playBar else { return refuse("playbar toggle: no PlayBar") }
                    let was = pb.track.on
                    playPause(pb.track)
                    log("playbar: toggled \(pb.track.title) was=\(was) -> want=\(!was)")
                default:
                    if let pb = playBar {
                        log(
                            "playbar: visible=\(!pb.isHidden && pb.alphaValue > 0.01) title=\"\(pb.track.title)\" by=\"\(pb.track.by)\" on=\(pb.track.on) tile=\(pb.track.tile ?? 0) eqQuiet=\(pb.eq.quiet) mediaOn=\(mediaOn) npTile=\(nowPlayingTileID ?? 0) npOn=\(nowPlayingOn)"
                        )
                    } else {
                        log(
                            "playbar: visible=false eqQuiet=true mediaOn=\(mediaOn) npTile=\(nowPlayingTileID ?? 0) npOn=\(nowPlayingOn)"
                        )
                    }
                }
            case "mini":
                if let m = mini {
                    log(
                        "mini: visible=\(!m.isHidden && m.alphaValue > 0.01) isPip=\(m.tile === pip) tile=\(m.tile.id) size=\(Int(m.frame.width))x\(Int(m.frame.height))"
                    )
                } else {
                    log("mini: visible=false pip=\(pip?.id ?? 0)")
                }
            case "hoverid":
                guard let id = CGWindowID(rest), let t = tiles[id] else { return refuse("hoverid <id>") }
                hover(t)
                layoutLabel(t)
                let w = Int(t.layer.bounds.width * cam.scale)
                let hasBlend = t.mono.animation(forKey: "blend") != nil
                log(
                    "hoverid: id=\(id) W=\(w) monoHidden=\(t.mono.isHidden) blendAnim=\(hasBlend) labelX=\(Int(t.label.position.x))"
                )
            case "lids":
                let mainFrame = window?.screen?.frame ?? NSScreen.main?.frame ?? .zero
                let bad = lids.filter { CanvasView.lidOverlapsMain($0.value.frame, mainFrame: mainFrame) }.map(\.key)
                log("lids-check: count=\(lids.count) overlapsMain=\(!bad.isEmpty) bad=\(bad.sorted())")
            case "panaway":
                let c = cam
                fly = nil
                steering = nil
                cam.offset = CGPoint(x: c.offset.x - 3000, y: c.offset.y)
                apply()
                settled = false
                updateLOD()
                log("do: panaway offset=(\(Int(cam.offset.x)),\(Int(cam.offset.y)))")
            case "split":
                if rest.lowercased() == "off" {
                    endSplitPair(animated: false)
                    log("do: split off")
                } else {
                    let ids = rest.split(separator: " ").compactMap { CGWindowID($0) }
                    guard ids.count == 2, ids.allSatisfy({ $0 > hookAfter && tiles[$0] != nil }) else {
                        return refuse("split <id1> <id2> | off (test windows only)")
                    }
                    choose(Set(ids))
                    focusSplitPair(.even)
                    log("do: split \(ids[0]) \(ids[1]) active=\(splitPair != nil)")
                }
            case "moveout":
                guard let id = CGWindowID(rest), id > hookAfter, let t = tiles[id] else {
                    return refuse("moveout <test id>")
                }
                moveOut([t])
                log("do: moveout \(id) movedOut=\(movedOut[id] != nil)")
            case "bringback":
                guard let id = CGWindowID(rest), id > hookAfter else {
                    return refuse("bringback <test id>")
                }
                bringBack([id])
                log("do: bringback \(id) movedOut=\(movedOut[id] != nil)")
            case "scene":
                let sp = rest.split(separator: " ", maxSplits: 1).map(String.init)
                let sub = sp.first ?? ""
                let name = sp.count > 1 ? sp[1] : "_verify_live"
                switch sub {
                case "save":
                    let s = saveScene(named: name)
                    log("do: scene save name=\(s.name) id=\(s.id) tiles=\(s.tiles.count)")
                case "restore":
                    guard let s = SceneStore.shared.scenes.first(where: { $0.name == name }) else {
                        return refuse("scene restore: not found \(name)")
                    }
                    let n = applyScene(s)
                    log("do: scene restore name=\(name) matched=\(n)")
                case "delete":
                    if let s = SceneStore.shared.scenes.first(where: { $0.name == name }) {
                        deleteScene(id: s.id)
                        log("do: scene delete name=\(name)")
                    } else {
                        log("do: scene delete name=\(name) (none)")
                    }
                default:
                    return refuse("scene save|restore|delete <name>")
                }
            case "rules":
                let plan = applySmartRules(interactive: false)
                log(
                    "do: rules stacks=\(plan.stackGroups.count) colours=\(plan.colours.count) pins=\(plan.pins.count)"
                )
            case "focusplay":
                guard
                    let btn = focusBar?.descendants.compactMap({ $0 as? Press }).first(where: {
                        $0.toolTip?.contains(Copy.Tip.nowPlaying) == true
                    })
                else { return refuse("focusplay: no play button in focusBar") }
                btn.performClick(nil)
                log("do: focusplay clicked")
            case "pipkey":
                guard let t = (focus.flatMap { $0.id > hookAfter ? $0 : nil }) ?? testTile, let pid = t.pid else {
                    return refuse("pipkey: no test window")
                }
                let after = hookAfter
                axQueue.async {
                    guard let f = chromeFocused(pid), f > after else {
                        return log("do: pipkey refused, focused window not a test window")
                    }
                    let flags: CGEventFlags =
                        rest.lowercased() == "vtabs" ? [.maskCommand, .maskShift] : [.maskCommand, .maskShift]
                    let code: CGKeyCode = rest.lowercased() == "vtabs" ? 43 : 30
                    for down in [true, false] {
                        if let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) {
                            e.flags = flags
                            e.postToPid(pid)
                        }
                    }
                    log("do: pipkey \(rest.isEmpty ? "pip" : rest) code=\(code) to window \(f)")
                }
            case "launchapp":
                let q = rest.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !q.isEmpty,
                    let url = BrowserRegistry.shared.webAppURLs().first(where: {
                        $0.deletingPathExtension().lastPathComponent.lowercased().contains(q)
                    })
                else { return refuse("launchapp: no web app matching \(rest)") }
                if hookAfter == .max { hookAfter = max(lastMaxID, tiles.keys.max() ?? 0) }
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = false
                NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, e in
                    log("do: launchapp \(url.lastPathComponent) \(e.map { "err=\($0.localizedDescription)" } ?? "ok")")
                }
            case "diagbrowsers":
                let running = BrowserRegistry.shared.installedBrowsers().filter { $0.isRunning && $0.pid != nil }
                axQueue.async {
                    for b in running {
                        guard let pid = b.pid else { continue }
                        let adapter = BrowserRegistry.shared.anyAdapter(for: b.bundleID) ?? ChromiumAdapter()
                        let fileItems = chromeMenu(pid, "File").compactMap {
                            axString($0, kAXTitleAttribute)?.trimmingCharacters(in: .whitespaces)
                        }.filter { !$0.isEmpty }.prefix(12)
                        let profItems = chromeMenu(pid, "Profiles").compactMap {
                            axString($0, kAXTitleAttribute)?.trimmingCharacters(in: .whitespaces)
                        }.filter { !$0.isEmpty }.prefix(12)
                        let matchedProfs = adapter.profiles(pid: pid).map(\.name)
                        let wins = axWindows(pid)
                        let winInfo = wins.map { w -> String in
                            let wid = axWindowID(w) ?? 0
                            let sub = axString(w, kAXSubroleAttribute) ?? "-"
                            let title = axString(w, kAXTitleAttribute) ?? ""
                            let priv = adapter.isPrivateWindow(title: title)
                            let hasSheet = axKids(w).contains { axString($0, kAXRoleAttribute) == "AXSheet" }
                            let locked = title.localizedCaseInsensitiveContains("locked")
                            return "\(wid)(\(sub),priv=\(priv),sheet=\(hasSheet),locked=\(locked),len=\(title.count))"
                        }
                        log(
                            "diag: \(b.shortName) file=\(Array(fileItems)) profMenuCount=\(profItems.count) matchedProfs=\(matchedProfs.count) wins=\(winInfo)"
                        )
                    }
                    log("diag: done (\(running.count) running browsers)")
                }
            // do=key <virtual key code>: one key press to the test window, only while it is Chrome's
            // focused window (f: 3, k: 40, Escape: 53)
            case "key":
                guard let t = testTile, let pid = t.pid, let code = Int(rest) else {
                    return refuse("key: <code>, with a test window")
                }
                // The switcher goes to another window do=open made, not only the newest; never to
                // one of yours.
                let after = hookAfter
                axQueue.async {
                    guard let f = chromeFocused(pid), f > after else {
                        return log("do: key \(code) not sent, Chrome's focused window is not one that do=open made")
                    }
                    for down in [true, false] {
                        CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)?.postToPid(pid)
                    }
                    log("do: key \(code) to window \(f)")
                }
            // the Custom Size box of the test window, as its menu line opens it: from the run loop, so
            // later requests still come in
            case "customsize":
                guard let t = testTile else { return refuse("customsize, with a test window") }
                let i = NSMenuItem()
                i.tag = Int(t.id)
                perform(#selector(customSizeItem(_:)), with: i, afterDelay: 0.05, inModes: [.common])
                log("do: customsize")
            case "reopenapp":
                log("do: reopenapp")
                reopenApp()
            case "size":  // do=size <preset 0...3>|<w>x<h>: Window Size on the focused or test window (Sizes.swift)
                guard let t = (focus.flatMap { $0.id > hookAfter ? $0 : nil }) ?? testTile else {
                    return refuse("size: no test window")
                }
                if let i = Int(rest), sizePresets.indices.contains(i) {
                    resizeWindow(t, to: sizePresets[i].size)
                } else {
                    let n = rest.split(separator: "x").compactMap { Double($0) }
                    guard n.count == 2 else { return refuse("size <0...3>|<w>x<h>") }
                    resizeWindow(t, to: CGSize(width: n[0], height: n[1]))
                }
            case "scale":  // do=scale <zoom>: the test tile's own scale, as a corner drag sets it
                guard let t = testTile, let z = Double(rest) else { return refuse("scale <zoom>, with a test window") }
                morph([t.id: (t.layer.position, CGFloat(z))])
                savePlaces()
                log("do: scale window \(t.id) to \(Int(z * 100))%")
            // only the windows that `open` made in this run (a newer window number than any before it):
            // never one of yours
            case "close":
                // do=close <id>: one window that do=open made, also in an older run (hookWindows),
                // never one of yours
                if let id = CGWindowID(rest) {
                    guard let t = tiles[id],
                        ((UserDefaults.standard.array(forKey: "hookWindows") as? [Int]) ?? []).contains(Int(id))
                    else { return refuse("close <id>: only a window that do=open made") }
                    closeWindow(t)
                    return log("do: close, window \(id) by its number")
                }
                let own = tiles.values.filter { $0.id > hookAfter }
                guard !own.isEmpty else { return refuse("close: no window that do=open made") }
                own.forEach(closeWindow)
                log("do: close, window(s) \(own.map(\.id).sorted()) that do=open made")
            // do=shot <name>: your main screen as shots/<name>.png beside the app, through this app's
            // screen permission
            case "shot":
                let name = rest.isEmpty ? "shot" : rest.filter { $0.isLetter || $0.isNumber || $0 == "-" }
                SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
                    guard let d = c?.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                        return log("do: shot: no main display")
                    }
                    let cfg = SCStreamConfiguration()
                    cfg.width = d.width * 2
                    cfg.height = d.height * 2
                    cfg.showsCursor = true
                    SCScreenshotManager.captureImage(
                        contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: cfg
                    ) { img, e in
                        guard let img else { return log("do: shot failed: \(e?.localizedDescription ?? "?")") }
                        let dir = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("shots")
                        let url = dir.appendingPathComponent(name + ".png")
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        if let w = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                            CGImageDestinationAddImage(w, img, nil)
                            CGImageDestinationFinalize(w)
                        }
                        log("do: shot, \(url.lastPathComponent)")
                    }
                }
            // do=consent: a click on Allow of macOS's screen recording prompt, only when its text names
            // Chukki. An Accessibility press is ignored by macOS, so it is a click.
            case "consent":
                guard
                    let pid = NSWorkspace.shared.runningApplications.first(where: {
                        $0.bundleIdentifier == "com.apple.UserNotificationCenter"
                    })?.processIdentifier
                else { return refuse("no system dialog process") }
                func all(_ e: AXUIElement, _ d: Int = 0) -> [AXUIElement] {
                    d > 8 ? [] : [e] + axKids(e).flatMap { all($0, d + 1) }
                }
                let els = all(AXUIElementCreateApplication(pid))
                let text = els.compactMap { axString($0, kAXValueAttribute) }.joined(separator: " ")
                guard text.contains("Chukki"), text.contains("screen") else {
                    return refuse("the dialog is not Chukki's screen prompt: \(text.prefix(120))")
                }
                guard
                    let b = els.first(where: {
                        axString($0, kAXRoleAttribute) == kAXButtonRole && axString($0, kAXTitleAttribute) == "Allow"
                    }), let f = axFrame(b)
                else { return refuse("no Allow button") }
                madeClick(at: CGPoint(x: f.midX, y: f.midY)) { true }
                log("do: consent, a click on Allow at \(Int(f.midX)),\(Int(f.midY))")
            // do=outfull on|off: the windows moved out, only those do=open made, into macOS's full
            // screen on your desktop, and out of it
            case "outfull":
                let on = rest == "on"
                let mine = movedOut.filter { $0.key > hookAfter }
                guard !mine.isEmpty, on || rest == "off" else {
                    return refuse("outfull on|off, with a test window moved out")
                }
                axQueue.async {
                    for (id, e) in mine {
                        AXUIElementSetAttributeValue(
                            e, "AXFullScreen" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
                        log("do: outfull \(rest), window \(id)")
                    }
                }
            // do=full keep|off: the test window into Chrome's full screen and kept there (stageIt's
            // order out of it is off), and off: the order is on again
            case "full":
                guard let t = testTile, let pid = t.pid, ["keep", "off"].contains(rest) else {
                    return refuse("full keep|off, with a test window")
                }
                keepFull = rest == "keep"
                let id = t.id
                let known = t.ax
                if keepFull {
                    axQueue.async {
                        if let ax = axWindow(id, pid: pid, known: known) {
                            AXUIElementSetAttributeValue(ax, "AXFullScreen" as CFString, kCFBooleanTrue)
                        }
                    }
                }
                log("do: full \(rest), window \(t.id)")
            // do=dropup: this app does not get the next left mouse-up, as when the app or the Space
            // changes in the middle of a drag.
            case "dropup":
                var m: Any?
                m = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { _ in
                    if let m { NSEvent.removeMonitor(m) }
                    log("do: dropup, one mouse-up dropped")
                    return nil
                }
                log("do: dropup, the next left mouse-up is dropped")
            // do=stopshare: as Stop sharing in the menu bar does: no stream for any tile until a click
            // on a Stale one.
            case "stopshare":
                Tile.held = true
                Tile.hold?()
                tiles.values.forEach { $0.rest() }
                log("do: stopshare, \(tiles.count) streams stopped")
            case "leave":
                leaveTile()
                log("do: leave, the pointer out of the tile, the view as it is")
            case "switcher":
                if modal?.kind == .switcher, let s = switcher {
                    s.field.stringValue = rest
                    s.filter()
                } else {
                    openSwitcher(rest)
                }
                log(
                    "do: switcher, query \"\(rest)\", \(switcher?.shown.count ?? 0) rows, row \((switcher?.pick ?? 0) + 1) picked"
                )
            case "switcher-close", "shortcuts-close":
                guard modal?.kind == (p[0] == "switcher-close" ? .switcher : .sheet) else {
                    return refuse("it is not open")
                }
                closeModal()
                log("do: \(p[0])")
            case "shortcuts":
                if modal?.kind != .sheet { openShortcuts() }
                log("do: shortcuts, the sheet shows \(Copy.keys.filter { $0.group != nil }.count) rows")
            case "state":
                guard p.count > 1, p[1] == "off" || AppState(rawValue: p[1]).map({ $0 != .ok }) == true else {
                    return refuse("state firstrun|reopen|nochrome|notinstalled|nodisplay|empty|off")
                }
                forcedState = AppState(rawValue: p[1])
                shownCard = ""
                if modal?.kind == .firstRun, forcedState != .firstRun {
                    closeModal()
                    firstRunClosed = false
                }
                if forcedState == .firstRun, modal?.kind != .firstRun { openFirstRun(asked: true) }
                checkState()
                log("do: state \(p[1]), the look only")
            case "toast":
                guard !rest.isEmpty else { return refuse("toast <text>") }
                showToast(rest)
                log("do: toast shown")
            case "coach":
                for k in ["coachDone", "coachClicked", "coachJumped"] { UserDefaults.standard.removeObject(forKey: k) }
                showCoach()
                log("do: coach, the line again\(shownState != .ok ? " (hidden under the state card)" : "")")
            case "back", "forward":
                goHistory(p[0] == "back" ? -1 : 1, viewOnly: true)
                log("do: \(p[0]), history at \(history.at + 1) of \(history.list.count)")
            case "arrange":
                guard let k = Layout.allCases.first(where: { $0.rawValue == p.dropFirst().first }) else {
                    return refuse("arrange grid, profile, around or recent")
                }
                if inside != nil { leaveTile() }
                arrange(k)
                log(
                    "do: arrange \(k.rawValue), \(ordered.count) windows, Edit menu now has \(window?.undoManager?.undoMenuItemTitle ?? "no undo")"
                )
            case "undo":
                guard let u = window?.undoManager, u.canUndo else { return refuse("nothing to undo") }
                // A moment later: an arrange in the same file is still in this run loop pass's open
                // undo group, and undo inside an open group throws.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    let title = u.undoMenuItemTitle
                    u.undo()
                    log("do: undo, \(title) done")
                }
            case "select":
                choose(
                    Set(p.dropFirst().compactMap { n in Int(n).flatMap { n in ordered.first { $0.number == n }?.id } }))
                log("do: select \(chosen.count)")
            case "colour":
                guard let t, p.count > 2,
                    let c = Tokens.tileColours.first(where: { $0.name.lowercased() == p[2].lowercased() })
                else {
                    return refuse(
                        "colour <jump number 1 to 9> <\(Tokens.tileColours.map(\.name).joined(separator: "|"))>")
                }
                setColour(t, c.name)
                log("do: colour of window \(t.id) (key \(t.number)) is \(c.name)")
            case "stack":
                let ts = p.dropFirst().compactMap { n in Int(n).flatMap { n in ordered.first { $0.number == n } } }
                guard ts.count >= 2, ts.count == p.count - 1, Set(ts.map(\.id)).count == ts.count else {
                    return refuse("stack <jump number> <jump number> [...], all different")
                }
                if inside != nil { leaveTile() }
                stack(Array(ts.dropLast()), onto: ts.last!)
                log("do: stack \(ts.map(\.id)), pile now \(pile(ts[0])?.map(\.id) ?? [])")
            case "fan":
                guard let t, pile(t) != nil, fan == nil else {
                    return refuse("fan <jump number of a tile in a pile>, no fan open")
                }
                fanOut(t)
                log("do: fan, pile of window \(t.id), \(fan?.pile.count ?? 0) cards side by side")
            case "gather":
                guard fan != nil else { return refuse("no fan open") }
                gather()
                log("do: gather")
            case "unstack":
                guard let t, pile(t) != nil else { return refuse("unstack <jump number of a tile in a pile>") }
                unstack(t)
                log(
                    "do: unstack, pile of window \(t.id), Edit menu now has \(window?.undoManager?.undoMenuItemTitle ?? "no undo")"
                )
            case "loader-demo":
                guard p.count > 1, p[1] == "ok" || p[1] == "fail" else { return refuse("loader-demo ok|fail") }
                loaderDemo(ok: p[1] == "ok")
                log("do: loader-demo \(p[1]), a placeholder and no Chrome window")
            case "ripple":
                // do=ripple 0.2,0.25: parts of the view from its top left. Films had a tile or the
                // state card over the middle.
                let f = rest.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.map {
                    CGFloat(min(max($0, 0), 1))
                }
                let s = Settings.shared
                let at =
                    f.count == 2
                    ? CGPoint(x: bounds.width * f[0], y: bounds.height * (1 - f[1]))
                    : CGPoint(x: bounds.midX, y: bounds.midY)
                poke(at: at)
                log(
                    "do: ripple at \(f.count == 2 ? "\(Int(at.x)),\(Int(at.y)) of the view" : "the middle"), \(s.bool(.ripple) && !calm && s.theme.name != "Halftone" ? "\(Tokens.Ripple.rings) rings of the mesh" : "none (ripple off or Reduce Motion)")\(s.theme.name == "Halftone" ? ", Halftone light at \(s.string(.halftoneAt))" : "")"
                )
            case "peek":  // The peek of a stack on, and off 2 s later
                guard let t, let top = pile(t)?.first, fan == nil, drag == nil, !calm else {
                    return refuse("peek <jump number of a tile in a pile>, no fan or drag, Reduce Motion off")
                }
                peekFor = top
                peek(top)
                log("do: peek, pile of window \(top.id), off in 2 s")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.peekFor === top { self.peekAt(nil) } }
            case "paused":
                guard let t, p.count > 2, p[2] == "off" || Paused(rawValue: p[2]) != nil else {
                    return refuse("paused <jump number> stale|minimized|shared|off")
                }
                t.forced = p[2] != "off"
                setPaused(t, Paused(rawValue: p[2]))
                log("do: paused window \(t.id) \(p[2]), the look only")
            case "menu":
                guard let t else { return refuse("menu <jump number 1 to 9>") }
                if inside != nil { leaveTile() }
                // after this report: the menu runs its own loop, and a shot.request of this same
                // look is taken while it shows
                demo = true
                DispatchQueue.main.async {
                    self.popMenu(t)
                    self.demo = false
                }
            // Driver hooks (WebTest.swift): real mouse and keys, the view, the trackpad's rules, the
            // menus, and one state row.
            case "mouse": testMouse(Array(p.dropFirst()))
            case "press": testPress(Array(p.dropFirst()))
            case "zoom": testZoom(Array(p.dropFirst()))
            case "pan": testPan(Array(p.dropFirst()))
            case "pinch": testPinch(Double(rest))
            case "menuitem": testMenuItem(rest)
            case "fingers": testFingers(Array(p.dropFirst()))
            case "handreal": testHandReal(Double(rest) ?? 2)
            case "holdtest": Thread.detachNewThread { testHold() }
            // do=mods <seconds> opt|cmd|ctrl|shift ...: those keys held down that long, as a hand holds
            // them
            case "mods":
                let keys: [String: (CGEventFlags, CGKeyCode)] = [
                    "cmd": (.maskCommand, 55), "opt": (.maskAlternate, 58), "ctrl": (.maskControl, 59),
                    "shift": (.maskShift, 56),
                ]
                let k = p.dropFirst(2).compactMap { keys[$0] }
                let s = p.count > 2 ? min(Double(p[1]) ?? 0, 5) : 0
                guard !k.isEmpty, s > 0 else { return log("do: mods refused") }
                let all = k.reduce(into: CGEventFlags()) { $0.formUnion($1.0) }
                let post = { (down: Bool) in
                    for m in k {
                        let e = CGEvent(keyboardEventSource: nil, virtualKey: m.1, keyDown: down)
                        e?.flags = down ? all : []
                        e?.post(tap: .cghidEventTap)
                    }
                }
                log("do: mods down")
                post(true)
                DispatchQueue.main.asyncAfter(deadline: .now() + s) {
                    post(false)
                    log("do: mods up")
                }
            case "stroke":
                if p.count > 3, let x = Double(p[1]), let y = Double(p[2]), let s = Double(p[3]) {
                    testStroke(x, y, s, p.count > 4 ? p[4] : nil)
                }
            case "hand": testHand(Array(p.dropFirst()))
            case "probe": testProbe()
            // do=readsong: the player at the foot of the test window's page, as a web app's is read
            // (Song.swift)
            case "readsong":
                guard let t = testTile, let ax = t.ax else { return refuse("no test window") }
                mediaQueue.async {
                    hooksTrace = true
                    let t0 = CACurrentMediaTime()
                    let p = playerIn(ax)
                    hooksTrace = false
                    log(
                        "readsong: title=\(p.song.title) by=\(p.song.by) cover=\(p.song.cover.map { r in [r.minX, r.minY, r.width, r.height].map { String(format: "%.3f", $0) }.joined(separator: ",") } ?? "nil") raw=\(p.slider.map { axValues($0, [kAXValueAttribute, kAXMaxValueAttribute]).map { $0.map { "\($0)".replacingOccurrences(of: " ", with: "_") } ?? "nil" }.joined(separator: "/") } ?? "nil") part=\(p.slider.flatMap(sliderSpot).map { String(format: "%.2f", $0.part($0.read)) } ?? "nil") named=\(p.name != nil) elements=\(p.asked) ms=\(Int((CACurrentMediaTime() - t0) * 1000))"
                    )
                }
            case "webapp":
                if let t = testTile {
                    hookWeb.insert(t.id)
                    log("do: window \(t.id) is read as a web app")
                }
            case "rename": if let t = testTile { rename(t) }
            default: refuse("not a known command")
            }
        }

        /// Request files, read only with --hooks or --e2e (Support.swift `hooks`), from the folder beside
        /// the app: settings.request, film.request, shot.request. Read every 0.25 s in the run loop's
        /// common modes, so a request also runs while a menu or alert of this app is open. A theme's
        /// crossfade takes 240 ms and a bitmap theme is drawn first: ask for the shot a second later.
        func readRequests() {
            let sr = outDir.appendingPathComponent("settings.request")
            if let text = try? String(contentsOf: sr, encoding: .utf8) {
                try? FileManager.default.removeItem(at: sr)
                for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) })
                where !line.isEmpty { request(line) }
            }
            // `film.request` (film, below): timed request lines, and the canvas filmed 60 times a
            // second into film/, for a check of motion frame by frame.
            let fr = outDir.appendingPathComponent("film.request")
            if let text = try? String(contentsOf: fr, encoding: .utf8) {
                try? FileManager.default.removeItem(at: fr)
                film(text)
            }
            if !demo { takeShotIfAsked() }  // a do=menu takes its own, while the menu shows
        }

        /// One line of settings.request, or of film.request at its time: `do=` acts as a hand would (run),
        /// key=value goes through the settings model.
        func request(_ line: String) {
            if line.hasPrefix("do=") { return run(line.dropFirst(3).trimmingCharacters(in: .whitespaces)) }
            let l = line.replacingOccurrences(of: " ", with: "")
            let ok: Bool
            // open=settings [appearance|canvas|shortcuts|general]: the Settings window on that pane,
            // for its picture
            if l.hasPrefix("open=settings") {
                let p = String(l.dropFirst(13)).lowercased()
                let i = SettingsWindow.paneNames.firstIndex(of: p)
                ok = p.isEmpty || i != nil
                if ok { SettingsWindow.show(pane: i) }
            } else {
                ok = Settings.shared.apply(line: line)
            }
            log("settings.request: \(line) \(ok ? "applied" : "refused")")
        }
        /// A picture of this app's own window as the screen shows it, to shot.png beside run.log; every
        /// other window of this app on the screen (Settings) to shot-1.png, shot-2.png...
        func shot() {
            guard let num = window?.windowNumber else { return }
            // no stale picture of a window that is closed now
            for n in 1...9 { try? FileManager.default.removeItem(at: outDir.appendingPathComponent("shot-\(n).png")) }
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
                let mine =
                    content?.windows.filter {
                        $0.owningApplication?.processID == getpid() && $0.windowLayer >= 0 && $0.frame.width >= 50
                            && $0.frame.height >= 50
                    } ?? []  // layer: not the stage's floor
                guard let canvas = mine.first(where: { $0.windowID == CGWindowID(num) }) else {
                    return log("shot: this app's window is not on the screen")
                }
                for (n, w) in ([canvas] + mine.filter { $0 !== canvas }).enumerated() {
                    let k = n == 0 ? 1 : 2.0
                    // the canvas at 1 pixel per point as before; small windows at 2, so their
                    // text reads
                    let name = n == 0 ? "shot.png" : "shot-\(n).png"
                    let cfg = SCStreamConfiguration()
                    cfg.width = Int(w.frame.width * k)
                    cfg.height = Int(w.frame.height * k)
                    cfg.showsCursor = false
                    SCScreenshotManager.captureImage(
                        contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg
                    ) { img, err in
                        guard let img else {
                            return log("shot: no picture of \(name), \(err?.localizedDescription ?? "?")")
                        }
                        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(
                            to: outDir.appendingPathComponent(name))
                        log(
                            "shot: \(name) written, \(img.width)x\(img.height)\(n == 0 ? "" : ", window \"\(w.title ?? "")\"")"
                        )
                    }
                }
            }
        }
        /// film.request beside run.log, for motion frame by frame. Each line: `<ms from start> <a
        /// settings.request line>`, e.g. `0 do=go 2`, run at its time through request(). From 0 until 900
        /// ms after the last line (5 s at most) the canvas window is captured 60 times a second at half its
        /// size in points and written off the main thread to film/0001.jpg... (JPEG 0.7). The app first
        /// deletes the NNNN.jpg files in film/; one row at the end: film: N pictures in T ms.
        func film(_ text: String) {
            guard !filming, let num = window?.windowNumber else {
                return log("film: refused, a film is still running or the canvas has no window")
            }
            let steps = text.split(whereSeparator: \.isNewline).compactMap { l -> (Double, String)? in
                let p = l.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
                guard p.count == 2, let ms = Double(p[0]), ms >= 0 else { return nil }
                return (ms / 1000, p[1].trimmingCharacters(in: .whitespaces))
            }
            let dir = outDir.appendingPathComponent("film")
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            where f.count == 8 && f.hasSuffix(".jpg") && f.prefix(4).allSatisfy(\.isASCII) && Int(f.prefix(4)) != nil {
                try? fm.removeItem(at: dir.appendingPathComponent(f))
            }
            let length = min(5, (steps.map(\.0).max() ?? 0) + 0.9)
            filming = true
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
                guard let w = content?.windows.first(where: { $0.windowID == CGWindowID(num) }) else {
                    DispatchQueue.main.async { self.filming = false }
                    return log("film: this app's window is not on the screen")
                }
                let filter = SCContentFilter(desktopIndependentWindow: w)
                let cfg = SCStreamConfiguration()
                let q = DispatchQueue(label: "chukki.film", qos: .userInitiated)
                cfg.width = Int(w.frame.width / 2)
                cfg.height = Int(w.frame.height / 2)
                cfg.showsCursor = false
                DispatchQueue.main.async {
                    log(
                        "film: \(steps.count) lines, \(Int(length * 1000)) ms, \(cfg.width)x\(cfg.height) to \(dir.path)"
                    )
                    for (t, line) in steps {
                        DispatchQueue.main.asyncAfter(deadline: .now() + t) { self.request(line) }
                    }
                    let t0 = CACurrentMediaTime()
                    let timer = DispatchSource.makeTimerSource(queue: q)
                    var asked = 0
                    var busy = 0
                    var written = 0
                    func finish() {  // the last captures still on their way are waited for, at most 1 s
                        if busy > 0, CACurrentMediaTime() - t0 < length + 1 {
                            return q.asyncAfter(deadline: .now() + 0.02, execute: finish)
                        }
                        let ms = (CACurrentMediaTime() - t0) * 1000
                        log(
                            String(
                                format: "film: %d pictures in %.0f ms, %.1f a second (asked 60)", written, ms,
                                Double(written) / (ms / 1000)))
                        DispatchQueue.main.async { self.filming = false }
                    }
                    timer.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(1))
                    timer.setEventHandler {
                        guard CACurrentMediaTime() - t0 < length else {
                            timer.cancel()
                            return finish()
                        }
                        // the capture cannot keep up: this sixtieth is skipped, the end row
                        // gives the real rate
                        guard busy < 3 else { return }
                        busy += 1
                        asked += 1
                        // numbered when asked, so the files are in time order
                        let url = dir.appendingPathComponent(String(format: "%04d.jpg", asked))
                        SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, _ in
                            q.async {
                                busy -= 1
                                guard let img,
                                    let d = CGImageDestinationCreateWithURL(
                                        url as CFURL, "public.jpeg" as CFString, 1, nil)
                                else { return }
                                CGImageDestinationAddImage(
                                    d, img, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
                                if CGImageDestinationFinalize(d) { written += 1 }
                            }
                        }
                    }
                    timer.resume()
                }
            }
        }
        func takeShotIfAsked() {
            let u = outDir.appendingPathComponent("shot.request")
            guard FileManager.default.fileExists(atPath: u.path) else { return }
            try? FileManager.default.removeItem(at: u)
            shot()
        }
        /// do=menu: the strip's menu at the strip for 1.5 s, then it closes. A shot.request is taken while
        /// it shows (the menu is a window of this app).
        func popMenu(_ t: Tile) {
            let m = tileMenu(t)
            let v = cam.toView(t.layer.frame)
            let p = CGPoint(x: v.minX + 40, y: v.maxY + 14)
            let shoot = Timer(timeInterval: 0.6, repeats: false) { [weak self] _ in self?.takeShotIfAsked() }
            let close = Timer(timeInterval: 1.5, repeats: false) { _ in m.cancelTracking() }
            RunLoop.main.add(shoot, forMode: .common)
            RunLoop.main.add(close, forMode: .common)  // the menu runs its own loop: .common reaches it
            m.withIcons.popUp(
                positioning: nil, at: bounds.contains(p) ? p : CGPoint(x: bounds.midX, y: bounds.midY), in: self)
            log(
                "do: menu of window \(t.id) (key \(t.number)), \(m.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: ", ")), shown 1.5 s and closed"
            )
        }
        /// do=loader-demo ok|fail. No Chrome window is asked for, opened, closed or touched. ok: the
        /// placeholder waits 2.5 s, then a fake arrival: it fades to a plain colour (180 ms), then goes.
        /// fail: the 3 s text, then at 5 s the failure path.
        func loaderDemo(ok: Bool) {
            let t = startLoader(
                at: cam.toWorld(CGPoint(x: bounds.midX, y: bounds.midY)), profile: "Demo", incognito: false, demo: true,
                fail: ok ? 2.5 : 5)
            if !ok { return DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.failLoader(t, demo: true) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                self.stopShimmer(t)
                self.dropFace(t)
                let f = CATransition()
                f.type = .fade
                f.duration = Tokens.unveil
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                t.layer.add(f, forKey: "unveil")
                t.layer.backgroundColor = Tokens.tileColours[5].color!.cgColor
                CATransaction.commit()
                self.note(t, "Demo: the window arrived")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self.loaders.removeAll { $0 === t }
                    self.vanish(t) { self.dropLayers(t) }
                    self.viewBack(t, after: Tokens.tileClose)
                    log("loader-demo: ok, the placeholder went, the view goes back")
                }
            }
        }
    }

    /// How even the pointer's steps are: per frame, its step on the stage against the steady hand's own.
    struct Steps {
        var last: (p: CGPoint, t: Double)?, rows: [(step: Double, dt: Double)] = []
        mutating func add(_ p: CGPoint) {
            let t = CACurrentMediaTime()
            if let l = last { rows.append((hypot(p.x - l.p.x, p.y - l.p.y), t - l.t)) }
            last = (p, t)
        }
        func row(_ v: Double) -> String {
            let r = rows.dropFirst(10).dropLast(5)
            let off = r.map { abs($0.step - v * $0.dt) }
            var at = 0.0
            var late = ""
            for x in rows {
                at += x.dt
                if x.dt > 0.0125 { late += " \(Int(at * 1000))+\(Int(x.dt * 1000))" }
            }  // ms from the first step, and how long
            return String(
                format: "steps: %d frames, a step of %.1f pt; off by: mean %.2f worst %.1f pt; late frames %d%@",
                r.count, v / 120, off.reduce(0, +) / Double(max(r.count, 1)), off.max() ?? 0,
                r.filter { $0.dt > 0.0125 }.count, late)
        }
    }
    var steps = Steps()
#endif

/// Hooks only: where this app's processor time goes, per thread (sample and xctrace get no stacks from a shell
/// without Developer Tools rights). Name: the thread's, else the queue it is on now.
var meterCPU: (at: Double, t: [UInt64: (String, Double)]) = (0, [:])
func threadTimes() -> [UInt64: (String, Double)] {
    var list: thread_act_array_t?
    var n: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &list, &n) == KERN_SUCCESS, let list else { return [:] }
    defer {
        vm_deallocate(
            mach_task_self_, vm_address_t(bitPattern: list), vm_size_t(Int(n) * MemoryLayout<thread_t>.stride))
    }
    var out: [UInt64: (String, Double)] = [:]
    for i in 0..<Int(n) {
        let th = list[i]
        defer { mach_port_deallocate(mach_task_self_, th) }
        var ext = thread_extended_info()
        var c = mach_msg_type_number_t(MemoryLayout<thread_extended_info>.size / MemoryLayout<integer_t>.size)
        var id = thread_identifier_info()
        var ci = mach_msg_type_number_t(MemoryLayout<thread_identifier_info>.size / MemoryLayout<integer_t>.size)
        guard
            withUnsafeMutablePointer(
                to: &ext,
                {
                    $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) {
                        thread_info(th, thread_flavor_t(THREAD_EXTENDED_INFO), $0, &c)
                    }
                }) == KERN_SUCCESS,
            withUnsafeMutablePointer(
                to: &id,
                {
                    $0.withMemoryRebound(to: integer_t.self, capacity: Int(ci)) {
                        thread_info(th, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &ci)
                    }
                }) == KERN_SUCCESS
        else { continue }
        var name = withUnsafeBytes(of: ext.pth_name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        if name.isEmpty, id.dispatch_qaddr != 0,
            let q = UnsafePointer<OpaquePointer?>(bitPattern: UInt(id.dispatch_qaddr))?.pointee
        {
            name = String(cString: __dispatch_queue_get_label(unsafeBitCast(q, to: DispatchQueue.self)))
        }
        out[id.thread_id] = (
            name.isEmpty ? "thread \(id.thread_id)" : name, Double(ext.pth_user_time + ext.pth_system_time) / 1e9
        )
    }
    return out
}
