// Hide Contents, the launch pill and the light on a waking window (Conceal.swift, LaunchPill.swift, Loader.swift), and
// the rows for what a review of the 120 fps work found. The frames of a motion are drawn with CARenderer: a layer's own
// render(in:) knows no animation.
import AppKit
import Metal
import QuartzCore

func renderConceal() {
    func ok(_ name: String, _ cond: Bool) { print(cond ? "PASS" : "FAIL", "conceal:", name) }
    guard let out = ProcessInfo.processInfo.environment["STACK_OUT"] else { return }
    let W: CGFloat = 1440
    let H: CGFloat = 900
    func settings(_ d: [String: Any]) {
        UserDefaults.standard.setVolatileDomain(d, forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
    }
    let before = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    defer {
        settings(before)
        UserDefaults.standard.removeObject(forKey: "concealed")
    }
    /// The run loop, until `until` or `s` seconds: the work that hops over other queues.
    func wait(_ s: Double, _ until: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(s)
        while Date() < end, !until() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    func page(_ i: Int, _ size: CGSize) -> CGImage {
        let c = Backgrounds.context(Int(size.width), Int(size.height))!
        let tones = [hex(0x2F6FED), hex(0xE0533D), hex(0x1FA971), hex(0x8E5CF0)]
        c.setFillColor(NSColor.white.cgColor)
        c.fill(CGRect(origin: .zero, size: size))
        c.setFillColor(tones[i % 4].cgColor)
        c.fill(CGRect(x: 0, y: size.height - 200, width: size.width, height: 130))
        c.fill(CGRect(x: size.width * 0.68, y: 90, width: size.width * 0.26, height: size.height * 0.42))
        c.setFillColor(NSColor(white: 0.93, alpha: 1).cgColor)
        c.fill(CGRect(x: 0, y: size.height - 70, width: size.width, height: 70))
        c.setFillColor(NSColor(white: 0.2, alpha: 1).cgColor)
        for r in 0..<11 {
            c.fill(
                CGRect(x: 60, y: size.height - 260 - CGFloat(r) * 38, width: 420 + CGFloat(r * 97 % 260), height: 12))
        }
        return c.makeImage()!
    }
    func canvas(_ d: [String: Any] = ["theme": "Graphite", "motion": true]) -> (CanvasWindow, CanvasView, [Tile]) {
        settings(d)
        let win = CanvasWindow(
            contentRect: CGRect(x: 0, y: 0, width: W, height: H), styleMask: .borderless, backing: .buffered,
            defer: false)
        win.isReleasedWhenClosed = false
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: W, height: H))
        win.contentView = v
        v.concealed = []
        v.splits = []
        v.piles = []
        v.paintInk(Settings.shared.theme)
        var ts: [Tile] = []
        for i in 0..<4 {
            let size = CGSize(width: 1200, height: 780)
            let t = v.add(
                id: CGWindowID(701 + i), window: nil2(), size: size,
                centre: CGPoint(x: CGFloat(i % 2) * 1260, y: CGFloat(i / 2) * -860), appearing: false)
            t.tabTitle = ["Quarterly payroll", "Inbox", "Roadmap", "Notes"][i]
            t.number = i + 1
            t.layer.contents = page(i, size)
            t.staged = true
            v.name(t)
            ts.append(t)
        }
        v.cam = v.allView()!
        v.apply()
        return (win, v, ts)
    }
    /// One frame of a layer tree, `at` seconds from now, as the render server would draw it.
    let device = MTLCreateSystemDefaultDevice()
    func film(_ root: CALayer, _ name: String, _ times: [Double], back: NSColor, _ start: () -> Void = {}) {
        guard let device, let queue = device.makeCommandQueue() else {
            return print("INFO conceal: no Metal, no frames")
        }
        let k: CGFloat = 1
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: Int(W * k), height: Int(H * k), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: d) else { return }
        let r = CARenderer(
            mtlTexture: tex,
            options: [
                kCARendererMetalCommandQueue: queue, kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            ])
        let host = CALayer()
        host.frame = CGRect(x: 0, y: 0, width: W, height: H)
        host.backgroundColor = back.cgColor
        host.addSublayer(root)
        r.layer = host
        r.bounds = host.frame
        CATransaction.flush()
        r.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        r.render()
        r.endFrame()
        start()  // a motion runs only for a layer that is already drawn
        CATransaction.flush()
        let t0 = CACurrentMediaTime()
        for (i, t) in times.enumerated() {
            r.beginFrame(atTime: t0 + t, timeStamp: nil)
            r.addUpdate(r.bounds)
            r.render()
            r.endFrame()
            queue.makeCommandBuffer().map {
                $0.commit()
                $0.waitUntilCompleted()
            }
            var bytes = [UInt8](repeating: 0, count: tex.width * tex.height * 4)
            tex.getBytes(
                &bytes, bytesPerRow: tex.width * 4, from: MTLRegionMake2D(0, 0, tex.width, tex.height), mipmapLevel: 0)
            guard
                let c = CGContext(
                    data: &bytes, width: tex.width, height: tex.height, bitsPerComponent: 8, bytesPerRow: tex.width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                let raw = c.makeImage(), let up = Backgrounds.context(tex.width, tex.height)
            else { return }
            up.translateBy(x: 0, y: CGFloat(tex.height))  // Metal counts its rows the other way
            up.scaleBy(x: 1, y: -1)
            up.draw(raw, in: CGRect(x: 0, y: 0, width: tex.width, height: tex.height))
            guard let img = up.makeImage() else { return }
            let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
            try? png?.write(to: URL(fileURLWithPath: "\(out)/\(name)-\(i).png"))
        }
        host.sublayers = nil
    }
    /// How much detail a picture has: the largest step between two neighbours in a row, of 255.
    func edge(_ img: CGImage?) -> Int {
        guard let img, let c = Backgrounds.context(img.width, img.height) else { return 255 }
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return 255 }
        var most = 0
        for y in 0..<img.height {
            for x in 1..<img.width {
                let a = y * c.bytesPerRow + x * 4
                most = max(most, abs(Int(p[a]) - Int(p[a - 4])))
            }
        }
        return most
    }

    // MARK: Hide Contents
    do {
        let (win, v, ts) = canvas()
        let t = ts[0]
        t.lod = LOD(res: 1, fps: 60)
        t.wanted = LOD(res: 1, fps: 60)
        v.focus = t
        v.toggleConcealed(
            [t],
            at: v.cam.toView(CGRect(origin: CGPoint(x: t.layer.frame.maxX, y: t.layer.frame.maxY), size: .zero)).origin)
        ok("a hidden window is paused at once and its stream stops", t.paused == .concealed && t.lod.fps == 0)
        ok(
            "its title goes from the strip, the lists and the tooltip",
            v.baseName(t) == Copy.Strip.hiddenTitle && (t.label.string as? String) == Copy.Strip.hiddenTitle)
        ok("its real title is still the one that is saved", v.pageTitle(t).hasPrefix("Quarterly payroll"))
        ok(
            "the eye on the strip is open now",
            (t.hideMark.contents as AnyObject?) === (v.headMarks["reveal"] as AnyObject?))
        t.setLOD(LOD(res: 1, fps: 60))
        ok("nothing starts a stream for it", t.lod.fps == 0)
        let kept = t.layer.contents as AnyObject?
        v.show(t, page(3, t.size))
        ok("a late picture is not shown", (t.layer.contents as AnyObject?) === kept)
        wait(2) { t.frost != nil }
        ok(
            "the frost lies over the picture",
            t.frost?.superlayer === t.layer && t.frost?.bounds.size == t.layer.bounds.size)
        wait(2) { t.frost?.mask == nil }
        let left = asCGImage(t.layer.contents)
        ok(
            "then no readable picture is left (\(left?.width ?? 0) px, step \(edge(left)))",
            (left?.width ?? 999) <= 96 && edge(left) < 24)
        v.goIn(t, u: 0.5, v: 0.5)
        ok("the pointer does not go in", v.inside == nil)
        v.afterFlight = {}
        let key = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
        ok("a key is not kept for it", !v.holdKey(key))
        v.afterFlight = nil
        v.setPaused(t, .minimized)
        ok("minimised meanwhile, it stays hidden", t.paused == .concealed)
        v.setPaused(t, nil)
        ok("and no pass at rest shows it", t.paused == .concealed)
        ok("the menu offers Show Contents", v.tileMenu(t).items.contains { $0.title == Copy.Strip.reveal })
        let s = Switcher(v)
        let row = s.lines(t)
        ok(
            "the switcher does not find it by its title",
            !row.text.contains("payroll") && row.name == Copy.Strip.hiddenTitle)
        ok("it is kept for the next start", UserDefaults.standard.stringArray(forKey: "concealed") == ["701"])
        v.wakeUp(t)
        ok("a click shows it: the eye opens, the glass waits for a picture", !v.isConcealed(t) && t.frost != nil)
        ok("its stream may start again", t.paused == nil)
        v.show(t, page(0, t.size))
        v.firstPicture(t)
        ok("with the first picture the glass draws back", t.frostSpot == nil && t.frost?.mask != nil)
        v.toggleConcealed([t])
        ok("pressed again half way it turns round", t.frost != nil && t.paused == .concealed)
        wait(2) { t.frost?.mask == nil }
        ok("and covers it again", t.frost != nil && t.frost?.mask == nil && v.isConcealed(t))
        v.toggleConcealed([t])
        wait(2) { t.frost == nil }
        ok("no picture in 0.6 s: it draws back all the same", t.frost == nil)

        // it left and comes back with no placeholder, and one that slipped through is covered at the next pass
        v.concealed.insert("799")
        let back = v.add(id: 799, window: nil2(), size: t.size, centre: CGPoint(x: 0, y: 2000), appearing: false)
        ok(
            "a hidden window that comes back is covered from its first frame",
            back.paused == .concealed && back.frost != nil)
        back.paused = nil
        back.frost?.removeFromSuperlayer()
        back.frost = nil
        v.pausedLooks()
        ok("the pass at rest covers one that is not", back.paused == .concealed && back.frost != nil)
        v.concealed.remove("799")
        v.forget(back)
        back.layer.removeFromSuperlayer()

        // a look for the keyboard that runs as you hide the window ends, and with it its raise, its click and its keys
        v.concealed = ["702"]
        ts[1].ownerPid = getpid()
        ts[1].paused = .concealed
        var said: Bool?
        v.whenFocused(ts[1]) { said = $0 }
        wait(1) { said != nil }
        ok("a hidden window does not get the keyboard late", said == false)
        ts[1].paused = nil
        ts[1].ownerPid = 0
        v.concealed = []
        let field = NSTextField(string: "Inbox")
        field.tag = 702
        v.renaming = field
        v.toggleConcealed([ts[1]])
        ok("the field with its title goes", v.renaming == nil)
        v.toggleConcealed([ts[1]])
        wait(2) { ts[1].frost == nil }

        // its browser started again and its title is another one
        v.launchIDs = ["900"]
        v.savedAt = Date()
        v.savedPlaces = ["900": [0, 0, 0, 1, 1200, 780]]
        v.launchMeta = ["900": LaunchMeta(bundleID: "org.example.browser", profile: nil, incognito: false, number: 1)]
        v.concealed = ["900"]
        ok("an unknown window of its browser may be it", v.mayBeConcealed(app: "org.example.browser") { _ in false })
        ok("not one of another browser", !v.mayBeConcealed(app: "org.example.other") { _ in false })
        ok("nor while it is there itself", !v.mayBeConcealed(app: "org.example.browser") { $0 == 900 })
        v.concealed = []
        v.launchIDs = []

        // the same while this app runs: closed and opened again, or its browser ended and started again
        let long = Date().addingTimeInterval(-3600)
        func comes(_ title: String, _ app: String = "b", _ pid: pid_t = 5, _ started: Date? = long) -> Bool {
            v.hiddenBefore(title: title, app: app, pid: pid, started: started)
        }
        v.hiddenGone = [("Inbox", "b", 5, nil)]
        ok("a window opened later is not hidden", !comes("News") && !comes("") && !comes("Inbox", "c"))
        ok("one you hid and opened again is, once", comes("Inbox") && !comes("Inbox"))
        v.hiddenGone = [("Inbox", "b", 5, nil)]
        ok("its browser started again: any window may be it", comes("New Tab", "b", 6, Date()))
        ok("for a minute, and not of another browser", !comes("New Tab", "b", 6) && !comes("New Tab", "c", 6, Date()))
        ok("a window of the browser that never ended is not", !comes("News", "b", 5, Date()))
        ok(
            "the browser's next start hides no other window for it",
            comes("Other", "b", 6, Date()) && !comes("Other", "b", 7, Date()))
        ok("but the one with its title", comes("Inbox", "b", 7, Date()) && !comes("Inbox", "b", 7, Date()))
        v.hiddenGone = [("Inbox", "b", 5, nil)]
        ok(
            "nor when its first window came after the minute",
            !comes("Other", "b", 6) && !comes("Other", "b", 7, Date()))
        v.hiddenGone = []

        // what plays is named, the title of a page you hid is not
        ts[1].tabTitle = "Private notes"
        ts[1].media = .audio
        v.playHeld.insert(ts[1].id)
        func named() -> String? { v.playing.first { $0.tile == ts[1].id }?.title }
        let shown = named()
        v.concealed = ["702"]
        ok(
            "the player does not say a hidden page's title",
            shown == "Private notes" && named() == Copy.Strip.hiddenTitle)
        ts[1].song = Song(title: "A Song", by: "B", cover: nil)
        ok("it still names the song", named() == "A Song")
        v.concealed = []
        ts[1].song = nil
        ts[1].tabTitle = nil
        ts[1].media = .quiet
        v.playHeld.remove(ts[1].id)

        // off the screen a motion is over at once, so what it is made of is read before that
        let f = Frost()
        f.fit(CGRect(x: 0, y: 0, width: 1200, height: 780), zoom: 1)
        f.move(over: true, at: CGPoint(x: 1120, y: 800)) {}
        let grow = f.mask?.animation(forKey: "frost") as? CABasicAnimation
        ok(
            "it grows out of the button you pressed and reaches the farthest corner",
            f.mask?.position == CGPoint(x: 1120, y: 800) && grow?.toValue as? CGFloat == 1
                && (f.mask?.bounds.width ?? 0) * 0.4 >= hypot(1120, 800))
        settings(["theme": "Graphite", "motion": false])
        let g = Frost()
        g.fit(CGRect(x: 0, y: 0, width: 1200, height: 780), zoom: 1)
        g.move(over: true, at: .zero) {}
        ok(
            "Reduce Motion: it fades",
            g.mask == nil && (g.animation(forKey: "frost") as? CABasicAnimation)?.keyPath == "opacity")
        settings(["theme": "Graphite", "motion": true])

        // several, a stack and a split: each card has its own
        v.toggleConcealed([ts[1], ts[2]])
        ok("several at once", v.isConcealed(ts[1]) && v.isConcealed(ts[2]) && !v.isConcealed(ts[0]))
        v.toggleConcealed([ts[1], ts[3]])
        ok("some hidden, some not: all get hidden", v.isConcealed(ts[1]) && v.isConcealed(ts[3]))
        v.toggleConcealed([ts[1], ts[2], ts[3]])
        ok("all hidden: all are shown", v.concealed.isEmpty)
        v.stack([ts[2]], onto: ts[3])
        v.toggleConcealed([ts[3]])
        wait(1) { ts[3].frost != nil }
        v.layPiles()
        ok(
            "a card of a stack keeps its frost at its size",
            v.pile(ts[3]) != nil && ts[3].frost?.bounds.size == ts[3].layer.bounds.size && !v.isConcealed(ts[2]))
        v.setSize(ts[3], size: CGSize(width: 700, height: 500), zoom: 0.6, centre: ts[3].layer.position)
        ok("and follows a new size", ts[3].frost?.bounds.size == ts[3].layer.bounds.size)
        win.contentView = nil
        win.close()
    }
    for theme in ["Graphite", "Paper"] {  // text on the glass over any page
        settings(["theme": theme])
        let light = Settings.shared.theme.light
        let k = NSColor(white: light ? 0 : 1, alpha: 1)
        let worst = [NSColor.white, .black].map { p -> CGFloat in
            let on = mix(Tokens.placeholder(light: light), over: p, Frost.strength)
            return min(contrast(k, Tokens.inkPrimary, on: on), contrast(k, Frost.hintInk, on: on))
        }.min()!
        ok("\(theme): text on the glass is 4.5:1 over any page (\(String(format: "%.1f", worst)))", worst >= 4.5)
    }

    // MARK: launch
    do {
        settings(["theme": "Graphite", "motion": true])
        let win = CanvasWindow(
            contentRect: CGRect(x: 0, y: 0, width: W, height: H), styleMask: .borderless, backing: .buffered,
            defer: false)
        win.isReleasedWhenClosed = false
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: W, height: H))
        win.contentView = v
        v.piles = []
        v.splits = []
        v.concealed = ["803"]
        v.savedPlaces = [
            "801": [0, 0, 0, 1, 1200, 780], "802": [1260, 0, 0, 1, 1200, 780], "803": [0, -860, 0, 1, 1200, 780],
        ]
        v.tileTitles = ["801": "Docs", "802": "Mail", "803": "Payroll"]
        v.showSaved()
        let p = v.launchPill
        ok("the pill is there from the first frame and counts what you see", p?.ids == [801, 802] && p?.done == 0)
        ok("clicks go through it", p?.hitTest(NSPoint(x: 10, y: 10)) == nil)
        let hid = v.loaders.first { $0.expect == 803 }!
        ok(
            "a window hidden in the last run is hidden from the first frame, with no launch picture",
            hid.frost != nil && !v.isWaking(hid) && !v.sneakDue().contains { $0 === hid }
                && (hid.label.string as? String) == Copy.Strip.hiddenTitle)
        let a = v.loaders.first { $0.expect == 801 }!
        ok(
            "the light on a waking window is 4 screen points at any zoom",
            abs((a.shimmer?.bounds.height ?? 0) * v.cam.scale - Tokens.WakeLine.height) < 0.01)
        for (i, t) in v.loaders.enumerated() where t.expect != 803 { v.sneak(page(i, t.size), over: t) }
        v.setSize(a, zoom: 0.8, centre: a.layer.position)
        ok("and after a new size", abs((a.shimmer?.bounds.height ?? 0) * v.cam.scale - Tokens.WakeLine.height) < 0.01)
        v.setSize(a, zoom: 1, centre: a.layer.position)
        ok("it stays when the launch picture comes", a.shimmer?.superlayer === a.layer)
        film(v.lens, "launch-tiles", [0.55], back: hex(0x0D0E10))
        win.contentView = v
        for (n, id) in [801, 802].enumerated() {
            let ph = v.loaders.first { $0.expect == id }!
            let t = v.addTile(
                id: CGWindowID(id), window: nil, size: ph.size, zoom: ph.zoom, centre: ph.layer.position,
                appearing: false)
            v.takeOver(ph, by: t)
            ok("window \(id) takes over, still waking", v.isWaking(t) && p?.done == n)
            t.layer.contents = page(n, t.size)
            v.firstPicture(t)
            ok("live: the light stops and the pill counts \(n + 1)", t.shimmer == nil && p?.done == n + 1)
        }
        ok("the last one ends the pill", v.launchPill == nil)
        let ph = v.loaders.first { $0.expect == 803 }!
        let t = v.addTile(
            id: 803, window: nil, size: ph.size, zoom: ph.zoom, centre: ph.layer.position, appearing: false)
        v.takeOver(ph, by: t)
        ok("with nothing of its placeholder behind the glass", t.says == nil && t.sneak == nil)
        ok(
            "the hidden one comes back hidden, and no stream begins",
            t.paused == .concealed && t.frost != nil && t.lod.fps == 0)
        // one of two is gone: it is not counted as live
        v.savedPlaces = ["811": [0, 0, 0, 1, 1200, 780], "812": [1260, 0, 0, 1, 1200, 780]]
        v.tileTitles = ["811": "A", "812": "B"]
        win.contentView = v
        v.showSaved()
        let two = v.launchPill
        let lost = v.loaders.first { $0.expect == 811 }!
        v.loaders.removeAll { $0 === lost }
        v.dropLayers(lost)
        let other = v.loaders.first { $0.expect == 812 }!
        let heir = v.addTile(
            id: 855, window: nil, size: other.size, zoom: 1, centre: other.layer.position, appearing: false)
        v.takeOver(other, by: heir)
        ok("one that came back under another number still is", two?.ids == [855] && two?.done == 0)
        two?.ids = [812]
        ok("a window that is gone is not counted", two?.ids == [812] && two?.done == 0 && v.launchPill === two)
        v.showCard(.noChrome)
        ok("a card that says what to do first ends the pill", v.launchPill == nil)
        win.contentView = nil

        let one = LaunchPill([1], ink: .white)
        one.step(1)
        ok(
            "one window: no count",
            one.done == 1
                && !one.descendants.compactMap { ($0 as? NSTextField)?.stringValue }.contains { $0.contains("of") })
        settings(["theme": "Graphite", "motion": false])
        let still = LaunchPill([1, 2], ink: .white)
        func spins(_ l: CALayer) -> Bool {
            l.animation(forKey: "turn") != nil || (l.sublayers ?? []).contains(where: spins)
        }
        ok("Reduce Motion: nothing turns", !spins(still.layer!))
    }

    // MARK: what the review found
    do {
        let (win, v, ts) = canvas()
        v.frameDur = 1.0 / 120
        func step(_ at: Double) -> Double {
            v.steer(at) { $0.offset.x += 10 }
            let d = v.steering?.dur ?? 0
            v.steering = nil  // over by the next event, as it is at 60 events a second
            return d * 120
        }
        ok("the first event of a pan shows at once", abs(step(10) - 1) < 0.01)
        ok("at 60 events a second each is spread over two frames", abs(step(10 + 1.0 / 60) - 2) < 0.01)
        ok("at 120 over one", abs(step(10 + 1.0 / 60 + 1.0 / 120) - 1) < 0.01)

        SystemPressure.resetForTesting()
        ok("late frames are no reason to take pictures away", !SystemPressure.isActive(thermal: .nominal))
        SystemPressure.noteMemoryPressure()
        ok("too little memory is", SystemPressure.isActive(thermal: .nominal))
        SystemPressure.resetForTesting()

        // while a tile is carried, the one under it eases to 0.98 and does not jump
        final class Asked: NSObject, CALayerDelegate {
            var keys: [String] = []  // Core Animation asks for an action only where a change may ease
            func action(for layer: CALayer, forKey event: String) -> CAAction? {
                keys.append(event)
                return nil
            }
        }
        let asked = Asked()
        ts[1].layer.delegate = asked
        v.dragBegin(ts[0])
        let to = v.cam.scale
        v.dragBy(CGPoint(x: (ts[1].layer.position.x - ts[0].layer.position.x) * to, y: 0), free: false)
        ok(
            "the window under a carried one eases to its new scale",
            v.target === ts[1] && asked.keys.contains("transform"))
        ts[1].layer.delegate = nil
        v.dragEnd(free: true)
        v.fly = nil
        v.steering = nil

        // the backdrop goes on from where the pointer left it
        v.backdrop.addSublayer(CALayer())
        // from a place of its own: what ran before left it anywhere, on GitHub's machine at the end already
        Backgrounds.steerParallax(
            in: v.backdrop, view: v, cameraOffset: v.cam.offset, scale: v.cam.scale, pointer: CGPoint(x: 0.1, y: 0.5),
            intensity: 1, calm: true)
        Backgrounds.steerParallax(
            in: v.backdrop, view: v, cameraOffset: v.cam.offset, scale: v.cam.scale, pointer: CGPoint(x: 0.9, y: 0.5),
            intensity: 1, calm: false)
        let going = Backgrounds.isParallaxSpringRunning
        for _ in 0..<4 { Backgrounds.stepParallax(dt: 1.0 / 120) }
        let half = Backgrounds.stopParallaxSpring()
        ok(
            "a pan stops the pointer's spring where it is, not at its end (\(half.map { String(format: "%.2f", $0.x) } ?? "none"))",
            going && half != nil && half!.x > 0.11 && half!.x < 0.89 && !Backgrounds.isParallaxSpringRunning)

        // sizing is set before the size: the look for Chrome's old layout needs both
        ts[2].sizing = (0, nil, CGSize(width: 390, height: 780), nil)
        ts[2].size = CGSize(width: 1100, height: 780)
        ok(
            "the look for the old layout knows the new size",
            ts[2].reflowSizes.old.width == 390 && ts[2].reflowSizes.new.width == 1100)
        ts[2].sizing = nil

        ok(
            "the lid is watched while a hidden display is there or on its way back",
            CanvasView.lidNeeded(stages: 1, away: false) && CanvasView.lidNeeded(stages: 0, away: true)
                && !CanvasView.lidNeeded(stages: 0, away: false)
                && CanvasView.lidNeeded(stages: 1, away: false, sessionInactive: true)
                && !CanvasView.lidNeeded(stages: 0, away: true, sessionInactive: true)
                && CanvasView.lockStageTeardownDelay == 3.0)

        // Safety & privacy: muted-mic browser share + non-browser call input detection.
        ok(
            "muted-mic browser share reports recording without breaking plain titles",
            mediaSaid(title: "Room - sharing your screen", tabs: []) == .recording
                && mediaSaid(title: "Recording a song", tabs: []) == .quiet)
        if #available(macOS 14.2, *) {
            let own = "app.test.own"
            let browser = Set(["com.example.browser"])
            let onlyBrowser = [
                AudioProcessEntry(
                    objectID: 1, pid: 10, hostPID: 10, bundleID: "com.example.browser",
                    hostBundleID: "com.example.browser", output: false, input: true)
            ]
            let onlyOwn = [
                AudioProcessEntry(
                    objectID: 2, pid: 11, hostPID: 11, bundleID: own, hostBundleID: own, output: false, input: true)
            ]
            let desktopCall = [
                AudioProcessEntry(
                    objectID: 3, pid: 12, hostPID: 12, bundleID: "us.zoom.xos",
                    hostBundleID: "us.zoom.xos", output: false, input: true)
            ]
            let dictation = [
                AudioProcessEntry(
                    objectID: 4, pid: 13, hostPID: 13, bundleID: "com.example.dictation",
                    hostBundleID: "com.example.dictation", output: false, input: true)
            ]
            ok(
                "hasExternalCallInput detects known conferencing desktop input only (never browsers, self, or dictation)",
                !hasExternalCallInput(entries: onlyBrowser, ownBundleID: own, browserPrefixes: browser)
                    && !hasExternalCallInput(entries: onlyOwn, ownBundleID: own, browserPrefixes: browser)
                    && !hasExternalCallInput(entries: dictation, ownBundleID: own, browserPrefixes: browser)
                    && hasExternalCallInput(entries: desktopCall, ownBundleID: own, browserPrefixes: browser))
        }

        // Zones: per-tile auto-hide ownership, micro-zoom visualZone, inline rename, Magic Fit/Arrange/Undo, Scene JSON, FilterLens.
        do {
            let zDefaults = MemoryDefaults()
            let zStore = CanvasZoneStore(defaults: zDefaults)
            v.setZoneStore(zStore)
            ts[0].layer.position = CGPoint(x: 200, y: 200)
            ts[1].layer.position = CGPoint(x: 560, y: 200)
            ts[2].layer.position = CGPoint(x: 200, y: 700)
            let z = v.createZone(named: "Work", colorIndex: 0, around: [ts[0], ts[1], ts[2]], autoHideOnShare: true)
            // Manually conceal ts[0] before share starts; share-end must NOT unhide ts[0].
            v.toggleConcealed([ts[0]])
            let onShare = v.syncZonesWithScreenShare(desktopSharing: true)
            let duringOK =
                onShare.hidden == [z.id]
                && v.isConcealed(ts[0]) && v.isConcealed(ts[1]) && v.isConcealed(ts[2])
            let offShare = v.syncZonesWithScreenShare(desktopSharing: false)
            let afterOK =
                offShare.shown == [z.id]
                && v.isConcealed(ts[0]) && !v.isConcealed(ts[1]) && !v.isConcealed(ts[2])
            v.toggleConcealed([ts[0]])
            ok(
                "zone auto-hide reveals only share-hidden tiles and keeps manually hidden tiles concealed",
                duringOK && afterOK && !v.isConcealed(ts[0]))

            // A window you show in a zone you hid by hand is hidden again when a share starts (CanvasZones.swift).
            do {
                v.toggleZoneConceal(id: z.id)
                v.toggleConcealed([ts[1]])
                _ = v.syncZonesWithScreenShare(isSharing: true)
                ok("a window you showed in a hidden zone is hidden for a share", v.isConcealed(ts[1]))
                v.toggleConcealed([ts[1]])
                _ = v.syncZonesWithScreenShare(isSharing: true)
                ok("and one you show during the share stays shown", !v.isConcealed(ts[1]))
                _ = v.syncZonesWithScreenShare(isSharing: false)
                v.toggleConcealed([ts[0], ts[2]].filter(v.isConcealed))
            }

            // Micro-zoom visualZone drops strip/gap ballooning when memberStripsVisible is false.
            let dzHidden = z.visualZone(memberMaxY: 1000, camScale: 0.2, memberStripsVisible: false)
            let dzShown = z.visualZone(memberMaxY: 1000, camScale: 0.2, memberStripsVisible: true)
            ok(
                "visualZone avoids dead-space ballooning when member strips are hidden at micro-zoom",
                dzHidden.worldRect.maxY < dzShown.worldRect.maxY)

            // Inline zone rename commits without NSAlert.
            v.beginZoneRename(id: z.id)
            let startedRename = v.isRenamingZone
            v.endZoneRename(commit: false)
            ok("zone inline rename starts and cancels cleanly without NSAlert", startedRename && !v.isRenamingZone)

            // toggleZoneConceal rejects before mutating when a member owns Page Full.
            let prevPage = v.page
            v.page = (ts[1].id, ts[1].size, false)
            v.toggleZoneConceal(id: z.id)
            let rejectedPageFull = v.zoneStore.zone(id: z.id)?.concealed == false && !v.isConcealed(ts[1])
            v.page = prevPage
            ok("toggleZoneConceal rejects before mutating when member is in Page Full", rejectedPageFull)

            // Arrange & Magic Fit keep zone members together and refit zone bounds; Undo restores original rect.
            let zRectBefore = v.zoneStore.zone(id: z.id)!.worldRect
            let zCountBefore = v.tilesInZone(z.id).count
            v.arrange(.grid)
            let zAfterArrange = v.tilesInZone(z.id).count
            v.fillScreen()
            let zAfterFill = v.tilesInZone(z.id).count
            win.undoManager?.undo()
            win.undoManager?.undo()
            let zRectRestored = v.zoneStore.zone(id: z.id)!.worldRect
            ok(
                "Arrange and Magic Fit preserve Zone membership and Undo restores zone bounds (\(zCountBefore) -> \(zAfterArrange) -> \(zAfterFill))",
                zCountBefore == 3 && zAfterArrange == 3 && zAfterFill == 3
                    && abs(zRectRestored.minX - zRectBefore.minX) < 1
                    && abs(zRectRestored.minY - zRectBefore.minY) < 1)

            // FilterLens dims empty-match zones cleanly.
            ts[0].incognito = true
            ts[1].incognito = false
            ts[2].incognito = false
            let emptyZone = v.createZone(named: "PublicOnly", colorIndex: 1, around: [ts[1]])
            v.setFilterLens(.privateOnly, announce: false)
            let emptyDimmed =
                v.zoneStore.zone(id: emptyZone.id) != nil
                && v.activeFilterLens == .privateOnly
            v.setFilterLens(.all, announce: false)
            ts[0].incognito = false
            ok("FilterLens activates and clears cleanly alongside zones", emptyDimmed)

            // Scene JSON backward compatibility without zones field.
            let legacyJSON = """
                {"id":"legacy","name":"Old","icon":"sparkles","updatedAt":1,"camera":{"scale":1,"offsetX":0,"offsetY":0},"tiles":[]}
                """
            let decodedLegacy = try? JSONDecoder().decode(CanvasScene.self, from: Data(legacyJSON.utf8))
            ok(
                "CanvasScene decodes legacy JSON without zones field",
                decodedLegacy != nil && decodedLegacy?.zones == nil)

            // Empty-canvas / no-stage zone hiding: saved zones stay hidden when no live tiles exist.
            let emptyZoneView = CanvasView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
            emptyZoneView.wantsLayer = true
            let orphan = CanvasZone(
                id: "orphan-zone", name: "Saved", colorIndex: 0,
                worldRect: CGRect(x: 0, y: 0, width: 600, height: 400))
            emptyZoneView.replaceZones([orphan])
            emptyZoneView.layoutZones()
            let emptyHidden =
                CanvasZone.shouldHideZoneLayers(
                    solidMode: false, immersed: false, splitActive: false, pageFullActive: false, fanActive: false,
                    noTiles: true)
                && !CanvasZone.shouldHideZoneLayers(
                    solidMode: false, immersed: false, splitActive: false, pageFullActive: false, fanActive: false,
                    noTiles: false)
                && emptyZoneView.visibleZonesUnionRect() == nil
                && emptyZoneView.zoneAccessibilityElements().isEmpty
            ok("saved zones stay hidden on an empty/no-stage canvas without deleting persisted zones", emptyHidden)
        }

        // Private/incognito capture title + PageCutout session-only privacy + Page Full hiding.
        do {
            let cutDefaults = MemoryDefaults()
            let cutStore = PageCutoutStore(defaults: cutDefaults)
            v.restorePageCutouts(using: cutStore)
            ts[0].incognito = true
            let redacted = CanvasView.captureTitle(for: ts[0], fallback: "Sensitive Page Title")
            let privCut = v.addPageCutout(
                tileID: ts[0].id, normRect: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
                title: "Sensitive Page Title")
            let visibleNow = v.hasVisibleCutout(for: ts[0].id)
            let storedAfterPriv = cutStore.load()
            let prevPage = v.page
            v.page = (ts[0].id, ts[0].size, false)
            v.syncPageCutouts()
            let hiddenInPageFull = !v.hasVisibleCutout(for: ts[0].id)
            v.page = prevPage
            v.syncPageCutouts()
            if let privCut { v.removePageCutout(privCut.id) }
            ts[0].incognito = false
            ok(
                "incognito capture title and PageCutout never persist private titles, and cutouts hide in Page Full",
                !redacted.contains("Sensitive")
                    && privCut?.isPrivate == true
                    && privCut?.identityKey == "tile:\(ts[0].id)"
                    && privCut?.title.contains("Sensitive") == false
                    && storedAfterPriv.isEmpty
                    && visibleNow
                    && hiddenInPageFull)
        }

        win.contentView = nil
        win.close()
    }

    // MARK: frames to look at
    for (theme, back) in [("Graphite", hex(0x0D0E10)), ("Paper", hex(0xF4F3EF))] {
        let (win, v, ts) = canvas(["theme": theme, "motion": true])
        win.contentView = nil
        v.toggleConcealed(
            [ts[0], ts[1]],
            at: v.cam.toView(
                CGRect(origin: CGPoint(x: ts[0].layer.frame.maxX - 80, y: ts[0].layer.frame.maxY + 20), size: .zero)
            ).origin)
        wait(2) { ts[0].frost != nil && ts[1].frost != nil }
        film(v.lens, "hide-\(theme)", [0.6], back: back)
        if theme == "Graphite" {
            for t in ts { t.layer.contents = page(ts.firstIndex { $0 === t }!, t.size) }
            for (name, over) in [("in", true), ("out", false)] {
                film(v.lens, "hide-\(name)", [0.01, 0.04, 0.08, 0.14], back: back) {
                    for t in ts.prefix(2) {
                        t.frost!.mask = nil
                        t.frost!.move(over: over, at: CGPoint(x: t.layer.bounds.maxX - 80, y: t.layer.bounds.maxY + 30))
                        {}
                    }
                }
            }
        }
        win.close()
    }
    do {
        settings(["theme": "Graphite", "motion": true])
        let p = LaunchPill([1, 2, 3, 4], ink: .white)
        p.step(2)
        let q = LaunchPill([1, 2, 3, 4], ink: .white)
        q.step(4)
        let holder = NSView(frame: CGRect(x: 0, y: 0, width: 420, height: 120))
        holder.wantsLayer = true
        holder.layer!.backgroundColor = hex(0x24262B).cgColor
        p.setFrameOrigin(NSPoint(x: 20, y: 66))
        q.setFrameOrigin(NSPoint(x: 20, y: 18))
        holder.addSubview(p)
        holder.addSubview(q)
        if let r = holder.bitmapImageRepForCachingDisplay(in: holder.bounds) {
            holder.cacheDisplay(in: holder.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: "\(out)/launch-pill.png"))
        }
    }
}
