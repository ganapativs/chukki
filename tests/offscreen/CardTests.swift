// The card of the playing bar, off the screen: real mouse events through a window that is never shown.
// tests/offscreen.sh builds and runs it; it is never part of the app.
import AppKit

func renderCard() {
    let dir = ProcessInfo.processInfo.environment["STACK_OUT"]!
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "card", s) }
    UserDefaults.standard.setVolatileDomain(
        ["theme": ProcessInfo.processInfo.environment["CARD_THEME"] ?? "Graphite"], forName: UserDefaults.argumentDomain
    )
    _ = NSApplication.shared
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    v.ink = Settings.shared.theme.ink
    let win = NSWindow(contentRect: v.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    win.contentView = v
    let bar0 = NSView(frame: CGRect(x: 600, y: 16, width: 528, height: 36))
    v.addSubview(bar0)
    v.toolbar = bar0
    for i in 1...3 {
        let t = v.add(
            id: CGWindowID(i), window: nil2(), size: CGSize(width: 1200, height: 800),
            centre: CGPoint(x: CGFloat(i) * 1300, y: 0), appearing: false)
        t.staged = true
        t.media = .audio
        t.soundAt = Double(i)
        t.songSlider = AXUIElementCreateApplication(getpid())
        t.song = Song(
            title: i == 3
                ? "JD Vance: \"Every time I talk to the president about this"
                : i == 1 ? "Malang (Title Track) [From Malang]" : "Sapta Sagaradaache Ello - Title Track",
            by: i == 3 ? "Aaron Rupar" : i == 1 ? "Ved Sharma, Kunaal Vermaa" : "Charan Raj, Dhananjay Ranjan",
            cover: CGRect(x: 0, y: 0, width: 0.1, height: 0.1))
        t.art = picture(i)
        t.artOf = t.song?.title
        v.songSpots["\(i)"] = SongSpot(at: 47, of: 256, read: CACurrentMediaTime())
    }
    v.layoutPlay()
    let b = v.playBar!
    b.alphaValue = 1
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    func rest() { for _ in 0..<400 where b.moving { b.step(1.0 / 120) } }
    /// Until the card is open (1) or closed (0). At most 5 s: a busy Mac runs the card's short delay late.
    func wait(part: CGFloat) {
        let end = CACurrentMediaTime() + 5
        repeat {
            spin(0.02)
            rest()
        } while b.part != part && CACurrentMediaTime() < end
    }
    func ev(_ k: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(
            with: k, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    b.mouseEntered(with: ev(.mouseMoved, .zero))
    wait(part: 1)
    ok("open, \(b.rows.count) more, part \(b.part), frame \(b.frame)", b.part == 1 && b.rows.count == 2)
    // Core Animation's own drawing of the view; the glass has none off the screen, so a plain ground
    func shot(_ n: String) {
        let z = b.frame
        let k: CGFloat = 3
        let c = CGContext(
            data: nil, width: Int((z.width + 24) * k), height: Int((z.height + 24) * k), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(Tokens.solid(light: Settings.shared.theme.light).cgColor)
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.scaleBy(x: k, y: k)
        c.translateBy(x: 12, y: 12)
        b.layoutSubtreeIfNeeded()
        b.displayIfNeeded()
        CATransaction.flush()
        b.eq.mini.superlayer!.render(in: c)
        for k in b.keys + b.rows.flatMap(\.keys) where !k.isHidden && k.alphaValue > 0 {  // an image cell draws itself
            let f = k.superview!.convert(k.frame, to: b)
            if let i = k.image?.withSymbolConfiguration(
                .init(pointSize: k.symbolConfiguration.map { _ in f.width > 32 ? 20 : 13 } ?? 13, weight: .semibold))
            {
                let g = NSGraphicsContext(cgContext: c, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = g
                let i = i.tinted(v.ink)
                i.draw(
                    in: CGRect(
                        x: f.midX - i.size.width / 2, y: f.midY - i.size.height / 2, width: i.size.width,
                        height: i.size.height), from: .zero, operation: .sourceOver, fraction: 0.6 * k.alphaValue)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        let u = URL(fileURLWithPath: dir + "/\(n).png")
        let d = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, nil)
        CGImageDestinationFinalize(d)
    }
    func press(_ p: CGPoint) {
        let w = v.convert(p, to: nil)
        let h = v.hitTest(p)
        h?.mouseDown(with: ev(.leftMouseDown, w))
        h?.mouseUp(with: ev(.leftMouseUp, w))
    }
    func body(_ x: NSView) -> CGPoint { x.convert(CGPoint(x: 130, y: x.bounds.midY), to: v) }
    func names() -> [String] { [b.track.key] + b.rows.map(\.track.key).sorted() }
    shot("1-open")
    // a click on a row opens it where it stands; the height stays, nothing jumps
    let first = b.track.key
    let row = b.rows.first!
    let want = row.track.key
    let high = b.frame.height
    let foot = row.frame.minY
    press(body(row))
    ok(
        "a click on a row makes it the open one: \(b.track.key), \(b.rows.map(\.track.key)) are rows",
        b.track.key == want && b.rows.contains { $0.track.key == first })
    ok(
        "nothing jumps at the click: its place \(b.songLine), height \(b.frame.height) was \(high), e \(b.e)",
        abs(b.frame.height - high) < 0.01 && b.e == 0)
    var tops: [CGFloat] = []
    var es: [CGFloat] = []
    var n = 0
    let t0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)  // our own work, not the time a busy Mac gives to others
    while b.moving, n < 400 {
        b.step(1.0 / 120)
        tops.append(b.frame.height)
        es.append(b.e)
        n += 1
    }
    let cost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - t0) / Double(n) / 1e6
    ok("a frame of the change costs \(String(format: "%.2f", cost)) ms here, under 2", cost < 2)
    ok(
        "the card keeps its height while two change places: \(tops.min() ?? 0) to \(tops.max() ?? 0), \(n) frames",
        (tops.max() ?? 0) - (tops.min() ?? 0) < 1 && n < 120)
    ok("it only grows, no bounce", zip(es, es.dropFirst()).allSatisfy { $0 <= $1 + 0.0001 } && b.e == 1)
    shot("3-switched")
    ok(
        "it opens where it stood: its top was \(foot + 46), is \(b.songLine.minY - PlayBar.parts(1, 0).card.minY + 124)",
        abs(foot + 46 - (b.songLine.minY - PlayBar.parts(1, 0).card.minY + 124)) < 0.6)
    // in the middle of one change the next
    let other = b.rows.first { $0.track.key == first }!
    press(body(other))
    for _ in 0..<8 { b.step(1.0 / 120) }
    shot("2-between")
    let mid = b.e
    let back = b.rows.first { $0.track.key == want }!
    let backE = back.e
    press(body(back))
    ok(
        "a click in the middle of a change goes on from what is on the screen: e \(b.e) was \(backE), the other \(b.rows.first { $0.track.key == first }?.e ?? -1) was \(mid)",
        abs(b.e - backE) < 0.001 && abs((b.rows.first { $0.track.key == first }?.e ?? -1) - mid) < 0.001)
    rest()
    // the open one closes and opens
    let full = b.frame.height
    let p = b.convert(CGPoint(x: 130, y: b.songLine.midY + 28), to: v)
    press(p)
    rest()
    ok(
        "a click on the open one makes it a row: height \(full) to \(b.frame.height), three rows of 46",
        b.e == 0 && abs(b.frame.height - 138) < 0.6)
    shot("4-all-rows")
    press(b.convert(CGPoint(x: 130, y: b.songLine.minY - PlayBar.parts(1, 0).card.minY + 23), to: v))
    rest()
    ok("and again: it opens, height \(b.frame.height)", b.e == 1 && b.frame.height == full)
    // what you opened stays the bar's when the card closes and opens
    b.mouseExited(with: ev(.mouseMoved, .zero))
    wait(part: 0)
    v.layoutPlay()
    ok(
        "the card closed (part \(b.part)), the bar keeps the one you opened: \(b.track.key)",
        b.part == 0 && b.track.key == want)
    shot("5-small")
    b.mouseEntered(with: ev(.mouseMoved, .zero))
    wait(part: 1)
    ok("open again, \(b.rows.count) more", b.part == 1 && b.rows.count == 2 && b.track.key == want)
    // one that stops leaves, the open one stays
    v.tiles[CGWindowID(Int(first)!)]!.media = .quiet
    v.layoutPlay()
    rest()
    ok(
        "one stops: \(b.rows.count) row is left, height \(b.frame.height)",
        b.rows.count == 1 && abs(b.frame.height - 170) < 0.6)
    let r = b.songLine
    func at(_ f: CGFloat) -> CGPoint { b.convert(CGPoint(x: r.minX + r.width * f, y: r.midY), to: nil) }
    looks(dir, v.ink)
    let hit = v.hitTest(at(0.2))
    print(
        "hit", hit.map { "\(type(of: $0))" } ?? "none", "spot",
        v.songSpots[b.track.key]?.part(CACurrentMediaTime()) ?? -1)
    hit?.mouseDown(with: ev(.leftMouseDown, at(0.2)))
    // a window that is never shown gets no events from sendEvent; what AppKit does with one: the view hitTest
    // names gets all of it
    for i in 1...10 { hit?.mouseDragged(with: ev(.leftMouseDragged, at(0.2 + 0.05 * CGFloat(i)))) }
    ok("under the hand the line follows: \(b.eq.progress() ?? -1)", abs((b.eq.progress() ?? -1) - 0.7) < 0.01)
    hit?.mouseUp(with: ev(.leftMouseUp, at(0.7)))
    let now = v.songSpots[b.track.key]?.part(CACurrentMediaTime()) ?? -1
    ok("a drag on the line goes to 70%: \(now)", abs(now - 0.7) < 0.02)
    spin(1.5)
    print("after the player refused", v.songSpots[b.track.key]?.part(CACurrentMediaTime()) ?? -1)

    // Regression checks for chrome & overlay polish fixes.
    // 1. PlayBar in Top mode does not reserve bounds.midX + 120 on compact windows.
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "toolbarPlace": "Top"], forName: UserDefaults.argumentDomain)
    HotSettings.shared.refresh()
    let compact = CanvasView(frame: CGRect(x: 0, y: 0, width: 900, height: 640))
    compact.wantsLayer = true
    compact.ink = Settings.shared.theme.ink
    let topBar = NSView(frame: CGRect(x: 319, y: 590, width: 262, height: 34))
    compact.addSubview(topBar)
    compact.toolbar = topBar
    let ct = compact.add(
        id: 77, window: nil2(), size: CGSize(width: 1000, height: 700), centre: .zero, appearing: false)
    ct.staged = true
    ct.media = .audio
    ct.song = Song(title: "Compact Track Title", by: "Artist", cover: nil)
    compact.layoutPlay()
    let pbCompact = compact.playBar!
    pbCompact.place()
    ok(
        "PlayBar keeps track words visible on compact Top-mode canvas",
        pbCompact.wordsWant >= 48)

    // 2. openerY checks vertical overlap so Top Command Pill never lifts a bottom stack handle.
    let bottomCard = CGRect(x: 320, y: 20, width: 260, height: 180)
    ok(
        "openerY leaves bottom handle on card bottom edge when toolbar is at top",
        compact.openerY(bottomCard, 48) == bottomCard.minY)
    let topCard = CGRect(x: 320, y: 20, width: 260, height: 180)
    let savedTopFrame = topBar.frame
    topBar.frame = CGRect(x: 319, y: 16, width: 262, height: 34)
    ok(
        "openerY shifts handle when overlapping bottom toolbar vertically",
        compact.openerY(topCard, 48) != topCard.minY)
    topBar.frame = savedTopFrame

    // 3. stripCaptureVisibility prevents narrow-tile recBadge overlap with leftUsed chrome.
    let narrowBadge = CanvasView.stripCaptureVisibility(
        focusedMode: false, recordingThisTile: true, concealed: false, waking: false,
        placeholder: false, stripWidth: 120, half: false, leftUsed: 53, badgeWidth: 56)
    let wideBadge = CanvasView.stripCaptureVisibility(
        focusedMode: false, recordingThisTile: true, concealed: false, waking: false,
        placeholder: false, stripWidth: 160, half: false, leftUsed: 53, badgeWidth: 56)
    ok(
        "stripCaptureVisibility gates recBadge on leftUsed clearance",
        !narrowBadge.badge && wideBadge.badge)

    // 4. CloseConfirm focus wrap order matches left-to-right layout and stackedFooter reserves 30 pt.
    let c1 = CloseTargetSummary(
        id: 1, displayName: "One", browserName: "Chrome", bundleID: nil, isWebApp: false,
        incognito: false, concealed: false, tabCount: .exact(4), appIcon: nil)
    let model = CloseConfirmModel(targets: [c1], confirmEnabled: true)
    let cc = CloseConfirmController(canvas: compact, model: model, targets: [ct])
    cc.moveFocus(1)
    let afterRight = cc.focused
    cc.moveFocus(1)
    let afterWrap = cc.focused
    ok(
        "CloseConfirm Right Arrow moves cancel -> confirm -> dontAsk",
        afterRight == .confirm && afterWrap == .dontAsk)

    // 5. CaptureRecordingPill gives room for 100:00+ and CaptureCardOverlay styles rememberCheck with theme ink.
    let recPill = CaptureRecordingPill(light: true) { 6125 }
    ok(
        "CaptureRecordingPill accommodates 6-char timer without clipping",
        recPill.frame.width >= 232)
    recPill.stopTimer()
    let art = CaptureArtifact(
        kind: .screenshot, filename: "test.png", title: "Test", pixelSize: CGSize(width: 400, height: 300),
        duration: 0, thumbnail: nil, fileURL: URL(fileURLWithPath: "/tmp/nonexistent.png"), isTemporary: true,
        bytes: 1024, copiedToClipboard: false)
    let capCard = CaptureCardOverlay(artifact: art, needsFolderChoice: true, light: true)
    let checkButtons = capCard.descendants.compactMap { $0 as? NSButton }.filter {
        $0.title == Copy.Capture.rememberFolder
    }
    let hasInkAttr = checkButtons.first?.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) != nil
    ok("CaptureCardOverlay rememberCheck uses explicit attributedTitle ink", hasInkAttr)

    // 6. MiniPlayer pipWide is separate from miniWide, and top-right large MiniPlayer clears Top toolbar.
    let savedMini = UserDefaults.standard.object(forKey: "miniWide")
    let savedPip = UserDefaults.standard.object(forKey: "pipWide")
    let savedCorner = UserDefaults.standard.object(forKey: "miniCorner")
    defer {
        if let savedMini {
            UserDefaults.standard.set(savedMini, forKey: "miniWide")
        } else {
            UserDefaults.standard.removeObject(forKey: "miniWide")
        }
        if let savedPip {
            UserDefaults.standard.set(savedPip, forKey: "pipWide")
        } else {
            UserDefaults.standard.removeObject(forKey: "pipWide")
        }
        if let savedCorner {
            UserDefaults.standard.set(savedCorner, forKey: "miniCorner")
        } else {
            UserDefaults.standard.removeObject(forKey: "miniCorner")
        }
    }
    compact.miniWide = 400
    compact.pipWide = 200
    ok("MiniPlayer pipWide does not corrupt miniWide", compact.miniWide == 400 && compact.pipWide == 200)
    UserDefaults.standard.set(3, forKey: "miniCorner")
    compact.miniWide = 560
    let mp = MiniPlayer(ct, compact)
    let mpFrame = compact.miniFrame(mp)
    let clearsTopBar =
        !(mpFrame.minX < topBar.frame.maxX + 8 && mpFrame.maxX > topBar.frame.minX - 8
        && mpFrame.maxY > topBar.frame.minY && mpFrame.minY < topBar.frame.maxY)
    ok("Large top-right MiniPlayer clears Top Command Pill", clearsTopBar)
    ok(
        "MiniPlayer corner resize brackets stay white in Paper theme",
        {
            mp.restyle(Theme.all.first { $0.name == "Paper" }!)
            return mp.cornerCues.first?.strokeColor.map {
                NSColor(cgColor: $0)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
            } ?? 0 > 0.9
        }())

    // 7. Toast.pill assigns Return only to primary action button.
    let multiPill = compact.pill("Msg", actions: [("First", {}), ("Second", {})], enter: true)
    let pillButtons = multiPill.descendants.compactMap { $0 as? Press }
    ok(
        "Toast.pill assigns Return keyEquivalent only to primary button",
        pillButtons.count >= 2 && pillButtons[0].keyEquivalent == "\r" && pillButtons[1].keyEquivalent.isEmpty)

    // 8. Chrome.plate(for:) isolates hover plates per CanvasView instance.
    ok("Chrome.plate(for:) returns distinct layers per canvas", Chrome.plate(for: v) !== Chrome.plate(for: compact))
}

