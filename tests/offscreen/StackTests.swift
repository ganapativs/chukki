// The stacks, off the screen: real mouse events on a canvas with no window, no hidden display and no Chrome.
// tests/offscreen.sh builds and runs it; it is never part of the app.
import AppKit
import Carbon.HIToolbox

func renderStacks() {
    let dir = ProcessInfo.processInfo.environment["STACK_OUT"]!
    func page(_ i: Int, _ s: CGSize) -> CGImage {
        let w = Int(s.width)
        let h = Int(s.height)
        let c = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let dark = i % 3 == 1
        let hue = CGFloat(i * 37 % 100) / 100
        c.setFillColor(NSColor(white: dark ? 0.06 : 0.98, alpha: 1).cgColor)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(NSColor(hue: hue, saturation: 0.5, brightness: 0.35, alpha: 1).cgColor)
        c.fill(CGRect(x: 0, y: h - 74, width: w, height: 74))
        c.setFillColor(NSColor(hue: hue, saturation: 0.7, brightness: 0.8, alpha: 1).cgColor)
        c.fill(CGRect(x: 60, y: h - 74 - h / 3, width: w - 120, height: h / 3 - 40))
        c.setFillColor(NSColor(white: dark ? 0.6 : 0.25, alpha: 1).cgColor)
        var y = h - h / 3 - 150
        while y > 40 {
            c.fill(CGRect(x: 60, y: y, width: (w - 120) * (60 + (y * 7) % 40) / 100, height: 12))
            y -= 34
        }
        return c.makeImage()!
    }
    let kinds = [
        CGSize(width: 1680, height: 1050), CGSize(width: 1500, height: 980), CGSize(width: 1280, height: 800),
        CGSize(width: 820, height: 1050), CGSize(width: 390, height: 844),
    ]
    func scene(
        _ name: String, _ theme: String, stack n: Int, others m: Int, mixed: Bool = true,
        _ act: (CanvasView, [Tile], [Tile]) -> Void
    ) {
        UserDefaults.standard.setVolatileDomain(["theme": theme], forName: UserDefaults.argumentDomain)
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        let th = Settings.shared.theme
        v.ink = th.ink
        v.shadowRest = th.shadow
        v.tileEdge = th.edge
        v.stackMark = Chrome.mark(th.ink.withAlphaComponent(0.62), "square.stack", "")
        v.wantsLayer = true
        v.lens.bounds = v.bounds
        v.lens.position = CGPoint(x: v.bounds.midX, y: v.bounds.midY)
        var all: [Tile] = []
        for i in 0..<(n + m) {
            let s = mixed ? kinds[i * 3 % 5] : kinds[0]
            let t = v.add(
                id: CGWindowID(i + 1), window: nil2(), size: s,
                centre: CGPoint(x: CGFloat(i % 3) * 1900, y: -CGFloat(i / 3) * 1300), appearing: false)
            t.tabTitle = ["GitHub: infinitary-labs", "X", "Spotify", "Glance", "Docs", "Linear", "Figma"][i % 7]
            t.number = i + 1
            t.keyText.string = "\(i + 1)"
            t.layer.contents = page(i, s)
            t.layer.backgroundColor = nil
            t.staged = true
            all.append(t)
            v.name(t)
        }
        let cards = Array(all.prefix(n))
        let rest = Array(all.dropFirst(n))
        v.piles = [cards.map(\.id)]
        act(v, cards, rest)
        for t in all {
            v.name(t)
            v.layoutLabel(t)
        }
        let out = v.fan != nil
        if out {
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            for t in rest {
                t.layer.opacity = 0
                t.strip.opacity = 0
                t.shadow.opacity = 0
            }
        }
        v.world.transform = CATransform3DMakeScale(v.cam.scale, v.cam.scale, 1)
        v.world.position = v.cam.offset
        func quiet(_ l: CALayer) {
            l.removeAllAnimations()
            l.sublayers?.forEach(quiet)
        }
        quiet(v.world)
        let c = CGContext(
            data: nil, width: 1728, height: 1117, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(th.base.cgColor)
        c.fill(CGRect(x: 0, y: 0, width: 1728, height: 1117))
        let host = CALayer()
        host.frame = v.bounds
        v.world.removeFromSuperlayer()
        host.addSublayer(v.world)
        host.render(in: c)
        c.setFillColor(NSColor(white: 0.5, alpha: 0.5).cgColor)
        c.fill(CGRect(x: 600, y: 16, width: 528, height: 36))  // where the toolbar lies
        try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(
            to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        let f = all.filter { !v.isUnder($0) }.map {
            "\($0.id):\(Int(v.cam.toView($0.layer.frame).minX)),\(Int(v.cam.toView($0.layer.frame).minY)) \(Int(v.cam.toView($0.layer.frame).width))x\(Int(v.cam.toView($0.layer.frame).height))"
        }
        print(name, "scale", v.cam.scale, f.joined(separator: " | "))
        if out {
            v.settled = true
            v.refan()
            print("  at rest nothing moves:", v.settled)
            let gone = cards.last!
            v.tiles[gone.id] = nil
            v.fitted[gone.id] = nil
            v.refan()
            print("  one card closed, the rest make room:", !v.settled || n == 2, "fan", v.fan?.pile.count ?? 0)
            v.settled = true
            v.refan()
            print("  and rest again:", v.settled)
        }
        if out, v.fan != nil {
            let z = v.zooms()
            v.gather(follow: false)
            print(
                "  closed again, own scales kept:", v.zooms() == z, "top at its place:", v.piles.first ?? [],
                cards.map { Int($0.zoom * 1000) })
        }
    }
    do {  // A quit brings every window back, also one that the app only ever saw on the hidden display.
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        v.wantsLayer = true
        for i in 1...3 {
            let t = v.add(
                id: CGWindowID(i), window: nil2(), size: CGSize(width: 900, height: 700), centre: .zero,
                appearing: false)
            t.ax = AXUIElementCreateApplication(getpid())
            t.staged = i < 3
        }
        let screen = CGDisplayBounds(CGMainDisplayID())
        let back = v.wayBack
        let ok = Set(back.map(\.id)) == ["1", "2"] && back.allSatisfy { screen.contains($0.to) && !$0.minimized }
        print(ok ? "PASS" : "FAIL", "a quit brings back each window that has no home kept: \(back.map(\.to))")
    }
    do {  // A start shows each window where and as big as it was.
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        v.wantsLayer = true
        let was: [String: [Double]] = [
            "1": [7401, 3676, 1, 0.319, 1704, 1041], "2": [7969, 3676, 2, 0.319, 1704, 1041],
            "3": [7254, 3247, 3, 0.5, 500, 844],
        ]
        v.savedPlaces = was
        v.tileTitles = ["1": "a", "2": "b", "3": "c"]
        v.showSaved()
        for t in v.loaders {
            let p = was[String(t.expect)]!
            let f = t.layer.frame
            let face = t.says!.superlayer!
            let ok =
                abs(f.midX - p[0]) <= 1 && abs(f.midY - p[1]) <= 1 && abs(f.width - p[3] * p[4]) <= 1
                && abs(f.height - p[3] * p[5]) <= 1 && abs(face.frame.width - f.width) <= 1
                && abs(face.bounds.width - p[4]) <= 2
            print(
                ok ? "PASS" : "FAIL",
                "a start keeps the place and size of window \(t.expect): \(f), face \(face.frame.size) drawn at \(face.bounds.size)"
            )
        }
        print(v.loaders.count == 3 ? "PASS" : "FAIL", "a start shows all 3 windows")
        // Quit inside a window that is small on the canvas: the view was nearer than a start takes, and the start showed
        // an empty part of the canvas until the live windows came.
        let kept = UserDefaults.standard.array(forKey: "view")
        let inSight = { v.loaders.filter { v.bounds.contains(v.cam.toView($0.layer.frame)) }.count }
        for (view, why) in [
            ([1.516, -6252, -1738], "quit inside a window"), ([0.5, 90000, 90000], "a view of nothing"),
        ] as [([Double], String)] {
            UserDefaults.standard.set(view, forKey: "view")
            v.cam = Camera()
            v.launchView()
            print(inSight() == 3 ? "PASS" : "FAIL", "\(why): a start shows all windows, \(inSight()) of 3 in view")
        }
        v.setFrameSize(CGSize(width: 1512, height: 900))
        print(inSight() == 3 ? "PASS" : "FAIL", "and still when the canvas gets its full size")
        v.setFrameSize(CGSize(width: 1728, height: 1117))
        UserDefaults.standard.set([0.3, -2000, -800], forKey: "view")
        v.launchView()
        print(
            v.cam.scale == 0.3 && v.cam.offset == CGPoint(x: -2000, y: -800) ? "PASS" : "FAIL",
            "a view you left that shows a window comes back as it was")
        UserDefaults.standard.set(kept, forKey: "view")
        // A start behind the lock screen: nothing is given up before you unlock.
        let real = screenLocked
        screenLocked = { true }
        v.savedAt = Date().addingTimeInterval(-600)
        print(v.launchWaiting().count == 3 ? "PASS" : "FAIL", "10 minutes locked: the 3 places are still kept")
        var gaveUp = false
        v.whileWaiting(0.05, v.loaders[0]) { gaveUp = true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        print(!gaveUp ? "PASS" : "FAIL", "locked: a placeholder goes on waiting")
        screenLocked = { false }
        print(v.launchWaiting().count == 3 ? "PASS" : "FAIL", "unlocked: the 60 s start now, the places are kept")
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        print(gaveUp ? "PASS" : "FAIL", "unlocked: the wait goes on to its end")
        v.savedAt = Date().addingTimeInterval(-61)
        print(v.launchWaiting().isEmpty ? "PASS" : "FAIL", "unlocked for 60 s: windows that did not come are forgotten")
        screenLocked = real
        Tile.quitting = true
        let t = v.add(id: 9, window: nil2(), size: CGSize(width: 1704, height: 1041), centre: .zero)
        t.staged = true
        v.chromeSized(9, CGSize(width: 1292, height: 1017))
        Tile.quitting = false
        print(t.size.width == 1704 ? "PASS" : "FAIL", "a quit does not change a tile's size")
    }
    // nothing may stay behind a closed window. Tiles are made, given every per-window state a run gives them,
    // closed through forget (the path of refresh and of a move out), and must all be freed.
    do {
        struct Ref {
            weak var tile: Tile?
            weak var layer: CALayer?
        }
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        v.wantsLayer = true
        v.lens.bounds = v.bounds
        let before = Tile.alive
        var refs: [Ref] = []
        var ids: [CGWindowID] = []
        autoreleasepool {
            for i in 0..<6 {
                let id = CGWindowID(500 + i)
                let s = kinds[i % 5]
                let t = v.add(
                    id: id, window: nil2(), size: s, centre: CGPoint(x: CGFloat(i) * 1900, y: 0), appearing: false)
                t.layer.contents = page(i, s)
                t.staged = true
                t.sizing = (CACurrentMediaTime(), page(i, s), s, nil)
                ids.append(id)
                refs.append(Ref(tile: t, layer: t.layer))
                v.fitted[id] = (1, 1)
                v.miniClosed.insert(id)
                v.closeWatched.insert(id)
            }
            v.piles = [Array(ids.prefix(3))]
            let t0 = v.tiles[ids[0]]!
            let t1 = v.tiles[ids[1]]!
            let t2 = v.tiles[ids[2]]!
            v.hovered = t0
            v.picked = t0
            v.target = t1
            v.directTile = t2
            v.hold = holdStep(v.hold, .paused(t1, nil))
            for id in ids { v.forget(v.tiles[id]!) }
        }
        // the fade, then the completion block that lets go of the layers
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let held = refs.filter { $0.tile != nil }.count
        let layers = refs.filter { $0.layer != nil }.count
        print(
            held == 0 ? "PASS" : "FAIL",
            "closed windows are freed: \(held) of 6 tiles still held, Tile.alive \(Tile.alive - before) more than before"
        )
        print(layers == 0 ? "PASS" : "FAIL", "closed windows' layers are freed: \(layers) of 6 still held")
        print(
            v.tiles.isEmpty && v.fitted.isEmpty && v.miniClosed.isEmpty && v.closeWatched.isEmpty && v.directTile == nil
                && v.away == nil ? "PASS" : "FAIL",
            "closed windows leave no per-window state: tiles \(v.tiles.count) fitted \(v.fitted.count) miniClosed \(v.miniClosed.count) closeWatched \(v.closeWatched.count) direct \(v.directTile != nil) away \(v.away != nil)"
        )
    }
    // the covers that wait at alpha 0 hold backing store in the window server: all but 2 are closed once the
    // view rests
    do {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        v.wantsLayer = true
        let pool = (0..<6).map { _ in
            NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .borderless, backing: .buffered,
                defer: true)
        }
        pool.forEach { $0.isReleasedWhenClosed = false }
        v.lidPool = pool
        v.lastMove = CACurrentMediaTime()
        v.trimLids()
        print(
            v.lidPool.count == 6 && v.lidTrim ? "PASS" : "FAIL",
            "covers stay while the view moved less than 10 s ago, and a trim is armed: \(v.lidPool.count), armed \(v.lidTrim)"
        )
        v.lastMove = 0
        v.trimLids()
        print(
            v.lidPool.count == 2 && !v.lidTrim ? "PASS" : "FAIL",
            "at rest all but 2 waiting covers are closed: \(v.lidPool.count) left, armed \(v.lidTrim)")
    }
    do {  // a memory warning lets go of the covers; a Settings window that closed is freed with its 5 panes
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        v.wantsLayer = true
        v.lidPool = (0..<4).map { _ in
            NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .borderless, backing: .buffered,
                defer: true)
        }
        v.lidPool.forEach { $0.isReleasedWhenClosed = false }
        // Clear the 30 s memory-pressure cooldown after verifying relieve() so later test groups
        // (e.g. ONLY=Stacks,Perf) never inherit simulated memory pressure.
        defer { SystemPressure.resetForTesting() }
        v.relieve()
        print(
            v.lidPool.isEmpty && SystemPressure.isActive(thermal: .nominal) ? "PASS" : "FAIL",
            "a memory warning closes the waiting covers and arms SystemPressure: \(v.lidPool.count) left")
        weak var gone: NSWindow?
        autoreleasepool {
            let w = SettingsWindow.make()
            SettingsWindow.window = w
            gone = w
            SettingsWindow.release()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        print(
            SettingsWindow.window == nil && SettingsWindow.closeToken == nil && gone == nil ? "PASS" : "FAIL",
            "a Settings window that is not shown is freed with its panes: window \(SettingsWindow.window != nil ? "kept" : "dropped"), \(gone != nil ? "still alive" : "freed")"
        )
    }
    do {  // which stored tile references outlive a close (one tile for each)
        struct Ref { weak var tile: Tile? }
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        v.wantsLayer = true
        v.lens.bounds = v.bounds
        var refs: [(String, Ref)] = []
        let sets: [(String, (CanvasView, Tile) -> Void)] = [
            ("mapTile", { $0.mapTile = $1 }), ("outHover", { $0.outHover = $1 }), ("markDown", { $0.markDown = $1 }),
            ("haloed", { $0.haloed = $1 }), ("openerOn", { $0.openerOn = $1 }), ("openerDown", { $0.openerDown = $1 }),
            ("peeked", { $0.peeked = $1 }), ("peekFor", { $0.peekFor = $1 }),
            ("headerClicked", { $0.headerClicked = $1 }), ("spillOf", { $0.spillOf = $1 }),
            ("dragTile", { $0.dragTile = $1 }), ("focus", { $0.focus = $1 }),
            ("hold.inside", { $0.hold = holdStep($0.hold, .enter($1)) }),
        ]
        autoreleasepool {
            for (i, (name, set)) in sets.enumerated() {
                let id = CGWindowID(600 + i)
                let s = kinds[i % 5]
                let t = v.add(
                    id: id, window: nil2(), size: s, centre: CGPoint(x: CGFloat(i) * 1900, y: 0), appearing: false)
                t.layer.contents = page(i, s)
                t.sizing = (0, page(i, s), s, nil)
                t.staged = true
                set(v, t)
                refs.append((name, Ref(tile: t)))
                v.forget(t)
                if v.focus === t { v.focus = nil }
                if v.hold.inside === t { v.hold = holdStep(v.hold, .gone(t)) }
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let husks = refs.compactMap { $0.1.tile }
        let full = husks.filter {
            $0.layer.contents != nil || $0.strip.contents != nil || $0.sizing != nil || $0.art != nil
        }
        print(
            full.isEmpty ? "PASS" : "FAIL",
            "a closed window that a press or a hover still names is an empty husk, with no picture: \(husks.count) held, \(full.count) with a picture"
        )
    }
    let rest: (CanvasView) -> Void = { v in
        v.fly.map { v.cam = $0.to }
        v.fly = nil
    }
    scene("review", "Graphite", stack: 3, others: 3) { v, c, r in
        for t in c { v.setSize(t, size: CGSize(width: 1680, height: 1050), zoom: 1) }
        v.layPiles()
        print("review: laid, off", v.pilesOff)
        v.setSize(c[0], size: CGSize(width: 1280, height: 800))
        print("review: top resized, off", v.pilesOff, "(want true)")
        v.layPiles()
        print("review: under", c[1].layer.bounds.size, "top", c[0].layer.bounds.size, "off", v.pilesOff, "(want false)")
        let was = v.cam.scale
        for z in [0.06, 0.4, 1.41, 2, 4] as [CGFloat] {
            v.cam.scale = z
            v.layPiles()
            if v.pilesOff { print("review: never rests at", z) }
        }
        v.cam.scale = was
        v.layPiles()
        v.ring.removeAllAnimations()
        v.fanOut(c[0])
        rest(v)
        let h = v.fan!.home
        print(
            "review: open, outside windows reachable", v.reachable.filter { !v.fanned($0.id) }.count, "cards",
            v.reachable.count, "near home", v.cam.near(h), "faults", v.stackFaults())
        let o = v.tiles.values.filter { !v.fanned($0.id) }
        print(
            "review: outside hits",
            o.filter { t in
                {
                    let q = v.cam.toView(t.layer.frame)
                    return v.tile(at: CGPoint(x: q.midX, y: q.midY)) === t
                }()
            }.count, "shots", v.stacked.filter { !v.fanned($0.id) }.count)
    }
    for n in [2, 3, 5] {
        for mixed in [true, false] {
            scene("hand\(n)\(mixed)", "Graphite", stack: n, others: 3, mixed: mixed) { v, c, r in
                for t in c { v.name(t) }
                v.layPiles()
                v.cam = v.allView()!
                v.fly = nil
                func all() {
                    v.layPiles()
                    v.dressStrips()
                    v.showOpeners(CGPoint(x: 1724, y: 560))
                }
                all()
                func ev(_ k: NSEvent.EventType, _ p: CGPoint, _ f: NSEvent.ModifierFlags = []) -> NSEvent {
                    NSEvent.mouseEvent(
                        with: k, location: p, modifierFlags: f, timestamp: 0, windowNumber: 0, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "hand", n, mixed ? "mixed" : "same", s) }
                let top = v.pile(c[0])!.first!
                let far = CGPoint(x: 1724, y: 560)
                let home = v.cam
                let own = v.zooms()
                func mid(_ t: Tile) -> CGPoint {
                    let q = v.cam.toView(t.layer.frame)
                    return CGPoint(x: q.midX, y: q.midY)
                }
                func grip() -> CGPoint {
                    let q = v.openerRect(top)!
                    return CGPoint(x: q.midX, y: q.minY + 5)
                }
                func wide() -> CGFloat { top.opener!.isHidden ? 0 : top.opener!.bounds.width }
                v.mouseMoved(with: ev(.mouseMoved, far))
                ok("handle shows at rest, \(wide()) wide", wide() >= 30)
                v.mouseMoved(with: ev(.mouseMoved, mid(top)))
                ok("handle hides over the page", wide() == 0)
                v.mouseMoved(with: ev(.mouseMoved, far))
                ok("handle comes back", wide() >= 30)
                v.mouseMoved(with: ev(.mouseMoved, grip()))
                ok("handle says what it does, \(wide()) wide", wide() >= 80 && v.openerOn === top)
                v.mouseDown(with: ev(.leftMouseDown, grip()))
                v.mouseUp(with: ev(.leftMouseUp, grip()))
                ok("a press on the handle opens the stack", v.fan?.pile.count == n)
                rest(v)
                all()
                ok("cards apart and in the view, faults \(v.stackFaults())", v.stackFaults() == 0)
                for t in v.fan!.pile.compactMap({ v.tiles[$0] }) {
                    v.mouseMoved(with: ev(.mouseMoved, mid(t)))
                    ok("card \(t.id) takes the pointer", v.hovered === t)
                    v.mouseDown(with: ev(.leftMouseDown, mid(t)))
                    ok("card \(t.id) takes the press", v.dragTile === t && v.fan != nil)
                    v.dragTile = nil
                }
                v.mouseDown(with: ev(.leftMouseDown, CGPoint(x: 4, y: 1000)))
                v.mouseUp(with: ev(.leftMouseUp, CGPoint(x: 4, y: 1000)))
                ok("a press outside closes it", v.fan == nil)
                rest(v)
                all()
                ok("every size is as it was", v.zooms() == own)
                ok(
                    "the view is as it was: \(home.scale) \(home.offset) now \(v.cam.scale) \(v.cam.offset)",
                    abs(v.cam.scale - home.scale) < 1e-6 && abs(v.cam.offset.x - home.offset.x) < 1
                        && abs(v.cam.offset.y - home.offset.y) < 1)
                // The stack low in the view, its bottom edge under the bar: the stack handle must
                // not hide behind the toolbar.
                do {
                    let bar = NSView(frame: CGRect(x: 16, y: 16, width: 1696, height: 36))
                    let was = v.cam
                    let f = v.cam.toView(top.layer.frame)
                    v.addSubview(bar)
                    v.toolbar = bar
                    for low in [60, 34, 10, -20] as [CGFloat] {
                        v.cam = was
                        v.cam.offset.y += low - f.minY
                        v.layoutLabel(top)
                        v.dressStrips()
                        v.showOpeners(far)
                        let o = v.openerRect(top)!
                        let drawn = v.cam.toView(top.layer.frame).maxY + top.opener!.position.y
                        ok(
                            "handle clear of the bar with the edge at \(Int(low)): \(Int(o.minY))",
                            o.minY >= bar.frame.maxY && abs(drawn - o.midY) < 1 && !top.opener!.isHidden)
                    }
                    v.mouseMoved(with: ev(.mouseMoved, grip()))
                    v.mouseDown(with: ev(.leftMouseDown, grip()))
                    v.mouseUp(with: ev(.leftMouseUp, grip()))
                    ok("and it opens the stack from there", v.fan?.pile.count == n)
                    rest(v)
                    v.gather()
                    rest(v)
                    bar.removeFromSuperview()
                    v.toolbar = nil
                    v.cam = was
                    v.fly = nil
                    all()
                }
                let b = top.badge!
                let q = v.cam.toView(top.layer.frame)
                let at = CGPoint(x: q.minX + b.frame.midX, y: q.maxY + CanvasView.header / 2)
                v.mouseDown(with: ev(.leftMouseDown, at))
                v.mouseUp(with: ev(.leftMouseUp, at))
                ok("a press on the count opens it", v.fan?.pile.count == n)
                rest(v)
                v.gather()
                rest(v)
                all()
                let name = CGPoint(x: q.minX + top.label.frame.minX + 12, y: at.y)
                v.mouseDown(with: ev(.leftMouseDown, name, .option))
                for i in 1...8 {
                    v.mouseDragged(
                        with: ev(
                            .leftMouseDragged, CGPoint(x: name.x + CGFloat(i) * 60, y: name.y - CGFloat(i) * 20),
                            .option))
                }
                v.mouseUp(with: ev(.leftMouseUp, CGPoint(x: name.x + 480, y: name.y - 160), .option))
                ok(
                    "an Option-drag takes the top card out: piles \(v.piles), at the drop \(r.filter { v.cam.toView($0.layer.frame).insetBy(dx: -30, dy: -30).contains(CGPoint(x: name.x + 480, y: name.y - 160)) }.map(\.id)), top \(v.cam.toView(top.layer.frame).size)",
                    v.pile(top) == nil && (v.piles.first?.count ?? 0) == (n > 2 ? n - 1 : 0))
            }
        }
    }
    renderClickFocus()
    renderHoverAnyZoom()
    renderPickedStack()
    renderKeysPointed()
    renderSameZoom()
    renderUndo()
    renderHalftoneClick()
    renderColours()
    renderPlainScreen()
    renderBigScreen()
    renderStill()
    renderLayoutAndDisplayFixes()
}

/// Settings > Canvas > "A click opens the window in focus": off, all stays as it was; on, a click on a window, its
/// title or its edge opens it in focus. The click inside a live page needs a real pointer on a hidden display, so
/// it is not tested here.
func renderClickFocus() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "click-focus", s) }
    func ev(_ k: NSEvent.EventType, _ p: CGPoint, _ f: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(
            with: k, location: p, modifierFlags: f, timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1)!
    }
    for on in [false, true] {
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Graphite", "clickFocus": on], forName: UserDefaults.argumentDomain)
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        v.wantsLayer = true
        v.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1117)]
        let t = (1...2).map { i in
            let t = v.add(
                id: CGWindowID(i), window: nil2(), size: CGSize(width: 1400, height: 900),
                centre: CGPoint(x: CGFloat(i) * 1900, y: 0), appearing: false)
            t.tabTitle = "Window \(i)"
            t.staged = true
            v.name(t)
            return t
        }
        let far = v.allView()!
        func reset() {
            v.endFull()
            v.fly = nil
            v.focus = nil
            v.headerClicked = nil
            v.cam = far
            v.choose([])
            v.dressStrips()
            for x in t { v.layoutLabel(x) }
        }
        func click(_ p: CGPoint, _ f: NSEvent.ModifierFlags = []) {
            v.mouseDown(with: ev(.leftMouseDown, p, f))
            v.mouseUp(with: ev(.leftMouseUp, p, f))
        }
        func title(_ x: Tile) -> CGPoint {
            let q = v.cam.toView(x.layer.frame)
            return CGPoint(x: q.minX + x.label.frame.minX + 12, y: q.maxY + CanvasView.header / 2)
        }
        func mid(_ x: Tile) -> CGPoint {
            let q = v.cam.toView(x.layer.frame)
            return CGPoint(x: q.midX, y: q.midY)
        }
        reset()
        ok("the test starts zoomed out: \(Int(far.scale * 100))%", far.scale < 0.6 && v.full == nil)
        click(title(t[0]))
        ok(
            "\(on ? "on" : "off"): a click on the title \(on ? "opens it in focus" : "goes to it, no focus")",
            (v.full?.id == t[0].id) == on && v.fly != nil)
        reset()
        t[1].paused = .stale
        click(mid(t[1]))
        ok(
            "\(on ? "on" : "off"): a click on a window that stands still wakes it\(on ? " and opens it in focus" : ", no focus")",
            (v.full?.id == t[1].id) == on)
        t[1].paused = nil
        reset()
        ok(
            "\(on ? "on" : "off"): after a click in a page: focus \(on)",
            v.clickFocus(t[0]) == on && (v.full?.id == t[0].id) == on)
        reset()
        t[0].staged = false
        click(title(t[0]))
        ok(
            "\(on ? "on" : "off"): a window that is not ready yet: the click goes to it as ever, no message",
            v.full == nil && v.fly != nil && v.toast == nil)
        t[0].staged = true
        reset()
        if on {
            v.clickFocus(t[0])
            ok("in focus already: a click is only the page's", !v.clickFocus(t[0]) && v.full?.id == t[0].id)
        }
        reset()
        click(mid(t[0]), .command)
        ok("\(on ? "on" : "off"): Command-click still selects", v.full == nil && v.picks.map(\.id) == [t[0].id])
        reset()
        let a = title(t[0])
        v.mouseDown(with: ev(.leftMouseDown, a))
        for i in 1...6 { v.mouseDragged(with: ev(.leftMouseDragged, CGPoint(x: a.x + CGFloat(i) * 20, y: a.y))) }
        v.mouseUp(with: ev(.leftMouseUp, CGPoint(x: a.x + 120, y: a.y)))
        ok("\(on ? "on" : "off"): a drag of the title moves the window, no focus", v.full == nil)
        reset()
        click(CGPoint(x: 6, y: 1100))
        ok("\(on ? "on" : "off"): a click on the empty canvas opens nothing", v.full == nil)
        reset()
    }
}

/// After Magic Fit no window could be hovered and the four-finger tap went to all windows. Magic Fit makes the
/// windows small and leaves the view at 100%: what counts is how big the window looks, not the view's zoom.
func renderHoverAnyZoom() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "hover", s) }
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    v.piles = []  // none from the tests before
    let t = (1...6).map { i in
        let t = v.add(
            id: CGWindowID(i), window: nil2(),
            size: i == 4 ? CGSize(width: 620, height: 1041) : CGSize(width: 1704, height: 1041),
            centre: CGPoint(x: CGFloat(i) * 1900, y: 0), appearing: false)
        t.tabTitle = "Window \(i)"
        t.staged = true
        v.name(t)
        return t
    }
    func mid(_ x: Tile) -> CGPoint {
        let q = v.cam.toView(x.layer.frame)
        return CGPoint(x: q.midX, y: q.midY)
    }
    func each(_ what: String) {
        for x in t {
            let p = mid(x)
            guard v.bounds.contains(p) else { continue }
            v.hover(nil)
            v.hover(at: p)
            ok(
                "\(what), view at \(Int(v.cam.scale * 100))%: window \(x.id) is hovered, and a tap would go to it",
                v.hovered === x && v.pointed() === x)
        }
    }
    v.arrange(.fill)
    if let f = v.fly {
        v.cam = f.to
        v.fly = nil
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.8))
    ok(
        "Magic Fit leaves the view at \(Int(v.cam.scale * 100))% with small windows: \(t.map { Int($0.zoom * 100) })",
        v.cam.scale >= 0.9 && t.allSatisfy { $0.zoom < 0.9 })
    each("after Magic Fit")
    v.hover(nil)
    v.hover(at: mid(t[1]))
    v.fitFocus()
    ok("going there flies to that window, until it fills the view", v.fly?.to == v.tileView(t[1]))
    v.cam = v.tileView(t[1])
    v.fly = nil
    v.hover(nil)
    v.hover(at: CGPoint(x: 864, y: 500))
    ok("a window that fills the view has no hover: the tap goes to all windows", v.pointed() == nil && v.hovered == nil)
    v.cam = v.allView()!
    each("all windows")
    // The same with stacks: closed, then open, at the view Magic Fit leaves.
    func land() {
        if let f = v.fly {
            v.cam = f.to
            v.fly = nil
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    }
    for piles in [[[1, 2]], [[1, 2, 3, 4]], [[1, 2], [3, 4, 5, 6]]] as [[[CGWindowID]]] {
        if v.fan != nil { v.gather() }
        v.piles = piles
        v.settlePiles()
        v.arrange(.fill)
        land()
        for c in piles {
            let top = v.tiles[c[0]]!
            let at = mid(top)
            let word =
                "stack of \(c.count)\(piles.count > 1 ? " beside a stack" : "") after Magic Fit, view at \(Int(v.cam.scale * 100))%"
            v.hover(nil)
            v.hover(at: at)
            ok(
                "\(word), closed: its top card is hovered, and a tap would go to it",
                v.hovered === top && v.pointed() === top)
            v.fanOut(top)
            land()
            v.focus = v.tiles[c.last!]
            v.showPick(top)
            ok(
                "\(word), open: only the card that Return opens has a ring",
                v.pickRing.superlayer != nil && v.ring.isHidden)
            v.showPick(nil)
            ok("\(word), open: without a pick the ring is on the window you work in", !v.ring.isHidden)
            let home = v.cam
            for id in c {
                let x = v.tiles[id]!
                v.cam = home
                v.fly = nil
                v.hover(nil)
                v.hover(at: mid(x))
                let hit = v.hovered === x && v.pointed() === x && !v.isUnder(x)
                v.goPointed()
                ok(
                    "\(word), open: card \(id) is hovered, and a tap goes to it",
                    hit && v.fly?.to == v.tileView(x) && v.fan != nil)
            }
            v.fly = nil
            v.cam = home
            v.hover(nil)
            v.gather()
            land()
        }
    }
}

/// A key acts on the window you point at; from a menu or with none under the pointer, on the one with the keyboard.
func renderKeysPointed() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "keys", s) }
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    v.piles = []
    v.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1117)]
    let t = (1...6).map { i in
        let t = v.add(
            id: CGWindowID(i), window: nil2(), size: CGSize(width: 1400, height: 900),
            centre: CGPoint(x: CGFloat(i) * 1900, y: 0), appearing: false)
        t.staged = true
        v.name(t)
        return t
    }
    v.piles = [[3, 4], [5, 6]]
    func mid(_ x: Tile) -> CGPoint {
        let q = v.cam.toView(x.layer.frame)
        return CGPoint(x: q.midX, y: q.midY)
    }
    func rest() {
        v.fly = nil
        v.cam = v.allView()!
        v.hover(nil)
        v.focus = t[0]
    }
    rest()
    v.hover(at: mid(t[1]))
    v.goPointed()
    ok("with the pointer on another window it goes there, not to the old one", v.fly?.to == v.tileView(t[1]))
    rest()
    v.hover(nil)
    v.goPointed()
    ok("with none under the pointer it goes to no window", v.pointed() == nil && v.fly == nil)
    rest()
    v.fullBefore = t[0].id
    v.hover(at: mid(t[1]))
    v.goPointed()
    ok("after focus it opens the pointed window in focus", v.full?.id == t[1].id)
    v.endFull()
    v.fullBefore = nil
    rest()
    v.hover(at: mid(t[1]))
    v.hotNow = true
    ok("a key acts on the pointed window", v.aimed === t[1])
    v.hotNow = false
    ok("a menu picked with the mouse acts on the one with the keyboard", v.aimed === t[0])
    rest()
    v.focus = t[2]
    v.hover(at: mid(t[4]))
    v.hotNow = true
    ok("the stack key opens the pointed stack", v.keyPile().flatMap { v.pile($0)?.map(\.id) } == [5, 6])
    v.hover(nil)
    ok("and the keyboard's stack with none under the pointer", v.keyPile().flatMap { v.pile($0)?.map(\.id) } == [3, 4])
    v.hotNow = false
}

/// Magic Fit, into a window by a four-finger tap and out again: the zoom must stay the same (only a manual zoom
/// changes it). It once went from 100% to 60%.
func renderSameZoom() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "same zoom:", s) }
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    v.piles = []
    v.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1117)]
    let t = (1...6).map { i in
        let t = v.add(
            id: CGWindowID(i), window: nil2(), size: CGSize(width: 1400, height: 900),
            centre: CGPoint(x: CGFloat(i) * 1900, y: 0), appearing: false)
        t.staged = true
        v.name(t)
        return t
    }
    func land() {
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
    func seen() -> Bool {
        let r = v.allWindows()!.toView(v.allPlaces!)
        return r.minX >= -1 && r.minY >= -1 && r.maxX <= 1729 && r.maxY <= 1118
    }
    func hand(_ f: (inout Camera) -> Void) {
        v.steer(CACurrentMediaTime(), f)
        land()
    }
    v.arrange(.fill)
    land()
    let fit = v.cam
    ok("Magic Fit leaves the view at 100%", fit.scale == 1 && v.allWindows() == fit)
    v.jump(to: t[1])
    land()
    ok("into a window and out: the same view", v.cam == v.tileView(t[1]) && v.allWindows() == fit)
    v.jump(to: t[4])
    v.jump(to: t[2])
    land()
    ok("by way of two others, one left in flight: the same view", v.allWindows() == fit)
    t[5].closing = true
    ok("a window closed meanwhile: the same view", v.allWindows() == fit)
    t[5].closing = false
    v.glide(to: v.allWindows()!)
    land()
    ok("out there, the next way in starts afresh", v.cam == fit && v.lookout == nil)
    hand { $0.zoom(about: CGPoint(x: 864, y: 558), to: 0.45) }
    let mine = v.cam
    v.jump(to: t[0])
    land()
    ok("your own 45% is kept", abs(mine.scale - 0.45) < 0.001 && v.allWindows() == mine)
    v.glide(to: fit)
    land()
    hand { $0.offset.x -= 300 }
    v.jump(to: t[0])
    land()
    ok("a cut window moves the view, not the zoom", v.allWindows()!.scale == 1 && seen())
    v.glide(to: fit)
    land()
    hand { $0.zoom(about: CGPoint(x: 864, y: 558), to: 0.45) }
    v.jump(to: t[0])
    land()
    hand { $0.zoom(about: CGPoint(x: 864, y: 558), by: 0.5) }
    ok("a zoom by hand inside ends the old view", v.lookout == nil)
    v.arrange(.grid)
    land()
    let grid = v.cam
    v.jump(to: t[3])
    land()
    ok("Grid: the same view too", v.allWindows() == grid && grid.scale <= 1)
    v.arrange(.fill)
    land()
    v.jump(to: t[0])
    land()
    v.put(t[5], CGPoint(x: t[5].layer.position.x + 6000, y: 0))
    ok("windows that no longer fit: the zoom that shows all", v.allWindows()!.scale < 1 && seen())
    let one = CanvasView(frame: v.frame)
    one.wantsLayer = true
    one.piles = []
    one.places = v.places
    let o = one.add(id: 9, window: nil2(), size: CanvasView.workSize, centre: .zero, appearing: false)
    o.staged = true
    one.name(o)
    one.cam = one.tileView(o)
    ok(
        "one window near full: all windows still moves the view",
        one.allWindows().map { $0.scale <= 0.61 && !$0.near(one.cam) } == true)
    let far = one.allWindows()!
    one.cam = far
    one.jump(to: o)
    if let f = one.fly {
        one.cam = f.to
        one.fly = nil
    }
    ok("one window, in and out: the same view", one.cam == one.tileView(o) && one.allWindows() == far)
}

/// Two actions with no event between them, then the run loop's turn ends: this once raised "endUndoGrouping called
/// with no matching begin" and the app was gone.
func renderUndo() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "undo:", s) }
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    v.piles = []
    let w = NSWindow(contentRect: v.bounds, styleMask: .borderless, backing: .buffered, defer: true)
    w.isReleasedWhenClosed = false
    w.contentView = v
    let t = (1...4).map { i in
        let t = v.add(
            id: CGWindowID(i), window: nil2(), size: CGSize(width: 1400, height: 900),
            centre: CGPoint(x: CGFloat(i) * 1900, y: 0), appearing: false)
        v.name(t)
        return t
    }
    func at() -> [CGPoint] { t.map(\.layer.position) }
    func turn() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    let a = at()
    v.arrange(.grid)
    let b = at()
    v.arrange(.fill)
    let c = at()
    turn()
    ok("two actions in one event: the app still runs", a != b && b != c)
    w.undoManager!.undo()
    let one = at() == b
    w.undoManager!.undo()
    ok("each is one step back", one && at() == a && !w.undoManager!.canUndo)
    w.undoManager!.redo()
    w.undoManager!.redo()
    turn()
    ok("and one step forward", at() == c && !w.undoManager!.canRedo)
    w.contentView = nil
}

/// Every window in one stack and selected: the menu and the bar must offer Unstack, not a Stack that does nothing.
func renderPickedStack() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "selected stack:", s) }
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    v.piles = []
    let t = (1...4).map { i in
        let t = v.add(
            id: CGWindowID(i), window: nil2(), size: CGSize(width: 1400, height: 900),
            centre: CGPoint(x: CGFloat(i) * 1900, y: 0), appearing: false)
        v.name(t)
        return t
    }
    func lines(_ x: Tile) -> [String] { v.tileMenu(x).items.map(\.title) }
    func bar() -> [String] {
        v.pickBar.map { b in b.descendants.compactMap { ($0 as? Press)?.accessibilityLabel() } } ?? []
    }
    v.piles = [[1, 2, 3]]
    v.settlePiles()
    v.choose([1, 2, 3])
    ok(
        "the menu has Unstack and no Stack",
        lines(t[0]).contains(Copy.Strip.unstack) && !lines(t[0]).contains(Copy.Strip.stack))
    ok("the bar too", bar().contains(Copy.Strip.unstack) && !bar().contains(Copy.Strip.stack))
    v.choose([1, 2, 3, 4])
    ok(
        "with one more window it is Stack again",
        lines(t[0]).contains(Copy.Strip.stack) && !lines(t[0]).contains(Copy.Strip.unstack)
            && bar().contains(Copy.Strip.stack))
    v.choose([1, 2, 3])
    ok("the key and the menu bar mean the selected stack", v.keyPile() === t[0])
    v.stackPicks()
    ok("Stack by its key leaves it as it is", v.piles == [[1, 2, 3]] && v.chosen.count == 3)
    v.unstack(t[0])
    ok("Unstack takes it apart and ends the selection", v.piles.isEmpty && v.chosen.isEmpty)
}

/// A canvas with its background on, the picture made.
private func lit(_ d: [String: Any]) -> CanvasView {
    UserDefaults.standard.setVolatileDomain(d, forName: UserDefaults.argumentDomain)
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    v.makeBackground()
    v.applyTheme(animated: false)
    let end = Date().addingTimeInterval(3)
    while Settings.shared.theme.bitmap, v.picture == nil, Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    return v
}

/// One click is one circle, and nothing starts later.
func renderHalftoneClick() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "halftone", s) }
    let v = lit(["theme": "Halftone", "gridStyle": "Dots"])
    var n = 0
    func circles() -> [CALayer] { v.bg.sublayers!.filter { $0.mask != nil && $0 !== v.gridHost } }
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    // The argument domain wins over a written setting, so the test moves the light in that domain and tells the
    // canvas, as the observer does.
    func click(_ p: CGPoint) {
        UserDefaults.standard.setVolatileDomain(
            [
                "theme": "Halftone", "gridStyle": "Dots",
                "halftoneAt": String(format: "%.3f,%.3f", p.x / 1728, 1 - p.y / 1117),
            ], forName: UserDefaults.argumentDomain)
        v.settingChanged("halftoneAt")
        v.poke(at: p)
        let was = circles().count
        let end = Date().addingTimeInterval(0.4)
        while circles().count == was, Date() < end { spin(0.004) }
        n += circles().count - was
    }
    func last(_ a: CGImage) -> Bool { (v.backdrop.contents as! CGImage?) === a }
    ok("the picture is there", v.picture != nil)
    click(CGPoint(x: 400, y: 300))
    ok("one click, one circle", n == 1 && circles().count == 1)
    ok("and no ripple beside it", v.rippleHost == nil)
    spin(0.7)
    ok("it ends on the new picture, with nothing left over", circles().isEmpty && last(v.picture!))
    spin(0.8)
    ok("and nothing starts later", circles().isEmpty && v.rippleHost == nil)
    n = 0
    click(CGPoint(x: 1300, y: 900))
    spin(0.08)
    click(CGPoint(x: 300, y: 800))
    ok("a second click starts its own circle at once, over the first", n == 2 && circles().count == 2)
    spin(0.8)
    ok("both end on the last picture", circles().isEmpty && last(v.picture!))
}

/// Settings > Appearance > Colours: every theme that has some keeps its own, refuses garbage, stays readable with
/// any, and goes back.
func renderColours() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "colours", s) }
    UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)  // it would win over the suite
    let s = Settings(MemoryDefaults())
    let with = Theme.all.filter(\.supportsColourWells)
    let without = Set(["Dusk", "Desktop", "Void"])
    ok(
        "themes with colours: \(with.map(\.name))",
        with.count == 10 && with.allSatisfy { !$0.colours.isEmpty }
            && !with.contains { without.contains($0.name) }
            && Theme.all.filter { !$0.supportsColourWells }.allSatisfy { without.contains($0.name) })
    for t in with {
        let key = Settings.tintKey(t)
        let n = t.colours.count
        for (what, c) in [("white", "#FFFFFF"), ("black", "#000000"), ("yellow", "#FFE600"), ("blue", "#0000FF")] {
            let all = Array(repeating: c, count: n).joined(separator: ",")
            s.set("theme", t.name)
            let set = s.set(key, all)
            let w = s.theme
            let worst = w.surfaces.map { contrast(w.ink, Tokens.inks(light: w.light).tertiary, on: $0) }.min() ?? 0
            ok(
                "\(t.name) in \(what): kept, text readable (\(String(format: "%.2f", worst)))",
                set && w.name == t.name && s.string(key) == all && worst >= 4.49)
        }
        ok(
            "\(t.name): garbage refused",
            !s.set(key, "red") && !s.set(key, "#12")
                && !s.set(key, Array(repeating: "#112233", count: n + 1).joined(separator: ",")))
    }
    ok("each keeps its own", with.allSatisfy { !s.string(Settings.tintKey($0)).isEmpty })
    for t in with {
        s.set("theme", t.name)
        s.set(Settings.tintKey(t), "")
        ok("\(t.name): Reset gives its own back", s.theme.base == t.base && s.wells(t) == t.colours)
    }
    for c in ["#FFFFFF", "#FFE600", "#0000FF"] {
        let g = Gradient("\(c),\(c),\(c),90").shown
        ok(
            "Dusk in \(c): readable as it is drawn",
            g.angle == 90
                && g.colors.allSatisfy { contrast(.white, Tokens.inks(light: false).tertiary, on: $0) >= 4.49 })
    }
    ok("Dusk's own colours are drawn as they are", Gradient.dusk.shown == .dusk)
    ok("a theme with none takes none", !s.set("themeColoursVoid", "#112233"))
    for t in with {
        let w = t.wearing(t.colours.map { _ in hex(0x3355AA) })
        let t0 = CACurrentMediaTime()
        _ = Backgrounds.backdrop(w, size: CGSize(width: 1728, height: 1117))
        print("INFO colours \(t.name): a picture takes \(Int((CACurrentMediaTime() - t0) * 1000)) ms")
    }
}

/// Settings > Appearance > Animations off (or the Mac's Reduce Motion): everything is at its end by the next frame.
func renderStill() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "still", s) }
    func longest(_ l: CALayer?) -> Double {
        guard let l else { return 0 }
        return max(
            (l.animationKeys() ?? []).compactMap { l.animation(forKey: $0)?.duration }.max() ?? 0,
            (l.sublayers ?? []).map { longest($0) }.max() ?? 0, longest(l.mask))
    }
    for on in [true, false] {
        let v = lit(["theme": "Graphite", "motion": on])
        v.piles = []
        v.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1117)]
        let word = on ? "on" : "off"
        ok(
            "\(word): the switch is the one flag",
            calm == !on || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        guard calm == !on else { continue }  // this Mac has Reduce Motion on: the app follows it
        let t = (1...4).map { i in
            let t = v.add(
                id: CGWindowID(i), window: nil2(), size: CGSize(width: 1400, height: 900),
                centre: CGPoint(x: CGFloat(i) * 1900, y: 0), appearing: true)
            t.staged = true
            v.name(t)
            return t
        }
        v.cam = v.allView()!
        v.jump(to: t[2])
        ok(
            "\(word): a jump \(on ? "flies" : "is there at once")",
            on ? v.fly != nil : v.fly == nil && v.cam == v.tileView(t[2]))
        v.fly = nil
        v.arrange(.grid)
        v.hover(at: CGPoint(x: 800, y: 500))
        v.showToast("A toast")
        v.ripple(at: CGPoint(x: 20, y: 20))
        v.vanish(t[3]) {}
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Blueprint", "motion": on], forName: UserDefaults.argumentDomain)
        v.applyTheme()
        let d = longest(v.layer)
        ok("\(word): the longest animation is \(String(format: "%.3f", d)) s", on ? d > 0.1 : d <= 0.002)
    }
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
}

/// A screen that is not Retina: the icons of a strip, a stack's badge and its handle keep their size. They were twice as
/// big on a 4K screen at its full resolution.
func renderPlainScreen() {
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.paintInk(Settings.shared.theme)
    let ts = (1...2).map {
        v.add(
            id: CGWindowID($0), window: nil2(), size: CGSize(width: 1200, height: 800), centre: .zero, appearing: false)
    }
    v.piles = [ts.map(\.id)]
    for t in ts {
        v.name(t)
        v.opener(t, 2)
    }
    func all(_ l: CALayer) -> [CALayer] { [l] + (l.sublayers ?? []).flatMap(all) }
    for scale in [CGFloat(1), 2] {
        v.updateBackingScale(scale)
        let layers = ts.flatMap { all($0.strip) }
        let marks = layers.filter { $0.contentsGravity == .center && $0.contents != nil }
        let texts = layers.compactMap { $0 as? CATextLayer }.filter { $0.string != nil }
        let big = marks.filter { m in
            let px = (m.contents as? NSImage).map { $0.size.width * 2 } ?? CGFloat((m.contents as! CGImage).width)
            return m.contentsScale != Chrome.markScale || px / m.contentsScale > 20
        }
        print(
            marks.count >= 8 && big.isEmpty && !texts.isEmpty && texts.allSatisfy { $0.contentsScale == scale }
                ? "PASS" : "FAIL",
            "plain screen: at \(Int(scale))x \(marks.count) icons keep their size, \(texts.count) texts take the screen's scale"
        )
    }
}

/// The canvas on a screen larger than the one the hidden display is made for: a window in focus, near full or in a split
/// fills it, larger. On that one nothing changes.
func renderBigScreen() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "big screen:", s) }
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "motion": false], forName: UserDefaults.argumentDomain)
    HotSettings.shared.refresh()
    let mac = CanvasView.tileSize
    func near(_ a: CGRect, _ b: CGRect, _ d: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= d && abs(a.minY - b.minY) <= d && abs(a.maxX - b.maxX) <= d
            && abs(a.maxY - b.maxY) <= d
    }
    func canvas(_ s: CGSize, _ zoom: CGFloat = 1) -> (CanvasView, Tile) {
        let v = CanvasView(frame: CGRect(origin: .zero, size: s))
        let t = v.add(
            id: 1, window: nil2(), size: CanvasView.workSize, centre: CGPoint(x: 300, y: -200), appearing: false)
        v.setSize(t, zoom: zoom, centre: t.layer.position)
        v.focus = t
        return (v, t)
    }
    /// In focus, with the size the browser was asked for.
    func enter(_ v: CanvasView, _ t: Tile) {
        v.full = (t.id, t.size)
        t.size = v.focusSize
        v.setSize(t, centre: t.layer.position)
        v.cam = v.tileView(t)
        v.apply()
    }
    for (name, s, page) in [
        ("4K", CGSize(width: 3840, height: 2160), CGSize(width: 1728, height: 972)),
        ("a window on it", CGSize(width: 3400, height: 1900), CGSize(width: 1728, height: 966)),
        ("ultrawide", CGSize(width: 3440, height: 1440), CGSize(width: 1728, height: 723)),
    ] {
        for zoom in [CGFloat(1), 0.5, 1.4] {
            let (v, t) = canvas(s, zoom)
            let n = v.tileView(t).toView(t.layer.frame)
            ok(
                "\(name), scale \(zoom): near full is as large as fits, \(Int(n.width))x\(Int(n.height)) of \(Int(s.width))x\(Int(s.height))",
                v.bounds.insetBy(dx: 11, dy: 11).contains(n)
                    && (n.width > s.width - 26 || n.height > s.height - CanvasView.header - 30))
            enter(v, t)
            let f = v.cam.toView(t.layer.frame)
            ok(
                "\(name), scale \(zoom): focus fills the screen with a page of \(Int(t.size.width))x\(Int(t.size.height))",
                near(f, v.bounds) && t.size == page && v.edgeToEdge(t) && v.immersed
                    && Camera.maxScale >= v.cam.scale - 0.001)
            // the pointer: to where it is drawn and back is the same point of the page, also in the last points
            let r = CGRect(origin: .zero, size: t.size)
            let map = HandMap(r: r, v: f, b: v.bounds, k: v.cam.scale * t.zoom, whole: v.edgeToEdge(t))
            let off = [
                CGPoint(x: 5, y: 5), CGPoint(x: 14, y: 300), CGPoint(x: 700, y: 400),
                CGPoint(x: t.size.width - 5, y: t.size.height - 6),
            ].map { p -> CGFloat in
                let at = map.drawn(p)
                let k = map.k
                let back = CGPoint(
                    x: edgeIn((at.x - f.minX) / k, r.width), y: edgeIn((f.maxY - at.y) / k, r.height))
                return hypot(back.x - p.x, back.y - p.y)
            }
            ok("\(name), scale \(zoom): the pointer is over the same point both ways", off.max()! < 0.01)
        }
    }
    do {  // the MacBook, as before
        let (v, t) = canvas(mac)
        ok(
            "the screen it is made for: 100%, a page of the whole screen",
            v.reach == 1 && v.nearReach == 1 && v.focusSize == mac && v.tileView(t).scale == 1)
        enter(v, t)
        ok(
            "and focus fills it at 100%",
            v.cam.scale == 1 && near(v.cam.toView(t.layer.frame), v.bounds) && Camera.maxScale == 1)
        let (small, u) = canvas(CGSize(width: 1200, height: 760))
        ok(
            "a small canvas: no larger than itself",
            small.reach == 1 && small.focusSize == CGSize(width: 1200, height: 760) && small.tileView(u).scale < 1)
    }
    do {  // a Retina screen of 2560: focus fills it, near full keeps its sharp text
        let (v, t) = canvas(CGSize(width: 2560, height: 1440))
        ok("a larger Retina screen: near full stays at 100%", v.nearReach == 1 && v.tileView(t).scale == 1)
        enter(v, t)
        ok("and focus fills it", near(v.cam.toView(t.layer.frame), v.bounds) && v.edgeToEdge(t))
        let (up, _) = canvas(CGSize(width: 2160, height: 3840))
        let two = up.halves(.even)
        ok(
            "a screen that stands upright: a page wide enough for two halves (\(Int(two.left.width)) points each)",
            up.focusSize.width == 1006 && two.left.width >= 500 && up.focusSize.width * up.reach <= 2161)
        let (notch, _) = canvas(CGSize(width: mac.width, height: mac.height + 32))
        ok("a notch is no larger screen", notch.reach == 1)
    }
    do {  // it goes to the other screen with a window in view
        let (v, t) = canvas(mac)
        v.cam = v.tileView(t)
        v.apply()
        v.setFrameSize(CGSize(width: 3840, height: 2160))
        let n = v.cam.toView(t.layer.frame)
        ok("moved to a 4K screen, the window in view fills that", n.height > 2160 - 60 && v.cam.near(v.tileView(t)))
        v.setFrameSize(mac)
        ok("and back at 100%", v.cam.scale == 1 && v.cam.near(v.tileView(t)))
        v.cam = Camera(scale: 0.3, offset: CGPoint(x: 400, y: 300))
        v.apply()
        let was = v.cam
        v.setFrameSize(CGSize(width: 3840, height: 2160))
        ok("an overview keeps its zoom", v.cam == was)
    }
    do {  // an open split
        let (v, a) = canvas(CGSize(width: 3840, height: 2160))
        let h = v.halves(.even)
        ok(
            "the halves of a split and the seam make up the screen",
            abs((h.left.width + SplitSeamView.seamWidth + h.right.width) * v.reach - 3840) < 3
                && abs(h.left.height * v.reach - 2160) < 3)
        _ = a
        let (m, _) = canvas(mac)
        let q = m.halves(.even)
        ok(
            "and on the screen it is made for they are as before",
            q.left.width + SplitSeamView.seamWidth + q.right.width == mac.width && q.left.height == mac.height)
    }
    do {  // the bands at a window's edge, where the pointer is the canvas's and not Chrome's
        let f = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        ok(
            "Chrome's border is as far from the pointer at 222% as at 100%",
            inPage(CGPoint(x: 5, y: 900), of: f) && !inPage(CGPoint(x: 8, y: 900), of: f, 2.22)
                && inPage(CGPoint(x: 9, y: 900), of: f, 2.22) && atCorner(CGPoint(x: 26, y: 26), of: f, 2.22)
                && !atCorner(CGPoint(x: 26, y: 26), of: f) && !inPage(CGPoint(x: 3, y: 900), of: f, 0.3)
                && inPage(CGPoint(x: 5, y: 900), of: f, 0.3))
    }
    do {  // a start takes the view you left
        let (v, t) = canvas(CGSize(width: 3840, height: 2160))
        v.cam = v.tileView(t)
        v.apply()
        v.saveView()
        let kept = v.savedView(showing: [t.layer.frame])
        let (m, u) = canvas(mac)
        ok(
            "the view of a window on a 4K screen is kept, and not taken on the MacBook",
            kept?.near(v.cam) == true && v.cam.scale > 1.5 && m.savedView(showing: [u.layer.frame]) == nil)
        UserDefaults.standard.removeObject(forKey: "view")
    }
    do {  // an open split on a very wide screen, where the scale ends before it fills it
        let (v, a) = canvas(CGSize(width: 5120, height: 1440))
        let b = v.add(
            id: 2, window: nil2(), size: CanvasView.workSize, centre: CGPoint(x: 2400, y: -200), appearing: false)
        let pair = SplitPair(
            left: a.id, right: b.id, leftWas: a.size, rightWas: b.size, leftZoom: 1, rightZoom: 1, ratio: .even)
        v.piles = [pair.pile]
        v.splits = [pair]
        v.splitPair = pair
        v.layoutSplitPair(pair, animated: false)
        let l = v.cam.toView(a.layer.frame)
        let r = v.cam.toView(b.layer.frame)
        ok(
            "an open split stands in the middle of a very wide screen, its seam between the halves",
            abs(l.minX - (5120 - r.maxX)) < 4 && abs((v.splitSeam?.frame.midX ?? 0) - 2560) < 3
                && r.maxX - l.minX > 4200)
        v.apply()
        ok("your fingers do not pull it to 100%", Camera.maxScale >= v.reach - 0.001)
        v.splitPair = nil
        v.splitSeam?.removeFromSuperview()
        v.splitSeam = nil
    }
    Camera.maxScale = 1
}

/// Regression checks for layout, camera, strip width ladder, fanned stack resize, split seam reuse,
/// notched halves, resize adaptation, and unified `viewToSave`.
func renderLayoutAndDisplayFixes() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "layout-fixes:", s) }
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
    func waitTurn(_ sec: Double = 0.06) {
        RunLoop.main.run(until: Date().addingTimeInterval(sec))
    }

    // Split zoomed-Overview round-trip, exit hygiene (leaveTile + locked viewHome + lookout),
    // Fan->Split home capture, and SplitSeamView instance reuse, ratio label updates, and hover reset.
    do {
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        v.wantsLayer = true
        v.piles = []
        v.places = [
            CGRect(x: 4000, y: 4000, width: 1728, height: 1085),
            CGRect(x: 6000, y: 4000, width: 1728, height: 1085),
        ]
        let ts = (1...6).map { i in
            let t = v.add(
                id: CGWindowID(8100 + i), window: nil2(), size: CGSize(width: 1400, height: 900),
                centre: CGPoint(x: CGFloat(i - 1) * 1900, y: 0), appearing: false)
            t.staged = true
            v.name(t)
            return t
        }
        guard let pair = v.makeSplit(ts[2], ts[3], .wideRight, mid: ts[2].layer.position) else {
            ok("split zoomed-Overview setup created 35/65 split", false)
            return
        }
        let hs = v.halves(.wideRight)
        v.setSize(ts[2], size: hs.left)
        v.setSize(ts[3], size: hs.right)
        ts[2].want = nil
        ts[3].want = nil
        let preSplitCam = Camera(scale: 0.55, offset: CGPoint(x: 120, y: 420))
        v.cam = preSplitCam
        v.lookout = nil
        v.apply()
        let fitAllCam = v.allView()!
        let allExtendsPast = !preSplitCam.near(fitAllCam) && v.allWindows()!.near(fitAllCam)
        v.openSplit(pair, on: ts[2])
        land(v)
        v.layoutSplitPair(pair, animated: false)
        v.solid(true)
        let firstSeam = v.splitSeam
        v.hold = holdStep(v.hold, .enter(ts[2]))
        let wasInside = v.inside === ts[2]
        v.performOverview()
        let returnedExact =
            allExtendsPast && wasInside && v.splitPair == nil && v.splitSeam == nil && v.inside == nil
            && v.fullBefore == nil && v.fly?.to.near(preSplitCam) == true && v.fly?.to.near(fitAllCam) == false
        ok(
            "Split Focus exit via performOverview returns to exact zoomed/panned Overview and leaves tile",
            returnedExact)
        land(v)
        v.performOverview()
        ok("second performOverview from zoomed Overview zooms out to fitAll", v.fly?.to.near(fitAllCam) == true)
        land(v)

        // Reopen split: verifies cached SplitSeamView reuse and leaveTile on Ctrl-Opt-D / Escape exits.
        v.cam = preSplitCam
        v.apply()
        v.openSplit(pair, on: ts[2])
        land(v)
        v.layoutSplitPair(pair, animated: false)
        let reusedSeam =
            firstSeam != nil && v.splitSeam === firstSeam && v.subviews.filter { $0 is SplitSeamView }.count == 1
        // Cycling ratio updates ratioBtn label even when cycleTapped pre-assigns ratio before onRatioChange -> setRatio.
        let seam = v.splitSeam!
        let beforeRatioLabel = seam.testRatioLabel
        seam.testTriggerCycle()
        let expectedNextRatio = pair.ratio.next()
        let ratioLabelUpdated =
            beforeRatioLabel == pair.ratio.label && seam.testRatioLabel == expectedNextRatio.label
            && v.splitPair?.ratio == expectedNextRatio
        // Simulate hovering a seam button before exit, then verify resetForReuse clears hover state & animations
        // and theme updates reach the detached cached seam.
        let hoverBtn = seam.testButtons[3]
        if let enterEv = NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil)
        {
            hoverBtn.mouseEntered(with: enterEv)
        }
        let wasHovered = hoverBtn.isHoveredForTest
        v.hold = holdStep(v.hold, .enter(ts[2]))
        v.focusSplitPair()
        let hoverClearedOnDetach =
            wasHovered && !hoverBtn.isHoveredForTest && hoverBtn.layer?.animation(forKey: "hover") == nil
            && seam.testPill.layer?.animationKeys() == nil
        UserDefaults.standard.setVolatileDomain(["theme": "Paper"], forName: UserDefaults.argumentDomain)
        v.applyTheme(animated: false)
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        v.applyTheme(animated: false)
        ok(
            "SplitSeamView reuses instance, updates ratioBtn label on cycle, and resets button hover state on detach",
            reusedSeam && ratioLabelUpdated && hoverClearedOnDetach)
        let ctrlOptDExited = v.splitPair == nil && v.inside == nil && v.fly?.to.near(preSplitCam) == true
        land(v)
        v.openSplit(pair, on: ts[2])
        land(v)
        v.layoutSplitPair(pair, animated: false)
        v.hold = holdStep(v.hold, .enter(ts[3]))
        if let esc = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape))
        {
            v.keyDown(with: esc)
        }
        let escExited = v.splitPair == nil && v.inside == nil
        land(v)
        ok("endSplitPair leaves tile cleanly via Ctrl-Opt-D and Escape", ctrlOptDExited && escExited)

        // Locked viewHome honored on Split exit.
        let lockedCam = Camera(scale: 0.42, offset: CGPoint(x: 90, y: 380))
        v.cam = lockedCam
        v.apply()
        v.setLock([.pan, .zoom])
        v.openSplit(pair, on: ts[2])
        land(v)
        v.layoutSplitPair(pair, animated: false)
        v.performOverview()
        let honoredLock = v.splitPair == nil && v.fly?.to.near(lockedCam) == true
        v.setLock([])
        land(v)
        ok("Split exit honors locked viewHome", honoredLock)

        // Opening split from a fanned stack saves fan.from (not fan.home) as splitState.from.
        v.piles = [pair.pile, [ts[0].id, ts[1].id]]
        v.settlePiles()
        let preFanCam = Camera(scale: 0.48, offset: CGPoint(x: 80, y: 400))
        v.cam = preFanCam
        v.lookout = nil
        v.apply()
        v.fanOut(ts[0])
        land(v)
        let savedFanFrom = v.fan?.from
        v.openSplit(pair, on: ts[2])
        let splitSavedFanFrom = savedFanFrom != nil && v.splitState.from.near(savedFanFrom!)
        v.endSplitPair(animated: false)
        ok(
            "openSplit from a fanned stack preserves fan.from and clears stale lookout on non-animated exit",
            splitSavedFanFrom && v.lookout == nil)

        // Animated split exit targeting a tileView preserves pre-split lookout instead of capturing splitView(l).
        v.piles = [pair.pile]
        v.settlePiles()
        let outerCam = Camera(scale: 0.5, offset: CGPoint(x: 100, y: 400))
        v.cam = outerCam
        v.lookout = nil
        v.apply()
        v.openSplit(pair, on: ts[2])
        land(v)
        v.layoutSplitPair(pair, animated: false)
        v.splitState.from = v.tileView(ts[0])
        v.lookout = outerCam
        v.endSplitPair(animated: true)
        let keptOuterLookout = v.lookout?.near(outerCam) == true
        land(v)
        ok("endSplitPair returning to a tileView preserves pre-split lookout", keptOuterLookout)
    }

    // Narrow split strip & opener visibility, stack badge collision guard, and close-mark hit parity.
    do {
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 2000, height: 1263))
        v.wantsLayer = true
        v.paintInk(Settings.shared.theme)
        v.piles = []
        v.places = [
            CGRect(x: 4000, y: 4000, width: 1728, height: 1085),
            CGRect(x: 6000, y: 4000, width: 1728, height: 1085),
        ]
        let left = v.add(
            id: 8201, window: nil2(), size: CGSize(width: 603, height: 1085), centre: CGPoint(x: 0, y: 0),
            appearing: false)
        let right = v.add(
            id: 8202, window: nil2(), size: CGSize(width: 1119, height: 1085), centre: CGPoint(x: 867, y: 0),
            appearing: false)
        let solo = v.add(
            id: 8203, window: nil2(), size: CGSize(width: 500, height: 900), centre: CGPoint(x: 3200, y: 0),
            appearing: false)
        for (idx, tile) in [left, right, solo].enumerated() {
            tile.staged = true
            tile.number = idx + 1
            v.name(tile)
        }
        let sp = SplitPair(
            left: left.id, right: right.id, leftWas: CGSize(width: 1200, height: 800),
            rightWas: CGSize(width: 1200, height: 800), leftZoom: 1, rightZoom: 1, ratio: .wideRight)
        v.piles = [sp.pile]
        v.splits = [sp]
        v.layPiles()
        v.dressStrips()
        // Zoom so 35% left half renders at W ~ 112 pt, 65% right half at W ~ 209 pt, split block ~ 321 pt.
        v.cam = Camera(scale: 0.186, offset: CGPoint(x: 400, y: 600))
        v.apply()
        for tile in [left, right, solo] {
            v.layoutStrip(tile)
            v.layoutLabel(tile)
        }
        v.showOpeners(CGPoint(x: -1000, y: -1000))
        let opRect = v.openerRect(left)
        let opHit = opRect.flatMap { v.opener(at: CGPoint(x: $0.midX, y: $0.midY)) } === left
        ok(
            "35/65 split at fitAll (~112 pt left half) keeps both strips visible and Split opener clickable",
            left.strip.opacity == 1 && right.strip.opacity == 1 && left.opener?.isHidden == false && opHit)

        // Zoom further so left half is 52 pt wide (< 110 pt micro-zoom floor) and solo is 50 pt.
        // At rest both hide cleanly; hovering left reveals its compact pill strip with zero stateMark/closer overlap.
        let sNarrow: CGFloat = 52.0 / 603.0
        v.cam = Camera(scale: sNarrow, offset: CGPoint(x: 400, y: 600))
        v.apply()
        left.media = .audio
        v.updateStateMark(left)
        v.hovered = nil
        v.layoutStrip(left)
        v.layoutLabel(left)
        v.layoutStrip(solo)
        v.layoutLabel(solo)
        let narrowHiddenAtRest = left.strip.opacity == 0 && solo.strip.opacity == 0
        v.hovered = left
        v.layoutStrip(left)
        v.layoutLabel(left)
        let narrowHalfHoverClean =
            left.strip.opacity == 1 && left.strip.backgroundColor != nil
            && left.stateMark.isHidden && left.closer.isHidden && !left.keyCap.isHidden
            && left.label.isHidden && left.keyCap.frame.maxX <= 52
        v.hovered = nil
        ok(
            "52 pt split half hides strip at rest and reveals clean pill (no stateMark/closer/ellipsis) on hover",
            narrowHiddenAtRest && narrowHalfHoverClean)

        // 35/65 split across combined width 120 pt hides micro-zoomed strips cleanly at rest and reveals on hover.
        let splitBlockW = v.block(left).width
        let s120: CGFloat = 120.0 / splitBlockW
        v.cam = Camera(scale: s120, offset: CGPoint(x: 400, y: 600))
        v.apply()
        v.layoutStrip(left)
        v.layoutLabel(left)
        v.layoutStrip(right)
        v.layoutLabel(right)
        ok(
            "35/65 split at 120 pt combined width hides strips cleanly at rest instead of showing giant badges",
            left.strip.opacity == 0 && right.strip.opacity == 0)

        // Stack top badge hides at W = 112 pt (visible strip, cramped room) so it never collides with closer, then reappears when wider.
        let s1 = v.add(
            id: 8204, window: nil2(), size: CGSize(width: 1000, height: 700), centre: CGPoint(x: 5000, y: 0),
            appearing: false)
        let s2 = v.add(
            id: 8205, window: nil2(), size: CGSize(width: 1000, height: 700), centre: CGPoint(x: 5000, y: 0),
            appearing: false)
        for u in [s1, s2] {
            u.staged = true
            v.name(u)
        }
        s1.number = 4
        v.name(s1)
        v.piles = [sp.pile, [s1.id, s2.id]]
        v.layPiles()
        v.dressStrips()
        // With active audio stateMark taking 21 pt at W = 112 pt, badge + title both hide cleanly instead of colliding.
        s1.media = .audio
        v.updateStateMark(s1)
        v.cam = Camera(scale: 0.112, offset: CGPoint(x: 0, y: 600))  // s1 W = 112 pt, H = 78.4 pt
        v.apply()
        v.layoutStrip(s1)
        v.layoutLabel(s1)
        let badgeHiddenNarrow = s1.strip.opacity == 1 && s1.badge?.isHidden == true && s1.label.isHidden
        s1.media = .quiet
        v.updateStateMark(s1)
        v.cam = Camera(scale: 0.22, offset: CGPoint(x: 0, y: 600))  // s1 W = 220 pt
        v.apply()
        v.layoutStrip(s1)
        v.layoutLabel(s1)
        let badgeVisibleWide =
            s1.badge?.isHidden == false && (s1.badge?.frame.maxX ?? 999) <= s1.closer.frame.minX
        // onCloseMark matches headerPart(t, p) == "close" across the close mark and dead-zone edges.
        let tileViewRect = v.cam.toView(s1.layer.frame)
        let headerY = tileViewRect.maxY + 14
        let W = s1.layer.bounds.width * v.cam.scale
        let parityOK = [-30, -27, -26, -16, -6, -5, -1].allSatisfy { dx in
            let pt = CGPoint(x: tileViewRect.minX + W + CGFloat(dx), y: headerY)
            return v.onCloseMark(s1, pt) == (v.headerPart(s1, pt) == "close")
        }
        // Moving zoom-out hides saver stateMark (< 120 pt) immediately without glyph overlap and reconciles at rest.
        s1.paused = .shared
        s1.media = .quiet
        v.updateStateMark(s1)
        v.layoutStrip(s1)
        v.layoutLabel(s1)
        // W = 112 pt: strip visible, saver stateMark hidden (< 120 pt).
        v.cam = Camera(scale: 0.112, offset: CGPoint(x: 0, y: 600))
        v.layoutLabel(s1, moving: true)
        let hiddenWhileMoving = s1.stateMark.isHidden && s1.stripIconsDirty
        // W = 80 pt: strip hidden at micro-zoom.
        v.cam = Camera(scale: 0.08, offset: CGPoint(x: 0, y: 600))
        v.layoutLabel(s1, moving: true)
        let hiddenAtMicro = s1.strip.opacity == 0
        v.cam = Camera(scale: 0.112, offset: CGPoint(x: 0, y: 600))
        v.layoutLabel(s1, moving: false)
        let reconciledAtRest = !s1.stripIconsDirty && s1.stateMark.isHidden
        ok(
            "stack badge hides cleanly at narrow strip widths, onCloseMark matches headerPart, and moving zoom hides left icons",
            badgeHiddenNarrow && badgeVisibleWide && parityOK && hiddenWhileMoving && hiddenAtMicro
                && reconciledAtRest)
    }

    // Fanned Stack resize, Focus-to-Fan clamp, zoomed nearCard resize, and gather lookout preservation.
    do {
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        // Use a large Retina viewport (2560x1440: reach ~1.48 > nearReach == 1.0) so Focus Mode scale exceeds nearReach.
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        v.wantsLayer = true
        v.piles = []
        v.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1085)]
        let c0 = v.add(
            id: 8601, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 0, y: 0),
            appearing: false)
        let c1 = v.add(
            id: 8602, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 0, y: 0),
            appearing: false)
        let c2 = v.add(
            id: 8603, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 0, y: 0),
            appearing: false)
        for c in [c0, c1, c2] {
            c.staged = true
            v.name(c)
        }
        v.piles = [[c0.id, c1.id, c2.id]]
        v.settlePiles()
        // Enter scaled Focus (scale = reach > nearReach == 1.0).
        v.full = (c0.id, c0.size)
        v.focus = c0
        v.cam = v.tileView(c0)
        v.apply()
        let wasScaleOverNear = v.cam.scale > v.nearReach + 0.3
        v.fanOut(c0)
        let fanClamped = wasScaleOverNear && v.fan != nil && v.fan!.home.scale <= v.nearReach + 0.001
        ok("fanOut from scaled Focus clamps fan.home.scale <= nearReach", fanClamped)
        v.gather(follow: false)

        // Resize while fanned updates fan.home, cam, and tint.bounds.
        v.setFrameSize(CGSize(width: 1200, height: 800))
        let preFanCam = Camera(scale: 0.45, offset: CGPoint(x: 500, y: 400))
        v.cam = preFanCam
        v.lookout = nil
        v.apply()
        v.fanOut(c0)
        land(v)
        let oldTintW = v.tint.bounds.width
        v.setFrameSize(CGSize(width: 3840, height: 2160))
        let resizedFanOK =
            v.fan?.view == CGSize(width: 3840, height: 2160)
            && v.fan.map { v.cam.near($0.home) } == true
            && v.tint.bounds.width != oldTintW
        ok("setFrameSize while fanned updates fan.home, cam, and tint.bounds", resizedFanOK)

        // Resize while zoomed into a fanned card snaps cam onto the card's post-deal position.
        v.cam = v.tileView(c1)
        v.apply()
        v.setFrameSize(CGSize(width: 1728, height: 1117))
        let zoomedCardCentered = v.cam.near(v.tileView(c1))
        ok("refan keeps zoomed-in fan card centered after viewport resize", zoomedCardCentered)

        // Pan inside nearCard clears lookout; gather(pick:) restores lookout = f.from.
        v.cam = v.tileView(c1)
        v.apply()
        v.steer(CACurrentMediaTime()) { $0.offset.x += 12 }
        land(v)
        let lookoutClearedByPan = v.lookout == nil && v.nearCard === c1
        let expectedFrom = v.fan!.from
        v.gather(pick: c1)
        ok(
            "gather(pick:) after pan inside nearCard restores lookout = f.from",
            lookoutClearedByPan && v.lookout?.near(expectedFrom) == true)
        land(v)

        // Closing fan after panning anchor off-screen glides back to f.from.
        v.setFrameSize(CGSize(width: 1200, height: 800))
        v.cam = preFanCam
        v.apply()
        v.fanOut(c0)
        land(v)
        let fanOrigin = v.fan!.from
        v.cam = Camera(scale: 0.5, offset: CGPoint(x: 50_000, y: 50_000))
        v.apply()
        v.gather()
        ok("gather() with anchor off-screen glides back to f.from", v.fly?.to.near(fanOrigin) == true)
        land(v)
    }

    // Display/window resize adaptation, notched halves, mid-flight Focus, non-bitmap settle,
    // chrome layout, unified viewToSave, and distinct split stage slots.
    do {
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Graphite", "showMap": true], forName: UserDefaults.argumentDomain)
        let notchSize = CGSize(width: CanvasView.tileSize.width, height: CanvasView.tileSize.height + 32)
        let v = CanvasView(frame: CGRect(origin: .zero, size: notchSize))
        v.wantsLayer = true
        v.places = [
            CGRect(x: 4000, y: 4000, width: CanvasView.tileSize.width, height: CanvasView.tileSize.height),
            CGRect(x: 6000, y: 4000, width: CanvasView.tileSize.width, height: CanvasView.tileSize.height),
        ]
        let hs = v.halves(.wideRight)
        ok(
            "halves(.wideRight) on notched display clamps height to CanvasView.tileSize.height",
            hs.left.height == CanvasView.tileSize.height && hs.right.height == CanvasView.tileSize.height)

        let a = v.add(
            id: 8801, window: nil2(), size: CGSize(width: 1200, height: 800), centre: CGPoint(x: 0, y: 0),
            appearing: false)
        let b = v.add(
            id: 8802, window: nil2(), size: CGSize(width: 1200, height: 800), centre: CGPoint(x: 1500, y: 0),
            appearing: false)
        a.staged = true
        b.staged = true
        v.name(a)
        v.name(b)
        v.makeMap()
        v.setZen(true, animated: false)
        v.setFrameSize(CGSize(width: 1600, height: 1000))
        let graphiteSettled = v.hasPendingScreenSettle
        let mapRight = v.map.map { $0.frame.maxX > 1560 && $0.frame.maxY > 950 } ?? false
        let zenCentered = v.zenPill.map { abs($0.frame.midX - 800) < 4 } ?? false
        ok(
            "setFrameSize schedules screen settle on Graphite and repositions Map and ZenPill",
            graphiteSettled && mapRight && zenCentered)
        v.setZen(false, animated: false)

        // Mid-flight Focus survives setFrameSize without updateLOD kicking user out of Focus Mode, clears fly,
        // and stays framed on the new screen across subsequent camera ticks.
        v.cam = v.allView()!
        v.apply()
        v.focusWindow(a)
        let wasMidFlight = v.fly != nil && v.full?.id == a.id
        v.setFrameSize(CGSize(width: 2560, height: 1440))
        let clearedFly = v.fly == nil
        let now = CACurrentMediaTime()
        v.testStepCamera(now: now, shown: now)
        land(v)
        let survivedResize = wasMidFlight && clearedFly && v.full?.id == a.id && v.cam.near(v.tileView(a))
        ok("mid-flight Focus survives setFrameSize, clears fly, and stays retargeted to new screen", survivedResize)
        v.endFull()

        // viewDidEndLiveResize schedules a screen-settle pass on non-bitmap themes (Graphite).
        v.testClearPendingScreenSettle()
        let clearedBeforeLiveEnd = !v.hasPendingScreenSettle
        v.viewDidEndLiveResize()
        ok(
            "viewDidEndLiveResize schedules screen settle on Graphite",
            clearedBeforeLiveEnd && v.hasPendingScreenSettle)

        // Split updates on viewDidEndLiveResize and viewDidChangeBackingProperties.
        v.setFrameSize(CGSize(width: CanvasView.tileSize.width, height: CanvasView.tileSize.height))
        let sp = SplitPair(
            left: a.id, right: b.id, leftWas: a.size, rightWas: b.size, leftZoom: 1, rightZoom: 1, ratio: .even)
        v.piles = [sp.pile]
        v.splits = [sp]
        v.splitPair = sp
        let preSplitView = Camera(scale: 0.4, offset: CGPoint(x: 120, y: 300))
        v.splitState.from = preSplitView
        v.splitState.mid = CGPoint(x: 750, y: 0)
        v.layoutSplitPair(sp, animated: false)
        v.setFrameSize(CGSize(width: 2560, height: 1440))
        v.viewDidEndLiveResize()
        let seamAfterLive = v.splitSeam.map { abs($0.frame.midX - 1280) < 3 } ?? false
        v.viewDidChangeBackingProperties()
        let seamAfterBacking = v.splitSeam.map { abs($0.frame.midX - 1280) < 3 } ?? false
        ok(
            "splitPair and SplitSeamView update cleanly on viewDidEndLiveResize and viewDidChangeBackingProperties",
            seamAfterLive && seamAfterBacking)

        // viewToSave never leaks Split, Focus, or Fan cameras into UserDefaults["view"].
        let savedInSplit = v.viewToSave
        v.saveView()
        let storedSplit = UserDefaults.standard.array(forKey: "view") as? [Double]
        let splitSaveClean =
            savedInSplit.near(preSplitView)
            && storedSplit.map { abs($0[0] - Double(preSplitView.scale)) < 0.01 } == true
        v.endSplitPair(animated: false)
        v.piles = [[a.id, b.id]]
        v.splits = []
        v.settlePiles()
        let preFan = Camera(scale: 0.45, offset: CGPoint(x: 100, y: 260))
        v.cam = preFan
        v.apply()
        v.fanOut(a)
        land(v)
        let fanSaveClean = v.viewToSave.near(preFan)
        v.gather(follow: false)
        let preFocus = Camera(scale: 0.5, offset: CGPoint(x: 140, y: 220))
        v.cam = preFocus
        v.lookout = nil
        v.apply()
        v.focusWindow(a)
        land(v)
        let focusSaveClean = v.viewToSave.near(preFocus)
        v.endFull()
        UserDefaults.standard.removeObject(forKey: "view")
        ok(
            "viewToSave returns overview camera in Split, Fanned Stack, and Focus Mode",
            splitSaveClean && fanSaveClean && focusSaveClean)

        // liveHalves keeps open split halves on distinct stage slots when 2+ places exist.
        a.slot = 0
        b.slot = 0
        a.staged = true
        b.staged = true
        v.piles = [sp.pile]
        v.splits = [sp]
        v.splitPair = sp
        v.liveHalves(a, b)
        let splitSlotsDistinct = a.slot % v.places.count != b.slot % v.places.count
        // Once the moved half finishes staging at its new slot, both halves hold distinct non-overlapping regions.
        a.staged = true
        b.staged = true
        v.liveHalves(a, b)
        ok(
            "open Split Focus halves occupy distinct stage slots when 2+ places exist",
            splitSlotsDistinct && a.region != nil && b.region != nil && a.region?.intersects(b.region!) == false)
        v.endSplitPair(animated: false)
        waitTurn(0.02)
    }

    // Cross-scenario stack, split, overview resize, and smart-rule invariants.
    do {
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)

        // Removing one half of a Split Pair calls setSplits to prune the orphan and restore survivor size & zoom.
        do {
            let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1512, height: 944))
            v.wantsLayer = true
            v.piles = []
            v.splits = []
            v.places = [
                CGRect(x: 4000, y: 4000, width: 1512, height: 944),
                CGRect(x: 6000, y: 4000, width: 1512, height: 944),
            ]
            let a = v.add(
                id: 8901, window: nil2(), size: CGSize(width: 1400, height: 900), centre: CGPoint(x: 0, y: 0),
                appearing: false)
            let b = v.add(
                id: 8902, window: nil2(), size: CGSize(width: 1400, height: 900), centre: CGPoint(x: 1600, y: 0),
                appearing: false)
            a.staged = true
            b.staged = true
            v.setSize(a, zoom: 0.85, centre: a.layer.position)
            v.setSize(b, zoom: 0.9, centre: b.layer.position)
            let sp = v.makeSplit(a, b, .even, mid: CGPoint(x: 700, y: 0))
            let wasHalved = sp != nil && v.splits.count == 1 && a.want != CGSize(width: 1400, height: 900)
            v.tiles[b.id] = nil
            v.piles = without(v.piles, [b.id])
            v.setSplits(v.splits)
            ok(
                "pruning a split half clears orphaned SplitPair and restores survivor size and zoom",
                wasHalved && v.splits.isEmpty && a.want == CGSize(width: 1400, height: 900)
                    && abs(a.zoom - 0.85) < 0.01)
            UserDefaults.standard.removeObject(forKey: "splits")
            UserDefaults.standard.removeObject(forKey: "stacks")
        }

        // Overview resize keeps viewport world center anchored, tiles visible, and stale scale clamped <= nearReach.
        do {
            let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
            v.wantsLayer = true
            v.piles = []
            let a = v.add(
                id: 8911, window: nil2(), size: CGSize(width: 1100, height: 700), centre: .zero, appearing: false)
            a.staged = true
            // Scale 2.0 (> nearReach == 1.0) centered on world origin (0, 0).
            v.cam = Camera(scale: 2.0, offset: CGPoint(x: 1280, y: 720))
            v.apply()
            v.setFrameSize(CGSize(width: 1200, height: 800))
            let centerAfter = v.cam.toWorld(CGPoint(x: 600, y: 400))
            let anchored = hypot(centerAfter.x, centerAfter.y) < 1.0
            let clampedOnResize = v.cam.scale <= v.nearReach + 0.001 && v.showsVisibleTile(at: v.cam)
            // Same-size backing property change also clamps stale scale > nearReach in Overview.
            v.cam = Camera(scale: 2.0, offset: CGPoint(x: 600, y: 400))
            v.apply()
            v.viewDidChangeBackingProperties()
            let clampedOnBacking = v.cam.scale <= v.nearReach + 0.001
            ok(
                "Overview resize preserves viewport world center and clamps scale <= nearReach on resize and backing change",
                anchored && clampedOnResize && clampedOnBacking)
        }

        // 1-place stage Split Focus re-stages the right half cleanly across display/viewport resizes.
        do {
            let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1512, height: 944))
            v.wantsLayer = true
            v.piles = []
            v.splits = []
            v.places = [CGRect(x: 4000, y: 4000, width: 1512, height: 944)]
            let initHalves = v.halves(.even)
            let a = v.add(
                id: 8921, window: nil2(), size: initHalves.left, centre: CGPoint(x: 0, y: 0), appearing: false)
            let b = v.add(
                id: 8922, window: nil2(), size: initHalves.right, centre: CGPoint(x: 1000, y: 0), appearing: false)
            a.staged = true
            b.staged = true
            let sp = SplitPair(
                left: a.id, right: b.id, leftWas: a.size, rightWas: b.size, leftZoom: 1, rightZoom: 1, ratio: .even)
            v.piles = [sp.pile]
            v.splits = [sp]
            v.splitPair = sp
            v.splitState.mid = CGPoint(x: 500, y: 0)
            v.layoutSplitPair(sp, animated: false)
            v.setFrameSize(CGSize(width: 1100, height: 800))
            let shrunkHalves = v.halves(sp.ratio)
            let shiftedOnShrink =
                a.region != nil && b.region != nil
                && abs(b.region!.minX - (a.region!.minX + shrunkHalves.left.width + SplitSeamView.seamWidth)) < 0.5
            v.takeSize(a, shrunkHalves.left)
            v.takeSize(b, shrunkHalves.right)
            let disjointAfterShrink = a.region != nil && b.region != nil && !a.region!.intersects(b.region!)
            v.setFrameSize(CGSize(width: 1512, height: 944))
            let grownHalves = v.halves(sp.ratio)
            let shiftedOnGrow =
                a.region != nil && b.region != nil
                && abs(b.region!.minX - (a.region!.minX + grownHalves.left.width + SplitSeamView.seamWidth)) < 0.5
                && !a.region!.intersects(b.region!)
            ok(
                "1-place Split Focus re-stages right half without overlap across viewport resizes",
                shiftedOnShrink && disjointAfterShrink && shiftedOnGrow)
            v.endSplitPair(animated: false)
            UserDefaults.standard.removeObject(forKey: "splits")
            UserDefaults.standard.removeObject(forKey: "stacks")
        }

        // New tile landing & Smart Rules preserve PageFull, Fanned Stack anchor/lookout, active Split Focus, and pinned slots.
        do {
            let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
            v.wantsLayer = true
            v.piles = []
            v.splits = []
            v.places = [
                CGRect(x: 4000, y: 4000, width: 1440, height: 900),
                CGRect(x: 6000, y: 4000, width: 1440, height: 900),
                CGRect(x: 8000, y: 4000, width: 1440, height: 900),
            ]
            // (a) Active PageFull + unsolicited fresh tile leaves page & full intact and tile hidden behind solid(true).
            let pa = v.add(
                id: 8931, window: nil2(), size: CGSize(width: 1200, height: 800), centre: .zero, appearing: false)
            pa.staged = true
            v.focus = pa
            v.full = (pa.id, pa.size)
            v.page = (pa.id, pa.size, false)
            v.solid(true)
            let intruder = v.add(
                id: 8932, window: nil2(), size: CGSize(width: 1000, height: 700), centre: CGPoint(x: 1500, y: 0),
                appearing: false)
            intruder.staged = true
            intruder.fresh = true
            intruder.asked = false
            v.handleFreshTile(intruder)
            let pageIntact = v.page?.id == pa.id && v.full?.id == pa.id && intruder.layer.isHidden
            v.page = nil
            v.full = nil
            v.solid(false)

            // (b) Open fan + new tile reserves fan.anchor in occupied(), collapses fan, and keeps lookout == fan.from.
            let f1 = v.add(
                id: 8933, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 3000, y: 0),
                appearing: false)
            let f2 = v.add(
                id: 8934, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 3000, y: 0),
                appearing: false)
            f1.staged = true
            f2.staged = true
            v.piles = [[f1.id, f2.id]]
            v.settlePiles()
            let preFan = Camera(scale: 0.45, offset: CGPoint(x: 100, y: 200))
            v.cam = preFan
            v.apply()
            v.fanOut(f1)
            land(v)
            let fanAnchor = v.fan!.anchor
            let fanFrom = v.fan!.from
            let anchorReserved = v.occupied().contains(fanAnchor)
            let spawnedSpot = freeSpot(near: fanAnchor, among: v.occupied(), size: v.spotSize)
            let avoidsAnchor = hypot(spawnedSpot.x - fanAnchor.x, spawnedSpot.y - fanAnchor.y) > 100
            let newcomer = v.add(
                id: 8935, window: nil2(), size: CGSize(width: 900, height: 600), centre: spawnedSpot, appearing: false)
            newcomer.staged = true
            v.handleFreshTile(newcomer)
            let fanClean =
                anchorReserved && avoidsAnchor && v.fan == nil && v.lookout?.near(fanFrom) == true
            v.fly = nil

            // (c) Active splitPair + applySmartRules(interactive: false) skips collapsing split; pinning rebalances slots.
            let rulesURL = FileManager.default.temporaryDirectory.appendingPathComponent(
                "chukki-rules-test-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: rulesURL) }
            let store = SmartRulesStore(url: rulesURL)
            store.add(
                SmartRule(
                    id: "stack-docs", name: "Stack Docs", enabled: true, matchKind: .titleContains, pattern: "docs",
                    action: .stackGroup("Docs")))
            store.add(
                SmartRule(
                    id: "pin-docs", name: "Pin Docs", enabled: true, matchKind: .titleContains, pattern: "docs",
                    action: .pinLive))
            pa.tabTitle = "Docs One"
            intruder.tabTitle = "Docs Two"
            pa.slot = 0
            intruder.slot = 0
            let sp = SplitPair(
                left: pa.id, right: intruder.id, leftWas: pa.size, rightWas: intruder.size, leftZoom: 1, rightZoom: 1,
                ratio: .even)
            v.piles = [sp.pile]
            v.splits = [sp]
            v.splitPair = sp
            v.splitState.mid = CGPoint(x: 750, y: 0)
            v.layoutSplitPair(sp, animated: false)
            _ = v.applySmartRules(store: store, interactive: false)
            let splitProtected = v.splitPair == sp && v.splits == [sp] && v.piles == [sp.pile]
            v.endSplitPair(animated: false)
            v.splits = []
            v.piles = []
            v.pinnedLive = []
            pa.slot = 0
            intruder.slot = 0
            let savedLive = UserDefaults.standard.object(forKey: "liveWindows")
            defer {
                if let savedLive {
                    UserDefaults.standard.set(savedLive, forKey: "liveWindows")
                } else {
                    UserDefaults.standard.removeObject(forKey: "liveWindows")
                }
            }
            UserDefaults.standard.set("4", forKey: "liveWindows")
            _ = v.applySmartRules(store: store, interactive: false)
            let pinsDistinct =
                v.pinnedLive.contains(pa.id) && v.pinnedLive.contains(intruder.id)
                && (pa.slot % v.places.count != intruder.slot % v.places.count)
            UserDefaults.standard.removeObject(forKey: "splits")
            UserDefaults.standard.removeObject(forKey: "stacks")
            ok(
                "fresh tiles preserve PageFull and fan anchor/lookout while Smart Rules protect active Split Focus and rebalance pinned slots",
                pageIntact && fanClean && splitProtected && pinsDistinct)
        }

        // Live Page Cutouts, Watch for Changes, Live Wipe Compare, and Option-Hover Quick Peek.
        do {
            let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
            let th = Settings.shared.theme
            v.ink = th.ink
            v.wantsLayer = true
            let makeTestImg: (NSColor) -> CGImage = { col in
                let ctx = CGContext(
                    data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.setFillColor(col.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
                return ctx.makeImage()!
            }
            let imgA = makeTestImg(.systemBlue)
            let imgB = makeTestImg(.systemGreen)
            let ta = v.add(
                id: 9101, window: nil2(), size: CGSize(width: 1200, height: 800),
                centre: CGPoint(x: 0, y: 0), appearing: false)
            let tb = v.add(
                id: 9102, window: nil2(), size: CGSize(width: 1200, height: 800),
                centre: CGPoint(x: 1400, y: 0), appearing: false)
            ta.tabTitle = "First Window"
            tb.tabTitle = "Second Window"
            ta.layer.contents = imgA
            tb.layer.contents = imgB
            ta.layer.contentsRect = CGRect(x: 0.0, y: 0.1, width: 0.8, height: 0.8)
            ta.staged = true
            tb.staged = true

            // 1. Live Page Cutouts: crop normalization, contentsRect composition, zero-stream reuse, persistence, conceal/close hiding.
            let container = CGRect(x: 100, y: 100, width: 400, height: 200)
            let tooSmall = PageCutout.normalizeCropRect(CGRect(x: 120, y: 120, width: 40, height: 30), in: container)
            let norm = PageCutout.normalizeCropRect(CGRect(x: 200, y: 200, width: 100, height: 100), in: container)
            // y-up [200..300] inside [100..300] is top half -> y-down minY == 0.0, height == 0.5, x == 0.25, width == 0.25.
            let normOK =
                tooSmall == nil && norm != nil
                && abs(norm!.minX - 0.25) < 0.001 && abs(norm!.minY - 0.0) < 0.001
                && abs(norm!.width - 0.25) < 0.001 && abs(norm!.height - 0.5) < 0.001
            let clamped = PageCutout.clampNormRect(CGRect(x: -0.4, y: 0.8, width: 2.0, height: 1.5))
            let clampOK =
                clamped.minX >= 0 && clamped.minY >= 0 && clamped.maxX <= 1.0001 && clamped.maxY <= 1.0001
            let composed = PageCutout.contentsRect(for: norm!, tileContentsRect: ta.layer.contentsRect)
            let expectedComposed = miniContentsRect(videoPart: norm!, tileContentsRect: ta.layer.contentsRect)
            let composeOK = composed == expectedComposed

            let testDefaults = MemoryDefaults()
            let cutoutStore = PageCutoutStore(defaults: testDefaults)
            let added = v.addPageCutout(tileID: ta.id, normRect: norm!, title: "Sample Cutout")!
            cutoutStore.save([added])
            let loaded = cutoutStore.load()
            let cv = v.pageCutoutView(id: added.id)!
            let reusesContents = (cv.picture.contents as AnyObject?) === (ta.layer.contents as AnyObject?)
            let rectsMatch = cv.picture.contentsRect == composed
            let visibleAtRest = !cv.isHidden

            // Concealing source tile auto-hides cutout cleanly.
            ta.paused = .concealed
            v.syncPageCutouts()
            let hiddenWhenConcealed = cv.isHidden
            ta.paused = nil
            v.syncPageCutouts()
            let shownAfterReveal = !cv.isHidden

            // Closing/removing source tile auto-hides cutout cleanly.
            ta.closing = true
            v.syncPageCutouts()
            let hiddenWhenClosing = cv.isHidden
            ta.closing = false
            v.removePageCutout(added.id)
            let removedOK = v.pageCutoutsCount() == 0 && v.pageCutoutView(id: added.id) == nil

            // Live Cutout protects source tile from Focus Mode suspension, lidding, and .shared power saver.
            let oldPlaces = v.places
            let oldFull = v.full
            let oldFocus = v.focus
            let oldSlotA = ta.slot
            let oldSlotB = tb.slot
            v.places = [
                CGRect(x: 2000, y: 100, width: 1200, height: 800),
                CGRect(x: 3300, y: 100, width: 1200, height: 800),
            ]
            ta.slot = 0
            tb.slot = 0
            ta.staged = true
            tb.staged = true
            ta.region = v.places[0]
            tb.region = v.places[0]
            ta.paused = nil
            tb.paused = nil
            let liveCut = v.addPageCutout(tileID: ta.id, normRect: norm!, title: "Live Metric")!
            let liveCutView = v.pageCutoutView(id: liveCut.id)!
            let splitSlotsOK = (ta.slot % v.places.count) != (tb.slot % v.places.count)
            v.focus = tb
            v.full = (tb.id, tb.size)
            v.cam = v.tileView(tb)
            v.updateLOD(force: true)
            let staysLiveInFocus = ta.paused == nil && ta.wanted.fps > 0 && v.lids[ta.id] == nil
            ta.paused = .shared
            v.syncPageCutouts()
            let pausedA11y = liveCutView.accessibilityLabel()?.hasPrefix("Paused cutout of ") == true
            ta.paused = nil
            v.syncPageCutouts()
            let liveA11y = liveCutView.accessibilityLabel()?.hasPrefix("Live cutout of ") == true
            v.removePageCutout(liveCut.id)
            v.full = oldFull
            v.focus = oldFocus
            v.places = oldPlaces
            ta.slot = oldSlotA
            tb.slot = oldSlotB
            ok(
                "Live Cutout reserves distinct slot, stays live in Focus Mode, and updates accessibility state",
                splitSlotsOK && staysLiveInFocus && pausedA11y && liveA11y)

            // Crop overlay dimension badge updates and Esc/Cancel clears overlay.
            v.cam = Camera(scale: 0.8, offset: CGPoint(x: 600, y: 400))
            v.apply()
            v.startCutoutCrop(for: ta)
            let cropActive = v.isCutoutCropActive
            v.cutoutCropOverlay()?.setSelectionForTest(CGRect(x: 200, y: 200, width: 160, height: 120))
            let badgeOK = v.cutoutCropOverlay()?.testBadgeString.contains("160") == true
            v.cancelCutoutCrop()
            let cropCleared = !v.isCutoutCropActive
            ok(
                "page cutout normalizes y-down crops, reuses tile IOSurface contentsRect with zero streams, persists, and hides on conceal/close",
                normOK && clampOK && composeOK && loaded == [added] && reusesContents && rectsMatch
                    && visibleAtRest && hiddenWhenConcealed && shownAfterReveal && hiddenWhenClosing
                    && removedOK && cropActive && badgeOK && cropCleared)

            // 2. Watch for Changes: .anyChange, .untilStill, auto-disarm, 256->64 band folding, zero-work when unarmed.
            var engine = PageWatchEngine()
            let base64 = [UInt64](repeating: 11, count: 64)
            let same64 = base64
            var diff1 = base64
            diff1[0] = 99
            var diff3 = base64
            diff3[0] = 99
            diff3[10] = 88
            diff3[20] = 77
            let unarmedEvent = engine.evaluate(tileID: 9101, digest: diff3, at: 1.0)
            let unarmedTickEmpty = engine.tick(at: 10.0).isEmpty

            engine.arm(tileID: 9101, mode: .anyChange, baseline: base64, at: 1.0)
            let ignoreNoise = engine.evaluate(tileID: 9101, digest: diff1, at: 1.5) == .none
            let anyFired = engine.evaluate(tileID: 9101, digest: diff3, at: 2.0) == .changed
            let disarmedAfterAny = engine.isEmpty

            engine.arm(tileID: 9102, mode: .untilStill, baseline: base64, at: 10.0)
            let stillNoChange = engine.evaluate(tileID: 9102, digest: same64, at: 15.0) == .none
            let sawMotion = engine.evaluate(tileID: 9102, digest: diff3, at: 16.0) == .none
            let tooEarlyTick = engine.tick(at: 17.5).isEmpty
            let settledTick = engine.tick(at: 18.1)
            let settledOK =
                settledTick.count == 1 && settledTick[0].tileID == 9102 && settledTick[0].event == .settled
            let disarmedAfterSettle = engine.isEmpty
            let folded256 = PageWatchEngine.foldTo64Bands((0..<256).map { UInt64($0) })
            let foldOK = folded256.count == 64

            // CanvasView integration: arm, evaluate frame change -> auto-disarm, clear on conceal.
            v.togglePageWatch(for: ta, mode: .anyChange)
            let armedOnCanvas = v.isWatchingPage(ta.id) && v.armedPageWatchCount == 1
            v.evaluatePageWatchFrame(tile: ta, digest: base64, at: 1.0)
            let stillArmedOnBase = v.isWatchingPage(ta.id)
            v.evaluatePageWatchFrame(tile: ta, digest: diff3, at: 1.5)
            let autoDisarmedOnCanvas = !v.isWatchingPage(ta.id) && v.armedPageWatchCount == 0
            v.togglePageWatch(for: tb, mode: .untilStill)
            tb.paused = .concealed
            v.handlePageWatchTick(at: 2.0)
            let clearedOnConceal = !v.isWatchingPage(tb.id)
            tb.paused = nil
            ok(
                "page watch enforces zero-work when unarmed, handles anyChange/untilStill transitions with 256->64 folding, and auto-disarms on fire/conceal",
                unarmedEvent == .none && unarmedTickEmpty && ignoreNoise && anyFired && disarmedAfterAny
                    && stillNoChange && sawMotion && tooEarlyTick && settledOK && disarmedAfterSettle
                    && foldOK && armedOnCanvas && stillArmedOnBase && autoDisarmedOnCanvas && clearedOnConceal)

            // 3. Live Wipe Compare: ratio clamping, 50% magnetic detent, arrow key nudge ±5%, zero-stream reuse.
            var wipe = WipeCompareState(leftID: ta.id, rightID: tb.id, ratio: 0.50)
            let clampedLow = WipeCompareState.clampRatio(-0.5)
            let clampedHigh = WipeCompareState.clampRatio(1.4)
            let snappedMid = WipeCompareState.ratio(forX: 503, inWidth: 1000, snap: true)
            let freeMid = WipeCompareState.ratio(forX: 503, inWidth: 1000, snap: false)
            wipe.nudge(by: WipeCompareState.arrowStep)
            let nudgedRight = abs(wipe.ratio - 0.55) < 0.001
            wipe.swap()
            let swappedOK = wipe.leftID == tb.id && wipe.rightID == ta.id

            v.startWipeCompare(left: ta, right: tb)
            let overlay = v.wipeCompareOverlay
            let leftArrow = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 123)!
            let rightArrow = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124)!
            let escKey = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!
            _ = overlay?.handleKey(rightArrow)
            let keyRightOK = abs((overlay?.testRatio ?? 0) - 0.55) < 0.001 && overlay?.testPctText == "55%"
            _ = overlay?.handleKey(leftArrow)
            let keyLeftOK = abs((overlay?.testRatio ?? 0) - 0.50) < 0.001
            let escHandled = v.handleWipeCompareKey(escKey)
            let wipeDismissed = v.wipeCompareOverlay == nil
            ok(
                "wipe compare clamps divider, applies magnetic 50% detent, nudges +/-5% with arrows, swaps cleanly, and exits on Escape",
                clampedLow == WipeCompareState.minRatio && clampedHigh == WipeCompareState.maxRatio
                    && snappedMid.snapped && snappedMid.ratio == 0.50 && !freeMid.snapped
                    && nudgedRight && swappedOK && keyRightOK && keyLeftOK && escHandled && wipeDismissed)

            // 4. Option-Hover Quick Peek: Overview zoom < 0.65 gate, inside/mini/modal/drag exclusions, viewport clamping.
            let okOverview = QuickPeekPolicy.isEligible(
                optionHeld: true, camScale: 0.45, insideActive: false, overMini: false, dragging: false,
                modalOpen: false, renaming: false, wipeActive: false, cutoutCropActive: false,
                tileExists: true, tileConcealed: false)
            let blockedZoom = !QuickPeekPolicy.isEligible(
                optionHeld: true, camScale: 0.65, insideActive: false, overMini: false, dragging: false,
                modalOpen: false, renaming: false, wipeActive: false, cutoutCropActive: false,
                tileExists: true, tileConcealed: false)
            let blockedInside = !QuickPeekPolicy.isEligible(
                optionHeld: true, camScale: 0.45, insideActive: true, overMini: false, dragging: false,
                modalOpen: false, renaming: false, wipeActive: false, cutoutCropActive: false,
                tileExists: true, tileConcealed: false)
            let blockedMini = !QuickPeekPolicy.isEligible(
                optionHeld: true, camScale: 0.45, insideActive: false, overMini: true, dragging: false,
                modalOpen: false, renaming: false, wipeActive: false, cutoutCropActive: false,
                tileExists: true, tileConcealed: false)
            let blockedNoOption = !QuickPeekPolicy.isEligible(
                optionHeld: false, camScale: 0.45, insideActive: false, overMini: false, dragging: false,
                modalOpen: false, renaming: false, wipeActive: false, cutoutCropActive: false,
                tileExists: true, tileConcealed: false)
            let clampedPeek = QuickPeekPolicy.previewFrame(
                for: CGRect(x: 10, y: 10, width: 120, height: 80), tileAspect: 1.5,
                in: CGRect(x: 0, y: 0, width: 1440, height: 900))
            let peekInBounds =
                clampedPeek.minX >= 24 && clampedPeek.minY >= 24
                && clampedPeek.maxX <= 1416 && clampedPeek.maxY <= 872

            v.cam = Camera(scale: 0.40, offset: CGPoint(x: 600, y: 500))
            v.apply()
            let tileRect = v.cam.toView(ta.layer.frame)
            let tileCenter = CGPoint(x: tileRect.midX, y: tileRect.midY)
            // Verify 90 ms hold gate: zero flash at 0 ms, opens after >= 90 ms, dismisses on release.
            v.updateQuickPeek(at: tileCenter, optionHeld: true)
            let noInstantFlash = v.quickPeekOverlay == nil
            RunLoop.main.run(until: Date().addingTimeInterval(0.13))
            let peekShown = v.quickPeekOverlay?.tileID == ta.id
            v.updateQuickPeek(at: tileCenter, optionHeld: false)
            let peekDismissed = v.quickPeekOverlay == nil
            ok(
                "quick peek enforces Overview zoom < 0.65, 90ms hold gate, excludes inside/PiP Option-drag/optionless states, clamps to viewport, and dismisses on release",
                okOverview && blockedZoom && blockedInside && blockedMini && blockedNoOption
                    && peekInBounds && noInstantFlash && peekShown && peekDismissed)

            // 5. Cross-Browser Switch In Place (geometry preservation, stack/split slot, timeout rollback).
            let swA = v.add(
                id: 9501, window: nil2(), size: CGSize(width: 1120, height: 760),
                centre: CGPoint(x: 420, y: -260), appearing: false)
            let swB = v.add(
                id: 9502, window: nil2(), size: CGSize(width: 900, height: 760),
                centre: CGPoint(x: 1500, y: -260), appearing: false)
            let swC = v.add(
                id: 9503, window: nil2(), size: CGSize(width: 1120, height: 760),
                centre: CGPoint(x: 2600, y: -260), appearing: false)
            swA.zoom = 0.75
            swA.tabTitle = "Example Page"
            v.tileColours[String(swA.id)] = "Blue"
            v.tileNames[String(swA.id)] = "Docs"
            v.piles = [[swA.id, swB.id]]
            let origSplit = SplitPair(
                left: swA.id, right: swB.id, leftWas: swA.size, rightWas: swB.size,
                leftZoom: 0.75, rightZoom: 1, ratio: .wideLeft)
            v.splits = [origSplit]
            let fakeBrowser = BrowserDescriptor(
                bundleID: "com.apple.Safari", shortName: "Safari", fullName: "Safari",
                engine: .webkit, privateLabel: "Private",
                url: URL(fileURLWithPath: "/Applications/Safari.app"), isRunning: false, pid: nil)
            let swapURL = URL(string: "https://example.org/guide")!
            let webHidden = !CrossBrowserPolicy.canOfferSwitch(isWeb: true, isConcealed: false)
            let concealedHidden = !CrossBrowserPolicy.canOfferSwitch(isWeb: false, isConcealed: true)
            let validURL = CrossBrowserPolicy.validatedSwitchURL("example.org/docs") != nil
            let badJSURL = CrossBrowserPolicy.validatedSwitchURL("javascript:alert(1)") == nil
            v.testBeginPendingSwap(tile: swA, target: fakeBrowser, url: swapURL, timeout: 0.08)
            let overlayMounted = v.testOverlayCount(for: swA.id) == 1
            let pendingCaptured = v.pendingBrowserSwap(for: swA.id)
            let swapCompleted = v.completeBrowserSwap(sourceID: swA.id, arrivedTile: swC, closeSource: false)
            let geoPreserved =
                abs(swC.layer.position.x - 420) < 1 && abs(swC.layer.position.y + 260) < 1
                && abs(swC.size.width - 1120) < 1 && abs(swC.size.height - 760) < 1
                && abs(swC.zoom - 0.75) < 0.001
                && v.tileColours[String(swC.id)] == "Blue"
                && v.tileNames[String(swC.id)] == "Docs"
                && v.piles == [[swC.id, swB.id]]
                && v.splits.first?.left == swC.id && v.splits.first?.ratio == .wideLeft
                && v.pendingBrowserSwap(for: swA.id) == nil
            // Timeout rollback restores old tile cleanly without removing it.
            swA.layer.opacity = 0.4
            v.testBeginPendingSwap(tile: swA, target: fakeBrowser, url: swapURL, timeout: 0.05)
            let swapDeadline = Date().addingTimeInterval(1.0)
            while v.pendingBrowserSwap(for: swA.id) != nil && Date() < swapDeadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            let rolledBack =
                v.pendingBrowserSwap(for: swA.id) == nil
                && v.testOverlayCount(for: swA.id) == 0
                && abs(swA.layer.opacity - 1.0) < 0.001
                && v.tiles[swA.id] === swA
            ok(
                "switch browser preserves exact geometry/zoom/colour/name/stack/split, validates URLs, and rolls back on timeout",
                webHidden && concealedHidden && validURL && badJSURL && overlayMounted
                    && pendingCaptured != nil && swapCompleted && geoPreserved && rolledBack)

            // 6. Proportional linked scroll scaling, loop guard, and SplitSeamView a11y + zero polling timer.
            let lsA = v.add(
                id: 9601, window: nil2(), size: CGSize(width: 800, height: 600), centre: .zero, appearing: false)
            let lsB = v.add(
                id: 9602, window: nil2(), size: CGSize(width: 800, height: 1200), centre: .zero, appearing: false)
            v.piles = [[lsA.id, lsB.id]]
            v.splits = [
                SplitPair(
                    left: lsA.id, right: lsB.id, leftWas: lsA.size, rightWas: lsB.size,
                    leftZoom: 1, rightZoom: 1, ratio: .even)
            ]
            let scaleUp = CanvasView.scaledLinkedScrollDelta(deltaY: 100, fromHeight: 600, toHeight: 1200)
            let scaleZero = CanvasView.scaledLinkedScrollDelta(deltaY: 100, fromHeight: 0, toHeight: 1200)
            var forwardedEvents: [(CGWindowID, CGFloat)] = []
            var reentryAttempt = false
            v.setLinkedScrollHook { tid, dy in
                forwardedEvents.append((tid, dy))
                if !reentryAttempt {
                    reentryAttempt = true
                    _ = v.forwardLinkedScroll(deltaY: dy, from: lsB)
                }
            }
            let offIgnored = v.forwardLinkedScroll(deltaY: 50, from: lsA) == 0
            let toggledOn = v.toggleLinkedScroll()
            let fwdDelta = v.forwardLinkedScroll(deltaY: 100, from: lsA)
            let loopGuarded = forwardedEvents.count == 1 && forwardedEvents[0].0 == lsB.id && abs(fwdDelta - 200) < 0.01
            _ = v.toggleLinkedScroll()
            v.setLinkedScrollHook(nil)
            let seam = SplitSeamView(frame: NSRect(x: 0, y: 0, width: SplitSeamView.viewWidth, height: 900))
            seam.setTitles(left: "Left Doc", right: "Right Doc")
            seam.setLinkedScroll(true)
            let a11yOK =
                seam.testPill.accessibilityRole() == .group
                && seam.testPill.accessibilityLabel() == "Split controls"
                && seam.testLeftTitlePill.accessibilityRole() == .group
                && seam.testRightTitlePill.accessibilityRole() == .group
                && seam.testLeftCloseBtn.accessibilityRole() == .button
                && seam.testLeftCloseBtn.accessibilityLabel()?.contains("Left Doc") == true
                && seam.testRightCloseBtn.accessibilityLabel()?.contains("Right Doc") == true
                && seam.testLinkedScrollBtn.accessibilityRole() == .checkBox
                && (seam.testLinkedScrollBtn.accessibilityValue() as? Int) == 1
                && seam.testReloadBtn.accessibilityRole() == .button
                && !seam.testHasPollingTimer
            ok(
                "linked scroll scales proportionally with re-entrancy guard and SplitSeamView exposes full VO metadata with zero polling timer",
                abs(scaleUp - 200) < 0.01 && scaleZero == 0 && offIgnored && toggledOn && loopGuarded && a11yOK)

            // 7. FilterLens matching/dimming, dimmed click clears lens, SmartLinkOpening dedup.
            let fl1 = v.add(
                id: 9701, window: nil2(), size: CGSize(width: 800, height: 600), centre: CGPoint(x: 0, y: 0),
                appearing: false)
            let fl2 = v.add(
                id: 9702, window: nil2(), size: CGSize(width: 800, height: 600), centre: CGPoint(x: 1200, y: 0),
                appearing: false)
            fl1.profile = "Work"
            fl1.incognito = false
            fl2.profile = "Personal"
            fl2.incognito = true
            let lenses = FilterLens.availableLenses(for: [
                (bundleID: "com.google.Chrome", profile: "Work", isPrivate: false),
                (bundleID: "com.google.Chrome", profile: "Personal", isPrivate: false),
                (bundleID: "com.apple.Safari", profile: nil, isPrivate: true),
            ])
            let lensesOK =
                lenses.first == .all
                && lenses.contains(.browser("com.google.Chrome"))
                && lenses.contains(.browser("com.apple.Safari"))
                && lenses.contains(.profile("Work"))
                && lenses.contains(.profile("Personal"))
                && lenses.contains(.privateOnly)
            let hcDimOK =
                abs(FilterLens.dimOpacity(matches: true, highContrast: false) - 1.0) < 0.001
                && abs(FilterLens.dimOpacity(matches: false, highContrast: false) - 0.22) < 0.001
                && abs(FilterLens.dimOpacity(matches: false, highContrast: true) - 0.15) < 0.001
            v.setFilterLens(.privateOnly, announce: false)
            let dimmedApplied =
                abs(fl1.layer.opacity - FilterLens.dimOpacity(matches: false)) < 0.01
                && abs(fl2.layer.opacity - 1.0) < 0.01
            let clearedByClick = v.handleDimmedTileClick(fl1)
            let restoredOpacity = v.activeFilterLens == .all && abs(fl1.layer.opacity - 1.0) < 0.01
            let cands = [
                OpenTabCandidate(
                    tileID: fl1.id, tabIndex: 2, url: "https://www.example.com/docs/?a=1#section", title: "Docs"),
                OpenTabCandidate(tileID: fl2.id, tabIndex: 0, url: "https://example.org/", title: "Home"),
            ]
            let dedupHit1 = SmartLinkOpening.findOpenTabMatch(
                for: URL(string: "https://example.com/docs?a=1")!, in: cands)
            let dedupHit2 = SmartLinkOpening.findOpenTabMatch(
                for: URL(string: "HTTPS://EXAMPLE.ORG:443#top")!, in: cands)
            let dedupMiss = SmartLinkOpening.findOpenTabMatch(
                for: URL(string: "https://example.com/other")!, in: cands)
            var openedNew = false
            let focusHit = v.openOrFocusURL(
                URL(string: "https://example.com/docs?a=1#intro")!, candidates: cands
            ) { _ in openedNew = true }
            var openedMiss = false
            _ = v.openOrFocusURL(URL(string: "https://example.net/new")!, candidates: cands) { _ in openedMiss = true }
            ok(
                "filter lenses apply CALayer.opacity dimming, clicking a dimmed tile clears the lens, and SmartLinkOpening deduplicates normalized URLs",
                lensesOK && hcDimOK && dimmedApplied && clearedByClick && restoredOpacity
                    && dedupHit1?.tileID == fl1.id && dedupHit1?.tabIndex == 2
                    && dedupHit2?.tileID == fl2.id && dedupMiss == nil
                    && focusHit?.tileID == fl1.id && !openedNew && openedMiss)

            // 8. Real hitTest/onBars on 5 overlays, FocusHandoff wakeMinimized->stage
            // round-trip & prevBundleID, CanvasZones shadow/strip sync, FilterLens hidden stack cards, SplitSeamView
            // non-clipping stacked title pills, parsePastedURLs order+balanced parens, savedPlaceCompatible domains.
            v.cam = Camera(scale: 0.50, offset: CGPoint(x: 400, y: 400))
            v.apply()
            let cutAdded = v.addPageCutout(
                tileID: ta.id, normRect: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.4), title: "Hit Cutout")!
            let cutView = v.pageCutoutView(id: cutAdded.id)!
            let cutPt = CGPoint(x: cutView.frame.midX, y: cutView.frame.midY)
            let hitCutout =
                (v.hitTest(cutPt) === cutView || v.hitTest(cutPt)?.isDescendant(of: cutView) == true)
                && v.onBars(cutPt)
            v.removePageCutout(cutAdded.id)

            v.startCutoutCrop(for: ta)
            let cropOv = v.cutoutCropOverlay()!
            let cropPt = CGPoint(x: cropOv.frame.midX, y: cropOv.frame.midY)
            let hitCrop =
                (v.hitTest(cropPt) === cropOv || v.hitTest(cropPt)?.isDescendant(of: cropOv) == true)
                && v.onBars(cropPt)
            v.cancelCutoutCrop()

            v.startWipeCompare(left: ta, right: tb)
            let wipeOv = v.wipeCompareOverlay!
            let wipePt = CGPoint(x: wipeOv.frame.midX, y: wipeOv.frame.midY)
            let hitWipe =
                (v.hitTest(wipePt) === wipeOv || v.hitTest(wipePt)?.isDescendant(of: wipeOv) == true)
                && v.onBars(wipePt)
            v.dismissWipeCompare()

            v.togglePageWatch(for: ta, mode: .anyChange)
            v.syncPageWatchBadges()
            let watchBadge = v.pageWatchBadge(for: ta.id)!
            let watchPt = CGPoint(x: watchBadge.frame.midX, y: watchBadge.frame.midY)
            let hitWatch =
                !watchBadge.isHidden
                && (v.hitTest(watchPt) === watchBadge || v.hitTest(watchPt)?.isDescendant(of: watchBadge) == true)
                && v.onBars(watchPt)
                && v.stateMarkKey(ta) == "watch"
            v.clearPageWatch(for: ta.id)

            v.cam = Camera(scale: 0.40, offset: CGPoint(x: 600, y: 500))
            v.apply()
            let qpRect = v.cam.toView(ta.layer.frame)
            v.updateQuickPeek(at: CGPoint(x: qpRect.midX, y: qpRect.midY), optionHeld: true, holdDelay: 0)
            let qpOv = v.quickPeekOverlay!
            let qpPt = CGPoint(x: qpOv.frame.midX, y: qpOv.frame.midY)
            let hitPeek =
                (v.hitTest(qpPt) === qpOv || v.hitTest(qpPt)?.isDescendant(of: qpOv) == true)
                && v.onBars(qpPt)
            v.dismissQuickPeek()
            ok(
                "review P0 #1: CanvasView.hitTest and onBars accept CutoutCropOverlay, PageCutoutView, WipeCompareOverlay, QuickPeekOverlay, and PageWatchBadge",
                hitCutout && hitCrop && hitWipe && hitWatch && hitPeek)

            // FocusHandoff: wakeMinimizedThenJump does not burn cooldown before stage completes,
            // consumePendingHandoff retains unexpired handoff while tile hasn't arrived yet, and prevFrontBundleIDOverride works.
            let minTile = v.add(
                id: 9701, window: nil2(), size: CGSize(width: 900, height: 600),
                centre: CGPoint(x: 3200, y: 0), appearing: false)
            minTile.paused = .minimized
            minTile.staged = false
            let nowT = CACurrentMediaTime()
            v.applyHandoffDecision(
                .wakeMinimizedThenJump(minTile.id), pid: nil, reason: .externalActivation, now: nowT)
            let noPrematureCooldown = !v.focusSuppressor.isInCooldown(tileID: minTile.id, now: nowT + 0.05)
            minTile.paused = nil
            minTile.staged = true
            v.consumePendingStageHandoff(for: minTile)
            let jumpedAfterStage = v.focusSuppressor.isInCooldown(tileID: minTile.id, now: CACurrentMediaTime())
            v.pendingHandoff = PendingHandoff(
                tileID: 99_999, pid: nil, reason: .externalNewWindow, at: CACurrentMediaTime())
            v.consumePendingHandoff()
            let retainedMissingPending = v.pendingHandoff?.tileID == 99_999
            v.pendingHandoff = nil
            let launcherCtx = v.handoffContext(
                for: ta.id, targetPID: nil, reason: .externalActivation, awayFromYou: false, userChangedApp: false,
                prevFrontBundleIDOverride: "com.apple.Spotlight")
            let prevBidPassed = launcherCtx.prevFrontBundleID == "com.apple.Spotlight"
            ok(
                "review P0 #2/#3: FocusHandoff preserves wakeMinimized->stage jump, retains pendingHandoff for arriving tiles, and passes prevBundleID",
                noPrematureCooldown && jumpedAfterStage && retainedMissingPending && prevBidPassed)

            // CanvasZones move syncs shadow/strip with layer.position.
            let zDefaults = MemoryDefaults()
            v.setZoneStore(CanvasZoneStore(defaults: zDefaults))
            let zTile = v.add(
                id: 9702, window: nil2(), size: CGSize(width: 600, height: 400),
                centre: CGPoint(x: 5000, y: 1000), appearing: false)
            let zone = v.createZone(named: "SyncZone", colorIndex: 0, around: [zTile])
            _ = v.moveZone(id: zone.id, by: CGPoint(x: 150, y: -80), undoable: false)
            let zoneShadowSynced =
                abs(zTile.layer.position.x - 5150) < 0.5 && abs(zTile.layer.position.y - 920) < 0.5
                && abs(zTile.shadow.position.x - zTile.layer.position.x) < 0.5
                && abs(zTile.shadow.position.y - zTile.layer.position.y) < 0.5
            ok(
                "review P0 #6: CanvasZones moveZone syncs tile shadow and strip positions with tile layer",
                zoneShadowSynced)

            // FilterLens skips hidden stack cards (`isHiddenCard`).
            let stTop = v.add(
                id: 9703, window: nil2(), size: CGSize(width: 600, height: 400),
                centre: CGPoint(x: 6200, y: 0), appearing: false)
            let stBuried = v.add(
                id: 9704, window: nil2(), size: CGSize(width: 600, height: 400),
                centre: CGPoint(x: 6200, y: 0), appearing: false)
            v.piles = [[stTop.id, stBuried.id]]
            v.layPiles()
            stBuried.layer.opacity = 0
            stBuried.strip.opacity = 0
            v.setFilterLens(.all, announce: false)
            let buriedKeptHidden = stBuried.layer.opacity == 0 && stBuried.strip.opacity == 0
            v.piles = []
            ok(
                "review P1: FilterLens never exposes buried stack cards when updating lens opacity",
                buriedKeptHidden)

            // SplitSeamView title pills stack above pill strictly inside 0...524 bounds.
            let seamCheck = SplitSeamView(frame: NSRect(x: 0, y: 0, width: SplitSeamView.viewWidth, height: 800))
            seamCheck.setTitles(left: "Long Documentation Page Title", right: "Another Very Long Page Title")
            seamCheck.testSetShown(true)
            seamCheck.relayout()
            let lpF = seamCheck.testLeftTitlePill.frame
            let rpF = seamCheck.testRightTitlePill.frame
            let pillF = seamCheck.testPill.frame
            let seamNoClip =
                lpF.minX >= 0 && rpF.maxX <= SplitSeamView.viewWidth
                && lpF.maxX < rpF.minX
                && lpF.minY >= pillF.maxY + 5 && rpF.minY >= pillF.maxY + 5
            ok(
                "review UI P0 #1: SplitSeamView title pills stack above control pill with zero horizontal clipping",
                seamNoClip)

            // SplitSeamView stays center-only (excluding top 14 pt for FocusGrabberView) and keeps
            // title pills cleanly above the centered control pill, plus exposes moreBtn.
            let seamOptA = SplitSeamView(frame: NSRect(x: 0, y: 0, width: SplitSeamView.viewWidth, height: 800))
            seamOptA.setTitles(left: "Left Pane", right: "Right Pane")
            seamOptA.relayout()
            let excludesTopOK =
                !seamOptA.takes(NSPoint(x: seamOptA.bounds.midX, y: seamOptA.bounds.height - 6))
                && seamOptA.takes(NSPoint(x: seamOptA.bounds.midX, y: seamOptA.bounds.midY))
            seamOptA.pointer(at: NSPoint(x: seamOptA.bounds.midX, y: seamOptA.bounds.midY))
            let centerPillF = seamOptA.testPill.frame
            let centerLeftF = seamOptA.testLeftTitlePill.frame
            let centerStackedOK =
                seamOptA.shown && centerLeftF.minY >= centerPillF.maxY + 4
                && abs(centerPillF.midX - seamOptA.bounds.midX) < 1
                && centerLeftF.maxY <= seamOptA.bounds.midY - SplitSeamView.Hold.held.size.height / 2
            let moreA11yOK =
                seamOptA.testMoreBtn.accessibilityRole() == .button
                && seamOptA.testMoreBtn.accessibilityLabel() == Copy.Tip.more
            seamOptA.resetForReuse()
            ok(
                "SplitSeamView Option A excludes top 14 pt, keeps center pill and title pills stacked above, and exposes moreBtn",
                excludesTopOK && centerStackedOK && moreA11yOK)

            // Live Split Focus mounts unified top-center FocusGrabberView at zPosition 6 (8 pt height) and reveals
            // the Canvas Command Pill above SplitSeamView.
            UserDefaults.standard.setVolatileDomain(
                ["theme": "Graphite", "toolbarPlace": "Top", "topGrabber": true], forName: UserDefaults.argumentDomain)
            let spView = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
            spView.wantsLayer = true
            spView.makeMap()
            spView.piles = []
            spView.places = [
                CGRect(x: 4000, y: 4000, width: 1728, height: 1085),
                CGRect(x: 6000, y: 4000, width: 1728, height: 1085),
            ]
            let spLeft = spView.add(
                id: 9801, window: nil2(), size: CGSize(width: 1400, height: 900),
                centre: CGPoint(x: 0, y: 0), appearing: false)
            let spRight = spView.add(
                id: 9802, window: nil2(), size: CGSize(width: 1400, height: 900),
                centre: CGPoint(x: 1900, y: 0), appearing: false)
            spLeft.staged = true
            spRight.staged = true
            spView.name(spLeft)
            spView.name(spRight)
            if let spPair = spView.makeSplit(spLeft, spRight, .even, mid: spLeft.layer.position) {
                spView.openSplit(spPair, on: spLeft)
                spView.fly = nil
                spView.layoutSplitPair(spPair, animated: false)
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                spView.fadeBars()
                let spGrabberOK =
                    spView.topGrabberMode == .commandPill
                    && spView.focusGrabber != nil
                    && spView.focusGrabber?.isHidden == false
                    && spView.focusGrabber?.frame.height == 8
                    && (spView.focusGrabber?.layer?.zPosition ?? 0) == 6
                spView.activateTopGrabber()
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                let spTb = spView.toolbar
                let spTbHitOK =
                    spView.barsNear
                    && (spTb?.alphaValue ?? 0) > 0.99
                    && (spTb?.layer?.zPosition ?? 0) > (spView.splitSeam?.layer?.zPosition ?? 99)
                    && spTb.map({
                        spView.hitTest(NSPoint(x: $0.frame.midX, y: $0.frame.midY))?.isDescendant(of: $0) == true
                    }) == true
                spView.barsNear = false
                spView.fadeBars()
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                let spRestoredOK = spView.focusGrabber != nil && spView.focusGrabber?.isHidden == false

                // Smooth 120 Hz coupled SplitGlide: zero gap on every intermediate frame, mid-flight retarget,
                // exact settle, and instant snap under calm (motion: false).
                spView.setSplitRatio(.wideLeft)
                var glideGapOK = spView.splitState.glide != nil
                var glideSawMid = false
                let evenX = spView.halves(.even).left.width + SplitSeamView.seamWidth / 2
                let wideLeftX = spView.halves(.wideLeft).left.width + SplitSeamView.seamWidth / 2
                var lastX: CGFloat = evenX
                for step in 0..<8 {
                    _ = spView.testStepSplitGlide(dt: 1.0 / 120.0)
                    let lf = spLeft.layer.frame
                    let rf = spRight.layer.frame
                    let relX = lf.width + SplitSeamView.seamWidth / 2
                    let seamMid = spView.splitSeam?.frame.midX ?? -1
                    let wantSeamMid = spView.splitState.glide.map { ($0.rimX + relX * $0.k).rounded() } ?? seamMid
                    if abs((lf.maxX + SplitSeamView.seamWidth) - rf.minX) > 1 || abs(seamMid - wantSeamMid) > 1.5 {
                        glideGapOK = false
                    }
                    lastX = relX
                    if step == 4 {
                        glideSawMid = relX > evenX && relX < wideLeftX
                    }
                }
                spView.setSplitRatio(.wideRight)
                let retargetNoJump =
                    spView.splitState.glide.map { abs($0.x - lastX) <= 1.5 } == true
                var retargetDone = false
                for _ in 0..<180 {
                    if spView.testStepSplitGlide(dt: 1.0 / 120.0) {
                        retargetDone = true
                        break
                    }
                }
                let finalTarget = spView.halves(.wideRight).left.width
                let settledOK =
                    retargetDone && spView.splitState.glide == nil
                    && abs(spLeft.layer.frame.width - finalTarget) <= 1
                UserDefaults.standard.setVolatileDomain(
                    ["theme": "Graphite", "toolbarPlace": "Top", "topGrabber": true, "motion": false],
                    forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                spView.setSplitRatio(.even)
                let calmSnapOK =
                    spView.splitState.glide == nil
                    && abs(spLeft.layer.frame.width - spView.halves(.even).left.width) <= 1
                UserDefaults.standard.setVolatileDomain(
                    ["theme": "Graphite", "toolbarPlace": "Top", "topGrabber": true, "motion": true],
                    forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                ok(
                    "Split Focus ratio changes glide smoothly on coupled spring with 0 px gap, velocity-safe retarget, and calm snap",
                    glideGapOK && glideSawMid && retargetNoJump && settledOK && calmSnapOK)

                // PageFull originating from Split keeps its capture rate even while a hidden SplitSeamView remains
                // attached and splitPair is temporarily nil.
                spView.focus = spLeft
                spView.page = (spLeft.id, spLeft.size, true)
                spView.splitPair = nil
                spView.splitSeam?.isHidden = true
                spView.cam = spView.tileView(spLeft)
                spView.updateLOD(force: true)
                let splitPageFullRateOK = spLeft.wanted.fps >= min(spView.effectiveMaxHz, 60)
                spView.page = nil

                // PageFull originating from a stacked hidden card also keeps >= 60 fps.
                let stView = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
                stView.wantsLayer = true
                stView.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1085)]
                let stTop = stView.add(
                    id: 9811, window: nil2(), size: CGSize(width: 1400, height: 900),
                    centre: CGPoint(x: 0, y: 0), appearing: false)
                let stCard = stView.add(
                    id: 9812, window: nil2(), size: CGSize(width: 1400, height: 900),
                    centre: CGPoint(x: 0, y: 0), appearing: false)
                stView.piles = [[stTop.id, stCard.id]]
                stView.focus = stCard
                stView.page = (stCard.id, stCard.size, true)
                stView.cam = stView.tileView(stCard)
                stView.updateLOD(force: true)
                let stackPageFullRateOK = stCard.wanted.fps >= min(stView.effectiveMaxHz, 60)
                ok(
                    "PageFull from Split or Stack never drops capture rate to 1 fps",
                    splitPageFullRateOK && stackPageFullRateOK)

                spView.endSplitPair(animated: false)
                ok(
                    "Split Focus mounts unified top-center grabber above seam and reveals Command Pill on activation",
                    spGrabberOK && spTbHitOK && spRestoredOK)
            } else {
                ok(
                    "Split Focus mounts unified top-center grabber above seam and reveals Command Pill on activation",
                    false)
            }

            // parsePastedURLs preserves mixed order and balanced parentheses in Markdown Wikipedia links.
            let mixed =
                "https://first.example.com and [Wiki](https://en.wikipedia.org/wiki/Swift_(programming_language)) then https://third.example.org"
            let parsedMixed = parsePastedURLs(from: mixed)
            let parseOrderOK =
                parsedMixed.count == 3
                && parsedMixed[0].absoluteString == "https://first.example.com"
                && parsedMixed[1].absoluteString == "https://en.wikipedia.org/wiki/Swift_(programming_language)"
                && parsedMixed[2].absoluteString == "https://third.example.org"
            ok(
                "review P1 #12: parsePastedURLs preserves order on mixed plain+Markdown text and balanced parens in URLs",
                parseOrderOK)

            // savedPlaceCompatible rejects same-browser domain mismatch after reboot.
            v.savedPlaces["777"] = [100, 100, 1.0, 0, 900, 600]
            v.launchMeta["777"] = LaunchMeta(
                bundleID: "com.google.Chrome", profile: nil, incognito: false, number: 1,
                domain: "github.com", titleTokens: ["github", "reference"], appName: "Google Chrome")
            let domMatch = v.savedPlaceCompatible(
                key: "777", bundleID: "com.google.Chrome", incognito: false, title: "GitHub — Pull Requests")
            let domMismatch = !v.savedPlaceCompatible(
                key: "777", bundleID: "com.google.Chrome", incognito: false, title: "Figma — Design System")
            ok(
                "review P1: savedPlaceCompatible rejects same-browser domain swaps across reboots",
                domMatch && domMismatch)

            // MARK: Switcher, WipeCompare, QuickPeek, Scenes, CanvasZones, AppStates, SmartRules, PageCutout, NewWindowPopover fixes
            func toastTexts(_ view: CanvasView) -> [String] {
                guard let root = view.toast else { return [] }
                var out: [String] = []
                func walk(_ node: NSView) {
                    if let tf = node as? NSTextField, !tf.stringValue.isEmpty { out.append(tf.stringValue) }
                    if let btn = node as? NSButton, !btn.title.isEmpty { out.append(btn.title) }
                    for s in node.subviews { walk(s) }
                }
                walk(root)
                return out
            }
            func clickToastButton(_ view: CanvasView, title: String) -> Bool {
                guard let root = view.toast else { return false }
                func walk(_ node: NSView) -> Bool {
                    if let btn = node as? NSButton, btn.title == title {
                        btn.performClick(nil)
                        return true
                    }
                    for s in node.subviews where walk(s) { return true }
                    return false
                }
                return walk(root)
            }

            // 1. Modal zPosition beats all overlays and openModal dismisses transient overlays.
            v.cam = Camera(scale: 0.45, offset: CGPoint(x: 600, y: 500))
            v.apply()
            let qpR = v.cam.toView(ta.layer.frame)
            v.startCutoutCrop(for: ta)
            v.startWipeCompare(left: ta, right: tb)
            v.updateQuickPeek(at: CGPoint(x: qpR.midX, y: qpR.midY), optionHeld: true, holdDelay: 0)
            v.openSwitcher()
            let modalZOK =
                (v.modal?.backdrop.layer?.zPosition ?? 0) == 60
                && (v.modal?.panel.layer?.zPosition ?? 0) == 61
                && !v.isCutoutCropActive
                && v.wipeCompareOverlay == nil
                && v.quickPeekOverlay == nil
            v.togglePageWatch(for: ta, mode: .anyChange)
            v.syncPageWatchBadges()
            let badgeBelowBackdrop = (v.pageWatchBadge(for: ta.id)?.layer?.zPosition ?? 99) < 60
            v.clearPageWatch(for: ta.id)
            ok(
                "switcher/wb: modal zPosition (60/61) beats overlays, PageWatch badge sits below Backdrop, openModal dismisses transient overlays",
                modalZOK && badgeBelowBackdrop)

            // 2. Switcher aligned labels, pullWindow shortcutCap == nil, Tabs scope command fallback + copy.
            if let sw = v.switcher {
                let titles = Set(sw.allCommands.map(\.title))
                let pullCapNil = sw.allCommands.first(where: { $0.id == "pullWindow" })?.shortcutCap == nil
                let labelsOK =
                    titles.contains("Split with Last Window")
                    && titles.contains("Pin Live Cutout")
                    && titles.contains("Saved Scenes")
                    && pullCapNil
                let wasScope = Settings.shared.string(.switcherScope)
                let wasTabs = Settings.shared.bool(.switcherTabs)
                Settings.shared.set(.switcherTabs, false)
                sw.tabItems = []
                sw.setScope(.tabs, animated: false)
                sw.field.stringValue = "cutout"
                sw.filter()
                let tabsShowsCmd = sw.shownItems.isEmpty && sw.shownCommands.contains(where: { $0.id == "pageCutout" })
                sw.field.stringValue = " "
                sw.filter()
                let tabsScopeCopy = sw.empty.stringValue.contains("Tabs scope")
                Settings.shared.set(.switcherScope, wasScope)
                Settings.shared.set(.switcherTabs, wasTabs)
                ok(
                    "switcher: aligned Command Bar labels, nil pullWindow cap, and Tabs scope keeps matching commands with scope-aware empty copy",
                    labelsOK && tabsShowsCmd && tabsScopeCopy)
            } else {
                ok("switcher: openSwitcher created switcher", false)
            }
            v.closeModal(animated: false, restoreFocus: false)

            // 3. Empty canvas Switcher shows Quick Open / > cue.
            let empView = CanvasView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
            empView.openSwitcher()
            let emptyCueOK =
                empView.switcher?.empty.stringValue.contains("URL") == true
                && empView.switcher?.empty.stringValue.contains(">") == true
            empView.closeModal(animated: false, restoreFocus: false)
            ok("switcher: empty canvas copy hints URL, search, and > actions", emptyCueOK)

            // 4. QuickPeek dismisses via syncQuickPeek() when zoom exits Overview.
            v.cam = Camera(scale: 0.40, offset: CGPoint(x: 600, y: 500))
            v.apply()
            let qpR2 = v.cam.toView(ta.layer.frame)
            v.updateQuickPeek(at: CGPoint(x: qpR2.midX, y: qpR2.midY), optionHeld: true, holdDelay: 0)
            let qpShown = v.quickPeekOverlay != nil
            v.cam = Camera(scale: QuickPeekPolicy.maxOverviewZoom + 0.05, offset: CGPoint(x: 600, y: 500))
            v.syncQuickPeek()
            let qpDismissedOnZoom = v.quickPeekOverlay == nil
            ok(
                "quickPeek: syncQuickPeek dismisses overlay when camera leaves Overview zoom",
                qpShown && qpDismissedOnZoom)

            // 5. WipeCompare keyboard reset (Space/R/0), swap (S), and prior responder restore.
            final class FocusableProbe: NSView {
                override var acceptsFirstResponder: Bool { true }
            }
            let wProbe = CanvasView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
            let wWin = NSWindow(
                contentRect: wProbe.bounds, styleMask: .borderless, backing: .buffered, defer: true)
            wWin.isReleasedWhenClosed = false
            wWin.contentView = wProbe
            let wa = wProbe.add(
                id: 9801, window: nil2(), size: CGSize(width: 600, height: 400),
                centre: CGPoint(x: 300, y: 300), appearing: false)
            let wb = wProbe.add(
                id: 9802, window: nil2(), size: CGSize(width: 600, height: 400),
                centre: CGPoint(x: 900, y: 300), appearing: false)
            let priorBtn = FocusableProbe(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
            wProbe.addSubview(priorBtn)
            let madePrior = wWin.makeFirstResponder(priorBtn)
            wProbe.startWipeCompare(left: wa, right: wb)
            let wipeOv2 = wProbe.wipeCompareOverlay!
            let startLeft = wipeOv2.state.leftID
            if let evR = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15),
                let evS = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1)
            {
                wipeOv2.setRatio(0.25, animated: false)
                _ = wipeOv2.handleKey(evR)
                let resetOK = abs(wipeOv2.state.ratio - 0.50) < 0.01
                _ = wipeOv2.handleKey(evS)
                let swapOK = wipeOv2.state.leftID == wb.id && wipeOv2.state.rightID == startLeft
                wProbe.dismissWipeCompare()
                let restoredPrior = madePrior && wWin.firstResponder === priorBtn
                ok(
                    "wipeCompare: R resets ratio to 50%, S swaps sides, and dismiss restores prior responder",
                    resetOK && swapOK && restoredPrior)
            } else {
                wProbe.dismissWipeCompare()
                ok("wipeCompare: create synthetic key events", false)
            }
            priorBtn.removeFromSuperview()
            wWin.contentView = nil
            wWin.close()

            // 6. CanvasZones shared header geometry at zoom < 0.33, Rename menu item, Undo toast on remove, concealed reconcile.
            let zgDefaults = MemoryDefaults()
            let zgStore = CanvasZoneStore(defaults: zgDefaults)
            v.setZoneStore(zgStore)
            let zTile2 = v.add(
                id: 9750, window: nil2(), size: CGSize(width: 600, height: 400),
                centre: CGPoint(x: 9000, y: 2000), appearing: false)
            let z2 = v.createZone(named: "GeoZone", colorIndex: 1, around: [zTile2])
            let zGeo = zoneHeaderGeometry(zone: z2, camScale: 0.20)
            let headerMatchesGeo =
                abs(zGeo.invScale - 5.0) < 0.001
                && abs(zGeo.headerRect.maxY - (z2.worldRect.maxY - 20)) < 0.01
                && z2.headerRect(camScale: 0.20) == zGeo.headerRect
                && z2.hideButtonRect(camScale: 0.20) == zGeo.hideButtonRect
            v.cam = Camera(scale: 0.20, offset: CGPoint(x: 600, y: 500))
            v.apply()
            let zVisual = z2.visualZone(
                memberMaxY: zTile2.layer.frame.maxY, camScale: 0.20,
                stripPresence: CanvasZone.stripPresence(
                    maxScreenWidth: zTile2.layer.bounds.width * 0.20,
                    maxScreenHeight: zTile2.layer.bounds.height * 0.20))
            let zVisualGeo = zoneHeaderGeometry(zone: zVisual, camScale: 0.20)
            let headerViewPt = v.cam.toView(
                CGRect(x: zVisualGeo.headerRect.midX, y: zVisualGeo.headerRect.midY, width: 1, height: 1)
            ).origin
            let hasRenameItem =
                v.zoneContextMenu(at: headerViewPt)?.items.contains(where: { $0.title.contains("Rename Zone") }) == true
            // Concealed reconciliation when member tile is individually revealed.
            v.toggleZoneConceal(id: z2.id)
            let wasZoneConcealed = v.zoneStore.zone(id: z2.id)?.concealed == true
            v.concealed.remove(String(zTile2.id))
            v.layoutZones()
            let clearedAfterReveal = v.zoneStore.zone(id: z2.id)?.concealed == false
            // Remove + Undo toast restores zone.
            v.removeZone(id: z2.id)
            let removedGone = v.zoneStore.zone(id: z2.id) == nil
            let clickedZoneUndo = clickToastButton(v, title: "Undo")
            let restoredZone = v.zoneStore.zone(id: z2.id)?.name == "GeoZone"
            ok(
                "zones: shared header geometry matches < 0.33 zoom, context menu has Rename Zone, concealed clears on member reveal, remove has Undo",
                headerMatchesGeo && hasRenameItem && wasZoneConcealed && clearedAfterReveal && removedGone
                    && clickedZoneUndo && restoredZone)

            // 7. Scenes: dynamic panel height growth, footer hints, delete Undo toast.
            let scURL = FileManager.default.temporaryDirectory.appendingPathComponent(
                "scenes-test-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: scURL) }
            let scStore = SceneStore(url: scURL)
            v.openScenes(scStore)
            if let sp = v.scenesPanel {
                let h0 = sp.panel.frame.height
                for i in 1...4 {
                    v.saveScene(named: "Scene \(i)", store: scStore)
                }
                sp.show()
                let grew = sp.panel.frame.height > h0
                let footerOK =
                    sp.hintBar.stringValue.contains("\u{2191}\u{2193}")
                    && sp.hintBar.stringValue.contains("empty field")
                let targetID = scStore.scenes[1].id
                let targetName = scStore.scenes[1].name
                v.deleteScene(id: targetID, store: scStore)
                let deletedOK = !scStore.scenes.contains(where: { $0.id == targetID })
                let clickedScUndo = clickToastButton(v, title: "Undo")
                let restoredScOK =
                    scStore.scenes.indices.contains(1) && scStore.scenes[1].id == targetID
                    && scStore.scenes[1].name == targetName
                ok(
                    "scenes: panel grows past 3 rows, footer hints arrows and empty field, deleteScene offers working Undo",
                    grew && footerOK && deletedOK && clickedScUndo && restoredScOK)
            } else {
                ok("scenes: openScenes created panel", false)
            }
            v.closeModal(animated: false, restoreFocus: false)

            // 8. AppStates: companion apps stay .ok when no browser is running.
            let asCompanionOK = appState(AppFacts(installed: true, running: false, tiles: 1)) == .ok
            let asNoChromeOK = appState(AppFacts(installed: true, running: false, tiles: 0)) == .noChrome
            let asNotInstalledOK = appState(AppFacts(installed: false, running: false, tiles: 1)) == .notInstalled
            ok(
                "appStates: companion windows stay visible with no browser running while empty/uninstalled still show cards",
                asCompanionOK && asNoChromeOK && asNotInstalledOK)

            // 9. SmartRules: refusal toast in Split mode, and order-insensitive pile comparison.
            v.splitPair = SplitPair(
                left: ta.id, right: tb.id,
                leftWas: ta.size, rightWas: tb.size, leftZoom: ta.zoom, rightZoom: tb.zoom,
                ratio: .even)
            _ = v.applySmartRules(interactive: true)
            let splitRefusalOK = toastTexts(v).contains(where: { $0.contains("Exit Split") })
            v.splitPair = nil
            ok("smartRules: interactive apply shows refusal toast while in Split mode", splitRefusalOK)

            // 10. CutoutCropOverlay invokes onTooSmall for drags smaller than 80x60 pt.
            let smallCrop = CutoutCropOverlay(
                frame: CGRect(x: 0, y: 0, width: 400, height: 400), tileID: ta.id,
                targetRect: CGRect(x: 0, y: 0, width: 400, height: 400))
            var sawTooSmall = false
            smallCrop.onTooSmall = { sawTooSmall = true }
            smallCrop.setSelectionForTest(CGRect(x: 20, y: 20, width: 40, height: 30))
            smallCrop.commitIfValid()
            var sawZeroTooSmall = false
            smallCrop.onTooSmall = { sawZeroTooSmall = true }
            smallCrop.setSelectionForTest(.zero)
            smallCrop.commitIfValid()
            ok(
                "pageCutout: CutoutCropOverlay reports drags smaller than 80x60 pt without firing on empty click",
                sawTooSmall && !sawZeroTooSmall)

            // 11. NewWindowLauncherModel reports overflow count when capped at 8 search matches.
            let fakeBrowsers = (1...5).map { i in
                BrowserDescriptor(
                    bundleID: "com.example.browser\(i)", shortName: "B\(i)", fullName: "Test Browser \(i)",
                    engine: .chromium, privateLabel: "Private", url: URL(fileURLWithPath: "/Applications"),
                    isRunning: false, pid: nil)
            }
            let nwModel = NewWindowLauncherModel(
                browsers: fakeBrowsers, profiles: [:], webApps: [], openWebAppBundleIDs: [],
                selectedBrowserID: fakeBrowsers[0].bundleID, query: "Test")
            let nwRes = nwModel.searchResultsWithOverflow()
            ok(
                "newWindowPopover: searchResultsWithOverflow caps at 8 and reports remaining match count",
                nwRes.entries.count == 8 && nwRes.overflow == 2)

            // 12. PageCutout exact inner picture aspect ratio across create, drag, resize, recrop, and restore.
            do {
                func aspectOK(_ view: PageCutoutView, _ want: CGFloat) -> Bool {
                    let pic = view.testPictureFrame
                    guard pic.width > 1, pic.height > 1 else { return false }
                    let got = pic.width / pic.height
                    return abs(got - want) / want < 0.02
                }
                let cutWin = NSWindow(
                    contentRect: CGRect(x: 0, y: 0, width: 1728, height: 1117), styleMask: .borderless,
                    backing: .buffered, defer: true)
                cutWin.isReleasedWhenClosed = false
                let cv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
                cv.wantsLayer = true
                cutWin.contentView = cv
                let ctA = cv.add(
                    id: 9901, window: nil2(), size: CGSize(width: 1200, height: 1000),
                    centre: CGPoint(x: 0, y: 0), appearing: false)
                let ctB = cv.add(
                    id: 9902, window: nil2(), size: CGSize(width: 1200, height: 1000),
                    centre: CGPoint(x: 6000, y: 0), appearing: false)
                ctA.tabTitle = "Cutout Source A"
                ctB.tabTitle = "Cutout Source B"
                ctA.layer.contents = imgA
                ctB.layer.contents = imgB
                ctA.staged = true
                ctB.staged = true

                // Wide (3:1), tall (1:2.5), square (1:1), and ultra-wide (6:1).
                let cases: [(String, CGRect, CGFloat)] = [
                    ("wide 3:1", CGRect(x: 0.1, y: 0.1, width: 0.75, height: 0.30), 3.0),
                    ("tall 1:2.5", CGRect(x: 0.1, y: 0.1, width: 0.20, height: 0.60), 0.4),
                    ("square 1:1", CGRect(x: 0.2, y: 0.2, width: 0.25, height: 0.30), 1.0),
                    ("ultra-wide 6:1", CGRect(x: 0.05, y: 0.1, width: 0.90, height: 0.18), 6.0),
                ]
                var allAspectsOK = true
                for (label, normRect, expected) in cases {
                    let srcA = PageCutout.sourceAspect(normRect: normRect, tileSize: ctA.size)
                    let clampedTiny = PageCutout.clampedCardFrame(
                        CGRect(x: 100, y: 100, width: 100, height: 40), aspect: srcA, in: cv.bounds)
                    let tinyPicW = clampedTiny.width - PageCutout.cardPadW
                    let tinyPicH = clampedTiny.height - PageCutout.cardPadH
                    let tinyOK = abs((tinyPicW / tinyPicH) - expected) / expected < 0.02
                    let added = cv.addPageCutout(tileID: ctA.id, normRect: normRect, title: label)!
                    let view = cv.pageCutoutView(id: added.id)!
                    let createOK = abs(srcA - expected) < 0.001 && aspectOK(view, expected)
                    if !(tinyOK && createOK) {
                        allAspectsOK = false
                        print(
                            "  aspect fail \(label): src=\(srcA) tiny=\(tinyPicW)x\(tinyPicH) pic=\(view.testPictureFrame.size)"
                        )
                    }
                    cv.removePageCutout(added.id)
                }

                // Drag move, keep-aspect resize (anchoring opposite edge/corner), free toggle + snap back, recrop, restore.
                let wideNorm = CGRect(x: 0.1, y: 0.1, width: 0.75, height: 0.30)  // 900x300 = 3:1
                let tallNorm = CGRect(x: 0.1, y: 0.1, width: 0.20, height: 0.60)  // 240x600 = 1:2.5
                let wideCut = cv.addPageCutout(
                    tileID: ctA.id, normRect: wideNorm, title: "Wide Card With Long Title",
                    frame: CGRect(x: 400, y: 400, width: 312, height: 136),
                    fromCropRect: CGRect(x: 100, y: 200, width: 600, height: 120))!
                let wideView = cv.pageCutoutView(id: wideCut.id)!
                let animOK: Bool = {
                    guard let a = wideView.layer?.animation(forKey: "appearFromCrop") as? CABasicAnimation,
                        let v = a.fromValue as? NSValue
                    else { return calm }
                    let m = v.caTransform3DValue
                    return abs(m.m11 - m.m22) < 0.001
                }()
                func mouseEv(_ kind: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
                    NSEvent.mouseEvent(
                        with: kind, location: p, modifierFlags: [], timestamp: 0,
                        windowNumber: cutWin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                let startOrigin = wideView.frame
                let bodyPt = CGPoint(x: startOrigin.midX, y: startOrigin.minY + 40)
                wideView.mouseDown(with: mouseEv(.leftMouseDown, bodyPt))
                wideView.mouseDragged(with: mouseEv(.leftMouseDragged, CGPoint(x: bodyPt.x - 100, y: bodyPt.y + 80)))
                wideView.mouseUp(with: mouseEv(.leftMouseUp, CGPoint(x: bodyPt.x - 100, y: bodyPt.y + 80)))
                let moveAspectOK = aspectOK(wideView, 3.0)

                // Resize from left edge: right edge (maxX) must stay anchored.
                let beforeLeftResize = wideView.frame
                let leftPt = CGPoint(x: beforeLeftResize.minX + 6, y: beforeLeftResize.minY + 45)
                wideView.mouseDown(with: mouseEv(.leftMouseDown, leftPt))
                wideView.mouseDragged(with: mouseEv(.leftMouseDragged, CGPoint(x: leftPt.x - 90, y: leftPt.y)))
                wideView.mouseUp(with: mouseEv(.leftMouseUp, CGPoint(x: leftPt.x - 90, y: leftPt.y)))
                let leftResizeAnchored = abs(wideView.frame.maxX - beforeLeftResize.maxX) <= 1
                let leftResizeAspectOK = wideView.frame.width > beforeLeftResize.width && aspectOK(wideView, 3.0)

                // Resizing from left edge past the left canvas margin keeps maxX anchored and aspect locked.
                let edgeCut = cv.addPageCutout(
                    tileID: ctA.id, normRect: wideNorm, title: "Edge Clamp",
                    frame: CGRect(x: 120, y: 200, width: 312, height: 136))!
                let edgeView = cv.pageCutoutView(id: edgeCut.id)!
                let beforeEdgeResize = edgeView.frame
                let edgeLeftPt = CGPoint(x: beforeEdgeResize.minX + 6, y: beforeEdgeResize.minY + 45)
                edgeView.mouseDown(with: mouseEv(.leftMouseDown, edgeLeftPt))
                edgeView.mouseDragged(with: mouseEv(.leftMouseDragged, CGPoint(x: -500, y: edgeLeftPt.y)))
                edgeView.mouseUp(with: mouseEv(.leftMouseUp, CGPoint(x: -500, y: edgeLeftPt.y)))
                let edgeResizeAnchored = abs(edgeView.frame.maxX - beforeEdgeResize.maxX) <= 1
                let edgeResizeAspectOK = edgeView.frame.minX >= 20 && aspectOK(edgeView, 3.0)
                cv.removePageCutout(edgeCut.id)

                // Toggle Keep Aspect off, drag right edge vertically-stretched, toggle back on -> snaps to 3:1.
                wideView.testToggleAspect()
                let freeStart = wideView.frame
                let topRightPt = CGPoint(x: freeStart.maxX - 4, y: freeStart.maxY - PageCutoutView.headerPad - 4)
                wideView.mouseDown(with: mouseEv(.leftMouseDown, topRightPt))
                wideView.mouseDragged(
                    with: mouseEv(.leftMouseDragged, CGPoint(x: topRightPt.x - 80, y: topRightPt.y + 120)))
                wideView.mouseUp(with: mouseEv(.leftMouseUp, CGPoint(x: topRightPt.x - 80, y: topRightPt.y + 120)))
                let freeStretched = !aspectOK(wideView, 3.0)
                wideView.testToggleAspect()
                let snappedBackOK = aspectOK(wideView, 3.0)

                // Recrop wide 3:1 -> tall 1:2.5 updates card frame to exact tall ratio.
                cv.updatePageCutout(wideCut.id, normRect: tallNorm)
                let recropAspectOK = aspectOK(wideView, 0.4)

                // Restore preserves exact source aspect even if stored outer frame was skewed.
                let restoreDefaults = MemoryDefaults()
                let restoreStore = PageCutoutStore(defaults: restoreDefaults)
                let skewedSaved = PageCutout(
                    id: UUID(), tileID: ctA.id, identityKey: "tile:\(ctA.id)",
                    normRect: wideNorm, title: "Restored Wide",
                    frame: CGRect(x: 200, y: 200, width: 250, height: 250), keepAspect: true)
                restoreStore.save([skewedSaved])
                let cvRestore = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
                cvRestore.wantsLayer = true
                let rTile = cvRestore.add(
                    id: ctA.id, window: nil2(), size: ctA.size, centre: .zero, appearing: false)
                rTile.staged = true
                cvRestore.restorePageCutouts(using: restoreStore)
                let restoredView = cvRestore.pageCutoutView(id: skewedSaved.id)!
                let restoreAspectOK = aspectOK(restoredView, 3.0)
                let cutoutAllOK =
                    allAspectsOK && animOK && moveAspectOK && leftResizeAnchored && leftResizeAspectOK
                    && edgeResizeAnchored && edgeResizeAspectOK && freeStretched && snappedBackOK
                    && recropAspectOK && restoreAspectOK
                if !cutoutAllOK {
                    print(
                        "  pageCutout detail: allAspects=\(allAspectsOK) anim=\(animOK) move=\(moveAspectOK) "
                            + "leftAnchor=\(leftResizeAnchored) leftAspect=\(leftResizeAspectOK) "
                            + "edgeAnchor=\(edgeResizeAnchored) edgeAspect=\(edgeResizeAspectOK) "
                            + "free=\(freeStretched) snap=\(snappedBackOK) recrop=\(recropAspectOK) restore=\(restoreAspectOK) "
                            + "beforeLeft=\(beforeLeftResize) afterLeft=\(wideView.frame)"
                    )
                }
                ok(
                    "pageCutout: exact inner picture aspect across wide/tall/square/ultra-wide create, drag, anchored resize, free->lock snap, recrop, restore, and uniform appear spring",
                    cutoutAllOK)

                // A cutout whose window is not open yet outlives a change of the others (PageCutout.swift).
                do {
                    let store = PageCutoutStore(defaults: MemoryDefaults())
                    let here = PageCutout(
                        id: UUID(), tileID: ctA.id, identityKey: "tile:\(ctA.id)", normRect: wideNorm, title: "Here",
                        frame: CGRect(x: 200, y: 200, width: 300, height: 100), keepAspect: true)
                    let away = PageCutout(
                        id: UUID(), tileID: 4_000_000, identityKey: "tile:4000000", normRect: wideNorm, title: "Away",
                        frame: CGRect(x: 600, y: 200, width: 300, height: 100), keepAspect: true)
                    store.save([here, away])
                    let c = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
                    c.wantsLayer = true
                    c.add(id: ctA.id, window: nil2(), size: ctA.size, centre: .zero, appearing: false).staged = true
                    c.restorePageCutouts(using: store)
                    c.updatePageCutout(here.id, normRect: tallNorm)
                    ok("a change to one cutout keeps the one whose window is not open", store.load().count == 2)
                }

                // 13. PiP pill visual parity, button order [crop, pip.exit, xmark], sizing, and wing pass-through.
                let pillCut = cv.addPageCutout(
                    tileID: ctA.id, normRect: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.25), title: "Tab",
                    frame: CGRect(x: 300, y: 300, width: 420, height: 186))!
                let pillView = cv.pageCutoutView(id: pillCut.id)!
                pillView.setBarVisible(true, animated: false)
                let btns = pillView.testBarButtons
                let symsOK = pillView.testBarButtonSymbols == ["crop", "pip.exit", "xmark"]
                let btnSizeOK = btns.allSatisfy { $0.frame.width == 24 && $0.frame.height == 22 }
                let btnOrderOK =
                    btns.count == 3 && btns[0].frame.maxX < btns[1].frame.minX
                    && btns[1].frame.maxX < btns[2].frame.minX
                let barF = pillView.testBarFrame
                let leftWing = CGPoint(x: pillView.frame.minX + 6, y: pillView.frame.minY + barF.midY)
                let rightWing = CGPoint(x: pillView.frame.maxX - 6, y: pillView.frame.minY + barF.midY)
                let pillCenter = CGPoint(x: pillView.frame.minX + barF.midX, y: pillView.frame.minY + barF.midY)
                let bridgePt = CGPoint(x: pillView.frame.minX + barF.midX, y: pillView.frame.minY + barF.minY - 2)
                let bodyHitPt = CGPoint(x: pillView.frame.midX, y: pillView.frame.minY + 40)
                let wingsPassThrough =
                    !pillView.takesPointer(at: leftWing) && !cv.hitPageCutout(at: leftWing)
                    && !pillView.takesPointer(at: rightWing) && !cv.hitPageCutout(at: rightWing)
                let pillAndBodyHit =
                    pillView.takesPointer(at: pillCenter) && cv.hitPageCutout(at: pillCenter)
                    && pillView.takesPointer(at: bridgePt) && pillView.takesPointer(at: bodyHitPt)
                pillView.setBarVisible(false, animated: false)
                let hiddenHeaderPassesThrough = !pillView.takesPointer(at: pillCenter)
                ok(
                    "pageCutout: matches MiniPlayer pill buttons [crop, pip.exit, xmark] (24x22) and passes clicks through transparent header wings",
                    symsOK && btnSizeOK && btnOrderOK && wingsPassThrough && pillAndBodyHit
                        && hiddenHeaderPassesThrough)

                // 14. Crop hides all floating cutouts, sync auto-cancels on close/conceal, and restores on cancel/commit.
                cv.cam = cv.tileView(ctA)
                cv.fly = nil
                cv.apply()
                cv.startCutoutCrop(for: ctA)
                let hiddenDuringCrop = wideView.isHidden && pillView.isHidden
                cv.syncPageCutouts()
                let staysHiddenAfterSync = wideView.isHidden && pillView.isHidden
                cv.cancelCutoutCrop()
                let restoredAfterCancel = !wideView.isHidden && !pillView.isHidden

                // Source tile concealed while cropping -> syncPageCutouts auto-cancels overlay and restores other cutouts.
                cv.startCutoutCrop(for: ctA)
                let otherCut = cv.addPageCutout(
                    tileID: ctB.id, normRect: CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4), title: "Other")!
                let otherView = cv.pageCutoutView(id: otherCut.id)!
                ctA.paused = .concealed
                cv.syncPageCutouts()
                let autoCanceledOnConceal = !cv.isCutoutCropActive && !otherView.isHidden && wideView.isHidden
                ctA.paused = nil
                cv.syncPageCutouts()
                let restoredAfterUnconceal = !wideView.isHidden

                // Source tile closing while cropping -> syncPageCutouts auto-cancels overlay.
                cv.startCutoutCrop(for: ctA)
                ctA.closing = true
                cv.syncPageCutouts()
                let autoCanceledOnClose = !cv.isCutoutCropActive && !otherView.isHidden
                ctA.closing = false
                cv.syncPageCutouts()
                ok(
                    "pageCutout: crop hides all floating cutouts, survives sync, auto-cancels on source close/conceal, and restores valid cutouts",
                    hiddenDuringCrop && staysHiddenAfterSync && restoredAfterCancel
                        && autoCanceledOnConceal && restoredAfterUnconceal && autoCanceledOnClose)

                // 15. recrop from another focused tile / off-screen tile flies to source tile before mounting and pre-populates selection;
                // redirecting or cancelling before landing aborts cleanly.
                let prevArgDomain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
                var motionOnDomain = prevArgDomain
                motionOnDomain["motion"] = true
                UserDefaults.standard.setVolatileDomain(motionOnDomain, forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                cv.cam = cv.tileView(ctB)
                cv.fly = nil
                cv.apply()
                cv.full = (id: ctB.id, was: ctB.size)
                wideView.testRecrop()
                let exitedFocus: Bool = cv.full == nil
                let exitedFocusAndFlying: Bool
                if calm {
                    // With Reduce Motion enabled on the host Mac, glide jumps straight to ctA and mounts immediately.
                    exitedFocusAndFlying = exitedFocus && cv.isCutoutCropActive
                } else {
                    exitedFocusAndFlying =
                        exitedFocus && !cv.isCutoutCropActive && cv.fly != nil
                        && cv.fly!.to.near(cv.tileView(ctA))
                    // Simulate landing on ctA.
                    cv.cam = cv.fly!.to
                    cv.fly = nil
                    cv.apply()
                    let landDeadline = Date().addingTimeInterval(0.6)
                    while !cv.isCutoutCropActive && Date() < landDeadline {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                    }
                }
                let mountedOnA = cv.cutoutCropOverlay()?.tileID == ctA.id
                let prePopulatedOK = (cv.cutoutCropOverlay()?.testSelection.width ?? 0) > 10
                cv.cancelCutoutCrop()

                // Redirecting mid-flight aborts deferred crop without mounting stale overlay.
                let abortOK: Bool
                if calm {
                    abortOK = true
                } else {
                    cv.cam = cv.tileView(ctB)
                    cv.fly = nil
                    cv.apply()
                    wideView.testRecrop()
                    let startedDeferred = cv.fly != nil && !cv.isCutoutCropActive
                    cv.glide(to: cv.tileView(ctB))
                    if let f = cv.fly {
                        cv.cam = f.to
                        cv.fly = nil
                        cv.apply()
                    }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.12))
                    abortOK = startedDeferred && !cv.isCutoutCropActive
                }
                UserDefaults.standard.setVolatileDomain(prevArgDomain, forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                ok(
                    "pageCutout: recrop from another focused/off-screen tile flies home before mounting with pre-populated selection and aborts on redirect",
                    exitedFocusAndFlying && mountedOnA && prePopulatedOK && abortOK)

                // 16. Review regressions: buried stack card brought to top, conflicting overlays dismissed,
                // and partially clipped tile glides to tileView before mounting.
                let stTopCut = cv.add(
                    id: 9911, window: nil2(), size: CGSize(width: 1000, height: 700),
                    centre: CGPoint(x: 12000, y: 0), appearing: false)
                let stBuriedCut = cv.add(
                    id: 9912, window: nil2(), size: CGSize(width: 1000, height: 700),
                    centre: CGPoint(x: 12000, y: 0), appearing: false)
                stTopCut.staged = true
                stBuriedCut.staged = true
                cv.piles = [[stTopCut.id, stBuriedCut.id]]
                cv.layPiles()
                let wasBuried = cv.isUnder(stBuriedCut)
                cv.cam = cv.tileView(stTopCut)
                cv.fly = nil
                cv.apply()
                cv.startWipeCompare(left: stTopCut, right: stBuriedCut)
                let hadWipeBefore = cv.wipeCompareOverlay != nil
                let renameField = NSTextField(frame: CGRect(x: 0, y: 0, width: 100, height: 24))
                renameField.tag = Int(stTopCut.id)
                cv.renaming = renameField
                cv.startCutoutCrop(for: stBuriedCut)
                let broughtToTop = !cv.isUnder(stBuriedCut) && cv.piles.first?.first == stBuriedCut.id
                let clearedConflicts = cv.wipeCompareOverlay == nil && cv.renaming == nil
                let mountedBuried = cv.cutoutCropOverlay()?.tileID == stBuriedCut.id
                cv.cancelCutoutCrop()
                cv.piles = []

                // Partially clipped tile must glide to unclipped tileView first when animations are on.
                var clipCheckOK = true
                UserDefaults.standard.setVolatileDomain(motionOnDomain, forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                if !calm {
                    cv.cam = Camera(scale: 0.8, offset: CGPoint(x: 100, y: 500))  // ctA clipped on left
                    cv.fly = nil
                    cv.apply()
                    cv.startCutoutCrop(for: ctA)
                    clipCheckOK = !cv.isCutoutCropActive && cv.fly != nil && cv.fly!.to.near(cv.tileView(ctA))
                    cv.cancelCutoutCrop()
                    cv.fly = nil
                }
                UserDefaults.standard.setVolatileDomain(prevArgDomain, forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                ok(
                    "pageCutout: startCutoutCrop brings buried stack card to top, dismisses conflicting overlays, and glides partially clipped tiles into view",
                    wasBuried && hadWipeBefore && broughtToTop && clearedConflicts && mountedBuried && clipCheckOK)

                cutWin.contentView = nil
                cutWin.close()
            }
        }
    }

    // UX & zoomed-out LOD regressions: 4-tier ring-first strip LOD, openerY clearance, uniform checkmark, centered spin, GlassPrompt.
    do {
        let normal = CanvasView.shouldShowStrip(
            width: 240, height: 150, aboveClearance: 60, hovered: false, focused: false, closing: false,
            draggedHidden: false)
        let microRest = CanvasView.shouldShowStrip(
            width: 90, height: 58, aboveClearance: 60, hovered: false, focused: false, closing: false,
            draggedHidden: false)
        let microHover = CanvasView.shouldShowStrip(
            width: 90, height: 58, aboveClearance: 60, hovered: true, focused: false, closing: false,
            draggedHidden: false)
        let collideRest = CanvasView.shouldShowStrip(
            width: 240, height: 150, aboveClearance: 12, hovered: false, focused: false, closing: false,
            draggedHidden: false)
        let collideFocusRest = CanvasView.shouldShowStrip(
            width: 240, height: 150, aboveClearance: 12, hovered: false, focused: true, closing: false,
            draggedHidden: false)
        let collideHover = CanvasView.shouldShowStrip(
            width: 240, height: 150, aboveClearance: 12, hovered: true, focused: false, closing: false,
            draggedHidden: false)
        let splitHalfRest = CanvasView.shouldShowStrip(
            width: 105, height: 140, aboveClearance: .infinity, hovered: false, focused: true, closing: false,
            draggedHidden: false)
        ok(
            "4-tier ring-first strip LOD eliminates resting cramped dark slabs and reveals compact hover pill on hover",
            normal.show && !normal.floatingPill && !microRest.show && microHover.show && microHover.floatingPill
                && !collideRest.show && !collideFocusRest.show && !collideFocusRest.floatingPill
                && collideHover.show && collideHover.floatingPill
                && !splitHalfRest.show && !splitHalfRest.floatingPill)

        let lv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
        lv.wantsLayer = true
        let wideTitle = lv.add(
            id: 9831, window: nil2(), size: CGSize(width: 260, height: 350), centre: CGPoint(x: 300, y: 200),
            appearing: false)
        let blocker = lv.add(
            id: 9832, window: nil2(), size: CGSize(width: 260, height: 200), centre: CGPoint(x: 300, y: 490),
            appearing: false)
        lv.cam = Camera(scale: 0.4, offset: .zero)
        wideTitle.titleW = 110
        wideTitle.label.string = "YouTube Music"
        wideTitle.keyText.string = "4"
        blocker.layer.position = CGPoint(x: 300, y: 490)
        // Micro/narrow focused tile at rest hides dark slab (ring-only).
        lv.focus = blocker
        blocker.titleW = 90
        blocker.label.string = "Split Half"
        lv.layoutStrip(blocker)
        lv.layoutLabel(blocker)
        let restRingOnlyOK = blocker.strip.opacity == 0 && blocker.strip.backgroundColor == nil
        // Colliding focused tile at rest has zero dark slab; hovering reveals tight smart-inset pill clear of blocker above.
        lv.focus = wideTitle
        lv.layoutStrip(wideTitle)
        lv.layoutLabel(wideTitle)
        let crampedRestHidden = wideTitle.strip.opacity == 0
        lv.hover(wideTitle)
        lv.layoutStrip(wideTitle)
        lv.layoutLabel(wideTitle)
        let insetBelowTop = wideTitle.strip.position.y < wideTitle.layer.frame.maxY
        let tightPillOK =
            wideTitle.strip.backgroundColor != nil && !wideTitle.label.isHidden && insetBelowTop
            && wideTitle.strip.bounds.width >= 100 && wideTitle.strip.bounds.width <= 190
        lv.hover(nil)
        ok(
            "cramped tiles stay ring-only at rest and hover reveals a smart-inset pill that never overlaps upper tile",
            restRingOnlyOK && crampedRestHidden && tightPillOK)

        // Hovered non-active colliding floating pill keeps close mark strictly right of label & clip,
        // caps horizontal overflow, insets inside top edge (zero overlap with upper tile), and remains clickable.
        let winPill = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1280, height: 800), styleMask: .borderless, backing: .buffered,
            defer: true)
        winPill.isReleasedWhenClosed = false
        let pv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
        pv.wantsLayer = true
        winPill.contentView = pv
        let collUpper = pv.add(
            id: 9851, window: nil2(), size: CGSize(width: 400, height: 260), centre: CGPoint(x: 400, y: 500),
            appearing: false)
        let collLower = pv.add(
            id: 9852, window: nil2(), size: CGSize(width: 400, height: 260), centre: CGPoint(x: 400, y: 210),
            appearing: false)
        collUpper.staged = true
        collLower.staged = true
        collLower.number = 3
        collLower.tabTitle = "Inbox (4) - long subject line that would otherwise overflow across neighbors"
        pv.name(collLower)
        pv.cam = Camera(scale: 0.4, offset: .zero)  // W = 160 pt, gap = 30 * 0.4 = 12 pt (< 26 pt)
        pv.apply()
        pv.focus = collUpper
        pv.hover(collLower)
        pv.layoutStrip(collLower)
        pv.layoutLabel(collLower)
        let lowerW = collLower.layer.bounds.width * pv.cam.scale
        let labelRight = collLower.label.position.x + collLower.label.bounds.width
        let clipRight = collLower.label.superlayer?.bounds.width ?? 999
        let pillWidth = collLower.strip.bounds.width
        let lowerViewRect = pv.cam.toView(collLower.layer.frame)
        let upperViewRect = pv.cam.toView(collUpper.layer.frame)
        let stripViewY = pv.cam.toView(CGRect(origin: collLower.strip.position, size: .zero)).minY
        let stripViewH = collLower.strip.bounds.height
        let zeroUpperOverlap =
            stripViewY + stripViewH <= upperViewRect.minY + 0.5 && stripViewY + stripViewH <= lowerViewRect.maxY
        let hoverZAboveUpper = collLower.strip.zPosition > collUpper.layer.zPosition && collLower.strip.zPosition == 5
        let closerClearOK =
            !collLower.label.isHidden && !collLower.closer.isHidden
            && collLower.closer.frame.minX >= labelRight + 4
            && clipRight <= collLower.closer.frame.minX
            && collLower.closer.frame.maxX <= pillWidth
            && pillWidth <= max(lowerW + 64, 220)
            && zeroUpperOverlap && hoverZAboveUpper
        let closeClickPt = CGPoint(
            x: lowerViewRect.minX + collLower.closer.frame.midX, y: stripViewY + stripViewH / 2)
        let closeHitOK = pv.headerTile(at: closeClickPt) === collLower && pv.onCloseMark(collLower, closeClickPt)
        pv.hover(nil)
        let unhoverZRestored = collLower.strip.zPosition == 0
        ok(
            "hovered non-active smart-inset pill keeps close mark right of label, clears upper tile, elevates zPosition above upper tile, and restores on unhover",
            closerClearOK && closeHitOK && unhoverZRestored)

        // Empty-title cramped hover pill wraps tightly (no wide dark box) and untruncated floating
        // pill suppresses redundant native title tooltips.
        collLower.tabTitle = ""
        collLower.titleW = 0
        collLower.label.string = ""
        pv.hover(collLower)
        pv.focus = collLower
        pv.layoutStrip(collLower)
        pv.layoutLabel(collLower)
        let emptyTightOK = collLower.label.isHidden && collLower.strip.bounds.width <= 64
        collLower.tabTitle = "Music App"
        pv.name(collLower)
        pv.hover(collLower)
        pv.layoutStrip(collLower)
        pv.layoutLabel(collLower)
        let musicRect = pv.cam.toView(collLower.layer.frame)
        let musicStripY = pv.cam.toView(CGRect(origin: collLower.strip.position, size: .zero)).minY
        let titleHoverPt = CGPoint(x: musicRect.minX + collLower.label.position.x + 8, y: musicStripY + 12)
        let hoverTitleEv = NSEvent.mouseEvent(
            with: .mouseMoved, location: titleHoverPt, modifierFlags: [], timestamp: 0,
            windowNumber: winPill.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
        pv.mouseMoved(with: hoverTitleEv)
        let noRedundantTip = !collLower.label.isHidden && pv.toolTip == nil
        // Expanding 2 pt short of full title width must snap to titleW rather than keeping a bogus ellipsis.
        collLower.label.bounds.size.width = max(collLower.titleW - 2, 0)
        pv.layoutLabel(collLower)
        pv.mouseMoved(with: hoverTitleEv)
        let snapExpandTipOK = collLower.label.bounds.width >= collLower.titleW && pv.toolTip == nil
        collLower.tabTitle = "Very Long Window Title That Definitely Truncates Inside The Floating Pill"
        pv.name(collLower)
        pv.layoutStrip(collLower)
        pv.layoutLabel(collLower)
        pv.mouseMoved(with: hoverTitleEv)
        let truncatedTipOK = pv.toolTip == collLower.tabTitle
        winPill.contentView = nil
        winPill.close()
        ok(
            "cramped empty-title pill wraps tightly and tooltips show only when title is truncated",
            emptyTightOK && noRedundantTip && snapExpandTipOK && truncatedTipOK)

        // Split AND Stack openers/strips always stay above every card layer in the pile (including
        // after inverted layer order like launch restore) without jumping over unrelated foreground tiles.
        let zv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
        zv.wantsLayer = true
        let zl = zv.add(
            id: 9861, window: nil2(), size: CGSize(width: 600, height: 500), centre: CGPoint(x: 0, y: 0),
            appearing: false)
        let zr = zv.add(
            id: 9862, window: nil2(), size: CGSize(width: 600, height: 500), centre: CGPoint(x: 610, y: 0),
            appearing: false)
        let zFg = zv.add(
            id: 9863, window: nil2(), size: CGSize(width: 400, height: 300), centre: CGPoint(x: 2000, y: 0),
            appearing: false)
        let zSp = SplitPair(
            left: zl.id, right: zr.id, leftWas: zl.size, rightWas: zr.size, leftZoom: 1, rightZoom: 1,
            ratio: .even)
        zv.piles = [zSp.pile]
        zv.splits = [zSp]
        zv.layPiles()
        zv.dressStrips()
        zv.raise(zl)
        func zIdx(_ l: CALayer) -> Int { zv.world.sublayers?.firstIndex(where: { $0 === l }) ?? -1 }
        let splitRaiseOK =
            zl.opener?.superlayer === zl.strip && zIdx(zl.strip) > zIdx(zr.layer) && zIdx(zl.strip) > zIdx(zl.layer)
        zv.raise(zr)
        let splitRaiseRightOK = zIdx(zl.strip) > zIdx(zr.layer) && zIdx(zl.strip) > zIdx(zl.layer)
        // Simulate Loader.swift's old inverted order (r.layer above l.strip) with halo directly above r.layer
        // while zFg sits in front.
        zv.raise(zFg)
        zv.world.insertSublayer(zr.layer, above: zl.strip)
        zv.world.insertSublayer(zv.halo, above: zr.layer)
        let wasInverted = zIdx(zr.layer) > zIdx(zl.strip)
        zv.layPiles()
        let splitRecoveredOK =
            wasInverted && zIdx(zl.strip) > zIdx(zr.layer) && zIdx(zl.strip) > zIdx(zl.layer)
            && zIdx(zl.strip) > zIdx(zv.halo) && zIdx(zFg.layer) > zIdx(zl.strip)
        zv.halo.removeFromSuperlayer()
        let zs1 = zv.add(
            id: 9864, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: -1200, y: 0),
            appearing: false)
        let zs2 = zv.add(
            id: 9865, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: -1200, y: 0),
            appearing: false)
        let zs3 = zv.add(
            id: 9866, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: -1200, y: 0),
            appearing: false)
        zv.piles = [zSp.pile, [zs1.id, zs2.id, zs3.id]]
        zv.layPiles()
        zv.dressStrips()
        zv.raise(zs1)
        let stackRaiseOK =
            zs1.opener?.superlayer === zs1.strip && zIdx(zs1.strip) > zIdx(zs1.layer)
            && zIdx(zs1.strip) > zIdx(zs2.layer) && zIdx(zs1.strip) > zIdx(zs3.layer)
        zv.raise(zFg)
        zv.world.insertSublayer(zs2.layer, above: zs1.strip)
        zv.layPiles()
        let stackRecoveredOK =
            zIdx(zs1.strip) > zIdx(zs1.layer) && zIdx(zs1.strip) > zIdx(zs2.layer)
            && zIdx(zs1.strip) > zIdx(zs3.layer) && zIdx(zFg.layer) > zIdx(zs1.strip)
        ok(
            "split and stack strips/openers stay above all pile card layers without jumping foreground tiles",
            splitRaiseOK && splitRaiseRightOK && splitRecoveredOK && stackRaiseOK && stackRecoveredOK)

        // Focus, hover, selection, and overview rings stay at zPosition 0 between tile layers and pile strips
        // so opener pills ("Show all N" / Split) paint over rings, Split rings paint over both halves (even
        // concealed Frost sublayers), and overlapping foreground tiles cover background focus rings.
        do {
            let rvWin = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                styleMask: [.borderless], backing: .buffered, defer: false)
            rvWin.isReleasedWhenClosed = false
            let rv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
            rv.wantsLayer = true
            rvWin.contentView = rv
            let prevVol = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            UserDefaults.standard.setVolatileDomain(
                ["theme": "Graphite", "motion": false], forName: UserDefaults.argumentDomain)
            HotSettings.shared.refresh()
            defer {
                UserDefaults.standard.setVolatileDomain(prevVol, forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                rvWin.contentView = nil
                rvWin.close()
            }
            func renderWorldPixel(_ v: CanvasView, at viewPt: CGPoint) -> (r: Int, g: Int, b: Int)? {
                let w = Int(v.bounds.width)
                let h = Int(v.bounds.height)
                guard w > 0, h > 0,
                    let ctx = CGContext(
                        data: nil, width: w, height: h,
                        bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                    let base = ctx.data
                else { return nil }
                ctx.setFillColor(hex(0x16161A).cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                v.world.transform = CATransform3DMakeScale(v.cam.scale, v.cam.scale, 1)
                v.world.position = v.cam.offset
                let host = CALayer()
                host.frame = v.bounds
                v.world.removeFromSuperlayer()
                host.addSublayer(v.world)
                host.render(in: ctx)
                v.world.removeFromSuperlayer()
                v.lens.addSublayer(v.world)
                CATransaction.commit()
                let px = Int(viewPt.x.rounded())
                let py = Int(viewPt.y.rounded())
                guard px >= 0, px < w, py >= 0, py < h else { return nil }
                let row = h - 1 - py
                let p = base.advanced(by: (row * w + px) * 4).assumingMemoryBound(to: UInt8.self)
                return (Int(p[0]), Int(p[1]), Int(p[2]))
            }
            let accent = Tokens.accent.usingColorSpace(.sRGB)!
            let acR = Int((accent.redComponent * 255).rounded())
            let acG = Int((accent.greenComponent * 255).rounded())
            let acB = Int((accent.blueComponent * 255).rounded())
            func isAccentBlue(_ c: (r: Int, g: Int, b: Int)?) -> Bool {
                guard let c else { return false }
                return c.b > c.r + 35 && abs(c.r - acR) < 95 && abs(c.g - acG) < 95 && abs(c.b - acB) < 95
            }
            func idx(_ v: CanvasView, _ l: CALayer) -> Int {
                v.world.sublayers?.firstIndex(where: { $0 === l }) ?? -1
            }

            // 1. Focused Stack with visible & hovered "Show all 2" opener pill.
            let sTop = rv.add(
                id: 9881, window: nil2(), size: CGSize(width: 900, height: 600),
                centre: CGPoint(x: 0, y: 0), appearing: false)
            let sBack = rv.add(
                id: 9882, window: nil2(), size: CGSize(width: 900, height: 600),
                centre: CGPoint(x: 0, y: 0), appearing: false)
            sTop.staged = true
            sBack.staged = true
            rv.piles = [[sTop.id, sBack.id]]
            rv.cam = Camera(scale: 0.5, offset: CGPoint(x: 640, y: 400))
            rv.apply()
            rv.layPiles()
            rv.dressStrips()
            rv.focus = sTop
            rv.layoutRing()
            rv.hover(nil)
            rv.openerOn = sTop
            rv.opener(sTop, 2)
            sTop.opener?.isHidden = false
            sTop.opener?.opacity = 1
            rv.layoutLabel(sTop)
            rv.paintOpener(sTop)
            rv.layoutRing()
            let stackOrderOK =
                rv.ring.zPosition == 0 && sTop.layer.zPosition == 0 && sTop.strip.zPosition == 0
                && idx(rv, sTop.layer) < idx(rv, rv.ring) && idx(rv, rv.ring) < idx(rv, sTop.strip)
            rv.showPick(sTop)
            let pickOrderOK =
                rv.pickRing.zPosition == 0
                && idx(rv, sTop.layer) < idx(rv, rv.pickRing) && idx(rv, rv.pickRing) < idx(rv, sTop.strip)
            rv.showPick(nil)
            rv.overviewFocusID = sTop.id
            rv.layoutOverviewRing()
            let overviewOrderOK =
                rv.overviewRing.zPosition == 0
                && idx(rv, sTop.layer) < idx(rv, rv.overviewRing)
                && idx(rv, rv.overviewRing) < idx(rv, sTop.strip)
            rv.overviewFocusID = nil
            rv.layoutOverviewRing()
            rv.focus = nil
            rv.haloed = nil
            rv.halo.actions = Chrome.ringActions
            rv.halo.zPosition = 0
            rv.world.insertSublayer(rv.halo, above: rv.topLayerForRing(sTop))
            rv.ensurePileStripsAboveLayers([sTop, sBack])
            let haloOrderOK =
                rv.halo.zPosition == 0
                && idx(rv, sTop.layer) < idx(rv, rv.halo) && idx(rv, rv.halo) < idx(rv, sTop.strip)
            rv.halo.removeFromSuperlayer()
            rv.focus = sTop
            rv.layoutRing()
            let openerViewRect = rv.openerRect(sTop) ?? .zero
            let ringBottomY = rv.cam.toView(sTop.layer.frame).minY - (2 + rv.ringWidth / 2)
            let onOpenerPt = CGPoint(x: openerViewRect.midX, y: ringBottomY)
            let besideOpenerPt = CGPoint(x: openerViewRect.maxX + 40, y: ringBottomY)
            let stackOpenerPx = renderWorldPixel(rv, at: onOpenerPt)
            let stackRingPx = renderWorldPixel(rv, at: besideOpenerPt)
            let stackPixelOK = !isAccentBlue(stackOpenerPx) && isAccentBlue(stackRingPx)

            // 2. Overlapping unrelated foreground tile covers a background focused tile's ring.
            let fgTile = rv.add(
                id: 9883, window: nil2(), size: CGSize(width: 500, height: 400),
                centre: CGPoint(x: 200, y: 0), appearing: false)
            fgTile.staged = true
            rv.raise(fgTile)
            let fgCoversBgRingOK =
                fgTile.layer.zPosition == 0 && rv.ring.zPosition == 0
                && idx(rv, fgTile.layer) > idx(rv, rv.ring)

            // 3. Zoomed-out concealed Split: center-seam ring pixel IS accent blue over Frost (zPosition 4),
            // and Split opener pill pixel along the bottom seam is NOT accent blue.
            let spL = rv.add(
                id: 9884, window: nil2(), size: CGSize(width: 900, height: 600),
                centre: CGPoint(x: 2400, y: 0), appearing: false)
            let spR = rv.add(
                id: 9885, window: nil2(), size: CGSize(width: 900, height: 600),
                centre: CGPoint(x: 2400 + 900 + SplitSeamView.seamWidth, y: 0), appearing: false)
            spL.staged = true
            spR.staged = true
            let spPair = SplitPair(
                left: spL.id, right: spR.id, leftWas: spL.size, rightWas: spR.size,
                leftZoom: 1, rightZoom: 1, ratio: .even)
            rv.piles = [spPair.pile]
            rv.splits = [spPair]
            rv.cam = Camera(scale: 0.4, offset: CGPoint(x: 640 - 2850 * 0.4, y: 400))
            rv.apply()
            rv.layPiles()
            rv.dressStrips()
            for t in [spL, spR] {
                rv.concealed.insert(String(t.id))
                rv.frost(t)
                rv.setPaused(t, .concealed)
                t.frost?.fit(t.layer.bounds, zoom: t.zoom)
            }
            rv.focus = spR
            rv.layoutRing()
            rv.hover(nil)
            spL.opener?.isHidden = false
            spL.opener?.opacity = 1
            rv.layoutLabel(spL)
            rv.paintOpener(spL)
            let spOpenerRect = rv.openerRect(spL) ?? .zero
            let spLeftEdge = rv.cam.toView(spR.layer.frame).minX - (2 + rv.ringWidth / 2)
            let spMidY = rv.cam.toView(spR.layer.frame).midY
            let spBottomY = rv.cam.toView(spR.layer.frame).minY - (2 + rv.ringWidth / 2)
            let spSeamBand = (-1...1).compactMap { dx in
                renderWorldPixel(rv, at: CGPoint(x: spLeftEdge.rounded() + CGFloat(dx), y: spMidY))
            }
            let spSeamHasAccent = spSeamBand.contains { c in c.b > c.r + 35 && c.b >= 100 && c.g > c.r }
            let spOpenerPx = renderWorldPixel(rv, at: CGPoint(x: spOpenerRect.midX, y: spBottomY))
            let splitPixelOK = spSeamHasAccent && !isAccentBlue(spOpenerPx)

            ok(
                "ring zPosition 0 keeps Stack/Split opener pills and foreground tiles above rings while Split seam stays visible over Frost",
                stackOrderOK && pickOrderOK && overviewOrderOK && haloOrderOK
                    && stackPixelOK && fgCoversBgRingOK && splitPixelOK)
        }

        // Entering Split Focus from zoomed-out canvas keeps theme backdrop, non-split tiles, and
        // toolbar state intact during the entry flight (no premature solid(true) black void or grabber pop).
        let prevSolidDomain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Graphite", "toolbarPlace": "Top", "topGrabber": true, "motion": true],
            forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        let sv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        sv.wantsLayer = true
        sv.makeMap()
        sv.piles = []
        sv.places = [
            CGRect(x: 4000, y: 4000, width: 1728, height: 1085),
            CGRect(x: 6000, y: 4000, width: 1728, height: 1085),
        ]
        let sl = sv.add(
            id: 9871, window: nil2(), size: CGSize(width: 1400, height: 900), centre: CGPoint(x: 0, y: 0),
            appearing: false)
        let sr = sv.add(
            id: 9872, window: nil2(), size: CGSize(width: 1400, height: 900), centre: CGPoint(x: 1500, y: 0),
            appearing: false)
        let sSolo = sv.add(
            id: 9873, window: nil2(), size: CGSize(width: 1400, height: 900), centre: CGPoint(x: 0, y: 1200),
            appearing: false)
        for u in [sl, sr, sSolo] {
            u.staged = true
            sv.name(u)
        }
        if let sPair = sv.makeSplit(sl, sr, .even, mid: sl.layer.position) {
            sv.cam = sv.allView()!
            sv.apply()
            sv.openSplit(sPair, on: sl)
            let midFlightSolid = CanvasView.shouldEnableSolid(
                pageActive: false, fullAtRest: sv.fly == nil, splitActive: sv.splitPair != nil,
                splitReady: sv.splitPair != nil && sv.splitSeam != nil, focusFilled: false)
            let midFlightOK =
                sv.fly != nil && sv.splitSeam == nil && !midFlightSolid
                && !sv.bg.isHidden && !sSolo.layer.isHidden && sv.topGrabberMode == .hidden
            sv.fly = nil
            sv.layoutSplitPair(sPair, animated: false)
            sv.solid(true)
            let landedSolid = CanvasView.shouldEnableSolid(
                pageActive: false, fullAtRest: true, splitActive: sv.splitPair != nil,
                splitReady: sv.splitPair != nil && sv.splitSeam != nil, focusFilled: false)
            let landedOK =
                landedSolid && sv.bg.isHidden && sSolo.layer.isHidden && sv.topGrabberMode == .commandPill
            sv.endSplitPair(animated: true)
            let exitOK = !sv.bg.isHidden && !sSolo.layer.isHidden
            ok(
                "split focus entry defers solid black backdrop and top grabber until landing",
                midFlightOK && landedOK && exitOK)
        } else {
            ok("split focus entry defers solid black backdrop and top grabber until landing", false)
        }
        UserDefaults.standard.setVolatileDomain(prevSolidDomain, forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()

        // Multi-select right-click menu consistency: Split & Wipe Compare for 2 selected tiles only.
        let mv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
        mv.wantsLayer = true
        let mt1 = mv.add(
            id: 9841, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: 0, y: 0),
            appearing: false)
        let mt2 = mv.add(
            id: 9842, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: 700, y: 0),
            appearing: false)
        let mt3 = mv.add(
            id: 9843, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: 1400, y: 0),
            appearing: false)
        mv.chosen = [mt1.id, mt2.id]
        let twoTitles = mv.tileMenu(mt1).items.map(\.title)
        let twoHasSplit = twoTitles.contains(Copy.Strip.split) && twoTitles.contains("Wipe Compare\u{2026}")
        mv.piles = [[mt1.id, mt2.id]]
        mv.splits = [
            SplitPair(
                left: mt1.id, right: mt2.id, leftWas: mt1.size, rightWas: mt2.size, leftZoom: 1, rightZoom: 1,
                ratio: .even)
        ]
        let pairedTitles = mv.tileMenu(mt1).items.map(\.title)
        let pairedHasOpen = pairedTitles.contains(Copy.Strip.openSplit)
        mv.splits = []
        mv.piles = []
        mv.chosen = [mt1.id, mt2.id, mt3.id]
        let threeTitles = mv.tileMenu(mt1).items.map(\.title)
        let threeOmitsPair =
            !threeTitles.contains(Copy.Strip.split) && !threeTitles.contains(Copy.Strip.openSplit)
            && !threeTitles.contains("Wipe Compare\u{2026}")
        ok(
            "multi-select right-click menu offers Split and Wipe Compare for 2 windows only and Open Split when paired",
            twoHasSplit && pairedHasOpen && threeOmitsPair)

        let uv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
        uv.wantsLayer = true
        let upperTile = uv.add(
            id: 9801, window: nil2(), size: CGSize(width: 400, height: 200), centre: CGPoint(x: 400, y: 500),
            appearing: false)
        let lowerTile = uv.add(
            id: 9802, window: nil2(), size: CGSize(width: 400, height: 200), centre: CGPoint(x: 400, y: 280),
            appearing: false)
        _ = upperTile
        let verticalGap = uv.stripAboveClearance(for: lowerTile, scale: 1.0)
        ok(
            "stripAboveClearance measures real neighbor vertical gap between tiles offscreen",
            abs(verticalGap - 20) <= 0.5 && uv.stripAboveClearance(for: upperTile, scale: 1.0) == .infinity)
        let opCard = CGRect(x: 200, y: 300, width: 320, height: 200)
        ok(
            "openerY tucks handle inside bottom edge when lower tile is within 36 pt and keeps default otherwise",
            uv.openerY(opCard, 48, belowClearance: 18) == opCard.minY + 14
                && uv.openerY(opCard, 48) == opCard.minY)

        // Uniform 20 screen pt checkmark on legible tiles; hidden below 72 pt with 1.5 pt crisp border.
        let hostBig = CALayer()
        hostBig.bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let markBig = PickMark(hostBig)
        markBig.paint(.controlAccentColor, tick: .white)
        markBig.fit(0.25, 3)
        let hostMid = CALayer()
        hostMid.bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        let markMid = PickMark(hostMid)
        markMid.paint(.controlAccentColor, tick: .white)
        markMid.fit(0.25, 3)
        let hostTiny = CALayer()
        hostTiny.bounds = CGRect(x: 0, y: 0, width: 200, height: 160)
        let markTiny = PickMark(hostTiny)
        markTiny.paint(.controlAccentColor, tick: .white)
        markTiny.fit(0.25, 3)
        ok(
            "selection checkmark uses constant 20 screen pt diameter, crisp 1.5/2.0 border, and hides below 72 pt",
            abs(markBig.check.frame.width * 0.25 - 20) < 0.01
                && abs(markMid.check.frame.width * 0.25 - 20) < 0.01
                && abs(markBig.borderWidth * 0.25 - 2.0) < 0.01
                && markTiny.check.isHidden && abs(markTiny.borderWidth * 0.25 - 1.5) < 0.01)

        // centeredRotationTransform keeps AppKit (0,0)-anchored button center stationary across rotation.
        let probe = CALayer()
        probe.anchorPoint = .zero
        probe.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        let midPt = CGPoint(x: 12, y: 12)
        let rot = SplitSeamView.centeredRotationTransform(probe, angle: -.pi / 2)
        let aff = CATransform3DGetAffineTransform(rot)
        let moved = midPt.applying(aff)
        ok(
            "centeredRotationTransform rotates reload button around visual center without orbiting",
            hypot(moved.x - midPt.x, moved.y - midPt.y) < 0.001)

        // GlassPrompt validates inline without closing and confirms cleanly via openModal(.prompt).
        var submitted: String?
        let prompt = uv.showGlassPrompt(
            title: "Custom Size", subtitle: "Width by height", initialText: "bad", confirmTitle: "Resize",
            validate: { $0 == "bad" ? "Enter two numbers." : nil },
            onConfirm: { submitted = $0 })
        let rejected = !prompt.submit() && !prompt.errorLabel.isHidden && uv.modal?.kind == .prompt && submitted == nil
        prompt.field.stringValue = "1280 x 720"
        let accepted = prompt.submit() && submitted == "1280 x 720" && uv.modal == nil
        ok(
            "GlassPrompt shows inline validation error on bad input and closes on valid submit",
            rejected && accepted)

        // MARK: Zero-Overlap, Zone Fill & Action Bar, Wipe/PlayBar/Watch/Emoji checks
        do {
            let p3Win = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: .borderless, backing: .buffered,
                defer: true)
            p3Win.isReleasedWhenClosed = false
            let p3v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
            p3v.wantsLayer = true
            p3Win.contentView = p3v
            p3v.paintInk(Settings.shared.theme)
            let zDefaults = MemoryDefaults()
            p3v.setZoneStore(CanvasZoneStore(defaults: zDefaults))

            let zt1 = p3v.add(
                id: 9921, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 0, y: 0),
                appearing: false)
            let zt2 = p3v.add(
                id: 9922, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 1100, y: 0),
                appearing: false)
            let zt3 = p3v.add(
                id: 9923, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 0, y: -800),
                appearing: false)
            let zt4 = p3v.add(
                id: 9924, window: nil2(), size: CGSize(width: 900, height: 600), centre: CGPoint(x: 1100, y: -800),
                appearing: false)
            for (idx, t) in [zt1, zt2, zt3, zt4].enumerated() {
                t.staged = true
                t.number = idx + 1
                t.tabTitle = "Tab \(idx + 1)"
                p3v.name(t)
            }
            let z = p3v.createZone(named: "Zone 1", colorIndex: 0, around: [zt1, zt2, zt3, zt4])

            // 1. Zero-overlap invariant between Zone header and top-row tile strip at 0.2x, 0.5x, 1.0x.
            var zoneZeroOverlapAllZooms = true
            for scale in [CGFloat(0.2), CGFloat(0.5), CGFloat(1.0)] {
                p3v.cam = Camera(scale: scale, offset: CGPoint(x: 400, y: 500))
                p3v.apply()
                p3v.layoutZones()
                let topMaxY = [zt1, zt2, zt3, zt4].map(\.layer.frame.maxY).max()!
                let dz = z.visualZone(memberMaxY: topMaxY, camScale: scale, memberStripsVisible: true)
                let headerWorld = dz.headerRect(camScale: scale)
                let stripTopWorld = topMaxY + CanvasView.header / scale
                if headerWorld.minY < stripTopWorld + (12 / scale) {
                    zoneZeroOverlapAllZooms = false
                }
            }
            ok(
                "zero-overlap invariant: Zone header clears top-row tile strip at 0.2x, 0.5x, and 1.0x",
                zoneZeroOverlapAllZooms)

            // 2. Zone Action Bar selection & mutual exclusion with PickBar + fillZone + 1-step Undo.
            p3v.choose([zt1.id, zt2.id])
            let hadPickBeforeZone = p3v.pickBar != nil && p3v.zoneActionBarView == nil
            p3v.selectedZoneID = z.id
            let zoneExcludesPick =
                p3v.selectedZoneID == z.id && p3v.chosen.isEmpty && p3v.pickBar == nil
                && p3v.zoneActionBarView != nil
            let zoneBarLabels =
                p3v.zoneActionBarView?.descendants.compactMap { ($0 as? Press)?.accessibilityLabel() } ?? []
            let curatedZoneBarOK =
                zoneBarLabels.contains("Fill Screen")
                && zoneBarLabels.contains("Arrange")
                && zoneBarLabels.contains("Colour")
                && !zoneBarLabels.contains("Close All")
                && !zoneBarLabels.contains("Share")
            let preFillRect = p3v.zoneStore.zone(id: z.id)!.worldRect
            let preFillPos = zt1.layer.position
            p3v.fillZone(id: z.id)
            land(p3v)
            let filledZoneScopeOK =
                p3v.activeWorkingScope?.kind == .zone(z.id)
                && p3v.zoneStore.zone(id: z.id)!.worldRect != preFillRect
            p3v.window?.undoManager?.undo()
            let undoRestoredZoneOK =
                abs(p3v.zoneStore.zone(id: z.id)!.worldRect.minX - preFillRect.minX) < 1
                && abs(zt1.layer.position.x - preFillPos.x) < 1
            p3v.selectedZoneID = nil
            ok(
                "Zone fillZone activates zone Working Scope, curated Zone Action Bar excludes PickBar, and 1-step Undo restores",
                hadPickBeforeZone && zoneExcludesPick && curatedZoneBarOK && filledZoneScopeOK && undoRestoredZoneOK)

            // 3. Emoji sanitizer strips Chromium speaker glyphs.
            let sanitized = BrowserRegistry.shared.cleanTitle(
                "Music \u{1F50A} - Live \u{1F507}", bundleID: "com.google.Chrome")
            ok(
                "BrowserRegistry.cleanTitle strips speaker emojis cleanly",
                !sanitized.contains("\u{1F50A}") && !sanitized.contains("\u{1F507}"))

            // 4. Wipe Compare top pills clear notch/menu bar (`focusHeadBarTopOffset + 8`), 50% button resets ratio,
            //    divider/mask/shadow/handle lock 1:1 with zero implicit CA animations during drag, and launching from
            //    zoomed-out Overview promotes both compared tiles to full 1.0x Retina (restoring LOD on dismiss).
            p3v.cam = Camera(scale: 0.35, offset: CGPoint(x: 400, y: 400))
            p3v.apply()
            zt1.lod = LOD(res: 0.5, fps: 10)
            zt2.lod = LOD(res: 0.5, fps: 10)
            zt1.wanted = LOD(res: 0.5, fps: 10)
            zt2.wanted = LOD(res: 0.5, fps: 10)
            p3v.startWipeCompare(left: zt1, right: zt2)
            let wOv = p3v.wipeCompareOverlay!
            let wipePromotedRetina = zt1.wanted.res == 1.0 && zt2.wanted.res == 1.0 && p3v.isInWipeCompare(zt1.id)
            let topOffset = p3v.focusHeadBarTopOffset + 8
            let wipeClearsTop =
                wOv.testControlPillFrame.maxY <= p3v.bounds.height - topOffset + 1
                && wOv.testLeftPillFrame.maxY <= p3v.bounds.height - topOffset + 1
            let wipeActionsDisabled =
                [wOv.testDividerActions, wOv.testEdgeShadowActions, wOv.testMaskActions, wOv.testHandleActions]
                .allSatisfy { acts in
                    acts?["position"] is NSNull && acts?["bounds"] is NSNull
                }
            let dragX: CGFloat = 340
            wOv.updateRatio(forX: dragX, snap: false)
            let wipeZeroLagLock =
                abs(wOv.testMaskWidth - dragX) < 1
                && abs(wOv.testDividerMidX - dragX) < 1
                && abs(wOv.testEdgeShadowMidX - dragX) < 1
                && abs(wOv.testHandleMidX - dragX) < 1
                && wOv.testActiveDragAnimCount == 0
            wOv.setRatio(0.25, animated: false)
            wOv.testPctButton.fire()
            let wipeClickResetOK = abs(wOv.testRatio - 0.50) < 0.01
            p3v.dismissWipeCompare()
            let wipeClearedOnDismiss = !p3v.isInWipeCompare(zt1.id) && !p3v.isInWipeCompare(zt2.id)
            // Paused (.shared) tiles must NEVER start a rogue SCStream when opened in Wipe Compare.
            let prevPaused = zt1.paused
            zt1.paused = .shared
            zt1.lod = LOD(res: 0.5, fps: 0)
            zt1.wanted = LOD(res: 0.5, fps: 0)
            p3v.startWipeCompare(left: zt1, right: zt2)
            let sharedKeptNoStream = zt1.lod.fps == 0
            p3v.dismissWipeCompare()
            zt1.paused = prevPaused
            ok(
                "Wipe Compare promotes Retina LOD from 0.35x Overview, skips rogue streams on .shared, clears top bar, resets on click, and drags 1:1 with 0 CA lag",
                wipePromotedRetina && wipeClearedOnDismiss && sharedKeptNoStream && wipeClearsTop
                    && wipeClickResetOK && wipeActionsDisabled && wipeZeroLagLock)

            // 5. PlayBar compacts when any visible overview tile intersects bottom-right expanded footprint.
            p3v.clearWorkingScope(animated: false)
            p3v.cam = Camera(scale: 0.25, offset: CGPoint(x: 1300, y: 100))
            p3v.apply()
            // zt1 at (0,0) with size 900x600 at scale 0.25 offset (1300,100) lands at x: 1187..1412, y: 25..175 (hits bottom-right!).
            let playCompactedOnTileCollision = p3v.playSmall
            ok("PlayBar compacts on any bottom-right overview tile collision", playCompactedOnTileCollision)

            // 6. Page Watch indicator never sits inside the tile occluding webpage content.
            p3v.cam = Camera(scale: 0.45, offset: CGPoint(x: 400, y: 400))
            p3v.apply()
            p3v.hover(nil)
            p3v.togglePageWatch(for: zt1, mode: .untilStill)
            p3v.syncPageWatchBadges()
            let pwTileRect = p3v.cam.toView(zt1.layer.frame)
            let pwNoInsideBadge =
                p3v.pageWatchBadge(for: zt1.id).map { b in
                    b.isHidden || !b.frame.intersects(pwTileRect)
                } ?? true
            p3v.clearPageWatch(for: zt1.id)
            ok("Page Watch never places an inside-tile badge occluding webpage content", pwNoInsideBadge)

            // 7. SplitSeam slimmed to 164 pt 4-button primary pill.
            let seamSlim = SplitSeamView(frame: NSRect(x: 0, y: 0, width: SplitSeamView.viewWidth, height: 800))
            seamSlim.relayout()
            ok("SplitSeamView primary pill is slimmed to 164 pt", abs(seamSlim.testPill.frame.width - 164) < 0.5)

            p3Win.contentView = nil
            p3Win.close()
        }

        // Layout Consistency Matrix & Concealed Marquee Checks.
        do {
            let lWin = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1728, height: 1117),
                styleMask: [.borderless], backing: .buffered, defer: false)
            lWin.isReleasedWhenClosed = false
            let lv = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1117))
            lv.wantsLayer = true
            lv.piles = []
            lWin.contentView = lv
            lv.paintInk(Settings.shared.theme)
            lv.layoutToolbar()
            lv.setZoneStore(CanvasZoneStore(defaults: MemoryDefaults()))

            let t1 = lv.add(
                id: 9101, window: nil2(), size: CGSize(width: 1100, height: 700),
                centre: CGPoint(x: 0, y: 0), appearing: false)
            t1.number = 1
            t1.used = 10
            t1.profile = "Work"
            let t3 = lv.add(
                id: 9103, window: nil2(), size: CGSize(width: 1200, height: 800),
                centre: CGPoint(x: 1300, y: 0), appearing: false)
            t3.number = 3
            t3.used = 100
            t3.profile = "Work"
            let t4 = lv.add(
                id: 9104, window: nil2(), size: CGSize(width: 700, height: 800),
                centre: CGPoint(x: 0, y: -900), appearing: false)
            t4.number = 4
            t4.used = 50
            t4.profile = "Personal"
            let t2 = lv.add(
                id: 9102, window: nil2(), size: CGSize(width: 700, height: 800),
                centre: CGPoint(x: 720, y: -900), appearing: false)
            t2.number = 2
            t2.used = 40
            t2.profile = "Personal"
            for tx in [t1, t3, t4, t2] {
                tx.staged = true
                lv.name(tx)
            }
            _ = lv.makeSplit(t4, t2, .even, mid: CGPoint(x: 360, y: -900))
            for tx in [t4, t2] {
                if let s = tx.want {
                    tx.want = nil
                    tx.morphHold = nil
                    tx.sizing = nil
                    lv.setSize(tx, size: s, centre: tx.layer.position)
                }
            }
            lv.layPiles()
            let zone1 = lv.createZone(named: "Zone 1", colorIndex: 0, around: [t1, t3, t4, t2])
            // Extra unzoned window far outside Zone 1 so scope isolation can be verified.
            let outside = lv.add(
                id: 9105, window: nil2(), size: CGSize(width: 1000, height: 650),
                centre: CGPoint(x: 6000, y: 0), appearing: false)
            outside.number = 5
            outside.used = 5
            outside.staged = true
            lv.name(outside)
            let outsideBefore = outside.layer.position

            func settleCam() {
                if let target = lv.fly?.to {
                    lv.fly = nil
                    lv.cam = target
                }
                lv.apply()
            }

            // 1. Selecting all 4 windows of Zone 1 targets .zone(zone1.id) and Fill Screen refits Zone 1 + activates scope.
            lv.choose([t1.id, t3.id, t4.id, t2.id])
            let targetAllZone = lv.arrangeTargetScope() == .zone(zone1.id)
            lv.fillScreen()
            settleCam()
            let filledZooms = [t1.zoom, t3.zoom, t4.zoom]
            let fillGaveUnequalZooms = filledZooms.max()! - filledZooms.min()! > 0.05
            let fillScopeIsZone = lv.activeWorkingScope?.kind == .zone(zone1.id)
            let outsideUntouchedOnFill = outside.layer.position == outsideBefore
            ok(
                "Selecting all Zone 1 windows routes Magic Fit to .zone, activates scope, and leaves outside tile untouched",
                targetAllZone && fillScopeIsZone && outsideUntouchedOnFill)

            // 2. Switching from Fill Screen -> Grid, Profile, Around, Recent normalizes zooms to 1.0,
            //    preserves Split proportions, keeps zero tile overlap, zero header overlap, and Undo restores Fill zooms.
            var allLayoutsClean = true
            var undoRestoredZooms = false
            for (idx, kind) in [Layout.grid, .profile, .around, .recent].enumerated() {
                if idx == 0 {
                    lv.choose([t1.id, t3.id, t4.id, t2.id])
                } else {
                    lv.choose([])
                    lv.selectedZoneID = nil
                }
                lv.arrange(kind)
                settleCam()
                let leaders = lv.zoneLeaderTiles(zone1.id)
                let zoomsNormalized = leaders.allSatisfy { abs($0.zoom - 1.0) < 0.005 }
                let splitMatched = abs(t4.zoom - 1.0) < 0.005 && abs(t2.zoom - 1.0) < 0.005
                let blocks = leaders.map { lv.block($0) }
                var zeroOverlap = true
                for i in 0..<blocks.count {
                    for j in (i + 1)..<blocks.count where blocks[i].intersects(blocks[j]) {
                        zeroOverlap = false
                    }
                }
                let zNow = lv.zoneStore.zone(id: zone1.id)!
                let memberMaxY = blocks.map(\.maxY).max() ?? 0
                let dz = zNow.visualZone(memberMaxY: memberMaxY, camScale: lv.cam.scale, memberStripsVisible: true)
                let stripTopScreen =
                    lv.cam.toView(CGRect(x: 0, y: memberMaxY, width: 1, height: 1)).minY + CanvasView.header
                let headerBottomScreen = lv.cam.toView(dz.headerRect(camScale: lv.cam.scale)).minY
                let headerClear = headerBottomScreen - stripTopScreen >= 12
                let stillUntouched = outside.layer.position == outsideBefore
                if !(zoomsNormalized && splitMatched && zeroOverlap && headerClear && stillUntouched) {
                    allLayoutsClean = false
                    print(
                        "DEBUG layout \(kind): zNorm=\(zoomsNormalized) split=\(splitMatched) overlap=\(zeroOverlap) hdr=\(headerClear) out=\(stillUntouched) gap=\(headerBottomScreen - stripTopScreen)"
                    )
                }
                if idx == 0 && fillGaveUnequalZooms {
                    lWin.undoManager?.undo()
                    undoRestoredZooms =
                        abs(t1.zoom - filledZooms[0]) < 0.01 && abs(t3.zoom - filledZooms[1]) < 0.01
                        && abs(t4.zoom - filledZooms[2]) < 0.01
                    lWin.undoManager?.redo()
                }
            }
            ok(
                "Zone Fill->Grid/Profile/Around/Recent normalizes zoom to 1.0 with zero overlap, header clearance, and Undo",
                allLayoutsClean && (!fillGaveUnequalZooms || undoRestoredZooms))

            // 3. activeWorkingScope(.selection) scopes Arrange without scrambling outside tiles.
            lv.clearWorkingScope(animated: false)
            lv.selectedZoneID = nil
            lv.choose([t1.id, t3.id])
            lv.fillScreen()
            settleCam()
            lv.choose([])
            let scopeBeforeArrange = lv.activeWorkingScope?.kind
            let isSelScope: Bool = {
                if case .selection = scopeBeforeArrange { return true }
                return false
            }()
            let selTarget = lv.arrangeTargetScope()
            let matchesSelectionScope: Bool = {
                if case .selection(let ids) = selTarget {
                    return Set(ids) == Set([t1.id, t3.id])
                }
                return false
            }()
            let outPosBefore = outside.layer.position
            lv.arrange(.grid)
            settleCam()
            ok(
                "activeWorkingScope(.selection) keeps Arrange scoped and never scrambles outside tiles",
                isSelScope && matchesSelectionScope && outside.layer.position == outPosBefore)

            // 4. Concealed standalone & Split pair are marquee-drag-selectable inside a Zone, show PickMark above Frost,
            //    and Arrange moves them while keeping concealed state & frost intact.
            let cWin = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1728, height: 1117),
                styleMask: [.borderless], backing: .buffered, defer: false)
            cWin.isReleasedWhenClosed = false
            let cv = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1117))
            cv.wantsLayer = true
            cv.piles = []
            cWin.contentView = cv
            cv.paintInk(Settings.shared.theme)
            cv.layoutToolbar()
            cv.setZoneStore(CanvasZoneStore(defaults: MemoryDefaults()))
            let c1 = cv.add(
                id: 9201, window: nil2(), size: CGSize(width: 1100, height: 700),
                centre: CGPoint(x: 0, y: 0), appearing: false)
            let c3 = cv.add(
                id: 9203, window: nil2(), size: CGSize(width: 1200, height: 800),
                centre: CGPoint(x: 1300, y: 0), appearing: false)
            let c4 = cv.add(
                id: 9204, window: nil2(), size: CGSize(width: 700, height: 800),
                centre: CGPoint(x: 0, y: -900), appearing: false)
            let c2 = cv.add(
                id: 9202, window: nil2(), size: CGSize(width: 700, height: 800),
                centre: CGPoint(x: 720, y: -900), appearing: false)
            for (idx, tx) in [c1, c3, c4, c2].enumerated() {
                tx.number = idx + 1
                tx.used = Double(10 + idx * 10)
                tx.staged = true
                cv.name(tx)
            }
            _ = cv.makeSplit(c4, c2, .even, mid: CGPoint(x: 360, y: -900))
            for tx in [c4, c2] {
                if let s = tx.want {
                    tx.want = nil
                    tx.morphHold = nil
                    tx.sizing = nil
                    cv.setSize(tx, size: s, centre: tx.layer.position)
                }
            }
            cv.layPiles()
            let cZone = cv.createZone(named: "Hidden Zone", colorIndex: 0, around: [c1, c3, c4, c2])
            for tx in [c1, c3, c4, c2] {
                cv.concealed.insert(String(tx.id))
                cv.frost(tx)
                cv.setPaused(tx, .concealed)
            }
            cv.cam = cv.allView(cZone.worldRect)
            cv.apply()
            let zBox = cZone.worldRect
            let emptyInterior = cv.cam.toView(CGRect(x: zBox.minX + 8, y: zBox.minY + 8, width: 1, height: 1)).origin
            // Single interior mouseDown must NOT swallow drag (returns false, defers select until mouseUp).
            let interiorDidNotSwallow = !cv.handleZoneMouseDown(at: emptyInterior)
            _ = cv.handleZoneMouseDragged(at: CGPoint(x: emptyInterior.x + 12, y: emptyInterior.y + 12))
            let dragClearedPending = !cv.handleZoneMouseUp(
                at: CGPoint(x: emptyInterior.x + 12, y: emptyInterior.y + 12))
            // Plain click (no drag) selects the Zone on mouseUp.
            _ = cv.handleZoneMouseDown(at: emptyInterior)
            let clickSelectedZone = cv.handleZoneMouseUp(at: emptyInterior) && cv.selectedZoneID == cZone.id
            // Marquee box sweeps over all concealed tiles (including concealed Split 4|2).
            cv.selectedZoneID = nil
            let vr = cv.cam.toView(zBox)
            cv.boxBegin(vr.origin, adds: false, flips: false)
            cv.boxTo(CGPoint(x: vr.maxX, y: vr.maxY))
            cv.boxEnd()
            let allConcealedSelected = [c1, c3, c4, c2].allSatisfy { tx in
                cv.chosen.contains(tx.id) && tx.mark != nil && tx.frost != nil
                    && tx.mark!.zPosition > tx.frost!.zPosition
            }
            let posBeforeArrange = [c1, c3, c4, c2].map(\.layer.position)
            cv.arrange(.grid)
            let allStillConcealed = [c1, c3, c4, c2].allSatisfy { cv.isConcealed($0) && $0.paused == .concealed }
            let concealedMoved = [c1, c3, c4, c2].map(\.layer.position) != posBeforeArrange
            cWin.contentView = nil
            cWin.close()
            ok(
                "Concealed standalone & Split tiles are marquee-selectable inside Zones (PickMark above Frost) and arrange safely (swallow=\(interiorDidNotSwallow) dragClear=\(dragClearedPending) click=\(clickSelectedZone) sel=\(allConcealedSelected) still=\(allStillConcealed) moved=\(concealedMoved))",
                interiorDidNotSwallow && dragClearedPending && clickSelectedZone
                    && allConcealedSelected && allStillConcealed && concealedMoved)

            // Split, Zone, Working View, and Minimap checks.
            // #9: Tilted lid (lidAway) preserves launchWaiting() past 60 s so saved layout is never wiped.
            do {
                let lvLid = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
                lvLid.launchIDs = ["1", "2"]
                lvLid.savedAt = Date().addingTimeInterval(-70)
                lvLid.lidAway = true
                let keptWhileTilted = lvLid.launchWaiting().count == 2
                lvLid.lidAway = false
                let expiredWhenOpen = lvLid.launchWaiting().isEmpty
                ok(
                    "tilted lid (lidAway) preserves saved launchWaiting places past 60 s until lid opens",
                    keptWhileTilted && expiredWhenOpen)
            }

            // #10: Undo of Fill Zone clears activeWorkingScope and refits camera; #20: single covering zone Fill clears scope.
            do {
                let zWin = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                zWin.isReleasedWhenClosed = false
                let zv = CanvasView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
                zv.wantsLayer = true
                zv.piles = []
                zWin.contentView = zv
                zv.paintInk(Settings.shared.theme)
                zv.setZoneStore(CanvasZoneStore(defaults: MemoryDefaults()))
                let za = zv.add(
                    id: 9401, window: nil2(), size: CGSize(width: 900, height: 600),
                    centre: CGPoint(x: 0, y: 0), appearing: false)
                let zb = zv.add(
                    id: 9402, window: nil2(), size: CGSize(width: 900, height: 600),
                    centre: CGPoint(x: 1000, y: 0), appearing: false)
                za.staged = true
                zb.staged = true
                let singleZone = zv.createZone(named: "All", colorIndex: 0, around: [za, zb])
                // #20: Filling all windows via single covering zone clears working scope.
                zv.choose([])
                zv.selectedZoneID = nil
                zv.fillScreen()
                if let f = zv.fly?.to {
                    zv.fly = nil
                    zv.cam = f
                }
                let singleZoneFillClearsScope = zv.activeWorkingScope == nil

                // #10: fillZone sets scope; Undo clears scope and triggers camera refit.
                let zc = zv.add(
                    id: 9403, window: nil2(), size: CGSize(width: 900, height: 600),
                    centre: CGPoint(x: 4000, y: 0), appearing: false)
                zc.staged = true
                zv.fillZone(id: singleZone.id)
                if let f = zv.fly?.to {
                    zv.fly = nil
                    zv.cam = f
                }
                let scopeActiveAfterFillZone = zv.activeWorkingScope?.kind == .zone(singleZone.id)
                zWin.undoManager?.undo()
                let undoClearedScopeAndRefit =
                    zv.activeWorkingScope == nil
                    && (zv.fly != nil || zv.cam.toView(zc.layer.frame).intersects(zv.bounds))

                // #19: Escape clears selectedZoneID and hides zoneActionBarView.
                zv.selectedZoneID = singleZone.id
                let hadZoneBar = zv.zoneActionBarView != nil
                if let esc = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                    isARepeat: false, keyCode: UInt16(kVK_Escape))
                {
                    zv.keyDown(with: esc)
                }
                let escClearedZone = zv.selectedZoneID == nil && zv.zoneActionBarView == nil

                // #14: <= 4 pt zone header drag at 0.25x zoom never nudges window positions.
                zv.cam = Camera(scale: 0.25, offset: CGPoint(x: 500, y: 400))
                zv.apply()
                zv.layoutZones()
                let zNow14 = zv.zoneStore.zone(id: singleZone.id)!
                let dzNow = zNow14.visualZone(
                    memberMaxY: max(za.layer.frame.maxY, zb.layer.frame.maxY), camScale: zv.cam.scale,
                    memberStripsVisible: true)
                let hdrWorld = dzNow.headerRect(camScale: zv.cam.scale)
                let hdrPt = zv.cam.toView(CGRect(x: hdrWorld.midX, y: hdrWorld.midY, width: 1, height: 1)).origin
                let posBeforeSmallDrag = za.layer.position
                let rectBeforeSmallDrag = zNow14.worldRect
                _ = zv.handleZoneMouseDown(at: hdrPt)
                _ = zv.handleZoneMouseDragged(at: CGPoint(x: hdrPt.x + 3, y: hdrPt.y))
                _ = zv.handleZoneMouseUp(at: CGPoint(x: hdrPt.x + 3, y: hdrPt.y))
                let smallDragZeroNudge =
                    za.layer.position == posBeforeSmallDrag
                    && zv.zoneStore.zone(id: singleZone.id)!.worldRect == rectBeforeSmallDrag

                // #15: Invisible/tiny zone header buttons (screenW <= 120 pt) ignore clicks.
                zv.cam = Camera(scale: 0.04, offset: CGPoint(x: 500, y: 400))
                zv.apply()
                zv.layoutZones()
                let zNow15 = zv.zoneStore.zone(id: singleZone.id)!
                let tinyDZ = zNow15.visualZone(
                    memberMaxY: max(za.layer.frame.maxY, zb.layer.frame.maxY), camScale: zv.cam.scale,
                    memberStripsVisible: true)
                let hideWorld = tinyDZ.hideButtonRect(camScale: zv.cam.scale)
                let hidePt = zv.cam.toView(CGRect(x: hideWorld.midX, y: hideWorld.midY, width: 1, height: 1)).origin
                let concealedBeforeTiny = zNow15.concealed
                let tinyHandled = zv.handleZoneMouseDown(at: hidePt)
                let tinyIgnored = !tinyHandled && zv.zoneStore.zone(id: singleZone.id)!.concealed == concealedBeforeTiny

                // #11: Arranging & Filling a selection beside an unrelated empty zone never drops members inside it.
                let emptyZone = CanvasZone(
                    name: "Empty", colorIndex: 2,
                    worldRect: CGRect(x: 4550, y: -400, width: 1400, height: 900))
                zv.zoneStore.upsert(emptyZone)
                zv.layoutZones()
                let zd = zv.add(
                    id: 9404, window: nil2(), size: CGSize(width: 900, height: 600),
                    centre: CGPoint(x: 3100, y: 0), appearing: false)
                zd.staged = true
                zv.selectedZoneID = nil
                zv.clearWorkingScope(animated: false)
                zv.choose([zc.id, zd.id])
                zv.arrange(.grid)
                let gridKeptEmptyZoneEmpty = zv.tilesInZone(emptyZone.id).isEmpty
                zv.choose([zc.id, zd.id])
                zv.fillScreen()
                let fillKeptEmptyZoneEmpty = zv.tilesInZone(emptyZone.id).isEmpty

                // #18: WorkingScope selection chip uses leaderCount for stacked cards and updates on close.
                let sTop = zv.add(
                    id: 9405, window: nil2(), size: CGSize(width: 800, height: 500),
                    centre: CGPoint(x: -2000, y: 0), appearing: false)
                let sUnder = zv.add(
                    id: 9406, window: nil2(), size: CGSize(width: 800, height: 500),
                    centre: CGPoint(x: -2000, y: 0), appearing: false)
                let sPeer = zv.add(
                    id: 9407, window: nil2(), size: CGSize(width: 800, height: 500),
                    centre: CGPoint(x: -1000, y: 0), appearing: false)
                zv.piles = [[sTop.id, sUnder.id]]
                zv.activeWorkingScope = WorkingScope(
                    kind: .selection([sTop.id, sUnder.id, sPeer.id]),
                    camera: zv.cam,
                    worldRect: CGRect(x: -2400, y: -300, width: 1800, height: 600),
                    label: "3 windows")
                zv.pruneWorkingScope()
                let stackLabelOK = zv.activeWorkingScope?.label == "2 windows"
                let spA = zv.add(
                    id: 9415, window: nil2(), size: CGSize(width: 600, height: 500),
                    centre: CGPoint(x: -3600, y: 0), appearing: false)
                let spB = zv.add(
                    id: 9416, window: nil2(), size: CGSize(width: 600, height: 500),
                    centre: CGPoint(x: -2994, y: 0), appearing: false)
                _ = zv.makeSplit(spA, spB, .even, mid: CGPoint(x: -3300, y: 0))
                zv.activeWorkingScope = WorkingScope(
                    kind: .selection([sTop.id, sUnder.id, sPeer.id, spA.id, spB.id]),
                    camera: zv.cam,
                    worldRect: CGRect(x: -4000, y: -300, width: 3200, height: 600),
                    label: "3 windows")
                zv.pruneWorkingScope()
                let leaderCountLabelOK = stackLabelOK && zv.activeWorkingScope?.label == "4 windows"

                // #17: Single stray AX timeout does not blacklist; 3 failures suppress until 5 s TTL expires.
                let sk = StrayWindowKey(pid: 4242, id: 8888)
                zv.recordStrayFailure(sk, now: 100)
                let notSuppressedAfter1 = !zv.isStraySuppressed(sk, now: 100.1)
                zv.recordStrayFailure(sk, now: 100.2)
                let notSuppressedAfter2 = !zv.isStraySuppressed(sk, now: 100.3)
                zv.recordStrayFailure(sk, now: 100.4)
                let suppressedAfter3 = zv.isStraySuppressed(sk, now: 101.0)
                let expiredAfterTTL = !zv.isStraySuppressed(sk, now: 106.0)

                // #24: Unpausing a .shared tile during Wipe Compare clears its still screenshot and switches to the live surface.
                func tinyCG(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGImage {
                    let ctx = CGContext(
                        data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
                    ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
                    return ctx.makeImage()!
                }
                let stillPic = tinyCG(1, 0, 0)
                let livePic = tinyCG(0, 0, 1)
                za.paused = .shared
                za.layer.contents = livePic
                zv.startWipeCompare(left: za, right: zb)
                zv.testSetWipeSharedImage(stillPic, for: za.id)
                zv.syncWipeCompare()
                let showedStillWhileShared =
                    (zv.wipeCompareOverlay?.testLeftContents as AnyObject?) === (stillPic as AnyObject)
                za.paused = nil
                zv.syncWipeCompare()
                let wipeUnpauseOK =
                    showedStillWhileShared && zv.testWipeSharedImage(for: za.id) == nil
                    && (zv.wipeCompareOverlay?.testLeftContents as AnyObject?) === (livePic as AnyObject)
                zv.dismissWipeCompare()

                // #22: watchStageManager triggers off-main SystemPrefsCache refresh so Stage Manager flips surface within 2 ticks.
                let prevSMReader = SystemPrefsCache.readerForTesting
                let prevSMSnap = SystemPrefsCache.snapshot
                var smVal = false
                SystemPrefsCache.readerForTesting = {
                    var s = SystemPrefsCache.Snapshot()
                    s.stageManagerOn = smVal
                    return s
                }
                var initSnap = SystemPrefsCache.Snapshot()
                initSnap.stageManagerOn = false
                SystemPrefsCache.setForTesting(initSnap, refreshedAt: CACurrentMediaTime() - 1.0)
                zv.stageManagerCame = false
                smVal = true
                zv.watchStageManager()
                let smDeadline = Date().addingTimeInterval(1.0)
                while !SystemPrefsCache.stageManagerOn && Date() < smDeadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
                zv.watchStageManager()
                let smNoticedQuickly = zv.stageManagerCame == true
                zv.hideToast()
                SystemPrefsCache.readerForTesting = prevSMReader
                SystemPrefsCache.setForTesting(prevSMSnap)

                // Blocker #1: Real lidFalls() entry point immediately preempts an active calm teardown drain.
                let lidV = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
                lidV.lidAway = true
                lidV.systemAsleep = false
                var preemptedUrgent = false
                lidV.testRegisterPendingCalmTeardown { urgent, ready in
                    preemptedUrgent = urgent && ready
                    lidV.testClearPendingCalmTeardown()
                }
                lidV.lidFalls(seen: 60, at: CACurrentMediaTime())
                lidV.testClearPendingCalmTeardown()
                let lidPreemptViaEntryPointOK = preemptedUrgent

                // Leftover E: Undoing a plain "Move" never resurrects an already-exited Working Scope.
                zv.activeWorkingScope = WorkingScope(
                    kind: .selection([za.id, zb.id]),
                    camera: zv.cam,
                    worldRect: CGRect(x: -500, y: -400, width: 2000, height: 800),
                    label: "2 windows")
                zv.registerUndo("Move", zv.centres())
                zv.clearWorkingScope(animated: false)
                zWin.undoManager?.undo()
                let moveUndoPreservedClearedScope = zv.activeWorkingScope == nil

                // User feedback #138-#140: Top-center Command Pill & grabber ALWAYS sit strictly outside/above tile
                // body in zoomed-in tileView (both notched & notchless), and long tile names truncate cleanly 12 pt
                // before the bar/grabber (with PNG visual check in Graphite & Paper).
                for (themeName, pngName) in [
                    ("Graphite", "zoomed-top-bar-graphite.png"), ("Paper", "zoomed-top-bar-paper.png"),
                ] {
                    UserDefaults.standard.setVolatileDomain(
                        ["theme": themeName, "toolbarPlace": "Top", "topGrabber": true, "motion": false],
                        forName: UserDefaults.argumentDomain)
                    HotSettings.shared.refresh()
                    let zTopV = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1085))
                    zTopV.wantsLayer = true
                    zTopV.lens.bounds = zTopV.bounds
                    zTopV.lens.position = CGPoint(x: zTopV.bounds.midX, y: zTopV.bounds.midY)
                    zTopV.makeMap()
                    zTopV.paintInk(Settings.shared.theme)
                    let longTile = zTopV.add(
                        id: 9501, window: nil2(), size: CanvasView.workSize,
                        centre: CGPoint(x: 0, y: 0), appearing: false)
                    longTile.staged = true
                    longTile.number = 1
                    longTile.keyText.string = "1"
                    let mockW = Int(CanvasView.workSize.width)
                    let mockH = Int(CanvasView.workSize.height)
                    if let mc = CGContext(
                        data: nil, width: mockW, height: mockH, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                    {
                        mc.setFillColor(
                            NSColor(white: Settings.shared.theme.light ? 0.98 : 0.09, alpha: 1).cgColor)
                        mc.fill(CGRect(x: 0, y: 0, width: mockW, height: mockH))
                        mc.setFillColor(
                            NSColor(calibratedRed: 0.28, green: 0.18, blue: 0.10, alpha: 1).cgColor)
                        mc.fill(CGRect(x: 0, y: mockH - 42, width: mockW, height: 42))
                        longTile.layer.contents = mc.makeImage()
                    }
                    longTile.layer.backgroundColor = nil
                    longTile.tabTitle = String(repeating: "Very Long Project Documentation Title Segment ", count: 4)
                    zTopV.name(longTile)
                    zTopV.focus = longTile
                    zTopV.cam = zTopV.tileView(longTile)
                    zTopV.apply()
                    zTopV.barsNear = false
                    zTopV.fadeBars()
                    let tileRectView = zTopV.cam.toView(longTile.layer.frame)
                    let grabberOutsideTile =
                        zTopV.focusGrabber.map { !$0.isHidden && $0.frame.minY >= tileRectView.maxY } == true
                    let grabberPillMinX =
                        zTopV.focusGrabber.map { ($0.frame.midX - FocusGrabberView.pillSize.width / 2).rounded() }
                        ?? zTopV.bounds.midX
                    let labelMaxXWithGrabber =
                        tileRectView.minX + longTile.label.position.x + longTile.label.bounds.width
                    let truncatedBeforeGrabber = labelMaxXWithGrabber <= grabberPillMinX - 11.5

                    // Reveal Command Pill and confirm bar shares exact Overview 16 pt top inset / 34 pt height + title truncates 12 pt before it.
                    zTopV.revealTopCommandBar()
                    zTopV.layoutToolbar()
                    zTopV.relayoutVisibleTileLabels()
                    let barFrame = zTopV.toolbar?.frame ?? .zero
                    let barMatchesOverview =
                        !barFrame.isEmpty && abs(barFrame.height - 34) <= 0.5
                        && abs(barFrame.maxY - (zTopV.bounds.height - zTopV.centeredTopSafeInset())) <= 0.5
                    let labelMaxXWithBar =
                        tileRectView.minX + longTile.label.position.x + longTile.label.bounds.width
                    let truncatedBeforeBar = labelMaxXWithBar <= barFrame.minX - 11.5
                    if let outDir = ProcessInfo.processInfo.environment["STACK_OUT"],
                        let ctx = CGContext(
                            data: nil, width: Int(zTopV.bounds.width), height: Int(zTopV.bounds.height),
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                    {
                        ctx.setFillColor(Settings.shared.theme.base.cgColor)
                        ctx.fill(zTopV.bounds)
                        zTopV.world.transform = CATransform3DMakeScale(zTopV.cam.scale, zTopV.cam.scale, 1)
                        zTopV.world.position = zTopV.cam.offset
                        let host = CALayer()
                        host.frame = zTopV.bounds
                        zTopV.world.removeFromSuperlayer()
                        host.addSublayer(zTopV.world)
                        host.render(in: ctx)
                        if let bar = zTopV.toolbar {
                            let repBar = bar.bitmapImageRepForCachingDisplay(in: bar.bounds)!
                            bar.cacheDisplay(in: bar.bounds, to: repBar)
                            if let barCG = repBar.cgImage {
                                ctx.draw(barCG, in: bar.frame)
                            }
                        }
                        if let img = ctx.makeImage() {
                            let rep = NSBitmapImageRep(cgImage: img)
                            if let png = rep.representation(using: .png, properties: [:]) {
                                try? png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(pngName))
                            }
                        }
                    }
                    ok(
                        "\(themeName): zoomed-in grabber sits centered outside tile, Command Pill keeps Overview 16 pt / 34 pt position, and tile name truncates cleanly before both",
                        grabberOutsideTile && truncatedBeforeGrabber && barMatchesOverview && truncatedBeforeBar)
                }
                UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()

                // User feedback #141: 4-finger tap (toggleFocusOverview) is a pure Focus <-> Zoomed Canvas View toggle
                // that NEVER escalates or resets zoom out to All Windows (both with & without WorkingScope).
                do {
                    let t4Win = NSWindow(
                        contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                        styleMask: [.borderless], backing: .buffered, defer: false)
                    t4Win.isReleasedWhenClosed = false
                    let t4v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
                    t4v.wantsLayer = true
                    t4v.piles = []
                    t4Win.contentView = t4v
                    t4v.places = [CGRect(x: 4000, y: 4000, width: 1440, height: 900)]
                    let tiles4 = (0..<5).map { i -> Tile in
                        let t = t4v.add(
                            id: CGWindowID(9601 + i), window: nil2(), size: CGSize(width: 900, height: 600),
                            centre: CGPoint(x: CGFloat(i) * 1200, y: 0), appearing: false)
                        t.staged = true
                        t.used = Double(50 - i)
                        t4v.name(t)
                        return t
                    }
                    func settle4() {
                        if let to = t4v.fly?.to {
                            t4v.fly = nil
                            t4v.cam = to
                            t4v.apply()
                        }
                    }
                    // Case 1: Manually zoomed canvas (NO WorkingScope) -> 4-finger tap toggles Focus <-> Zoomed View indefinitely.
                    let manualZoom = Camera(scale: 0.45, offset: CGPoint(x: 220, y: 420))
                    t4v.cam = manualZoom
                    t4v.apply()
                    t4v.focus = tiles4[0]
                    t4v.hover(nil)
                    t4v.toggleFocusOverview()  // tap 1: into tile 0, saves manualZoom
                    settle4()
                    let tap1Entered = t4v.cam.near(t4v.tileView(tiles4[0]))
                    t4v.toggleFocusOverview()  // tap 2: back to manualZoom
                    settle4()
                    let tap2BackToManual = t4v.cam.near(manualZoom)
                    t4v.hover(nil)
                    t4v.toggleFocusOverview()  // tap 3 (pointer on empty canvas!): back INTO tile 0, NEVER All Windows!
                    settle4()
                    let tap3BackIntoTile = t4v.cam.near(t4v.tileView(tiles4[0]))
                    t4v.toggleFocusOverview()  // tap 4: back to manualZoom again!
                    settle4()
                    let tap4BackToManual = t4v.cam.near(manualZoom)

                    // Case 2: With WorkingScope (4-tile subset) -> 4-finger tap never clears scope or zooms to all 5 tiles.
                    t4v.choose(Set(tiles4.prefix(4).map(\.id)))
                    t4v.fillScreen()
                    settle4()
                    t4v.choose([])
                    let scopeCam4 = t4v.activeWorkingScope!.camera
                    t4v.focus = tiles4[0]
                    t4v.toggleFocusOverview()  // into tile 0
                    settle4()
                    t4v.toggleFocusOverview()  // back to 4-tile scope
                    settle4()
                    let backToScope = t4v.cam.near(scopeCam4) && t4v.activeWorkingScope != nil
                    t4v.hover(nil)
                    t4v.toggleFocusOverview()  // tap again on empty canvas -> back INTO tile 0 (scope kept!)
                    settle4()
                    let keptScopeAndEntered = t4v.cam.near(t4v.tileView(tiles4[0])) && t4v.activeWorkingScope != nil
                    t4v.toggleFocusOverview()  // back to 4-tile scope
                    settle4()
                    let backToScopeAgain = t4v.cam.near(scopeCam4) && t4v.activeWorkingScope != nil
                    // Explicit All Windows ("All ↗" / fitAll) exits to full 5-tile canvas and clears scope.
                    t4v.exitWorkingScopeToAllWindows()
                    settle4()
                    let explicitAllCleared = t4v.activeWorkingScope == nil && t4v.cam.near(t4v.allView()!)
                    t4Win.contentView = nil
                    t4Win.close()
                    ok(
                        "4-finger tap (toggleFocusOverview) is a pure Focus <-> Zoomed/WorkingScope toggle and never escalates to All Windows",
                        tap1Entered && tap2BackToManual && tap3BackIntoTile && tap4BackToManual
                            && backToScope && keptScopeAndEntered && backToScopeAgain && explicitAllCleared)
                }

                // User feedback #146: Both-hidden Split Focus keeps frost 1:1 with pane bounds on entry, at 65/35,
                // during seam drag, and after endSplitPair, and click-to-show cleanly unconceals a hidden half.
                do {
                    UserDefaults.standard.setVolatileDomain(
                        ["theme": "Graphite", "motion": false], forName: UserDefaults.argumentDomain)
                    HotSettings.shared.refresh()
                    let shWin = NSWindow(
                        contentRect: NSRect(x: 0, y: 0, width: 1728, height: 1085),
                        styleMask: [.borderless], backing: .buffered, defer: false)
                    shWin.isReleasedWhenClosed = false
                    let shv = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1085))
                    shv.wantsLayer = true
                    shv.lens.bounds = shv.bounds
                    shv.lens.position = CGPoint(x: shv.bounds.midX, y: shv.bounds.midY)
                    shv.piles = []
                    shWin.contentView = shv
                    shv.places = [
                        CGRect(x: 4000, y: 4000, width: 1728, height: 1085),
                        CGRect(x: 6000, y: 4000, width: 1728, height: 1085),
                    ]
                    shv.paintInk(Settings.shared.theme)
                    let shL = shv.add(
                        id: 9701, window: nil2(), size: CGSize(width: 700, height: 600),
                        centre: CGPoint(x: 0, y: 0), appearing: false)
                    let shR = shv.add(
                        id: 9702, window: nil2(), size: CGSize(width: 700, height: 600),
                        centre: CGPoint(x: 720, y: 0), appearing: false)
                    shL.staged = true
                    shR.staged = true
                    shv.name(shL)
                    shv.name(shR)
                    let shPair = shv.makeSplit(shL, shR, .even, mid: CGPoint(x: 360, y: 0))!
                    for t in [shL, shR] {
                        shv.concealed.insert(String(t.id))
                        shv.frost(t)
                        shv.setPaused(t, .concealed)
                    }
                    shv.openSplit(shPair, on: shL)
                    // Hidden Split Focus entry hides strips/shadows and pre-sizes concealed halves to exact target
                    // split ratio before landing (zero purple background flash or post-landing snap).
                    let preLandHalfSizes = shv.halves(shPair.ratio)
                    let entryPreSizedOK =
                        shL.strip.isHidden && shR.strip.isHidden && shL.shadow.isHidden && shR.shadow.isHidden
                        && abs(shL.layer.bounds.width - (preLandHalfSizes.left.width * shL.zoom).rounded()) <= 1
                        && abs(shL.layer.bounds.height - (preLandHalfSizes.left.height * shL.zoom).rounded()) <= 1
                        && shL.frost?.frame == shL.layer.bounds && shR.frost?.frame == shR.layer.bounds
                    shv.fly = nil
                    shv.layoutSplitPair(shPair, animated: false)
                    let entryFrostOK =
                        entryPreSizedOK && shL.frost?.frame == shL.layer.bounds
                        && shR.frost?.frame == shR.layer.bounds
                        && shL.layer.bounds.height > 900 && shR.layer.bounds.height > 900
                    // Real NSEvent drag directly on SplitSeamView spanning > 0.10 s so dragSamples pruning runs
                    // (regression for Swift exclusivity SIGABRT crash in dragSamples.removeAll).
                    var realSeamDragOK = false
                    if let seam = shv.splitSeam {
                        let midWin = seam.convert(NSPoint(x: seam.bounds.midX, y: seam.bounds.midY), to: nil)
                        func seamEv(_ type: NSEvent.EventType, x: CGFloat, t: TimeInterval) -> NSEvent {
                            NSEvent.mouseEvent(
                                with: type, location: NSPoint(x: x, y: midWin.y), modifierFlags: [],
                                timestamp: t, windowNumber: shWin.windowNumber, context: nil,
                                eventNumber: 0, clickCount: 1, pressure: 1)!
                        }
                        seam.mouseDown(with: seamEv(.leftMouseDown, x: midWin.x, t: 10.0))
                        for step in 1...10 {
                            seam.mouseDragged(
                                with: seamEv(
                                    .leftMouseDragged, x: midWin.x + CGFloat(step * 18),
                                    t: 10.0 + Double(step) * 0.015))
                        }
                        seam.mouseUp(with: seamEv(.leftMouseUp, x: midWin.x + 180, t: 10.17))
                        let settled = drainSplitGlideCheckingFrost([shL, shR])
                        realSeamDragOK =
                            settled && !shv.splitState.draggingSeam && shL.frost?.frame == shL.layer.bounds
                            && shR.frost?.frame == shR.layer.bounds
                            && seam.takes(NSPoint(x: seam.bounds.midX + 5, y: seam.bounds.midY))
                        shv.setSplitRatio(.even)
                        _ = drainSplitGlideCheckingFrost([shL, shR])
                    }
                    if let outDir = ProcessInfo.processInfo.environment["STACK_OUT"],
                        let ctx = CGContext(
                            data: nil, width: Int(shv.bounds.width), height: Int(shv.bounds.height),
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                    {
                        ctx.setFillColor(NSColor.black.cgColor)
                        ctx.fill(shv.bounds)
                        shv.world.transform = CATransform3DMakeScale(shv.cam.scale, shv.cam.scale, 1)
                        shv.world.position = shv.cam.offset
                        let host = CALayer()
                        host.frame = shv.bounds
                        shv.world.removeFromSuperlayer()
                        host.addSublayer(shv.world)
                        host.render(in: ctx)
                        if let img = ctx.makeImage() {
                            let rep = NSBitmapImageRep(cgImage: img)
                            if let png = rep.representation(using: .png, properties: [:]) {
                                try? png.write(
                                    to: URL(fileURLWithPath: outDir).appendingPathComponent(
                                        "split-both-hidden-dark.png"))
                            }
                        }
                        shv.world.removeFromSuperlayer()
                        shv.lens.addSublayer(shv.world)
                    }
                    func drainSplitGlideCheckingFrost(_ tilesToCheck: [Tile]) -> Bool {
                        var everyFrameOK = true
                        for _ in 0..<120 {
                            let done = shv.testStepSplitGlide(dt: 1.0 / 60.0)
                            for t in tilesToCheck where shv.isConcealed(t) {
                                if t.frost?.frame != t.layer.bounds { everyFrameOK = false }
                            }
                            if done { break }
                        }
                        return everyFrameOK
                    }
                    shv.setSplitRatio(.wideLeft)
                    let ratioGlideOK = drainSplitGlideCheckingFrost([shL, shR])
                    let ratioFrostOK =
                        ratioGlideOK && shL.frost?.frame == shL.layer.bounds && shR.frost?.frame == shR.layer.bounds
                        && shL.layer.bounds.width > shR.layer.bounds.width
                    shv.dragSplitSeam(to: shv.bounds.width * 0.42)
                    let dragFrostOK =
                        shL.frost?.frame == shL.layer.bounds && shR.frost?.frame == shR.layer.bounds
                    shv.endSplitSeamDrag(at: shv.bounds.width * 0.42, velocityX: 0)
                    let dragSettleOK = drainSplitGlideCheckingFrost([shL, shR])
                    // A cancelled seam drag (Escape, Cmd-Tab) goes back to the committed ratio the windows still have,
                    // not the preview ratio the drag wrote into splitPair.
                    let committedRatio = shv.splitPair?.ratio
                    shv.dragSplitSeam(to: shv.bounds.width * (committedRatio == .wideLeft ? 0.15 : 0.85))
                    let seamPreviewMoved = shv.splitPair?.ratio != committedRatio
                    shv.cancelSplitSeamDrag()
                    let committedLeftWidth = committedRatio.map { shv.halves($0).left.width }
                    let seamCancelOK =
                        seamPreviewMoved && !shv.splitState.draggingSeam && shv.splitPair?.ratio == committedRatio
                        && shv.splits.first(where: { $0.has(shL.id) })?.ratio == committedRatio
                        && committedLeftWidth.map { abs(shL.layer.bounds.width - $0) <= 1 } == true
                        && shL.frost?.frame == shL.layer.bounds && shR.frost?.frame == shR.layer.bounds
                    // Click-to-show on concealed left half cleanly unconceals it -> 1-hidden + 1-live Split Focus.
                    shv.wakeUp(shL)
                    let clickToShowOK = dragSettleOK && !shv.isConcealed(shL) && shv.isConcealed(shR)
                    shv.setSplitRatio(.wideRight)
                    let oneHiddenGlideOK = drainSplitGlideCheckingFrost([shR])
                    let oneHiddenRatioOK =
                        oneHiddenGlideOK && shR.frost?.frame == shR.layer.bounds
                        && shR.layer.bounds.width > shL.layer.bounds.width
                    shv.endSplitPair(animated: false)
                    let exitFrostOK = shR.frost?.frame == shR.layer.bounds

                    // Concealed card in Stack Fan keeps frost fitted 1:1, and WipeCompare/QuickPeek reject concealed tiles.
                    let fanTop = shv.add(
                        id: 9703, window: nil2(), size: CGSize(width: 900, height: 600),
                        centre: CGPoint(x: 2200, y: 0), appearing: false)
                    let fanHidden = shv.add(
                        id: 9704, window: nil2(), size: CGSize(width: 900, height: 600),
                        centre: CGPoint(x: 2200, y: 0), appearing: false)
                    fanTop.staged = true
                    fanHidden.staged = true
                    shv.piles.append([fanTop.id, fanHidden.id])
                    shv.layPiles()
                    shv.concealed.insert(String(fanHidden.id))
                    shv.frost(fanHidden)
                    shv.setPaused(fanHidden, .concealed)
                    shv.fanOut(fanTop)
                    let fanFrostOK = fanHidden.frost?.frame == fanHidden.layer.bounds
                    let fannedHiddenRect = shv.cam.toView(fanHidden.layer.frame)
                    shv.updateQuickPeek(
                        at: CGPoint(x: fannedHiddenRect.midX, y: fannedHiddenRect.midY),
                        optionHeld: true, holdDelay: 0)
                    let quickPeekRejectedFannedConcealed = shv.quickPeekOverlay == nil
                    shv.gather(follow: false)
                    shv.startWipeCompare(left: fanTop, right: fanHidden)
                    let wipeRejectedConcealed = shv.wipeCompareOverlay == nil
                    shv.cam = Camera(scale: 0.4, offset: CGPoint(x: 400, y: 400))
                    shv.apply()
                    // Zoomed-out Split focus ring sits above BOTH halves and strictly below the Split opener strip.
                    shv.cam = Camera(scale: 0.4, offset: CGPoint(x: 400, y: 400))
                    shv.apply()
                    shv.layoutRing()
                    shv.focus = shR
                    shv.layoutRing()
                    let splitRingAboveBothOK: Bool = {
                        guard let subs = shv.world.sublayers,
                            let ri = subs.firstIndex(where: { $0 === shv.ring }),
                            let li = subs.firstIndex(where: { $0 === shL.layer }),
                            let rti = subs.firstIndex(where: { $0 === shR.layer }),
                            let si = subs.firstIndex(where: { $0 === shL.strip })
                        else { return false }
                        return shv.ring.zPosition == shL.layer.zPosition
                            && shv.ring.zPosition == shR.layer.zPosition
                            && ri > li && ri > rti
                            && si > ri && shL.strip.zPosition >= shv.ring.zPosition
                    }()
                    if let outDir = ProcessInfo.processInfo.environment["STACK_OUT"] {
                        let c = shv.cam.toView(shL.layer.frame.union(shR.layer.frame))
                        shv.cam = Camera(
                            scale: 0.4,
                            offset: CGPoint(
                                x: shv.cam.offset.x + shv.bounds.midX - c.midX,
                                y: shv.cam.offset.y + shv.bounds.midY - c.midY))
                        shv.apply()
                        shv.layoutRing()
                        if let ctx = CGContext(
                            data: nil, width: Int(shv.bounds.width), height: Int(shv.bounds.height),
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                        {
                            ctx.setFillColor(hex(0x16161A).cgColor)
                            ctx.fill(shv.bounds)
                            shv.world.transform = CATransform3DMakeScale(shv.cam.scale, shv.cam.scale, 1)
                            shv.world.position = shv.cam.offset
                            let host = CALayer()
                            host.frame = shv.bounds
                            shv.world.removeFromSuperlayer()
                            host.addSublayer(shv.world)
                            host.render(in: ctx)
                            if let img = ctx.makeImage(),
                                let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
                            {
                                try? png.write(
                                    to: URL(fileURLWithPath: outDir).appendingPathComponent(
                                        "split-ring-zoomed-dark.png"))
                            }
                            shv.world.removeFromSuperlayer()
                            shv.lens.addSublayer(shv.world)
                        }
                    }
                    // Cramped hover pill jumps straight to insetPill coords on frame 0 without pillInY drop animation.
                    UserDefaults.standard.setVolatileDomain(
                        ["theme": "Graphite", "motion": true], forName: UserDefaults.argumentDomain)
                    HotSettings.shared.refresh()
                    let upperTile = shv.add(
                        id: 9705, window: nil2(), size: CGSize(width: 900, height: 600),
                        centre: CGPoint(x: 2200, y: 612), appearing: false)
                    upperTile.staged = true
                    shv.cam = Camera(scale: 0.35, offset: CGPoint(x: 200, y: 500))
                    shv.apply()
                    shv.layoutLabel(fanTop)
                    shv.hover(fanTop)
                    let insetNoDropAnimOK =
                        fanTop.strip.animation(forKey: "pillInY") == nil
                        && fanTop.strip.position.y < fanTop.layer.frame.maxY
                    shv.hover(nil)
                    UserDefaults.standard.setVolatileDomain(
                        ["theme": "Graphite", "motion": false], forName: UserDefaults.argumentDomain)
                    HotSettings.shared.refresh()
                    let shRRect = shv.cam.toView(shR.layer.frame)
                    shv.updateQuickPeek(
                        at: CGPoint(x: shRRect.midX, y: shRRect.midY), optionHeld: true, holdDelay: 0)
                    let quickPeekRejectedConcealed =
                        quickPeekRejectedFannedConcealed && shv.quickPeekOverlay == nil

                    // Escape during a marquee ends it and aborts the press: the next drag event must not pan the
                    // canvas by the whole marquee distance.
                    shv.choose([])
                    func dragEvent(_ p: CGPoint) -> NSEvent {
                        NSEvent.mouseEvent(
                            with: .leftMouseDragged, location: p, modifierFlags: [], timestamp: 0,
                            windowNumber: shWin.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                            pressure: 1)!
                    }
                    shv.downAt = CGPoint(x: 40, y: 200)
                    shv.lastDrag = shv.downAt
                    shv.dragged = false
                    shv.mouseDragged(with: dragEvent(CGPoint(x: 140, y: 300)))
                    let marqueeStarted = shv.box != nil
                    shv.keyDown(
                        with: NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: shWin.windowNumber, context: nil, characters: "\u{1b}",
                            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape))!)
                    let camAfterEscape = shv.cam
                    shv.mouseDragged(with: dragEvent(CGPoint(x: 420, y: 620)))
                    let escMarqueeOK =
                        marqueeStarted && shv.box == nil && shv.steering == nil && shv.cam.near(camAfterEscape)

                    // Below-notch fullscreen (0 notchOverlap, 0 fullScreenMenuReveal) across Overview/Zoomed/Focus/Zen/Split.
                    let belowNotchFullOK =
                        CanvasView.computeNotchOverlap(contentScreenMaxY: 1084, screenMaxY: 1117, safeAreaTop: 33) == 0
                        && shv.fullScreenMenuReveal == 0
                        && shv.centeredTopSafeInset() == Shelf.edge
                        && CanvasView.focusGrabberTopOffset(fullScreen: true, notchOverlap: 0, menuReveal: 0) == 0
                        && CanvasView.focusHeadBarTopOffset(
                            fullScreen: true, safeAreaTop: 33, notchOverlap: 0, menuReveal: 0) == 0

                    let stateModeAllOK =
                        entryFrostOK && ratioFrostOK && dragFrostOK && clickToShowOK && oneHiddenRatioOK
                        && exitFrostOK && fanFrostOK && wipeRejectedConcealed && quickPeekRejectedConcealed
                        && belowNotchFullOK
                    shWin.contentView = nil
                    shWin.close()
                    ok(
                        "State x Mode: Both-hidden & 1-hidden Split Focus keep frost 1:1 across entry/65-35/35-65/drag/click-to-show/exit, Stack Fan/WipeCompare/QuickPeek guard concealed tiles, and below-notch fullscreen keeps 16 pt Overview & 0 pt Focus top spacing",
                        stateModeAllOK)
                    ok(
                        "a cancelled Split seam drag returns to the committed ratio the windows have, and Escape during a marquee ends the press so the next drag never pans the canvas",
                        seamCancelOK && escMarqueeOK)
                    ok(
                        "RC1 live-QA fixes: real NSEvent Split seam drag (>0.10s prune) avoids exclusivity crash, hidden Split open pre-sizes panes, zoomed-out Split ring sits above both halves, and cramped hover pill has no vertical drop",
                        realSeamDragOK && entryPreSizedOK && splitRingAboveBothOK && insetNoDropAnimOK)

                    // #182: WorkingScopeChip, ZoneActionBar, and PickBar stay hidden over any focused / near-full /
                    // fullscreen / split / fan / page / zen view and return cleanly in multi-window Working View.
                    let ovWin = NSWindow(
                        contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                        styleMask: [.borderless], backing: .buffered, defer: false)
                    ovWin.isReleasedWhenClosed = false
                    let ov = CanvasView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
                    ov.wantsLayer = true
                    ovWin.contentView = ov
                    let oa = ov.add(
                        id: 9801, window: nil2(), size: CGSize(width: 1200, height: 800),
                        centre: CGPoint(x: 0, y: 0), appearing: false)
                    let ob = ov.add(
                        id: 9802, window: nil2(), size: CGSize(width: 1200, height: 800),
                        centre: CGPoint(x: 1400, y: 0), appearing: false)
                    let oc = ov.add(
                        id: 9803, window: nil2(), size: CGSize(width: 1200, height: 800),
                        centre: CGPoint(x: 2800, y: 0), appearing: false)
                    for t in [oa, ob, oc] { t.staged = true }
                    ov.choose([oa.id, ob.id])
                    ov.fillScreen()
                    if let target = ov.fly?.to {
                        ov.fly = nil
                        ov.cam = target
                        ov.apply()
                    }
                    ov.choose([])
                    ov.layoutWorkingScopeChip()
                    let scopeShownInMulti = ov.workingScopeChipView != nil
                    // Jump camera to single tileView (near-full without fullScreen/immersed) -> chip MUST vanish!
                    ov.cam = ov.tileView(oa)
                    ov.apply()
                    ov.fadeBars()
                    let scopeHiddenOnTileView = ov.workingScopeChipView == nil
                    // Return to multi-window Working View -> chip cleanly returns!
                    if let scopeCam = ov.activeWorkingScope?.camera {
                        ov.cam = scopeCam
                        ov.apply()
                    }
                    ov.fadeBars()
                    let scopeReturned = ov.workingScopeChipView != nil
                    // Select oa+ob -> PickBar visible in multi-window view, hidden on tileView!
                    ov.choose([oa.id, ob.id])
                    let pickVisibleMulti = ov.pickBar != nil
                    ov.cam = ov.tileView(oa)
                    ov.apply()
                    ov.fadeBars()
                    let pickHiddenOnTileView = ov.pickBar == nil
                    ov.choose([])
                    // Selected ZoneActionBar hidden on tileView!
                    ov.setZoneStore(CanvasZoneStore(defaults: MemoryDefaults()))
                    let oz = ov.createZone(named: "Work", colorIndex: 0, around: [oa, ob])
                    if let scopeCam = ov.activeWorkingScope?.camera {
                        ov.cam = scopeCam
                        ov.apply()
                    }
                    ov.selectedZoneID = oz.id
                    ov.layoutZoneActionBar()
                    let zoneBarVisibleMulti = ov.zoneActionBarView != nil
                    ov.cam = ov.tileView(oa)
                    ov.apply()
                    ov.fadeBars()
                    let zoneBarHiddenOnTileView = ov.zoneActionBarView == nil
                    ov.selectedZoneID = nil
                    // #200: Unified isFocusedOrSingleTileView hides Minimap (even with barsNear=true & showMap=true),
                    // Clock, WorkingScopeChip, ZoneActionBar, PickBar, and FilterLensBar at 152% single-tile zoom,
                    // while Overview restores Minimap cleanly.
                    UserDefaults.standard.setVolatileDomain(
                        ["theme": "Graphite", "motion": false, "showMap": true], forName: UserDefaults.argumentDomain)
                    HotSettings.shared.refresh()
                    ov.makeMap()
                    ov.showFilterLensBar()
                    ov.cam = Camera(
                        scale: 1.52,
                        offset: CGPoint(
                            x: ov.bounds.midX - oa.layer.frame.midX * 1.52,
                            y: ov.bounds.midY - oa.layer.frame.midY * 1.52))
                    ov.apply()
                    ov.barsNear = true
                    ov.fadeBars()
                    let zoom152HidesAll =
                        ov.isFocusedOrSingleTileView()
                        && (ov.map?.isHidden == true || ov.map?.alphaValue == 0)
                        && ov.timeClock.layer.opacity == 0
                        && ov.workingScopeChipView == nil
                        && ov.zoneActionBarView == nil
                        && ov.pickBar == nil
                        && (ov.filterLensBar == nil || ov.filterLensBar?.isHidden == true)
                    ov.barsNear = false
                    ov.cam = ov.allView()!
                    ov.apply()
                    ov.fadeBars()
                    let overviewRestoresMap = !ov.isFocusedOrSingleTileView() && ov.map?.isHidden == false
                    ov.hideFilterLensBar(reset: true, animated: false)
                    UserDefaults.standard.setVolatileDomain(
                        ["theme": "Graphite", "motion": false], forName: UserDefaults.argumentDomain)
                    HotSettings.shared.refresh()
                    ovWin.contentView = nil
                    ovWin.close()
                    ok(
                        "WorkingScopeChip, PickBar, and ZoneActionBar stay hidden on focused/near-full single-tile views and return cleanly in multi-window Working View",
                        scopeShownInMulti && scopeHiddenOnTileView && scopeReturned
                            && pickVisibleMulti && pickHiddenOnTileView
                            && zoneBarVisibleMulti && zoneBarHiddenOnTileView
                            && zoom152HidesAll && overviewRestoresMap)

                    // #188: Zone smoothstep stripPresence eliminates the binary W == 110 pt zoom snap, and apply()
                    // updates Zone layers continuously on every zoom scale change.
                    var prevScreenH: CGFloat = -1
                    var maxStepPt: CGFloat = 0
                    let testZone = CanvasZone(
                        id: "z-smooth", name: "Smooth", colorIndex: 0,
                        worldRect: CGRect(x: -500, y: -300, width: 1000, height: 600))
                    var stepPct = 15
                    while stepPct <= 100 {
                        let s = CGFloat(stepPct) / 100
                        let p = CanvasZone.stripPresence(maxScreenWidth: 900 * s, maxScreenHeight: 600 * s)
                        let vz = testZone.visualZone(
                            memberMaxY: 300, camScale: s, memberStripsVisible: p > 0.01, stripPresence: p)
                        let sh = vz.worldRect.height * s
                        if prevScreenH >= 0 { maxStepPt = max(maxStepPt, abs(sh - prevScreenH)) }
                        prevScreenH = sh
                        stepPct += 1
                    }
                    let ozLayer = ov.world.sublayers?.compactMap { $0 as? CanvasZoneLayer }.first {
                        $0.zoneID == oz.id
                    }
                    let ozMidZoom = ozLayer?.frame.height ?? 0
                    ov.cam = Camera(scale: 0.2, offset: ov.cam.offset)
                    ov.apply(flying: true)
                    let ozTinyZoom = ozLayer?.frame.height ?? 0
                    // #189: Zone header stays exact screen-space 1/s scale (never shrinking to ants), fades out cleanly
                    // at micro-zoom, and hovering a tile inside a zoomed-out Zone changes Zone height by 0.0 pt!
                    let headerScaleExact =
                        abs(zoneHeaderGeometry(zone: testZone, camScale: 0.25).invScale - 4.0) < 0.001
                        && abs(zoneHeaderGeometry(zone: testZone, camScale: 0.6).invScale - (1.0 / 0.6)) < 0.001
                        && CanvasZone.headerPresence(for: testZone.worldRect, camScale: 0.08) == 0
                    ov.cam = Camera(scale: 0.09, offset: ov.cam.offset)
                    ov.apply()
                    ov.layoutZones()
                    let zoneHBeforeHover = ozLayer?.frame.height ?? 0
                    ov.hover(oa)
                    ov.layoutZones()
                    let zoneHAfterHover = ozLayer?.frame.height ?? 0
                    ov.hover(nil)
                    ok(
                        "Zones morph continuously across 0.15x..1.0x zoom via smoothstep stripPresence (constant 1/s header scale, fade-out at micro-zoom, 0.0 pt height jump on tile hover, live apply updates)",
                        maxStepPt <= 16 && ozMidZoom != ozTinyZoom && headerScaleExact
                            && zoneHBeforeHover == zoneHAfterHover)

                    // #190: Zone Fill == Zone Arrange(Fill Screen), and repeated Fill/Grid calls are strictly idempotent.
                    ov.selectedZoneID = oz.id
                    ov.fillZone(id: oz.id)
                    let rectAfterFill1 = ov.zoneStore.zone(id: oz.id)!.worldRect
                    let posAfterFill1 = (oa.layer.position, ob.layer.position)
                    ov.arrangeZone(id: oz.id, kind: .fill)
                    let rectAfterArrangeFill = ov.zoneStore.zone(id: oz.id)!.worldRect
                    let posAfterArrangeFill = (oa.layer.position, ob.layer.position)
                    let fillParityOK =
                        abs(rectAfterFill1.minX - rectAfterArrangeFill.minX) <= 0.5
                        && abs(rectAfterFill1.minY - rectAfterArrangeFill.minY) <= 0.5
                        && abs(rectAfterFill1.width - rectAfterArrangeFill.width) <= 0.5
                        && abs(rectAfterFill1.height - rectAfterArrangeFill.height) <= 0.5
                        && hypot(
                            posAfterFill1.0.x - posAfterArrangeFill.0.x, posAfterFill1.0.y - posAfterArrangeFill.0.y)
                            <= 0.5
                        && hypot(
                            posAfterFill1.1.x - posAfterArrangeFill.1.x, posAfterFill1.1.y - posAfterArrangeFill.1.y)
                            <= 0.5
                    ov.arrangeZone(id: oz.id, kind: .grid)
                    let rectAfterGrid1 = ov.zoneStore.zone(id: oz.id)!.worldRect
                    let posAfterGrid1 = (oa.layer.position, ob.layer.position)
                    ov.arrangeZone(id: oz.id, kind: .grid)
                    let rectAfterGrid2 = ov.zoneStore.zone(id: oz.id)!.worldRect
                    let posAfterGrid2 = (oa.layer.position, ob.layer.position)
                    let gridIdempotentOK =
                        abs(rectAfterGrid1.minX - rectAfterGrid2.minX) <= 0.5
                        && abs(rectAfterGrid1.minY - rectAfterGrid2.minY) <= 0.5
                        && abs(rectAfterGrid1.width - rectAfterGrid2.width) <= 0.5
                        && abs(rectAfterGrid1.height - rectAfterGrid2.height) <= 0.5
                        && hypot(posAfterGrid1.0.x - posAfterGrid2.0.x, posAfterGrid1.0.y - posAfterGrid2.0.y) <= 0.5
                        && hypot(posAfterGrid1.1.x - posAfterGrid2.1.x, posAfterGrid1.1.y - posAfterGrid2.1.y) <= 0.5
                    ok(
                        "Zone Fill matches Zone Arrange (Fill Screen) exactly and repeated Fill/Grid calls are idempotent (<=0.5 pt drift)",
                        fillParityOK && gridIdempotentOK)

                    // #203: Generic dictation/mic apps never trigger desktop screen-share auto-hide; real conferencing
                    // apps do; manual reveal clears autoHiddenTiles & autoHiddenByShare so share-end stays clean.
                    let dictEntry = AudioProcessEntry(
                        objectID: 1, pid: 9001, hostPID: 9001, bundleID: "com.example.dictation",
                        hostBundleID: "com.example.dictation", output: false, input: true)
                    let zoomEntry = AudioProcessEntry(
                        objectID: 2, pid: 9002, hostPID: 9002, bundleID: "us.zoom.xos",
                        hostBundleID: "us.zoom.xos", output: false, input: true)
                    let genericMicIgnored = !hasExternalCallInput(
                        entries: [dictEntry], ownBundleID: "app.chukki.mac", browserPrefixes: ["com.google.Chrome"])
                    let zoomTriggersShare = hasExternalCallInput(
                        entries: [zoomEntry], ownBundleID: "app.chukki.mac", browserPrefixes: ["com.google.Chrome"])
                    ov.setZoneAutoHideOnShare(id: oz.id, enabled: true)
                    _ = ov.syncZonesWithScreenShare(isSharing: true, desktopSharing: false)
                    let hidForShare = ov.zoneStore.zone(id: oz.id)?.autoHiddenByShare == true
                    ov.toggleConcealed([oa, ob])
                    let manualRevealCleared =
                        ov.zoneStore.zone(id: oz.id)?.concealed == false
                        && ov.zoneStore.zone(id: oz.id)?.autoHiddenByShare == false
                    // Re-sync while share is STILL active: manually revealed Zone stays open until share ends.
                    let stayOpenDuringShare = ov.syncZonesWithScreenShare(isSharing: true, desktopSharing: false)
                    let stillOpenDuringShare =
                        ov.zoneStore.zone(id: oz.id)?.concealed == false && stayOpenDuringShare.hidden.isEmpty
                    let shareEndNoOp = ov.syncZonesWithScreenShare(isSharing: false, desktopSharing: false)
                    // Next share after share ended auto-hides the Zone cleanly again.
                    let nextShareHides = ov.syncZonesWithScreenShare(isSharing: true, desktopSharing: false)
                    _ = ov.syncZonesWithScreenShare(isSharing: false, desktopSharing: false)
                    let extraConferencingOK = hasExternalCallInput(
                        entries: [
                            AudioProcessEntry(
                                objectID: 3, pid: 9003, hostPID: 9003, bundleID: "Cisco-Systems.Spark",
                                hostBundleID: "Cisco-Systems.Spark", output: false, input: true)
                        ], ownBundleID: "app.chukki.mac", browserPrefixes: ["com.google.Chrome"])
                    ok(
                        "Auto-hide on share ignores generic mic/dictation apps, fires on conferencing apps (incl. Webex Spark), stays open after manual reveal while still sharing, and re-arms on next share",
                        genericMicIgnored && zoomTriggersShare && extraConferencingOK && hidForShare
                            && manualRevealCleared && stillOpenDuringShare && shareEndNoOp.shown.isEmpty
                            && nextShareHides.hidden.contains(oz.id))

                    // #204: 1 Zone ([1] + Split [2|5]) + 2 outside tiles ([3], [4]) -> Fill Screen keeps Fill Screen
                    // layout (does NOT abort to sparse 25% grid), preserves zero overlap, and keeps high fill ratio.
                    let z204Win = NSWindow(
                        contentRect: NSRect(x: 0, y: 0, width: 1728, height: 1084),
                        styleMask: [.borderless], backing: .buffered, defer: false)
                    z204Win.isReleasedWhenClosed = false
                    let z204 = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1084))
                    z204.wantsLayer = true
                    z204.piles = []
                    z204Win.contentView = z204
                    z204.setZoneStore(CanvasZoneStore(defaults: MemoryDefaults()))
                    let t1 = z204.add(
                        id: 9811, window: nil2(), size: CGSize(width: 1400, height: 900),
                        centre: CGPoint(x: 0, y: 0), appearing: false)
                    let t2 = z204.add(
                        id: 9812, window: nil2(), size: CGSize(width: 850, height: 900),
                        centre: CGPoint(x: 1500, y: 0), appearing: false)
                    let t5 = z204.add(
                        id: 9815, window: nil2(), size: CGSize(width: 850, height: 900),
                        centre: CGPoint(x: 2356, y: 0), appearing: false)
                    let t3 = z204.add(
                        id: 9813, window: nil2(), size: CGSize(width: 1400, height: 900),
                        centre: CGPoint(x: 0, y: -2600), appearing: false)
                    let t4 = z204.add(
                        id: 9814, window: nil2(), size: CGSize(width: 1400, height: 900),
                        centre: CGPoint(x: 1550, y: -2600), appearing: false)
                    for t in [t1, t2, t5, t3, t4] { t.staged = true }
                    _ = z204.makeSplit(t2, t5, .even, mid: CGPoint(x: 1928, y: 0))
                    let zone204 = z204.createZone(named: "Zone 1", colorIndex: 0, around: [t1, t2, t5])
                    z204.fillScreen()
                    let z204After = z204.zoneStore.zone(id: zone204.id)!.worldRect
                    let z204Clear = z204.clearRoom(Tokens.fillGap)
                    let allBlocks204 = [z204.block(t1), z204.block(t2), z204.block(t3), z204.block(t4)]
                    let union204 = allBlocks204.dropFirst().reduce(allBlocks204[0]) { $0.union($1) }
                    let fillRatio204 =
                        allBlocks204.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
                        / max(1, union204.width * union204.height)
                    let zoneContainsMembers =
                        z204After.contains(CGPoint(x: z204.block(t1).midX, y: z204.block(t1).midY))
                        && z204After.contains(CGPoint(x: z204.block(t2).midX, y: z204.block(t2).midY))
                    let outsideClearOfZone =
                        !z204After.intersects(z204.block(t3)) && !z204After.intersects(z204.block(t4))
                    let allZoomsReadable = [t1, t2, t3, t4].allSatisfy { $0.zoom >= 0.19 }
                    let highDensity =
                        fillRatio204 >= 0.48 && allZoomsReadable && union204.width <= z204Clear.width * 1.15
                    z204Win.contentView = nil
                    z204Win.close()
                    ok(
                        "Fill Screen with Zone ([1] + Split [2|5]) + 2 outside tiles ([3], [4]) stays compact in Fill Screen (no sparse 25% grid fallback)",
                        zoneContainsMembers && outsideClearOfZone && highDensity)
                }

                zWin.contentView = nil
                zWin.close()
                ok(
                    "Round 3 Opus regressions: single-zone Fill clears scope, Undo Fill Zone clears scope+refits, Move undo keeps cleared scope, Escape clears zone, <=4pt drag zero-nudge, tiny zone buttons ignored, selection avoids empty zones, scope leaderCount, stray 3-fail TTL, Wipe unpause, fast Stage Manager detection, and real lidFalls calm-drain preemption",
                    singleZoneFillClearsScope && scopeActiveAfterFillZone && undoClearedScopeAndRefit
                        && moveUndoPreservedClearedScope && hadZoneBar && escClearedZone && smallDragZeroNudge
                        && tinyIgnored && gridKeptEmptyZoneEmpty && fillKeptEmptyZoneEmpty && leaderCountLabelOK
                        && notSuppressedAfter1 && notSuppressedAfter2 && suppressedAfter3 && expiredAfterTTL
                        && wipeUnpauseOK && smNoticedQuickly && lidPreemptViaEntryPointOK)
            }

            // Visual overlap, interaction, MenuBarAgent, and zero-copy snapshot checks.
            do {
                let qWin = NSWindow(
                    contentRect: CGRect(x: 0, y: 0, width: 1280, height: 800), styleMask: .borderless,
                    backing: .buffered, defer: true)
                qWin.isReleasedWhenClosed = false
                let qv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
                qv.wantsLayer = true
                qWin.contentView = qv
                qv.makeMap()
                qv.places = [CGRect(x: 4000, y: 4000, width: 1280, height: 800)]
                qv.setZoneStore(CanvasZoneStore(defaults: MemoryDefaults()))
                let qTiles = (1...5).map { i -> Tile in
                    let t = qv.add(
                        id: CGWindowID(9600 + i), window: nil2(), size: CGSize(width: 900, height: 600),
                        centre: CGPoint(x: CGFloat(i) * 1050, y: 0), appearing: false)
                    t.staged = true
                    t.number = i
                    t.used = Double(i * 10)
                    t.tabTitle = "Deep QA Window \(i)"
                    qv.name(t)
                    return t
                }
                qv.cam = qv.allView()!
                qv.apply()

                // Toast lifts above intersecting PickBar / ZoneActionBar / WorkingScopeChip and drops back.
                qv.choose([qTiles[0].id, qTiles[1].id])
                qv.showToast("Copied link to clipboard")
                let toastLiftedOverPick =
                    qv.toast != nil && qv.pickBar != nil && qv.toast!.frame.minY >= qv.pickBar!.frame.maxY + 8
                qv.choose([])
                let toastReturnedAfterPick = qv.toast != nil && abs(qv.toast!.frame.minY - 16) < 1
                ok(
                    "Visual P1-1: Toast lifts >= 8 pt above intersecting PickBar and lowers when bar hides",
                    toastLiftedOverPick && toastReturnedAfterPick)

                // Zoomed-in Stack [stack N] badge clamps strictly before top-center Command Pill (-12 pt).
                qv.stack([qTiles[1]], onto: qTiles[0])
                let stackTop = qv.pile(qTiles[0])!.first!
                qv.setSize(stackTop, size: CGSize(width: 1200, height: 760), centre: stackTop.layer.position)
                stackTop.tabTitle = String(repeating: "Long Stack Title Segment ", count: 6)
                qv.name(stackTop)
                qv.cam = qv.tileView(stackTop)
                qv.barsNear = true
                qv.toolbar?.isHidden = false
                qv.toolbar?.alphaValue = 1
                qv.layoutToolbar()
                qv.apply()
                qv.layoutLabel(stackTop)
                let badgeClearOfToolbar: Bool = {
                    guard let bar = qv.toolbar, let badge = stackTop.badge else { return false }
                    if badge.isHidden { return true }
                    let stripViewX = qv.cam.offset.x + stackTop.strip.position.x * qv.cam.scale
                    let badgeRightViewX = stripViewX + badge.position.x + badge.bounds.width / 2
                    return badgeRightViewX <= bar.frame.minX - 12 + 0.5
                }()
                ok(
                    "Visual P1-2: Zoomed-in Stack badge clears docked top-center Command Pill by >= 12 pt",
                    badgeClearOfToolbar)
                qv.setSize(stackTop, size: CGSize(width: 900, height: 600), centre: stackTop.layer.position)

                // Cramped Stack hover (insetPill) keeps opener at tile bottom (zero -28 pt drop) & +4 pt X inset.
                let upper = qTiles[2]
                qv.put(stackTop, CGPoint(x: 0, y: 0))
                qv.put(upper, CGPoint(x: 0, y: 620))
                qv.layPiles()
                qv.cam = Camera(scale: 0.4, offset: CGPoint(x: 500, y: 300))
                qv.apply()
                qv.hover(nil)
                qv.layoutStrip(stackTop)
                qv.layoutLabel(stackTop)
                let openerRestY =
                    stackTop.opener.map { qv.cam.offset.y + stackTop.strip.position.y * qv.cam.scale + $0.position.y }
                    ?? 0
                qv.hover(stackTop)
                qv.layoutStrip(stackTop)
                qv.layoutLabel(stackTop)
                let openerHoverY =
                    stackTop.opener.map { qv.cam.offset.y + stackTop.strip.position.y * qv.cam.scale + $0.position.y }
                    ?? -999
                let insetXShifted = stackTop.strip.position.x > stackTop.layer.frame.minX + 1
                qv.hover(nil)
                ok(
                    "Visual P1-3/P2-3: Cramped Stack insetPill keeps opener Y stable (0 pt drop) and insets pill +4 pt horizontally",
                    stackTop.opener != nil && abs(openerHoverY - openerRestY) < 0.5 && insetXShifted)

                // Zen Pill, Command Pill, and Focus Bar all share exact `centeredTopSafeInset()`
                // Y parity across Overview, Near-Full Focus, and Fullscreen Focus; grabber hides on menu reveal.
                qv.cam = qv.tileView(qTiles[3])
                qv.apply()
                qv.setZen(true)
                qv.layoutZen()
                let expectedZenY = qv.bounds.height - qv.centeredTopSafeInset() - (qv.zenPill?.frame.height ?? 30)
                let zenMatchesTopInset = qv.zenPill.map { abs($0.frame.origin.y - expectedZenY) <= 0.5 } == true
                qv.fullScreenMenuReveal = 38
                qv.layoutZen()
                let zenClearsReveal = qv.zenPill.map { $0.frame.maxY <= qv.bounds.height - 38 } == true
                let grabberHiddenOnReveal =
                    CanvasView.topGrabberMode(
                        immersed: false, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                        hideForShot: false, isTopBar: true, topBarHiddenByTile: true, enteringFull: false,
                        menuRevealActive: true) == .hidden
                    && CanvasView.topGrabberMode(
                        immersed: true, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                        hideForShot: false, isTopBar: true, topBarHiddenByTile: false, enteringFull: false,
                        menuRevealActive: true) == .hidden
                    && CanvasView.topGrabberMode(
                        immersed: false, headUp: false, pageFull: false, splitOpen: true, modalOpen: false,
                        hideForShot: false, isTopBar: true, topBarHiddenByTile: true, enteringFull: false,
                        menuRevealActive: true) == .hidden
                let dwellCancelledOnReveal =
                    CanvasView.focusTopDwellStep(
                        at: CGPoint(x: 720, y: 899), bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                        grabberZone: CGRect(x: 672, y: 892, width: 96, height: 8), immersed: true, headUp: false,
                        dwellAt: 1.0, anchorX: 720, menuRevealActive: true
                    ).action == .cancel
                    && CanvasView.focusTopDwellStep(
                        at: CGPoint(x: 720, y: 899), bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
                        grabberZone: CGRect(x: 672, y: 892, width: 96, height: 8), immersed: true, headUp: false,
                        dwellAt: 0, anchorX: 0, menuRevealActive: true
                    ).action == .none
                let darkBase = hex(0x141418)
                let lightBase = hex(0xF3F2EE)
                let backdropColorsOK =
                    CanvasView.windowBackdropColor(solid: false, glassOn: false, themeBase: darkBase) == darkBase
                    && CanvasView.windowBackdropColor(solid: false, glassOn: false, themeBase: lightBase) == lightBase
                    && CanvasView.windowBackdropColor(solid: false, glassOn: true, themeBase: darkBase) == .clear
                    && CanvasView.windowBackdropColor(solid: true, glassOn: false, themeBase: lightBase) == .black
                    && CanvasView.windowBackdropColor(solid: true, glassOn: true, themeBase: darkBase) == .black
                let fsOptsAD = AppDelegate()
                defer {
                    fsOptsAD.onTerm.cancel()
                    fsOptsAD.onTerm.resume()
                }
                let fsWin = CanvasWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                    styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                fsWin.isReleasedWhenClosed = false
                fsOptsAD.window = fsWin
                let fsOpts = fsOptsAD.window(fsWin, willUseFullScreenPresentationOptions: [.fullScreen])
                let fsOptsOK = fsOpts == [.fullScreen, .autoHideMenuBar, .autoHideToolbar]
                let bdWin = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                    styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                bdWin.isReleasedWhenClosed = false
                let bdView = CanvasView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
                bdWin.contentView = bdView
                bdView.bg.isHidden = false
                bdView.glassOn = false
                bdView.syncWindowBackdrop()
                let bdOverviewOK =
                    bdWin.backgroundColor == Settings.shared.theme.base && bdWin.titlebarSeparatorStyle == .none
                bdView.bg.isHidden = true
                bdView.syncWindowBackdrop()
                let bdSolidOK = bdWin.backgroundColor == .black && bdWin.titlebarSeparatorStyle == .none
                bdWin.contentView = nil
                bdWin.close()
                fsWin.close()
                let zenNotchTopY =
                    CanvasView.topToolbarOriginY(
                        boundsHeight: 1117, barHeight: 30, centeredTopInset: Shelf.edge + 33) + 30
                let zenClearsNotch = zenNotchTopY <= 1117 - 33
                qv.fullScreenMenuReveal = 0
                qv.setZen(false)
                ok(
                    "Visual P1-4 & #195/#196: Zen Pill keeps exact 16 pt top inset matching Command Pill/Focus Bar, clears notch & menu reveal, and grabber hides on menu reveal",
                    zenMatchesTopInset && zenClearsReveal && zenClearsNotch && grabberHiddenOnReveal)
                ok(
                    "Fullscreen 3-dot titlebar uses auto-hide presentation options, matches theme/solid/glass backdrop with no separator, and cancels top-edge dwell during menu reveal",
                    dwellCancelledOnReveal && backdropColorsOK && fsOptsOK && bdOverviewOK && bdSolidOK)

                // FocusGrabberView.applyDualToneStyle preserves high-contrast ink polarity under solidMaterials.
                let lightPillLayer = CALayer()
                let darkPillLayer = CALayer()
                FocusGrabberView.applyDualToneStyle(to: lightPillLayer, light: true, solid: true)
                FocusGrabberView.applyDualToneStyle(to: darkPillLayer, light: false, solid: true)
                let lightBg = lightPillLayer.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
                let darkBg = darkPillLayer.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
                let solidPolarityOK =
                    (lightBg?.redComponent ?? 1) < 0.25 && (darkBg?.redComponent ?? 0) > 0.85
                ok(
                    "Visual P1-5: Focus/Split grabber keeps dark-on-light and light-on-dark polarity under Reduce Transparency",
                    solidPolarityOK)

                // #195/#196/#197: Overview, Near-Full Focus, and Fullscreen Focus all place top bars at exact
                // `bounds.height - centeredTopSafeInset() - 34`; labels truncate 12 pt before BOTH resting grabber &
                // hovered 16 pt toolbar; smooth stripPresence height ramp has zero cutoff at 48 pt.
                let q3Top = qTiles[3].layer.frame.maxY
                qv.cam = Camera(
                    scale: 0.45,
                    offset: CGPoint(
                        x: qv.bounds.midX - qTiles[3].layer.frame.midX * 0.45, y: qv.bounds.height - 8 - q3Top * 0.45))
                qv.apply()
                qv.layoutToolbar()
                let overviewBarY = qv.toolbar?.frame.origin.y ?? -1
                let expectedBarY = qv.bounds.height - qv.centeredTopSafeInset() - 34
                let overviewBarStaysFixed =
                    abs((qv.toolbar?.frame.height ?? 0) - 34) <= 0.5 && abs(overviewBarY - expectedBarY) <= 0.5
                qv.cam = qv.tileView(qTiles[3])
                qv.apply()
                qv.layoutToolbar()
                let nearFullBarY = qv.toolbar?.frame.origin.y ?? -1
                let nearFullMatchesOverview =
                    abs((qv.toolbar?.frame.height ?? 0) - 34) <= 0.5 && abs(nearFullBarY - overviewBarY) <= 0.5
                let truncBefore16Bar =
                    CanvasView.labelMaxWidthBeforeTopChrome(
                        stripViewRect: CGRect(x: 12, y: qv.bounds.height - 32, width: 1704, height: 28),
                        labelStartViewX: 70,
                        chromeFrames: [CGRect(x: 733, y: expectedBarY, width: 262, height: 34)], gap: 12) == 651
                let smoothHeightRampOK =
                    CanvasZone.stripPresence(maxScreenWidth: 200, maxScreenHeight: 40) == 0
                    && CanvasZone.stripPresence(maxScreenWidth: 200, maxScreenHeight: 47.9) > 0
                    && CanvasZone.stripPresence(maxScreenWidth: 200, maxScreenHeight: 48.1) < 1
                ok(
                    "Top bars keep exact 16 pt / 34 pt Y parity across Overview & Near-Full Focus, labels truncate 12 pt before the 16 pt bar, and Zone stripPresence ramps smoothly across 40..56 pt height",
                    overviewBarStaysFixed && nearFullMatchesOverview && truncBefore16Bar && smoothHeightRampOK)

                // playSmall includes WorkingScopeChip; openerY tucks below 42 pt; ShortcutSheet copy fits.
                qv.cam = qv.allView()!
                qv.apply()
                qv.activeWorkingScope = WorkingScope(
                    kind: .selection([qTiles[3].id, qTiles[4].id]), camera: qv.cam,
                    worldRect: qTiles[3].layer.frame, label: "2 windows")
                qv.layoutWorkingScopeChip()
                let playSmallForScope = qv.workingScopeChipView != nil && qv.playSmall
                qv.clearWorkingScope(animated: false)
                let openerTuck40 = qv.openerY(CGRect(x: 100, y: 200, width: 300, height: 200), 60, belowClearance: 40)
                let openerFree44 = qv.openerY(CGRect(x: 100, y: 200, width: 300, height: 200), 60, belowClearance: 44)
                let copyFits = Copy.key("g.stack").key == "Drag onto window"
                ok(
                    "Visual P1-6 & P2s: playSmall compacts for WorkingScopeChip, openerY tucks at 40 pt (< 42), and Stack shortcut copy shortened",
                    playSmallForScope && openerTuck40 > 200 && openerFree44 == 200 && copyFits)

                // Zone pendingSelectZone never steals opener clicks; Lock.positions blocks zone drag; cancelAllOverlayDrags clears stuck drags.
                qv.put(upper, CGPoint(x: 2400, y: 0))
                let zStack = qv.createZone(named: "Opener Zone", colorIndex: 0, around: [stackTop])
                qv.cam = qv.allView(zStack.worldRect)
                qv.apply()
                qv.layoutZones()
                qv.showOpeners(nil)
                qv.layoutLabel(stackTop)
                let openerPt = qv.openerRect(stackTop).map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
                let openerNotStolen =
                    qv.openerRect(stackTop) != nil
                    && !qv.handleZoneMouseDown(at: openerPt) && !qv.handleZoneMouseUp(at: openerPt)
                    && qv.selectedZoneID == nil
                let zBeforeLock = qv.zoneStore.zone(id: zStack.id)!
                let hdrView = qv.cam.toView(
                    zBeforeLock.visualZone(memberMaxY: stackTop.layer.frame.maxY, camScale: qv.cam.scale)
                        .headerRect(camScale: qv.cam.scale))
                let headerPt = CGPoint(x: hdrView.minX + 36, y: hdrView.midY)
                qv.setLock(.positions)
                _ = qv.handleZoneMouseDown(at: headerPt)
                _ = qv.handleZoneMouseDragged(at: CGPoint(x: headerPt.x + 40, y: headerPt.y + 40))
                let lockBlockedDrag =
                    !qv.isDraggingZone && qv.zoneStore.zone(id: zStack.id)?.worldRect == zBeforeLock.worldRect
                    && qv.moveZone(id: zStack.id, by: CGPoint(x: 50, y: 50)).isEmpty
                qv.setLock([])
                _ = qv.handleZoneMouseDown(at: headerPt)
                let startedDrag = qv.isDraggingZone
                qv.cancelAllOverlayDrags()
                let cancelClearedZoneDrag = startedDrag && !qv.isDraggingZone
                ok(
                    "Interactions P1-1/P1-2/P1-3: Zone never steals Stack opener clicks, Lock.positions blocks zone drag/move, and cancelAllOverlayDrags clears stuck drags",
                    openerNotStolen && lockBlockedDrag && cancelClearedZoneDrag)

                // fitAll() cleanly exits Focus Mode and Stack Fan.
                qv.focusWindow(qTiles[3])
                if let f = qv.fly {
                    qv.cam = f.to
                    qv.fly = nil
                    qv.apply()
                }
                let wasInFull = qv.full != nil
                let focusScale = qv.cam.scale
                qv.fitAll()
                let afterScale = (qv.fly?.to ?? qv.cam).scale
                let fitExitedFocus =
                    wasInFull && qv.full == nil && !qv.bg.isHidden && afterScale < focusScale - 0.2
                qv.fly = nil
                qv.fanOut(stackTop)
                let wasFanned = qv.fan != nil
                qv.fitAll()
                let fitExitedFan = wasFanned && qv.fan == nil
                ok(
                    "Interactions P1-4: fitAll() exits Focus Mode (solid off) and Stack Fan cleanly",
                    fitExitedFocus && fitExitedFan)

                // Cmd-A (Select All) and multi-zone partial selection preserve Zones on Arrange & Magic Fit.
                qv.unstack(stackTop)
                qv.removeZone(id: zStack.id)
                qv.put(qTiles[0], CGPoint(x: 0, y: 0))
                qv.put(qTiles[1], CGPoint(x: 1000, y: 0))
                qv.put(qTiles[2], CGPoint(x: 0, y: 800))
                qv.put(qTiles[3], CGPoint(x: 1000, y: 800))
                qv.put(qTiles[4], CGPoint(x: 2400, y: 400))
                let zA = qv.createZone(named: "Z-A", colorIndex: 0, around: [qTiles[0], qTiles[1]])
                let zB = qv.createZone(named: "Z-B", colorIndex: 1, around: [qTiles[2], qTiles[3]])
                qv.choose(Set(qTiles.map(\.id)))
                let selectAllIsCanvas = qv.arrangeTargetScope() == .canvas
                qv.arrange(.grid)
                let zAAfterAll = qv.zoneStore.zone(id: zA.id)!
                let zBAfterAll = qv.zoneStore.zone(id: zB.id)!
                let selectAllPreservedZones =
                    zAAfterAll.containsTileFrame(qTiles[0].layer.frame)
                    && zAAfterAll.containsTileFrame(qTiles[1].layer.frame)
                    && zBAfterAll.containsTileFrame(qTiles[2].layer.frame)
                    && zBAfterAll.containsTileFrame(qTiles[3].layer.frame)
                // Multi-zone partial selection (Z-A + Z-B, excluding loose qTiles[4]) preserves both zones on Arrange & Fill Screen.
                qv.choose([qTiles[0].id, qTiles[1].id, qTiles[2].id, qTiles[3].id])
                qv.arrange(.grid)
                let zAAfterPartialGrid = qv.zoneStore.zone(id: zA.id)!
                let zBAfterPartialGrid = qv.zoneStore.zone(id: zB.id)!
                let partialGridPreserved =
                    zAAfterPartialGrid.containsTileFrame(qTiles[0].layer.frame)
                    && zAAfterPartialGrid.containsTileFrame(qTiles[1].layer.frame)
                    && zBAfterPartialGrid.containsTileFrame(qTiles[2].layer.frame)
                    && zBAfterPartialGrid.containsTileFrame(qTiles[3].layer.frame)
                qv.fillScreen()
                let zAAfterPartialFill = qv.zoneStore.zone(id: zA.id)!
                let zBAfterPartialFill = qv.zoneStore.zone(id: zB.id)!
                let partialFillPreserved =
                    zAAfterPartialFill.containsTileFrame(qTiles[0].layer.frame)
                    && zAAfterPartialFill.containsTileFrame(qTiles[1].layer.frame)
                    && zBAfterPartialFill.containsTileFrame(qTiles[2].layer.frame)
                    && zBAfterPartialFill.containsTileFrame(qTiles[3].layer.frame)
                qv.choose([])
                ok(
                    "Interactions P1-5: Select All and multi-zone partial selection preserve Zone membership across Arrange & Magic Fit",
                    selectAllIsCanvas && selectAllPreservedZones && partialGridPreserved && partialFillPreserved)

                // Right-click tileMenu omits Wipe Compare on concealed Split pair.
                _ = qv.makeSplit(qTiles[0], qTiles[1], .even, mid: CGPoint(x: 500, y: 0))
                qv.concealed.insert(String(qTiles[1].id))
                let menuConcealedHasWipe = qv.tileMenu(qTiles[0]).items.contains { $0.title.contains("Wipe Compare") }
                qv.concealed.remove(String(qTiles[1].id))
                let menuVisibleHasWipe = qv.tileMenu(qTiles[0]).items.contains { $0.title.contains("Wipe Compare") }
                ok(
                    "Interactions P1-7: tileMenu hides Wipe Compare on concealed Split tile and shows it when both halves are visible",
                    !menuConcealedHasWipe && menuVisibleHasWipe)

                // MenuBarAgent & zero-copy snapshotSurface.
                let screenTD = CGRect(x: 0, y: 0, width: 1728, height: 1117)
                let belowNotchWinTD = CGRect(x: 0, y: 33, width: 1728, height: 1084)
                let menuAgentRest: [[String: Any]] = [
                    [
                        kCGWindowOwnerName as String: "MenuBarAgent",
                        kCGWindowLayer as String: 25,
                        kCGWindowAlpha as String: 1.0,
                        kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 1728.0, "Height": 33.0],
                    ]
                ]
                let menuAgentRevealed: [[String: Any]] = [
                    [
                        kCGWindowOwnerName as String: "MenuBarAgent",
                        kCGWindowLayer as String: 25,
                        kCGWindowAlpha as String: 1.0,
                        kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 1728.0, "Height": 71.0],
                    ]
                ]
                let restInset = CanvasView.externalFullScreenMenuBarInset(
                    screenFrameTopDown: screenTD, windowFrameTopDown: belowNotchWinTD,
                    windows: menuAgentRest, fullScreen: true)
                let revealedInset = CanvasView.externalFullScreenMenuBarInset(
                    screenFrameTopDown: screenTD, windowFrameTopDown: belowNotchWinTD,
                    windows: menuAgentRevealed, fullScreen: true)
                let testSurf = IOSurface(properties: [
                    .width: 64, .height: 32, .bytesPerElement: 4, .bytesPerRow: 256,
                    .pixelFormat: kCVPixelFormatType_32BGRA,
                ])!
                let snapImg = snapshotSurface(testSurf, maxDim: 32)
                let snapOK = snapImg?.width == 32 && snapImg?.height == 16
                ok(
                    "macOS P1-2 & Perf P1-1: MenuBarAgent reports 0 at rest / 38 revealed on notched fullscreen and zero-copy snapshotSurface scales cleanly",
                    restInset == 0 && revealedInset == 38 && snapOK)

                qWin.contentView = nil
                qWin.close()
            }

            // Multi-monitor 4K Fill Screen, Zone zero-drift idempotence, expandContainingZone Focus/Split guard,
            // setFrameSize MacBook<->4K camera adaptation, revive deferral, Split pair 4-corner + 3-edge resize,
            // and 12 public-content visual QA snapshots across resolutions, layouts, scopes, and themes.
            do {
                let snapMM: (CanvasView, String) -> Void = { view, name in
                    guard let outDir = ProcessInfo.processInfo.environment["STACK_OUT"] else { return }
                    let w = max(1, Int(view.bounds.width.rounded()))
                    let h = max(1, Int(view.bounds.height.rounded()))
                    let scale: CGFloat = max(w, h) > 2200 ? 0.5 : 1.0
                    let pw = max(1, Int((CGFloat(w) * scale).rounded()))
                    let ph = max(1, Int((CGFloat(h) * scale).rounded()))
                    guard
                        let ctx = CGContext(
                            data: nil, width: pw, height: ph,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                    else { return }
                    ctx.scaleBy(x: scale, y: scale)
                    ctx.setFillColor(Settings.shared.theme.base.cgColor)
                    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                    let targetCam = view.fly?.to ?? view.cam
                    let savedCam = view.cam
                    let savedFly = view.fly
                    view.fly = nil
                    view.cam = targetCam
                    view.apply()
                    view.layoutZones()
                    view.world.transform = CATransform3DMakeScale(view.cam.scale, view.cam.scale, 1)
                    view.world.position = view.cam.offset
                    func quiet(_ l: CALayer) {
                        l.removeAllAnimations()
                        l.sublayers?.forEach(quiet)
                    }
                    quiet(view.world)
                    let host = CALayer()
                    host.frame = view.bounds
                    let prevSuper = view.world.superlayer
                    let prevIdx = prevSuper?.sublayers?.firstIndex(of: view.world)
                    view.world.removeFromSuperlayer()
                    host.addSublayer(view.world)
                    host.render(in: ctx)
                    view.world.removeFromSuperlayer()
                    if let s = prevSuper {
                        if let idx = prevIdx, idx <= (s.sublayers?.count ?? 0) {
                            s.insertSublayer(view.world, at: UInt32(idx))
                        } else {
                            s.addSublayer(view.world)
                        }
                    }
                    if let bar = view.toolbar, !bar.isHidden,
                        let repBar = bar.bitmapImageRepForCachingDisplay(in: bar.bounds)
                    {
                        bar.cacheDisplay(in: bar.bounds, to: repBar)
                        if let barCG = repBar.cgImage { ctx.draw(barCG, in: bar.frame) }
                    }
                    view.cam = savedCam
                    view.fly = savedFly
                    if let img = ctx.makeImage(),
                        let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
                    {
                        try? png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
                    }
                }
                let styleTile: (Tile, String, NSColor) -> Void = { t, title, color in
                    t.label.string = title
                    t.layer.backgroundColor = color.cgColor
                    t.layer.borderColor = NSColor(white: 1, alpha: 0.22).cgColor
                    t.layer.borderWidth = 1
                    t.layer.cornerRadius = 10
                }
                let ptToView: (Camera, CGPoint) -> CGPoint = { c, p in
                    CGPoint(x: p.x * c.scale + c.offset.x, y: p.y * c.scale + c.offset.y)
                }

                let mWin = NSWindow(
                    contentRect: CGRect(x: 0, y: 0, width: 1728, height: 1117), styleMask: .borderless,
                    backing: .buffered, defer: true)
                mWin.isReleasedWhenClosed = false
                let mv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
                mv.wantsLayer = true
                mv.piles = []
                mWin.contentView = mv
                mv.setZoneStore(CanvasZoneStore(defaults: MemoryDefaults()))
                let t1 = mv.add(
                    id: 99101, window: nil2(), size: CGSize(width: 1704, height: 1085),
                    centre: CGPoint(x: 0, y: 0), appearing: false)
                let t2 = mv.add(
                    id: 99102, window: nil2(), size: CGSize(width: 850, height: 1085),
                    centre: CGPoint(x: 1900, y: 0), appearing: false)
                let t5 = mv.add(
                    id: 99105, window: nil2(), size: CGSize(width: 850, height: 1085),
                    centre: CGPoint(x: 2756, y: 0), appearing: false)
                let t3 = mv.add(
                    id: 99103, window: nil2(), size: CGSize(width: 1704, height: 1085),
                    centre: CGPoint(x: 0, y: -1500), appearing: false)
                let t4 = mv.add(
                    id: 99104, window: nil2(), size: CGSize(width: 1704, height: 1085),
                    centre: CGPoint(x: 1900, y: -1500), appearing: false)
                styleTile(t1, "Docs", NSColor(calibratedRed: 0.16, green: 0.30, blue: 0.56, alpha: 1))
                styleTile(t2, "Code", NSColor(calibratedRed: 0.15, green: 0.42, blue: 0.36, alpha: 1))
                styleTile(t5, "Music", NSColor(calibratedRed: 0.46, green: 0.22, blue: 0.44, alpha: 1))
                styleTile(t3, "Notes", NSColor(calibratedRed: 0.52, green: 0.34, blue: 0.16, alpha: 1))
                styleTile(t4, "Board", NSColor(calibratedRed: 0.30, green: 0.26, blue: 0.52, alpha: 1))
                for t in [t1, t2, t5, t3, t4] { t.staged = true }
                _ = mv.makeSplit(t2, t5, .even, mid: CGPoint(x: 2328, y: 0))
                let z = mv.createZone(named: "Zone 1", colorIndex: 0, around: [t1, t2, t5])

                // Shot 01: MacBook 1728x1117 Fill Screen with Zone + Split + standalone.
                mv.fillScreen()
                mv.fly.map { mv.cam = $0.to }
                mv.fly = nil
                mv.apply()
                snapMM(mv, "mm_01_macbook_fill_zone_split.png")

                // Shot 02: Move directly from MacBook to 4K 3840x2160.
                mv.setFrameSize(NSSize(width: 3840, height: 2160))
                mWin.setContentSize(NSSize(width: 3840, height: 2160))
                mv.apply()
                let mm02Box = mv.cam.toView(
                    [t3, t4].map { mv.block($0) }.reduce(mv.zoneStore.zone(id: z.id)!.worldRect) { $0.union($1) })
                let mm02Centered = abs(mm02Box.midX - 1920) < 40 && abs(mm02Box.midY - 1080) < 80
                snapMM(mv, "mm_02_move_macbook_to_4k.png")

                // 1) 4K Fill Screen fits cleanly inside clearRoom with zero drift on 3x repeat clicks.
                mv.fillScreen()
                let zAfterFill1 = mv.zoneStore.zone(id: z.id)!.worldRect
                let t1AfterFill1 = t1.layer.position
                mv.cam = mv.fly?.to ?? mv.cam
                mv.fly = nil
                mv.apply()
                snapMM(mv, "mm_03_4k_fill_zone_split.png")
                let clear4K = mv.clearRoom(Tokens.fillGap)
                let allInView4K = [t1, t2, t3, t4].allSatisfy { tile in
                    let vr = mv.cam.toView(mv.block(tile))
                    return vr.minY >= clear4K.minY - 2 && vr.maxY <= clear4K.maxY + 2
                }
                mv.fillScreen()
                mv.fly = nil
                mv.fillScreen()
                let zAfterFill2 = mv.zoneStore.zone(id: z.id)!.worldRect
                mv.fly = nil
                mv.apply()
                snapMM(mv, "mm_04_4k_repeat_fill_zero_drift.png")
                let fillZeroDrift =
                    abs(zAfterFill2.midY - zAfterFill1.midY) < 0.5
                    && abs(zAfterFill2.midX - zAfterFill1.midX) < 0.5
                    && hypot(t1.layer.position.x - t1AfterFill1.x, t1.layer.position.y - t1AfterFill1.y) < 0.5

                // Shot 05: Shrink back 4K -> MacBook 1728x1117.
                mv.setFrameSize(NSSize(width: 1728, height: 1117))
                mWin.setContentSize(NSSize(width: 1728, height: 1117))
                mv.apply()
                snapMM(mv, "mm_05_move_4k_to_macbook.png")

                // Shot 06: Ultrawide 3440x1440 Fill Screen.
                mv.setFrameSize(NSSize(width: 3440, height: 1440))
                mWin.setContentSize(NSSize(width: 3440, height: 1440))
                mv.fillScreen()
                mv.cam = mv.fly?.to ?? mv.cam
                mv.fly = nil
                mv.apply()
                snapMM(mv, "mm_06_ultrawide_3440_fill.png")

                // Shot 07: Portrait 1080x1920 Fill Screen.
                mv.setFrameSize(NSSize(width: 1080, height: 1920))
                mWin.setContentSize(NSSize(width: 1080, height: 1920))
                mv.fillScreen()
                mv.cam = mv.fly?.to ?? mv.cam
                mv.fly = nil
                mv.apply()
                snapMM(mv, "mm_07_portrait_1080_fill.png")

                // Restore 4K for remaining layout & interaction checks.
                mv.setFrameSize(NSSize(width: 3840, height: 2160))
                mWin.setContentSize(NSSize(width: 3840, height: 2160))

                // 2) Repeated arrange(.grid) with Zone has zero upward drift.
                mv.arrange(.grid)
                let zGrid1 = mv.zoneStore.zone(id: z.id)!.worldRect
                mv.fly = nil
                mv.arrange(.grid)
                let zGrid2 = mv.zoneStore.zone(id: z.id)!.worldRect
                let gridZeroDrift =
                    abs(zGrid2.midY - zGrid1.midY) < 0.5 && abs(zGrid2.midX - zGrid1.midX) < 0.5
                if !gridZeroDrift {
                    print("DIAG gridDrift zGrid1=", zGrid1, "zGrid2=", zGrid2)
                }

                // fillZone -> Focus [t1] -> exit Focus -> outside tiles NOT swallowed, scope intact.
                mv.fillZone(id: z.id)
                let zBeforeFocus = mv.zoneStore.zone(id: z.id)!.worldRect
                let scopeBeforeFocus = mv.activeWorkingScope?.kind
                let t1FrameBeforeFocus = t1.layer.frame
                mv.full = (t1.id, t1.size)
                mv.frameTile(t1, CGRect(x: -2000, y: -2000, width: 5000, height: 4000))
                mv.expandContainingZone(for: t1)
                let focusBlockedExpand = mv.zoneStore.zone(id: z.id)!.worldRect == zBeforeFocus
                mv.full = nil
                mv.frameTile(t1, t1FrameBeforeFocus)
                mv.cam = mv.fly?.to ?? mv.cam
                mv.fly = nil
                mv.apply()
                let scopeKeptAfterFocus = mv.activeWorkingScope?.kind == scopeBeforeFocus
                let zRectAfter = mv.zoneStore.zone(id: z.id)!.worldRect
                let outsideNotSwallowed = !zRectAfter.intersects(mv.block(t3)) && !zRectAfter.intersects(mv.block(t4))
                snapMM(mv, "mm_08_zone_fill_focus_back.png")

                // Shot 12: Active WorkingScope moved MacBook -> 4K -> MacBook re-fits cleanly.
                mv.setFrameSize(NSSize(width: 1728, height: 1117))
                mv.setFrameSize(NSSize(width: 3840, height: 2160))
                let scope4KScale = mv.cam.scale
                mv.apply()
                snapMM(mv, "mm_12_scope_move_macbook_to_4k.png")
                mv.setFrameSize(NSSize(width: 1728, height: 1117))
                let scopeBackLaptopScale = mv.cam.scale
                let scopeResizeOK =
                    scope4KScale >= 0.99 && scopeBackLaptopScale >= 0.99 && mv.showsVisibleTile(at: mv.cam)
                mv.activeWorkingScope = nil
                mv.setFrameSize(NSSize(width: 3840, height: 2160))

                // 4) setFrameSize MacBook <-> 4K adapts allView camera cleanly & redirects in-flight fly.
                mv.activeWorkingScope = nil
                mv.fly = nil
                mv.setFrameSize(NSSize(width: 1728, height: 1117))
                mv.cam = mv.allView()!
                let camLaptop = mv.cam
                mv.glide(to: mv.allView()!)
                mv.setFrameSize(NSSize(width: 3840, height: 2160))
                let cam4K = mv.fly?.to ?? mv.cam
                let adaptedGrow = cam4K.scale > camLaptop.scale * 1.4 && mv.showsVisibleTile(at: cam4K)

                // 5) deferStageForFullScreenLaunch blocks adaptToCurrentDisplay during revive full screen.
                let savedDefer = AppDelegate.deferStageForFullScreenLaunch
                AppDelegate.deferStageForFullScreenLaunch = true
                mv.deferredSetLive = false
                mv.adaptToCurrentDisplay()
                let deferredDuringRevive = mv.deferredSetLive
                AppDelegate.deferStageForFullScreenLaunch = savedDefer
                mv.deferredSetLive = false

                // 6) Split pair 4 outer corners + 3 outer edges resize both halves in lockstep; inner seam inert; Undo restores both.
                mv.setSize(t2, zoom: 0.5, centre: CGPoint(x: 0, y: 0))
                if let b = mv.besideLeft(mv.split(of: t2)!) { mv.setSize(t5, zoom: b.zoom, centre: b.at) }
                mv.cam = Camera(scale: 1, offset: CGPoint(x: 1920, y: 1080))
                mv.apply()
                let sb = mv.cam.toView(mv.block(t2))
                let hitTL = mv.corner(at: CGPoint(x: sb.minX + 1, y: sb.maxY - 1))
                let hitBL = mv.corner(at: CGPoint(x: sb.minX + 1, y: sb.minY + 1))
                let hitTR = mv.corner(at: CGPoint(x: sb.maxX - 1, y: sb.maxY - 1))
                let hitBR = mv.corner(at: CGPoint(x: sb.maxX - 1, y: sb.minY + 1))
                let hitL = mv.corner(at: CGPoint(x: sb.minX + 1, y: sb.midY))
                let hitR = mv.corner(at: CGPoint(x: sb.maxX - 1, y: sb.midY))
                let hitB = mv.corner(at: CGPoint(x: sb.midX + 60, y: sb.minY + 1))
                let hitSeam = mv.corner(at: CGPoint(x: sb.midX, y: sb.midY))
                let splitGripsOK =
                    hitTL != nil && hitBL != nil && hitTR != nil && hitBR != nil
                    && hitL != nil && hitR != nil && hitB != nil && hitSeam == nil
                let zSplitStart = t2.zoom
                var splitScaleLockstep = false
                if let c = hitR {
                    let f0 = mv.block(t2)
                    mv.resizing = (
                        c.tile, c.anchor, c.dx, c.dy, mv.centres(), mv.zooms(),
                        CGPoint(x: c.anchor.x + c.dx * f0.width - f0.maxX, y: 0)
                    )
                    mv.resizeBy(ptToView(mv.cam, CGPoint(x: f0.maxX + 180, y: f0.midY)))
                    splitScaleLockstep = t2.zoom > zSplitStart && abs(t2.zoom - t5.zoom) < 0.001
                    mv.resizeEnd()
                }
                mv.apply()
                snapMM(mv, "mm_09_split_resize_drag.png")
                let undoRestoredSplit: Bool
                if let um = mWin.undoManager, um.canUndo {
                    um.undo()
                    undoRestoredSplit = abs(t2.zoom - zSplitStart) < 0.002 && abs(t5.zoom - zSplitStart) < 0.002
                } else {
                    undoRestoredSplit = false
                }

                // 7) adaptWindowSizesAfterDisplayChange: preserve user-chosen sizes, upsize nearOldWork,
                // clamp oversized + Split was, and skip focused tile (`full?.id == t.id`).
                let savedTileSize = CanvasView.tileSize
                CanvasView.setTileSize(CGSize(width: 3840, height: 2160))
                let target4KWork = CanvasView.workSize
                let laptopWorkRef = CGSize(width: 1704, height: 1085)
                mv.setSize(t1, zoom: 1, centre: t1.layer.position)
                t1.want = CGSize(width: 1100, height: 700)
                t3.want = laptopWorkRef
                mv.full = nil
                if let spIdx = mv.splits.firstIndex(where: { $0.left == t2.id || $0.right == t2.id }) {
                    mv.splits[spIdx].leftWas = CGSize(width: 1920, height: target4KWork.height)
                    mv.splits[spIdx].rightWas = CGSize(width: 1920, height: target4KWork.height)
                }
                mv.adaptWindowSizesAfterDisplayChange(from: laptopWorkRef, to: target4KWork)
                let keptUserSize = (t1.want ?? t1.size) == CGSize(width: 1100, height: 700)
                let upsizedFullWork = (t3.want ?? t3.size) == target4KWork
                t1.want = target4KWork
                t3.want = target4KWork
                mv.full = (t1.id, target4KWork)
                CanvasView.setTileSize(CGSize(width: 1728, height: 1117))
                let laptopWork = CanvasView.workSize
                mv.adaptWindowSizesAfterDisplayChange(from: target4KWork, to: laptopWork)
                let focusedSkipped = (t1.want ?? t1.size) == target4KWork
                let clampedToLaptop =
                    (t3.want ?? t3.size).width <= laptopWork.width && (t3.want ?? t3.size).height <= laptopWork.height
                    && (mv.full?.was.width ?? 9999) <= laptopWork.width
                    && mv.splits.allSatisfy {
                        $0.leftWas.width <= laptopWork.width && $0.rightWas.height <= laptopWork.height
                    }
                mv.full = nil
                CanvasView.setTileSize(savedTileSize)
                let notchClamped =
                    CanvasView.computeNotchOverlap(contentScreenMaxY: 2160, screenMaxY: 1117, safeAreaTop: 32) == 32

                // 7b) 4x shrink-and-restore cycles keep custom cam.scale unchanged (no permanent zoom-out).
                var cResize0 = Camera(scale: 0.70, offset: .zero)
                cResize0.look(at: t1.layer.position, in: mv.bounds.size)
                mv.cam = cResize0
                mv.fly = nil
                for _ in 0..<4 {
                    mv.setFrameSize(NSSize(width: 1200, height: 800))
                    mv.setFrameSize(NSSize(width: 1728, height: 1117))
                }
                let resizeScalePreserved = abs(mv.cam.scale - 0.70) < 0.001
                mv.setFrameSize(NSSize(width: 3840, height: 2160))

                // 7c) Filled Zone (scale 1.0) shrink+restore stays 1.0 (never clamped to allView's cap),
                // and panning away on 4K returns centered at >= 0.99.
                mv.setFrameSize(NSSize(width: 1728, height: 1117))
                mv.fillZone(id: z.id)
                mv.cam = mv.fly?.to ?? mv.cam
                mv.fly = nil
                let fillScale0 = mv.cam.scale
                mv.setFrameSize(NSSize(width: 700, height: 500))
                mv.setFrameSize(NSSize(width: 1728, height: 1117))
                let fillAfter700 = abs(mv.cam.scale - fillScale0) < 0.001
                mv.setFrameSize(NSSize(width: 1200, height: 800))
                mv.setFrameSize(NSSize(width: 1728, height: 1117))
                let fillAfter1200 = abs(mv.cam.scale - fillScale0) < 0.001
                mv.setFrameSize(NSSize(width: 3840, height: 2160))
                var panned = mv.cam
                panned.offset.x += 500
                mv.cam = panned
                let returned4K = mv.adaptedWorkingScopeCamera()
                let returnedRect4K = returned4K.map { $0.toView(mv.zoneStore.zone(id: z.id)!.worldRect) } ?? .zero
                let scopeReturn4KOK =
                    (returned4K?.scale ?? 0) >= fillScale0 - 0.001 && abs(returnedRect4K.midX - 1920) < 40
                let scopeViewportUpdated = fillAfter700 && fillAfter1200 && scopeReturn4KOK
                mv.activeWorkingScope = nil

                // 7d) deferredSetLive clears when adaptToCurrentDisplay sees no swap needed, and adaptRetryScheduled
                // resets even if deferredSetLive is cleared before the 0.5 s fallback retry runs.
                mv.deferredSetLive = true
                if let scr = NSScreen.screens.first(where: { !isChukkiStage($0.displayID) }) {
                    CanvasView.setTileSize(
                        CGSize(width: scr.frame.width, height: scr.frame.height - scr.safeAreaInsets.top))
                    mv.adaptToCurrentDisplay(screen: scr)
                    CanvasView.setTileSize(savedTileSize)
                }
                let deferredCleared = !mv.deferredSetLive
                var retryClearedOK = true
                if let scr = NSScreen.screens.first(where: { !isChukkiStage($0.displayID) }) {
                    let savedGrowing = mv.growing
                    let savedTestStage = mv.testStage
                    mv.growing = true
                    mv.testStage = true
                    CanvasView.setTileSize(CGSize(width: 900, height: 600))
                    mv.adaptToCurrentDisplay(screen: scr, bypassGateCheck: true)
                    let wasScheduled = mv.adaptRetryScheduled
                    mv.deferredSetLive = false
                    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                    retryClearedOK = wasScheduled && !mv.adaptRetryScheduled
                    mv.growing = savedGrowing
                    mv.testStage = savedTestStage
                    CanvasView.setTileSize(savedTileSize)
                }

                // 7e) Repeated non-Zone Fill Screen has 0.0 pt drift on 1728x1117 and 3840x2160.
                var noZoneFillZeroDrift = true
                for sz in [CGSize(width: 1728, height: 1117), CGSize(width: 3840, height: 2160)] {
                    let nzWin = NSWindow(
                        contentRect: CGRect(origin: .zero, size: sz), styleMask: .borderless,
                        backing: .buffered, defer: true)
                    nzWin.isReleasedWhenClosed = false
                    let nzv = CanvasView(frame: CGRect(origin: .zero, size: sz))
                    nzv.wantsLayer = true
                    nzv.piles = []
                    nzWin.contentView = nzv
                    let n1 = nzv.add(
                        id: 99201, window: nil2(), size: CGSize(width: 1200, height: 800),
                        centre: CGPoint(x: 0, y: 0), appearing: false)
                    let n2 = nzv.add(
                        id: 99202, window: nil2(), size: CGSize(width: 1200, height: 800),
                        centre: CGPoint(x: 1300, y: 0), appearing: false)
                    let n3 = nzv.add(
                        id: 99203, window: nil2(), size: CGSize(width: 1200, height: 800),
                        centre: CGPoint(x: 0, y: -900), appearing: false)
                    for t in [n1, n2, n3] { t.staged = true }
                    nzv.fillScreen()
                    nzv.fly = nil
                    let p1 = nzv.centres()
                    nzv.fillScreen()
                    nzv.fly = nil
                    let p2 = nzv.centres()
                    for (id, a) in p1 {
                        if let b = p2[id], hypot(a.x - b.x, a.y - b.y) >= 0.5 { noZoneFillZeroDrift = false }
                    }
                    nzWin.contentView = nil
                    nzWin.close()
                }

                // 8) packCompactInZone subtracts fixed headers/gaps before computing k (no overflow).
                let packed = CanvasView.packCompactInZone(
                    Array(repeating: CGSize(width: 1200, height: 800), count: 6),
                    in: CGSize(width: 1200, height: 800), gap: 16, header: 28)
                let packNoOverflow = packed.allSatisfy {
                    $0.minX >= -0.5 && $0.maxX <= 1200.5 && $0.minY >= -0.5 && $0.maxY <= 800.5
                }

                // 9) Single-window Zone fillZone refit + Undo + clearRoom determinism.
                let tSolo = mv.add(
                    id: 99106, window: nil2(), size: CGSize(width: 1704, height: 1085),
                    centre: CGPoint(x: 4200, y: 0), appearing: false)
                tSolo.staged = true
                styleTile(tSolo, "Solo", NSColor(calibratedRed: 0.24, green: 0.40, blue: 0.50, alpha: 1))
                let zSolo = mv.createZone(named: "Solo", colorIndex: 1, around: [tSolo])
                let origSoloRect = mv.block(tSolo).insetBy(dx: -300, dy: -300)
                mv.restoreZoneRectSnapshot([zSolo.id: origSoloRect])
                mv.fillZone(id: zSolo.id)
                let soloRefitOK = mv.zoneStore.zone(id: zSolo.id)?.worldRect.contains(mv.block(tSolo)) == true
                let soloUndoOK: Bool
                if let um = mWin.undoManager, um.canUndo {
                    um.undo()
                    soloUndoOK = mv.zoneStore.zone(id: zSolo.id)?.worldRect == origSoloRect
                } else {
                    soloUndoOK = false
                }
                let clearA = mv.clearRoom(Tokens.fillGap)
                mv.toolbar?.isHidden = true
                let clearB = mv.clearRoom(Tokens.fillGap)
                mv.toolbar?.isHidden = false
                let clearDeterministic = abs(clearA.height - clearB.height) <= 44

                // Shot 10: 4K arrange(.grid) with Zone + Split + Stack + standalone.
                mv.removeZone(id: zSolo.id)
                mv.piles.append([t3.id, tSolo.id])
                mv.arrange(.grid)
                mv.cam = mv.fly?.to ?? mv.cam
                mv.fly = nil
                mv.apply()
                snapMM(mv, "mm_10_4k_grid_with_zone_and_stack.png")

                // Shot 11: 4K Zone + Split Fill Screen in Paper (Light) theme, then restore Graphite.
                mv.piles.removeAll { $0 == [t3.id, tSolo.id] }
                UserDefaults.standard.setVolatileDomain(["theme": "Paper"], forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                mv.paintInk(Settings.shared.theme)
                mv.fillScreen()
                mv.cam = mv.fly?.to ?? mv.cam
                mv.fly = nil
                mv.apply()
                snapMM(mv, "mm_11_4k_light_theme_fill.png")
                UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                mv.paintInk(Settings.shared.theme)

                // 10) Minimap focus click (inside Zone & standalone) hides minimap with zero re-show flicker across
                // repeated layoutMap/stepMap/fadeBars ticks, and returning to overview restores it cleanly.
                let prevShowMap = UserDefaults.standard.bool(forKey: "showMap")
                UserDefaults.standard.setVolatileDomain(
                    ["theme": "Graphite", "showMap": true], forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                mv.makeMap()
                mv.cam = mv.allView()!
                mv.fly = nil
                mv.fadeBars()
                mv.layoutMap()
                let mapOKInOverview = mv.map.map { !$0.isHidden } == true
                mv.jump(to: t1)
                mv.fadeBars()
                mv.stepMap(1.0 / 60.0)
                mv.layoutMap()
                mv.fadeBars()
                let mapHiddenInZoneFocus = mv.map.map { $0.isHidden && $0.alphaValue == 0 } == true
                mv.fitAll()
                mv.cam = mv.fly?.to ?? mv.cam
                mv.fly = nil
                mv.fadeBars()
                mv.layoutMap()
                let mapBackAfterZone = mv.map.map { !$0.isHidden } == true
                mv.jump(to: t3)
                mv.fadeBars()
                mv.stepMap(1.0 / 60.0)
                mv.layoutMap()
                mv.fadeBars()
                let mapHiddenInStandaloneFocus = mv.map.map { $0.isHidden && $0.alphaValue == 0 } == true
                mv.fitAll()
                mv.cam = mv.fly?.to ?? mv.cam
                mv.fly = nil
                mv.fadeBars()
                mv.layoutMap()
                let mapBackAfterStandalone = mv.map.map { !$0.isHidden } == true
                let mapFocusNoFlicker =
                    mapOKInOverview && mapHiddenInZoneFocus && mapBackAfterZone && mapHiddenInStandaloneFocus
                    && mapBackAfterStandalone
                UserDefaults.standard.setVolatileDomain(
                    ["theme": "Graphite", "showMap": prevShowMap], forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()

                mWin.contentView = nil
                mWin.close()
                ok(
                    "Multi-monitor Fill/Arrange zero-drift (with & without Zone) and MacBook->4K recentering (mm02=\(mm02Centered) box=\(mm02Box) in4K=\(allInView4K) fillZ=\(fillZeroDrift) gridZ=\(gridZeroDrift) noZ=\(noZoneFillZeroDrift) notch=\(notchClamped) pack=\(packNoOverflow) clr=\(clearDeterministic))",
                    mm02Centered && allInView4K && fillZeroDrift && gridZeroDrift && noZoneFillZeroDrift
                        && notchClamped && packNoOverflow && clearDeterministic)
                ok(
                    "Multi-monitor Zone fill/focus guard, single-window Zone Undo, and filled-Zone shrink/restore scale preservation (fExp=\(focusBlockedExpand) sKept=\(scopeKeptAfterFocus) out=\(outsideNotSwallowed) sRes=\(scopeResizeOK) f700=\(fillAfter700) f1200=\(fillAfter1200) s4K=\(scopeReturn4KOK) solo=\(soloRefitOK) sUndo=\(soloUndoOK))",
                    focusBlockedExpand && scopeKeptAfterFocus && outsideNotSwallowed && scopeResizeOK
                        && scopeViewportUpdated && soloRefitOK && soloUndoOK)
                ok(
                    "Multi-monitor camera scale preservation, display adaptation, focus skip, and revive deferral (grow=\(adaptedGrow) scale=\(resizeScalePreserved) user=\(keptUserSize) up=\(upsizedFullWork) skip=\(focusedSkipped) clamp=\(clampedToLaptop) def=\(deferredDuringRevive) clrDef=\(deferredCleared) clrRetry=\(retryClearedOK))",
                    adaptedGrow && resizeScalePreserved && keptUserSize && upsizedFullWork && focusedSkipped
                        && clampedToLaptop && deferredDuringRevive && deferredCleared && retryClearedOK)
                ok(
                    "Split pair 4-corner/3-edge lockstep resize and Undo",
                    splitGripsOK && splitScaleLockstep && undoRestoredSplit)
                ok(
                    "Minimap focus click hides cleanly with zero re-show flicker inside Zone and standalone",
                    mapFocusNoFlicker)
            }

            lWin.contentView = nil
            lWin.close()
        }
    }
    Camera.maxScale = 1
}
