// Every shortcut and every setting, off the screen: the key is taken, does what its name says, and does nothing
// where its menu item is grey. Each setting keeps its value, refuses garbage and is heard by the canvas.
// tests/offscreen.sh builds and runs it; it is never part of the app.
import AppKit
import Carbon.HIToolbox
import CoreAudio
import CoreMedia
import CoreVideo
import IOSurface
import ScreenCaptureKit

private let letters: [String: Int] = [
    "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
    "g": kVK_ANSI_G, "h": kVK_ANSI_H, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M,
    "n": kVK_ANSI_N,
    "o": kVK_ANSI_O, "p": kVK_ANSI_P, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
    "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "[": kVK_ANSI_LeftBracket,
    "]": kVK_ANSI_RightBracket, "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash,
    "`": kVK_ANSI_Grave, "\r": kVK_Return, "4": kVK_ANSI_4, "5": kVK_ANSI_5,
]

func renderKeys() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "shortcut:", s) }
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    // The table of hot keys and the table people read say the same.
    for command in [false, true] {
        let both = controlKey | optionKey | (command ? cmdKey : 0)
        let all = AppDelegate.hotKeyTable(both)
        for k in Copy.keys {
            if case .hotShift = k.mods, k.key.count == 1 {
                ok(
                    "\(Copy.cap(k, command: command)) \(k.title) is taken",
                    letters[k.key].map { c in all.contains { $0.0 == c && $0.1 == (both | shiftKey) } } ?? false)
                continue
            }
            guard case .hot = k.mods, k.key.count == 1 else { continue }
            ok(
                "\(Copy.cap(k, command: command)) \(k.title) is taken",
                letters[k.key].map { c in all.contains { $0.0 == c && $0.1 == both } } ?? false)
        }
        ok(
            "no two keys are the same",
            Set(all.map { "\($0.0) \($0.1)" }).count == all.count && Set(all.map(\.2)).count == all.count)
    }
    // A canvas in a window that is never shown, with the app's own delegate, so each key goes the app's whole way.
    let old = NSApp.delegate
    let d = AppDelegate()
    NSApp.delegate = d
    defer { NSApp.delegate = old }
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    v.piles = []
    v.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1117)]
    let win = CanvasWindow(contentRect: v.bounds, styleMask: .borderless, backing: .buffered, defer: true)
    win.isReleasedWhenClosed = false
    win.contentView = v
    d.window = win
    let t = (1...6).map { i in
        let t = v.add(
            id: CGWindowID(i), window: nil2(), size: CGSize(width: 1400, height: 900),
            centre: CGPoint(x: CGFloat((i - 1) % 3) * 1900, y: -CGFloat((i - 1) / 3) * 1300), appearing: false)
        t.staged = true
        v.name(t)
        return t
    }
    func land() {
        if let f = v.fly {
            v.cam = f.to
            v.fly = nil
        }
    }
    func rest() {
        v.endFull()
        v.fly = nil
        if v.fan != nil { v.gather() }
        v.fly = nil
        v.piles = []
        v.choose([])
        v.closeModal(animated: false)
        v.cam = v.allView()!
        v.hover(nil)
        v.focus = t[0]
        t[0].used = 100
    }
    func key(_ id: Int) { v.hotKey(id) }
    let o = v.ordered
    for n in 1...9 {
        rest()
        v.focus = nil
        key(10 + n)
        ok(
            "\(n) goes to window \(n)\(n > 6 ? ", there is none: nothing moves" : "")",
            n > 6 ? v.fly == nil : v.fly?.to == v.tileView(o[n - 1]))
    }
    for (id, from, to, word) in [(21, 1, 0, "left"), (22, 0, 1, "right"), (23, 3, 0, "up"), (24, 0, 3, "down")] {
        rest()
        v.focus = t[from]
        key(id)
        ok("arrow \(word) goes to the window there", v.fly?.to == v.tileView(t[to]))
    }
    rest()
    v.focus = t[0]
    key(21)
    ok("arrow left with none there: nothing moves", v.fly == nil)
    rest()
    t[4].used = 90
    key(54)
    ok("the last window", v.fly?.to == v.tileView(t[4]))
    t[4].used = 0
    for (i, l) in Layout.allCases.enumerated() {
        rest()
        let was = t.map(\.layer.position)
        key(30 + i)
        ok("layout \(l.rawValue) can be undone", win.undoManager?.canUndo == true)
        win.undoManager?.undo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        ok(
            "and undo puts every window back",
            zip(was, t.map(\.layer.position)).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1 })
    }
    rest()
    key(58)
    ok("L locks", !v.lock.isEmpty)
    key(58)
    ok("L again unlocks", v.lock.isEmpty)
    rest()
    key(52)
    ok("K opens the switcher", v.modal?.kind == .switcher)
    key(52)
    ok("K again closes it", v.modal == nil)
    rest()
    key(53)
    ok("/ opens the shortcuts", v.modal?.kind == .sheet)
    key(53)
    ok("/ again closes them", v.modal == nil)
    rest()
    key(52)
    key(53)
    ok("/ with the switcher open shows the shortcuts", v.modal?.kind == .sheet)
    v.closeModal(animated: false)
    rest()
    key(57)
    ok("Return focuses", v.full?.id == t[0].id)
    key(57)
    ok("Return again leaves focus", v.full == nil)
    rest()
    v.choose([2, 3])
    key(60 + 5)
    ok("M stacks the selected windows", v.piles.map { $0.sorted() } == [[2, 3]] && v.chosen.isEmpty)
    v.focus = t[1]
    v.fly = nil
    key(40)
    ok("S opens the stack", v.fan != nil)
    key(40)
    ok("S again closes it", v.fan == nil)
    v.fly = nil
    v.focus = v.tiles[v.piles.first?.first ?? 2]
    key(60 + 6)
    ok("U takes the stack apart", v.piles.isEmpty)
    rest()
    key(60 + 5)
    ok("M with nothing selected does nothing", v.piles.isEmpty)
    key(60 + 6)
    ok("U with no stack does nothing", v.piles.isEmpty)
    rest()
    v.history = History()
    key(50)
    ok("[ with no history does nothing", v.fly == nil)
    rest()
    let mini = Settings.shared.bool("miniVideo")
    key(60 + 8)
    ok("C turns Show in Corner", Settings.shared.bool("miniVideo") != mini)
    key(60 + 8)
    ok("and back", Settings.shared.bool("miniVideo") == mini)
    // Two fingers, the wheel, Command-scroll, a pinch: what each does to the view, and what holds it.
    func wheel(_ dx: Int32, _ dy: Int32, phase: Int64, _ flags: CGEventFlags = []) -> NSEvent {
        let e = CGEvent(
            scrollWheelEvent2Source: nil, units: phase == 0 ? .line : .pixel, wheelCount: 2, wheel1: dy, wheel2: dx,
            wheel3: 0)!
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: phase == 0 ? 0 : 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        e.flags = flags
        return NSEvent(cgEvent: e)!
    }
    func roll(_ dx: Int32, _ dy: Int32, _ flags: CGEventFlags = []) -> NSEvent {
        v.steering = nil
        v.scrollWheel(with: wheel(0, 0, phase: 1, flags))
        let e = wheel(dx, dy, phase: 2, flags)
        v.scrollWheel(with: e)
        return e
    }
    func still() -> Bool { v.steering == nil && v.fly == nil }
    rest()
    let e = roll(-60, 40)
    ok(
        "two fingers move the view as far as the hand",
        v.steering.map {
            abs($0.to.offset.x - v.cam.offset.x - e.scrollingDeltaX) < 0.01
                && abs($0.to.offset.y - v.cam.offset.y + e.scrollingDeltaY) < 0.01 && $0.to.scale == v.cam.scale
        } ?? false && e.scrollingDeltaX != 0)
    rest()
    v.steering = nil
    v.scrollWheel(with: wheel(0, 3, phase: 0))
    ok("a mouse wheel moves it too", v.steering != nil && v.steering!.to.offset.y != v.cam.offset.y)
    // What you feel is what you did: fingers that rest or drift on the trackpad do nothing.
    rest()
    v.setLock([.view])
    felt = []
    v.scrollWheel(with: wheel(0, 0, phase: 128))
    v.scrollWheel(with: wheel(0, 0, phase: 1))
    v.scrollWheel(with: wheel(1, 2, phase: 2))
    ok("locked view: two resting fingers are not felt", felt.isEmpty)
    for _ in 0..<4 { v.scrollWheel(with: wheel(0, 40, phase: 2)) }
    ok("a real scroll is, once", felt == [.limit])
    v.setLock([])
    v.cam.scale = Camera.maxScale
    rest()
    v.steering = nil
    v.cam.scale = Camera.maxScale
    felt = []
    v.scrollWheel(with: wheel(0, 0, phase: 1, .maskCommand))
    for n in 0..<8 { v.scrollWheel(with: wheel(0, n % 2 == 0 ? 2 : -2, phase: 2, .maskCommand)) }
    ok("at 100% a small unrest of the fingers is not felt", felt.isEmpty)
    for _ in 0..<4 { v.scrollWheel(with: wheel(0, 40, phase: 2, .maskCommand)) }
    ok("a zoom past 100% is, once", felt == [.limit])
    for (dy, word) in [(Int32(40), "in"), (-40, "out")] {
        rest()
        let z = roll(0, dy, .maskCommand)
        let p = v.convert(z.locationInWindow, from: nil)
        ok(
            "Command-scroll zooms \(word), and the point under the pointer stays",
            v.steering.map {
                ($0.to.scale > v.cam.scale) == (dy > 0)
                    && hypot($0.to.toWorld(p).x - v.cam.toWorld(p).x, $0.to.toWorld(p).y - v.cam.toWorld(p).y) < 0.5
            } ?? false)
    }
    rest()
    v.setLock([.view])
    _ = roll(-60, 40)
    ok("locked: two fingers move nothing", still())
    _ = roll(0, 40, .maskCommand)
    ok("locked: Command-scroll zooms nothing", still())
    v.zoom(by: 1.4)
    ok("locked: Zoom In does nothing", still())
    v.setLock([])
    rest()
    key(52)
    _ = roll(-60, 40)
    ok("the switcher is open: the view stays", still())
    rest()
    key(57)
    land()
    _ = roll(-60, 40)
    ok("in focus: two fingers move nothing", v.locked === t[0] && still())
    rest()
    v.zoom(by: 1.4)
    let one = v.fly?.to.scale ?? 0
    v.zoom(by: 1.4)
    ok("Zoom In twice in a row is two steps", abs((v.fly?.to.scale ?? 0) / one - 1.4) < 0.001)
    if !calm {
        for (from, f, end, word) in [
            (Camera.maxScale, CGFloat(1.2), Camera.maxScale, "in"), (Camera.minScale, 0.8, Camera.minScale, "out"),
        ] {
            rest()
            v.steering = nil
            v.rawL = nil
            v.cam.scale = from
            // Over a window a pinch in ends in it
            v.cam.look(at: CGPoint(x: 30000, y: 30000), in: v.bounds.size)
            let mid = CGPoint(x: 864, y: 558)
            for i in 1...30 { v.steer(Double(i) / 120) { v.bandZoom(&$0, about: mid, by: f) } }
            let far = v.steering?.to.scale ?? from
            ok(
                "a pinch \(word) past the limit gives a little, never over a quarter",
                far != end && max(far / end, end / far) <= 1.2501)
            v.pinchEnded(mid)
            ok("and comes back to the limit", v.steering == nil && abs((v.fly?.to ?? v.cam).scale - end) < 0.0001)
            v.steering = nil
        }
    }
    // The key for Play or Pause, with the video's window in view (no corner player), and grey with none.
    let y = NSMenuItem(title: "", action: #selector(AppDelegate.playVideo), keyEquivalent: "")
    rest()
    ok("Play or Pause Video is grey with no video", !d.validateMenuItem(y))
    t[2].media = .audio
    t[2].videoAt = CACurrentMediaTime()
    ok("and works with the video's window in view", v.mini == nil && d.validateMenuItem(y))
    t[2].deaf = true
    ok("grey for a page that no key reaches, as in the playing bar", !d.validateMenuItem(y))
    t[2].deaf = false
    if let k = v.videoTrack { v.askPlay(k, false, key: false) }
    t[2].media = .quiet
    v.watchMini()
    ok("paused, it plays it again", t[2].videoAt == 0 && d.validateMenuItem(y) && v.videoTrack?.tile == t[2].id)
    for i in [3, 4] {
        t[i].media = .audio
        t[i].videoAt = 50
        t[i].soundAt = Double(i)
    }
    ok("two videos: the one that began last", v.videoTile === t[4])
    t[4].soundAt = 1
    ok("and the other way round", v.videoTile === t[3])
    for i in [3, 4] {
        t[i].media = .quiet
        t[i].videoAt = 0
        t[i].soundAt = 0
    }
    v.videoHeld = nil
    v.playHeld = []
    v.playAsk = [:]
    // The closed lock on the toolbar keeps its own ink and fill through a theme, as its neighbours take the theme's.
    if v.lockButton == nil { v.makeMap() }
    if let b = v.lockButton {
        for th in Theme.all {
            UserDefaults.standard.setVolatileDomain(["theme": th.name], forName: UserDefaults.argumentDomain)
            v.setLock(.all)
            v.paintInk(th)
            ok(
                "\(th.name): the closed lock stands out",
                b.ground != nil && b.contentTintColor?.cgColor == Tokens.onAccent(b)
                    && b.layer?.backgroundColor == Tokens.accentFill(b))
            v.setLock([])
            ok(
                "\(th.name): the open lock is as its neighbours",
                b.ground == nil && b.contentTintColor == th.ink(Tokens.inkPrimary))
        }
        // The arrow beside it is narrow: its hover is a capsule of its own, clear of the buttons on both sides.
        let arrow = b.superview?.subviews.compactMap { $0 as? Press }.first { !v.toolButtons.contains($0) }
        arrow?.wantsLayer = true
        arrow?.fill(0.10, 0)
        ok(
            "the lock arrow's hover is a clean capsule between its neighbours",
            arrow.map {
                $0.layer?.cornerRadius == $0.bounds.width / 2 && $0.frame.minX >= b.frame.maxX
                    && $0.frame.maxX <= v.toolButtons[5].frame.minX
            } ?? false)
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        v.paintInk(Settings.shared.theme)
    } else {
        ok("the toolbar has a lock", false)
    }
    // Select All in an open stack.
    rest()
    v.piles = [[2, 3]]
    v.settlePiles()
    v.fanOut(t[1])
    land()
    v.selectAll(nil)
    let every = NSMenuItem(title: "", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
    ok(
        "Select All in an open stack is grey and selects nothing that the close would hide",
        v.chosen.isEmpty && !v.validateMenuItem(every))
    rest()
    ok("and is back when it is closed", v.validateMenuItem(every))
    ok("and macOS can ask for it", v.responds(to: NSSelectorFromString("validateMenuItem:")))
    // No key of the menu bar acts while you hold a window (AppDelegate.validateMenuItem).
    do {
        let undo = NSMenuItem(title: "", action: #selector(AppDelegate.undo(_:)), keyEquivalent: "")
        v.registerUndo("Move", v.centres())
        let before = d.validateMenuItem(undo)
        v.dragBegin(t[0])
        let during = d.validateMenuItem(undo)
        v.dragEnd(free: true)
        ok("no menu key acts during a drag", before && !during && d.validateMenuItem(undo))
        win.undoManager?.undo()
    }
    v.selectAll(nil)
    ok("Select All selects every window", v.chosen.count == 6)
    d.deselectAll()
    ok("Deselect All", v.chosen.isEmpty)
    // The name field lets light through: the title under it is away while you write, and back after.
    rest()
    v.cam = v.tileView(t[0])
    v.rename(t[0])
    let renameFrame0 = v.renaming != nil && t[0].label.opacity == 0
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    let under = [t[0].label]
    let renameOK = v.renaming != nil && under.allSatisfy { $0.opacity == 0 }
    if !renameOK {
        print(
            "FAIL rename-diag: renaming=\(v.renaming != nil) opacity=\(t[0].label.opacity) cam=\(v.cam) tileView=\(v.tileView(t[0])) fly=\(v.fly != nil) steering=\(v.steering != nil) modal=\(v.modal != nil) bounds=\(v.bounds)"
        )
    }
    ok("renaming: the old title is not behind the field", renameOK)
    ok("renaming: opens immediately at rest without waiting on an async hop", renameFrame0)
    v.endRename(commit: false)
    ok("and is back after it", v.renaming == nil && under.allSatisfy { $0.opacity == 1 })
    // What can be done is in the sheet.
    for id in ["deselectAll", "selectAll", "goto"] { ok("the shortcuts list \(id)", Copy.key(id).group != nil) }
    // No menu has icons on some lines' parents and none on others.
    t[0].media = .audio
    t[0].soundAt = CACurrentMediaTime()
    v.layoutPlay()
    let press = NSEvent.mouseEvent(
        with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1)!
    for (name, m) in [
        ("window", v.tileMenu(t[0])), ("lock", v.lockItems()), ("playing bar", v.playBar?.menu(for: press) ?? NSMenu()),
    ] {
        ok("\(name) menu: it has lines", !m.items.isEmpty)
        let l = m.items.filter { !$0.isSeparatorItem }
        ok(
            "\(name) menu: every line has an icon: \(l.filter { $0.image == nil }.map(\.title))",
            l.allSatisfy { $0.image != nil })
    }
    // Regression guards for 2-card narrow+wide fan hover/4-finger tap, stacked Focus exit, Always-Live pin,
    // split Lock (Pan vs Zoom + tap-to-focus), and Zen Mode center pill.
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "liveWindows": "4"], forName: UserDefaults.argumentDomain)
    v.places = (0..<4).map { CGRect(x: 4000 + CGFloat($0) * 1800, y: 4000, width: 1728, height: 1117) }
    let wide = v.add(
        id: 701, window: nil2(), size: CGSize(width: 1400, height: 900), centre: CGPoint(x: 9000, y: 0),
        appearing: false)
    let narrow = v.add(
        id: 702, window: nil2(), size: CGSize(width: 460, height: 900), centre: CGPoint(x: 11000, y: 0),
        appearing: false)
    wide.staged = true
    narrow.staged = true
    v.name(wide)
    v.name(narrow)
    v.piles = [[701, 702]]
    v.settlePiles()
    v.fanOut(wide)
    land()
    let nMid = CGPoint(x: v.cam.toView(narrow.layer.frame).midX, y: v.cam.toView(narrow.layer.frame).midY)
    v.hover(at: nMid)
    ok("2-card narrow+wide fan: narrow card is hoverable and pointable", v.hovered === narrow && v.pointed() === narrow)
    v.focusWindow(narrow)
    let enteredFocus = v.full?.id == narrow.id && v.fan == nil && v.fly?.to == v.tileView(narrow)
    land()
    ok("stacked narrow card enters focus cleanly with fan closed", enteredFocus)
    v.performOverview()
    ok("4-finger tap exits stacked focus instead of trapping", v.full == nil)
    v.piles = []
    v.settlePiles()
    // Always-Live pin cap: liveWindows=4 -> max 3 pinned, last live slot never exhausted.
    v.togglePinLive(t[0])
    v.togglePinLive(t[1])
    v.togglePinLive(wide)
    ok("Always-Live pins up to liveWanted - 1 (3 of 4)", v.pinnedLive.count == 3 && !v.canPinLive(narrow))
    v.togglePinLive(narrow)
    ok("4th pin refused so last live slot is never exhausted", !v.isPinnedLive(narrow) && v.pinnedLive.count == 3)
    v.unpinLive(wide.id)
    v.unpinLive(t[1].id)
    v.unpinLive(t[0].id)
    ok("unpinning frees live slots cleanly", v.pinnedLive.isEmpty)
    // Split Lock: Pan-only lock allows Command-scroll zoom; tap-to-focus still jumps into tiles when locked.
    rest()
    v.setLock([.pan])
    let lockedHome = v.viewHome
    _ = roll(-60, 40)
    ok("Pan-only lock blocks manual pan", still())
    _ = roll(0, 40, .maskCommand)
    ok("Pan-only lock still allows Command-scroll zoom", v.steering != nil)
    v.setLock([.pan, .zoom])
    v.jump(to: t[0])
    ok("locked Pan+Zoom still lets explicit jump focus a tile", v.fly?.to == v.tileView(t[0]))
    land()
    v.performOverview()
    ok("overview returns cleanly to locked viewHome", v.fly?.to == lockedHome)
    v.setLock([])
    // Zen Mode: converges bottom bars into center capsule, stays clickable over tiles and in Focus Mode, and restores cleanly.
    v.setZen(true, animated: false)
    let pill = v.zenPill
    ok(
        "Zen Mode hides bottom bars and shows center pill",
        v.zenMode && pill?.isHidden == false && pill?.alphaValue == 1 && v.toolbar?.isHidden == true)
    if let pill {
        let mid = CGPoint(x: pill.frame.midX, y: pill.frame.midY)
        ok("Zen pill accepts first mouse click", pill.acceptsFirstMouse(for: nil))
        ok("Zen pill hitTest routes directly to pill", v.hitTest(mid) === pill)
        ok("Zen pill zPosition sits above canvas tiles", (pill.layer?.zPosition ?? 0) >= 5)
        ok("Zen pill is detected by nearBars", v.nearBars(CGPoint(x: mid.x, y: pill.frame.maxY + 20)))
        // Even with a full-screen Focus tile directly behind the pill, showing bars makes it clickable (.bar).
        v.fly = nil
        v.focus = t[0]
        v.full = (t[0].id, t[0].size)
        v.cam = v.tileView(t[0])
        v.fadeBars()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        ok(
            "Zen pill hides during Focus Mode",
            v.immersed && pill.alphaValue < 0.01 && !pill.isHidden)
        v.endFull()
        v.cam = v.allView()!
        v.fadeBars()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        ok(
            "Zen pill returns after exiting Focus and beats tile in underPointer",
            pill.alphaValue > 0.99 && v.underPointer(mid).0 == .bar)
        // Direct click on the Zen pill expands bottom bars back.
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: mid, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp, location: mid, modifierFlags: [], timestamp: 0.05, windowNumber: win.windowNumber,
            context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
        pill.mouseDown(with: down)
        pill.mouseUp(with: up)
        ok("clicking Zen pill exits Zen Mode", !v.zenMode && v.toolbar?.isHidden == false)
    } else {
        ok("Zen pill created", false)
    }
    if let dir = ProcessInfo.processInfo.environment["STACK_OUT"] {
        renderVisualAudit(in: dir)
    }
    // IOSurface gutter-frame rejection, shrink reflow detection, and optimistic morph.
    func makeTestSurface(width: Int, height: Int, rightColor: (UInt8, UInt8, UInt8), leftColor: (UInt8, UInt8, UInt8))
        -> IOSurface?
    {
        let props: [IOSurfacePropertyKey: Any] = [
            .width: width, .height: height, .bytesPerElement: 4, .bytesPerRow: width * 4,
            .allocSize: width * height * 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]
        guard let s = IOSurface(properties: props) else { return nil }
        IOSurfaceLock(s, [], nil)
        let ptr = IOSurfaceGetBaseAddress(s).assumingMemoryBound(to: UInt8.self)
        let bpr = IOSurfaceGetBytesPerRow(s)
        for y in 0..<height {
            let row = ptr + y * bpr
            for x in 0..<width {
                let c = x < width / 3 ? leftColor : rightColor
                let off = x * 4
                row[off] = c.2
                row[off + 1] = c.1
                row[off + 2] = c.0
                row[off + 3] = 255
            }
        }
        IOSurfaceUnlock(s, [], nil)
        return s
    }
    if let gutter = makeTestSurface(width: 1200, height: 800, rightColor: (10, 10, 10), leftColor: (120, 60, 200)),
        let reflowed = makeTestSurface(width: 1200, height: 800, rightColor: (20, 180, 90), leftColor: (200, 140, 20))
    {
        ok(
            "isGutterFrame rejects uniform right-side void when expanding",
            isGutterFrame(gutter, oldSize: CGSize(width: 400, height: 800), newSize: CGSize(width: 1200, height: 800)))
        // Paint textured right half to simulate committed desktop layout.
        IOSurfaceLock(reflowed, [], nil)
        let ptr = IOSurfaceGetBaseAddress(reflowed).assumingMemoryBound(to: UInt8.self)
        let bpr = IOSurfaceGetBytesPerRow(reflowed)
        for y in 0..<800 {
            let row = ptr + y * bpr
            for x in 400..<1200 {
                let off = x * 4
                row[off] = UInt8((x + y) % 250)
                row[off + 1] = UInt8((x * 2) % 250)
                row[off + 2] = UInt8((y * 3) % 250)
                row[off + 3] = 255
            }
        }
        IOSurfaceUnlock(reflowed, [], nil)
        ok(
            "isGutterFrame accepts committed textured desktop frame",
            !isGutterFrame(
                reflowed, oldSize: CGSize(width: 400, height: 800), newSize: CGSize(width: 1200, height: 800)))
        let s1 = surfaceSignature(gutter)
        let s2 = surfaceSignature(reflowed)
        ok("surfaceSignature detects shrink reflow commit", signatureDelta(s1, s2) > 12)
        ok("surfaceSignature rejects identical pre-reflow frame", signatureDelta(s1, s1) == 0)
        ok("snapshotSurface creates bounded CGImage from IOSurface", snapshotSurface(reflowed, maxDim: 640) != nil)
    } else {
        ok("IOSurface test surface created", false)
    }
    // Toolbar vertical-tab overshoot defer & Top/Left placement.
    v.deferToolbarReveal()
    v.fadeBars()
    ok("toolbarDefer holds toolbar down during overshoot grace", v.toolbarDeferred)
    v.cancelToolbarDefer()
    ok("cancelToolbarDefer releases toolbar immediately", !v.toolbarDeferred)
    // Focus Mode bottom edge belongs 100% to the macOS Dock and Chrome pages; only stationary top edge reveals the Focus Bar.
    ok("topEdgeDwell stays 0.25 s", CanvasView.topEdgeDwell == 0.25)
    ok(
        "Option A timing constants match snappy defaults",
        CanvasView.topToolbarDefer == 0.22 && CanvasView.leftToolbarDefer == 0.20
            && Tokens.frostIn == 0.18 && Tokens.frostOut == 0.14 && Tokens.staggerArrange == 0)
    do {
        let prevTD = CanvasView.testTabDrawerProvider
        CanvasView.testTabDrawerProvider = { _ in
            [
                BrowserTab(
                    id: "t1", windowID: t[0].id, index: 0, title: "Home", url: "https://example.com", active: true)
            ]
        }
        defer { CanvasView.testTabDrawerProvider = prevTD }
        v.openTabDrawer(for: t[0])
        let tdPop = v.tabDrawerPopover
        ok(
            "TabDrawer opens instantaneously on frame 0",
            tdPop != nil && tdPop?.alphaValue == 1 && tdPop?.layer?.animation(forKey: "open") == nil)
        v.closeTabDrawer(animated: false, restoreFocus: false)
    }
    do {
        let prevProf = Settings.shared.string(.newWindowProfile)
        Settings.shared.set(.newWindowProfile, "")
        defer { Settings.shared.set(.newWindowProfile, prevProf) }
        v.askNewWindow(at: CGPoint(x: 400, y: 400), fromBar: true)
        if let nwPop = v.newWindowPopover {
            ok(
                "NewWindowPopover opens instantaneously on frame 0",
                nwPop.alphaValue == 1 && nwPop.layer?.animation(forKey: "fadeIn") == nil
                    && nwPop.layer?.animation(forKey: "scaleIn") == nil)
            v.closeNewWindowPopover(animated: false, restoreFocus: false)
        } else {
            ok("NewWindowPopover opens instantaneously on frame 0", false)
        }
    }
    v.fly = nil
    v.focus = t[0]
    v.full = (t[0].id, t[0].size)
    v.cam = v.tileView(t[0])
    v.dwellAt = 0
    v.dwell(CGPoint(x: 600, y: 1))
    ok("bottom-edge dwell never triggers bars in Focus Mode", v.dwellAt == 0 && !v.headUp)
    v.dwell(CGPoint(x: 600, y: v.bounds.maxY - 1))
    let firstDwell = v.dwellAt
    ok("top-edge dwell arms unified Focus Bar", firstDwell > 0 && v.dwellAnchorX == 600)
    v.dwell(CGPoint(x: 608, y: v.bounds.maxY - 1))
    ok("small jitter within 12 pt keeps Focus Bar dwell", v.dwellAt == firstDwell && v.dwellAnchorX == 600)
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    v.dwell(CGPoint(x: 630, y: v.bounds.maxY - 1))
    ok("sweeping horizontally resets Focus Bar dwell timer", v.dwellAt > firstDwell && v.dwellAnchorX == 630)
    v.dwell(CGPoint(x: 630, y: v.bounds.maxY - 120))
    ok("leaving top edge cancels pending reveal", v.dwellAt == 0 && v.dwellAnchorX == 0)
    v.dwell(CGPoint(x: 600, y: v.bounds.maxY - 1))
    v.pressedPage()
    ok("pressedPage suppresses top-edge reveal", v.dwellAt == -1 && v.dwellAnchorX == 0 && !v.headUp)
    v.dwell(CGPoint(x: 600, y: 140))
    // Focus grabber lifecycle: mounts on solid(true), hides on showHead / openModal / endFull, restores on hideHead.
    v.solid(true)
    ok(
        "focusGrabber mounts in Focus Mode within top 8 pt seam",
        v.focusGrabber != nil && v.focusGrabber?.isHidden == false
            && (v.focusGrabber?.frame.height ?? 0) == 8)
    v.showHead(t[0])
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    ok("focusGrabber hides while Focus Bar is open", v.headUp && (v.focusGrabber?.isHidden ?? true))
    v.hideHead()
    ok(
        "focusGrabber returns after Focus Bar closes",
        !v.headUp && v.focusGrabber != nil && v.focusGrabber?.isHidden == false)
    v.openModal(.sheet, NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 120)))
    RunLoop.main.run(until: Date().addingTimeInterval(0.20))
    ok("focusGrabber hides while a modal is open", v.focusGrabber?.isHidden ?? true)
    v.closeModal(animated: false)
    v.endFull()
    // Zoom explicitly past the top Command Pill so this check does not depend on a physical camera notch.
    v.cam.scale = 1.2
    v.cam.look(at: t[0].layer.position, in: v.bounds.size)
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    // In normal zoomed-in canvas mode, the top-center grabber stays mounted above tile labels to reveal the Command Pill.
    v.fadeBars()
    ok(
        "top grabber mounts as commandPill in normal zoomed-in mode",
        v.topGrabberMode == .commandPill && v.focusGrabber != nil && v.focusGrabber?.isHidden == false
            && (v.focusGrabber?.frame.height ?? 0) == 10)
    if let g = v.focusGrabber {
        ok(
            "hitTest routes clicks directly to top grabber",
            v.hitTest(NSPoint(x: g.frame.midX, y: g.frame.midY)) === g)
        v.dwellAt = 0
        v.dwell(CGPoint(x: v.bounds.maxX - 40, y: v.bounds.maxY - 1))
        ok("far-right top edge does not arm commandPill dwell in zoomed mode", v.dwellAt == 0)
        v.dwell(CGPoint(x: g.frame.midX, y: g.frame.midY))
        ok("hovering centered grabber arms commandPill dwell", v.dwellAt > 0)
        v.activateTopGrabber()
        ok(
            "fading-out top grabber immediately stops intercepting hitTest",
            v.hitTest(NSPoint(x: g.frame.midX, y: g.frame.midY)) !== g)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        ok(
            "activating top grabber reveals Command Pill and hides grabber",
            v.barsNear && (v.toolbar?.alphaValue ?? 0) > 0.99 && (v.focusGrabber?.isHidden ?? true))
        v.barsNear = false
        v.fadeBars()
        ok(
            "clearing barsNear restores top grabber in zoomed mode",
            v.focusGrabber != nil && v.focusGrabber?.isHidden == false)
    }
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "toolbarPlace": "Left"], forName: UserDefaults.argumentDomain)
    v.fadeBars()
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    ok("Left toolbar hides top grabber in zoomed mode", v.focusGrabber == nil || (v.focusGrabber?.isHidden ?? true))
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "toolbarPlace": "Top"], forName: UserDefaults.argumentDomain)
    v.fadeBars()
    ok(
        "restoring Top toolbar remounts top grabber in zoomed mode",
        v.topGrabberMode == .commandPill && v.focusGrabber != nil && v.focusGrabber?.isHidden == false)
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "toolbarPlace": "Top", "topGrabber": false], forName: UserDefaults.argumentDomain)
    v.syncFocusGrabber()
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    ok(
        "topGrabber setting off hides grabber in zoomed mode",
        v.topGrabberMode == .hidden && (v.focusGrabber == nil || (v.focusGrabber?.isHidden ?? true)))
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "toolbarPlace": "Top", "topGrabber": true], forName: UserDefaults.argumentDomain)
    v.syncFocusGrabber()
    ok(
        "topGrabber setting on restores grabber in zoomed mode",
        v.topGrabberMode == .commandPill && v.focusGrabber != nil && v.focusGrabber?.isHidden == false)
    let recTestPill = CaptureRecordingPill(light: false, elapsedProvider: { 0 })
    v.recordingPill = recTestPill
    v.addSubview(recTestPill)
    v.layoutCaptureOverlays()
    let recWithGrabber = recTestPill.frame.maxY
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "toolbarPlace": "Top", "topGrabber": false], forName: UserDefaults.argumentDomain)
    v.syncFocusGrabber()
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    v.layoutCaptureOverlays()
    let recWithoutGrabber = recTestPill.frame.maxY
    recTestPill.removeFromSuperview()
    v.recordingPill = nil
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "toolbarPlace": "Top", "topGrabber": true], forName: UserDefaults.argumentDomain)
    ok(
        "recordingPill shifts down 4 pt while top grabber is visible",
        recWithGrabber > 0 && recWithoutGrabber > recWithGrabber
            && abs((recWithoutGrabber - recWithGrabber) - 4) <= 1)
    v.cam = v.allView()!
    v.fadeBars()
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    ok("focusGrabber cleans up when leaving Focus Mode", v.focusGrabber == nil)
    v.cam = v.allView()!
    v.fadeBars()
    // Command Pill: 7 icons (+, All, Magic Fit, Search, Lock, Zen, More), Top Center default, legacy Center maps to Top.
    ok("Command Pill has 7 buttons including All and Magic Fit", v.toolButtons.count == 7)
    let topBarRect = CGRect(x: 589, y: 850, width: 262, height: 34)
    let topAnchor = CanvasView.barMenuAnchor(bar: topBarRect, x: 597, opensDown: true)
    ok(
        "Top Command Pill dropdown opens cleanly below pill",
        topAnchor.point == CGPoint(x: 597, y: 844) && !topAnchor.fromLast)
    let leftBarRect = CGRect(x: 16, y: 16, width: 262, height: 34)
    let leftAnchor = CanvasView.barMenuAnchor(bar: leftBarRect, x: 24, opensDown: false)
    ok(
        "Bottom-Left toolbar dropdown opens cleanly above bar",
        leftAnchor.point == CGPoint(x: 24, y: 84) && leftAnchor.fromLast)
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "toolbarPlace": "Top"], forName: UserDefaults.argumentDomain)
    v.layoutToolbar()
    ok(
        "toolbarPlace Top centers Command Pill at top edge",
        v.toolbar.map {
            abs($0.frame.midX - v.bounds.midX) < 2
                && abs($0.frame.maxY - (v.bounds.height - v.centeredTopSafeInset())) < 2
        } ?? false)
    let migS = Settings(MemoryDefaults())
    ok("legacy Center maps cleanly to Top", migS.set("toolbarPlace", "Center") && migS.string("toolbarPlace") == "Top")
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "toolbarPlace": "Left"], forName: UserDefaults.argumentDomain)
    v.layoutToolbar()
    ok(
        "toolbarPlace Left places Command Pill at bottom-left",
        v.toolbar.map { $0.frame.minX == Shelf.edge && $0.frame.minY == Shelf.edge } ?? false)
    // Opt-in Top-Right Minimap stays hidden by default and expands downward when enabled.
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "showMap": false], forName: UserDefaults.argumentDomain)
    v.layoutMap()
    ok("minimap hidden by default (opt-in)", v.map?.isHidden == true)
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "showMap": true], forName: UserDefaults.argumentDomain)
    v.layoutMap()
    v.shapeMap()
    ok(
        "enabled minimap anchors top-right",
        v.map.map { !$0.isHidden && $0.frame.maxY > v.bounds.height - 40 && $0.frame.maxX > v.bounds.width - 40 }
            ?? false)
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "showMap": false], forName: UserDefaults.argumentDomain)
    // Consolidated tile header: 4 right actions + single priority left stateMark.
    ok("Chrome.actions has room for the 4 right icons, 96 pt", Chrome.actions == 96)
    v.layoutStrip(t[0])
    let wasPin = v.isPinnedLive(t[0])
    t[0].media = .audio
    v.updateStateMark(t[0])
    ok("stateMark shows audio when playing", !t[0].stateMark.isHidden)
    t[0].media = .quiet
    v.updateStateMark(t[0])
    if !wasPin { ok("stateMark hides when quiet and unpinned", t[0].stateMark.isHidden) }
    // Near-Full soft blurred backdrop activates only when neighbors intersect viewport.
    v.fly = nil
    v.focus = t[0]
    v.cam = v.tileView(t[0])
    t[0].size = CGSize(width: 390, height: 780)
    t[0].layer.bounds = CGRect(origin: .zero, size: t[0].size)
    t[1].layer.position = CGPoint(x: t[0].layer.position.x + 500, y: t[0].layer.position.y)
    t[1].layer.isHidden = false
    v.cam = v.tileView(t[0])
    // Near-Full backdrop activates immediately during flight into a narrow tile and clears on flight back to overview.
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "focusBackdrop": "Dim"], forName: UserDefaults.argumentDomain)
    v.nearShaded = nil
    v.cam = v.allView()!
    v.glide(to: v.tileView(t[0]))
    ok("Near-Full backdrop activates during flight start", v.nearShaded?.id == t[0].id)
    v.glide(to: v.allView()!)
    ok("Near-Full backdrop clears when flying back to overview", v.nearShaded == nil)
    v.fly = nil
    v.cam = v.tileView(t[0])
    v.updateNearShade()
    ok("Near-Full backdrop activates when neighbor peeks in", v.nearShaded?.id == t[0].id)
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "focusBackdrop": "Canvas"], forName: UserDefaults.argumentDomain)
    v.updateNearShade()
    ok("Near-Full backdrop hides when focusBackdrop is Canvas", v.nearShaded == nil)
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    // PiP Hide Video, floating header above video rect, transparent strip hitTest, and active pointer motion.
    do {
        let pTile = Tile(id: 9991, window: nil2(), size: CGSize(width: 320, height: 420), origin: .zero)
        v.pip = pTile
        v.pipStageFrame = CGRect(x: 4000, y: 4000, width: 320, height: 420)
        v.updateMini()
        let m = v.mini
        ok("PiP mini player created when not closed", m != nil && m?.tile === pTile)
        if let m {
            m.layoutSubtreeIfNeeded()
            ok(
                "PiP floating header sits above video rect with no overlap",
                m.pipBar.frame.minY >= m.picture.frame.maxY && m.picture.frame.height > 0)
            let emptyTop = CGPoint(x: m.frame.minX + 6, y: m.frame.maxY - 6)
            ok("PiP transparent header strip passes clicks through outside pill", m.hitTest(emptyTop) == nil)
            m.setPipBar(true)
            let onGrip = CGPoint(x: m.frame.minX + m.pipBar.frame.minX + 18, y: m.frame.minY + m.pipBar.frame.midY)
            ok("PiP drag handle catches pointer for dragging when shown", m.hitTest(onGrip) === m)
            let onMore = CGPoint(x: m.frame.minX + m.pipBar.frame.minX + 53, y: m.frame.minY + m.pipBar.frame.midY)
            ok("PiP size button catches pointer as Press when shown", m.hitTest(onMore) is Press)
            v.pipInside = true
            v.handStill = 0
            v.inAt = CACurrentMediaTime()
            ok(
                "PiP live pointer keeps display link active",
                v.hasActiveMotion(now: CACurrentMediaTime(), budget: 1, most: 1, keys: false, pacing: false))
            v.pipInside = false
            m.close()
        }
        ok("PiP close records id in miniClosed and ends mini player", v.miniClosed.contains(pTile.id) && v.mini == nil)
        v.updateMini()
        ok("PiP stays hidden after updateMini while id is in miniClosed", v.mini == nil)
        v.pipLook([])
        ok("PiP removal clears id from miniClosed", !v.miniClosed.contains(pTile.id) && v.pip == nil)
    }
    // Performance regressions: idle LOD pass must not wake paused link; brisk 4-finger tap registers; snapshot LRU caps at 4.
    do {
        for x in t {
            x.lod = LOD(res: 0.25, fps: 1)
            x.wanted = x.lod
            x.shown = x.part
        }
        ok("needsStreamWork is false when all tiles match wanted LOD", !v.needsStreamWork())
        v.streamsCheckDue = false
        v.idle = 5
        v.lastMove = 0
        v.updateLOD(force: true)
        ok(
            "updateLOD at rest skips stream wake when no stream work is needed",
            !v.streamsCheckDue && v.idle == 5)
        ok("brisk 4-finger tap registers", isTap4(most: 4, moved: 0.066, held: 0.119))
        ok("4-finger swipe stays rejected", !isTap4(most: 4, moved: 0.11, held: 0.16))
        let ctx = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let tiny = ctx.makeImage()!
        v.clearAllTileSnaps()
        for x in t {
            x.layer.contents = tiny
            x.canvasSnap = v.captureTileSnap(x)
        }
        ok(
            "focus snapshot LRU caps at 4 tiles and evicts oldest",
            v.snapOrder.count == 4 && t[0].canvasSnap == nil && t[1].canvasSnap == nil && t[5].canvasSnap != nil)
        v.clearAllTileSnaps()
        // Energy telemetry math, idle 120 Hz->4 Hz downshift guard, and overview hover rate cap.
        let e0 = EnergySnapshot(
            time: 10, userTimeNs: 1_000_000_000, systemTimeNs: 500_000_000, billedSystemTimeNs: 200_000_000,
            pkgIdleWakeups: 100, interruptWakeups: 40, physFootprintBytes: 50 * 1_048_576,
            logicalWritesBytes: 10 * 1024)
        let e1 = EnergySnapshot(
            time: 12, userTimeNs: 1_200_000_000, systemTimeNs: 600_000_000, billedSystemTimeNs: 300_000_000,
            pkgIdleWakeups: 120, interruptWakeups: 50, physFootprintBytes: 64 * 1_048_576,
            logicalWritesBytes: 26 * 1024)
        let ed = EnergyTracker.delta(prev: e0, cur: e1, dt: 2.0)
        ok(
            "EnergyTracker.delta computes exact cpu, sys, wakeups, mem, disk",
            abs(ed.cpuPct - 15.0) < 0.01 && abs(ed.sysPct - 5.0) < 0.01 && abs(ed.wakeupsPerSec - 10.0) < 0.01
                && abs(ed.interruptsPerSec - 5.0) < 0.01 && ed.memMB == 64 && abs(ed.diskKBPerSec - 8.0) < 0.01)
        let procSnap = EnergyTracker.readProcess()
        ok("EnergyTracker.readProcess returns positive footprint", (procSnap?.physFootprintBytes ?? 0) > 0)
        let sysPow = EnergyTracker.readSystemPower()
        ok("EnergyTracker.readSystemPower returns thermal state", !sysPow.thermal.isEmpty)
        let eline = EnergyTracker.formatLine(ed, power: sysPow, streams: 2, mpx: 12, linkOn: false)
        ok(
            "EnergyTracker.formatLine emits expected telemetry fields",
            eline.hasPrefix("energy: cpu=") && eline.contains("wkups=10/s") && eline.contains("link=off")
                && eline.contains("batt="))
        ok(
            "Tile.mayThrottleIdle never downshifts live 120 Hz streams to 4 Hz",
            !Tile.mayThrottleIdle(fast: true, quiet: stageHz * 2 + 1, stageHz: stageHz, inputIdle: 2.0, media: .quiet)
                && !Tile.mayThrottleIdle(
                    fast: true, quiet: stageHz * 2 + 1, stageHz: stageHz, inputIdle: 30.0, media: .quiet)
                && !Tile.mayThrottleIdle(
                    fast: true, quiet: stageHz * 2 + 1, stageHz: stageHz, inputIdle: 2.0, media: .audio)
                && !Tile.mayThrottleIdle(
                    fast: true, quiet: stageHz * 2 + 1, stageHz: stageHz, inputIdle: 2.0, media: .recording)
                && !Tile.mayThrottleIdle(
                    fast: true, quiet: stageHz * 2 + 1, stageHz: stageHz, inputIdle: 0.4, media: .quiet)
                && !Tile.mayThrottleIdle(
                    fast: false, quiet: stageHz * 2 + 1, stageHz: stageHz, inputIdle: 2.0, media: .quiet)
        )
        v.cam.scale = 0.3
        t[0].lod = LOD(res: 0.5, fps: 10)
        let wOverview = v.warmth(t[0])
        ok(
            "warmth caps overview hover rate to <= 30 fps while keeping sharp res",
            wOverview.map { $0.fps <= 30 && $0.res >= 0.5 } ?? false)
        // Regression: glide() and Magic Fit -> full-screen focus always wake the 120 Hz link even with no stream work.
        for x in t {
            x.lod = LOD(res: 0.5, fps: 1)
            x.wanted = x.lod
            x.shown = x.part
        }
        v.fly = nil
        v.cam = v.allView()!
        v.idle = 5
        v.glide(to: v.tileView(t[0]))
        ok("glide wakes display link even when no stream work is needed", v.fly != nil && v.idle == 0)
        // Full user sequence: full-screen -> overview -> Magic Fit -> idle -> full-screen again.
        v.focusWindow(t[0])
        if let f = v.fly {
            v.cam = f.to
            v.fly = nil
        }
        v.performOverview()
        if let f = v.fly {
            v.cam = f.to
            v.fly = nil
        }
        v.fillScreen()
        if let f = v.fly {
            v.cam = f.to
            v.fly = nil
        }
        for x in t {
            x.lod = LOD(res: 0.5, fps: 1)
            x.wanted = x.lod
            x.shown = x.part
        }
        v.idle = 5
        v.focusWindow(t[0])
        ok(
            "full-screen focus morphs and wakes link after overview and Magic Fit",
            v.fly != nil && v.idle == 0 && v.full?.id == t[0].id)
        v.endFull()
        v.fly = nil
    }
    // Regressions: effectiveWithCommand, Copy/QuickShortcuts hygiene, Window menu title preservation,
    // subjects.first menu targeting, and new View/Arrange/Help menu items & icons.
    do {
        ok(
            "effectiveWithCommand reflects withCommand || VoiceOver",
            Settings.shared.effectiveWithCommand == (Settings.shared.withCommand || isVoiceOverEnabledCached()))
        let qOff = Copy.quickShortcuts(command: false)
        let qOn = Copy.quickShortcuts(command: true)
        ok(
            "Quick shortcuts have zero en/em dashes, no duplicate Close Selected, and follow effectiveWithCommand",
            qOff.allSatisfy {
                !$0.title.contains("\u{2013}") && !$0.title.contains("\u{2014}")
                    && !$0.cap.contains("\u{2013}") && !$0.cap.contains("\u{2014}")
            }
                && !qOff.contains(where: { $0.title.contains("Close Selected") })
                && qOff.contains(where: { $0.title == "Go to Window" })
                && qOff.contains(where: { $0.cap == "\u{2318}1-7" })
                && qOff.first(where: { $0.id == "quick.filterLenses" })?.cap == "\u{2303}\u{2325}\\"
                && qOn.first(where: { $0.id == "quick.filterLenses" })?.cap == "\u{2303}\u{2325}\u{2318}\\")
        ok(
            "Copy.keys has zero en/em dashes",
            Copy.keys.allSatisfy {
                !$0.title.contains("\u{2013}") && !$0.title.contains("\u{2014}")
                    && !$0.key.contains("\u{2013}") && !$0.key.contains("\u{2014}")
            })
        ok(
            "Meter.chrome is Browser, arrangeStyleHelp is dynamic, and Chrome-only bridge copy is accurate",
            Copy.Meter.chrome == "Browser"
                && Copy.Pref.arrangeStyleHelp.contains(Copy.cap(Copy.key("layout.fill")))
                && Copy.Pref.extBridgeNote.contains("Google Chrome only")
                && Copy.CommandBar.muteNeedsBridge.contains("Google Chrome"))
        for iconID in ["size", "applyRules", "tour", "filterLenses", "linkedScroll", "reloadBoth", "splitLast"] {
            ok("menu icon \(iconID) resolves", Copy.icon(iconID) != nil)
        }
        // Window menu preserves leading numbers/symbols and falls back cleanly for blank titles.
        rest()
        v.tileNames[String(t[0].id)] = "1Password"
        v.tileNames[String(t[1].id)] = "[WIP] PR #42"
        v.tileNames[String(t[2].id)] = "404"
        v.tileNames[String(t[3].id)] = ""
        let winMenu = NSMenu(title: Copy.Menu.window)
        let sizesItem = NSMenuItem(title: Copy.Strip.sizes, action: nil, keyEquivalent: "")
        sizesItem.submenu = NSMenu(title: Copy.Strip.sizes)
        winMenu.addItem(sizesItem)
        d.menuNeedsUpdate(winMenu)
        let jumpTitles = Dictionary(
            uniqueKeysWithValues: winMenu.items.filter { $0.action == #selector(AppDelegate.jumpItem(_:)) }
                .map { ($0.tag, $0.title) })
        ok(
            "Window menu preserves titles starting with numbers or symbols",
            jumpTitles[Int(t[0].id)] == "1Password" && jumpTitles[Int(t[1].id)] == "[WIP] PR #42"
                && jumpTitles[Int(t[2].id)] == "404" && jumpTitles[Int(t[3].id)] == Copy.Strip.fallback(t[3].number))
        // Window Size and Stack With follow subjects.first (e.g. selected tile when focus is nil).
        v.focus = nil
        v.hover(nil)
        v.choose([t[0].id])
        d.menuNeedsUpdate(winMenu)
        let stackMenu = NSMenu(title: Copy.Strip.stackWith)
        d.menuNeedsUpdate(stackMenu)
        ok(
            "Window Size and Stack With target subjects.first when focus is nil",
            sizesItem.submenu?.items.first?.title != Copy.Strip.noWindow
                && stackMenu.items.first?.title != Copy.Strip.noWindow)
        v.choose([])
        for x in t.prefix(4) { v.tileNames.removeValue(forKey: String(x.id)) }
    }
    ok("nothing of this came on your screen or took your keys", !win.isVisible && !NSApp.isActive)
    d.window = nil
    win.contentView = nil
}

/// Renders high-resolution off-screen snapshots of the full UI (toolbar, docked stack badges, Always-Live pin,
/// narrow mobile tile, Zen Mode capsule in idle and active states, Spotlight Switcher, and PickBar) in Dark and
/// Light themes so every visual detail can be verified directly.
private func renderVisualAudit(in dir: String) {
    func mockup(_ i: Int, _ s: CGSize) -> CGImage {
        let w = Int(s.width)
        let h = Int(s.height)
        let c = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let dark = i % 2 == 0
        let hue = CGFloat((i * 41 + 12) % 100) / 100
        c.setFillColor(NSColor(white: dark ? 0.08 : 0.97, alpha: 1).cgColor)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(NSColor(hue: hue, saturation: 0.45, brightness: dark ? 0.25 : 0.85, alpha: 1).cgColor)
        c.fill(CGRect(x: 0, y: h - 56, width: w, height: 56))
        c.setFillColor(NSColor(hue: hue, saturation: 0.65, brightness: 0.7, alpha: 1).cgColor)
        c.fill(CGRect(x: 36, y: h - 56 - h / 3, width: w - 72, height: h / 3 - 28))
        return c.makeImage()!
    }
    func snap(_ v: CanvasView, _ path: String) {
        let th = Settings.shared.theme
        v.layoutSubtreeIfNeeded()
        v.world.transform = CATransform3DMakeScale(v.cam.scale, v.cam.scale, 1)
        v.world.position = v.cam.offset
        CATransaction.flush()
        let k: CGFloat = 2
        let w = Int(v.bounds.width * k)
        let h = Int(v.bounds.height * k)
        let c = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: k, y: k)
        c.setFillColor(th.base.cgColor)
        c.fill(v.bounds)
        // Composite the CoreAnimation canvas world (tiles, shadows, headers, docked stack badge, live pin).
        let host = CALayer()
        host.frame = v.bounds
        v.world.removeFromSuperlayer()
        host.addSublayer(v.world)
        host.render(in: c)
        v.world.removeFromSuperlayer()
        v.lens.addSublayer(v.world)
        if !v.dropBar.isHidden {  // Stack or Swap, above the canvas
            c.saveGState()
            c.translateBy(x: v.dropBar.frame.minX, y: v.dropBar.frame.minY)
            v.dropBar.render(in: c)
            c.restoreGState()
        }
        // Composite visible AppKit chrome subviews (toolbar, map, Zen pill, PickBar, Switcher modal).
        for sub in v.subviews
        where !sub.isHidden && sub.alphaValue > 0.01 && sub.bounds.width > 0 && sub.bounds.height > 0 {
            guard
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(sub.bounds.width * k),
                    pixelsHigh: Int(sub.bounds.height * k), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { continue }
            rep.size = sub.bounds.size
            sub.cacheDisplay(in: sub.bounds, to: rep)
            if let img = rep.cgImage {
                c.saveGState()
                c.setAlpha(sub.alphaValue)
                c.draw(img, in: sub.frame)
                c.restoreGState()
            }
        }
        try? NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: path))
    }
    let wasSolid = drawSolid
    drawSolid = true
    defer { drawSolid = wasSolid }
    for (tag, theme) in [("dark", "Graphite"), ("light", "Paper")] {
        UserDefaults.standard.setVolatileDomain(["theme": theme], forName: UserDefaults.argumentDomain)
        let win = CanvasWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: .borderless, backing: .buffered,
            defer: false)
        win.isReleasedWhenClosed = false
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        win.contentView = v
        v.makeMap()
        v.paintInk(Settings.shared.theme)
        let specs: [(CGSize, CGPoint, String)] = [
            (CGSize(width: 1280, height: 800), CGPoint(x: 0, y: 0), "Docs"),
            (CGSize(width: 1280, height: 800), CGPoint(x: 0, y: 0), "Notes"),
            (CGSize(width: 1120, height: 760), CGPoint(x: 1380, y: 0), "Code"),
            (CGSize(width: 390, height: 780), CGPoint(x: 2220, y: 0), "Player"),
        ]
        var tiles: [Tile] = []
        for (i, sp) in specs.enumerated() {
            let t = v.add(id: CGWindowID(100 + i), window: nil2(), size: sp.0, centre: sp.1, appearing: false)
            t.tabTitle = sp.2
            t.number = i + 1
            t.keyText.string = "\(i + 1)"
            t.layer.contents = mockup(i, sp.0)
            t.layer.backgroundColor = nil
            t.staged = true
            tiles.append(t)
        }
        v.stack([tiles[1]], onto: tiles[0])
        v.togglePinLive(tiles[2])
        v.cam = v.allView()!
        v.apply()
        v.focus = tiles[2]
        v.hover(tiles[2])
        for t in tiles {
            v.name(t)
            v.layoutLabel(t)
        }
        v.layoutMap()
        v.layoutShelf()
        v.fadeBars()
        snap(v, "\(dir)/ui-canvas-\(tag).png")

        // A window held over another: Stack or Swap
        for (name, side) in [("stack", -60.0), ("swap", 60.0)] {
            let sv = CanvasView(frame: v.frame)
            sv.wantsLayer = true
            sv.piles = []
            var pair: [Tile] = []
            for (i, r) in [
                CGRect(x: 0, y: 0, width: 1080, height: 760), CGRect(x: 1104, y: 392, width: 560, height: 368),
                CGRect(x: 1104, y: 0, width: 560, height: 368),
            ].enumerated() {
                let t = sv.add(
                    id: CGWindowID(300 + i), window: nil2(), size: r.size, centre: CGPoint(x: r.midX, y: r.midY),
                    appearing: false)
                t.tabTitle = ["Docs", "Notes", "Player"][i]
                t.layer.contents = mockup(i, r.size)
                t.layer.backgroundColor = nil
                t.staged = true
                sv.name(t)
                pair.append(t)
            }
            sv.cam = sv.allView()!
            sv.apply()
            let mid = sv.cam.toView(CGRect(origin: pair[0].layer.position, size: .zero)).origin
            sv.dragBegin(pair[1])
            sv.dragBy(
                CGPoint(x: -760 * sv.cam.scale, y: -260 * sv.cam.scale), free: false,
                hand: CGPoint(x: mid.x + side, y: mid.y))
            snap(sv, "\(dir)/ui-drop-\(name)-\(tag).png")
        }

        // Zen Mode idle capsule
        v.setZen(true, animated: false)
        snap(v, "\(dir)/ui-zen-idle-\(tag).png")

        // Zen Mode capsule with active music indicator + lock indicator
        v.setLock([.pan, .zoom])
        v.zenPill?.update(music: true, locked: true, theme: Settings.shared.theme)
        v.layoutZen()
        snap(v, "\(dir)/ui-zen-active-\(tag).png")
        v.setLock([])
        v.setZen(false, animated: false)

        if tag == "dark" {
            // Centered toolbar layout (clears bottom-left vertical tabs)
            UserDefaults.standard.setVolatileDomain(
                ["theme": theme, "toolbarPlace": "Top"], forName: UserDefaults.argumentDomain)
            v.layoutToolbar()
            v.layoutClock()
            snap(v, "\(dir)/ui-toolbar-top-dark.png")
            UserDefaults.standard.setVolatileDomain(
                ["theme": theme, "showMap": true, "toolbarPlace": "Top"], forName: UserDefaults.argumentDomain)
            v.layoutMap()
            v.shapeMap()
            v.fadeBars()
            snap(v, "\(dir)/ui-map-topright-dark.png")
            UserDefaults.standard.setVolatileDomain(["theme": theme], forName: UserDefaults.argumentDomain)
            v.layoutToolbar()
            v.layoutClock()

            // Multi-select PickBar
            v.choose([tiles[0].id, tiles[2].id])
            snap(v, "\(dir)/ui-pickbar-dark.png")
            v.choose([])
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        // Spotlight Switcher modal in both themes
        v.openSwitcher()
        snap(v, "\(dir)/ui-switcher-\(tag).png")
        v.closeModal(animated: false)

        // Close-up 1:1 Tile chrome strip (focus ring, browser mark, monogram, badge, hover buttons)
        let stripTile = tiles[2]
        v.cam = Camera(
            scale: 1.0, offset: CGPoint(x: 40 - stripTile.layer.frame.minX, y: 40 - stripTile.layer.frame.minY))
        v.apply()
        v.focus = stripTile
        v.hover(stripTile)
        v.name(stripTile)
        v.layoutStrip(stripTile)
        v.layoutLabel(stripTile)
        v.layoutRing()
        snap(v, "\(dir)/ui-tile-chrome-\(tag).png")
        win.contentView = nil
    }
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
}

/// Settings: every key keeps a good value, refuses a bad one, tells the canvas once, and its default is one of its
/// own values.
func renderSwitches() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "setting:", s) }
    UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
    defer {
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    }
    let s = Settings(MemoryDefaults())
    var heard: [String] = []
    let token = NotificationCenter.default.addObserver(forName: Settings.changed, object: s, queue: nil) {
        heard.append($0.userInfo?["key"] as? String ?? "")
    }
    defer { NotificationCenter.default.removeObserver(token) }
    let values: [String: [String]] = [
        "theme": Theme.all.map(\.name), "gridStyle": GridStyle.allCases.map(\.rawValue), "hotKeyMods": Settings.mods,
        "haptics": Settings.feels, "liveWindows": Settings.lives, "saverEvery": Settings.everies,
        "halftoneAt": ["0.250,0.750", "1.000,0.000"], "toolbarPlace": Settings.toolbarPlaces,
        "focusBackdrop": Settings.focusBackdrops,
        "browserEngines": Settings.browserEngineOptions, "switcherScope": Settings.switcherScopes,
        "soundVolume": (0...100).map(String.init), "bgParallax": (0...100).map(String.init),
        "glassStrength": (0...100).map(String.init), "glassTint": (0...100).map(String.init),
        "bgVariant": (0...7).map(String.init), "bgLightAngle": [""] + (0...360).map(String.init),
    ].merging(Settings.looks) { $1 }
    // a login item is a lasting change to the Mac
    for (k, def) in Settings.defaults.sorted(by: { $0.key < $1.key }) where k != "openAtLogin" {
        if let was = def as? Bool {
            heard = []
            s.set(k, !was)
            let one = heard == [k] && s.bool(k) == !was
            s.set(k, !was)
            ok("\(k): turns, is heard once, and the same value wakes no one", one && heard == [k])
            ok("\(k): garbage refused", !s.set(k, "maybe") && s.bool(k) == !was)
            s.set(k, was)
        } else if let all = values[k] {
            for x in all.reversed() { ok("\(k) = \(x)", s.set(k, x) && s.string(k) == x) }
            ok("\(k): garbage refused", !s.set(k, "nonsense") && s.string(k) == all[0])
        }
    }
    ok("gradient: garbage refused", !s.set("gradient", "red"))
    ok(
        "disabledBrowsers: normalizes and round-trips",
        s.set("disabledBrowsers", " org.mozilla.firefox , com.brave.Browser,org.mozilla.firefox ")
            && s.string("disabledBrowsers") == "com.brave.Browser,org.mozilla.firefox"
            && s.set("disabledBrowsers", "") && s.string("disabledBrowsers") == "")
    ok(
        "captureFolder: accepts absolute path, refuses relative path, clears cleanly",
        s.set("captureFolder", "/tmp") && s.string("captureFolder") == "/tmp"
            && !s.set("captureFolder", "relative/path") && s.string("captureFolder") == "/tmp"
            && s.set("captureFolder", "") && s.string("captureFolder") == "")
    ok(
        "canvasApps: normalizes, refuses excluded IDs, and clears cleanly",
        s.set("canvasApps", " com.apple.Notes , com.apple.TextEdit,com.apple.Notes ")
            && s.string("canvasApps") == "com.apple.Notes,com.apple.TextEdit"
            && !s.set("canvasApps", "com.apple.finder")
            && s.string("canvasApps") == "com.apple.Notes,com.apple.TextEdit"
            && s.set("canvasApps", "") && s.string("canvasApps") == "")
    let all = Set(Settings.defaults.keys)
    let named = Set(values.keys).union([
        "gradient", "newWindowProfile", "disabledBrowsers", "captureFolder", "canvasApps",
    ]).union(
        Settings.defaults.filter { $0.value is Bool }.keys)
    ok("every setting is in this test: \(all.subtracting(named).sorted())", all.subtracting(named).isEmpty)

    // Typed SettingKey round-trip + DisplayGate single clock + Scene reused-windowID guard.
    var typedHeard: [SettingKey] = []
    let typedToken = NotificationCenter.default.addObserver(forName: Settings.changed, object: s, queue: nil) {
        if let tk = $0.userInfo?["settingKey"] as? SettingKey { typedHeard.append(tk) }
    }
    defer { NotificationCenter.default.removeObserver(typedToken) }
    ok("typed SettingKey set/bool round-trip", s.set(.showMap, true) && s.bool(.showMap) && typedHeard == [.showMap])
    s.set(.showMap, false)
    typedHeard.removeAll()
    let closeDefaultOn = s.bool(.confirmCloseMultiTab)
    let closeRoundTrip =
        s.set(.confirmCloseMultiTab, false) && !s.bool(.confirmCloseMultiTab)
        && s.set(.confirmCloseMultiTab, true) && s.bool(.confirmCloseMultiTab)
        && typedHeard == [.confirmCloseMultiTab, .confirmCloseMultiTab]
    ok("confirmCloseMultiTab defaults true and round-trips via SettingKey", closeDefaultOn && closeRoundTrip)

    let savedGate = DisplayGate.lastChange
    DisplayGate.markChanged(at: 100.0)
    ok(
        "DisplayGate single clock enforces 2.6 s quiet window",
        !DisplayGate.isQuiet(at: 102.0) && DisplayGate.isQuiet(at: 102.7)
            && abs(DisplayGate.remaining(at: 101.6) - 1.0) < 0.01)
    // full screen after the permissions, and from Settings: a second change during the wait starts the wait again
    var changes = 0
    DisplayGate.lastChange = CACurrentMediaTime() - DisplayGate.quietSeconds + 0.1
    DisplayGate.whenQuiet { changes += 1 }
    let atOnce = changes
    DisplayGate.lastChange = CACurrentMediaTime() - DisplayGate.quietSeconds + 0.5
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let during = changes
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    let after = changes
    DisplayGate.whenQuiet { changes += 1 }
    ok(
        "DisplayGate.whenQuiet waits again after a change in its wait, runs once, and at once when quiet",
        atOnce == 0 && during == 0 && after == 1 && changes == 2)
    // the green button and Control-Command-F: counted, never really in full screen
    final class CountingWindow: CanvasWindow {
        var toggles = 0
        override func toggleNow(_ sender: Any?) {
            toggles += 1
            DisplayGate.markChanged()
        }
    }
    let w = CountingWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    w.isReleasedWhenClosed = false
    DisplayGate.lastChange = CACurrentMediaTime() - DisplayGate.quietSeconds + 0.2
    w.toggleFullScreen(nil)
    w.toggleFullScreen(nil)
    let early = w.toggles
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    let once = w.toggles
    DisplayGate.lastChange = CACurrentMediaTime() - DisplayGate.quietSeconds - 1
    w.toggleFullScreen(nil)
    ok(
        "full screen by hand waits for the last display change, two presses are one, and at once when quiet",
        early == 0 && once == 1 && w.toggles == 2)
    DisplayGate.lastChange = CACurrentMediaTime() - DisplayGate.quietSeconds + 0.15
    w.toggleFullScreen(nil)
    let wasWaiting = w.isWaitingForFullScreen
    w.cancelPendingFullScreen()
    let clearedWaiting = !w.isWaitingForFullScreen
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    let cancelledHeld = w.toggles == 2
    DisplayGate.lastChange = CACurrentMediaTime() - DisplayGate.quietSeconds - 1
    w.toggleFullScreen(nil)
    ok(
        "CanvasWindow.cancelPendingFullScreen cancels an in-flight DisplayGate wait so a revive toggle is not dropped",
        wasWaiting && clearedWaiting && cancelledHeld && w.toggles == 3)
    DisplayGate.lastChange = savedGate

    let dummyA = Tile(id: 101, window: nil2(), size: CGSize(width: 800, height: 600), origin: .zero)
    let dummyB = Tile(id: 202, window: nil2(), size: CGSize(width: 800, height: 600), origin: .zero)
    let savedSceneTile = SceneTile(
        fingerprint: TileFingerprint(
            lastWindowID: 101, appName: "Music App", profile: nil, domain: "music.example", customName: nil,
            titleTokens: ["playlist"], incognito: false),
        x: 0, y: 0, zoom: 1, width: 800, height: 600, colour: nil, customName: nil, pinnedLive: false, stackGroup: nil)
    let wrongReusedFP = TileFingerprint(
        lastWindowID: 101, appName: "Notes App", profile: nil, domain: "notes.example", customName: nil,
        titleTokens: ["journal"], incognito: false)
    let rightMovedFP = TileFingerprint(
        lastWindowID: 202, appName: "Music App", profile: nil, domain: "music.example", customName: nil,
        titleTokens: ["playlist"], incognito: false)
    let matched = matchSceneTiles(
        [savedSceneTile], to: [dummyA, dummyB], fingerprints: [101: wrongReusedFP, 202: rightMovedFP])
    ok(
        "matchSceneTiles prefers app/domain identity over reused CGWindowID",
        matched.count == 1 && matched[0].1.id == 202)

    // Rapid mid-morph reversal clears in-flight morphHold and bumps morphGen cleanly.
    let vMorph = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    let mt = vMorph.add(id: 901, window: nil2(), size: CGSize(width: 480, height: 700), centre: .zero)
    let blankImg = CGContext(
        data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        .makeImage()!
    mt.morphGen = 3
    mt.morphHold = MorphHold(
        gen: 3, target: CGSize(width: 1200, height: 800), snap: blankImg, expanding: true, firstSig: nil,
        at: CACurrentMediaTime())
    vMorph.full = (mt.id, CGSize(width: 480, height: 700))
    vMorph.endFull()
    ok(
        "endFull cancels in-flight morphHold and bumps morphGen",
        mt.morphHold == nil && mt.morphGen == 4 && vMorph.full == nil)

    // Tileless track media key guard: never emit system media key when another track plays.
    let tileless = Track(title: "Album", by: "Artist", app: "com.example.music", tile: nil, on: true)
    let otherPlaying = Track(title: "Video", by: "", app: "com.google.Chrome", tile: 42, on: true)
    let otherPaused = Track(title: "Video", by: "", app: "com.google.Chrome", tile: 42, on: false)
    ok(
        "canSendTilelessMediaKey blocks media key when another track plays",
        !vMorph.canSendTilelessMediaKey(trackKey: tileless.key, playing: [tileless, otherPlaying])
            && vMorph.canSendTilelessMediaKey(trackKey: tileless.key, playing: [tileless, otherPaused]))

    // Lid-close / wake guard: never drop a virtual main display unless lid is open, a real display is active,
    // and the 12 s wake window has elapsed.
    ok(
        "mayDropMainStage blocks dropping last display behind closed lid, without real display, or during wake",
        !mayDropMainStage(lidClosed: true, hasReal: true, sinceWake: 100)
            && !mayDropMainStage(lidClosed: false, hasReal: false, sinceWake: 100)
            && !mayDropMainStage(lidClosed: false, hasReal: true, sinceWake: 5)
            && mayDropMainStage(lidClosed: false, hasReal: true, sinceWake: 12))

    // Halftone Retina baking + smooth filtering to prevent moire flicker during macOS Space swipes.
    let baked = Backgrounds.backdrop(.named("Halftone"), size: CGSize(width: 100, height: 60), cell: 1, scale: 2)
    ok("Halftone backdrop bakes crisp 2x native pixel blocks", baked?.width == 200 && baked?.height == 120)
    UserDefaults.standard.setVolatileDomain(["theme": "Halftone"], forName: UserDefaults.argumentDomain)
    let backing = vMorph.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    vMorph.picKey =
        "Halftone  \(Int(vMorph.bounds.width))x\(Int(vMorph.bounds.height)) 1.0 @\(Int(backing))x 0.0,0.0"
    vMorph.picture = baked
    vMorph.applyTheme(animated: false)
    ok(
        "Halftone layer uses linear/trilinear filtering for Space swipes",
        vMorph.backdrop.magnificationFilter == .linear && vMorph.backdrop.minificationFilter == .trilinear)
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)

    // Mid-flight smoothness regression: zooming into a tile that already has a picture performs zero SCStream
    // reconfigurations, stops any parallax spring link, and defers GPU neighbor haze until landing.
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "focusBackdrop": "Blur"], forName: UserDefaults.argumentDomain)
    let vFlight = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    let fA = vFlight.add(id: 951, window: nil2(), size: CGSize(width: 420, height: 700), centre: .zero)
    let fB = vFlight.add(
        id: 952, window: nil2(), size: CGSize(width: 420, height: 700), centre: CGPoint(x: 500, y: 0))
    fA.layer.contents = blankImg
    fB.layer.contents = blankImg
    fA.lod = LOD(res: 0.25, fps: 10)
    fA.wanted = LOD(res: 1.0, fps: 120)
    fB.lod = LOD(res: 0.25, fps: 10)
    fB.wanted = LOD(res: 0.5, fps: 20)
    vFlight.focus = fA
    vFlight.cam = vFlight.allView()!
    vFlight.haze.contents = nil
    vFlight.glide(to: vFlight.tileView(fA))
    vFlight.streamsCheckDue = true
    Tile.reconfigs = 0
    _ = vFlight.stepStreams(now: CACurrentMediaTime(), most: 6)
    ok("glide stops independent parallax spring display link", !Backgrounds.isParallaxSpringRunning)
    ok(
        "flight defers Near-Full blur haze upload until landing while revealing shade immediately",
        vFlight.nearShaded?.id == fA.id && vFlight.haze.contents == nil)
    ok("stepStreams performs zero SCStream reconfigs mid-flight when tile has a picture", Tile.reconfigs == 0)
    vFlight.fly = nil
    fA.wanted = LOD(res: 1.0, fps: 120)
    vFlight.streamsCheckDue = true
    _ = vFlight.stepStreams(now: CACurrentMediaTime(), most: 6)
    ok("stepStreams reconciles stream after landing (fly == nil)", Tile.reconfigs >= 1)
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)

    // Pictures: as sharp as the window, and every frame of the stream.
    ok(
        "a fast stream has the pictures for a full queue, a still one has one on the screen and one to draw into",
        Tile.pool(stageHz) >= 6 && Tile.pool(20) == 3 && Tile.pool(1) == 2)
    ok(
        "a tile and the backdrop stay sharp when they are shown smaller",
        mt.layer.minificationFilterBias == -0.75 && vMorph.backdrop.minificationFilterBias == -0.75)
    func paper(_ w: Int, _ h: Int, _ ink: [CGRect]) -> IOSurface {
        let s = IOSurface(properties: [
            .width: w, .height: h, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ])!
        s.lock(options: [], seed: nil)
        memset(s.baseAddress, 0xFF, s.allocationSize)
        for r in ink {
            for y in Int(r.minY)..<Int(r.maxY) {
                memset(s.baseAddress + y * s.bytesPerRow + Int(r.minX) * 4, 0, Int(r.width) * 4)
            }
        }
        s.unlock(options: [], seed: nil)
        return s
    }
    // after a wake macOS gave a picture that locks well and has no memory behind it: reading it ended the app
    let none = EmptyPicture(properties: [
        .width: 1722, .height: 2170, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
    ])!
    let sides = (w: 1722, h: 2170, at: [CGPoint(x: 0.5, y: 0.5)])
    ok(
        "a picture with no memory behind it is not read",
        none.lockedPixels() == nil && mt.testDigestChange(none) == 0
            && Tile.change(none, paper(1722, 2170, []), 0, every: 8) == 0
            && Tile.change(paper(1722, 2170, []), none, 0, every: 8) == 0 && !Tile.gap(none, sides) && !mt.flat(none)
            && copyPicture(none) == nil)
    let filled = paper(1722, 2170, [])
    ok(
        "and one that has it is, and is unlocked again",
        filled.lockedPixels() != nil && filled.unlock(options: .readOnly, seed: nil) == kIOReturnSuccess
            && copyPicture(filled) != nil)
    var missed = 0
    for y in 1000..<1064 {  // an underline 1 point high
        _ = mt.testDigestChange(paper(3456, 2234, []))
        if mt.testDigestChange(paper(3456, 2234, [CGRect(x: 400, y: y, width: 300, height: 2)])) == nil { missed += 1 }
    }
    ok("a line 1 point high is a change at each of 64 heights", missed == 0)
    missed = 0
    for x in stride(from: 100, to: 700, by: 25) {  // a caret that moved
        for by in [32, 64, 96] {
            _ = mt.testDigestChange(paper(1200, 900, [CGRect(x: x, y: 300, width: 2, height: 36)]))
            if mt.testDigestChange(paper(1200, 900, [CGRect(x: x + by, y: 300, width: 2, height: 36)])) == nil {
                missed += 1
            }
        }
    }
    ok("a caret that moved sideways is a change", missed == 0)
    let full = paper(3456, 2160, [CGRect(x: 1728, y: 1080, width: 2, height: 2)])
    if let (copy, w, h) = copyPicture(full, contentsRect: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)),
        let c = copy as? IOSurface
    {
        c.lock(options: .readOnly, seed: nil)
        let ink = c.baseAddress.load(as: UInt32.self)
        let white = c.baseAddress.load(fromByteOffset: 8, as: UInt32.self)
        c.unlock(options: .readOnly, seed: nil)
        ok("a saved picture keeps every pixel of its part", w == 1728 && h == 1080 && ink == 0 && white == .max)
    } else {
        ok("a saved picture keeps every pixel of its part", false)
    }
    let big = CGSize(width: 1200, height: 800)
    mt.tabTitle = "Page"
    func snapOf(_ w: Int) -> TileSnap {
        TileSnap(image: blankImg, px: (w, w * 2 / 3), size: big, title: "Page", appName: nil, at: CACurrentMediaTime())
    }
    ok(
        "a saved picture with fewer pixels than the window is not stretched over it",
        !vMorph.snapMatches(snapOf(1280), target: big, tile: mt)
            && vMorph.snapMatches(snapOf(2400), target: big, tile: mt))

    // A page that has not answered keeps its hold; one ended early goes back to its real shape.
    let real = mt.size
    vMorph.fly = nil
    mt.layer.contents = blankImg
    mt.want = big
    vMorph.startOptimisticMorph(mt, target: big, snap: snapOf(2400))
    RunLoop.main.run(until: Date().addingTimeInterval(0.8))
    ok("a page still at work keeps the hold, and its size is not guessed", mt.morphHold != nil && mt.size == real)
    vMorph.full = (mt.id, real)
    vMorph.endFull()
    ok(
        "a focus ended early puts the frame back to the window's own shape",
        mt.morphHold == nil && abs(mt.layer.bounds.width - (real.width * mt.zoom).rounded()) <= 1)
    mt.want = nil

    // The window a tap takes you back to is sharp in the overview.
    let vMany = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    for i in 0..<9 {
        let t = vMany.add(
            id: CGWindowID(970 + i), window: nil2(), size: big,
            centre: CGPoint(x: CGFloat(i % 3) * 1300, y: CGFloat(i / 3) * 900))
        t.lod = LOD(res: 0.25, fps: 10)
    }
    vMany.focus = vMany.tiles[970]
    vMany.cam = vMany.allView()!
    vMany.updateLOD(force: true)
    ok(
        "the window you go back to keeps every pixel in the overview, the others do not",
        vMany.tiles[970]?.wanted.res == 1 && (vMany.tiles[974]?.wanted.res ?? 1) < 1)

    // Keys typed while the keyboard is on its way wait for it.
    func key(_ c: String, _ m: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: 0, context: nil,
            characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: 0)!
    }
    ok("a key with no flight is not held", !vMany.holdKey(key("a")))
    vMany.afterFlight = {}
    ok(
        "a key typed in the flight is held, a command is not",
        vMany.holdKey(key("a")) && !vMany.holdKey(key("a", .command)))
    vMany.focus = vMany.tiles[971]
    let heldA = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
    vMany.heldKeys = [heldA]
    vMany.heldFor = vMany.tiles[970]
    let repeated = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: true, keyCode: 36)!
    _ = vMany.holdKey(key("b"))
    ok("keys for the window before do not go to the next one", !vMany.heldKeys.contains { $0 === heldA })
    vMany.heldKeys = []
    ok("a Return still held down is not typed into the page", !vMany.holdKey(repeated))
    vMany.afterFlight = nil
    ok(
        "a refused stream is asked for again 3 times, not for ever",
        (0...5).map(Tile.mayAskAgain(refused:))
            == [false, true, true, true, false, false])

    // Parallax: a move keeps the pointer's place, and the spring that writes the old camera stops.
    vMany.depthPointer = CGPoint(x: 0.9, y: 0.1)
    vMany.backdrop.addSublayer(CALayer())
    vMany.steering = (vMany.cam, vMany.cam, 0, 0)
    vMany.layoutDepth()
    ok(
        "a pan does not put the backdrop back to the middle",
        vMany.depthPointer == CGPoint(x: 0.9, y: 0.1) && !Backgrounds.isParallaxSpringRunning)
    vMany.steering = nil

    // The small player is looked for only where a window can be one.
    func listed(_ layer: Int, _ w: Int, _ h: Int) -> [String: Any] {
        [
            kCGWindowLayer as String: layer, kCGWindowOwnerPID as String: pid_t(77),
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": w, "Height": h],
        ]
    }
    ok(
        "only a floating window of a small player's size asks more",
        pipOwner(listed(3, 480, 270)) == 77 && pipOwner(listed(0, 480, 270)) == nil
            && pipOwner(listed(3, 1600, 1000)) == nil)

    ok(
        "a paused player with an old mark shows no pill, one whose button plays does",
        !earlyPill(own: nil, newMark: false) && !earlyPill(own: false, newMark: true)
            && earlyPill(own: true, newMark: false) && earlyPill(own: nil, newMark: true))
    ok(
        "a toast's names stay out of the log",
        unnamed("Saved scene \"Private\"") == "Saved scene " && unnamed("Copied") == "Copied")

    // Desktop: your own desktop picture, each pixel where it is on the screen.
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    ok(
        "a full screen canvas shows the whole desktop picture, a window its own part",
        Backgrounds.deskPart(screen, screen: screen) == CGRect(x: 0, y: 0, width: 1, height: 1)
            && Backgrounds.deskPart(CGRect(x: 432, y: 0, width: 864, height: 1117), screen: screen)
                == CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
    )
    ok(
        "Desktop has dark text on a light picture and white on a dark one",
        Theme.named("Desktop").isDesktop && Theme.desktop(light: true).light && !Theme.desktop(light: false).light
            && contrast(Theme.desktop(light: true).ink, 1, on: Theme.desktop(light: true).base) > 4.5)
    // red, with blue at the top right
    let two = CGContext(
        data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    two.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    two.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
    two.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    two.fill(CGRect(x: 100, y: 50, width: 100, height: 50))
    let see = CALayer()
    see.frame = CGRect(x: 0, y: 0, width: 100, height: 50)
    see.contents = two.makeImage()
    see.contentsRect = Backgrounds.deskPart(
        CGRect(x: 100, y: 50, width: 100, height: 50), screen: CGRect(x: 0, y: 0, width: 200, height: 100))
    let shot = CGContext(
        data: nil, width: 100, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    see.render(in: shot)
    let px = shot.data!.assumingMemoryBound(to: UInt8.self) + 25 * shot.bytesPerRow + 50 * 4
    ok("a window at the top right shows the top right of the picture", px[2] > 200 && px[0] < 50)

    // Launch: the window's own picture stands in for it until the live one comes.
    ok(
        "a launch picture fills the tile from its top left with no stretch",
        fillPart(CGSize(width: 1000, height: 500), into: CGSize(width: 500, height: 500))
            == CGRect(x: 0, y: 0, width: 0.5, height: 1)
            && fillPart(CGSize(width: 500, height: 1000), into: CGSize(width: 500, height: 500))
                == CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
    )
    for i in 0..<50 {
        let far = vMany.placeholder(at: CGPoint(x: i % 2 == 0 ? 0 : 90_000, y: 0), "Page", title: "Page")
        far.expect = CGWindowID(5000 + i)
        if !vMany.loaders.contains(where: { $0 === far }) { vMany.loaders.append(far) }
    }
    let due = vMany.sneakDue()
    ok(
        "50 saved windows: at most 12 pictures, only of those in view",
        due.count == 12 && due.allSatisfy { $0.expect % 2 == 0 })
    vMany.loaders.first { $0.expect == 5000 }?.sneak = CALayer()
    ok(
        "a window that has its picture is not asked for again, one on Stage Manager's shelf is",
        !vMany.sneakDue().contains { $0.expect == 5000 } && onShelf(CGSize(width: 132, height: 176))
            && !onShelf(CGSize(width: 1570, height: 1041)))
    vMany.loaders.forEach(vMany.dropLayers)
    vMany.loaders = []
    let ph = vMany.placeholder(at: .zero, "Page", title: "Page")
    vMany.sneak(blankImg, over: ph)
    let taker = vMany.add(id: 990, window: nil2(), size: big, centre: .zero)
    let sneaked = ph.sneak
    vMany.takeOver(ph, by: taker)
    ok(
        "it moves to the real tile at that tile's size",
        sneaked != nil && taker.sneak === sneaked && sneaked?.superlayer === taker.layer
            && sneaked?.frame == taker.layer.bounds)
    vMany.firstPicture(taker)
    ok("and goes with the first live picture", taker.sneak == nil && sneaked?.superlayer == nil)

    ok(
        "Desktop takes the picture of the Space you see only when the canvas is on it",
        deskIsHere(active: true, full: false) && deskIsHere(active: false, full: true)
            && !deskIsHere(active: false, full: false))
    let text = CALayer()
    vMany.halo(text, .desktop(light: false))
    let shaded = text.shadowOpacity > 0.5 && text.shouldRasterize
    vMany.halo(text, .named("Paper"))
    ok("text stands on a shade on your own picture, and on no other theme", shaded && text.shadowOpacity == 0)

    // An update that fails at any step leaves a whole app, and opens it.
    func update(failing: Int) -> (app: String, opened: Bool) {
        let fm = FileManager.default
        let d = fm.temporaryDirectory.appendingPathComponent("chukki-swap-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: d) }
        for (n, v) in [("bin", ""), ("app/Contents", "old"), ("stage/new/Contents", "new")] {
            try? fm.createDirectory(at: d.appendingPathComponent(n), withIntermediateDirectories: true)
            if !v.isEmpty {
                try? v.write(to: d.appendingPathComponent(n + "/v"), atomically: true, encoding: .utf8)
            }
        }
        let bin = [
            "ditto":
                "n=$(cat \(d.path)/n 2>/dev/null || echo 0); n=$((n + 1)); echo $n >\(d.path)/n; [ $n = \(failing) ] && exit 1; cp -R \"$1\" \"$2\"",
            "codesign": "for a; do :; done; [ -f \"$a/Contents/v\" ] && [ ! -e \"$a/Contents.new\" ]", "sleep": ":",
            "open": "touch \(d.path)/opened",
        ]
        for (n, v) in bin {
            let f = d.appendingPathComponent("bin/" + n)
            try? ("#!/bin/sh\n" + v + "\n").write(to: f, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.environment = ["PATH": d.path + "/bin:/usr/bin:/bin"]
        p.arguments =
            ["-c", Updates.swapScript, "update", "99999999"] + ["/stage/new", "/app", "/stage"].map { d.path + $0 }
        try? p.run()
        p.waitUntilExit()
        let v = try? String(contentsOf: d.appendingPathComponent("app/Contents/v"), encoding: .utf8)
        return (v ?? "none", fm.fileExists(atPath: d.path + "/opened"))
    }
    let runs = (0...2).map { update(failing: $0) }
    ok(
        "an update with a full disk leaves the old app and opens it (\(runs.map(\.app)))",
        runs.map(\.app) == ["new", "old", "old"] && runs.allSatisfy(\.opened))

    // A calm Mac: nothing heavy on a Desktop swipe, no wait for a player, no picture of a wrong shape.
    ok(
        "a sound is heard from the call macOS makes at its start, not from the one it never makes",
        SoundWatch.told.contains { $0.mSelector == kAudioProcessPropertyIsRunning }
            && !SoundWatch.told.contains { $0.mSelector == kAudioProcessPropertyIsRunningOutput })
    let w1 = URL(fileURLWithPath: "/a.heic")
    ok(
        "a swipe takes no new picture of the wallpaper, another wallpaper or half an hour does",
        !wallDue(seen: w1, now: w1, age: 60) && wallDue(seen: w1, now: URL(fileURLWithPath: "/b.heic"), age: 60)
            && wallDue(seen: w1, now: w1, age: 1801) && wallDue(seen: nil, now: w1, age: 0))
    ok(
        "the small bars move at 30 a second, the open card's at 60",
        Equalizer.pace(0).maximum == 30 && Equalizer.pace(1).maximum == 60)

    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "focusBackdrop": "Blur"], forName: UserDefaults.argumentDomain)
    let vc = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    let near = vc.add(id: 9601, window: nil2(), size: CGSize(width: 420, height: 700), centre: .zero)
    let beside = vc.add(
        id: 9602, window: nil2(), size: CGSize(width: 420, height: 700), centre: CGPoint(x: 500, y: 0))
    near.layer.contents = blankImg
    beside.layer.contents = blankImg
    vc.focus = near
    vc.cam = vc.allView()!
    vc.haze.contents = nil
    vc.glide(to: vc.tileView(near))
    let until = Date().addingTimeInterval(2)
    while vc.haze.contents == nil, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    ok("the window beside is blurred on the way in, not after the landing", vc.haze.contents != nil && vc.fly != nil)
    vc.fly = nil

    // The launch picture keeps its shape while its tile grows into the window's real size.
    let saved = vc.add(id: 9603, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: 0, y: 900))
    vc.sneak(blankImg, over: saved)
    vc.frameTile(saved, CGRect(x: 0, y: 900, width: 900, height: 300))
    let sn = saved.sneak!
    let shape =
        sn.contentsRect.width * CGFloat(blankImg.width) / (sn.contentsRect.height * CGFloat(blankImg.height))
    ok(
        "a launch picture is cut again for a new size, never stretched",
        sn.frame == saved.layer.bounds && abs(shape - 3) < 0.05)

    // A window whose size changed paints before anything covers it.
    ok("a window at rest may be covered", vc.painted(near))
    vc.newShape(near)
    ok("one that just changed its size may not", !vc.painted(near))
    near.shapedAt = 0
    vc.setSaver(near, true)
    ok("a picture from a painted window stands", !near.halfPainted)
    vc.setSaver(near, false)
    near.shapedAt = CACurrentMediaTime()
    vc.setSaver(near, true)
    ok("one from a half painted window is taken again", near.halfPainted)
    sharpWaiting(ok)
    focusScanoutChecks(ok)
    focusCrispnessChecks(ok)
    wsLaunchSafetyChecks(ok)
    pageFullOriginsChecks(ok)
    layoutCameraAndPageFullEdgeChecks(ok)
    tileCornerBackgroundChecks(ok)
    interopAndScreenshotChecks(ok)
    exposeAndTelemetryPerfChecks(ok)

    // A video stopped and another tab came to the front: its title is not what played.
    let clip = vc.add(id: 9605, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: 0, y: 2400))
    clip.tabTitle = "A clip (1)"
    vc.setMedia(clip, .audio)
    clip.soundAt = CACurrentMediaTime() - 9
    vc.layoutPlay()
    vc.setMedia(clip, .quiet)
    vc.playHeld.insert(clip.id)
    func shows() -> Bool { vc.playing.contains { $0.tile == clip.id } }
    ok("a video that stopped stays in the player", shows() && clip.playedOn == "A clip")
    clip.tabTitle = "Inbox (1) - a mailbox"
    ok("another tab in front does not take its place there", !shows())
    clip.tabTitle = "A clip (2)"
    ok("back on its page it is there again", shows())
    clip.tabTitle = "Inbox (1) - a mailbox"
    clip.soundOf = "A clip"
    ok("a tab that sounds behind the one in front keeps its own name", shows())
    vc.playHeld.remove(clip.id)

    // A browser that a script started with no window is none of yours.
    let ghost = Process()
    ghost.executableURL = URL(fileURLWithPath: "/bin/sh")
    ghost.arguments = ["-c", "sleep 5", "--headless=new"]
    try? ghost.run()
    ok(
        "a headless browser is known by how it was started",
        startedHeadless(ghost.processIdentifier) && !startedHeadless(getpid()) && !startedHeadless(1))
    ghost.terminate()

    // A ping is no music.
    let rings = vc.add(id: 9604, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: 0, y: 1800))
    rings.tabTitle = "Chat"
    vc.setMedia(rings, .audio)
    ok("a ping is not in the player", rings.media == .audio && !vc.playing.contains { $0.tile == rings.id })
    vc.setMedia(rings, .quiet)
    ok("and is not held there as a paused song", !vc.playHeld.contains(rings.id))
    vc.setMedia(rings, .audio)
    rings.soundAt = CACurrentMediaTime() - 6
    ok("a page that sounds for 5 seconds is", vc.playing.contains { $0.tile == rings.id })
    vc.setMedia(rings, .quiet)
    rings.soundAt = 0
    vc.setMedia(rings, .audio)
    rings.keyOn = true
    ok("a page with its own Pause button is at once", vc.playing.contains { $0.tile == rings.id })

    // Smaller copies of a picture are made only where they are seen.
    let sheet = IOSurface(properties: [
        .width: 840, .height: 1400, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
    ])!
    beside.layer.contents = sheet
    let filters = [2, 1.21, 1.1, 0.5].map { k in
        beside.pickFilter(k)
        return beside.layer.minificationFilter
    }
    ok("no smaller copies above 60% of a picture's size", filters == [.linear, .linear, .trilinear, .trilinear])
    beside.pickFilter(2)
    beside.layer.contents = blankImg
    beside.pickFilter(2)
    ok("a saved picture keeps them", beside.layer.minificationFilter == .trilinear)

    // Two windows change places and sizes, or stack: the hand picks while it holds one over the other.
    let sc = CanvasView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
    let desk = NSWindow(contentRect: sc.frame, styleMask: .borderless, backing: .buffered, defer: false)
    desk.isReleasedWhenClosed = false
    desk.contentView = sc
    sc.piles = []
    let areas = [
        CGRect(x: 0, y: 0, width: 1080, height: 760), CGRect(x: 1104, y: 392, width: 560, height: 368),
        CGRect(x: 1104, y: 0, width: 560, height: 368),
    ]
    let trio = areas.enumerated().map { i, r in
        let t = sc.add(
            id: CGWindowID(9700 + i), window: nil2(), size: CGSize(width: 1200, height: 800),
            centre: CGPoint(x: r.midX, y: r.midY), appearing: false)
        let (c, k) = seat(t.size, in: r, zoom: 1)
        sc.setSize(t, zoom: k, centre: c)
        return t
    }
    sc.cam = sc.allView()!
    sc.apply()
    func at(_ p: CGPoint) -> CGPoint { sc.cam.toView(CGRect(origin: p, size: .zero)).origin }
    func places() -> [CGRect] {
        trio.map { t in
            let (p, s) = (t.layer.position, t.layer.bounds.size)
            return CGRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height)
        }
    }
    func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2
            && abs(a.height - b.height) < 2
    }
    /// The small window held over the large one, the hand `x` points from the large one's middle.
    func hold(_ x: CGFloat, free off: Bool = false) {
        let (a, b) = (trio[1].layer.position, trio[0].layer.position)
        let mid = at(b)
        sc.dragBegin(trio[1])
        sc.dragBy(
            CGPoint(x: (b.x - a.x) * sc.cam.scale, y: (b.y - a.y) * sc.cam.scale), free: off,
            hand: CGPoint(x: mid.x + x, y: mid.y))
    }
    let was = places()
    let view = sc.cam
    hold(100)
    ok(
        "a small window over a large one offers Stack, Split and Swap, the hand on the right picks Swap",
        sc.target === trio[0] && !sc.dropBar.isHidden && sc.dropBar.choice == .swap && !sc.swapGhost.isHidden)
    ok("the frame shows where the large one goes", was[1].insetBy(dx: -2, dy: -2).contains(sc.swapGhost.frame))
    let edge = min(DropBar.part.width, sc.cam.toView(trio[0].layer.frame).width / 3) / 2
    sc.offer(CGPoint(x: at(trio[0].layer.position).x + edge - 3, y: 0))
    ok("a hand that rests at a border changes nothing", sc.dropBar.choice == .swap)
    sc.offer(CGPoint(x: at(trio[0].layer.position).x, y: 0))
    ok(
        "the middle picks Split, its frame with the seam round the window",
        sc.dropBar.choice == .split && !sc.swapGhost.isHidden && !sc.ghostSeam.isHidden)
    sc.offer(CGPoint(x: at(trio[0].layer.position).x - edge - 20, y: 0))
    ok("the left picks Stack, and the frame goes", sc.dropBar.choice == .stack && sc.swapGhost.isHidden)
    sc.offer(CGPoint(x: at(trio[0].layer.position).x + edge + 20, y: 0))
    sc.dragEnd(free: false)
    let now = places()
    ok(
        "Swap: each has the other's place and size, no stack, the same view",
        same(now[0], was[1]) && same(now[1], was[0]) && same(now[2], was[2]) && sc.piles.isEmpty && sc.cam == view
            && sc.dropBar.isHidden && sc.swapGhost.isHidden && sc.target == nil)
    sc.exchange(trio[0], trio[1])
    ok("a second swap puts both back", zip(places(), was).allSatisfy(same))
    sc.exchange(trio[0], trio[1])
    desk.undoManager?.undo()
    ok("and so does Undo", zip(places(), was).allSatisfy(same))

    trio[2].size = CGSize(width: 400, height: 900)
    let tall = seat(trio[2].size, in: was[2], zoom: 1)
    sc.setSize(trio[2], zoom: tall.zoom, centre: tall.centre)
    let odd = places()
    sc.exchange(trio[0], trio[2])
    let turned = places()
    ok(
        "windows of other shapes fit whole into the place",
        turned[2].height <= odd[0].height + 2 && odd[0].insetBy(dx: -2, dy: -2).contains(turned[2])
            && odd[2].insetBy(dx: -2, dy: -2).contains(turned[0]))
    sc.exchange(trio[0], trio[2])
    ok("and go back to where they were", zip(places(), odd).allSatisfy(same))
    ok(
        "never past the real size, where text blurs",
        seat(CGSize(width: 400, height: 300), in: areas[0], zoom: 0.5).zoom == 1)

    hold(100, free: true)
    ok("Command held: no offer", sc.target == nil && sc.dropBar.isHidden)
    sc.dragEnd(free: true)
    ok("the window lies where you put it", sc.piles.isEmpty && same(places()[0], was[0]))
    desk.undoManager?.undo()
    sc.setLock([.arrange])
    hold(100)
    ok("a locked layout offers nothing", sc.target == nil && sc.dropBar.isHidden)
    sc.dragEnd(free: false)
    sc.setLock([])
    desk.undoManager?.undo()
    ok("and the move can be undone", same(places()[1], odd[1]))
    hold(-100)
    sc.dragEnd(free: false)
    ok("Stack still stacks", sc.piles == [[trio[1].id, trio[0].id]])
    let top = trio[1]
    sc.exchange(top, trio[2])
    ok(
        "a stack swaps as one, its cards with it",
        sc.piles == [[top.id, trio[0].id]] && same(places()[2], was[0]) == false
            && hypot(trio[0].layer.position.x - top.layer.position.x, trio[0].layer.position.y - top.layer.position.y)
                < 200
    )
    let names = sc.stackItems(for: top, #selector(CanvasView.swapWithItem(_:)))
    ok(
        "Swap With lists the other windows for the keyboard",
        names.count == 1 && names[0].action == #selector(CanvasView.swapWithItem(_:)))

    // Swap With while you work in a window: the view goes with it.
    sc.unstack(top)
    sc.cam = sc.tileView(trio[2])
    let pick = sc.stackItems(for: trio[2], #selector(CanvasView.swapWithItem(_:)))[0]
    sc.swapWithItem(pick)
    let goal = sc.steering?.to ?? sc.fly?.to ?? sc.cam
    ok("Swap With takes the view along", goal.near(sc.tileView(trio[2])))

    headerDrag(sc, trio[1], ok)

    // A window that waits for its first live picture keeps its launch picture, cut for each new size.
    let wait = vc.add(id: 9605, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: 0, y: 2700))
    vc.sneak(blankImg, over: wait)
    vc.setPaused(wait, .shared)
    ok("a waiting window keeps its launch picture", wait.sneak != nil)
    vc.setPaused(wait, .stale)
    ok("one that stopped does not", wait.sneak == nil)

    // One picture, one meaning: only names of the same thing share a symbol.
    let sameThing: [Set<String>] = [
        ["stack", "stackWith", "stackPicks"], ["lock.view", "lock.pan"], ["arrange", "lock.arrange"],
        ["lock.sizes", "videoSize"],
    ]
    let twice = Dictionary(grouping: Copy.icons.keys) { Copy.icons[$0]! }.values.map(Set.init)
        .filter { ids in ids.count > 1 && !sameThing.contains { ids.isSubset(of: $0) } }
    ok("no two commands share an icon (\(twice.map { $0.sorted() }))", twice.isEmpty)
    ok(
        "a scene's icon is no command's",
        Set(ScenesPanel.iconChoices).isDisjoint(with: Copy.icons.values)
            && ScenesPanel.iconChoices.allSatisfy {
                NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil
            })

    ok(
        "a private Safari window says it is private once",
        CanvasView.cleaned("Docs, Private Browsing", of: "com.apple.Safari") == "Docs"
            && CanvasView.cleaned(nil, of: nil).isEmpty)
    do {
        // The canvas comes back when you, and not a program, bring its browser to the front.
        var hand = LastHand()
        ok("no hand: another program did it", !hand.changedApp(100))
        hand.note(.flagsChanged, 99.8)
        ok("Command-Tab is your hand, for 0.4 s", hand.changedApp(100) && !hand.changedApp(100.3))
        hand.note(.leftMouseUp, 101)
        ok("a click in the Dock is, for 0.7 s", hand.changedApp(101.6) && !hand.changedApp(101.8))
        ok("a key long after the change is not its hand", !hand.changedApp(100.5))
        // With no window of the browser on your screen Command-Tab showed nothing at all.
        let stage = Area(each: [CGRect(x: 1728, y: 1117, width: 3616, height: 1135)])
        func one(_ pid: Int, x: CGFloat, w: CGFloat = 1704, layer: Int = 0) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: pid_t(pid), kCGWindowLayer as String: layer,
                kCGWindowBounds as String: CGRect(x: x, y: 1159, width: w, height: 1041).dictionaryRepresentation,
            ]
        }
        ok(
            "its windows on the hidden display, a menu and another app's are none that you see",
            !showsWindow([one(5, x: 1800), one(5, x: 0, layer: 101), one(6, x: 0)], of: 5, notOn: stage))
        ok("one on your screen is", showsWindow([one(5, x: 1800), one(5, x: 0)], of: 5, notOn: stage))
    }

    do {
        // Command-Space: Spotlight's, or another launcher's, which opens on the hidden display under the pointer.
        func set(_ on: Bool, _ key: Int, _ mods: Int) -> [String: Any] {
            ["64": ["enabled": on, "value": ["parameters": [65535, key, mods], "type": "standard"] as [String: Any]]]
        }
        ok("Command-Space is Spotlight's on a new Mac", spotlightHasSpace(nil) && spotlightHasSpace([:]))
        ok("and with its shortcut on", spotlightHasSpace(set(true, 49, 1_048_576)))
        ok("turned off, it is another launcher's", !spotlightHasSpace(set(false, 49, 1_048_576)))
        ok("moved to Option-Space too", !spotlightHasSpace(set(true, 49, 524_288)))
        let hidden = Area(each: [CGRect(x: 1728, y: 1117, width: 3616, height: 1135)])
        func window(_ id: Int, _ pid: Int, _ layer: Int, x: CGFloat, w: CGFloat = 744) -> [String: Any] {
            [
                kCGWindowNumber as String: CGWindowID(id), kCGWindowOwnerPID as String: pid_t(pid),
                kCGWindowLayer as String: layer, kCGWindowAlpha as String: 1.0, kCGWindowOwnerName as String: "App",
                kCGWindowBounds as String: CGRect(x: x, y: 1300, width: w, height: 64).dictionaryRepresentation,
            ]
        }
        let found = strayPanels(
            [
                window(1, 91001, 9, x: 2000), window(2, 91001, 9, x: 100), window(3, 91002, 9, x: 2000),
                window(4, 91001, 0, x: 2000), window(5, 91003, 9, x: 2000), window(6, 91001, 9, x: 2000, w: 20),
            ], on: hidden, not: [91002]
        ) { ($0 == 91003 ? "/System/Library/A.app" : "/Applications/A.app", "a") }
        ok(
            "its panel is the one on the hidden display: not a browser's, macOS's, a plain window or a dot",
            found.map(\.id) == [1])
    }

    do {
        // Spotlight by a pinch: a hand that closes, and no swipe.
        let hand: [(x: Float, y: Float)] = [(0.3, 0.7), (0.4, 0.8), (0.5, 0.82), (0.6, 0.75), (0.35, 0.4)]
        func closed(_ k: Float) -> [(x: Float, y: Float)] {
            hand.map { (0.45 + ($0.x - 0.45) * k, 0.65 + ($0.y - 0.65) * k) }
        }
        pinchFrom = (0, 0)
        ok("a hand that rests is no pinch", !pinches(hand) && !pinches(closed(0.97)))
        ok("a five-finger swipe is no pinch", !pinches(hand.map { ($0.x + 0.3, $0.y - 0.1) }))
        ok("five fingers that close are a pinch", pinches(closed(0.85)))
        ok("a finger that lifts starts the hand again", !pinches(Array(closed(0.85).prefix(4))))
        ok("four fingers that close are a pinch", pinches(Array(closed(0.6).prefix(4))))
        ok("three fingers never are", !pinches(Array(closed(0.2).prefix(3))))
        // A swipe between desktops as a hand does it: it goes across the trackpad and closes a little on the way.
        for n in [4, 5] {
            pinchFrom = (0, 0)
            let swipe = (0...10).map { i in
                pinches(closed(1 - 0.02 * Float(i)).prefix(n).map { ($0.x + 0.025 * Float(i), $0.y) })
            }
            ok("a \(n)-finger swipe that closes a little is no pinch", !swipe.contains(true))
        }
        do {  // the work after a swipe waits for its end, whoever asks for it
            let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
            v.wantsLayer = true
            let t = v.add(
                id: 1, window: nil2(), size: CGSize(width: 900, height: 700), centre: .zero, appearing: false)
            t.lod = LOD(res: 1, fps: 120)
            t.wanted = t.lod
            testAway = true
            defer { testAway = false }
            v.updateLOD(force: true)
            v.updateLOD()
            ok("a swipe away changes no stream while it moves", t.wanted.fps == 120 && v.awayAt > 0)
            v.awayAt -= Tokens.awayWait
            v.updateLOD(force: true)
            ok("after it the window gets 1 picture a second", t.wanted.fps == 1)
            ok(
                "out-of-sight keeps one anchor stream alive in place at off-space rate while preserving wanted.fps == 1",
                t.offSpaceSlow && t.lod.fps == 1 && t.wanted.fps == 1)
            testAway = false
            v.updateLOD(force: true)
            ok("back in sight the next swipe waits again", v.awayAt == 0 && !t.offSpaceSlow)
            // Two live tiles out of sight: focused anchor stays alive in place while secondary stops.
            do {
                let v2 = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
                v2.wantsLayer = true
                let anchor = v2.add(
                    id: 11, window: nil2(), size: CGSize(width: 900, height: 700), centre: .zero, appearing: false)
                let secondary = v2.add(
                    id: 12, window: nil2(), size: CGSize(width: 900, height: 700), centre: CGPoint(x: 1100, y: 0),
                    appearing: false)
                anchor.lod = LOD(res: 1, fps: 120)
                anchor.wanted = anchor.lod
                secondary.lod = LOD(res: 1, fps: 20)
                secondary.wanted = secondary.lod
                v2.focus = anchor
                testAway = true
                v2.updateLOD(force: true)
                v2.awayAt -= Tokens.awayWait
                v2.updateLOD(force: true)
                ok(
                    "out-of-sight anchor stays at off-space rate while secondary stream suspends",
                    anchor.offSpaceSlow && anchor.lod.fps == 1 && !secondary.offSpaceSlow && secondary.lod.fps == 0
                        && !secondary.hasActiveStream)
                // Anchor selection prefers a real live stream over a non-streaming focused tile.
                anchor.testForceActiveStream = false
                secondary.testForceActiveStream = true
                secondary.lod = LOD(res: 1, fps: 20)
                let picked = CanvasView.pickOffSpaceAnchor(tiles: [anchor, secondary], focus: anchor)
                ok("anchor prefers live SCStream over non-streaming focus", picked === secondary)
                secondary.testForceActiveStream = false
                testAway = false
                v2.updateLOD(force: true)
                ok("returning to sight clears anchor off-space throttle immediately", !anchor.offSpaceSlow)
                // Tile.rest() clears offSpaceSlow so later 1 fps streams never stay throttled at 60 s.
                anchor.offSpaceSlow = true
                anchor.rest()
                ok("Tile.rest clears offSpaceSlow cleanly", !anchor.offSpaceSlow)
                // Deferred setLOD returns false without spinning stepStreams budget and preserves coalesced fresh: true.
                let prevSpaceAt = Tile.lastSpaceChangeAt
                let prevActive: Int = {
                    Tile.lock.lock()
                    defer { Tile.lock.unlock() }
                    return Tile.activeStreams
                }()
                let prevAsleep = Tile.isSystemAsleep
                let prevAway = Tile.isOutOfSight
                defer {
                    Tile.lastSpaceChangeAt = prevSpaceAt
                    Tile.lock.lock()
                    Tile.activeStreams = prevActive
                    Tile.lock.unlock()
                    Tile.isSystemAsleep = prevAsleep
                    Tile.isOutOfSight = prevAway
                }
                Tile.isSystemAsleep = { false }
                Tile.isOutOfSight = { false }
                Tile.lock.lock()
                Tile.activeStreams = 1
                Tile.lock.unlock()
                let v3 = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
                v3.wantsLayer = true
                let deferTile = v3.add(
                    id: 13, window: nil2(), size: CGSize(width: 900, height: 700), centre: CGPoint(x: 2200, y: 0),
                    appearing: false)
                deferTile.testForceDeferWindow = true
                deferTile.wanted = LOD(res: 1, fps: 20)
                Tile.lastSpaceChangeAt = CACurrentMediaTime() - 0.30  // ~200 ms remaining in 0.5 s secondary gate
                v3.streamsCheckDue = true
                let budgetLeft = v3.stepStreams(now: CACurrentMediaTime(), most: 6)
                ok(
                    "deferred setLOD returns false without burning stepStreams budget",
                    budgetLeft == 6 && !v3.streamsCheckDue && deferTile.lod.fps == 0)
                // Coalesce a fresh: true request during the same deferral window and verify it applies once quiet.
                let freshDeferred = deferTile.setLOD(LOD(res: 1, fps: 20), fresh: true, priority: true)
                ok("coalesced fresh setLOD inside deferral window also returns false", !freshDeferred)
                waitUntil(1.5) { deferTile.lod == LOD(res: 1, fps: 20) }
                ok(
                    "coalesced fresh: true deferral fires cleanly after Space fence clears",
                    deferTile.lod == LOD(res: 1, fps: 20))
                deferTile.testForceDeferWindow = false
                // Swipe-freeze gate suppresses wake() and non-tick showPictures commits during a Space slide.
                Tile.lock.lock()
                Tile.asleep = true
                Tile.paced.removeAll()
                Tile.lock.unlock()
                v3.swipeFreezeUntil = CACurrentMediaTime() + 1.0
                v3.wake()
                let stayedAsleep: Bool = {
                    Tile.lock.lock()
                    defer { Tile.lock.unlock() }
                    return Tile.asleep
                }()
                let frozenPacing = v3.showPictures(tick: false)
                ok("swipe-freeze gate suppresses wake and commits mid-swipe", stayedAsleep && !frozenPacing)
                // Default clearSwipeFreeze() clears the freeze while preserving Tile.asleep == true when link stays
                // paused and Tile.paced is empty so future non-paced tile frames still hop to the main thread.
                v3.streamsCheckDue = false
                v3.clearSwipeFreeze()
                let keptAsleepWithoutWake: Bool = {
                    Tile.lock.lock()
                    defer { Tile.lock.unlock() }
                    return Tile.asleep
                }()
                ok(
                    "default clearSwipeFreeze keeps Tile.asleep == true while link stays paused with empty paced queue",
                    v3.swipeFreezeUntil == 0 && keptAsleepWithoutWake)
                // When stream/camera work arrived during the freeze, default clearSwipeFreeze() wakes cleanly.
                v3.swipeFreezeUntil = CACurrentMediaTime() + 1.0
                v3.streamsCheckDue = true
                v3.clearSwipeFreeze()
                let wokeForPendingStream: Bool = {
                    Tile.lock.lock()
                    defer { Tile.lock.unlock() }
                    return !Tile.asleep
                }()
                v3.streamsCheckDue = false
                ok(
                    "default clearSwipeFreeze wakes display link when streamsCheckDue arrived during freeze",
                    v3.swipeFreezeUntil == 0 && wokeForPendingStream)
                // shortenSwipeFreeze caps a 1.2 s freeze down to ~0.45 s without extending a shorter freeze.
                let tShort = CACurrentMediaTime()
                v3.swipeFreezeUntil = tShort + 1.2
                v3.shortenSwipeFreeze(to: 0.45)
                let cappedAfterLift = v3.swipeFreezeUntil
                v3.shortenSwipeFreeze(to: 0.9)
                ok(
                    "shortenSwipeFreeze caps long freeze to ~0.45 s without extending a shorter deadline",
                    cappedAfterLift > tShort + 0.35 && cappedAfterLift < tShort + 0.6
                        && v3.swipeFreezeUntil == cappedAfterLift && currentFingers() == 0)
                Tile.lock.lock()
                Tile.asleep = true
                Tile.lock.unlock()
                v3.clearSwipeFreeze(wakeLink: true)
                let wokeCleanly: Bool = {
                    Tile.lock.lock()
                    defer { Tile.lock.unlock() }
                    return !Tile.asleep
                }()
                ok(
                    "clearSwipeFreeze(wakeLink: true) resumes wake and flushes cleanly",
                    v3.swipeFreezeUntil == 0 && wokeCleanly)
                // Deferred pipOnly stream retries directly even when wanted.fps == 0 and tile is not in tiles.values,
                // while a deferred non-PiP tile whose wanted.fps drops to 0 (singleFull background) stays suspended.
                let pipTile = Tile(
                    id: 14, window: nil2(), size: CGSize(width: 400, height: 225), origin: .zero)
                pipTile.pipOnly = true
                pipTile.testForceDeferWindow = true
                let bgHiddenTile = Tile(
                    id: 16, window: nil2(), size: CGSize(width: 800, height: 600), origin: .zero)
                bgHiddenTile.wanted = LOD(res: 1, fps: 20)
                bgHiddenTile.testForceDeferWindow = true
                Tile.lastSpaceChangeAt = CACurrentMediaTime() - 0.30
                let pipDeferred = pipTile.setLOD(LOD(res: 1, fps: 60))
                let bgDeferred = bgHiddenTile.setLOD(LOD(res: 1, fps: 20))
                bgHiddenTile.wanted = LOD(res: 1, fps: 0)  // singleFull suspended it while deferred
                ok(
                    "deferred pipOnly & bg setLOD return false inside 0.5 s Space gate",
                    !pipDeferred && pipTile.lod.fps == 0 && !bgDeferred && bgHiddenTile.lod.fps == 0)
                waitUntil(1.5) { pipTile.lod == LOD(res: 1, fps: 60) }
                ok(
                    "deferred pipOnly retries directly while suspended non-PiP tile (wanted.fps == 0) stays at 0 fps",
                    pipTile.lod == LOD(res: 1, fps: 60) && bgHiddenTile.lod.fps == 0)
                pipTile.testForceDeferWindow = false
                bgHiddenTile.testForceDeferWindow = false
                // watchChrome from refresh() respects watchRetryAttempts backoff/exhaustion without creating observers.
                let fakePid: pid_t = 999_991
                CanvasView.watchRetryAttempts[fakePid] = 2
                v3.watchChrome(fakePid)
                let skippedDuringBackoff = v3.watchers[fakePid] == nil && !v3.watchMissed.contains(fakePid)
                CanvasView.watchRetryAttempts[fakePid] = nil
                ok("watchChrome skips PIDs already in retry backoff or exhaustion", skippedDuringBackoff)
                // Clearing offSpaceSlow after a 1 fps anchor lets setLOD reconfigure even when l == lod.
                let anchorCheck = v3.add(
                    id: 15, window: nil2(), size: CGSize(width: 900, height: 700), centre: .zero, appearing: false)
                anchorCheck.offSpaceSlow = true
                anchorCheck.setLOD(LOD(res: 1, fps: 1))
                anchorCheck.offSpaceSlow = false
                ok(
                    "setLOD reconfigures 1 fps tile when offSpaceDesired transitions true -> false",
                    anchorCheck.setLOD(LOD(res: 1, fps: 1)))
                // Sleep suspends syncVisibilityState() (tearing down active .keyDown/.scrollWheel monitors) even while
                // visible, and wake transitions wasSuspended -> true, deferring LOD/wake until DisplayGate is quiet.
                let prevLastChange = DisplayGate.lastChange
                defer { DisplayGate.lastChange = prevLastChange }
                v3.systemAsleep = true
                let sleepRes = v3.syncVisibilityState()
                let sleepSuspendedAll =
                    !isCanvasTouchActive() && isCanvasMediaAway() && !v3.activeInputMonitorsInstalled
                let nowWake = CACurrentMediaTime()
                v3.wokeAt = nowWake - 0.94
                DisplayGate.lastChange = nowWake - (DisplayGate.quietSeconds - 0.06)
                v3.systemAsleep = false
                v3.streamsCheckDue = false
                let wakeRes = v3.syncVisibilityState()
                let wakeRestoredAll =
                    isCanvasTouchActive() && !isCanvasMediaAway() && v3.activeInputMonitorsInstalled
                let deferredBeforeQuiet: Bool = {
                    Tile.lock.lock()
                    defer { Tile.lock.unlock() }
                    return Tile.asleep && !v3.streamsCheckDue
                }()
                waitUntil(1.5) {
                    Tile.lock.lock()
                    defer { Tile.lock.unlock() }
                    return !Tile.asleep && v3.streamsCheckDue
                }
                let resumedAfterQuiet: Bool = {
                    Tile.lock.lock()
                    defer { Tile.lock.unlock() }
                    return !Tile.asleep && v3.streamsCheckDue
                }()
                ok(
                    "syncVisibilityState tears down scroll/key monitors while away, defers inside DisplayGate/wake window, and retries once quiet",
                    !sleepRes && sleepSuspendedAll && wakeRes && wakeRestoredAll && deferredBeforeQuiet
                        && resumedAfterQuiet)
            }
            // a swipe back in, long after you left: its Space is not the active one before the swipe has ended
            t.wanted = LOD(res: 1, fps: 120)
            testAway = true
            v.awayAt = CACurrentMediaTime() - 60
            testSlide = true
            v.updateLOD(force: true)
            testSlide = false
            ok("nothing is covered or slowed while the canvas slides in", t.wanted.fps == 120)
            // The screen's HDR level stays as it is when the canvas comes in; at plain white nothing is held.
            v.steadyLight(now: 1, lowPower: false, onBattery: false)
            ok("a plain screen gets no HDR speck", v.light == nil && v.lastSteadyLight == false)
            v.steadyLight(now: 1.2, lowPower: false, onBattery: false)
            if #available(macOS 26.0, *), Presenter.device != nil {
                let firstLight = v.light
                ok(
                    "a screen above white keeps its level with an opaque 1x1 corner speck",
                    v.light?.layer.superlayer === v.layer && v.light?.layer.isHidden == false
                        && v.light?.layer.contentsHeadroom == 1.2 && v.light?.layer.isOpaque == true
                        && v.light?.layer.frame == CGRect(x: 0, y: 0, width: 1, height: 1)
                        && v.light?.presented == false)
                v.steadyLight(now: 1.2, lowPower: false, onBattery: false)
                ok(
                    "duplicate steadyLight calls are idempotent",
                    v.light === firstLight && v.lastSteadyLight == true && v.light?.layer.isHidden == false)
                // Moving onto a different display while our layer stayed presented refuses to self-latch 1.2 EDR.
                firstLight?.markPresentedForTest(screenID: 999_999, activeSince: CACurrentMediaTime() - 2.0)
                v.steadyLight(now: 1.2, lowPower: false, onBattery: false)
                ok(
                    "SteadyLight refuses to self-latch EDR when moving onto a different display holding 1.2",
                    v.lastSteadyLight == false && v.light?.layer.isHidden == true)
                // Re-enable cleanly from hidden while in sight; stays steady during Focus Direct scroll (zero XDR flash)
                // and hides only when out of sight.
                let prevTestAway = testAway
                testAway = false
                v.steadyLight(now: 1.2, lowPower: false, onBattery: false)
                v.bg.isHidden = true
                v.directTile = t
                fingersAt = -99
                v.syncSteadyLightForDirectScanout()
                let steadyInDirect = v.light?.layer.isHidden == false && v.light?.wanted == true
                testAway = true
                v.syncSteadyLightForDirectScanout()
                let hiddenOutOfSight = v.light?.layer.isHidden == true && v.light?.wanted == true
                testAway = false
                v.directTile = nil
                v.bg.isHidden = false
                v.syncSteadyLightForDirectScanout()
                let restoredInSight = v.light?.layer.isHidden == false
                testAway = prevTestAway
                ok(
                    "SteadyLight stays steady across Focus Direct scroll without XDR flash and hides out of sight",
                    steadyInDirect && hiddenOutOfSight && restoredInSight)
                v.steadyLight(now: 1.2, lowPower: true, onBattery: false)
                ok("not in Low Power Mode", v.light?.layer.isHidden == true && v.lastSteadyLight == false)
                v.steadyLight(now: 1.2, lowPower: false, onBattery: true)
                ok("not on battery power", v.light?.layer.isHidden == true && v.lastSteadyLight == false)
            }
            // The grey box: macOS drew the cover of the window into the picture that you still saw.
            let page = IOSurface(properties: [
                .width: 64, .height: 64, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
            ])!
            let next = IOSurface(properties: [
                .width: 64, .height: 64, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
            ])!
            let free = page.localUseCount
            v.show(t, page)
            ok("a displayed tile picture is pinned against pool reuse", page.localUseCount == free + 1)
            t.setLidded(true)
            ok("a covered window's picture is held", page.localUseCount == free + 2)
            t.setLidded(false)
            v.show(t, next)
            ok("and let go when the page's next one comes", page.localUseCount == free && t.heldPicture == nil)
            // FocusMode.solid(true) enables direct scanout only on a single live non-concealed tile and restores all.
            let t2 = v.add(
                id: 2, window: nil2(), size: CGSize(width: 900, height: 700), centre: CGPoint(x: 1100, y: 0),
                appearing: false)
            v.focus = t
            v.solid(true)
            let liveDirect =
                t.layer.cornerRadius == 0 && !t.layer.masksToBounds && t.layer.isOpaque
                && t2.layer.isHidden && t2.layer.masksToBounds && !t2.layer.isOpaque
            v.solid(false)
            let restoredAll =
                abs(t.layer.cornerRadius - Chrome.radius * t.zoom) < 0.01 && t.layer.masksToBounds && !t.layer.isOpaque
                && !t2.layer.isHidden && abs(t2.layer.cornerRadius - Chrome.radius * t2.zoom) < 0.01
                && t2.layer.masksToBounds && !t2.layer.isOpaque
            t.paused = .concealed
            v.solid(true)
            let concealedSafe = t.layer.cornerRadius > 0 && t.layer.masksToBounds && !t.layer.isOpaque
            v.solid(false)
            t.paused = nil
            ok(
                "FocusMode.solid enables direct scanout only on a single live non-concealed tile and restores all",
                liveDirect && restoredAll && concealedSafe)
        }
        // Another app's popover at the bottom of the hidden display, over the window: left there only if you see it.
        let stageRect = CGRect(x: 2000, y: 0, width: 1700, height: 1000)
        let glass = CGRect(x: 0, y: 0, width: 1700, height: 1000)
        let pill = CGRect(x: 2680, y: 860, width: 340, height: 114)
        let whole = HandMap(r: stageRect, v: glass, b: glass, k: 1, whole: false, stage: stageRect)
        let near = HandMap(
            r: stageRect, v: CGRect(x: 0, y: -1000, width: 3400, height: 2000), b: glass, k: 2, whole: false,
            stage: stageRect)
        ok("a popover in a window you see whole stays in it", whole.shows(pill))
        ok("zoomed in to the top, a popover at the bottom comes to your screen", !near.shows(pill))
        ok("a popover past the window's edge comes to your screen", !whole.shows(pill.offsetBy(dx: 0, dy: 60)))
        // Left in the window, it must be in the window's picture: each change asks for the pass that changes the stream.
        let over = vc.add(id: 9611, window: nil2(), size: CGSize(width: 600, height: 400), centre: .zero)
        func asks(_ change: () -> Void) -> Bool {
            vc.streamsCheckDue = false
            change()
            return vc.streamsCheckDue
        }
        ok("another app's panel over the page asks for a new picture", asks { vc.setWide(over, true, foreign: true) })
        ok("a panel that stays asks for nothing more", !asks { vc.setWide(over, true, foreign: true) })
        ok("a panel that goes asks for the window alone again", asks { vc.setWide(over, false) })
        over.wide = true
        ok("a panel over a page with a menu open asks too", asks { vc.setWide(over, true, foreign: true) })
        over.region = stageRect.offsetBy(dx: 0, dy: 12)
        ok(
            "a window back at its place: its picture follows",
            asks { vc.followFrame(over, stageRect, stageRect, menus: true) })
        sharedStage(vc, over, ok)
        lidTuck(vc, over, ok)
    }
}

/// A drag of the browser's own header moves the tile, as a drag of its name strip does.
private func headerDrag(_ v: CanvasView, _ t: Tile, _ ok: (String, Bool) -> Void) {
    let home = CGRect(x: 4000, y: 1042, width: 1200, height: 800)
    let press = CGPoint(x: 4300, y: 1060)
    func goes(_ window: CGPoint, _ hand: CGPoint, size: CGFloat = 0) -> Bool {
        goesWithHand(
            CGRect(x: 4000 + window.x, y: 1042 + window.y, width: 1200 + size, height: 800), from: home, press: press,
            hand: CGPoint(x: press.x + hand.x, y: press.y + hand.y))
    }
    ok("the window goes with the hand: a header drag", goes(CGPoint(x: 30, y: -12), CGPoint(x: 34, y: -12)))
    ok(
        "so is a slow one, and one the menu bar stops",
        goes(CGPoint(x: 4, y: 0), CGPoint(x: 4, y: 0))
            && goes(CGPoint(x: 0, y: -18), CGPoint(x: 0, y: -66)))
    ok("a tab or a selection: the window stays, the drag is the browser's", !goes(.zero, CGPoint(x: 200, y: 40)))
    ok("the address list moves the window, not the hand", !goes(CGPoint(x: 0, y: 12), CGPoint(x: 0, y: 1)))
    ok("a window that goes the other way is not in your hand", !goes(CGPoint(x: -30, y: 0), CGPoint(x: 30, y: 0)))
    ok("a drag of its edge is a new size, no move", !goes(CGPoint(x: 30, y: 0), CGPoint(x: 30, y: 0), size: -30))

    v.pageDown = (press, home)
    let list = home.offsetBy(dx: 0, dy: 12)
    ok(
        "a selection in the address bar under its list stays one, wherever the hand drifts",
        !v.handTakes(list, hand: CGPoint(x: press.x + 2, y: press.y))
            && !v.handTakes(list, hand: CGPoint(x: press.x + 100, y: press.y + 9)))
    ok(
        "and a window that goes along after that is dragged",
        v.handTakes(list.offsetBy(dx: 40, dy: 0), hand: CGPoint(x: press.x + 44, y: press.y)))
    v.pageDown = nil

    let old = (v.cam, v.hold, v.piles, t.layer.position)
    defer {
        testFinger = false
        (v.cam, v.hold, v.piles) = (old.0, old.1, old.2)
        v.pressMode = .idle
        v.dragged = false
    }
    v.piles = []
    v.cam = v.allView()!
    v.apply()
    v.fly = nil
    testFinger = true
    v.hold = .inside(t)
    v.grab = (t.id, press)
    v.goOut(t, press, why: "edge")
    ok("a fast hand past the edge waits for the browser's mouse-up", v.inside === t)
    v.grab = nil
    v.hold = .away(t, nil)  // as goOut leaves it
    let was = t.layer.position
    let f = v.cam.toView(t.layer.frame)
    let from = CGPoint(x: f.midX, y: f.maxY - 6)
    testFinger = true
    v.carry(t, from: from)
    ok(
        "the canvas takes the drag over, and the window has not moved yet",
        v.drag?.tile === t && v.drag?.carried == true && t.layer.position == was)
    ok("a window you carry takes no pointer in", !v.backIn(t, .zero) && v.away === t)
    let free = CGPoint(x: from.x - 7, y: from.y + 400)
    v.pull(to: v.convert(free, to: nil))
    let hang = v.cam.toView(t.layer.frame)
    ok(
        "it hangs at the point you took it by, or at a guide 8 points away",
        abs(hang.minX - f.minX + 7) <= 8.5 && abs(hang.minY - f.minY - 400) <= 8.5)
    v.endLostPress()
    ok("no button down for macOS, but your finger is: the drag goes on", v.drag?.carried == true)
    testFinger = false
    v.endLostPress()
    let now = t.layer.position
    ok("you let go: it lies there, the window still yours", v.drag == nil && now != was && v.away === t)
    v.endLostPress()
    ok("and the end comes once", t.layer.position == now)
    v.undoManager?.undo()
    ok("Undo puts it back", hypot(t.layer.position.x - was.x, t.layer.position.y - was.y) < 1)

    // Held over another window it offers the same three choices.
    let over = v.tiles.values.first { $0 !== t && $0.layer.bounds.width > 100 }!
    let to = v.cam.toView(over.layer.frame)
    let g = v.cam.toView(t.layer.frame)
    testFinger = true
    v.carry(t, from: CGPoint(x: g.midX, y: g.midY))
    v.pull(to: v.convert(CGPoint(x: to.midX, y: to.midY), to: nil))
    ok("over another window it offers Stack, Split and Swap", v.target != nil && !v.dropBar.isHidden)
    v.pull(to: v.convert(CGPoint(x: g.midX, y: g.midY), to: nil))
    testFinger = false
    v.endLostPress()
    ok("a word for the way out", exitWhys.contains("header"))

    v.setLock([.positions])
    v.grab = nil
    v.grabHeader(t, home, pressed: press, hand: press)
    ok("with positions locked the browser's drag is left alone", v.drag == nil && v.grab?.id == t.id)
    v.setLock([])
    v.grab = nil
    v.pulled = 0
}

/// One hidden display for two live windows (stageCut), and one window wide under a page's full screen (narrowStage).
private func sharedStage(_ v: CanvasView, _ a: Tile, _ ok: (String, Bool) -> Void) {
    let old = (v.places, v.stageBounds, v.stageParts, v.bounds.size, a.slot, a.size, v.cam, v.focus)
    defer {
        (v.places, v.stageBounds, v.stageParts, a.slot, a.size, v.cam, v.focus) = (
            old.0, old.1, old.2, old.4, old.5, old.6, old.7
        )
        v.page = nil
        v.fly = nil
    }
    let whole = CGRect(x: 4000, y: 1000, width: 3616, height: 1135)
    v.stageBounds = Area(each: [whole])
    v.stageParts = 2
    v.places = v.stageCuts.map { CGRect(x: $0.maxX - 1736, y: $0.maxY - 1093, width: 1728, height: 1085) }
    a.slot = 0
    let left = v.stageRect(a)
    a.slot = 1
    let right = v.stageRect(a)
    ok(
        "two live windows share one hidden display, a half each",
        left == CGRect(x: 4000, y: 1000, width: 1808, height: 1135) && right == left?.offsetBy(dx: 1808, dy: 0))
    ok("a window lies in its own half", right.map { h in v.place(a).map(h.contains) == true } == true)
    v.stageParts = 1
    v.stageBounds = Area(each: [CGRect(x: 4000, y: 1000, width: 1808, height: 1135)])
    // a page with a video in it, half dark and half light
    let shot = IOSurface(properties: [
        .width: 64, .height: 64, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
    ])!
    shot.lock(options: [], seed: nil)
    memset(shot.baseAddress, 200, shot.bytesPerRow * 32)
    shot.unlock(options: [], seed: nil)
    let (was, part) = (a.layer.contents, a.videoPart)
    a.layer.contents = shot
    a.videoPart = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
    let free = shot.localUseCount
    v.pageStart(a)
    let c = v.pageCover
    ok(
        "a page on its way into full screen: pure cinema curtain sits above canvas chrome",
        c?.superview === v && c?.layer?.zPosition == 7)
    ok("cinema curtain uses pure black with no VideoPart crop double-exposure", c?.black.backgroundColor == .black)
    ok("cinema curtain never pins tile IOSurfaces", shot.localUseCount == free)
    ok("and every click goes through it", v.pageCover?.hitTest(CGPoint(x: 9, y: 9)) == nil)
    v.page = nil
    ok("the page is out again: no black stays", v.pageCover == nil)
    c?.removeFromSuperview()
    a.videoPart = .null
    v.full = nil
    v.pageStart(a)
    ok(
        "with no video found: black alone",
        v.pageCover != nil && v.pageCover?.black.backgroundColor == .black && v.pageCover?.layer?.zPosition == 7)
    let placed = a.staged
    a.staged = true
    v.lookAgain(a)  // the look after the click on the page's own full-screen button
    ok("a page in full screen stays at its place after a click in it, so the next click goes in", a.staged)
    a.staged = placed
    let (hadPlaces, hadNarrow) = (v.places, v.stageNarrow)
    v.places = Array(v.places.prefix(1))
    v.stageNarrow = true
    ok(
        "a split asked for on the narrow 1-place stage opens immediately side-by-side without blocking",
        v.places.count == 1 && v.splitHasRoom())
    ok(
        "a window still drawn as a Stage Manager thumbnail gets no launch picture; one at its own size does",
        drawnSmall(CGSize(width: 260, height: 160), own: CGSize(width: 1728, height: 1085))
            && !drawnSmall(CGSize(width: 1728, height: 1085), own: CGSize(width: 1728, height: 1085))
            && !drawnSmall(CGSize(width: 260, height: 160), own: nil))
    v.places = Array(v.places.prefix(1))
    (v.stageNarrow, v.growing, v.pageOutAt) = (true, false, CACurrentMediaTime())
    let allowedOnNarrow = v.splitHasRoom()
    ok(
        "a split asked for in the minute after a page's full screen stays allowed on 1 place",
        allowedOnNarrow && v.stageNarrow)
    (v.places, v.stageNarrow, v.pageOutAt) = (hadPlaces, hadNarrow, -99)
    v.pageCover?.removeFromSuperview()
    v.page = nil
    a.layer.contents = was
    a.videoPart = part
    // a click on a window that is on its way to its place
    a.staged = false
    v.goIn(a, u: 0.5, v: 0.5)
    ok("a click on a window on its way is kept, with no message", v.goInSoon?.id == a.id)
    v.cam.offset.x += 300
    v.goInNow(a)
    ok("but not once you moved the view", v.goInSoon == nil && v.focus !== a)
    v.cam.offset.x -= 300
    v.goInSoon = nil
    v.full = nil
    v.page = (a.id, a.size, false)
    ok("a page's full screen has all of the narrow one, before the places follow", v.place(a) == v.stageBounds.each[0])
    v.page = nil

    // The left window's menu opens over the right half: macOS sees no edge there.
    a.slot = 0
    a.size = CGSize(width: v.bounds.width, height: v.bounds.height - 60)
    v.focus = a
    v.hold = holdStep(v.hold, .enter(a))
    v.fly = nil
    v.cam = v.tileView(a)
    let edge = v.cam.toView(a.layer.frame).maxX
    v.setAside(a, MenuOverflow(right: 250))
    let to = v.fly?.to ?? v.cam
    let k = to.scale * a.zoom
    let end = to.toView(a.layer.frame).maxX + 250 * k
    ok("a menu past the screen's edge: the view moves aside until all of it shows", end <= v.bounds.width && end > edge)
    ok("and stays the view of that window", to.near(v.tileView(a)))
    v.setAside(a, .zero)
    ok("the menu closes: the view goes back", abs((v.fly?.to ?? v.cam).toView(a.layer.frame).maxX - edge) < 1)
    v.setAside(a, MenuOverflow(right: 250))
    v.hold = holdStep(v.hold, .end)
    ok(
        "the pointer leaves with the menu open: the view goes back at once",
        v.menuPast == 0 && abs((v.fly?.to ?? v.cam).toView(a.layer.frame).maxX - edge) < 1)
    v.fly = nil
    v.cam = v.tileView(a)
    v.cam.scale /= 3
    let far = v.cam
    v.hold = holdStep(v.hold, .enter(a))
    v.setAside(a, MenuOverflow(right: 250))
    v.hold = holdStep(v.hold, .end)
    ok("a menu of a window you see small: the view stays where it is", v.fly == nil && v.cam.near(far))
}

/// After a lid close the browsers stay hidden until the last window is at its place (Lid.swift).
private func lidTuck(_ v: CanvasView, _ a: Tile, _ ok: (String, Bool) -> Void) {
    let old = (v.places, a.staged, a.ownerPid)
    defer { (v.places, a.staged, a.ownerPid, v.tucked, v.lidAway) = (old.0, old.1, old.2, [], false) }
    a.ownerPid = 99_999_999  // no such process: nothing real is hidden or shown
    let its = a.pid ?? 0
    v.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1085)]
    v.tucked = [its]
    v.picturesKept = true
    a.staged = false
    v.untuckWhenPlaced()
    ok("a browser with a window on its way stays hidden", v.tucked == [its])
    a.staged = true
    v.lidAway = true
    v.untuckWhenPlaced()
    ok("with no hidden display yet, too", v.tucked == [its])
    ok("and no picture stream starts before there is one", v.streamsRest)
    v.lidAway = false
    v.untuckWhenPlaced()
    ok("all windows at their places: it shows again", v.tucked.isEmpty && !v.streamsRest && !v.picturesKept)
    v.stageMain = true
    ok("nor does one start while a hidden display is the main one", v.streamsRest)
    v.stageMain = false
    ok("and they may start again when a screen is back", !v.streamsRest)
    // the lid is open, the screen still locked: no window can go to its place
    func rest() { RunLoop.main.run(until: Date().addingTimeInterval(0.12)) }
    let locked = screenLocked
    defer { screenLocked = locked }
    a.staged = false
    v.tucked = [its]
    v.picturesKept = true
    screenLocked = { true }
    v.untuckLater(0.02)
    rest()
    ok("behind the lock screen a browser stays hidden, however long", v.tucked == [its])
    let asked = a.stageAsk
    screenLocked = { false }
    v.unlocked()
    ok("at the unlock its window is sent to its place at once", a.stageAsk == asked + 1)
    rest()
    ok("and the browser stays hidden until it is there", v.tucked == [its])
    v.untuckLater(0.02)
    let untuckDeadline = Date().addingTimeInterval(1.0)
    while !v.tucked.isEmpty, Date() < untuckDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    ok("but not for ever, if it does not come", v.tucked.isEmpty)
    a.staged = true
    // the lid is shut: no hidden display comes, with another screen on the browsers show there
    defer { (v.lidRests, v.tuckedOnce, v.picturesKept) = (false, false, false) }
    (v.tucked, v.tuckedOnce, v.picturesKept) = ([its], true, true)
    v.lidRest(shut: true, outside: false, locked: false)
    ok("a shut lid and no other screen: the browsers stay hidden", v.tucked == [its] && !v.lidRests)
    v.lidRest(shut: true, outside: true, locked: true)
    ok("nor do they show behind the lock screen", v.tucked == [its] && !v.lidRests)
    v.lidRest(shut: true, outside: true, locked: false)
    ok(
        "shut with another screen on: they show there, the tiles keep their pictures",
        v.tucked.isEmpty && v.lidRests && v.picturesKept && v.tuckedOnce)
    v.lidRest(shut: false, outside: true, locked: false)
    ok("the lid opens: they may hide once more, until their windows have their places", !v.lidRests && !v.tuckedOnce)
    // new places after a lid close
    ok("a window whose place is another one goes there", v.mustMove(a, from: .zero))
    ok("one whose place stayed does not move", !v.mustMove(a, from: v.place(a)?.origin))
    a.paused = .minimized
    ok("a minimized window is not opened to go to its place", !v.mustMove(a, from: .zero))
    a.paused = nil
    a.staged = false
    ok(
        "a window that is not at its place goes there when there are places again",
        v.mustMove(a, from: v.place(a)?.origin))
    v.places = []
    v.stageIt(a)
    let first = a.stageAsk
    v.stageIt(a)
    a.stageAt = 0
    v.stageIt(a, of: first)
    ok(
        "only the newest ask for a window goes on, with no hidden display too",
        a.stageAsk == first + 1 && a.stageAt == 0)
    // macOS's notice at each step of a brightness fade: no display changed
    v.noteDisplays()
    let (real, any) = (DisplayGate.lastReal, DisplayGate.lastChange)
    usleep(2000)
    v.noteDisplays()
    ok(
        "a notice with every display as it was is no display change",
        DisplayGate.lastReal == real
            && DisplayGate.lastChange > any)
    v.displaysSeen = [CGDirectDisplayID.max: CGRect(x: 0, y: 0, width: 1, height: 1)]
    v.noteDisplays()
    ok("a display that came or went is one", DisplayGate.lastReal > real)
}

/// Address 0, though the lock goes well.
private final class EmptyPicture: IOSurface, @unchecked Sendable {
    override var baseAddress: UnsafeMutableRawPointer {
        unsafeBitCast(UnsafeMutableRawPointer?.none, to: UnsafeMutableRawPointer.self)
    }
}

/// A window that waits for its place on the hidden display has no live picture. When it grows (a split's half dropped on
/// a stack, a card taken out) its small one was stretched, and stayed for half a minute.
private func sharpWaiting(_ ok: (String, Bool) -> Void) {
    func picture(_ w: Int, _ h: Int) -> CGImage {
        CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }
    let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    func waits(_ id: CGWindowID, at x: CGFloat) -> Tile {
        let t = v.add(id: id, window: nil2(), size: CGSize(width: 400, height: 500), centre: CGPoint(x: x, y: 0))
        t.layer.contents = picture(600, 750)
        t.staged = true
        t.shapedAt = 0
        v.setPaused(t, .shared)
        return t
    }
    let half = waits(9621, at: 0)
    let other = waits(9622, at: 1000)
    v.cam = v.allView()!
    v.cam.scale = 0.4
    v.cam.offset = CGPoint(x: 300, y: 400)
    func next() -> (tile: Tile, res: CGFloat, quick: Bool)? { v.nextPeek(CACurrentMediaTime() + 5) }
    ok("a waiting window with a sharp picture asks for none", next() == nil)

    v.takeSize(half, CGSize(width: 800, height: 500))
    ok("the old picture counts for the new size", abs(v.sharpness(half) - 0.375) < 0.01)
    ok("one that grew gets a new picture at once", next()?.tile === half && next()?.quick == true)
    ok("not twice within a second", v.nextPeek(half.peekAt + 0.5) == nil)
    half.reshaped = false
    ok("still a blur: it is asked again", next()?.tile === half)
    half.peekPx = 1200
    ok("with its new picture it asks for none", next() == nil)

    v.takeSize(half, CGSize(width: 400, height: 500))
    ok("one that shrank has a new shape: a new picture too", next()?.tile === half && next()?.quick == true)
    half.reshaped = false

    // Near: as many pixels as your screen shows, not three quarters.
    v.cam.scale = 1
    v.cam.offset = CGPoint(x: 600, y: 400)
    half.wanted = LOD(res: 1, fps: 20)
    half.peekPx = 600
    ok("seen at 100% it gets every pixel", next()?.res == 1 && next()?.quick == true)
    half.peekPx = 800
    ok("then it is sharp", next() == nil)
    ok("out of the view a quarter is enough", v.waitRes(half, seen: false, waiting: 2) <= 0.25)
    half.peekPx = 600
    half.layer.isHidden = true
    ok("behind an open split nobody sees it: no hurry", next()?.quick != true)
    half.layer.isHidden = false
    ok("it shows again: at once", next()?.quick == true)
    half.peekPx = 800

    // The card under a stack's top: after the one you see, and only when its picture does not fit any more.
    v.piles = [[half.id, other.id]]
    v.layPiles()
    other.wanted = LOD(res: 1, fps: 1)
    ok(
        "a card below the top keeps a smaller picture",
        v.isHiddenCard(other) && v.waitRes(other, seen: true, waiting: 2) == 0.75)
    ok("and asks for none while it fits", next() == nil)
    v.newShape(other)
    ok("it asks when it has a new size", next()?.tile === other)
    v.newShape(half)
    ok("the card on top comes first", next()?.tile === half)
}

/// Focused full-size tile direct-scanout sync: an opacity-0 veil stays opaque, while a waking veil or Stale/Shared
/// overlay restores rounded transparency and re-enables scanout once lifted.
private func focusScanoutChecks(_ ok: (String, Bool) -> Void) {
    let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    let t = v.add(id: 9631, window: nil2(), size: CGSize(width: 1200, height: 800), centre: .zero)
    t.staged = true
    v.focus = t
    v.solid(true)
    ok("focused full-size tile enters direct scanout", t.layer.isOpaque && t.layer.cornerRadius == 0)

    let veil = CALayer()
    veil.opacity = 1
    t.layer.addSublayer(veil)
    t.veil = veil
    v.syncFocusTileScanout(t)
    ok("visible waking veil disables direct scanout", !t.layer.isOpaque && t.layer.cornerRadius == Chrome.radius)

    veil.opacity = 0
    v.syncFocusTileScanout(t)
    ok("opacity-0 waking veil does not block direct scanout", t.layer.isOpaque && t.layer.cornerRadius == 0)

    v.setPaused(t, .stale)
    ok(
        "paused badge disables direct scanout on focused tile",
        !t.layer.isOpaque && t.layer.cornerRadius == Chrome.radius)

    v.setPaused(t, nil)
    ok("clearing paused state restores direct scanout on focused tile", t.layer.isOpaque && t.layer.cornerRadius == 0)

    v.frameTile(t, CGRect(x: 0, y: 0, width: 1200, height: 800))
    ok("frameTile preserves Focus direct scanout flags on resize", t.layer.isOpaque && t.layer.cornerRadius == 0)
}

/// Scaled-down tiles (e.g. from Fill Screen) must map back to exact 1:1 Retina pixel dimensions and whole-point
/// screen origins in both Near-Full and Focus Mode without 1-2 px rounding distortion or world-snap drift.
private func focusCrispnessChecks(_ ok: (String, Bool) -> Void) {
    let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1084))
    let size = CGSize(width: 1704, height: 1041)
    let zooms: [CGFloat] = [0.443075117370892, 0.44284341978866476, 0.421689220406819, 1.0]
    var allExactNear = true
    var allWholeOrigin = true
    var allStableAfterRest = true
    for (idx, z) in zooms.enumerated() {
        let t = v.addTile(
            id: CGWindowID(9700 + idx), window: nil2(), size: size, zoom: z,
            centre: CGPoint(x: 8000 + CGFloat(idx) * 900, y: 1500), appearing: false)
        t.staged = true
        let c = v.tileView(t)
        let shown = c.toView(t.layer.frame)
        if abs(shown.width - size.width) > 1e-3 || abs(shown.height - size.height) > 1e-3 {
            allExactNear = false
        }
        if abs(shown.minX - shown.minX.rounded()) > 1e-3 || abs(shown.minY - shown.minY.rounded()) > 1e-3 {
            allWholeOrigin = false
        }
        v.focus = t
        v.cam = c
        v.apply()
        let beforePos = t.layer.position
        v.updateLOD(force: true)
        let afterShown = v.cam.toView(t.layer.frame)
        if abs(afterShown.width - size.width) > 1e-3 || abs(afterShown.height - size.height) > 1e-3
            || abs(afterShown.minX * 2 - (afterShown.minX * 2).rounded()) > 1e-3
            || abs(afterShown.minY * 2 - (afterShown.minY * 2).rounded()) > 1e-3
            || (c.scale > 1.01 && t.layer.position != beforePos)
        {
            allStableAfterRest = false
        }
    }
    ok("scaled tiles focus at exact 1:1 pixel dimensions across fractional Fill-Screen zooms", allExactNear)
    ok("scaled tiles pin to whole-point screen origins in focus view", allWholeOrigin)
    ok("rest pixel-snap preserves exact 1:1 focus geometry without shifting zoomed tiles", allStableAfterRest)

    // Edge-to-edge Focus Mode on a scaled-down tile also lands at exact 1:1 focusSize.
    let f = v.addTile(
        id: 9750, window: nil2(), size: v.focusSize, zoom: 0.443075117370892,
        centre: CGPoint(x: 4000, y: 2000), appearing: false)
    f.staged = true
    v.full = (f.id, size)
    let fc = v.tileView(f)
    let fShown = fc.toView(f.layer.frame)
    ok(
        "edge-to-edge Focus Mode lands at exact 1:1 focusSize pixels for scaled tiles",
        abs(fShown.width - v.focusSize.width) < 1e-3 && abs(fShown.height - v.focusSize.height) < 1e-3)

    // Metal Presenter stays off during active flights (no 120 Hz CAMetalLayer churn) and endDirect resets directRun.
    if let surf = IOSurface(properties: [
        .width: 64, .height: 64, .bytesPerElement: 4, .bytesPerRow: 256,
        .pixelFormat: kCVPixelFormatType_32BGRA,
    ]) {
        v.focus = f
        f.lod = LOD(res: 1, fps: 120)
        v.directRun = 40
        v.directAt = CACurrentMediaTime() - 0.008
        v.lastMove = CACurrentMediaTime() - 1
        v.fly = Fly(
            from: v.cam, around: nil, to: Camera(scale: 0.6, offset: .zero),
            view: v.bounds.size, at: CACurrentMediaTime())
        let enteredDuringFlight = v.direct(
            f, surf, crop: CGRect(x: 0, y: 0, width: 64, height: 64),
            rect: CGRect(x: 0, y: 0, width: 1, height: 1))
        ok(
            "CanvasView.direct refuses Metal activation during an active flight",
            !enteredDuringFlight && v.presenter == nil && v.directTile == nil)
        v.fly = nil
        v.directTile = f
        v.directRun = 40
        v.endDirect(keep: false)
        ok(
            "CanvasView.endDirect resets directRun so re-entry honors hysteresis",
            v.directRun == 0 && v.directTile == nil)

        // Mission Control / Exposé frames must be rejected even during 5-of-7 unread animation bursts (moved >= 8),
        // and Tile.setDisplayedContents must pin/unpin IOSurface useCount cleanly.
        let makeExposeSurface: (Int, Int, Bool, Bool, UInt8) -> IOSurface = { w, h, opaque, expose, shade in
            let s = IOSurface(properties: [
                .width: w, .height: h, .bytesPerElement: 4, .bytesPerRow: w * 4,
                .pixelFormat: kCVPixelFormatType_32BGRA,
            ])!
            s.lock(options: [], seed: nil)
            let p = s.baseAddress.assumingMemoryBound(to: UInt8.self)
            memset(p, opaque ? 0xFF : 0x00, s.allocationSize)
            if opaque {
                for y in 0..<h {
                    let row = p + y * s.bytesPerRow
                    for x in 0..<w {
                        row[x * 4] = shade
                        row[x * 4 + 3] = 0xFF
                    }
                }
            } else if expose {
                for y in (h * 4 / 10)..<(h * 76 / 100) {
                    memset(p + y * s.bytesPerRow + (w * 63 / 100) * 4, 0xFF, (w * 35 / 100) * 4)
                }
            }
            s.unlock(options: [], seed: nil)
            return s
        }
        let exposeTile = Tile(id: 9751, window: nil, size: CGSize(width: 200, height: 120), origin: .zero)
        let pts: [CGPoint] = [
            CGPoint(x: 0.01, y: 0.05), CGPoint(x: 0.99, y: 0.05),
            CGPoint(x: 0.01, y: 0.95), CGPoint(x: 0.99, y: 0.95),
            CGPoint(x: 0.50, y: 0.01), CGPoint(x: 0.50, y: 0.99),
        ]
        let edges: Tile.EdgeCheck = (w: 200, h: 120, at: pts, grown: false)
        // Drive 10 distinct full opaque frames so `moved >= 8` enters the 5-of-7 unread fast path.
        for i in 0..<10 {
            let frame = makeExposeSurface(200, 120, true, false, UInt8(20 + i * 10))
            _ = exposeTile.testLook(frame, flowing: true, fastVideo: false, sides: edges)
        }
        let badExpose = makeExposeSurface(200, 120, false, true, 0)
        let badScaled = makeExposeSurface(150, 90, false, true, 0)
        var leakedExpose = 0
        for _ in 0..<7 {
            if exposeTile.testLook(badExpose, flowing: true, fastVideo: false, sides: edges) != nil {
                leakedExpose += 1
            }
        }
        ok(
            "Mission Control Exposé frames never leak through 5-of-7 unread animation bursts",
            leakedExpose == 0 && Tile.gap(badScaled, edges))
        // Verify top-center probe catches vertical-only Exposé shifts even when lower body stays opaque.
        let shiftedDown = makeExposeSurface(200, 120, true, false, 90)
        shiftedDown.lock(options: [], seed: nil)
        memset(shiftedDown.baseAddress, 0x00, 4 * shiftedDown.bytesPerRow)
        shiftedDown.unlock(options: [], seed: nil)
        ok("top-center gap probe catches vertical Exposé shift from frame 1", Tile.gap(shiftedDown, edges))

        // Verify Tile.setDisplayedContents clears placeholder backgroundColor on non-opaque tiles, keeps it on opaque
        // tiles, and pins/unpins IOSurface useCount cleanly.
        let goodA = makeExposeSurface(200, 120, true, false, 40)
        let goodB = makeExposeSurface(200, 120, true, false, 80)
        let hadPlaceholderBG = exposeTile.layer.backgroundColor != nil
        exposeTile.layer.isOpaque = false
        exposeTile.setDisplayedContents(goodA, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
        let clearedBG = hadPlaceholderBG && exposeTile.layer.backgroundColor == nil
        let pinnedA = goodA.isInUse
        exposeTile.layer.backgroundColor = .black
        exposeTile.layer.isOpaque = true
        exposeTile.setDisplayedContents(goodB)
        let keptOpaqueBG = exposeTile.layer.backgroundColor == .black
        exposeTile.layer.isOpaque = false
        let swappedPin = !goodA.isInUse && goodB.isInUse
        exposeTile.setDisplayedContents(nil)
        let releasedPin = !goodB.isInUse
        ok(
            "Tile.setDisplayedContents pins displayed IOSurface and clears placeholder backgroundColor on non-opaque tiles",
            pinnedA && swappedPin && releasedPin && clearedBG && keptOpaqueBG)

        // Verify Tile.deinit releases displayedSurface and directFeed pins without explicit clearing.
        let deinitSurf = makeExposeSurface(200, 120, true, false, 60)
        let feedSurf = makeExposeSurface(200, 120, true, false, 70)
        var handoffStayedPinned = false
        autoreleasepool {
            let tempTile = Tile(id: 9752, window: nil, size: CGSize(width: 200, height: 120), origin: .zero)
            tempTile.setDisplayedContents(deinitSurf)
            if let p = Presenter(CGSize(width: 64, height: 64), nil) {
                let armed = tempTile.armDirectFeed(
                    presenter: p, width: 200, height: 120, crop: CGRect(x: 0, y: 0, width: 200, height: 120),
                    rect: CGRect(x: 0, y: 0, width: 1, height: 1), surface: feedSurf, reportMeter: false)
                _ = tempTile.clearDirectFeed { handed, _, _ in
                    handoffStayedPinned = armed && handed.isInUse
                }
                _ = tempTile.armDirectFeed(
                    presenter: p, width: 200, height: 120, crop: CGRect(x: 0, y: 0, width: 200, height: 120),
                    rect: CGRect(x: 0, y: 0, width: 1, height: 1), surface: feedSurf, reportMeter: false)
                p.teardown()
            }
        }
        ok(
            "Tile.deinit and clearDirectFeed handoff preserve IOSurface useCount balance",
            handoffStayedPinned && !deinitSurf.isInUse && !feedSurf.isInUse)

        // Verify CanvasView.directLast pins/unpins cleanly and endDirect hands off without dropping useCount.
        let directSurf = makeExposeSurface(200, 120, true, false, 95)
        v.directLast = (directSurf, CGRect(x: 0, y: 0, width: 1, height: 1), nil)
        let directLastPinned = directSurf.isInUse
        v.directLast = nil
        ok("CanvasView.directLast pins and releases IOSurface useCount", directLastPinned && !directSurf.isInUse)

        // Capture/LOD/Camera performance & PageFull safety regression suite.
        do {
            let vp = CanvasView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
            let a = vp.add(id: 9801, window: nil2(), size: CGSize(width: 900, height: 600), centre: .zero)
            let b = vp.add(
                id: 9802, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 960, y: 0))
            a.lod = LOD(res: 1.0, fps: vp.effectiveMaxHz)
            b.lod = LOD(res: 1.0, fps: 5)
            b.media = .audio
            b.videoAt = 0
            vp.focus = a
            vp.cam = Camera(scale: 0.75, offset: CGPoint(x: 400, y: 450))
            // Focus tile stays full maxHz while non-focus audio-only tile caps at <= 30 fps and preferWindowCapture never thrashes.
            vp.testOnBatteryOverride = false
            defer { vp.testOnBatteryOverride = nil }
            vp.hold = .inside(a)
            vp.inAt = CACurrentMediaTime()
            vp.updateLOD(force: true)
            let focusFullRate = a.wanted.fps == vp.effectiveMaxHz
            let audioCapped30 = b.wanted.fps <= 30
            let noPreferWindowThrash = !a.preferWindowCapture && !b.preferWindowCapture
            ok(
                "non-focus audio-only tile caps at <= 30 fps while focused stays maxHz and preferWindowCapture stays off",
                focusFullRate && audioCapped30 && noPreferWindowThrash)

            // Focus inside-loss 1.2 s grace keeps maxHz when away === focus (e.g. Split divider / edge crossing)
            // and drops immediately when away == nil (explicit clickOutside / overview).
            vp.exiting = true
            vp.hold = .away(a, nil)
            vp.exiting = false
            vp.updateLOD(force: true)
            let keptDuringGrace = a.wanted.fps == vp.effectiveMaxHz && a.focusLeftInsideAt > 0
            a.focusLeftInsideAt = CACurrentMediaTime() - CanvasView.focusInsideGrace - 0.1
            vp.updateLOD(force: true)
            let droppedAfterGrace = a.wanted.fps < vp.effectiveMaxHz || vp.effectiveMaxHz <= 60
            // Re-enter and exit with away == nil -> drops immediately without grace.
            vp.hold = .inside(a)
            vp.inAt = CACurrentMediaTime()
            vp.updateLOD(force: true)
            vp.exiting = true
            vp.hold = .free
            vp.exiting = false
            vp.updateLOD(force: true)
            let droppedNoAway = a.focusLeftInsideAt == 0
            ok(
                "focus inside-loss 1.2 s grace preserves maxHz on Split/edge crossing and clears after grace or explicit exit",
                keptDuringGrace && droppedAfterGrace && droppedNoAway)

            // PageFull updateLOD guards: while page != nil, updateLOD never fires endFull() or unhides stack siblings.
            let c = vp.add(
                id: 9803, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 1920, y: 0))
            vp.piles = [[a.id, c.id]]
            c.layer.isHidden = true
            vp.full = (a.id, a.size)
            vp.page = (a.id, a.size, true)
            vp.cam = Camera(scale: 0.2, offset: CGPoint(x: -5000, y: -5000))  // deliberately off tileView(a)
            vp.updateLOD(force: true)
            let pageKeptFull = vp.full?.id == a.id && vp.page?.id == a.id && c.layer.isHidden
            vp.page = nil
            vp.full = nil
            vp.piles = []
            ok("PageFull guards prevent updateLOD from aborting full or unhiding stack siblings", pageKeptFull)

            // stir() skipped and awake hidden during solid(true) or directTile != nil.
            vp.bg.isHidden = false
            vp.directTile = nil
            vp.stir()
            let stirShownOverview = !vp.awake.isHidden
            vp.bg.isHidden = true
            vp.stir()
            let stirHiddenSolid = vp.awake.isHidden
            vp.bg.isHidden = false
            vp.stir()
            vp.directTile = a
            vp.stir()
            let stirHiddenDirect = vp.awake.isHidden
            vp.directTile = nil
            ok(
                "stir() hides awake during solid(true) and directTile while staying available in overview",
                stirShownOverview && stirHiddenSolid && stirHiddenDirect)

            // Main display link pauses when inside != nil && hand != nil past initial entry settle; lastTick resets on OOS pause.
            vp.hold = .inside(a)
            vp.handStill = 0
            vp.inAt = CACurrentMediaTime() - 0.2
            vp.fly = nil
            vp.steering = nil
            vp.landingLODDue = false
            vp.lastMove = 0
            let linkPausedForHand =
                hand != nil
                ? !vp.hasActiveMotion(now: CACurrentMediaTime(), budget: 6, most: 6, keys: false, pacing: false)
                : true
            vp.exiting = true
            vp.hold = .free
            vp.exiting = false
            vp.lastTick = CACurrentMediaTime()
            testAway = true
            vp.awayAt = CACurrentMediaTime() - 60
            vp.updateLOD(force: true)
            let isAsleep: Bool = {
                Tile.lock.lock()
                defer { Tile.lock.unlock() }
                return Tile.asleep
            }()
            let clearedLastTick = vp.lastTick == 0 && isAsleep && vp.link?.isPaused != false
            testAway = false
            vp.awayAt = 0
            ok(
                "main link yields to Hand inside a tile and resets lastTick = 0 when pausing out of sight",
                linkPausedForHand && clearedLastTick)

            // landingLODDue dispatches updateLOD asynchronously after stepStreams instead of stalling the tick commit.
            vp.fly = nil
            vp.steering = nil
            vp.settled = true
            vp.landingLODDue = true
            _ = vp.stepStreams(now: CACurrentMediaTime(), most: 6)
            let clearedSync = !vp.landingLODDue
            ok("stepStreams dispatches landingLODDue asynchronously outside the frame commit", clearedSync)
        }
    }
}

/// Pumps the main run loop in 10 ms slices until `cond` turns true or `timeout` expires so async timers don't flake on loaded CI VMs.
private func waitUntil(_ timeout: Double = 1.5, _ cond: () -> Bool) {
    let end = Date().addingTimeInterval(timeout)
    while !cond(), Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
}

/// Regression checks for DisplayGate transition classes, deterministic pausedLooks front-tile fallback, Swap
/// pausedLooks, watchMissed backoff/pruning, songOf cache, topWindowCache, and OOS setLive deferral.
private func wsLaunchSafetyChecks(_ ok: (String, Bool) -> Void) {
    // 1. DisplayGate.whenQuietForStageLaunch honors 1.5 s fullscreen window (independent of 2.6 s hardware)
    //    and still waits full 2.6 s for real hardware display transitions.
    let savedGate = DisplayGate.lastChange
    defer { DisplayGate.lastChange = savedGate }
    let now = CACurrentMediaTime()
    DisplayGate.lastChange = now - 10
    DisplayGate.markFullScreenChanged(at: now - 1.42)
    var stageFired = 0
    DisplayGate.whenQuietForStageLaunch { stageFired += 1 }
    let waitedBeforeFS = stageFired == 0
    waitUntil(1.2) { stageFired == 1 }
    let firedAfterFS = stageFired == 1
    DisplayGate.lastChange = now - 10
    DisplayGate.markChanged(at: CACurrentMediaTime() - 1.42, real: true)
    let hardwareStillBlocks = !DisplayGate.isQuietForStageLaunch()
    ok(
        "DisplayGate.whenQuietForStageLaunch fires after 1.5 s fullscreen quiet while honoring 2.6 s hardware",
        waitedBeforeFS && firedAfterFS && hardwareStillBlocks)

    // 2. pausedLooks() deterministic front-tile fallback when zOrder is empty (cold launch with 5 tiles / 2 places).
    let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1084))
    v.places = [
        CGRect(x: 4000, y: 0, width: 1728, height: 1084),
        CGRect(x: 5800, y: 0, width: 1728, height: 1084),
    ]
    var ts: [Tile] = []
    let usedTimes: [Double] = [10, 20, 50, 50, 30]
    for i in 0..<5 {
        let t = v.add(
            id: CGWindowID(9800 + i), window: nil2(), size: CGSize(width: 1704, height: 1041),
            centre: CGPoint(x: CGFloat(i) * 1800, y: 0), appearing: false)
        t.slot = i % 2
        t.staged = true
        t.region = nil
        t.used = usedTimes[i]
        ts.append(t)
    }
    v.focus = nil
    v.zOrder = []
    v.pausedLooks()
    let liveIDs = Set(ts.filter { $0.paused == nil }.map(\.id))
    let sharedIDs = Set(ts.filter { $0.paused == .shared }.map(\.id))
    // Slot 0 has tiles 9800 (used 10), 9802 (used 50), 9804 (used 30) -> winner 9802.
    // Slot 1 has tiles 9801 (used 20), 9803 (used 50) -> winner 9803.
    ok(
        "pausedLooks picks 1 deterministic front tile per slot when zOrder is empty (highest used, tie-break id)",
        liveIDs == Set([9802, 9803]) && sharedIDs == Set([9800, 9801, 9804]))

    // Tie-break on equal `used` chooses highest window ID deterministically.
    ts[0].used = 50
    ts[2].used = 50
    ts[4].used = 50
    v.pausedLooks()
    ok(
        "pausedLooks breaks equal-used ties deterministically by highest window ID",
        ts[4].paused == nil && ts[0].paused == .shared && ts[2].paused == .shared)

    // 3. reached() calls pausedLooks() when tiles.count > places.count so newly staged shared tiles pause immediately.
    let newcomer = v.add(
        id: 9810, window: nil2(), size: CGSize(width: 1704, height: 1041),
        centre: CGPoint(x: 9000, y: 0), appearing: false)
    newcomer.slot = 0
    newcomer.used = 5  // older than existing slot 0 front tile 9804 (used 50)
    v.reached(newcomer, v.place(newcomer)!, 0)
    ok(
        "reached pauses covered same-place tiles via pausedLooks before updateLOD",
        newcomer.paused == .shared && v.tiles.values.filter { $0.paused == nil }.count == 2)

    // 4. Swap.exchange() runs pausedLooks() so covered same-place tiles stay <= places.
    ts[0].paused = nil
    ts[0].region = nil
    v.exchange(ts[0], ts[1])
    ok(
        "Swap.exchange invokes pausedLooks keeping live unpaused tiles <= places",
        v.tiles.values.filter { $0.paused == nil }.count <= v.places.count)

    // 5. watchMissed prunes dead/non-UI PIDs and respects backoff timestamps in hasDueWatchMissed().
    let deadPid: pid_t = 999_992
    v.watchMissed.insert(deadPid)
    v.watchMissedBackoff[deadPid] = (tries: 1, nextAt: 0)
    let deadDue = v.hasDueWatchMissed(at: CACurrentMediaTime())
    let deadPruned = !v.watchMissed.contains(deadPid) && v.watchMissedBackoff[deadPid] == nil
    let selfPid = getpid()
    let nowCheck = CACurrentMediaTime()
    v.watchMissed.insert(selfPid)
    v.watchMissedBackoff[selfPid] = (tries: 2, nextAt: nowCheck + 10)
    let deferredWhileBackedOff = !v.hasDueWatchMissed(at: nowCheck)
    let dueAfterBackoff = v.hasDueWatchMissed(at: nowCheck + 11)
    v.watchMissed.remove(selfPid)
    v.watchMissedBackoff.removeValue(forKey: selfPid)
    ok(
        "watchMissed prunes dead PIDs and respects exponential backoff in hasDueWatchMissed",
        !deadDue && deadPruned && deferredWhileBackedOff && dueAfterBackoff)

    // 6. MediaLookupCache songOf cache deduplicates resize-only changes and invalidates on title/playing change.
    let cache = v.mediaState.cache
    let song = Song(title: "Example Song", by: "Example Artist")
    let fullSz = CGSize(width: 1704, height: 1041)
    let splitSz = CGSize(width: 861, height: 1084)
    cache.storeSong(
        for: 9802, title: "Example Song", playing: true, size: fullSz, at: 50.0, song: song)
    let resizeHit = cache.cachedSong(for: 9802, title: "Example Song", playing: true, size: splitSz, now: 54.0) == song
    let resizeExpired =
        cache.cachedSong(for: 9802, title: "Example Song", playing: true, size: splitSz, now: 60.0) == nil
    let titleMiss = cache.cachedSong(for: 9802, title: "Next Song", playing: true, size: fullSz, now: 51.0) == nil
    let playMiss = cache.cachedSong(for: 9802, title: "Example Song", playing: false, size: fullSz, now: 51.0) == nil
    ok(
        "MediaLookupCache caches songOf across split/focus resizes and misses on title, play-state, or cooldown expiry",
        resizeHit && resizeExpired && titleMiss && playMiss)

    // 7. OOS setLive deferral: stageNarrow while outOfSight defers without waking a background swap.
    let savedAway = testAway
    defer { testAway = savedAway }
    testAway = true
    v.stageNarrow = true
    v.deferredSetLive = false
    let deferredPredicate = CanvasView.shouldDeferSetLive(
        outOfSight: v.outOfSight, stageNarrow: v.stageNarrow, systemAsleep: false, screenLocked: false,
        sinceSpaceChange: 5.0)
    testAway = false
    let allowedVisible = !CanvasView.shouldDeferSetLive(
        outOfSight: v.outOfSight, stageNarrow: v.stageNarrow, systemAsleep: false, screenLocked: false,
        sinceSpaceChange: 5.0)
    ok(
        "setLive deferral blocks automatic stageNarrow widening while out of sight and permits it when visible",
        deferredPredicate && allowedVisible)

    // 8. Priority upgrade shortens an in-flight hardware-gated deferral timer to the shorter Space fence.
    do {
        let prevSpaceAt = Tile.lastSpaceChangeAt
        let prevActive: Int = {
            Tile.lock.lock()
            defer { Tile.lock.unlock() }
            return Tile.activeStreams
        }()
        let prevAsleep = Tile.isSystemAsleep
        let prevAway = Tile.isOutOfSight
        defer {
            Tile.lastSpaceChangeAt = prevSpaceAt
            Tile.lock.lock()
            Tile.activeStreams = prevActive
            Tile.lock.unlock()
            Tile.isSystemAsleep = prevAsleep
            Tile.isOutOfSight = prevAway
        }
        Tile.isSystemAsleep = { false }
        Tile.isOutOfSight = { false }
        Tile.lock.lock()
        Tile.activeStreams = 1
        Tile.lock.unlock()
        let prioTile = Tile(id: 9899, window: nil2(), size: CGSize(width: 900, height: 600), origin: .zero)
        prioTile.testForceDeferWindow = true
        prioTile.wanted = LOD(res: 1, fps: 30)
        let tNow = CACurrentMediaTime()
        DisplayGate.lastChange = tNow - 10
        DisplayGate.markChanged(at: tNow, real: true)  // ~2.6 s hardware gate
        Tile.lastSpaceChangeAt = tNow - 0.35  // ~0.15 s Space gate
        let nonPrioDeferred = prioTile.setLOD(LOD(res: 1, fps: 30), fresh: true, priority: false)
        let prioUpgraded = prioTile.setLOD(LOD(res: 1, fps: 30), fresh: true, priority: true)
        waitUntil(1.2) { prioTile.lod == LOD(res: 1, fps: 30) }
        let firedEarly = prioTile.lod == LOD(res: 1, fps: 30)
        prioTile.testForceDeferWindow = false
        ok(
            "priority: true upgrade shortens an in-flight hardware-gated deferral timer to the Space fence",
            !nonPrioDeferred && !prioUpgraded && firedEarly)
    }

    // 9. syncVisibilityState preserves pending screenSettleNeeded when cancelled while going out of sight,
    //    and cancels handWatchTimer cleanly; setPaused(.shared) preserves waking skeleton when blank.
    do {
        let prevAway = testAway
        defer { testAway = prevAway }
        testAway = false
        v.scheduleScreenSettle(delay: 0.55)
        let clearedWhileScheduled = !v.screenSettleNeeded
        v.armHandWatch()
        let armedWatch = v.handWatchTimer != nil
        testAway = true
        _ = v.syncVisibilityState()
        let restoredSettleFlag = v.screenSettleNeeded && v.handWatchTimer == nil
        testAway = false
        _ = v.syncVisibilityState()
        ok(
            "syncVisibilityState preserves screenSettleNeeded on OOS cancel and stops handWatchTimer",
            clearedWhileScheduled && armedWatch && restoredSettleFlag)

        let blankShared = v.add(
            id: 9898, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 5000, y: 0),
            appearing: false)
        blankShared.layer.contents = nil
        blankShared.sneak = nil
        let face = CALayer()
        let says = CATextLayer()
        face.addSublayer(says)
        blankShared.layer.addSublayer(face)
        blankShared.says = says
        v.setPaused(blankShared, .shared)
        ok(
            "setPaused(.shared) preserves waking skeleton when tile has no live contents yet",
            blankShared.says != nil)
    }
}

/// PageFull origin preservation and zero-ghosting across Split Focus (1-place & 2-place), Collapsed Stack,
/// Fanned Stack, Standalone Overview, and Standalone Focus Mode, plus grow() suppression and SystemPressure snap guard.
private func pageFullOriginsChecks(_ ok: (String, Bool) -> Void) {
    let savedGate = DisplayGate.lastChange
    defer { DisplayGate.lastChange = savedGate }
    let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    let stage = CGRect(x: 4000, y: 1000, width: 1808, height: 1135)
    v.stageBounds = Area(each: [stage])
    v.stageParts = 1
    v.places = [CGRect(x: 4072, y: 1042, width: 1728, height: 1085)]

    // 1. Split Focus -> pageStart -> pageEnd (on a 1-place stage: zero self-abort, restores Split side-by-side).
    let sa = v.add(
        id: 9801, window: nil2(), size: CGSize(width: 597, height: 800), centre: CGPoint(x: 0, y: 0), appearing: false)
    let sb = v.add(
        id: 9802, window: nil2(), size: CGSize(width: 597, height: 800), centre: CGPoint(x: 700, y: 0), appearing: false
    )
    sa.staged = true
    sb.staged = true
    let sp = SplitPair(
        left: sa.id, right: sb.id, leftWas: CGSize(width: 900, height: 700), rightWas: CGSize(width: 900, height: 700),
        leftZoom: 1, rightZoom: 1, ratio: .even)
    v.piles = [sp.pile]
    v.splits = [sp]
    v.splitPair = sp
    v.splitState.from = Camera(scale: 0.5, offset: CGPoint(x: 100, y: 80))
    v.splitState.mid = CGPoint(x: 350, y: 0)
    v.splitState.zoom = 1
    v.layoutSplitPair(sp, animated: false)
    v.liveHalves(sa, sb)
    v.focus = sa
    let preLeftPlace = v.place(sa)
    let preRightPlace = v.place(sb)
    ok(
        "1-place Split Focus places halves side-by-side non-overlapping with stage regions on both",
        preLeftPlace != nil && preRightPlace != nil && preLeftPlace?.intersects(preRightPlace!) == false
            && sa.region == preLeftPlace && sb.region == preRightPlace)
    // Clicking the right half in 1-place Split keeps BOTH halves live (`region != nil`, `paused == nil`).
    v.focusOn(sb)
    let bothKeptLiveOnFocus =
        sa.region != nil && sb.region != nil && sa.paused == nil && sb.paused == nil
    // Changing Split ratio updates `sb.region.origin` to match the new right-half origin (no left-half bleed).
    let oldRightX = sb.region?.minX ?? -1
    v.setSplitRatio(.wideLeft)
    let rightOriginShifted =
        sb.region?.origin == v.place(sb)?.origin && (sb.region?.minX ?? -1) > oldRightX
        && sa.region?.intersects(sb.region ?? .zero) == false
    v.setSplitRatio(.even)
    ok(
        "1-place Split keeps both halves live on focus switch and updates right region origin on ratio change",
        bothKeptLiveOnFocus && rightOriginShifted)
    v.pageStart(sa)
    let frame0Steady = v.splitSeam?.isHidden == false && v.pageCover?.layer?.zPosition == 7
    waitUntil(1.5) { v.pageGlidePending == nil }
    let splitSuspended =
        v.page?.id == sa.id && v.splitPair == nil && v.splitSeam?.isHidden == true && sa.strip.isHidden
        && v.pageCover?.layer?.zPosition == 7 && v.fly == nil
    v.pageEnd(sa)
    let splitRestored =
        v.page == nil && v.splitPair == sp && v.splitSeam?.isHidden == false
        && v.place(sa)?.intersects(v.place(sb) ?? .zero) == false
        && sa.region == v.place(sa) && sb.region == v.place(sb)
    ok(
        "Split Focus pageStart keeps frame-0 steady under fade-in then suspends Split UI behind opaque curtain",
        frame0Steady && splitSuspended)
    ok("Split Focus pageEnd restores Split Focus even when places.count == 1", splitRestored)
    v.pageCover?.removeFromSuperview()
    v.pageCover = nil
    v.endSplitPair(animated: false)

    // 2. Collapsed Stack -> pageStart -> updateLOD/layPiles keeps under-cards hidden -> pageEnd restores stack.
    let c0 = v.add(
        id: 9811, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 2000, y: 0),
        appearing: false)
    let c1 = v.add(
        id: 9812, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 2000, y: 0),
        appearing: false)
    let c2 = v.add(
        id: 9813, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 2000, y: 0),
        appearing: false)
    for c in [c0, c1, c2] { c.staged = true }
    v.piles = [[c0.id, c1.id, c2.id]]
    v.splits = []
    v.layPiles()
    v.dressStrips()
    let stackCam = Camera(scale: 0.65, offset: CGPoint(x: -700, y: 200))
    v.cam = stackCam
    v.apply()
    v.focus = c0
    v.pageStart(c0)
    let stackFrame0Steady = !c0.strip.isHidden && !c1.layer.isHidden
    // Wait for the entry curtain snap behind black, then verify layPiles keeps under-cards hidden.
    waitUntil(1.5) { v.pageGlidePending == nil }
    v.solid(true)
    v.cam = v.tileView(c0)
    v.apply()
    v.layPiles()
    let underStayedHidden =
        stackFrame0Steady && c1.layer.isHidden && c2.layer.isHidden && c0.strip.isHidden && v.page?.id == c0.id
    v.pageEnd(c0)
    let collapsedRestored =
        v.page == nil && !c1.layer.isHidden && !c0.strip.isHidden && v.cam.near(stackCam)
    ok("Collapsed Stack keeps sibling cards and strip hidden behind PageFull across layPiles", underStayedHidden)
    ok("Collapsed Stack pageEnd restores stack cards, strip, and pre-fullscreen camera", collapsedRestored)
    v.pageCover?.removeFromSuperview()
    v.pageCover = nil

    // 3. Fanned Stack -> pageStart preserves fan & hides shade -> refan blocked -> pageEnd restores fan & shade.
    v.fanOut(c0)
    let fanBefore = v.fan
    let fanCam = v.cam
    v.focus = c0
    v.pageStart(c0)
    waitUntil(1.5) { v.pageGlidePending == nil }
    v.refan()
    let fanPreserved =
        v.page?.id == c0.id && v.fan?.pile == fanBefore?.pile && v.shade.isHidden && c0.strip.isHidden
    v.pageEnd(c0)
    let fanRestored =
        v.page == nil && v.fan?.pile == fanBefore?.pile && !v.shade.isHidden && v.cam.near(fanCam)
    ok("Fanned Stack pageStart preserves fan state, hides shade, and suppresses refan aborts", fanPreserved)
    ok("Fanned Stack pageEnd restores fan, shade, and camera cleanly", fanRestored)
    v.pageCover?.removeFromSuperview()
    v.pageCover = nil
    // Closing the fullscreen tile mid-PageFull (forget) restores backdrop, fan shade, and clears PageFull state.
    v.pageStart(c0)
    waitUntil(1.5) { v.pageGlidePending == nil }
    v.forget(c0)
    let forgotCleanedUp =
        v.page == nil && v.pageOrigin == nil && v.pageExiting == nil && v.full == nil
        && !v.bg.isHidden && !v.shade.isHidden
    ok("forget(t) mid-PageFull restores backdrop/shade and clears pageOrigin/full cleanly", forgotCleanedUp)
    v.gather(follow: false)

    // 4. Standalone Overview + Focus Mode + grow() suppression + wide-stage crop + viewed + SystemPressure snap guard.
    let solo = v.add(
        id: 9821, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 4000, y: 500),
        appearing: false)
    solo.staged = true
    let overviewCam = Camera(scale: 0.42, offset: CGPoint(x: -1100, y: 120))
    v.cam = overviewCam
    v.apply()
    v.focus = solo
    v.stageBounds = Area(each: [CGRect(x: 4000, y: 1000, width: 3616, height: 1135)])
    v.stageParts = 2
    v.places = v.stageCuts.map { CGRect(x: $0.maxX - 1736, y: $0.maxY - 1093, width: 1728, height: 1085) }
    v.pageStart(solo)
    let wideCropActive =
        v.pageWideCrop?.size == CGSize(width: 2018, height: 1135) && v.place(solo) == v.pageWideCrop
    // Suppresses grow() ghost/scale animations during active page/pageCover.
    let subBefore = v.world.sublayers?.count ?? 0
    v.takeSize(solo, CGSize(width: 1808, height: 1135))
    v.sized(solo)
    let noGrowGhost =
        solo.layer.animation(forKey: "morphIn") == nil
        && solo.layer.animation(forKey: "transform.scale.x") == nil
        && (v.world.sublayers?.count ?? 0) == subBefore
    // viewed includes active page full-screen tile when resting at tileView.
    v.pageGlidePending = nil
    v.cam = v.tileView(solo)
    v.apply()
    let viewedInPage = v.viewed === solo
    v.pageEnd(solo)
    let overviewRestored =
        v.page == nil && v.full == nil && v.pageWideCrop == nil
        && solo.size == CGSize(width: 900, height: 600) && v.cam.near(overviewCam)
    ok(
        "wide-stage pageStart activates centered pageWideCrop immediately without waiting for narrowStage",
        wideCropActive)
    ok("Sizes.grow() spawns zero ghost layers or scale springs during PageFull", noGrowGhost)
    ok("CanvasView.viewed tracks the active PageFull tile for screen changes", viewedInPage)
    ok("Standalone Overview pageEnd restores exact size and overview camera", overviewRestored)
    v.pageCover?.removeFromSuperview()
    v.pageCover = nil

    // Standalone Focus Mode -> pageStart -> pageEnd preserves Focus Mode & original pre-Focus size.
    v.stageBounds = Area(each: [stage])
    v.stageParts = 1
    v.places = [CGRect(x: 4072, y: 1042, width: 1728, height: 1085)]
    v.full = (solo.id, CGSize(width: 900, height: 600))
    solo.size = v.focusSize
    v.cam = v.tileView(solo)
    v.apply()
    v.pageStart(solo)
    v.pageEnd(solo)
    ok(
        "Standalone Focus Mode pageEnd preserves Focus Mode and original pre-Focus size",
        v.page == nil && v.full?.id == solo.id && v.full?.was == CGSize(width: 900, height: 600)
            && solo.size == v.focusSize)
    v.pageCover?.removeFromSuperview()
    v.pageCover = nil

    // SystemPressure blocks scheduleTileSnap from copying 30 MB Retina IOSurfaces under memory pressure.
    if let surf = IOSurface(properties: [
        .width: 64, .height: 64, .bytesPerElement: 4, .bytesPerRow: 256,
        .pixelFormat: kCVPixelFormatType_32BGRA,
    ]) {
        solo.layer.contents = surf
        solo.canvasSnap = nil
        SystemPressure.noteMemoryPressure()
        v.scheduleTileSnap(solo, forFocus: false, minAge: 0)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let blockedUnderPressure = solo.canvasSnap == nil
        SystemPressure.resetForTesting()
        ok("scheduleTileSnap skips snapshot copy while SystemPressure is active", blockedUnderPressure)
    }
}

/// Zero-overhead tile corner lifecycle: Chrome.radius matches OS, solid(false) clears backgroundColor on live tiles
/// while preserving placeholder on empty tiles, and theme changes never re-apply placeholder behind live tiles.
private func tileCornerBackgroundChecks(_ ok: (String, Bool) -> Void) {
    let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    let live = v.add(id: 9851, window: nil2(), size: CGSize(width: 800, height: 500), centre: .zero, appearing: false)
    let empty = v.add(
        id: 9852, window: nil2(), size: CGSize(width: 800, height: 500), centre: CGPoint(x: 900, y: 0),
        appearing: false)
    if let surf = IOSurface(properties: [
        .width: 64, .height: 64, .bytesPerElement: 4, .bytesPerRow: 256,
        .pixelFormat: kCVPixelFormatType_32BGRA,
    ]) {
        live.layer.contents = surf
    }
    v.focus = live
    let prevAwayTC = testAway
    testAway = false
    if let sl = SteadyLight() {
        sl.wanted = true
        sl.markPresentedForTest()
        sl.layer.isHidden = false
        v.light = sl
        v.directTile = live
    }
    v.solid(true)
    let focusBlack = live.layer.backgroundColor == CGColor.black
    let lightSteadyOnSolid = v.light.map { !$0.layer.isHidden } ?? true
    v.solid(false)
    let clearedOnLiveKeptOnEmpty = live.layer.backgroundColor == nil && empty.layer.backgroundColor != nil
    let lightStillVisible = v.light.map { !$0.layer.isHidden } ?? true
    v.directTile = nil
    v.light = nil
    testAway = prevAwayTC
    v.settingChanged(.theme)
    let themePreservesClearLive = live.layer.backgroundColor == nil && empty.layer.backgroundColor != nil
    ok(
        "solid(true) keeps focused tile background black and SteadyLight steady, and solid(false) clears live tile corners",
        focusBlack && clearedOnLiveKeptOnEmpty && lightSteadyOnSolid && lightStillVisible)
    ok(
        "SettingsDispatch theme change updates placeholder only on empty tiles, keeping live tile corners clear",
        themePreservesClearLive)
}

/// Behavioral checks for macOS screenshot guards, foreign overlay cache bypass, systemSheetOver persistence,
/// edge-release grace, and skipping out-of-sight lidding on active microphone/camera recording tiles.
private func interopAndScreenshotChecks(_ ok: (String, Bool) -> Void) {
    let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    let t = v.add(id: 9871, window: nil2(), size: CGSize(width: 900, height: 600), centre: .zero, appearing: false)
    t.staged = true

    // 1. hold.didSet resets stale screenshot latches + panels on exit and preserves wide/foreign/reach per tile in systemSheetOver.
    let t2 = v.add(
        id: 9872, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 1000, y: 0),
        appearing: false)
    t2.staged = true
    v.hold = holdStep(v.hold, .enter(t))
    v.keysWas = true
    v.capWas = true
    v.panels = [CGRect(x: 0, y: 0, width: 1200, height: 800)]
    v.setWide(t, true, ["OpenPanel"], foreign: true)
    v.setReach(t, CGRect(x: 0, y: 0, width: 1000, height: 700))
    v.systemSheetOver.insert(t.id)
    v.systemSheetOver.insert(t2.id)
    v.hold = holdStep(v.hold, .end)
    let sheetPreservedAndLatchesReset =
        !v.keysWas && !v.capWas && v.panels.isEmpty && t.wide && t.foreign && t.reach != nil
        && v.systemSheetOver.contains(t.id) && v.systemSheetOver.contains(t2.id)
    // Without systemSheetOver, leaving the tile clears wide/foreign/reach as usual.
    v.systemSheetOver.remove(t.id)
    v.hold = holdStep(v.hold, .enter(t))
    v.hold = holdStep(v.hold, .end)
    let normalCleared = !t.wide && !t.foreign && t.reach == nil && v.systemSheetOver.contains(t2.id)
    v.systemSheetOver.removeAll()
    ok(
        "hold.didSet clears panels and screenshot latches on exit while preserving Open/Save capture per tile in systemSheetOver",
        sheetPreservedAndLatchesReset && normalCleared)

    // 2. backIn pre-entry gate and topWindowCache tightness (0.08 s, 8 pt, foreign panel bypass).
    let nowT = 500.0
    let pt = CGPoint(x: 600, y: 400)
    let clearAllowed = CanvasView.mayAttemptBackIn(
        at: pt, now: nowT, shotGuardUntil: 499.0, shotKeysHeld: false, pressedButtons: 0,
        edgeReleaseAt: 0, edgeX: nil, edgeY: nil)
    let blockedByShotGuard = !CanvasView.mayAttemptBackIn(
        at: pt, now: nowT, shotGuardUntil: 500.6, shotKeysHeld: false, pressedButtons: 0,
        edgeReleaseAt: 0, edgeX: nil, edgeY: nil)
    let blockedByShotKeys = !CanvasView.mayAttemptBackIn(
        at: pt, now: nowT, shotGuardUntil: 0, shotKeysHeld: true, pressedButtons: 0,
        edgeReleaseAt: 0, edgeX: nil, edgeY: nil)
    let blockedByMouseDown = !CanvasView.mayAttemptBackIn(
        at: pt, now: nowT, shotGuardUntil: 0, shotKeysHeld: false, pressedButtons: 1,
        edgeReleaseAt: 0, edgeX: nil, edgeY: nil)
    let blockedByEdgeGrace = !CanvasView.mayAttemptBackIn(
        at: CGPoint(x: 600, y: 798), now: nowT, shotGuardUntil: 0, shotKeysHeld: false, pressedButtons: 0,
        edgeReleaseAt: 499.8, edgeX: nil, edgeY: 799)
    let freshCache = (number: 42, point: CGPoint(x: 600, y: 400), at: nowT - 0.05)
    let cacheHitFresh =
        CanvasView.cachedTopWindowHit(
            cache: freshCache, at: NSPoint(x: 604, y: 404), windowNumber: 42, panelsEmpty: true, now: nowT) == true
    let cacheMissStale =
        CanvasView.cachedTopWindowHit(
            cache: freshCache, at: NSPoint(x: 600, y: 400), windowNumber: 42, panelsEmpty: true, now: nowT + 0.05)
        == nil
    let cacheMissFar =
        CanvasView.cachedTopWindowHit(
            cache: freshCache, at: NSPoint(x: 612, y: 400), windowNumber: 42, panelsEmpty: true, now: nowT) == nil
    let cacheBypassedWithPanel =
        CanvasView.cachedTopWindowHit(
            cache: freshCache, at: NSPoint(x: 600, y: 400), windowNumber: 42, panelsEmpty: false, now: nowT) == nil
    ok(
        "backIn gate rejects shotGuard, shotKeys, pressed mouse, and edge-release grace while allowing clear moves",
        clearAllowed && blockedByShotGuard && blockedByShotKeys && blockedByMouseDown && blockedByEdgeGrace)
    ok(
        "cachedTopWindowHit enforces 0.08 s / 8 pt freshness and bypasses immediately whenever any foreign panel exists",
        cacheHitFresh && cacheMissStale && cacheMissFar && cacheBypassedWithPanel)
    let foreignGraceHeld = !CanvasView.mayAttemptBackIn(
        at: pt, now: nowT, shotGuardUntil: 0, shotKeysHeld: false, pressedButtons: 0,
        edgeReleaseAt: 0, edgeX: nil, edgeY: nil, foreignOverlayGrace: true)
    let probeAllowed = CanvasView.shouldProbeTopWindow(
        now: nowT, lastProbeAt: nowT - 0.05, lastProbePoint: pt,
        currentPoint: CGPoint(x: pt.x + 5, y: pt.y), inFlight: false, pressedButtons: 0)
    let exitOnNotif = CanvasView.shouldExitForTopWindow(
        topWindow: 66, canvasWindow: 42, pressedButtons: 0, askedAt: pt, currentSeenAt: pt)
    ok(
        "generic overlay hit-test helpers gate probe, exit, and foreign-overlay re-entry grace",
        foreignGraceHeld && probeAllowed && exitOnNotif)
    let hiddenWin = CanvasWindow(
        contentRect: v.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    hiddenWin.isReleasedWhenClosed = false
    hiddenWin.contentView = v
    let savedSeenForProbe = seenAt
    let savedHoldForProbe = v.hold
    seenAt = pt
    v.hold = holdStep(v.hold, .enter(t))
    v.topProbeAt = 0
    v.probeTopWindow(over: t, force: true)
    let offscreenProbeSkipped =
        hiddenWin.windowNumber > 0 && !hiddenWin.isVisible && v.topProbeAt == 0 && v.inside === t
    v.hold = savedHoldForProbe
    seenAt = savedSeenForProbe
    hiddenWin.contentView = nil
    ok(
        "probeTopWindow skips WindowServer hit-testing when canvas window is hidden or offscreen",
        offscreenProbeSkipped)

    // 3. Separate isScreenSaverActive vs isScreenLocked prevents screensaver.didstop from waking behind lock screen.
    v.isScreenLocked = true
    v.isScreenSaverActive = true
    let bothSuspended = v.isLockedOrSaver && v.streamsRest
    v.isScreenSaverActive = false
    let stillLockedAfterSaverStop = v.isLockedOrSaver && v.streamsRest
    v.isScreenLocked = false
    let unlockedAfterLockClears = !v.isLockedOrSaver
    ok(
        "isScreenSaverActive stays separate from isScreenLocked so screensaver.didstop never wakes streams behind a locked screen",
        bothSuspended && stillLockedAfterSaverStop && unlockedAfterLockClears)

    // 4. Out-of-sight lidding skips tiles with active microphone/camera recording while lidding quiet/audio tiles.
    let recordingSkipped =
        !CanvasView.shouldLidOutOfSight(staged: true, hasWindow: true, painted: true, media: .recording)
        && CanvasView.shouldLidOutOfSight(staged: true, hasWindow: true, painted: true, media: .quiet)
        && CanvasView.shouldLidOutOfSight(staged: true, hasWindow: true, painted: true, media: .audio)
        && !CanvasView.shouldLidOutOfSight(staged: false, hasWindow: true, painted: true, media: .quiet)
    ok("out-of-sight lidding skips active recording tiles while covering quiet/audio tiles", recordingSkipped)
}

/// Regression checks for zoomed-Overview round-trips, Cmd-scroll out of scaled Split, Split->Focus & Fan->Focus
/// handoffs, Near-Full preset resize + collapsed stack settle, and PageFull `there == false` / interrupted Split
/// cleanup + post-display-change camera adaptation.
private func layoutCameraAndPageFullEdgeChecks(_ ok: (String, Bool) -> Void) {
    let savedGate = DisplayGate.lastChange
    defer {
        DisplayGate.lastChange = savedGate
        Camera.maxScale = 1
    }
    func land(_ v: CanvasView) {
        if let s = v.steering {
            v.cam = s.to
            v.steering = nil
        }
        if let f = v.fly {
            v.cam = f.to
            v.fly = nil
        }
        v.apply()
    }
    func wheel(_ dx: Int32, _ dy: Int32, phase: Int64, _ flags: CGEventFlags = []) -> NSEvent {
        let e = CGEvent(
            scrollWheelEvent2Source: nil, units: phase == 0 ? .line : .pixel, wheelCount: 2, wheel1: dy, wheel2: dx,
            wheel3: 0)!
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: phase == 0 ? 0 : 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        e.flags = flags
        return NSEvent(cgEvent: e)!
    }

    // Single-window Focus & Near-Full zoomed-Overview round-trip.
    do {
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1117))
        v.wantsLayer = true
        v.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1085)]
        let ts = (0..<6).map { i in
            let t = v.add(
                id: CGWindowID(9900 + i), window: nil2(), size: CGSize(width: 1400, height: 900),
                centre: CGPoint(x: CGFloat(i) * 1900, y: 0), appearing: false)
            t.staged = true
            v.name(t)
            return t
        }
        let customCam = Camera(scale: 0.55, offset: CGPoint(x: 120, y: 420))
        v.cam = customCam
        v.lookout = nil
        v.apply()
        let fitAll = v.allView()!
        let fitsOnlyAtAllView = !customCam.near(fitAll) && v.allWindows()!.near(fitAll)

        // Near-Full round-trip: returns to exact customCam; 2nd tap fits all.
        v.jump(to: ts[0])
        land(v)
        v.performOverview()
        let nearReturned = fitsOnlyAtAllView && v.fly?.to.near(customCam) == true
        land(v)
        v.performOverview()
        let secondTapFitAll = v.fly?.to.near(fitAll) == true
        land(v)
        ok(
            "Near-Full performOverview returns to exact zoomed/panned Overview and 2nd tap fits all",
            nearReturned && secondTapFitAll)

        // Focus Mode round-trip + switching tiles in Focus preserves original lookout.
        v.cam = customCam
        v.lookout = nil
        v.apply()
        v.focusWindow(ts[0])
        land(v)
        v.jump(to: ts[1])
        land(v)
        v.performOverview()
        let focusReturned = v.full == nil && v.fly?.to.near(customCam) == true
        land(v)
        ok("Focus Mode switch preserves original zoomed/panned Overview lookout on exit", focusReturned)

        // Closing the only visible tile in lookout falls back to allWindows().
        for i in 1..<ts.count {
            v.put(ts[i], CGPoint(x: 20_000 + CGFloat(i) * 1900, y: 0))
        }
        let soloCam = Camera(scale: 0.7, offset: CGPoint(x: 800, y: 500))
        v.cam = soloCam
        v.lookout = nil
        v.apply()
        v.jump(to: ts[0])
        land(v)
        ts[0].closing = true
        let expectedFallback = v.allWindows()!
        v.performOverview()
        let closedFallbackOK =
            !v.showsVisibleTile(at: soloCam) && v.fly?.to.near(expectedFallback) == true
        ok("closing the only visible tile in lookout falls back to allWindows()", closedFallbackOK)

        // 1-tile canvas at Near-Full still zooms out to allView.
        let one = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1117))
        one.wantsLayer = true
        one.places = v.places
        let o = one.add(id: 9919, window: nil2(), size: CanvasView.workSize, centre: .zero, appearing: false)
        o.staged = true
        one.name(o)
        one.focus = o
        one.cam = one.tileView(o)
        one.lookout = one.cam
        one.apply()
        one.performOverview()
        ok(
            "1-tile canvas at Near-Full zooms out to allView on performOverview",
            one.fly?.to.near(one.allView()!) == true && (one.fly?.to.scale ?? 1) <= 0.61)
    }

    // Cmd-scroll out of Split on scaled display + Split->Focus & Fan->Focus handoffs.
    do {
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 2560, height: 1440))
        v.wantsLayer = true
        v.places = [
            CGRect(x: 4000, y: 4000, width: CanvasView.tileSize.width, height: CanvasView.tileSize.height),
            CGRect(x: 6000, y: 4000, width: CanvasView.tileSize.width, height: CanvasView.tileSize.height),
        ]
        let ts = (0..<5).map { i in
            let t = v.add(
                id: CGWindowID(9920 + i), window: nil2(), size: CGSize(width: 1200, height: 800),
                centre: CGPoint(x: CGFloat(i) * 1600, y: 0), appearing: false)
            t.staged = true
            v.name(t)
            return t
        }
        let sp = SplitPair(
            left: ts[0].id, right: ts[1].id, leftWas: ts[0].size, rightWas: ts[1].size, leftZoom: 1, rightZoom: 1,
            ratio: .even)
        v.piles = [sp.pile, [ts[3].id, ts[4].id]]
        v.splits = [sp]
        v.settlePiles()
        let preCam = Camera(scale: 0.45, offset: CGPoint(x: 150, y: 500))
        v.cam = preCam
        v.lookout = nil
        v.apply()
        v.openSplit(sp, on: ts[0])
        land(v)
        v.layoutSplitPair(sp, animated: false)
        let splitScale = v.cam.scale
        // Command-scroll out of Split on scaled 2560x1440 keeps scale continuous (no snap to 1.0).
        v.scrollWheel(with: wheel(0, -1, phase: 1, .maskCommand))
        v.scrollWheel(with: wheel(0, -8, phase: 2, .maskCommand))
        let smoothExit =
            splitScale > 1.2 && v.splitPair == nil && v.held && Camera.maxScale >= v.reach - 0.001
            && (v.steering?.to.scale ?? 0) > 1.15
        v.scrollWheel(with: wheel(0, 0, phase: 4, .maskCommand))
        land(v)
        ok("Command-scroll out of Split on 2560x1440 stays continuous without snapping to 100%", smoothExit)

        // Split -> Focus handoff stays on current view (no 1-frame Overview flash) and preserves pre-split lookout.
        v.cam = preCam
        v.lookout = nil
        v.apply()
        v.openSplit(sp, on: ts[0])
        land(v)
        v.layoutSplitPair(sp, animated: false)
        v.focusWindow(ts[2])
        let smoothToFocus =
            v.splitPair == nil && v.full?.id == ts[2].id && v.fly != nil
            && v.fly?.to.near(v.tileView(ts[2])) == true && !v.cam.near(preCam)
            && v.lookout?.near(preCam) == true
        v.endFull()
        land(v)
        ok("focusWindow from Split hands off from live split view without flashing Overview", smoothToFocus)

        // Fan -> Focus inherits fan.from into lookout.
        let preFanCam = Camera(scale: 0.42, offset: CGPoint(x: 100, y: 450))
        v.cam = preFanCam
        v.lookout = nil
        v.apply()
        v.fanOut(ts[3])
        land(v)
        let fanFrom = v.fan!.from
        v.focusWindow(ts[4])
        let fanToFocusLookout = v.fan == nil && v.full?.id == ts[4].id && v.lookout?.near(fanFrom) == true
        v.endFull()
        land(v)
        ok("focusWindow from Fanned Stack inherits fan.from as lookout", fanToFocusLookout)
    }

    // Near-Full preset resize refits camera + collapsed stack settles on restored size.
    do {
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        v.wantsLayer = true
        v.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1085)]
        let t = v.add(
            id: 9930, window: nil2(), size: CGSize(width: 1440, height: 900), centre: .zero, appearing: false)
        t.staged = true
        v.name(t)
        v.focus = t
        v.cam = v.tileView(t)
        v.apply()
        let desktopScale = v.cam.scale
        v.takeSize(t, CGSize(width: 390, height: 700))
        v.sized(t)
        let targetAfterResize = v.fly?.to ?? v.cam
        ok(
            "Sizes.sized refits Near-Full camera when resizing Desktop to Mobile preset",
            desktopScale < 0.9 && targetAfterResize.near(v.tileView(t)) && targetAfterResize.scale > desktopScale + 0.05
        )

        // Collapsed stack under-cards re-layout when restored size settles in Sizes.sized.
        let c0 = v.add(
            id: 9931, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 3000, y: 0),
            appearing: false)
        let c1 = v.add(
            id: 9932, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 3000, y: 0),
            appearing: false)
        let c2 = v.add(
            id: 9933, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 3000, y: 0),
            appearing: false)
        for c in [c0, c1, c2] { c.staged = true }
        v.piles = [[c0.id, c1.id, c2.id]]
        v.settlePiles()
        v.full = (c0.id, CGSize(width: 900, height: 600))
        v.setSize(c0, size: v.focusSize)
        v.endFull()
        c0.want = nil
        v.takeSize(c0, CGSize(width: 900, height: 600))
        v.sized(c0)
        let expectedC1 = v.pileLook([c0, c1, c2], step: v.pileStep).first!.at
        ok(
            "Sizes.sized re-runs layPiles when stacked window restores from Focus size",
            hypot(c1.layer.position.x - expectedC1.x, c1.layer.position.y - expectedC1.y) < 2)
    }

    // PageFull `there == false` gating, interrupted-Split cleanup, and post-display-change camera adaptation.
    do {
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let stage = CGRect(x: 4000, y: 1000, width: 1808, height: 1135)
        v.stageBounds = Area(each: [stage])
        v.stageParts = 1
        v.places = [CGRect(x: 4072, y: 1042, width: 1728, height: 1085)]
        let sa = v.add(
            id: 9941, window: nil2(), size: CGSize(width: 597, height: 800), centre: CGPoint(x: 0, y: 0),
            appearing: false)
        let sb = v.add(
            id: 9942, window: nil2(), size: CGSize(width: 597, height: 800), centre: CGPoint(x: 700, y: 0),
            appearing: false)
        let solo = v.add(
            id: 9943, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 2400, y: 0),
            appearing: false)
        let other = v.add(
            id: 9944, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 4000, y: 0),
            appearing: false)
        for u in [sa, sb, solo, other] { u.staged = true }

        // Split PageFull exit when user already navigated away does not re-set splitPair/solid(true) or hijack cam,
        // and restores the split opener in Overview.
        let sp = SplitPair(
            left: sa.id, right: sb.id, leftWas: CGSize(width: 900, height: 700),
            rightWas: CGSize(width: 900, height: 700), leftZoom: 0.7, rightZoom: 0.7, ratio: .even)
        v.piles = [sp.pile]
        v.splits = [sp]
        v.layPiles()
        v.dressStrips()
        v.splitPair = sp
        let preSplitCam = Camera(scale: 0.5, offset: CGPoint(x: 200, y: 400))
        v.splitState.from = preSplitCam
        v.splitState.mid = CGPoint(x: 350, y: 0)
        v.splitState.zoom = 0.7
        v.layoutSplitPair(sp, animated: false)
        v.focus = sa
        v.pageStart(sa)
        waitUntil(1.5) { v.pageGlidePending == nil }
        let awayCam = Camera(scale: 0.4, offset: CGPoint(x: -500, y: 300))
        v.focus = other
        v.cam = awayCam
        v.solid(false)
        v.apply()
        v.pageEnd(sa)
        v.showOpeners(CGPoint(x: -2000, y: -2000))
        let splitAwayOK =
            v.splitPair == nil && v.splitSeam == nil && !v.bg.isHidden && v.cam.near(awayCam)
            && v.fitted[sa.id] == nil && v.fitted[sb.id] == nil
            && abs(sa.zoom - 0.7) < 0.01 && abs(sb.zoom - 0.7) < 0.01
            && !sa.strip.isHidden && !sb.strip.isHidden && sa.opener?.isHidden == false
        ok(
            "PageFull .split pageEnd with there == false restores halves and opener without hijacking cam or splitPair",
            splitAwayOK)
        v.pageCover?.removeFromSuperview()
        v.pageCover = nil

        // Focus PageFull exit while another tile owns Focus preserves active Focus and restores original size.
        v.full = (solo.id, CGSize(width: 900, height: 600))
        solo.size = v.focusSize
        v.focus = solo
        v.cam = v.tileView(solo)
        v.apply()
        v.pageStart(solo)
        waitUntil(1.5) { v.pageGlidePending == nil }
        v.full = (other.id, other.size)
        v.focus = other
        v.cam = v.tileView(other)
        v.solid(true)
        v.apply()
        v.pageEnd(solo)
        let focusOtherPreserved =
            v.full?.id == other.id && v.bg.isHidden && solo.size == CGSize(width: 900, height: 600)
            && v.cam.near(v.tileView(other))
        v.full = nil
        v.solid(false)
        v.pageCover?.removeFromSuperview()
        v.pageCover = nil
        ok(
            "PageFull .focus pageEnd with there == false restores origWas without clobbering unrelated active full",
            focusOtherPreserved)

        // Focus PageFull exit in Overview restores original size, strip/shadow, and stack badge/opener.
        let stackUnder = v.add(
            id: 9945, window: nil2(), size: CGSize(width: 900, height: 600), centre: solo.layer.position,
            appearing: false)
        stackUnder.staged = true
        v.piles = [sp.pile, [solo.id, stackUnder.id]]
        v.layPiles()
        v.dressStrips()
        v.full = (solo.id, CGSize(width: 900, height: 600))
        solo.size = v.focusSize
        v.focus = solo
        v.cam = v.tileView(solo)
        v.apply()
        v.pageStart(solo)
        waitUntil(1.5) { v.pageGlidePending == nil }
        v.full = nil
        v.focus = other
        v.solid(false)
        v.cam = awayCam
        v.apply()
        v.pageEnd(solo)
        v.showOpeners(CGPoint(x: -2000, y: -2000))
        let focusOverviewOK =
            v.full == nil && !v.bg.isHidden && solo.size == CGSize(width: 900, height: 600)
            && !solo.strip.isHidden && !solo.shadow.isHidden && v.cam.near(awayCam)
            && solo.badge?.isHidden == false && solo.opener?.isHidden == false
        v.piles = [sp.pile]
        v.forget(stackUnder)
        v.pageCover?.removeFromSuperview()
        v.pageCover = nil
        ok(
            "PageFull .focus pageEnd with there == false in Overview restores origWas, strip, badge, and opener",
            focusOverviewOK)

        // Interrupted PageFull cleanup from .split keeps halves hidden if another Focus is active, and restores
        // split opener on non-removing Overview recovery.
        v.splitPair = sp
        v.splitState.from = preSplitCam
        v.splitState.mid = CGPoint(x: 350, y: 0)
        v.splitState.zoom = 0.7
        v.layoutSplitPair(sp, animated: false)
        v.focus = sa
        v.pageStart(sa)
        waitUntil(1.5) { v.pageGlidePending == nil }
        v.splitPair = nil
        v.full = (other.id, other.size)
        v.solid(true)
        v.cleanupInterruptedPageFull(sa, clearFocusFull: false, removingTile: false)
        let keptHiddenUnderOtherFocus = v.bg.isHidden && sa.layer.isHidden && sb.layer.isHidden
        v.full = nil
        v.solid(false)
        v.splitPair = sp
        v.layoutSplitPair(sp, animated: false)
        v.focus = sa
        v.pageStart(sa)
        waitUntil(1.5) { v.pageGlidePending == nil }
        v.splitPair = nil
        v.cleanupInterruptedPageFull(sa, clearFocusFull: true, removingTile: false)
        v.showOpeners(CGPoint(x: -2000, y: -2000))
        let restoredOpenerOnInterrupt = !v.bg.isHidden && !sa.strip.isHidden && sa.opener?.isHidden == false
        ok(
            "cleanupInterruptedPageFull respects active Focus gating and restores opener on Overview return",
            keptHiddenUnderOtherFocus && restoredOpenerOnInterrupt)

        // Interrupted PageFull cleanup from .split via forget clears fitted and restores surviving half geometry.
        v.splitPair = sp
        v.splitState.from = preSplitCam
        v.splitState.mid = CGPoint(x: 350, y: 0)
        v.splitState.zoom = 0.7
        v.layoutSplitPair(sp, animated: false)
        v.focus = sa
        v.pageStart(sa)
        waitUntil(1.5) { v.pageGlidePending == nil }
        v.forget(sa)
        let interruptedSplitOK =
            v.page == nil && v.pageOrigin == nil && v.splitSeam == nil && !v.bg.isHidden
            && v.fitted[sb.id] == nil && abs(sb.zoom - 0.7) < 0.01
            && hypot(sb.layer.position.x - 350, sb.layer.position.y) < 2 && !sb.strip.isHidden
            && v.cam.near(preSplitCam)
        ok(
            "cleanupInterruptedPageFull from .split restores surviving half geometry, clears fitted, and recovers cam",
            interruptedSplitOK)

        // Post-display-change adaptCamera clamps stale 4K scale and recovers off-screen saved camera mid-PageFull.
        v.setFrameSize(CGSize(width: 3840, height: 2160))
        let stale4K = Camera(scale: 2.22, offset: CGPoint(x: -50_000, y: -50_000))
        v.cam = stale4K
        v.apply()
        v.focus = solo
        v.pageStart(solo)
        waitUntil(1.5) { v.pageGlidePending == nil }
        v.setFrameSize(CGSize(width: 1200, height: 800))
        v.cam = v.tileView(solo)
        v.apply()
        v.pageEnd(solo)
        let adaptedOK = v.cam.scale <= v.nearReach + 0.001 && v.showsVisibleTile(at: v.cam)
        v.pageCover?.removeFromSuperview()
        v.pageCover = nil
        ok("PageFull exit adapts stale post-display-change saved camera to <= nearReach with visible tiles", adaptedOK)
    }
}

/// Regression checks for Mission Control Exposé freeze/unfreeze, deep-idle gap detection, overview LOD caps
/// and quiet-dwell hysteresis, popup timer wakeups, deferred flight callbacks, and stage creation coalescing.
private func exposeAndTelemetryPerfChecks(_ ok: (String, Bool) -> Void) {
    func makePB(
        _ w: Int, _ h: Int, b: UInt8, g: UInt8, r: UInt8, gapBorder: Bool = false, attachSC: Bool = false
    ) -> (IOSurface, CMSampleBuffer)? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
        guard
            CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
                == kCVReturnSuccess, let pb,
            let rawSurf = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue()
        else { return nil }
        let surf = unsafeBitCast(rawSurf, to: IOSurface.self)
        if surf.lock(options: [], seed: nil) == kIOReturnSuccess {
            let p = surf.baseAddress.assumingMemoryBound(to: UInt8.self)
            for y in 0..<h {
                let row = p + y * surf.bytesPerRow
                for x in 0..<w {
                    let transparent = gapBorder && (x < 12 || x >= w - 12 || y < 12 || y >= h - 12)
                    row[x * 4] = transparent ? 0 : b
                    row[x * 4 + 1] = transparent ? 0 : g
                    row[x * 4 + 2] = transparent ? 0 : r
                    row[x * 4 + 3] = transparent ? 0 : 0xFF
                }
            }
            surf.unlock(options: [], seed: nil)
        }
        var fmt: CMVideoFormatDescription?
        guard
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &fmt) == noErr, let fmt
        else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard
            CMSampleBufferCreateForImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: pb, dataReady: true, makeDataReadyCallback: nil,
                refcon: nil, formatDescription: fmt, sampleTiming: &timing, sampleBufferOut: &sb) == noErr, let sb
        else { return nil }
        if attachSC,
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true)
                as? [NSMutableDictionary], let dict = attachments.first
        {
            let fullRect = CGRect(x: 0, y: 0, width: w, height: h).dictionaryRepresentation
            dict[SCStreamFrameInfo.status.rawValue] = SCFrameStatus.complete.rawValue
            dict[SCStreamFrameInfo.dirtyRects.rawValue] = [fullRect]
            dict[SCStreamFrameInfo.contentRect.rawValue] = fullRect
            dict[SCStreamFrameInfo.contentScale.rawValue] = 1.0
            dict[SCStreamFrameInfo.scaleFactor.rawValue] = 1.0
        }
        return (surf, sb)
    }

    // Exposé freeze: first Tile.gap freezes clean IOSurface off-main to immutable CGImage, releases CMSampleBuffer,
    // drops queued Tile.pending/Tile.paced frames, catches gaps during deepIdle, syncs MiniPlayer/Metal handoff,
    // and unfreezes static pages on the next clean frame through Tile's sample-buffer pipeline.
    do {
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1085))
        let t = v.add(
            id: 9910, window: nil2(), size: CGSize(width: 1704, height: 1041), centre: .zero, appearing: false)
        let cleanSurf: IOSurface? = autoreleasepool {
            guard let (s, sb) = makePB(64, 64, b: 0xAA, g: 0x55, r: 0x11) else { return nil }
            v.show(t, s, sampleBuffer: sb)
            return s
        }
        if let cleanSurf {
            let pinnedBefore = cleanSurf.isInUse && t.hasDisplayedSampleBuffer
            t.testTriggerGapFreeze()
            waitUntil(0.5) { asCGImage(t.layer.contents) != nil }
            let frozenNow = t.isExposeFrozen && asCGImage(t.layer.contents) != nil
            let releasedBeforeOverwrite = !cleanSurf.isInUse && !t.hasDisplayedSampleBuffer
            // Overwrite old IOSurface in-place to prove frozen CGImage cannot be corrupted by replayd.
            if cleanSurf.lock(options: [], seed: nil) == kIOReturnSuccess {
                memset(cleanSurf.baseAddress, 0, cleanSurf.allocationSize)
                cleanSurf.unlock(options: [], seed: nil)
            }
            var firstBlue: UInt8 = 0
            if let cg = asCGImage(t.layer.contents), let d = cg.dataProvider?.data, let ptr = CFDataGetBytePtr(d) {
                firstBlue = ptr[0]
            }
            // Next clean frame unfreezes back to live IOSurface + CMSampleBuffer.
            t.testResetExposeFrozen()
            let nextSurf: IOSurface? = autoreleasepool {
                guard let (s, sb) = makePB(64, 64, b: 0x22, g: 0xBB, r: 0x44) else { return nil }
                v.show(t, s, sampleBuffer: sb)
                return s
            }
            let unfroze =
                nextSurf.map {
                    !t.isExposeFrozen && (t.layer.contents is IOSurface) && $0.isInUse && t.hasDisplayedSampleBuffer
                } ?? false
            t.setDisplayedContents(nil)
            let releasedNext = nextSurf.map { !$0.isInUse && !t.hasDisplayedSampleBuffer } ?? false
            ok(
                "Exposé first gap freezes tile to immutable CGImage, releases CMSampleBuffer, and unfreezes on next clean frame",
                pinnedBefore && frozenNow && releasedBeforeOverwrite && firstBlue == 0xAA && unfroze && releasedNext)
        } else {
            ok("Exposé first gap freeze/unfreeze sample buffer setup", false)
        }

        // Drive deepIdle + Tile.gap + pending/paced clearing + static wasExposeFrozen unfreeze + Metal/MiniPlayer hooks.
        let t2 = v.add(
            id: 9919, window: nil2(), size: CGSize(width: 200, height: 120), centre: CGPoint(x: 2200, y: 0),
            appearing: false)
        let probes = Tile.edgeProbes(
            window: CGRect(x: 0, y: 0, width: 200, height: 120), in: CGRect(x: 0, y: 0, width: 200, height: 120))
        let fullEdges: Tile.EdgeCheck = (200, 120, probes, false)
        let clean1: IOSurface? = autoreleasepool {
            guard let (s, sb) = makePB(200, 120, b: 0x99, g: 0x33, r: 0x11, gapBorder: false, attachSC: true) else {
                return nil
            }
            // Establish baseline digest on clean frame 1.
            t2.testFeedSampleBuffer(sb, edges: fullEdges, fps: 120, idleSeconds: 0.1)
            _ = v.showPictures(tick: false)
            return s
        }
        if let clean1,
            let (stalePending, sbPending) = makePB(
                200, 120, b: 0x55, g: 0x55, r: 0x55, gapBorder: false, attachSC: true),
            let (_, sbGap) = makePB(200, 120, b: 0x99, g: 0x33, r: 0x11, gapBorder: true, attachSC: true),
            let (_, sbStaticClean) = makePB(200, 120, b: 0x99, g: 0x33, r: 0x11, gapBorder: false, attachSC: true)
        {
            // Pre-queue a stale pending frame and attach a MiniPlayer + Metal handoff observer.
            t2.testEnqueuePending(surface: stalePending, sampleBuffer: sbPending, paced: false)
            var beforeFreezeCalled = false
            var frozenHookImage: CGImage?
            let savedBefore = Tile.onExposeBeforeFreeze
            let savedFrozen = Tile.onExposeFrozen
            defer {
                Tile.onExposeBeforeFreeze = savedBefore
                Tile.onExposeFrozen = savedFrozen
            }
            Tile.onExposeBeforeFreeze = { tile in
                if tile === t2 { beforeFreezeCalled = true }
                savedBefore?(tile)
            }
            Tile.onExposeFrozen = { tile, img in
                if tile === t2 { frozenHookImage = img }
                savedFrozen?(tile, img)
            }
            // Feed a gapped Exposé frame while deeply idle (>2 s, quiet = 400 -> deepIdle skipMask active).
            t2.testFeedSampleBuffer(sbGap, edges: fullEdges, fps: 120, deepIdleQuiet: 400, idleSeconds: 10.0)
            let caughtInDeepIdle = t2.isExposeFrozen && !t2.testHasPendingOrPaced && !t2.hasUnsureSampleBuffer
            // A vsync showPictures(tick: true) right after gap must not overwrite back to IOSurface.
            _ = v.showPictures(tick: true)
            waitUntil(0.5) { asCGImage(t2.layer.contents) != nil && frozenHookImage != nil }
            _ = v.showPictures(tick: true)
            let stayedFrozen =
                asCGImage(t2.layer.contents) != nil && beforeFreezeCalled && frozenHookImage != nil
                && !clean1.isInUse && !t2.hasDisplayedSampleBuffer
            // Identical static clean frame after Exposé must unfreeze via wasExposeFrozen even with zero pixel diff.
            t2.testFeedSampleBuffer(sbStaticClean, edges: fullEdges, fps: 120, idleSeconds: 10.0)
            let clearedFlagAndQueued = !t2.isExposeFrozen && t2.testHasPendingOrPaced
            _ = v.showPictures(tick: false)
            let unfrozeStaticPage = (t2.layer.contents is IOSurface) && t2.hasDisplayedSampleBuffer
            t2.setDisplayedContents(nil)
            ok(
                "deepIdle catches Exposé gap on frame 0, clears Tile.pending, invokes freeze hooks, and unfreezes static pages",
                caughtInDeepIdle && stayedFrozen && clearedFlagAndQueued && unfrozeStaticPage)
        } else {
            ok("Exposé stream pipeline sample buffer setup", false)
        }
    }

    // Overview idle animating focus tile drops to 0.5x @ 10 fps while static overview focus keeps 1.0x,
    // lowered tiles require 3 quiet ticks before re-promoting to 1.0x, secondary gates match zoom thresholds,
    // and memory pressure sheds animating overview focus and fullBefore.
    do {
        let prevDomain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(
            prevDomain.merging(["batterySaver": false]) { _, new in new },
            forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(prevDomain, forName: UserDefaults.argumentDomain) }
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1085))
        let a = v.add(
            id: 9911, window: nil2(), size: CGSize(width: 1704, height: 1041), centre: CGPoint(x: 0, y: 0),
            appearing: false)
        let b = v.add(
            id: 9912, window: nil2(), size: CGSize(width: 1704, height: 1041), centre: CGPoint(x: 1800, y: 0),
            appearing: false)
        v.focus = a
        v.hold = .free
        v.cam = Camera(scale: 0.32, offset: CGPoint(x: 500, y: 540))
        a.lod = LOD(res: 1.0, fps: 30)
        a.rate = 30  // moving(a) == true
        a.media = .quiet
        b.lod = LOD(res: 0.5, fps: 10)
        b.rate = 10  // moving(b) == true
        b.media = .quiet
        v.fullBefore = a.id
        v.updateLOD(force: true)
        let animatingOverviewCapped = a.wanted.fps == 10 && a.wanted.res == 0.5
        let quietSecondaryBelow50NotBoosted = b.wanted.fps == 10

        // Static overview focus tile still keeps 1.0x crispness (0 MP/s).
        a.rate = 0
        v.updateLOD(force: true)
        let staticFocusKeptFullRes = a.wanted.res == 1.0 && a.wanted.fps == 10

        // Lowered overview focus tile holds 0.5x across 1-2 quiet ticks and re-promotes at 3 quiet ticks.
        a.lod = LOD(res: 0.5, fps: 10)
        a.rate = 7  // !moving(a) near 7-8 fps boundary
        a.overviewMovedRecently = true
        a.overviewQuietTicks = 1
        v.updateLOD(force: true)
        let heldHalfResDuringDwell = a.wanted.res == 0.5
        a.overviewQuietTicks = 3
        v.updateLOD(force: true)
        let promotedAfterDwell = a.wanted.res == 1.0
        a.lod = LOD(res: 1.0, fps: 30)
        a.overviewMovedRecently = false
        a.overviewQuietTicks = 0

        // Audio secondary tile still boosts at zoom >= 0.30 (0.32x -> 30 fps audio-only).
        b.media = .audio
        b.videoAt = 0
        v.updateLOD(force: true)
        let audioSecondaryAt32Boosted = b.wanted.fps == 30

        // Quiet animating secondary tile boosts once zoom >= 0.50.
        b.media = .quiet
        b.rate = 30
        b.lod = LOD(res: 0.75, fps: 30)
        v.cam = Camera(scale: 0.52, offset: CGPoint(x: 100, y: 540))
        v.updateLOD(force: true)
        let quietSecondaryAt52Boosted = b.wanted.fps == 60

        // SystemPressure sheds animating overview focus (<= 5 fps, <= 0.5x) and non-focus fullBefore (<= 0.5x).
        v.cam = Camera(scale: 0.32, offset: CGPoint(x: 500, y: 540))
        a.rate = 30
        b.rate = 0
        b.lod = LOD(res: 1.0, fps: 10)
        v.fullBefore = b.id
        SystemPressure.noteMemoryPressure()
        v.updateLOD(force: true)
        let pressureShedOverviewFocus = a.wanted.fps <= 5 && a.wanted.res <= 0.5 && b.wanted.res <= 0.5
        SystemPressure.resetForTesting()

        ok(
            "Overview idle animating focus drops to 0.5x@10fps with 3-tick quiet dwell, static keeps 1.0x, secondary gates match zoom, and pressure sheds",
            animatingOverviewCapped && quietSecondaryBelow50NotBoosted && staticFocusKeptFullRes
                && heldHalfResDuringDwell && promotedAfterDwell
                && audioSecondaryAt32Boosted && quietSecondaryAt52Boosted && pressureShedOverviewFocus)
    }

    // Rested (.shared/.concealed) and closing tiles at lod.res == 0 never force updateLOD()/refresh() loops.
    do {
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let live = v.add(
            id: 9913, window: nil2(), size: CGSize(width: 800, height: 500), centre: .zero, appearing: false)
        let shared = v.add(
            id: 9914, window: nil2(), size: CGSize(width: 800, height: 500), centre: CGPoint(x: 900, y: 0),
            appearing: false)
        let concealed = v.add(
            id: 9915, window: nil2(), size: CGSize(width: 800, height: 500), centre: CGPoint(x: 1800, y: 0),
            appearing: false)
        let closing = v.add(
            id: 9916, window: nil2(), size: CGSize(width: 800, height: 500), centre: CGPoint(x: 2700, y: 0),
            appearing: false)
        live.lod = LOD(res: 1.0, fps: 10)
        shared.lod = LOD(res: 0, fps: 0)
        shared.paused = .shared
        concealed.lod = LOD(res: 0, fps: 0)
        concealed.paused = .concealed
        closing.lod = LOD(res: 0, fps: 0)
        closing.closing = true
        v.settled = true
        v.lastMove = CACurrentMediaTime()  // full == false (mid-motion)
        v.updateLOD()
        let ignoredRestedTiles = !v.hasUnstartedLiveTile && v.settled
        live.lod = LOD(res: 0, fps: 0)
        let caughtUnstartedLive = v.hasUnstartedLiveTile
        ok(
            "updateLOD and refresh ignore .shared/.concealed/closing tiles at lod.res == 0 while catching unstarted live tiles",
            ignoredRestedTiles && caughtUnstartedLive)
    }

    // stepCamera defers afterFlight onto main.async while keeping holdKey active in the 1-turn gap and
    // cancelling stale callbacks when a new flight or focus switch supersedes them.
    do {
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let t = v.add(
            id: 9917, window: nil2(), size: CGSize(width: 800, height: 500), centre: .zero, appearing: false)
        v.focus = t
        var ran = false
        v.afterFlight = { ran = true }
        v.fly = nil
        let now = CACurrentMediaTime()
        v.testStepCamera(now: now, shown: now)
        let deferredSync = !ran && v.afterFlight == nil && v.afterFlightPending
        let keyEv = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: UInt16(kVK_ANSI_A))
        let heldInGap = keyEv.map { v.holdKey($0) } == true
        waitUntil(0.5) { ran && !v.afterFlightPending }

        // A new flight starting before the deferred block executes cancels the stale afterFlight callback.
        var staleRan = false
        v.afterFlight = { staleRan = true }
        v.fly = nil
        v.testStepCamera(now: now, shown: now)
        let pendingBeforeNewFlight = v.afterFlightPending
        v.glide(to: Camera(scale: 0.4, offset: CGPoint(x: 100, y: 100)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let staleBlocked = pendingBeforeNewFlight && !staleRan && !v.afterFlightPending
        v.fly = nil
        ok(
            "stepCamera defers afterFlight out of landing tick while preserving holdKey and cancelling stale flights",
            deferredSync && heldInGap && ran && staleBlocked)
    }

    // wakeLookTimer respects the 0.5 s active and 0.2 s lookSoon cadences during scroll/motion, wakes a 2.0 s
    // idle timer, and pulls immediately when called with urgent: true for clicks/modifiers/pokes.
    do {
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let t = v.add(
            id: 9918, window: nil2(), size: CGSize(width: 800, height: 500), centre: .zero, appearing: false)
        v.hold = holdStep(v.hold, .enter(t))
        if let lt = v.lookTimer {
            v.lookSoon = 0
            lt.fireDate = Date(timeIntervalSinceNow: 0.48)
            v.wakeLookTimer()
            let keptActiveCadence = lt.fireDate.timeIntervalSinceNow > 0.35

            v.lookSoon = CACurrentMediaTime() + 0.5
            lt.fireDate = Date(timeIntervalSinceNow: 0.19)
            v.wakeLookTimer()
            let keptSoonCadence = lt.fireDate.timeIntervalSinceNow > 0.14

            v.lookSoon = 0
            lt.fireDate = Date(timeIntervalSinceNow: 1.9)
            v.wakeLookTimer()
            let wokeFromIdle = lt.fireDate.timeIntervalSinceNow <= 0.25

            lt.fireDate = Date(timeIntervalSinceNow: 0.48)
            v.wakeLookTimer(urgent: true)
            let urgentWoke = lt.fireDate.timeIntervalSinceNow <= 0.10

            ok(
                "wakeLookTimer preserves 0.5 s / 0.2 s cadence on scroll/motion, wakes 2.0 s idle, and fires fast when urgent",
                keptActiveCadence && keptSoonCadence && wokeFromIdle && urgentWoke)
        } else {
            ok("wakeLookTimer test timer setup", false)
        }
    }

    // lidAway blocks scheduleMakeStageWhenQuiet and stageMakePending coalesces display-change bursts to 1.
    do {
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let savedGate = DisplayGate.lastChange
        let savedDefer = AppDelegate.deferStageForFullScreenLaunch
        defer {
            DisplayGate.lastChange = savedGate
            AppDelegate.deferStageForFullScreenLaunch = savedDefer
        }
        AppDelegate.deferStageForFullScreenLaunch = false
        DisplayGate.lastChange = CACurrentMediaTime() - DisplayGate.quietSeconds + 0.08
        v.lidAway = true
        v.scheduleMakeStageWhenQuiet()
        let blockedWhileLidAway = !v.stageMakePending
        v.lidAway = false
        v.scheduleMakeStageWhenQuiet()
        let armedOnce = v.stageMakePending
        v.scheduleMakeStageWhenQuiet()
        let stillCoalesced = v.stageMakePending
        v.lidAway = true  // drain the coalesced timer cleanly without calling makeStage in offscreen test
        waitUntil(0.5) { !v.stageMakePending }
        let drainedCleanly = !v.stageMakePending
        ok(
            "scheduleMakeStageWhenQuiet skips while lidAway and coalesces burst screen notices via stageMakePending",
            blockedWhileLidAway && armedOnce && stillCoalesced && drainedCleanly)
    }

    scenarioMatrixTests(ok)
    renderCursorAndPipRegressions(ok)
    renderWave2DRegressions(ok)
}

/// Cross-scenario regression suite covering move-out/bring-back, display/resolution transitions,
/// lid/sleep recovery, scenes, graveyard restore, and multi-browser profile matching.
private func scenarioMatrixTests(_ ok: (String, Bool) -> Void) {
    // Clamshell / no-stage bringBack keeps movedOut intact and card cross clickable.
    do {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        v.wantsLayer = true
        let id: CGWindowID = 99501
        let dummyAX = AXUIElementCreateApplication(0)
        let ph = v.markOut(id, at: .zero, "Docs", CGSize(width: 1100, height: 700), 1, nil)
        v.movedOut[id] = dummyAX
        v.places = []
        v.lidAway = false
        v.bringBack([id])
        let emptyPlacesSafe = v.movedOut[id] != nil && v.comingBack[id] == nil && ph.cross?.isHidden == false
        v.places = [CGRect(x: 4000, y: 4000, width: 1440, height: 900)]
        v.lidAway = true
        v.bringBack([id])
        let lidAwaySafe = v.movedOut[id] != nil && v.comingBack[id] == nil && ph.cross?.isHidden == false
        v.movedOut.removeAll()
        ok(
            "bringBack refuses when places are empty or lidAway without stranding movedOut",
            emptyPlacesSafe && lidAwaySafe)
    }

    // solid(true) hides loaders and moved-out marks and disables outMark(at:) hit-testing; solid(false) restores them.
    do {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        v.wantsLayer = true
        let b = v.add(
            id: 99502, window: nil2(), size: CGSize(width: 1000, height: 700), centre: .zero, appearing: false)
        b.staged = true
        let id: CGWindowID = 99503
        let ph = v.markOut(id, at: .zero, "Video", CGSize(width: 1000, height: 700), 1, nil)
        v.movedOut[id] = AXUIElementCreateApplication(0)
        let plainLoader = v.placeholder(
            at: CGPoint(x: 400, y: 0), "Saved", title: "Saved", letter: nil, incognito: false,
            size: CGSize(width: 800, height: 600), zoom: 1, appearing: false, expect: 99504)
        v.savedLoaderHidden.insert(ObjectIdentifier(plainLoader))
        plainLoader.strip.isHidden = true
        v.cam = Camera(scale: 1, offset: CGPoint(x: 720, y: 450))
        v.apply()
        let hitPt = v.cam.toView(CGRect(origin: ph.layer.position, size: .zero)).origin
        let hitBefore = v.outMark(at: hitPt) === ph
        v.solid(true)
        let hiddenSolid =
            ph.layer.isHidden && v.outMark(at: hitPt) == nil && plainLoader.layer.isHidden
            && plainLoader.shadow.isHidden && plainLoader.strip.isHidden
        v.solid(false)
        let restored =
            !ph.layer.isHidden && v.outMark(at: hitPt) === ph && !plainLoader.layer.isHidden
            && !plainLoader.shadow.isHidden && plainLoader.strip.isHidden
        v.movedOut.removeAll()
        ok(
            "solid(true) hides moved-out marks and loaders and solid(false) restores visibility and hit-testing",
            hitBefore && hiddenSolid && restored)
    }

    // outFrame clamps oversized homes, markOut dims behind fan shade, and moveOut exits Focus scale <= nearReach.
    do {
        let small = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let clamped = outFrame(
            home: CGRect(x: -444, y: -228, width: 2400, height: 1400), size: CGSize(width: 2400, height: 1400),
            on: small)
        let clampedOK = small.contains(clamped)

        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        v.wantsLayer = true
        v.piles = []
        v.places = [CGRect(x: 4000, y: 4000, width: 1440, height: 900)]
        let c1 = v.add(
            id: 99511, window: nil2(), size: CGSize(width: 900, height: 600), centre: .zero, appearing: false)
        let c2 = v.add(
            id: 99512, window: nil2(), size: CGSize(width: 900, height: 600), centre: .zero, appearing: false)
        let c3 = v.add(
            id: 99513, window: nil2(), size: CGSize(width: 900, height: 600), centre: .zero, appearing: false)
        for c in [c1, c2, c3] { c.staged = true }
        v.piles = [[c1.id, c2.id, c3.id]]
        v.settlePiles()
        v.fanOut(c1)
        let ph = v.markOut(99514, at: CGPoint(x: 1000, y: 0), "Moved", CGSize(width: 900, height: 600), 1, nil)
        let subs = v.world.sublayers ?? []
        let phIdx = subs.firstIndex(of: ph.layer) ?? Int.max
        let shadeIdx = subs.firstIndex(of: v.shade) ?? -1
        let belowShade = phIdx < shadeIdx && ph.layer.animation(forKey: "fan") != nil
        v.gather(follow: false)
        let restoredOnGather =
            (ph.layer.animation(forKey: "fan") as? CABasicAnimation).flatMap { ($0.toValue as? NSNumber)?.doubleValue }
            == 0

        // Moving out the focused tile on a scaled viewport exits Focus Mode with target scale <= nearReach.
        let focusW = max(2560, ceil(CanvasView.tileSize.width * 1.5))
        let focusH = max(1440, ceil(CanvasView.tileSize.height * 1.5))
        v.setFrameSize(CGSize(width: focusW, height: focusH))
        let focused = v.add(
            id: 99515, window: nil2(), size: CGSize(width: 1200, height: 800), centre: CGPoint(x: 2000, y: 0),
            appearing: false)
        focused.staged = true
        focused.ax = AXUIElementCreateApplication(0)
        focused.ownerPid = 1
        v.full = (focused.id, focused.size)
        v.focus = focused
        v.cam = v.tileView(focused)
        v.lookout = nil
        v.apply()
        let wasScaledFocus = v.cam.scale > v.nearReach + 0.2
        v.moveOut([focused])
        let targetScale = (v.fly?.to ?? v.cam).scale
        let exitedFocusClean = wasScaledFocus && v.full == nil && targetScale <= v.nearReach + 0.001
        v.movedOut.removeAll()
        v.fly = nil
        ok(
            "outFrame clamps oversized homes, markOut layers below fan shade, and moveOut exits Focus scale cleanly",
            clampedOK && belowShade && restoredOnGather && exitedFocusClean)
    }

    // Both halves of a split that leave, one after the other, keep their own sizes (MoveOut.swift, recordGraveyard).
    do {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        v.wantsLayer = true
        v.places = [CGRect(x: 4000, y: 4000, width: 1440, height: 900)]
        let own = CGSize(width: 1000, height: 700)
        func pair(_ ids: [CGWindowID]) -> [Tile] {
            v.splits = []
            v.piles = []
            let ts = ids.map { v.add(id: $0, window: nil2(), size: own, centre: .zero, appearing: false) }
            for c in ts {
                c.staged = true
                c.ax = AXUIElementCreateApplication(0)
                c.ownerPid = 1
            }
            _ = v.makeSplit(ts[0], ts[1], mid: .zero)
            return ts
        }
        for t in pair([99521, 99522]) {  // a pair that closes
            v.recordGraveyard(t)
            v.forget(t)
        }
        ok("both halves closed are kept with their own sizes", v.graveyard.suffix(2).map(\.size) == [own, own])
        v.moveOut(pair([99523, 99524]))
        ok("both halves moved out have their own sizes", v.outMarks.map(\.size) == [own, own])
        v.movedOut.removeAll()
        v.fly = nil
    }

    // bringBack during Focus Mode and Fanned Stack exits active modes cleanly and glides to tileView(mark).
    do {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        v.wantsLayer = true
        v.piles = []
        v.places = [CGRect(x: 4000, y: 4000, width: 1440, height: 900)]
        let a = v.add(
            id: 99521, window: nil2(), size: CGSize(width: 1000, height: 700), centre: .zero, appearing: false)
        let b = v.add(
            id: 99522, window: nil2(), size: CGSize(width: 1000, height: 700), centre: .zero, appearing: false)
        a.staged = true
        b.staged = true
        let outID1: CGWindowID = 99523
        let mark1 = v.markOut(outID1, at: CGPoint(x: 2200, y: 0), "FocusOut", CGSize(width: 1000, height: 700), 1, nil)
        v.movedOut[outID1] = AXUIElementCreateApplication(0)
        v.focus = a
        v.full = (a.id, a.size)
        v.solid(true)
        v.bringBack([outID1])
        let fromFocusOK =
            v.full == nil && !v.bg.isHidden && (v.fly?.to ?? v.cam).near(v.tileView(mark1))
        v.comingBack.removeAll()
        v.pollFast = 0
        v.fly = nil

        v.piles = [[a.id, b.id]]
        v.settlePiles()
        v.fanOut(a)
        let outID2: CGWindowID = 99524
        let mark2 = v.markOut(outID2, at: CGPoint(x: -2200, y: 0), "FanOut", CGSize(width: 1000, height: 700), 1, nil)
        v.movedOut[outID2] = AXUIElementCreateApplication(0)
        v.bringBack([outID2])
        let fromFanOK =
            v.fan == nil && !v.bg.isHidden && (v.fly?.to ?? v.cam).near(v.tileView(mark2))
        v.comingBack.removeAll()
        v.pollFast = 0
        v.fly = nil
        ok(
            "bringBack cleanly exits Focus Mode and Fanned Stack before gliding to the moved-out card",
            fromFocusOK && fromFanOK)
    }

    // focusSize clears notch overlap even when reach == 1, preserves windowed height, and windowed head bar offset is 0.
    do {
        let notched = CanvasView.focusSize(
            bounds: CGSize(width: 1512, height: 982), tileSize: CGSize(width: 3840, height: 2160), notchOverlap: 38)
        let windowed = CanvasView.focusSize(
            bounds: CGSize(width: 1512, height: 900), tileSize: CGSize(width: 3840, height: 2160), notchOverlap: 0)
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        v.wantsLayer = true
        let t = v.add(
            id: 99531, window: nil2(), size: CGSize(width: 1000, height: 700), centre: .zero, appearing: false)
        t.staged = true
        v.focus = t
        v.full = (t.id, t.size)
        v.cam = v.tileView(t)
        v.apply()
        v.showHead(t)
        let barTop = v.focusBar.map { abs($0.frame.maxY - (v.bounds.height - v.centeredTopSafeInset())) < 1 } ?? false
        v.hideHead()
        ok(
            "focusSize clears notchOverlap on 4K-to-notched moves and windowed Focus Bar shares exact 16 pt top inset matching Overview",
            notched == CGSize(width: 1512, height: 944) && windowed == CGSize(width: 1512, height: 900)
                && v.focusHeadBarTopOffset == 0 && barTop)
    }

    // focusFilled and solid(true) engage when reach caps at 2.5 even though focusSize * reach < bounds (edgeToEdge == false).
    do {
        let wideW = max(3840, ceil(CanvasView.tileSize.width * 2.8))
        let wideH = max(2160, ceil(CanvasView.tileSize.height * 2.8))
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: wideW, height: wideH))
        v.wantsLayer = true
        let t = v.add(
            id: 99541, window: nil2(), size: v.focusSize, centre: .zero, appearing: false)
        t.staged = true
        v.focus = t
        v.full = (t.id, CGSize(width: 1200, height: 800))
        v.cam = v.tileView(t)
        v.apply()
        let notEdge = !v.edgeToEdge(t) && v.focusSize.width * v.reach < v.bounds.width
        let filled = v.focusFilled(t)
        v.lastMove = 0
        v.testStepIdle(now: CACurrentMediaTime() + 1)
        let solidEngaged = v.bg.isHidden
        ok(
            "focusFilled engages solid(true) on 4K with capped reach even when edgeToEdge is false",
            notEdge && filled && solidEngaged)
    }

    // Transient overlays (NewWindowPopover, Toast, MiniPlayer, Renaming, top-anchored Switcher) reflow inside bounds.
    do {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        v.wantsLayer = true
        let t = v.add(
            id: 99551, window: nil2(), size: CGSize(width: 1000, height: 700), centre: .zero, appearing: false)
        t.staged = true
        let desc = BrowserDescriptor(
            bundleID: chromeID, shortName: "Chrome", fullName: "Google Chrome", engine: .chromium,
            privateLabel: "Incognito", url: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
            isRunning: true, pid: 1)
        let pop = NewWindowPopoverView(
            model: NewWindowLauncherModel(
                browsers: [desc], profiles: [:], webApps: [], openWebAppBundleIDs: [],
                selectedBrowserID: chromeID, query: ""),
            ink: v.ink, light: false, anchor: CGPoint(x: 500, y: 2000), opensDown: true)
        pop.position(in: CGRect(x: 0, y: 0, width: 1000, height: 700))
        let popClamped = pop.frame.maxY <= 700 - 12 && pop.frame.minY >= 12
        v.addSubview(pop)
        v.newWindowPopover = pop
        v.showToast("Checking overlay reflow")
        let mp = MiniPlayer(t, v)
        v.mini = mp
        v.miniNow = 900
        v.addSubview(mp)
        v.setFrameSize(CGSize(width: 1000, height: 700))
        let popoverDismissedOnResize = v.newWindowPopover == nil
        v.openSwitcher()
        v.setFrameSize(CGSize(width: 960, height: 680))
        let shrunkOK =
            popoverDismissedOnResize
            && v.miniNow == 900
            && mp.frame.width - 2 * MiniPlayer.halo <= 960 * 0.6 + 1
            && v.bounds.contains(mp.frame)
            && (v.toast.map { v.bounds.contains($0.frame) } ?? false)
            && (v.modal.map { v.bounds.contains($0.panel.frame) } ?? false)
        v.closeModal(animated: false)
        v.hideToast()

        // Top-anchored Switcher (0.28) and Scenes (0.22) opened on 860x600 stay at their top anchor on 2560x1440.
        v.setFrameSize(CGSize(width: 860, height: 600))
        v.openSwitcher()
        v.setFrameSize(CGSize(width: 2560, height: 1440))
        let expandedSwitcherTopOK =
            v.modal.map {
                v.bounds.contains($0.panel.frame) && abs($0.panel.frame.maxY - 1440 * 0.72) < 4
            } ?? false
        v.closeModal(animated: false)
        v.setFrameSize(CGSize(width: 860, height: 600))
        let sceneStoreURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "chukki-modal-scenes-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: sceneStoreURL) }
        v.openScenes(SceneStore(url: sceneStoreURL))
        v.setFrameSize(CGSize(width: 2560, height: 1440))
        let expandedScenesTopOK =
            v.modal.map {
                v.bounds.contains($0.panel.frame) && abs($0.panel.frame.maxY - 1440 * 0.78) < 4
            } ?? false
        v.closeModal(animated: false)
        ok(
            "transient overlays dismiss/clamp on resize and top-anchored modals preserve their top anchor",
            popClamped && shrunkOK && expandedSwitcherTopOK && expandedScenesTopOK)
    }

    // cleanupInterruptedPageFull restores .overview, .stack, and .focus, and restoreLidPageWas restores focusSize.
    do {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1512, height: 944))
        v.wantsLayer = true
        v.places = [CGRect(x: 4000, y: 4000, width: 1512, height: 944)]
        let origSize = CGSize(width: 1100, height: 700)
        let a = v.add(id: 99561, window: nil2(), size: origSize, centre: .zero, appearing: false)
        let b = v.add(id: 99562, window: nil2(), size: origSize, centre: CGPoint(x: 1300, y: 0), appearing: false)
        a.staged = true
        b.staged = true

        // (a) Overview + PageFull restores savedCam.
        let savedOverviewCam = Camera(scale: 0.55, offset: CGPoint(x: 420, y: 310))
        v.page = (a.id, origSize, true)
        v.pageOrigin = .overview(was: origSize, cam: savedOverviewCam, nearFull: false)
        v.full = (a.id, origSize)
        v.solid(true)
        v.cam = Camera(scale: 1.5, offset: .zero)
        v.apply()
        v.cleanupInterruptedPageFull(a, clearFocusFull: true)
        let overviewRestored = !v.bg.isHidden && v.full == nil && v.cam.near(v.adaptCamera(savedOverviewCam))

        // (b) Stack + PageFull restores fittedZoom and savedCam for a stacked tile.
        let smallTop = v.add(
            id: 99563, window: nil2(), size: CGSize(width: 880, height: 560), centre: CGPoint(x: 1300, y: 0),
            appearing: false)
        smallTop.staged = true
        v.piles = [[smallTop.id, a.id]]
        let savedStackCam = Camera(scale: 0.6, offset: CGPoint(x: 500, y: 350))
        v.page = (a.id, origSize, true)
        v.pageOrigin = .stack(was: origSize, cam: savedStackCam, wasFan: nil, fittedZoom: (own: 1.0, fit: 0.8))
        v.full = (a.id, origSize)
        v.solid(true)
        v.cleanupInterruptedPageFull(a, clearFocusFull: true)
        let stackRestored =
            !v.bg.isHidden && v.fitted[a.id] != nil && v.cam.near(v.adaptCamera(savedStackCam))
        v.piles = []
        v.fitted.removeAll()
        v.forget(smallTop)

        // (c) Focus + PageFull + lid-open restore sets t.want == focusSize (not oversized stage rect) and cam == tileView(t).
        a.size = CGSize(width: 1808, height: 1135)
        a.want = nil
        v.full = (a.id, origSize)
        v.focus = a
        v.page = (a.id, origSize, false)
        v.pageOrigin = .focus(was: origSize)
        v.cleanupInterruptedPageFull(a, clearFocusFull: false)
        let clearedAfterInterrupt = a.want == v.focusSize && v.cam.near(v.tileView(a))
        a.want = nil
        v.lidPageWas = (id: a.id, size: origSize)
        v.restoreLidPageWas()
        let lidOpenFocusOK =
            clearedAfterInterrupt && v.lidPageWas == nil && a.want == v.focusSize && v.cam.near(v.tileView(a))
        ok(
            "cleanupInterruptedPageFull restores overview/stack/focus origins and lid-open restore targets focusSize",
            overviewRestored && stackRestored && lidOpenFocusOK)
    }

    // With places empty (clamshell / lid closed), focusSplitPair and openSplit refuse without blacking out canvas.
    do {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        v.wantsLayer = true
        v.places = []
        let a = v.add(
            id: 99571, window: nil2(), size: CGSize(width: 1000, height: 700), centre: .zero, appearing: false)
        let b = v.add(
            id: 99572, window: nil2(), size: CGSize(width: 1000, height: 700), centre: CGPoint(x: 1200, y: 0),
            appearing: false)
        a.staged = true
        b.staged = true
        v.focus = a
        v.focusSplitPair()
        let focusSplitBlocked = v.splitPair == nil && !v.bg.isHidden
        let sp = SplitPair(
            left: a.id, right: b.id, leftWas: a.size, rightWas: b.size, leftZoom: 1, rightZoom: 1, ratio: .even)
        v.openSplit(sp, on: a)
        let openSplitBlocked = v.splitPair == nil && !v.bg.isHidden
        ok(
            "focusSplitPair and openSplit refuse cleanly when places are empty",
            focusSplitBlocked && openSplitBlocked)
    }

    // Non-plain-unlock wake marks lookDue = true even while outOfSight == true so return-to-sight runs refresh().
    do {
        let savedAway = testAway
        let savedGate = DisplayGate.lastChange
        defer {
            testAway = savedAway
            DisplayGate.lastChange = savedGate
        }
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
        v.wantsLayer = true
        testAway = true
        _ = v.syncVisibilityState()
        v.systemAsleep = true
        v.lookDue = false
        v.wakePending = true  // keep test synchronous without spinning delayed wake timers
        v.handleSystemWakeNotification(Notification(name: NSWorkspace.didWakeNotification))
        let sleepWakeMarked = v.outOfSight && v.lookDue && !v.systemAsleep
        v.lookDue = false
        v.systemAsleep = false
        v.handleSystemWakeNotification(Notification(name: .init("com.apple.screenIsUnlocked")))
        let plainUnlockUntouched = !v.lookDue
        ok(
            "non-plain-unlock wake sets lookDue while out of sight without affecting plain unlock",
            sleepWakeMarked && plainUnlockUntouched)
    }

    // Scenes save viewToSave/centres/sizeKept in Focus & Fan, adapt off-screen cameras, and guard page != nil.
    do {
        let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "chukki-scenes-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: storeURL) }
        let store = SceneStore(url: storeURL)
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1512, height: 944))
        v.wantsLayer = true
        v.piles = []
        v.places = [CGRect(x: 4000, y: 4000, width: 1512, height: 944)]
        let origSize = CGSize(width: 1050, height: 680)
        let a = v.add(
            id: 99581, window: nil2(), size: origSize, centre: CGPoint(x: 100, y: 50), appearing: false)
        let b = v.add(
            id: 99582, window: nil2(), size: origSize, centre: CGPoint(x: 100, y: 50), appearing: false)
        a.tabTitle = "Alpha"
        b.tabTitle = "Beta"
        a.staged = true
        b.staged = true

        // Save during Focus Mode: camera matches viewToSave and tile size matches sizeKept(a).
        let preFocus = Camera(scale: 0.5, offset: CGPoint(x: 320, y: 240))
        v.lookout = preFocus
        v.full = (a.id, origSize)
        a.size = v.focusSize
        v.cam = v.tileView(a)
        v.apply()
        let focusScene = v.saveScene(named: "FocusSave", store: store)
        let expectedFocusView = v.viewToSave
        let focusCamMatch =
            abs(focusScene.camera.scale - Double(expectedFocusView.scale)) < 0.001
            && abs(focusScene.camera.offsetX - Double(expectedFocusView.offset.x)) < 1
        let focusTileMatch =
            focusScene.tiles.first { $0.fingerprint.lastWindowID == a.id }.map {
                abs($0.width - Double(origSize.width)) < 1 && abs($0.height - Double(origSize.height)) < 1
            } == true
        let focusSceneOK = focusCamMatch && focusTileMatch
        v.full = nil
        a.size = origSize

        // Save during Fanned Stack: camera matches viewToSave and positions match centres().
        v.piles = [[a.id, b.id]]
        v.settlePiles()
        let preFan = Camera(scale: 0.45, offset: CGPoint(x: 200, y: 180))
        v.cam = preFan
        v.apply()
        v.fanOut(a)
        let fanCentres = v.centres()
        let fanScene = v.saveScene(named: "FanSave", store: store)
        let expectedFanView = v.viewToSave
        let fanCamMatch = abs(fanScene.camera.scale - Double(expectedFanView.scale)) < 0.001
        let fanPosMatch = fanScene.tiles.allSatisfy { st in
            guard let c = fanCentres[st.fingerprint.lastWindowID] else { return false }
            return abs(st.x - Double(c.x)) < 1 && abs(st.y - Double(c.y)) < 1
        }
        let fanSceneOK = fanCamMatch && fanPosMatch
        v.gather(follow: false)

        // Apply with off-screen camera (50000, 50000) adapts onto visible tiles; applying while page != nil returns 0.
        let offScreenScene = CanvasScene(
            id: "offscreen-scene", name: "Offscreen", icon: "sparkles", updatedAt: 0,
            camera: SavedCamera(scale: 0.6, offsetX: 50_000, offsetY: 50_000),
            tiles: focusScene.tiles)
        let applied = v.applyScene(offScreenScene)
        let adaptedCamOK = applied > 0 && v.showsVisibleTile(at: v.fly?.to ?? v.cam)
        v.fly = nil
        v.page = (a.id, origSize, false)
        let blockedInPage = v.applyScene(offScreenScene) == 0
        v.page = nil
        ok(
            "Scenes save overview geometry from Focus/Fan, adapt off-screen cameras, and guard active PageFull",
            focusSceneOK && fanSceneOK && adaptedCamOK && blockedInPage)
    }

    // Graveyard restores zoom/size/name/colour after launchIDs expire, and non-Chrome isAskedWindow checks profile.
    do {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        v.wantsLayer = true
        v.seeded = true
        v.launchIDs = []
        let customSize = CGSize(width: 1100, height: 700)
        let old = v.add(
            id: 99591, window: nil2(), size: customSize, centre: CGPoint(x: 240, y: -120), appearing: false)
        old.tabTitle = "Project Docs"
        v.setSize(old, size: customSize, zoom: 0.7, centre: old.layer.position)
        v.tileNames[String(old.id)] = "Docs"
        v.tileColours[String(old.id)] = "Amber"
        v.recordGraveyard(old)
        v.forget(old)
        v.savePlaces()
        let reborn = v.add(
            id: 99592, window: nil2(), size: CanvasView.workSize, centre: .zero, appearing: false)
        reborn.tabTitle = "Project Docs"
        let matched = v.takeGraveyardMatch(title: "Project Docs", bundleID: nil)
        if let matched { v.applyGraveyardRestore(matched, to: reborn) }
        let restoredAllFour =
            matched != nil && abs(reborn.zoom - 0.7) < 0.001 && reborn.size == customSize
            && v.tileNames[String(reborn.id)] == "Docs" && v.tileColours[String(reborn.id)] == "Amber"
        v.tileNames.removeValue(forKey: String(reborn.id))
        v.tileColours.removeValue(forKey: String(reborn.id))
        UserDefaults.standard.removeObject(forKey: "names")
        UserDefaults.standard.removeObject(forKey: "colours")

        let braveID = "com.brave.Browser"
        let rejectsOtherProfile = !isAskedWindow(
            "New Tab - Brave \u{2013} Personal", profile: "Work", incognito: false, profiles: 2, bundleID: braveID)
        let acceptsAskedProfile = isAskedWindow(
            "New Tab - Brave \u{2013} Work", profile: "Work", incognito: false, profiles: 2, bundleID: braveID)
        ok(
            "graveyard restores zoom/size/name/colour after launchIDs expire and multi-profile Brave matching filters profiles",
            restoredAllFour && rejectsOtherProfile && acceptsAskedProfile)
    }
}

private func renderCursorAndPipRegressions(_ ok: (String, Bool) -> Void) {
    let savedGate = DisplayGate.lastChange
    defer { DisplayGate.lastChange = savedGate }
    func makeCanvas(size: CGSize = CGSize(width: 1728, height: 1117)) -> (CanvasView, NSWindow) {
        let v = CanvasView(frame: CGRect(origin: .zero, size: size))
        v.wantsLayer = true
        let w = CanvasWindow(contentRect: v.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.contentView = v
        return (v, w)
    }

    // 1. Warp-in-flight race suite + onCanvas off-stage guard + clampPointerOffStage preserved warpAt.
    do {
        let (v, _) = makeCanvas()
        var warped: [CGPoint] = []
        let savedSeen = seenAt
        let savedWarp = lastWarp
        let savedWarpTo = lastWarpTo
        warpHook = { warped.append($0) }
        cursorHook = { nil }
        defer {
            warpHook = nil
            cursorHook = nil
            seenAt = savedSeen
            lastWarp = savedWarp
            lastWarpTo = savedWarpTo
        }
        let stage = CGRect(x: 1728, y: 1117, width: 1808, height: 1135)
        let place0 = CGRect(x: 1800, y: 1159, width: 1704, height: 1041)
        v.stageBounds = Area(each: [stage])
        v.places = [place0]
        v.stageParts = 1
        let t = v.add(id: 9701, window: nil2(), size: place0.size, centre: .zero, appearing: false)
        t.staged = true
        v.focus = t
        v.cam = v.tileView(t)
        v.apply()

        // Race A: goIn in flight (real-screen queued .mouseMoved must NOT exit with "off the stage").
        v.hold = .inside(t)
        seenAt = CGPoint(x: 800, y: 500)
        warp(CGPoint(x: 2600, y: 1650))
        warped.removeAll()
        v.testPointerEvent(type: .mouseMoved, delta: CGPoint(x: 2, y: 0), preReadStage: CGPoint(x: 802, y: 500))
        ok(
            "warpInFlight prevents goIn queued mouseMoved from firing off-the-stage exit",
            v.inside === t && lastWarp > 0)

        // Race B: goOut/leaveTile in flight (stage queued .mouseMoved must NOT clamp to real corner).
        v.hold = .away(t, nil)
        seenAt = CGPoint(x: 800, y: 500)
        warp(CGPoint(x: 800, y: 500))
        warped.removeAll()
        v.testPointerEvent(type: .mouseMoved, delta: CGPoint(x: 1, y: 0), preReadStage: CGPoint(x: 2600, y: 1650))
        ok("warpInFlight prevents goOut queued mouseMoved from clamping onto corner", warped.isEmpty && lastWarp > 0)

        // Race C: enterPip in flight (real-screen queued .mouseMoved must NOT call leavePip).
        let pTile = Tile(id: 9702, window: nil2(), size: CGSize(width: 400, height: 225), origin: .zero)
        v.pip = pTile
        v.pipStageFrame = CGRect(x: 3000, y: 1800, width: 400, height: 225)
        v.updateMini()
        v.pipInside = true
        warp(CGPoint(x: 3200, y: 1900))
        warped.removeAll()
        v.testPointerEvent(type: .mouseMoved, delta: CGPoint(x: 1, y: 0), preReadStage: CGPoint(x: 800, y: 500))
        ok("warpInFlight prevents enterPip queued mouseMoved from calling leavePip", v.pipInside && warped.isEmpty)
        v.pipInside = false
        v.endMini()
        v.pip = nil

        // onCanvas off-stage guard: passing real-screen p returns seenAt instead of clamping to (2, 2).
        v.hold = .inside(t)
        seenAt = CGPoint(x: 780, y: 490)
        let mappedOffStage = v.onCanvas(t, CGPoint(x: 780, y: 490))
        ok(
            "onCanvas off-stage guard returns seenAt instead of clamping to (2, 2)",
            mappedOffStage == CGPoint(x: 780, y: 490))

        // clampPointerOffStage uses seenAt + delta when jumped with preserved warpAt within 50 ms.
        v.hold = .free
        let realScreen = NSScreen.screens.first { !isChukkiStage($0.displayID) }.map { flipY($0.frame) }
        if let realScreen, !stage.contains(CGPoint(x: realScreen.midX, y: realScreen.midY)) {
            let safeSeen = CGPoint(x: realScreen.midX, y: realScreen.midY)
            seenAt = safeSeen
            let freshWarpAt = CACurrentMediaTime()
            lastWarp = 0  // even if cleared, preserved warpAt lets seenAt + delta run
            warped.removeAll()
            v.clampPointerOffStage(
                CGPoint(x: stage.minX + 50, y: stage.minY + 50), delta: CGPoint(x: 4, y: -3), jumped: true,
                warpAt: freshWarpAt)
            ok(
                "clampPointerOffStage preserves seenAt when jumped within 50 ms",
                warped.last.map { hypot($0.x - safeSeen.x, $0.y - safeSeen.y) < 10 } == true)
        }
    }

    // 2. PageFull cursor screen-anchor invariance across pageStart, crop refine, narrowStage, Sizes.sized, and pageEnd.
    do {
        let (v, _) = makeCanvas()
        var warped: [CGPoint] = []
        let savedSeen = seenAt
        let savedWarp = lastWarp
        let savedWarpTo = lastWarpTo
        warpHook = { warped.append($0) }
        cursorHook = { nil }
        defer {
            warpHook = nil
            cursorHook = nil
            seenAt = savedSeen
            lastWarp = savedWarp
            lastWarpTo = savedWarpTo
        }
        let wideStage = CGRect(x: 1728, y: 1117, width: 3616, height: 1135)
        let p0 = CGRect(x: 1800, y: 1159, width: 1704, height: 1041)
        let p1 = CGRect(x: 3608, y: 1159, width: 1704, height: 1041)
        v.stageBounds = Area(each: [wideStage])
        v.places = [p0, p1]
        v.stageParts = 2
        let t = v.add(id: 9710, window: nil2(), size: p0.size, centre: .zero, appearing: false)
        t.staged = true
        t.slot = 0
        v.focus = t
        v.cam = v.tileView(t)
        v.apply()

        func screenOfStage(_ tile: Tile, _ stagePt: CGPoint) -> CGPoint? {
            guard let r = v.place(tile), let win = v.window else { return nil }
            let at = v.drawn(stagePt, tile, r)
            let q = win.convertPoint(toScreen: v.convert(at, to: nil))
            return CGPoint(x: q.x, y: mainTop() - q.y)
        }

        // Entering PageFull from slot 0 (left half of screen) preserves seenAt <= 1 pt.
        let keepLeft = v.screenRect(t).origin.applying(.init(translationX: 260, y: 310))
        v.hold = .inside(t)
        seenAt = keepLeft
        warped.removeAll()
        v.pageStart(t)
        let afterStartStage = warped.last
        let afterStartScreen = afterStartStage.flatMap { screenOfStage(t, $0) }
        let startOK =
            seenAt == keepLeft
            && afterStartScreen.map { hypot($0.x - keepLeft.x, $0.y - keepLeft.y) <= 1.0 } == true
        ok("pageStart wide 2-place slot 0 preserves seenAt within 1 pt", startOK)

        // Wide-stage crop refinement (2018 -> 1808, minX +105) preserves seenAt <= 1 pt.
        let refined = CGRect(x: 2632, y: 1117, width: 1808, height: 1135)
        v.pageWideCrop = refined
        t.region = refined
        warped.removeAll()
        v.reanchorPointerPreservingSeenAt(t, keep: keepLeft)
        let refinedScreen = warped.last.flatMap { screenOfStage(t, $0) }
        ok(
            "waitAndRefineWideCrop reanchor preserves seenAt within 1 pt",
            seenAt == keepLeft && refinedScreen.map { hypot($0.x - keepLeft.x, $0.y - keepLeft.y) <= 1.0 } == true)

        // Narrowing stage (3616 -> 1808) with pointer in right half keeps inside === t and seenAt <= 1 pt.
        let keepRight = v.screenRect(t).origin.applying(.init(translationX: 1450, y: 520))
        seenAt = keepRight
        v.reanchorPointerPreservingSeenAt(t, keep: keepRight)
        let narrowStage = CGRect(x: 1728, y: 1117, width: 1808, height: 1135)
        v.pageWideCrop = nil
        v.stageParts = 1
        v.stageBounds = Area(each: [narrowStage])
        t.region = v.stageRect(t)
        warped.removeAll()
        v.reanchorPointerPreservingSeenAt(t, keep: keepRight)
        let narrowTarget = warped.last
        let narrowScreen = narrowTarget.flatMap { screenOfStage(t, $0) }
        ok(
            "narrowStage reanchor lands inside narrowed rect and preserves seenAt within 1 pt",
            v.inside === t && narrowTarget.map { narrowStage.contains($0) } == true && seenAt == keepRight
                && narrowScreen.map { hypot($0.x - keepRight.x, $0.y - keepRight.y) <= 1.0 } == true)

        // Sizes.sized during PageFull snaps cam BEFORE reanchor warp, preserves seenAt, and apply() updates lastMove.
        let prevSize = t.size
        t.sizing = (CACurrentMediaTime(), nil, prevSize, nil)
        t.size = narrowStage.size
        warped.removeAll()
        v.lastMove = 0
        v.sized(t)
        let sizedScreen = warped.last.flatMap { screenOfStage(t, $0) }
        ok(
            "Sizes.sized snaps PageFull cam before reanchor warp and updates lastMove",
            v.cam.near(v.tileView(t)) && seenAt == keepRight && v.lastMove > 0
                && sizedScreen.map { hypot($0.x - keepRight.x, $0.y - keepRight.y) <= 1.0 } == true)
        ok(
            "shouldDeferLinkToHand is false when hand is nil/unaimed or immediately after apply()",
            !v.shouldDeferLinkToHand(now: CACurrentMediaTime()))

        // PageFull edgeToEdge is false and backIn allows bottom-left / bottom-right corners.
        ok("edgeToEdge is false during PageFull", !v.edgeToEdge(t))

        // pageEnd back to Overview when keepSeen falls outside restored tile releases cleanly at exact keepSeen.
        let overviewCam = Camera(scale: 0.35, offset: CGPoint(x: 120, y: 120))
        v.pageOrigin = .overview(was: p0.size, cam: overviewCam, nearFull: false)
        let winTopRight = v.window!.convertPoint(toScreen: v.convert(CGPoint(x: 1690, y: 40), to: nil))
        let outsideKeep = CGPoint(x: winTopRight.x, y: mainTop() - winTopRight.y)
        seenAt = outsideKeep
        v.hold = .inside(t)
        warped.removeAll()
        v.pageCover = nil
        v.pageEnd(t)
        let endDeadline = CACurrentMediaTime() + 0.5
        while v.inside != nil && CACurrentMediaTime() < endDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        ok(
            "pageEnd to Overview releases inside cleanly at exact keepSeen when outside restored tile",
            v.inside == nil && v.away == nil && seenAt == outsideKeep && warped.last == outsideKeep)
    }

    // 3. PageFull display-corner slip + wide-stage 16 pt horizontal slack + transparent cursor recovery.
    do {
        let (v, _) = makeCanvas()
        var warped: [CGPoint] = []
        let savedSeen = seenAt
        let savedWarp = lastWarp
        let savedWarpTo = lastWarpTo
        warpHook = { warped.append($0) }
        cursorHook = { nil }
        defer {
            warpHook = nil
            cursorHook = nil
            seenAt = savedSeen
            lastWarp = savedWarp
            lastWarpTo = savedWarpTo
        }
        let realRect =
            NSScreen.screens.first { !isChukkiStage($0.displayID) }.map { flipY($0.frame) }
            ?? CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let stage = CGRect(x: realRect.maxX, y: realRect.maxY, width: 1808, height: 1135)
        v.stageBounds = Area(each: [stage])
        v.places = [CGRect(x: stage.minX + 72, y: stage.minY + 42, width: 1704, height: 1041)]
        v.stageParts = 1
        let t = v.add(id: 9715, window: nil2(), size: stage.size, centre: .zero, appearing: false)
        t.staged = true
        v.focus = t
        v.full = (t.id, stage.size)
        v.page = (t.id, stage.size, false)
        v.cam = v.tileView(t)
        v.apply()
        v.hold = .inside(t)
        lastWarp = 0
        let cornerSeen = CGPoint(x: realRect.minX + 4, y: realRect.minY + 4)
        seenAt = cornerSeen
        warped.removeAll()
        v.testPointerEvent(
            type: .mouseMoved, delta: CGPoint(x: -1, y: -1),
            preReadStage: CGPoint(x: realRect.maxX - 1, y: realRect.maxY - 1))
        ok(
            "display-corner slip exits cleanly at seenAt with yours=true instead of stranding at opposite corner",
            v.inside == nil && v.away === t && seenAt == cornerSeen && warped.last == cornerSeen)

        // Wide-stage pageWideCrop 16 pt horizontal slack reaches edgeReleaseDecision without warp-clamping back.
        let wideStage = CGRect(x: realRect.maxX, y: realRect.maxY, width: 3616, height: 1135)
        let crop = CGRect(x: wideStage.minX + 799, y: wideStage.minY, width: 2018, height: 1135)
        v.stageBounds = Area(each: [wideStage])
        v.stageParts = 2
        v.pageWideCrop = crop
        t.size = crop.size
        v.setSize(t, centre: .zero)
        v.cam = v.tileView(t)
        v.apply()
        v.hold = .inside(t)
        v.edgeDwellStart = 0
        lastWarp = 0
        warped.removeAll()
        // Push 8 pt past left edge of crop (inside 16 pt slack): must arm edgeDwellStart instead of warping back.
        v.testPointerEvent(
            type: .mouseMoved, delta: CGPoint(x: -8, y: 0),
            preReadStage: CGPoint(x: crop.minX - 8, y: crop.midY))
        ok(
            "wide-stage pageWideCrop 16 pt slack lets edge pushes arm edgeReleaseDecision without clamping",
            v.inside === t && v.edgeDwellStart > 0 && warped.isEmpty)

        // Transparent cursor recovery: resetTransparentCursorToArrow restores .arrow immediately on frame 0,
        // and refreshCursorShape is not blocked by edgePast != 0 while lastCursorTransparent is true.
        v.lastCursorTransparent = true
        v.edgePast = 12
        v.cursor.contents = nil
        v.resetTransparentCursorToArrow()
        let recoveredArrow = !v.lastCursorTransparent && v.cursorHasArtwork && (hand != nil || v.cursor.contents != nil)
        v.edgePast = 0
        ok("resetTransparentCursorToArrow clears transparent flag and paints arrow immediately", recoveredArrow)

        // Hand.isAimed, Hand.aim(nil) clearing putting/token, and Hand.aim(changedMap) pace reset.
        if let testHand = Hand(v, moved: {}) {
            defer { testHand.stop() }
            let initiallyUnaimed = !testHand.isAimed
            let m1 = HandMap(
                r: CGRect(x: 1800, y: 1159, width: 1704, height: 1041),
                v: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                b: v.bounds, k: 1.0, whole: false,
                stage: CGRect(x: 1728, y: 1117, width: 1808, height: 1135))
            testHand.aim(m1)
            let aimedNow = testHand.isAimed
            testHand.put(CGPoint(x: 2200, y: 1500)) {}
            testHand.aim(nil)
            let unaimedAfterNil = !testHand.isAimed
            let m2 = HandMap(
                r: CGRect(x: 2527, y: 1117, width: 2018, height: 1135),
                v: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                b: v.bounds, k: 0.85, whole: false,
                stage: CGRect(x: 1728, y: 1117, width: 3616, height: 1135))
            testHand.aim(m1)
            testHand.aim(m2)
            let reAimedOnChange = testHand.isAimed
            testHand.aim(nil)
            ok(
                "Hand.isAimed tracks aim state and aim(nil) cleanly clears active put state",
                initiallyUnaimed && aimedNow && unaimedAfterNil && reAimedOnChange && !testHand.isAimed)
        }
    }

    // 4. Idle / normal-tile zero-reposition suite: leaveForAWhile, enterIfPointerOver (goInNow), idle mini, rebalancePinnedSlots.
    do {
        let (v, _) = makeCanvas()
        var warped: [CGPoint] = []
        let savedSeen = seenAt
        let savedWarp = lastWarp
        let savedWarpTo = lastWarpTo
        warpHook = { warped.append($0) }
        cursorHook = { nil }
        defer {
            warpHook = nil
            cursorHook = nil
            seenAt = savedSeen
            lastWarp = savedWarp
            lastWarpTo = savedWarpTo
        }
        let stage = CGRect(x: 1728, y: 1117, width: 3616, height: 1135)
        let p0 = CGRect(x: 1800, y: 1159, width: 1704, height: 1041)
        let p1 = CGRect(x: 3608, y: 1159, width: 1704, height: 1041)
        v.stageBounds = Area(each: [stage])
        v.places = [p0, p1]
        v.stageParts = 2
        let a = v.add(id: 9720, window: nil2(), size: CGSize(width: 900, height: 600), centre: .zero, appearing: false)
        let b = v.add(
            id: 9721, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 1100, y: 0),
            appearing: false)
        a.staged = true
        b.staged = true
        a.slot = 0
        b.slot = 0
        v.cam = v.allView()!
        v.apply()

        // leaveForAWhile saves seenAt (not stage coords).
        let parkedPt = CGPoint(x: 512, y: 410)
        v.hold = .inside(a)
        v.leaveForAWhile(a, CGPoint(x: 2000, y: 1300)) {
            v.endInside(why: "screenshot", to: parkedPt, yours: true)
            seenAt = parkedPt
        }
        let savedSpotAt: CGPoint? = if case .away(_, let s?) = v.hold { s.at } else { nil }
        ok("leaveForAWhile saves seenAt rather than async stage coords", savedSpotAt == parkedPt)

        // enterIfPointerOver (backing goInNow) drops when pointer moved off tile a, enters when over tile a.
        v.hold = .free
        let offTilePt = CGPoint(x: 20, y: 20)
        warped.removeAll()
        let enteredOff = v.enterIfPointerOver(a, at: offTilePt)
        let aRect = v.screenRect(a)
        let onTilePt = CGPoint(x: aRect.midX, y: aRect.midY)
        let enteredOn = v.enterIfPointerOver(a, at: onTilePt)
        ok(
            "enterIfPointerOver rejects pointer moved off tile and enters at current point when on tile",
            !enteredOff && enteredOn && v.inside === a)

        // Idle pointer under MiniPlayer (.own with movedDist == 0) must NOT be kicked out of tile.
        let pTile = Tile(id: 9722, window: nil2(), size: CGSize(width: 400, height: 225), origin: .zero)
        v.pip = pTile
        v.pipStageFrame = CGRect(x: 4000, y: 1400, width: 400, height: 225)
        a.size = p0.size
        v.setSize(a, centre: .zero)
        v.cam = v.tileView(a)
        v.apply()
        v.updateMini()
        if let m = v.mini {
            m.layoutSubtreeIfNeeded()
            v.hold = .inside(a)
            lastWarp = 0
            let picCenterView = CGPoint(
                x: m.frame.minX + m.pipPictureRect.midX, y: m.frame.minY + m.pipPictureRect.midY)
            let qWin = v.window!.convertPoint(toScreen: v.convert(picCenterView, to: nil))
            let screenPt = CGPoint(x: qWin.x, y: mainTop() - qWin.y)
            if let stagePt = v.onStage(a, screenPt), p0.contains(stagePt) {
                v.testPointerEvent(type: .mouseMoved, delta: .zero, preReadStage: stagePt)
                let stayedIdle = v.inside === a
                v.testPointerEvent(type: .mouseMoved, delta: CGPoint(x: 5, y: 0), preReadStage: stagePt)
                let exitedOnMove = v.inside == nil
                ok(
                    "MiniPlayer under stationary pointer never kicks out idle cursor, exits on real move",
                    stayedIdle && exitedOnMove)
            } else {
                ok("MiniPlayer under stationary pointer test setup", false)
            }
        }
        v.endMini()
        v.pip = nil

        // rebalancePinnedSlots exits inside cleanly at seenAt when inside's slot changes.
        v.hold = .inside(a)
        let keepPin = CGPoint(x: 640, y: 420)
        seenAt = keepPin
        v.pinnedLive = [b.id]
        a.slot = 0
        b.slot = 0
        warped.removeAll()
        cursorHook = { v.onStage(a, keepPin) }
        v.rebalancePinnedSlots()
        cursorHook = nil
        ok(
            "rebalancePinnedSlots exits inside cleanly at seenAt when moving inside tile's slot",
            a.slot == 1 && v.inside == nil && v.away === a && seenAt == keepPin && warped.last == keepPin)
    }

    // 5. PiP Hover-jump invariance, layout clearances, resize miniCorner guard, hit zones, leavePip(keepBar:),
    // lifecycle & accessibility/theme parity.
    do {
        let (v, win) = makeCanvas()
        var warped: [CGPoint] = []
        let savedSeen = seenAt
        let savedWarp = lastWarp
        let savedWarpTo = lastWarpTo
        let savedCorner = UserDefaults.standard.object(forKey: "miniCorner")
        let savedWide = UserDefaults.standard.object(forKey: "miniWide")
        let savedPipFree = UserDefaults.standard.object(forKey: CanvasView.pipFreePosKey)
        let savedMiniFree = UserDefaults.standard.object(forKey: CanvasView.miniFreePosKey)
        warpHook = { warped.append($0) }
        cursorHook = { nil }
        defer {
            warpHook = nil
            cursorHook = nil
            seenAt = savedSeen
            lastWarp = savedWarp
            lastWarpTo = savedWarpTo
            if let savedCorner {
                UserDefaults.standard.set(savedCorner, forKey: "miniCorner")
            } else {
                UserDefaults.standard.removeObject(forKey: "miniCorner")
            }
            if let savedWide {
                UserDefaults.standard.set(savedWide, forKey: "miniWide")
            } else {
                UserDefaults.standard.removeObject(forKey: "miniWide")
            }
            if let savedPipFree {
                UserDefaults.standard.set(savedPipFree, forKey: CanvasView.pipFreePosKey)
            } else {
                UserDefaults.standard.removeObject(forKey: CanvasView.pipFreePosKey)
            }
            if let savedMiniFree {
                UserDefaults.standard.set(savedMiniFree, forKey: CanvasView.miniFreePosKey)
            } else {
                UserDefaults.standard.removeObject(forKey: CanvasView.miniFreePosKey)
            }
            UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
            HotSettings.shared.refresh()
        }
        let hostTile = v.add(
            id: 9730, window: nil2(), size: CGSize(width: 1200, height: 800), centre: .zero, appearing: false)
        hostTile.staged = true
        hostTile.ownerPid = 4242
        hostTile.media = .audio
        hostTile.soundAt = 1
        hostTile.song = Song(title: "Test Track", by: "Artist", cover: CGRect(x: 0, y: 0, width: 0.1, height: 0.1))
        let pTile = Tile(id: 9731, window: nil2(), size: CGSize(width: 480, height: 270), origin: .zero)
        pTile.ownerPid = 4242
        v.pip = pTile
        v.stageBounds = Area(each: [CGRect(x: 1728, y: 1117, width: 1808, height: 1135)])
        v.places = [CGRect(x: 1800, y: 1159, width: 1704, height: 1041)]
        v.pipStageFrame = CGRect(x: 2900, y: 1800, width: 480, height: 270)
        v.makeMap()
        v.layoutPlay()
        v.updateMini()
        guard let m = v.mini, let pb = v.playBar else {
            ok("PiP + PlayBar test setup", false)
            return
        }
        m.layoutSubtreeIfNeeded()

        // Hover-jump invariance: miniFrame is bit-for-bit identical across playBar alpha 0 vs 1 (want == 0),
        // and shifts upward cleanly ONLY when playBar.want == 1.
        UserDefaults.standard.set(1, forKey: "miniCorner")  // bottom-right
        pb.alphaValue = 0
        let fAlpha0 = v.miniFrame(m)
        pb.alphaValue = 1
        let fAlpha1 = v.miniFrame(m)
        let evHover = NSEvent.mouseEvent(
            with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        pb.mouseEntered(with: evHover)
        let endWant = CACurrentMediaTime() + 1.0
        while pb.want != 1 && CACurrentMediaTime() < endWant {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let fExpanded = v.miniFrame(m)
        pb.mouseExited(with: evHover)
        let endClose = CACurrentMediaTime() + 1.0
        while pb.want != 0 && CACurrentMediaTime() < endClose {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        ok(
            "miniFrame is invariant across playBar alphaValue 0 vs 1 and lifts only when playBar.want == 1",
            fAlpha0 == fAlpha1 && fExpanded.minY > fAlpha1.minY + 40)

        // Bottom-left toolbar clearances: Top toolbar -> 16 - halo; Left toolbar -> aboveBar - halo.
        UserDefaults.standard.set(0, forKey: "miniCorner")
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Graphite", "toolbarPlace": "Top"], forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        let blTop = v.miniFrame(m)
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Graphite", "toolbarPlace": "Left"], forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        let blLeft = v.miniFrame(m)
        ok(
            "bottom-left miniFrame reserves 16 - halo for Top toolbar and aboveBar - halo for Left toolbar",
            abs(blTop.minY - (16 - MiniPlayer.halo)) < 0.5
                && abs(blLeft.minY - (CanvasView.aboveBar - MiniPlayer.halo)) < 0.5)

        // Top-right clears map when showMap == true.
        UserDefaults.standard.set(3, forKey: "miniCorner")
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Graphite", "showMap": true], forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        v.mapWant = 0
        let trMapCollapsed = v.miniFrame(m)
        v.mapWant = 1
        let trMapExpanded = v.miniFrame(m)
        v.mapWant = 0
        ok(
            "top-right miniFrame clears top-right map when showMap is enabled",
            trMapCollapsed.maxY <= v.bounds.height - (Shelf.edge + Shelf.rest + 12) + 0.5
                && trMapExpanded.maxY < trMapCollapsed.maxY - 80)

        // isPip width clamps to <= bounds.width * 0.6 and setFrameSize re-clamps mini inside shrunk bounds.
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        v.miniWide = 5000
        let clampedBig = v.miniFrame(m)
        let bigPicW = clampedBig.width - 2 * MiniPlayer.halo
        v.setFrameSize(CGSize(width: 900, height: 600))
        let shrunkContained = v.bounds.insetBy(dx: -0.5, dy: -0.5).contains(m.frame)
        v.setFrameSize(CGSize(width: 1728, height: 1117))
        v.miniWide = 400
        m.frame = v.miniFrame(m)
        m.placed = m.frame
        m.layoutSubtreeIfNeeded()
        ok(
            "isPip clamps picture width to <= 60% viewport and setFrameSize keeps mini inside bounds",
            bigPicW <= 1728 * 0.6 + 1 && shrunkContained)

        // Resize drag past bounds.midX / bounds.midY must NEVER mutate miniCorner.
        UserDefaults.standard.set(1, forKey: "miniCorner")  // bottom-right
        m.frame = v.miniFrame(m)
        m.placed = m.frame
        m.layoutSubtreeIfNeeded()
        let cornerStart = CGPoint(x: m.frame.minX + 2, y: m.frame.maxY - MiniPlayer.pipHeader + 2)
        let cornerEnd = CGPoint(x: 200, y: 900)  // far past midX & midY into top-left quadrant
        let downEv = NSEvent.mouseEvent(
            with: .leftMouseDown, location: cornerStart, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1)!
        let dragEv = NSEvent.mouseEvent(
            with: .leftMouseDragged, location: cornerEnd, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.02, windowNumber: win.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 1)!
        let upEv = NSEvent.mouseEvent(
            with: .leftMouseUp, location: cornerEnd, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.04, windowNumber: win.windowNumber, context: nil,
            eventNumber: 3, clickCount: 1, pressure: 0)!
        m.mouseDown(with: downEv)
        m.mouseDragged(with: dragEv)
        m.mouseUp(with: upEv)
        ok(
            "resizing PiP past canvas midlines preserves saved miniCorner",
            UserDefaults.standard.integer(forKey: "miniCorner") == 1)

        // takesPointer(at:): false on transparent top-left/top-right wings, true on 6 pt halo & pipBar bridge.
        m.setPipBar(true)
        m.layoutSubtreeIfNeeded()
        let wingL = CGPoint(x: m.frame.minX + 6, y: m.frame.maxY - 6)
        let wingR = CGPoint(x: m.frame.maxX - 6, y: m.frame.maxY - 6)
        let haloL = CGPoint(x: m.frame.minX + 2, y: m.frame.minY + m.pipPictureRect.midY)
        let bridgePt = CGPoint(x: m.frame.minX + m.pipBar.frame.midX, y: m.frame.minY + m.pipPictureRect.maxY + 2)
        ok(
            "takesPointer rejects transparent header wings and accepts exterior halo + pipBar bridge",
            !m.takesPointer(at: wingL) && !m.takesPointer(at: wingR) && m.takesPointer(at: haloL)
                && m.takesPointer(at: bridgePt))

        // leavePip(keepBar: true) preserves pipBar visibility; leavePip(keepBar: false) hides it.
        v.pipInside = true
        m.setPipBar(true)
        v.leavePip(to: CGPoint(x: 800, y: 500), keepBar: true)
        let keptBar = !v.pipInside && m.pipBarShown && m.pipBar.alphaValue > 0.01
        v.pipInside = true
        v.leavePip(to: CGPoint(x: 800, y: 500), keepBar: false)
        let hidBar = !v.pipInside && !m.pipBarShown
        ok("leavePip(keepBar: true) preserves pipBar and keepBar: false hides it", keptBar && hidBar)

        // Accessibility custom actions & theme restyle parity (Graphite vs Paper + calm 1 ms timing).
        let actions = m.accessibilityCustomActions() ?? []
        let actionNames = Set(actions.map(\.name))
        let hasA11yActions =
            actionNames.contains(Copy.Mini.go) && actionNames.contains(Copy.Mini.small)
            && actionNames.contains(Copy.Mini.medium) && actionNames.contains(Copy.Mini.large)
            && actionNames.contains(Copy.Mini.close)
        m.restyle(Theme.named("Graphite"))
        let darkBg = m.pipBar.layer?.backgroundColor
        m.restyle(Theme.named("Paper"))
        let lightBg = m.pipBar.layer?.backgroundColor
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Graphite", "motion": false], forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        let calmHoverTime = Tokens.hoverIn
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        ok(
            "MiniPlayer exposes accessibility custom actions, adapts theme restyle, and honors calm 1 ms fades",
            hasA11yActions && darkBg != lightBg && m.cornerCues.count == 4 && calmHoverTime == 0.001)

        // knownPipAX retention and cleanup across pipsOut / close.
        let dummyAX = AXUIElementCreateApplication(getpid())
        let nowPip = CACurrentMediaTime()
        v.knownPipAX[pTile.id] = (dummyAX, nowPip)
        v.pipsOut[pTile.id] = (dummyAX, CGPoint(x: 2900, y: 1800), nowPip)
        v.miniClosed.insert(pTile.id)
        let keptAcrossMove = v.knownPipAX[pTile.id] != nil && v.pipsOut[pTile.id] != nil
        v.pipLook([])
        ok(
            "knownPipAX retained across pipsOut and pipLook([]) clears miniClosed cleanly",
            keptAcrossMove && !v.miniClosed.contains(pTile.id) && v.pip == nil)
    }

    // 6. Focused review regressions: cached transparent cursor reset, endMini/endLostPress drag cancel,
    // pipsHome -> pipFirst + clearOtherDesktopFailures, pageEnd(onRestored:), outMark fan guard + graveyard AX
    // resize, MiniPlayer corner-anchored single-edge resize, and non-drag edge/Option click suppression.
    do {
        let (v, win) = makeCanvas()
        var warped: [CGPoint] = []
        let savedSeen = seenAt
        let savedWarp = lastWarp
        let savedWarpTo = lastWarpTo
        let savedWarpFrom = lastWarpFrom
        let savedCorner = UserDefaults.standard.object(forKey: "miniCorner")
        let savedWide = UserDefaults.standard.object(forKey: "miniWide")
        warpHook = { warped.append($0) }
        cursorHook = { nil }
        defer {
            warpHook = nil
            cursorHook = nil
            seenAt = savedSeen
            lastWarp = savedWarp
            lastWarpTo = savedWarpTo
            lastWarpFrom = savedWarpFrom
            v.invalidateCursorShapeCache()
            v.pipsHomeWindowInfoHook = nil
            v.pipsHomeMoveHook = nil
            if let savedCorner {
                UserDefaults.standard.set(savedCorner, forKey: "miniCorner")
            } else {
                UserDefaults.standard.removeObject(forKey: "miniCorner")
            }
            if let savedWide {
                UserDefaults.standard.set(savedWide, forKey: "miniWide")
            } else {
                UserDefaults.standard.removeObject(forKey: "miniWide")
            }
            UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
            HotSettings.shared.refresh()
        }

        // (a) resetTransparentCursorToArrow() with a cached transparent entry in cursorCache and edgePast == 0
        // keeps the arrow applied across refreshCursorShape() until WindowServer's cursor seed advances.
        let liveSeed = cursorSeed?() ?? 0
        let scale = max(v.window?.backingScaleFactor ?? 2, 1)
        let testSeed: Int32 = liveSeed != 0 ? liveSeed : 777
        v.edgePast = 0
        v.testSeedTransparentCursorCache(seed: testSeed, scale: scale)
        let wasTransparentBefore = v.lastCursorTransparent
        v.resetTransparentCursorToArrow()
        v.refreshCursorShape()
        let stayedArrow =
            wasTransparentBefore && !v.lastCursorTransparent && v.cursorHasArtwork
            && CanvasView.testAppliedCursorSeed() == liveSeed
        ok(
            "resetTransparentCursorToArrow keeps arrow across refreshCursorShape when transparent seed is cached",
            stayedArrow)

        // (b) endMini() and endLostPress() clear m.held and m.dragCursorPushed cleanly without leaking closedHand.
        let stage = CGRect(x: 1728, y: 1117, width: 1808, height: 1135)
        let p0 = CGRect(x: 1800, y: 1159, width: 1704, height: 1041)
        v.stageBounds = Area(each: [stage])
        v.places = [p0]
        let pTile = Tile(id: 9740, window: nil2(), size: CGSize(width: 480, height: 270), origin: .zero)
        pTile.ax = AXUIElementCreateApplication(getpid())
        v.pip = pTile
        v.pipStageFrame = CGRect(x: 2900, y: 1800, width: 480, height: 270)
        v.updateMini()
        var endMiniCleared = false
        var endLostCleared = false
        if let m1 = v.mini {
            m1.layoutSubtreeIfNeeded()
            m1.setPipBar(true)
            let gripPt = CGPoint(
                x: m1.frame.minX + m1.pipBar.frame.minX + 12, y: m1.frame.minY + m1.pipBar.frame.midY)
            let dragPt = CGPoint(x: gripPt.x - 30, y: gripPt.y - 20)
            let d1 = NSEvent.mouseEvent(
                with: .leftMouseDown, location: gripPt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                eventNumber: 10, clickCount: 1, pressure: 1)!
            let g1 = NSEvent.mouseEvent(
                with: .leftMouseDragged, location: dragPt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.02, windowNumber: win.windowNumber, context: nil,
                eventNumber: 11, clickCount: 1, pressure: 1)!
            m1.mouseDown(with: d1)
            m1.mouseDragged(with: g1)
            let pushedBeforeLost = m1.held && m1.dragCursorPushed
            v.endLostPress()
            endLostCleared = pushedBeforeLost && !m1.held && !m1.dragCursorPushed

            m1.mouseDown(with: d1)
            m1.mouseDragged(with: g1)
            let pushedBeforeEnd = m1.held && m1.dragCursorPushed
            v.endMini()
            endMiniCleared = pushedBeforeEnd && !m1.held && !m1.dragCursorPushed && v.mini == nil
        }
        ok(
            "endLostPress and endMini clear MiniPlayer held state and pop closedHand cursor",
            endLostCleared && endMiniCleared)

        // (c) pipsHome() calls pipFirst(id) on .moveToStage and clearOtherDesktopFailures() clears otherMissed.
        let homePipID: CGWindowID = 9741
        let dummyAX = AXUIElementCreateApplication(getpid())
        v.pipsOut[homePipID] = (dummyAX, CGPoint(x: 4200, y: 1900), CACurrentMediaTime())
        v.pipsHomeWindowInfoHook = { _ in (true, false, CGSize(width: 480, height: 270)) }
        v.pipsHomeMoveHook = { _, _, _ in true }
        v.pipsHome()
        let homeDeadline = CACurrentMediaTime() + 1.0
        while v.pipsHomeChecking && CACurrentMediaTime() < homeDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let pipFirstConsumed = !pipFirst(homePipID)
        let pipsHomeMovedOK = v.pipsOut[homePipID] == nil && v.knownPipAX[homePipID] != nil && pipFirstConsumed
        testSeedOtherDesktopFailure(9742, misses: 3, scanAt: 123.0)
        let beforeClear = testOtherDesktopFailureCounts()
        clearOtherDesktopFailures()
        let afterClear = testOtherDesktopFailureCounts()
        let clearedBackoff =
            beforeClear.failed > 0 && beforeClear.missed > 0 && beforeClear.scanAt > 0
            && afterClear.failed == 0 && afterClear.missed == 0 && afterClear.scanAt == 0
        ok(
            "pipsHome consumes pipFirst on .moveToStage and clearOtherDesktopFailures clears otherMissed/scanAt",
            pipsHomeMovedOK && clearedBackoff)

        // (c2) Ghost PiP cooldown skips unmoved or absent bounds, retries when expired or moved, and survives Space reset.
        let oldPipRect = CGRect(x: 100, y: 120, width: 320, height: 180)
        let movedPipRect = CGRect(x: 140, y: 120, width: 320, height: 180)
        let skipStillBackedOff = shouldSkipBackedOffPip(
            now: 100, until: 400, oldBounds: oldPipRect, liveBounds: oldPipRect)
        let skipNilLiveBounds = shouldSkipBackedOffPip(
            now: 100, until: 400, oldBounds: oldPipRect, liveBounds: nil)
        let retryWhenExpired = !shouldSkipBackedOffPip(
            now: 400, until: 400, oldBounds: oldPipRect, liveBounds: oldPipRect)
        let retryWhenMoved = !shouldSkipBackedOffPip(
            now: 100, until: 400, oldBounds: oldPipRect, liveBounds: movedPipRect)
        testClearPipBackoff()
        testSeedPipBackoff(9799, bounds: oldPipRect, until: CACurrentMediaTime() + 300)
        let pipBackoffBeforeClear = testPipBackoffCount()
        clearOtherDesktopFailures()
        let pipBackoffAfterClear = testPipBackoffCount()
        testClearPipBackoff()
        let pipBackoffAfterReset = testPipBackoffCount()
        ok(
            "shouldSkipBackedOffPip handles cooldown/bounds and pipBackoff survives clearOtherDesktopFailures",
            skipStillBackedOff && skipNilLiveBounds && retryWhenExpired && retryWhenMoved
                && pipBackoffBeforeClear == 1 && pipBackoffAfterClear == 1 && pipBackoffAfterReset == 0)

        // (d) pageEnd(onRestored:) sequences follow-up transitions strictly after restorePageOrigin completes.
        let pageTile = v.add(
            id: 9743, window: nil2(), size: CGSize(width: 1100, height: 700), centre: .zero, appearing: false)
        pageTile.staged = true
        v.focus = pageTile
        v.full = (pageTile.id, pageTile.size)
        v.page = (pageTile.id, pageTile.size, true)
        v.pageOrigin = .overview(
            was: pageTile.size, cam: Camera(scale: 0.4, offset: CGPoint(x: 200, y: 200)), nearFull: false)
        v.cam = v.tileView(pageTile)
        v.apply()
        v.pageCover = nil
        var restoredRanAfterClear = false
        v.pageEnd(pageTile) {
            restoredRanAfterClear = v.page == nil && v.full == nil && !v.bg.isHidden
        }
        let restoreDeadline = CACurrentMediaTime() + 0.5
        while !restoredRanAfterClear && CACurrentMediaTime() < restoreDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        ok("pageEnd(onRestored:) invokes follow-up after restorePageOrigin completes", restoredRanAfterClear)

        // (e) outMark(at:) returns nil while fan != nil, and applyGraveyardRestore sets t.want when t.ax != nil.
        let f1 = v.add(id: 9744, window: nil2(), size: CGSize(width: 900, height: 600), centre: .zero, appearing: false)
        let f2 = v.add(id: 9745, window: nil2(), size: CGSize(width: 900, height: 600), centre: .zero, appearing: false)
        f1.staged = true
        f2.staged = true
        v.piles = [[f1.id, f2.id]]
        v.settlePiles()
        let phOut = v.markOut(9746, at: CGPoint(x: 100, y: 100), "Out", CGSize(width: 900, height: 600), 1, nil)
        v.movedOut[9746] = dummyAX
        v.cam = Camera(scale: 0.5, offset: CGPoint(x: 800, y: 500))
        v.apply()
        let phHitPt = v.cam.toView(CGRect(origin: phOut.layer.position, size: .zero)).origin
        let markHitBeforeFan = v.outMark(at: phHitPt) === phOut
        v.fanOut(f1)
        let markBlockedDuringFan = v.fan != nil && v.outMark(at: phHitPt) == nil
        v.gather(follow: false)
        v.movedOut.removeValue(forKey: 9746)
        v.unmarkOut(phOut)
        let graveTarget = CGSize(width: 1040, height: 660)
        let axTile = v.add(
            id: 9747, window: nil2(), size: CanvasView.workSize, centre: CGPoint(x: 1200, y: 0), appearing: false)
        axTile.ax = dummyAX
        axTile.want = nil
        v.applyGraveyardRestore(
            (
                title: "Restored", bundleID: nil, centre: .zero, zoom: 0.85, size: graveTarget, customName: nil,
                colour: nil
            ),
            to: axTile)
        let graveyardQueuedAXResize = axTile.want == graveTarget && abs(axTile.zoom - 0.85) < 0.001
        ok(
            "outMark(at:) ignores dimmed cards during fan and applyGraveyardRestore sets t.want when t.ax != nil",
            markHitBeforeFan && markBlockedDuringFan && graveyardQueuedAXResize)

        // (f) MiniPlayer.follow() single-edge resize anchors right/top edges on miniCorner == 3,
        // large Document PiP resizes down to 160 pt, narrow PiP stays >= 130 pt wide,
        // and non-drag edge/Option clicks do not fire pipClick() or go().
        UserDefaults.standard.set(3, forKey: "miniCorner")  // top-right
        let docPip = Tile(id: 9748, window: nil2(), size: CGSize(width: 800, height: 500), origin: .zero)
        docPip.ax = dummyAX
        v.pip = docPip
        v.pipStageFrame = CGRect(x: 2600, y: 1600, width: 800, height: 500)
        v.miniWide = 400
        v.updateMini()
        var singleEdgeAnchored = false
        var largeDocShrunkTo160 = false
        var pipEdgeClickSuppressed = false
        var pipOptionClickSuppressed = false
        if let mp = v.mini {
            mp.layoutSubtreeIfNeeded()
            let beforeFrame = mp.frame
            // Left-edge drag (dx = -1, dy = 0): right edge (maxX) and top edge (maxY) must stay anchored.
            let leftEdgePt = CGPoint(x: beforeFrame.minX + 2, y: beforeFrame.minY + mp.pipPictureRect.midY)
            let leftPullPt = CGPoint(x: leftEdgePt.x + 240, y: leftEdgePt.y)  // shrink from 400 -> 160
            let ld = NSEvent.mouseEvent(
                with: .leftMouseDown, location: leftEdgePt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                eventNumber: 20, clickCount: 1, pressure: 1)!
            let lg = NSEvent.mouseEvent(
                with: .leftMouseDragged, location: leftPullPt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.02, windowNumber: win.windowNumber, context: nil,
                eventNumber: 21, clickCount: 1, pressure: 1)!
            mp.mouseDown(with: ld)
            mp.mouseDragged(with: lg)
            mp.follow(late: false, at: leftPullPt)
            let leftAnchored =
                abs(mp.frame.maxX - beforeFrame.maxX) < 1.0 && abs(mp.frame.maxY - beforeFrame.maxY) < 1.0
            largeDocShrunkTo160 = abs((mp.frame.width - 2 * MiniPlayer.halo) - 160) <= 1.0
            mp.cancelDrag()

            // Bottom-edge drag (dx = 0, dy = -1): right edge (maxX) and top edge (maxY) must stay anchored.
            v.miniWide = 400
            mp.frame = v.miniFrame(mp)
            mp.placed = mp.frame
            mp.layoutSubtreeIfNeeded()
            let bFrame = mp.frame
            let botEdgePt = CGPoint(x: bFrame.minX + mp.pipPictureRect.midX, y: bFrame.minY + 2)
            let botPullPt = CGPoint(x: botEdgePt.x, y: botEdgePt.y - 40)  // grow downward
            let bd = NSEvent.mouseEvent(
                with: .leftMouseDown, location: botEdgePt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                eventNumber: 22, clickCount: 1, pressure: 1)!
            let bg = NSEvent.mouseEvent(
                with: .leftMouseDragged, location: botPullPt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.02, windowNumber: win.windowNumber, context: nil,
                eventNumber: 23, clickCount: 1, pressure: 1)!
            mp.mouseDown(with: bd)
            mp.mouseDragged(with: bg)
            mp.follow(late: false, at: botPullPt)
            let botAnchored =
                abs(mp.frame.maxX - bFrame.maxX) < 1.0 && abs(mp.frame.maxY - bFrame.maxY) < 1.0
                && mp.frame.width > bFrame.width + 10
            mp.cancelDrag()
            singleEdgeAnchored = leftAnchored && botAnchored

            // Non-drag click on interior resize edge and Option-click on video body must not trigger pipClick().
            v.pipBusy = false
            let innerEdgePt = CGPoint(x: mp.frame.minX + MiniPlayer.halo + 3, y: mp.frame.minY + mp.pipPictureRect.midY)
            let ed = NSEvent.mouseEvent(
                with: .leftMouseDown, location: innerEdgePt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                eventNumber: 24, clickCount: 1, pressure: 1)!
            let eu = NSEvent.mouseEvent(
                with: .leftMouseUp, location: innerEdgePt, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: win.windowNumber, context: nil,
                eventNumber: 25, clickCount: 1, pressure: 0)!
            mp.mouseDown(with: ed)
            mp.mouseUp(with: eu)
            pipEdgeClickSuppressed = !v.pipBusy

            let bodyPt = CGPoint(x: mp.frame.minX + mp.pipPictureRect.midX, y: mp.frame.minY + mp.pipPictureRect.midY)
            let od = NSEvent.mouseEvent(
                with: .leftMouseDown, location: bodyPt, modifierFlags: [.option],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                eventNumber: 26, clickCount: 1, pressure: 1)!
            let ou = NSEvent.mouseEvent(
                with: .leftMouseUp, location: bodyPt, modifierFlags: [.option],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: win.windowNumber, context: nil,
                eventNumber: 27, clickCount: 1, pressure: 0)!
            mp.mouseDown(with: od)
            mp.mouseUp(with: ou)
            pipOptionClickSuppressed = !v.pipBusy
        }
        v.endMini()
        v.pip = nil

        // Non-PiP MiniPlayer: non-drag edge click and Option-click must not fire go() (which calls endMini()).
        v.setMiniFreePosition(nil, isPip: false)
        let nonPipMini = MiniPlayer(f1, v)
        v.mini = nonPipMini
        nonPipMini.frame = v.miniFrame(nonPipMini)
        nonPipMini.placed = nonPipMini.frame
        v.addSubview(nonPipMini)
        nonPipMini.layoutSubtreeIfNeeded()
        let npEdgePt = CGPoint(
            x: nonPipMini.frame.minX + MiniPlayer.halo + 3, y: nonPipMini.frame.minY + nonPipMini.pipPictureRect.midY)
        let npEd = NSEvent.mouseEvent(
            with: .leftMouseDown, location: npEdgePt, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
            eventNumber: 28, clickCount: 1, pressure: 1)!
        let npEu = NSEvent.mouseEvent(
            with: .leftMouseUp, location: npEdgePt, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: win.windowNumber, context: nil,
            eventNumber: 29, clickCount: 1, pressure: 0)!
        nonPipMini.mouseDown(with: npEd)
        nonPipMini.mouseUp(with: npEu)
        let nonPipEdgeSafe = v.mini === nonPipMini
        let npBodyPt = CGPoint(
            x: nonPipMini.frame.minX + nonPipMini.pipPictureRect.midX,
            y: nonPipMini.frame.minY + nonPipMini.pipPictureRect.midY)
        let npOd = NSEvent.mouseEvent(
            with: .leftMouseDown, location: npBodyPt, modifierFlags: [.option],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
            eventNumber: 30, clickCount: 1, pressure: 1)!
        let npOu = NSEvent.mouseEvent(
            with: .leftMouseUp, location: npBodyPt, modifierFlags: [.option],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: win.windowNumber, context: nil,
            eventNumber: 31, clickCount: 1, pressure: 0)!
        nonPipMini.mouseDown(with: npOd)
        nonPipMini.mouseUp(with: npOu)
        let nonPipOptionSafe = v.mini === nonPipMini
        v.endMini()

        ok(
            "MiniPlayer single-edge resize anchors top-right corner, large Document PiP shrinks to 160 pt, and non-drag edge/Option clicks suppress pipClick/go",
            singleEdgeAnchored && largeDocShrunkTo160 && pipEdgeClickSuppressed && pipOptionClickSuppressed
                && nonPipEdgeSafe && nonPipOptionSafe)

        // Free placement: dragging PiP to an arbitrary center spot keeps it there (no corner snap),
        // resizing while freely placed stays anchored without snapping to a corner, window resize clamps it
        // inside bounds, and "Move to next corner" clears free placement and resumes corner cycling.
        UserDefaults.standard.set(3, forKey: "miniCorner")
        v.setMiniFreePosition(nil, isPip: true)
        v.pip = docPip
        v.pipStageFrame = CGRect(x: 2600, y: 1600, width: 800, height: 500)
        v.pipWide = 320
        v.updateMini()
        var freeDropStayed = false
        var freeResizeStayed = false
        var freeShrunkContained = false
        var nextCornerClearedFree = false
        if let fmp = v.mini {
            fmp.layoutSubtreeIfNeeded()
            let startOrigin = fmp.frame.origin
            let grabPt = CGPoint(x: fmp.frame.midX, y: fmp.frame.midY)
            let dropPt = CGPoint(x: 680, y: 460)
            let expectedOrigin = CGPoint(
                x: startOrigin.x + (dropPt.x - grabPt.x), y: startOrigin.y + (dropPt.y - grabPt.y))
            let ts = ProcessInfo.processInfo.systemUptime
            fmp.mouseDown(
                with: NSEvent.mouseEvent(
                    with: .leftMouseDown, location: grabPt, modifierFlags: [], timestamp: ts,
                    windowNumber: win.windowNumber, context: nil, eventNumber: 40, clickCount: 1, pressure: 1)!)
            fmp.mouseDragged(
                with: NSEvent.mouseEvent(
                    with: .leftMouseDragged, location: dropPt, modifierFlags: [], timestamp: ts + 0.05,
                    windowNumber: win.windowNumber, context: nil, eventNumber: 41, clickCount: 1, pressure: 1)!)
            // Pause briefly at drop point so velocity is 0 (calm drop, not a flick).
            fmp.mouseUp(
                with: NSEvent.mouseEvent(
                    with: .leftMouseUp, location: dropPt, modifierFlags: [], timestamp: ts + 0.30,
                    windowNumber: win.windowNumber, context: nil, eventNumber: 42, clickCount: 1, pressure: 0)!)
            let resolvedFrame = v.miniFrame(fmp)
            freeDropStayed =
                v.miniFreePosition(isPip: true) != nil
                && abs(resolvedFrame.minX - expectedOrigin.x) <= 2
                && abs(resolvedFrame.minY - expectedOrigin.y) <= 2

            // Resize from right edge while freely placed: keeps free placement & doesn't snap to a corner.
            let preResize = fmp.frame
            let rStart = CGPoint(x: preResize.maxX - 2, y: preResize.minY + fmp.pipPictureRect.midY)
            let rEnd = CGPoint(x: rStart.x + 60, y: rStart.y)
            fmp.mouseDown(
                with: NSEvent.mouseEvent(
                    with: .leftMouseDown, location: rStart, modifierFlags: [], timestamp: ts + 0.2,
                    windowNumber: win.windowNumber, context: nil, eventNumber: 43, clickCount: 1, pressure: 1)!)
            fmp.mouseDragged(
                with: NSEvent.mouseEvent(
                    with: .leftMouseDragged, location: rEnd, modifierFlags: [], timestamp: ts + 0.22,
                    windowNumber: win.windowNumber, context: nil, eventNumber: 44, clickCount: 1, pressure: 1)!)
            fmp.follow(late: false, at: rEnd)
            fmp.mouseUp(
                with: NSEvent.mouseEvent(
                    with: .leftMouseUp, location: rEnd, modifierFlags: [], timestamp: ts + 0.24,
                    windowNumber: win.windowNumber, context: nil, eventNumber: 45, clickCount: 1, pressure: 0)!)
            let postResize = v.miniFrame(fmp)
            freeResizeStayed =
                v.miniFreePosition(isPip: true) != nil
                && abs(postResize.minX - preResize.minX) <= 30
                && postResize.width > preResize.width + 20

            // Shrinking canvas keeps free-placed PiP clamped inside bounds.
            v.setFrameSize(CGSize(width: 700, height: 500))
            freeShrunkContained = v.bounds.insetBy(dx: -0.5, dy: -0.5).contains(fmp.frame)
            v.setFrameSize(CGSize(width: 1728, height: 1117))

            // Accessibility action "Move to next corner" clears free placement and snaps to next corner.
            let nextAct = fmp.accessibilityCustomActions()?.first(where: { $0.name == "Move to next corner" })
            if let nextAct {
                _ = nextAct.handler?()
                nextCornerClearedFree =
                    v.miniFreePosition(isPip: true) == nil && UserDefaults.standard.integer(forKey: "miniCorner") == 0
            }
        }
        v.endMini()
        v.pip = nil
        v.setMiniFreePosition(nil, isPip: true)
        ok(
            "PiP free placement keeps exact drop spot, preserves position on resize, clamps on shrink, and clears on Move to next corner",
            freeDropStayed && freeResizeStayed && freeShrunkContained && nextCornerClearedFree)

        // (g) Tall narrow PiP enforces picSize.width >= 130 so 123 pt pipBar never overflows bounds,
        // and cleanupInterruptedPageFull skips sizeLanded when lidAway is true.
        let tallPip = Tile(id: 9749, window: nil2(), size: CGSize(width: 100, height: 600), origin: .zero)
        v.pip = tallPip
        v.miniWide = 160
        let tallMP = MiniPlayer(tallPip, v)
        let tallFrame = v.miniFrame(tallMP)
        let tallMinWidthOK = (tallFrame.width - 2 * MiniPlayer.halo) >= 130
        v.pip = nil

        v.lidAway = true
        v.places = []
        let lidTile = v.add(
            id: 9750, window: nil2(), size: CGSize(width: 1808, height: 1135), centre: .zero, appearing: false)
        lidTile.want = nil
        v.full = (lidTile.id, CGSize(width: 1100, height: 700))
        v.focus = lidTile
        v.page = (lidTile.id, CGSize(width: 1100, height: 700), false)
        v.pageOrigin = .focus(was: CGSize(width: 1100, height: 700))
        v.cleanupInterruptedPageFull(lidTile, clearFocusFull: false)
        let lidSkippedResize = lidTile.want == nil
        v.lidAway = false
        ok(
            "narrow tall PiP keeps picSize.width >= 130 and lidAway skips cleanupInterruptedPageFull resize loop",
            tallMinWidthOK && lidSkippedResize)

        // (h) PiP source resolution matches sibling Chrome PWAs across PIDs, prefers video over audio-only music,
        // ignores unrelated browsers, upgrades unconfirmed cold starts, and recognizes Back-to-tab labels cleanly.
        let chromePID: pid_t = 5001
        let ytPwaPID: pid_t = 5002
        let spotifyPwaPID: pid_t = 5003
        let safariPID: pid_t = 5004
        let cChromeActive = PipSourceCandidate(
            id: 475, pid: chromePID, bundleID: "com.google.Chrome", media: .quiet, videoAt: 0, soundAt: 0, used: 900)
        let cSpotifyAudio = PipSourceCandidate(
            id: 634, pid: spotifyPwaPID, bundleID: "com.google.Chrome.app.spotify", media: .audio, videoAt: 0,
            soundAt: 850, used: 800)
        let cYouTubePwa = PipSourceCandidate(
            id: 9749, pid: ytPwaPID, bundleID: "com.google.Chrome.app.youtube", media: .audio, videoAt: 880,
            soundAt: 870, used: 700)
        let cSafariVideo = PipSourceCandidate(
            id: 8800, pid: safariPID, bundleID: "com.apple.Safari", media: .audio, videoAt: 999, soundAt: 999,
            used: 999)
        let pwaMatch = resolvePipSource(
            pipPid: chromePID, pipBundleID: "com.google.Chrome",
            candidates: [cChromeActive, cSpotifyAudio, cYouTubePwa, cSafariVideo],
            activeID: 475, nowPlayingID: 9749, videoHeldID: nil, playHeldIDs: [9749], captureActiveFallback: true)
        let pausedVideoHeld = resolvePipSource(
            pipPid: chromePID, pipBundleID: "com.google.Chrome",
            candidates: [
                cChromeActive,
                PipSourceCandidate(
                    id: 9749, pid: ytPwaPID, bundleID: "com.google.Chrome.app.youtube", media: .quiet, videoAt: 0,
                    soundAt: 870, used: 700),
            ],
            activeID: 475, nowPlayingID: nil, videoHeldID: 9749, playHeldIDs: [9749], captureActiveFallback: false)
        let mutedActiveSpawn = resolvePipSource(
            pipPid: chromePID, pipBundleID: "com.google.Chrome",
            candidates: [
                cChromeActive,
                PipSourceCandidate(
                    id: 9749, pid: ytPwaPID, bundleID: "com.google.Chrome.app.youtube", media: .quiet, videoAt: 0,
                    soundAt: 0, used: 500),
            ],
            activeID: 9749, nowPlayingID: nil, videoHeldID: nil, playHeldIDs: [], captureActiveFallback: true)
        let coldUnconfirmed = resolvePipSource(
            pipPid: chromePID, pipBundleID: "com.google.Chrome",
            candidates: [cChromeActive, cSafariVideo],
            activeID: nil, nowPlayingID: nil, videoHeldID: nil, playHeldIDs: [], captureActiveFallback: false)
        let safariIsolated = !pipMatchesBrowserFamily(
            pipPid: chromePID, pipBundleID: "com.google.Chrome", tilePid: safariPID, tileBundleID: "com.apple.Safari")
        let labelsOK =
            isPipBackToTabLabel("Back to tab") && isPipBackToTabLabel("Return to Tab")
            && isPipBackToTabLabel("Exit Picture-in-Picture") && isPipBackToTabLabel("Exit picture in picture")
            && !isPipBackToTabLabel("Close") && !isPipBackToTabLabel("Hide") && !isPipBackToTabLabel("Minimize")
            && !isPipBackToTabLabel("Mute") && !isPipBackToTabLabel("")
        ok(
            "PiP source resolution matches sibling Chrome PWAs, prefers video over audio-only/active tiles, isolates browsers, and classifies Back-to-tab labels",
            pwaMatch?.id == 9749 && pwaMatch?.confirmed == true
                && pausedVideoHeld?.id == 9749 && pausedVideoHeld?.confirmed == true
                && mutedActiveSpawn?.id == 9749 && mutedActiveSpawn?.confirmed == true
                && coldUnconfirmed?.id == 475 && coldUnconfirmed?.confirmed == false
                && safariIsolated && labelsOK)

        // (i) PiP corner resize cues match scaled continuous border radius concentrically at 2 pt (no 16 pt cap),
        // stay non-overlapping on compact 160x90 PiPs, and rebuild when tile.size changes.
        func cornerMidGap(pic: CGRect, r: CGFloat) -> CGFloat {
            let p = MiniPlayer.cornerCuePath(for: pic, dx: -1, dy: -1, radius: r)
            var curves: [(p0: CGPoint, c1: CGPoint, c2: CGPoint, p3: CGPoint)] = []
            var cur = CGPoint.zero
            p.applyWithBlock { el in
                let e = el.pointee
                switch e.type {
                case .moveToPoint: cur = e.points[0]
                case .addLineToPoint: cur = e.points[0]
                case .addCurveToPoint:
                    curves.append((cur, e.points[0], e.points[1], e.points[2]))
                    cur = e.points[2]
                default: break
                }
            }
            guard curves.count == 3 else { return 99 }
            let c = curves[1]
            let midX = 0.125 * c.p0.x + 0.375 * c.c1.x + 0.375 * c.c2.x + 0.125 * c.p3.x
            let midY = 0.125 * c.p0.y + 0.375 * c.c1.y + 0.375 * c.c2.y + 0.125 * c.p3.y
            let picMidX = pic.minX + 0.291508 * r
            let picMidY = pic.minY + 0.291508 * r
            return hypot(picMidX - midX, picMidY - midY)
        }
        let bigPic = CGRect(x: 6, y: 6, width: 806, height: 372)
        let smallPic = CGRect(x: 6, y: 6, width: 160, height: 90)
        let gapAt12 = cornerMidGap(pic: smallPic, r: 12)
        let gapAt30 = cornerMidGap(pic: bigPic, r: 30.7)
        let bigCueBox = MiniPlayer.cornerCuePath(for: bigPic, dx: -1, dy: -1, radius: 30.7).boundingBoxOfPath
        let smallCueBox = MiniPlayer.cornerCuePath(for: smallPic, dx: -1, dy: -1, radius: 12).boundingBoxOfPath
        let radPip = Tile(id: 9751, window: nil2(), size: CGSize(width: 479, height: 221), origin: .zero)
        v.pip = radPip
        let radMP = MiniPlayer(radPip, v)
        radMP.frame = NSRect(x: 0, y: 0, width: 818, height: 408)
        radMP.layoutSubtreeIfNeeded()
        let rBefore = radMP.picture.cornerRadius
        let boxBefore = radMP.cornerCues[0].path?.boundingBoxOfPath ?? .zero
        radPip.size = CGSize(width: 806, height: 372)
        radMP.needsLayout = true
        radMP.layoutSubtreeIfNeeded()
        let rAfter = radMP.picture.cornerRadius
        let boxAfter = radMP.cornerCues[0].path?.boundingBoxOfPath ?? .zero
        v.pip = nil
        ok(
            "PiP corner resize cues track scaled continuous cornerRadius at 2 pt concentric gap and rebuild on tile.size change",
            abs(gapAt12 - 2.0) < 0.15 && abs(gapAt30 - 2.0) < 0.15
                && bigCueBox.width > 45 && smallCueBox.width < smallPic.width * 0.48
                && smallCueBox.height < smallPic.height * 0.48
                && rBefore > 29 && rAfter < 20 && abs(boxBefore.width - boxAfter.width) > 10)
    }

    // Removed worlds migration, default flips, idle compute gating, Meter Debug Mode gate,
    // first-run help pill non-overlap + permanent dismiss, and 1-card Browser Picker state.
    do {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        v.toolbar = NSView(frame: NSRect(x: 589, y: 840, width: 262, height: 36))
        defer {
            v.soundWatch?.stop()
            v.soundWatch = nil
            v.stopMediaTimer()
        }
        let prevArg = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(prevArg, forName: UserDefaults.argumentDomain) }

        // 1. Removed photo/3D worlds migrate cleanly to Graphite.
        for gone in ["Thar", "Taj", "Borealis", "Spiti", "Citadel", "yamuna", "monolith", "horizon", "prism"] {
            let d = MemoryDefaults()
            d.set(gone, forKey: "theme")
            let st = Settings(d)
            ok(
                "Wave 1A: removed world '\(gone)' migrates to Graphite",
                st.theme.name == "Graphite" && d.string(forKey: "theme") == "Graphite")
        }

        // 2. All 7 proposed default flips.
        let defS = Settings(MemoryDefaults())
        ok(
            "Wave 1A: all 7 default flips match spec",
            !defS.bool(.equalizer)
                && defS.string(.focusBackdrop) == "Dim"
                && defS.string(.saverEvery) == "60"
                && !defS.bool(.switcherTabs)
                && defS.string(.soundFX) == "Off"
                && !defS.bool(.ripple)
                && !defS.bool(.clock)
                && !defS.bool(.firstRunHintSeen))

        // 3. PlayBar / MediaCoordinator idle gating.
        ok(
            "Wave 1A: shouldTrackMedia stays idle only when playBar, miniVideo, and activePiP are all off",
            !CanvasView.shouldTrackMedia(playBar: false, miniVideo: false, activePiP: false)
                && CanvasView.shouldTrackMedia(playBar: true, miniVideo: false, activePiP: false)
                && CanvasView.shouldTrackMedia(playBar: false, miniVideo: true, activePiP: false)
                && CanvasView.shouldTrackMedia(playBar: false, miniVideo: false, activePiP: true))
        let prevPlay = Settings.shared.bool(.playBar)
        let prevMini = Settings.shared.bool(.miniVideo)
        Settings.shared.set(.playBar, false)
        Settings.shared.set(.miniVideo, false)
        v.pip = nil
        v.syncMediaTracking()
        let idleStopped = v.soundWatch == nil && !v.isMediaTimerActive && !v.needsMediaTracking
        Settings.shared.set(.playBar, true)
        v.syncMediaTracking()
        let resumedOn = v.isMediaTimerActive && v.needsMediaTracking
        Settings.shared.set(.playBar, prevPlay)
        Settings.shared.set(.miniVideo, prevMini)
        ok(
            "Wave 1A: syncMediaTracking stops polling when off and resumes immediately when playBar turns on",
            idleStopped && resumedOn)

        // 4. Equalizer idle gating.
        ok(
            "Wave 1A: Equalizer.shouldRun gates on enabled + playing + visible + unheld + !calm + !lowPower + !suspended",
            !Equalizer.shouldRun(equalizerOn: false, audioPlaying: true, barVisible: true)
                && !Equalizer.shouldRun(equalizerOn: true, audioPlaying: false, barVisible: true)
                && !Equalizer.shouldRun(equalizerOn: true, audioPlaying: true, barVisible: false)
                && !Equalizer.shouldRun(equalizerOn: true, audioPlaying: true, barVisible: true, held: true)
                && !Equalizer.shouldRun(equalizerOn: true, audioPlaying: true, barVisible: true, calm: true)
                && !Equalizer.shouldRun(equalizerOn: true, audioPlaying: true, barVisible: true, lowPower: true)
                && !Equalizer.shouldRun(equalizerOn: true, audioPlaying: true, barVisible: true, suspended: true)
                && Equalizer.shouldRun(equalizerOn: true, audioPlaying: true, barVisible: true))

        // 5. SoundFX lazy init when Off.
        let prevSFX = Settings.shared.string(.soundFX)
        Settings.shared.set(.soundFX, "Off")
        SoundFX.warm()
        ok("Wave 1A: SoundFX.warm() performs zero initialization when soundFX is Off", !SoundFX.isInitialized)
        Settings.shared.set(.soundFX, prevSFX)

        // 6. Clock idle gating.
        let prevClock = Settings.shared.bool(.clock)
        Settings.shared.set(.clock, false)
        HotSettings.shared.refresh()
        v.layoutClock()
        let clockOffIdle = !v.timeClock.isTimerActive && v.timeClock.layer.opacity == 0
        Settings.shared.set(.clock, true)
        HotSettings.shared.refresh()
        let savedAway = testAway
        testAway = true
        v.layoutClock()
        let clockAwayIdle = !v.timeClock.isTimerActive
        testAway = savedAway
        Settings.shared.set(.clock, prevClock)
        HotSettings.shared.refresh()
        ok("Wave 1A: Clock timer stays stopped when off or out of sight", clockOffIdle && clockAwayIdle)

        // 7. Meter Debug Mode gating.
        let prevDebug = Settings.shared.bool(.debugMode)
        Settings.shared.set(.debugMode, false)
        v.toggleMeter()
        let meterRefused = v.fpsBox == nil
        Settings.shared.set(.debugMode, prevDebug)
        ok("Wave 1A: Meter refuses to start while Debug Mode is off", meterRefused)

        // 8. Tour no longer auto-opens on fresh install; FirstRunHintPill non-overlap & permanent dismiss.
        let prevHintSeen = Settings.shared.bool(.firstRunHintSeen)
        let prevState = v.shownState
        Settings.shared.set(.firstRunHintSeen, false)
        v.shownState = .ok
        v.dismissFirstRunHint(permanent: false)
        let noAutoTour = !v.shouldAutoOpenTour
        let fakeLP = LaunchPill([101, 102], ink: .white)
        v.addSubview(fakeLP)
        v.launchPill = fakeLP
        v.startFirstRunHint()
        let blockedWhileWaking = v.firstRunHint == nil
        // Even after launchPill reference clears while LaunchPill is still fading out in subviews, hint stays blocked.
        v.launchPill = nil
        v.startFirstRunHint()
        let blockedWhileFadingOut = v.firstRunHint == nil
        fakeLP.removeFromSuperview()
        v.startFirstRunHint()
        let shownAfterWaking = v.firstRunHint != nil
        v.firstRunHint?.triggerDismiss()
        let dismissedForever = v.firstRunHint == nil && Settings.shared.bool(.firstRunHintSeen)
        v.startFirstRunHint()
        let staysGone = v.firstRunHint == nil
        v.shownState = prevState
        Settings.shared.set(.firstRunHintSeen, prevHintSeen)
        ok(
            "Wave 1A: no auto tour takeover, hint pill never overlaps LaunchPill, and dismiss persists forever",
            noAutoTour && blockedWhileWaking && blockedWhileFadingOut && shownAfterWaking && dismissedForever
                && staysGone)

        // 9. 1-card Browser Picker state.
        let installedBrowsers = BrowserPickerModel.installedRows()
        if !installedBrowsers.isEmpty {
            let prevDisabled = Settings.shared.string(.disabledBrowsers)
            let prevEngines = Settings.shared.string(.browserEngines)
            BrowserRegistry.shared.enableAllInstalledBrowsers()
            let first = installedBrowsers[0].bundleID
            for b in installedBrowsers.dropFirst() {
                _ = BrowserPickerModel.toggle(b.bundleID, enabled: false)
            }
            let refusedLast = !BrowserPickerModel.toggle(first, enabled: false)
            BrowserRegistry.shared.enableAllInstalledBrowsers()
            let allEnabledAgain = installedBrowsers.allSatisfy { BrowserRegistry.shared.isBrowserEnabled($0.bundleID) }
            Settings.shared.set(.browserEngines, prevEngines)
            Settings.shared.set(.disabledBrowsers, prevDisabled)
            ok(
                "Wave 1A: 1-card Browser Picker keeps at least one browser enabled and restores cleanly",
                refusedLast && allEnabledAgain)
        } else {
            ok("Wave 1A: 1-card Browser Picker handles empty install list cleanly", installedBrowsers.isEmpty)
        }
    }
}

/// Checks for Connected Focus Handoffs, Mouse-Jump Zero-Shift, perf paths, keyboard nav/a11y, and focus ring suppression.
private func renderWave2DRegressions(_ ok: (String, Bool) -> Void) {
    // 1. Focus Handoff positive matrix.
    do {
        let now = 100.0
        ok(
            "FocusHandoff: away external link brings canvas and jumps",
            decideFocusHandoff(
                HandoffContext(
                    now: now, reason: .externalActivation, targetID: 2, focusID: 1,
                    awayFromYou: true, userChangedApp: true)) == .bringCanvasAndJump(2))
        ok(
            "FocusHandoff: visible external link jumps immediately",
            decideFocusHandoff(
                HandoffContext(
                    now: now, reason: .externalActivation, targetID: 2, focusID: 1,
                    awayFromYou: false, userChangedApp: true)) == .jumpNow(2))
        ok(
            "FocusHandoff: overview external link to existing focus from external app jumps",
            decideFocusHandoff(
                HandoffContext(
                    now: now, reason: .externalActivation, targetID: 1, focusID: 1,
                    targetInView: false, awayFromYou: false, userChangedApp: true,
                    prevFrontBundleID: "com.apple.Terminal", escapeDismissed: false)) == .jumpNow(1))
        ok(
            "FocusHandoff: cross-tile PWA to browser hop jumps",
            decideFocusHandoff(
                HandoffContext(
                    now: now, reason: .crossAppHop, targetID: 3, focusID: 1,
                    awayFromYou: false, userChangedApp: true)) == .jumpNow(3))
        ok(
            "FocusHandoff: native PiP Back to tab jumps even on same focus",
            decideFocusHandoff(
                HandoffContext(
                    now: now, reason: .pipBackToTab, targetID: 1, focusID: 1,
                    targetInView: false, frontPIDMatchesTarget: false, awayFromYou: false,
                    userChangedApp: false, pipBackToTabActive: true)) == .jumpNow(1))
        ok(
            "FocusHandoff: minimized target wakes before jump",
            decideFocusHandoff(
                HandoffContext(
                    now: now, reason: .sameBrowserFocus, targetID: 4, focusID: 1,
                    targetMinimized: true, awayFromYou: false, userChangedApp: true)) == .wakeMinimizedThenJump(4))
        ok(
            "FocusHandoff: concealed target focuses frosted only",
            decideFocusHandoff(
                HandoffContext(
                    now: now, reason: .externalActivation, targetID: 5, focusID: 1,
                    targetConcealed: true, awayFromYou: false, userChangedApp: true)) == .focusConcealedOnly(5))
        ok(
            "FocusHandoff: OAuth popup return while away brings canvas back",
            decideFocusHandoff(
                HandoffContext(
                    now: now, reason: .oauthPopupReturn, targetID: 6, focusID: 1,
                    awayFromYou: true, userChangedApp: false, oauthPopupJustClosed: true)) == .bringCanvasAndJump(6))
        ok(
            "FocusHandoff: system auth recognizes TCC/Touch ID while excluding UserNotificationCenter from authReturn",
            isSystemAuthOwner(name: "UserNotificationCenter", bundleID: "com.apple.usernotificationcenter")
                && isSystemAuthOwner(name: "CoreAuthA", bundleID: "com.apple.LocalAuthentication.UIAgent")
                && isSystemAuthOwner(name: "SecurityAgent", bundleID: "com.apple.SecurityAgent")
                && !isAuthReturnOwner(name: "UserNotificationCenter", bundleID: "com.apple.usernotificationcenter")
                && isAuthReturnOwner(name: "CoreAuthA", bundleID: "com.apple.LocalAuthentication.UIAgent")
                && isAuthReturnOwner(name: "SecurityAgent", bundleID: "com.apple.SecurityAgent"))
        var lh = LastHand()
        lh.noteReturn(now - 1.4)
        ok(
            "FocusHandoff: LastHand.changedApp keyWindow accepts 1.4 s and rejects 3.0 s",
            lh.changedApp(now, keyWindow: 1.8) && !lh.changedApp(now + 1.6, keyWindow: 1.8))
        let ph = PendingHandoff(tileID: 7, pid: 100, reason: .externalActivation, at: now)
        ok(
            "FocusHandoff: PendingHandoff expires strictly after 2.5 s TTL",
            !ph.isExpired(now: now + 2.0) && ph.isExpired(now: now + 2.6))
    }

    // 2. Focus Handoff negative matrix (#252).
    do {
        let now = 200.0
        func isIgnored(_ ctx: HandoffContext) -> Bool {
            if case .ignore = decideFocusHandoff(ctx) { return true }
            return false
        }
        ok(
            "FocusHandoff negative: non-frontmost AX focus ignored",
            isIgnored(
                HandoffContext(
                    now: now, reason: .sameBrowserFocus, targetID: 2, focusID: 1, frontPIDMatchesTarget: false)))
        ok(
            "FocusHandoff negative: self focus echo and raising ignored",
            isIgnored(
                HandoffContext(now: now, reason: .sameBrowserFocus, targetID: 2, focusID: 1, isSelfFocusEcho: true))
                && isIgnored(
                    HandoffContext(now: now, reason: .sameBrowserFocus, targetID: 2, focusID: 1, raisingCount: 1))
        )
        ok(
            "FocusHandoff negative: launcher Escape dismiss ignored",
            isIgnored(
                HandoffContext(
                    now: now, reason: .externalActivation, targetID: 1, focusID: 1,
                    prevFrontBundleID: "com.raycast.macos", escapeDismissed: true)))
        ok(
            "FocusHandoff negative: PiP close, tile close, cooldown, movedOut, system/interaction/DisplayGate ignored",
            isIgnored(
                HandoffContext(now: now, reason: .sameBrowserFocus, targetID: 2, focusID: 1, pipCloseSuppressed: true))
                && isIgnored(
                    HandoffContext(
                        now: now, reason: .sameBrowserFocus, targetID: 2, focusID: 1, tileCloseSuppressed: true))
                && isIgnored(
                    HandoffContext(
                        now: now, reason: .sameBrowserFocus, targetID: 2, focusID: 1, recentlyHandedOff: true))
                && isIgnored(
                    HandoffContext(now: now, reason: .sameBrowserFocus, targetID: 2, focusID: 1, targetMovedOut: true))
                && isIgnored(
                    HandoffContext(
                        now: now, reason: .externalActivation, targetID: 2, focusID: 1, awayFromYou: true,
                        userChangedApp: false))
                && isIgnored(
                    HandoffContext(now: now, reason: .sameBrowserFocus, targetID: 2, focusID: 1, systemBlocked: true))
                && isIgnored(
                    HandoffContext(
                        now: now, reason: .sameBrowserFocus, targetID: 2, focusID: 1, displayGateQuiet: false))
                && isIgnored(
                    HandoffContext(
                        now: now, reason: .sameBrowserFocus, targetID: 2, focusID: 1, interactionBlocked: true))
        )
        var sup = SelfFocusSuppressor()
        sup.markPipClose(duration: 0.8, now: now)
        sup.markHandoff(tileID: 9, now: now)
        ok(
            "FocusHandoff suppressor: tracks PiP close and cooldown windows",
            sup.isPipCloseSuppressed(now: now + 0.4) && !sup.isPipCloseSuppressed(now: now + 0.9)
                && sup.isInCooldown(tileID: 9, now: now + 0.2) && !sup.isInCooldown(tileID: 9, now: now + 0.4))
    }

    // 3. Mouse-Jump Zero-Shift regressions (#265).
    do {
        let stage = Area(each: [CGRect(x: 1728, y: 0, width: 1808, height: 1135)])
        let offCursor = CGPoint(x: 900, y: 500)
        let now = 300.0
        let noWarp = CanvasView.resolveOffStageExitWarp(
            cursor: offCursor, stageBounds: stage, lastWarp: now - 0.5,
            lastWarpTo: CGPoint(x: 2000, y: 300), lastWarpFrom: offCursor, now: now)
        let cancelInFlight = CanvasView.resolveOffStageExitWarp(
            cursor: offCursor, stageBounds: stage, lastWarp: now - 0.01,
            lastWarpTo: CGPoint(x: 2000, y: 300), lastWarpFrom: offCursor, now: now)
        ok(
            "MouseJump: resolveOffStageExitWarp skips already-off-stage and cancels in-flight stage warp at cursor",
            noWarp == nil && cancelInFlight == offCursor)

        let realRects = [CGRect(x: 0, y: 0, width: 1728, height: 1117)]
        let pf = CGRect(x: 1728, y: 0, width: 400, height: 225)
        let vf = CGRect(x: 100, y: 100, width: 200, height: 112.5)
        let clickPt = CGPoint(x: 1928, y: 100)
        let afterStage = CGPoint(x: 1968, y: 120)
        let ret = CanvasView.resolvePipClickReturn(
            back: CGPoint(x: 200, y: 200), clickStagePoint: clickPt, after: afterStage,
            stageBounds: stage, videoFrame: vf, pipFrame: pf, realRects: realRects)
        let retOffStage = CanvasView.resolvePipClickReturn(
            back: CGPoint(x: 200, y: 200), clickStagePoint: clickPt, after: CGPoint(x: 500, y: 500),
            stageBounds: stage, videoFrame: vf, pipFrame: pf, realRects: realRects)
        ok(
            "MouseJump: pipClick return preserves scaled delta and skips off-stage warp",
            ret.map { abs($0.x - 220) < 0.5 && abs($0.y - 210) < 0.5 } == true && retOffStage == nil)

        ok(
            "MouseJump: strayPanels ignores offscreen test bundles",
            isOffscreenTestBundle("app.chukki.offscreen")
                && isOffscreenTestBundle("app.chukki.offscreen.123")
                && !isOffscreenTestBundle("com.apple.Safari"))
    }

    // 4. Recent 1.10.0 Perf Fixes (#267).
    do {
        ok(
            "Perf: goIn defers suspended unpaused tiles and rejects paused tiles while keeping live-stream contract",
            CanvasView.shouldDeferSuspendedLODOnGoIn(paused: nil)
                && !CanvasView.shouldDeferSuspendedLODOnGoIn(paused: .shared)
                && !CanvasView.shouldDeferSuspendedLODOnGoIn(paused: .minimized)
                && !CanvasView.shouldDeferSuspendedLODOnGoIn(paused: .concealed)
                && CanvasView.shouldDeferLODOnGoIn(hasActiveStream: true, paused: nil, lod: LOD(res: 0.5, fps: 10))
                && !CanvasView.shouldDeferLODOnGoIn(hasActiveStream: false, paused: nil, lod: LOD(res: 0.5, fps: 10)))

        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        v.wantsLayer = true
        v.lid([])
        let cached1 = v.cachedRealScreenRects()
        v.invalidateRealScreenCache()
        let cached2 = v.cachedRealScreenRects()
        ok(
            "Perf: lid([]) empty is a no-op and realScreenRects cache invalidates cleanly",
            v.lids.isEmpty && cached1 == cached2)

        SettingsWindow.release()
        let sw = SettingsWindow.make(initialPane: 2)
        SettingsWindow.window = sw
        let onlyMusic = SettingsWindow.materializedPanes == [2]
        if let tabs = sw.contentViewController as? Panes {
            SettingsWindow.materializePane(at: 0, in: tabs)
        }
        let addedAppearance = SettingsWindow.materializedPanes == [0, 2]
        SettingsWindow.release()
        ok(
            "Perf: SettingsWindow lazily materializes only the selected pane",
            onlyMusic && addedAppearance)
    }

    // 5. Keyboard navigation, A11y (#266), and Focus Ring Suppression (#268).
    do {
        let baseOK = CanvasView.canHandleCanvasKey(
            inside: false, pipInside: false, modalOpen: false, popoverOpen: false,
            renaming: false, fanOpen: false, splitOpen: false,
            cutoutCrop: false, wipeActive: false,
            firstResponderIsText: false, appActive: true, hasShortcutMods: false)
        let blocked = [
            CanvasView.canHandleCanvasKey(
                inside: true, pipInside: false, modalOpen: false, popoverOpen: false,
                renaming: false, fanOpen: false, splitOpen: false,
                firstResponderIsText: false, appActive: true, hasShortcutMods: false),
            CanvasView.canHandleCanvasKey(
                inside: false, pipInside: true, modalOpen: false, popoverOpen: false,
                renaming: false, fanOpen: false, splitOpen: false,
                firstResponderIsText: false, appActive: true, hasShortcutMods: false),
            CanvasView.canHandleCanvasKey(
                inside: false, pipInside: false, modalOpen: true, popoverOpen: false,
                renaming: false, fanOpen: false, splitOpen: false,
                firstResponderIsText: false, appActive: true, hasShortcutMods: false),
            CanvasView.canHandleCanvasKey(
                inside: false, pipInside: false, modalOpen: false, popoverOpen: true,
                renaming: false, fanOpen: false, splitOpen: false,
                firstResponderIsText: false, appActive: true, hasShortcutMods: false),
            CanvasView.canHandleCanvasKey(
                inside: false, pipInside: false, modalOpen: false, popoverOpen: false,
                renaming: true, fanOpen: false, splitOpen: false,
                firstResponderIsText: false, appActive: true, hasShortcutMods: false),
            CanvasView.canHandleCanvasKey(
                inside: false, pipInside: false, modalOpen: false, popoverOpen: false,
                renaming: false, fanOpen: false, splitOpen: true,
                firstResponderIsText: false, appActive: true, hasShortcutMods: false),
            CanvasView.canHandleCanvasKey(
                inside: false, pipInside: false, modalOpen: false, popoverOpen: false,
                renaming: false, fanOpen: false, splitOpen: false,
                firstResponderIsText: true, appActive: true, hasShortcutMods: false),
            CanvasView.canHandleCanvasKey(
                inside: false, pipInside: false, modalOpen: false, popoverOpen: false,
                renaming: false, fanOpen: false, splitOpen: false,
                firstResponderIsText: false, appActive: false, hasShortcutMods: false),
            CanvasView.canHandleCanvasKey(
                inside: false, pipInside: false, modalOpen: false, popoverOpen: false,
                renaming: false, fanOpen: false, splitOpen: false,
                firstResponderIsText: false, appActive: true, hasShortcutMods: true),
        ]
        ok(
            "A11y: canHandleCanvasKey allows plain Overview keys and blocks every conflicting mode",
            baseOK && blocked.allSatisfy { !$0 })

        let key = Copy.key("goto")
        ok(
            "A11y: Copy.cap reflects command modifier flag for VoiceOver compatibility",
            Copy.cap(key, command: false) == "\u{2303}\u{2325}K"
                && Copy.cap(key, command: true) == "\u{2303}\u{2325}\u{2318}K")

        let pill = FirstRunHintPill(ink: .white, onTour: {}, onShortcuts: {}, onBrowsers: {}, onDismiss: {})
        func collectButtons(_ root: NSView) -> [NSView] {
            var out: [NSView] = []
            if root is NSButton { out.append(root) }
            for sub in root.subviews { out.append(contentsOf: collectButtons(sub)) }
            return out
        }
        let buttons = collectButtons(pill)
        let closeOK = buttons.contains { $0.frame.width >= 24 && $0.frame.height >= 24 }
        ok(
            "A11y: FirstRunHintPill exposes group role, reachable buttons, and >=24x24 close target",
            pill.accessibilityRole() == .group && !buttons.isEmpty && closeOK)

        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        v.wantsLayer = true
        let t = Tile(id: 991, window: nil, size: CGSize(width: 1400, height: 850), origin: .zero)
        t.layer.frame = CGRect(x: 0, y: 0, width: 1400, height: 850)
        v.tiles[t.id] = t
        v.cam = v.tileView(t)
        let hidesNearFull = v.hidesFocusChrome(t)
        v.cam = Camera(scale: 0.4, offset: .zero)
        let showsInOverview = !v.hidesFocusChrome(t)
        ok(
            "FocusRing: hidesFocusChrome hides ring on near-full active tile and keeps ring in Overview",
            hidesNearFull && showsInOverview)
    }

    // 6. Fluid chrome motion, blur filter cleanup, Reduce Motion, zoom-in pill hide, and CutoutCropOverlay cancel.
    do {
        let savedDomain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer {
            UserDefaults.standard.setVolatileDomain(savedDomain, forName: UserDefaults.argumentDomain)
            HotSettings.shared.refresh()
        }

        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        v.wantsLayer = true
        v.makeMap()
        let tA = v.add(
            id: 981, window: nil2(), size: CGSize(width: 1200, height: 800),
            centre: CGPoint(x: 0, y: 0), appearing: false)
        let tB = v.add(
            id: 982, window: nil2(), size: CGSize(width: 1200, height: 800),
            centre: CGPoint(x: 2000, y: 0), appearing: false)
        tA.staged = true
        tB.staged = true
        v.cam = v.allView()!
        v.apply()

        // Zoom-in hide via apply(flying:) flips cached lastZoomHidToolbar without needing inside != nil.
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Graphite", "toolbarPlace": "Top", "motion": true],
            forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        v.layoutToolbar()
        v.lastZoomHidToolbar = false
        v.fadeBars()
        let shownInOverview = !v.lastZoomHidToolbar
        v.cam = v.tileView(tA)
        v.apply(flying: true)
        let hidOnZoomIn = v.lastZoomHidToolbar
        v.cam = v.allView()!
        v.apply(flying: true)
        let revealedOnZoomOut = !v.lastZoomHidToolbar
        ok(
            "Command Pill hides dynamically on zoom-in and reveals on zoom-out via apply(flying:)",
            shownInOverview && hidOnZoomIn && revealedOnZoomOut)

        // Slide blur filter cleanup at rest and finite transform when by == 0.
        let panel = glass(NSSize(width: 220, height: 34), radius: Tokens.Radius.toolbar)
        panel.panel.frame.origin = NSPoint(x: 610, y: 840)
        v.addSubview(panel.panel)
        let contentView = glassContentView(of: panel.panel)
        let wrapper = NSView(frame: panel.panel.frame)
        let wrappedGlass = glass(NSSize(width: 220, height: 34), radius: Tokens.Radius.toolbar)
        wrapper.addSubview(wrappedGlass.panel)
        ok(
            "glassContentView returns inner content view directly and through wrapper views",
            contentView === panel.content && glassContentView(of: wrapper) === wrappedGlass.content)

        v.slide(panel.panel, in: false, by: 12)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let hideFiltersClean = (contentView?.layer?.filters == nil) && panel.panel.alphaValue < 0.01

        v.slide(panel.panel, in: true, by: 12)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let showFiltersClean = (contentView?.layer?.filters == nil) && panel.panel.alphaValue > 0.99

        v.slide(panel.panel, in: false, by: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let zeroByClean =
            (panel.panel.layer?.position.y ?? .nan).isFinite && contentView?.layer?.filters == nil
        ok(
            "slide clears CIGaussianBlur filters and layerUsesCoreImageFilters at rest and handles by == 0 cleanly",
            hideFiltersClean && showFiltersClean && zeroByClean
                && contentView?.layerUsesCoreImageFilters == false)

        // Rapid reversal: hide -> reveal immediately must end visible with nil filters and identity transform.
        v.slide(panel.panel, in: false, by: 12)
        v.slide(panel.panel, in: true, by: 12)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        ok(
            "slide rapid reversal ends visible with identity transform and nil filters",
            panel.panel.alphaValue > 0.99 && contentView?.layer?.filters == nil
                && CATransform3DIsIdentity(panel.panel.layer?.transform ?? CATransform3DIdentity))

        // Reduce Motion (calm) path skips transform and blur filter.
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Graphite", "toolbarPlace": "Top", "motion": false],
            forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        let calmMatches = calm
        v.slide(panel.panel, in: false, by: 12)
        let calmNoTransformOrBlur =
            panel.panel.layer?.animation(forKey: "edge") == nil && contentView?.layer?.filters == nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        ok(
            "slide under calm (Reduce Motion) skips transform and blur",
            !calmMatches || calmNoTransformOrBlur)

        // Gliding/zooming or entering Focus on another tile immediately cancels an open CutoutCropOverlay.
        v.cam = v.allView()!
        v.apply()
        v.startCutoutCrop(for: tA)
        let cropStarted = v.isCutoutCropActive
        v.glide(to: v.tileView(tB))
        let cropCancelledOnGlide = !v.isCutoutCropActive
        v.startCutoutCrop(for: tA)
        let cropRestarted = v.isCutoutCropActive
        v.enterFull(tB)
        let cropCancelledOnFocus = !v.isCutoutCropActive
        ok(
            "CutoutCropOverlay cancels immediately on glide/zoom or Focus entry to another tile",
            cropStarted && cropCancelledOnGlide && cropRestarted && cropCancelledOnFocus)
        panel.panel.removeFromSuperview()
    }

    // Shortcut latency, launcher rescue, IME/Emoji forwarding, and instant press-state invariants.
    do {
        // 1. Direct key input timestamp bypasses macOS 27 CGEventSource lag.
        Tile.resetDirectInputForTest()
        let tKey = CACurrentMediaTime()
        Tile.noteDirectInput(scroll: false, key: true, at: tKey)
        ok(
            "Tile direct key timestamp updates independently of scroll and resets cleanly",
            Tile.secondsSinceDirectKeyInput(now: tKey + 0.2) < 0.3
                && !Tile.recentScroll(within: 1.0, now: tKey + 0.2))
        Tile.resetDirectInputForTest()
        ok(
            "Tile direct key timestamp resets past 1 s window",
            Tile.secondsSinceDirectKeyInput(now: tKey + 0.2) > 1.0)

        // 2. Global launchers and thin high-layer clipboard bars are rescued rather than captured inside a tile.
        let stageD = CGRect(x: 1728, y: 1117, width: 1808, height: 1135)
        let viewB = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let captureMap = HandMap(r: stageD, v: viewB, b: viewB, k: 1, whole: false, stage: stageD)
        ok(
            "canCaptureThirdPartyInTile rescues wide launchers and thin high-layer bars while keeping compact popovers",
            !CanvasView.canCaptureThirdPartyInTile(
                frame: CGRect(x: 1900, y: 1300, width: 758, height: 64), layer: 9, tileMap: captureMap)
                && !CanvasView.canCaptureThirdPartyInTile(
                    frame: CGRect(x: 1728, y: 1800, width: 1200, height: 300), layer: 24, tileMap: captureMap)
                && !CanvasView.canCaptureThirdPartyInTile(
                    frame: CGRect(x: 1900, y: 1300, width: 320, height: 64), layer: 9, tileMap: captureMap)
                && CanvasView.canCaptureThirdPartyInTile(
                    frame: CGRect(x: 1900, y: 1300, width: 220, height: 120), layer: 25, tileMap: captureMap)
        )

        // 3. Held-modifier stray poll triggers for 2+ shortcut modifiers or Option, never plain Shift or single Cmd.
        ok(
            "shouldRunHeldModifierStrayPoll matches multi-mod chords and Option only",
            CanvasView.shouldRunHeldModifierStrayPoll(flags: [.command, .shift])
                && CanvasView.shouldRunHeldModifierStrayPoll(flags: [.option])
                && CanvasView.shouldRunHeldModifierStrayPoll(flags: [.control, .command])
                && !CanvasView.shouldRunHeldModifierStrayPoll(flags: [.shift])
                && !CanvasView.shouldRunHeldModifierStrayPoll(flags: [.command])
                && !CanvasView.shouldRunHeldModifierStrayPoll(flags: []))

        // 4. IMK overlay frames hold the pointer inside the tile across its border; unrelated layer 0 windows do not.
        let tilePlace = CGRect(x: 1800, y: 1150, width: 1000, height: 800)
        let edgeIMK = CGRect(x: 2750, y: 1300, width: 260, height: 320)
        ok(
            "holdsPointer holds pointer inside tile while an active IMK overlay intersects the tile",
            holdsPointer([], CGPoint(x: 2850, y: 1400), place: tilePlace, overlayFrames: [edgeIMK])
                && !holdsPointer(
                    [(CGRect(x: 2750, y: 1300, width: 260, height: 320), 0)],
                    CGPoint(x: 3100, y: 1400), place: tilePlace)
        )

        // 5. Header drag tightens lookTimer to 25 ms without changing idle/active popup cadences.
        ok(
            "lookTimerInterval polls at 25 ms during header drags and keeps idle cadence at 2 s",
            CanvasView.lookTimerInterval(
                inside: true, fastMenu: false, lookSoon: false, hasPopups: false, inputIdle: 0, hasHand: true,
                headerDrag: true) == 0.025
                && CanvasView.lookTimerInterval(
                    inside: true, fastMenu: false, lookSoon: false, hasPopups: false, inputIdle: 2.0, hasHand: true,
                    headerDrag: false) == 2.0
        )

        // 6. Latency bounds for Hand wake, handWatch, and synthetic click spacing.
        ok(
            "Hand active/deep-idle wake tiers, handWatch interval, and synthetic command-space tag match budget",
            Hand.activeRestInterval(idleFor: 0.5) <= 0.025
                && Hand.activeRestInterval(idleFor: 4.0) <= 0.05
                && Hand.activeRestInterval(idleFor: 10.0) <= 0.08
                && Hand.maxActiveRestInterval == 0.08
                && CanvasView.handWatchIntervalMs == 16
                && CanvasView.handWatchLeewayMs == 4 && syntheticCommandSpaceTag != 0)

        // 7. System text forwarding works while inside a tile when no Chukki text UI owns focus.
        ok(
            "canForwardSystemTextToTile allows inside=true when no Chukki text field is active",
            CanvasView.canForwardSystemTextToTile(
                text: "😀", inside: true, modalOpen: false, popoverOpen: false, renaming: false,
                tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false, hasTargetTile: true)
                && !CanvasView.canForwardSystemTextToTile(
                    text: "😀", inside: true, modalOpen: false, popoverOpen: false, renaming: true,
                    tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false, hasTargetTile: true)
        )

        // 8. Retained Working View: subset fillScreen on 4 of 5 tiles survives clearing selection
        // and focusing Tile 1; 4-finger tap returns to 4-tile Working View; second tap steps out to full 5-tile canvas;
        // pinch-out past 0.80x clears scope naturally.
        do {
            let wvWin = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: .borderless, backing: .buffered,
                defer: true)
            wvWin.isReleasedWhenClosed = false
            let wv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
            wv.wantsLayer = true
            wvWin.contentView = wv
            wv.places = [CGRect(x: 4000, y: 4000, width: 1440, height: 900)]
            wv.paintInk(Settings.shared.theme)
            let tiles5 = (0..<5).map { i -> Tile in
                let t = wv.add(
                    id: CGWindowID(9940 + i), window: nil2(), size: CGSize(width: 900, height: 600),
                    centre: CGPoint(x: CGFloat(i) * 1400, y: 0), appearing: false)
                t.staged = true
                t.number = i + 1
                wv.name(t)
                return t
            }
            wv.choose(Set(tiles5.prefix(4).map(\.id)))
            wv.fillScreen()
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            let scopeCam = wv.activeWorkingScope?.camera
            let scopeActivated =
                wv.activeWorkingScope != nil && scopeCam != nil
                && wv.workingScopeContains(tiles5[0].id) && !wv.workingScopeContains(tiles5[4].id)
            // Clearing selection preserves activeWorkingScope and shows the quiet 26 pt breadcrumb chip.
            wv.choose([])
            let survivedDeselect = wv.activeWorkingScope != nil && wv.workingScopeChipView != nil
            // Focusing Tile 1 preserves activeWorkingScope.
            wv.jump(to: tiles5[0])
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            let survivedFocus = wv.activeWorkingScope != nil
            // 4-finger tap (toggleFocusOverview) toggles Focus <-> 4-tile Working View indefinitely without clearing scope.
            wv.toggleFocusOverview()
            let firstTapToScope =
                scopeCam.map { (wv.fly?.to ?? wv.cam).near($0) } == true && wv.activeWorkingScope != nil
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            wv.hover(nil)
            wv.toggleFocusOverview()
            let secondTap4ReentersFocus =
                (wv.fly?.to ?? wv.cam).near(wv.tileView(tiles5[0])) && wv.activeWorkingScope != nil
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            wv.toggleFocusOverview()
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            // Explicit All Windows (`performOverview` while already at Working View) steps out to full 5-tile canvas and clears scope.
            wv.performOverview()
            let full5Cam = wv.allView()!
            let secondTapToAll =
                wv.activeWorkingScope == nil && wv.workingScopeChipView == nil
                && (wv.fly?.to ?? wv.cam).near(full5Cam)
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            // Re-activate subset Working View and verify pinching out past 0.80x scale releases scope naturally.
            wv.choose(Set(tiles5.prefix(4).map(\.id)))
            wv.fillScreen()
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            wv.choose([])
            let beforePinchScale = wv.activeWorkingScope?.camera.scale ?? 1
            wv.steer(CACurrentMediaTime()) { $0.scale = beforePinchScale * 0.72 }
            let pinchClearedScope = wv.activeWorkingScope == nil

            // Opening a modal closes Wipe Compare, then Escape closes the modal; Cmd -
            // releases WorkingScope,
            // and Escape exits activeWorkingScope cleanly.
            wv.choose(Set(tiles5.prefix(4).map(\.id)))
            wv.fillScreen()
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            wv.choose([])
            wv.zoom(by: 0.5)
            let cmdMinusClearedScope = wv.activeWorkingScope == nil
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            wv.choose(Set(tiles5.prefix(4).map(\.id)))
            wv.fillScreen()
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            wv.choose([])
            let escKey = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: wvWin.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape))!
            wv.keyDown(with: escKey)
            let escClearedWorkingScope = wv.activeWorkingScope == nil
            if let target = wv.fly?.to {
                wv.fly = nil
                wv.cam = target
                wv.apply()
            }
            // A modal never sits over Wipe Compare: openModal closes the comparison first, so the Escape that follows
            // closes the modal and nothing is left behind it to catch a second Escape by surprise.
            wv.startWipeCompare(left: tiles5[0], right: tiles5[1])
            let wipeWasOpen = wv.wipeCompareOverlay != nil
            wv.openShortcuts()
            let modalReplacedWipe = wipeWasOpen && wv.modal != nil && wv.wipeCompareOverlay == nil
            wv.keyDown(with: escKey)
            let escClosedModal = wv.modal == nil && wv.wipeCompareOverlay == nil
            wvWin.contentView = nil
            wvWin.close()
            ok(
                "Retained Working View survives deselect/focus, 4-finger tap toggles Focus <-> Working View without resetting, explicit All Windows exits to full canvas, and 0.80x pinch-out clears",
                scopeActivated && survivedDeselect && survivedFocus && firstTapToScope && secondTap4ReentersFocus
                    && secondTapToAll && pinchClearedScope)
            ok(
                "Interactions P1-6 & WorkingScope keyboard exits: a modal opened over Wipe Compare closes it first and Escape then closes the modal, Cmd - releases WorkingScope, and Escape exits WorkingScope",
                cmdMinusClearedScope && escClearedWorkingScope && modalReplacedWipe && escClosedModal)
        }
        // Sleep/wake touch recovery: locked didWake still restarts MTDevice handles, ghost screensDidWake does not,
        // plain unlock ensures alive, and exiting Split Focus via toggleFocusOverview returns cleanly.
        do {
            var events: [String] = []
            touchRecoveryHookForTesting = { events.append($0) }
            let savedAway = testAway
            let savedGate = DisplayGate.lastChange
            defer {
                touchRecoveryHookForTesting = nil
                testAway = savedAway
                DisplayGate.lastChange = savedGate
            }
            let rv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
            rv.wantsLayer = true
            rv.wakePending = true
            rv.isScreenLocked = true
            rv.systemAsleep = true
            testAway = true
            _ = rv.syncVisibilityState()
            let touchBlockedWhileAsleep = !isCanvasTouchActive()
            // Ghost screensDidWake while locked must NOT restart touch devices.
            rv.handleSystemWakeNotification(Notification(name: NSWorkspace.screensDidWakeNotification))
            let ghostIgnored = events.isEmpty && rv.systemAsleep
            // Real didWake while still locked MUST restart touch devices before returning early.
            rv.handleSystemWakeNotification(Notification(name: NSWorkspace.didWakeNotification))
            let lockedWakeRestarted = events == ["restart:wake"] && !rv.systemAsleep
            // Unlock must verify touch devices are alive.
            testAway = false
            rv.handleSystemWakeNotification(Notification(name: .init("com.apple.screenIsUnlocked")))
            let unlockEnsured = events.contains("ensure:com.apple.screenIsUnlocked") && isCanvasTouchActive()
            // toggleFocusOverview exiting Split Focus clears splitPair/splitSeam and flies back to pre-split camera.
            let sl = rv.add(
                id: 97001, window: nil2(), size: CGSize(width: 900, height: 700), centre: CGPoint(x: 0, y: 0),
                appearing: false)
            let sr = rv.add(
                id: 97002, window: nil2(), size: CGSize(width: 900, height: 700), centre: CGPoint(x: 920, y: 0),
                appearing: false)
            sl.staged = true
            sr.staged = true
            let sp = SplitPair(
                left: sl.id, right: sr.id, leftWas: sl.size, rightWas: sr.size, leftZoom: 1, rightZoom: 1, ratio: .even)
            rv.piles = [sp.pile]
            rv.splits = [sp]
            rv.layPiles()
            rv.dressStrips()
            rv.splitPair = sp
            let preSplit = Camera(scale: 0.45, offset: CGPoint(x: 120, y: 80))
            rv.splitState.from = preSplit
            rv.splitState.mid = CGPoint(x: 900, y: 0)
            rv.splitState.zoom = 1
            rv.layoutSplitPair(sp, animated: false)
            rv.toggleFocusOverview()
            let splitExitOK =
                rv.splitPair == nil && rv.splitSeam == nil
                && (rv.fly?.to ?? rv.cam).near(preSplit)
                && CanvasView.shouldDeferOverviewActivation(flying: true)
            // Also verify `hold` didSet uses unified touch gate (blocked while locked even if inside a tile).
            rv.isScreenLocked = true
            rv.hold = .inside(sl)
            let insideRespectsLock = !isCanvasTouchActive()
            rv.hold = .free
            rv.isScreenLocked = false
            ok(
                "MTDevice sleep/wake recovery restarts on locked didWake, skips ghost wake, ensures on unlock, enforces lock gate on inside, and exits Split Focus via 4-finger tap",
                touchBlockedWhileAsleep && ghostIgnored && lockedWakeRestarted && unlockEnsured
                    && splitExitOK && insideRespectsLock)
        }
    }
}