extension NSImage {
    func tinted(_ c: NSColor) -> NSImage {
        let o = NSImage(size: size)
        o.lockFocus()
        draw(in: CGRect(origin: .zero, size: size))
        c.set()
        CGRect(origin: .zero, size: size).fill(using: .sourceAtop)
        o.unlockFocus()
        return o
    }
}
/// All looks in one picture, three moments of each, and what a frame of each costs.
func looks(_ dir: String, _ ink: NSColor) {
    let k: CGFloat = 3
    let W = Equalizer.width
    let H = Equalizer.height
    let c = CGContext(
        data: nil, width: Int((3 * (W + 24) + 24) * k), height: Int((CGFloat(Look.allCases.count) * (H + 20) + 20) * k),
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(Tokens.solid(light: Settings.shared.theme.light).cgColor)
    c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
    c.scaleBy(x: k, y: k)
    for (i, l) in Look.allCases.enumerated() {
        for m in 0..<3 {
            let e = Equalizer(nil, CALayer(), ink: ink)
            e.sample(
                l, .bars,
                [
                    NSColor(srgbRed: 0.35, green: 0.75, blue: 1, alpha: 1),
                    NSColor(srgbRed: 0.6, green: 0.6, blue: 1, alpha: 1),
                    NSColor(srgbRed: 1, green: 0.55, blue: 0.75, alpha: 1),
                ])
            e.progress = { m == 1 ? 0.45 : nil }
            e.lay(1, CGSize(width: 321, height: 124), .zero)
            e.stand(CGRect(x: 0, y: 0, width: W, height: H), live: 1, 1)
            e.play(true)
            let t0 = CACurrentMediaTime()
            for _ in 0..<(60 + m * 37) { e.move(1.0 / 120, new: false) }
            e.tell()
            if m == 2 { print("card look", l.rawValue, Int((CACurrentMediaTime() - t0) / 134 * 1e6), "us a frame") }
            c.saveGState()
            c.translateBy(x: 24 + CGFloat(m) * (W + 24), y: CGFloat(Look.allCases.count - 1 - i) * (H + 20) + 20)
            e.card.render(in: c)
            c.restoreGState()
        }
    }
    let d = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: dir + "/looks.png") as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil)
    CGImageDestinationFinalize(d)
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "eqLook": "Strings"], forName: UserDefaults.argumentDomain)
    print(
        Settings.shared.string("eqLook") == "Mirror" ? "PASS" : "FAIL",
        "card a removed look kept in the settings gives the standard one:", Settings.shared.string("eqLook"))
}

/// A cover that shows when it is cut: a frame along its edge and a cross from corner to corner.
func picture(_ i: Int) -> CGImage {
    let c = CGContext(
        data: nil, width: 136, height: 136, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(NSColor(hue: CGFloat(i) * 0.31, saturation: 0.7, brightness: 0.7, alpha: 1).cgColor)
    c.fill(CGRect(x: 0, y: 0, width: 136, height: 136))
    c.setStrokeColor(CGColor(gray: 1, alpha: 1))
    c.setLineWidth(8)
    c.stroke(CGRect(x: 4, y: 4, width: 128, height: 128))
    c.move(to: .zero)
    c.addLine(to: CGPoint(x: 136, y: 136))
    c.move(to: CGPoint(x: 0, y: 136))
    c.addLine(to: CGPoint(x: 136, y: 0))
    c.strokePath()
    return c.makeImage()!
}
