// The Finish of a theme that shows a picture (Backgrounds.glass): Sharp, Clear, Frosted.
import AppKit

func renderGlass() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "glass:", s) }
    let dir = ProcessInfo.processInfo.environment["STACK_OUT"]!
    let std = UserDefaults.standard
    std.setVolatileDomain([:], forName: UserDefaults.argumentDomain)  // it would win over the suite
    let suite = "chukki.glass"
    defer {
        UserDefaults().removePersistentDomain(forName: suite)
        std.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
        try? FileManager.default.removeItem(at: Backgrounds.deskFile)
    }

    // The Glass theme of before
    for (had, want) in [("", "Dots"), ("Lines", "Lines")] {
        UserDefaults().removePersistentDomain(forName: suite)
        let d = UserDefaults(suiteName: suite)!
        d.set("Glass", forKey: "theme")
        d.set(had, forKey: "gridStyle")
        let s = Settings(d)
        ok(
            "the Glass theme is Desktop, Frosted, with its grid (\(want))",
            s.theme.isDesktop && s.finish == .frosted && s.gridStyle.rawValue == want)
    }
    UserDefaults().removePersistentDomain(forName: suite)
    let s = Settings(UserDefaults(suiteName: suite)!)
    ok(
        "a new start is Sharp; a finish in any case; garbage refused",
        s.finish == .sharp && s.set(.theme, "glass") && s.theme.isDesktop && s.set(.finish, "clear")
            && s.finish == .clear && !s.set(.finish, "milky") && s.finish == .clear)
    ok(
        "a drawn theme has no finish, and the one you chose is there again with a picture",
        s.set(.theme, "Graphite") && s.finish == .sharp && s.set(.theme, "Desktop") && s.finish == .clear)
    ok(
        "themes with a finish",
        Theme.all.filter(\.supportsFinish).map(\.name) == ["Desktop"])

    ok(
        "strength 50 is the finish as meant, 100 twice that, 0 nearly clear; garbage refused",
        s.glassBlur == 12 && s.set(.finish, "Frosted") && s.glassBlur == 48 && s.set(.glassStrength, "100")
            && s.glassBlur == 96 && s.set(.glassStrength, "0") && s.glassBlur == 1 && !s.set(.glassStrength, "140")
            && !s.set(.glassTint, "-5") && s.glassTint == 0 && s.set(.glassTint, "50") && s.glassTint == 0.5)

    // Real glass: only where something lies behind the window that you may see
    func through(
        desktop: Bool = true, _ f: Finish = .frosted, wanted: Bool = true, solid: Bool = false, full: Bool = false,
        stage: Bool = true
    ) -> Bool { seesThrough(desktop: desktop, finish: f, wanted: wanted, solid: solid, full: full, stage: stage) }
    ok(
        "see-through in a window; its picture on a photo, Sharp, switched off, Reduce Transparency, full screen, no hidden display",
        through() && through(.clear) && !through(desktop: false) && !through(.sharp) && !through(wanted: false)
            && !through(solid: true) && !through(full: true) && !through(stage: false))
    ok("macOS still has the blur behind a window", Backgrounds.setBlur != nil)

    // Pictures: text on each is readable, whatever they are
    func desktop(w: Int = 1728, h: Int = 1116, _ draw: (CGContext) -> Void) {
        let c = Backgrounds.context(w, h)!
        draw(c)
        try! FileManager.default.createDirectory(
            at: Backgrounds.deskFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .jpeg, properties: [:])!
            .write(to: Backgrounds.deskFile)
    }
    /// The contrast of a window's number on its key cap, the weakest text there is, on the worst pixel but a hundredth,
    /// read from the finished picture.
    func worst(_ img: CGImage, _ ink: NSColor) -> CGFloat {
        let c = Backgrounds.context(img.width, img.height)!
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let px = c.data!.assumingMemoryBound(to: UInt8.self)
        var all: [CGFloat] = []
        for y in stride(from: 2, to: img.height, by: 9) {
            for x in stride(from: 2, to: img.width, by: 9) {
                let p = px + y * c.bytesPerRow + x * 4
                let on = NSColor(
                    srgbRed: CGFloat(p[0]) / 255, green: CGFloat(p[1]) / 255, blue: CGFloat(p[2]) / 255, alpha: 1)
                all.append(contrast(ink, Tokens.inkPrimary, on: mix(ink, over: on, Tokens.keyCapFill)))
            }
        }
        return all.sorted()[all.count / 50]
    }
    let size = CGSize(width: 1728, height: 1116)
    let grey = { (w: CGFloat) in
        { (c: CGContext) in
            c.setFillColor(gray: w, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        }
    }
    let half = { (c: CGContext) in
        grey(0)(c)
        c.setFillColor(red: 1, green: 0.8, blue: 0.2, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 800, height: 1116))
    }
    let looks: [(String, (CGContext) -> Void)] = [
        ("black", grey(0)), ("mid grey", grey(0.49)), ("light grey", grey(0.55)), ("white", grey(1)),
        ("half yellow", half),
    ]
    for f in [Finish.clear, .frosted] {
        for (name, draw) in looks {
            desktop(draw)
            let img = Backgrounds.backdrop(.desktop(light: false), size: size, finish: f, blur: f == .clear ? 12 : 48)
            let light = img.map { CustomWallStore.analyzePolarity($0).light } ?? false
            let c = img.map { worst($0, Theme.desktop(light: light).ink) } ?? 0
            ok(
                "\(f.rawValue) desktop, \(name): \(light ? "dark" : "white") text at \(String(format: "%.2f", c)):1",
                c >= 4.4 && img!.width == 864 && img!.height == 558)
        }
        // one colour stays one colour to the edge, whatever the picture's size
        for (w, h) in [(1728, 1116), (3456, 2234), (2559, 1441)] {
            desktop(w: w, h: h, grey(0.3))
            let img = Backgrounds.backdrop(.desktop(light: false), size: size, finish: f, blur: f == .clear ? 12 : 48)!
            let c = Backgrounds.context(864, 558)!
            c.draw(img, in: CGRect(x: 0, y: 0, width: 864, height: 558))
            let px = c.data!.assumingMemoryBound(to: UInt8.self)
            let mid = Int(px[279 * c.bytesPerRow + 432 * 4])
            let edges = [(0, 279), (863, 279), (432, 0), (432, 557), (863, 557)].map {
                abs(Int(px[$0.1 * c.bytesPerRow + $0.0 * 4]) - mid)
            }
            ok("\(f.rawValue): no edge on a picture of \(w)x\(h), off by \(edges.max()!) of 255", edges.max()! <= 2)
        }
        desktop(grey(0.3))
        let plain = Backgrounds.glass(.desktop(light: false), size, f, blur: 12, dark: 0).map { _ in Backgrounds.dark }
        let darker = Backgrounds.glass(.desktop(light: false), size, f, blur: 12, dark: 0.5).map { _ in Backgrounds.dark
        }
        let most = Backgrounds.glass(.desktop(light: false), size, f, blur: 12, dark: 1).map { _ in Backgrounds.dark }
        ok(
            "\(f.rawValue): darkness goes from what text needs to nine tenths (\(plain ?? -1), \(darker ?? -1), \(most ?? -1))",
            plain == 0 && abs(darker! - 0.45) < 0.01 && abs(most! - 0.9) < 0.01)
    }

    // The canvas, over a synthetic mesh gradient made brighter, as a desktop picture
    let photo = Backgrounds.backdrop(.named("Tide"), size: size, scale: 1)!
    desktop { c in
        let img = CIImage(cgImage: photo).applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.55])
        c.draw(Backgrounds.ci.createCGImage(img, from: img.extent)!, in: CGRect(origin: .zero, size: size))
    }
    func wear(_ theme: String, _ finish: String) {
        std.setVolatileDomain(
            ["theme": theme, "finish": finish, "seeThrough": true], forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
    }
    func wait(_ done: () -> Bool) {
        let end = Date().addingTimeInterval(4)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
    for (theme, finish) in [
        ("Desktop", "Sharp"), ("Desktop", "Clear"), ("Desktop", "Frosted"),
        ("Graphite", "Frosted"),
    ] {
        wear(theme, finish)
        let v = CanvasView(frame: CGRect(origin: .zero, size: size))
        v.makeBackground()
        v.applyTheme(animated: false)
        var tiles: [Tile] = []
        for i in 0..<6 {
            let t = v.add(
                id: CGWindowID(i + 1), window: nil2(), size: CGSize(width: 1500, height: 940),
                centre: CGPoint(x: CGFloat(i % 3) * 1700, y: -CGFloat(i / 3) * 1200), appearing: false)
            t.tabTitle = ["Monterey Bay Aquarium", "Ek Type", "Playdate", "OpenStreetMap", "Hampi", "Docs"][i]
            t.keyText.string = "\(i + 1)"
            t.staged = true
            tiles.append(t)
        }
        let picture = theme != "Graphite"
        wait { !picture || v.picture != nil }
        v.cam = Camera(scale: 0.30, offset: CGPoint(x: 355, y: 740))
        for t in tiles {
            v.name(t)
            v.layoutLabel(t)
        }
        let glass = picture && finish != "Sharp"
        let shade = theme == "Desktop" && !glass
        ok(
            "\(theme), \(finish): \(glass ? "the strongest" : "the usual") ink on a window's name, \(shade ? "a" : "no") shade under it",
            tiles.allSatisfy {
                abs(($0.label.foregroundColor?.alpha ?? 0) - (glass ? Tokens.inkPrimary : Tokens.inkSecondary)) < 0.01
                    && ($0.label.shadowOpacity > 0) == shade
            } && (v.picture != nil) == picture)
        let c = Backgrounds.context(1728, 1116)!
        v.bg.render(in: c)
        v.world.transform = CATransform3DMakeScale(v.cam.scale, v.cam.scale, 1)
        v.world.position = v.cam.offset
        let host = CALayer()
        host.frame = v.bounds
        v.world.removeFromSuperlayer()
        host.addSublayer(v.world)
        host.render(in: c)
        try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: "\(dir)/glass-\(theme)-\(finish).png"))
        if theme == "Desktop", glass {  // a window that is never shown turns see-through and back
            let w = CanvasWindow(
                contentRect: v.bounds, styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered,
                defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = v
            v.testStage = true
            v.layGlass()
            let on =
                !w.isOpaque && v.backdrop.isHidden && (v.bg.backgroundColor?.alpha ?? 1) < 0.9
                && (v.bg.backgroundColor?.alpha ?? 0) > 0.3 && v.layer?.backgroundColor == nil
                && tiles.allSatisfy { $0.label.shadowOpacity > 0 }
            let least = v.bg.backgroundColor?.alpha ?? 0
            let cap = tiles[0].keyCap.backgroundColor?.alpha ?? 0
            v.solid(true)
            v.layGlass()  // as after another Space or a new Strength
            let black = v.bg.isHidden && v.layer?.backgroundColor == .black
            v.solid(false)
            ok(
                "\(finish): black stays behind a window in focus, then glass again; its least tint is \(least), a number's cap \(cap)",
                black && v.layer?.backgroundColor == nil && v.glassOn && least >= Tokens.glassTint - 0.001
                    && abs(cap - 0.6) < 0.01)
            v.filling = true  // on its way into full screen
            let off =
                w.isOpaque && !v.backdrop.isHidden && v.bg.backgroundColor?.alpha == 1
                && v.layer?.backgroundColor?.alpha == 1 && tiles.allSatisfy { $0.label.shadowOpacity == 0 }
            v.filling = false
            wear("Graphite", finish)
            v.applyTheme(animated: true)
            ok(
                "\(finish): no background in a window, its picture on the way into full screen, a drawn theme is solid",
                on && off && w.isOpaque && v.bg.backgroundColor?.alpha == 1 && !v.glassOn)
            w.contentView = nil
            w.close()
        }
        guard shade else { continue }
        // another finish: from the copy, without a look at the screen (it stops what you see for 80 to 170 ms)
        let seen = v.wallSeen.at
        let sharp = v.picture
        wear(theme, "Frosted")
        v.settingChanged(.finish)
        wait { v.picture !== sharp }
        ok(
            "a new finish makes the picture anew without a look at the screen (\(sharp?.width ?? 0) to \(v.picture?.width ?? 0), looks \(v.wallSeen.at == seen ? 0 : 1), \(v.picKey ?? "none"), asked \(v.picWanted ?? "none"))",
            v.picture !== sharp && v.picture!.width < sharp!.width && v.wallSeen.at == seen)
        v.settingChanged(.theme)
        ok(
            "the same finish again makes nothing",
            v.picKey?.hasSuffix(" Frosted 48 0") == true && v.picKey == v.picWanted)
    }

    // Live theme switch repaints active toast, captureCard, recordingPill, and BrowserPicker avoids doubled HC border.
    wear("Graphite", "Sharp")
    let live = CanvasView(frame: CGRect(origin: .zero, size: size))
    live.wantsLayer = true
    live.makeBackground()
    live.showToast("Theme check", action: "OK") {}
    let rec = CaptureRecordingPill(light: false) { 5 }
    live.recordingPill = rec
    live.addSubview(rec)
    let paperTheme = Theme.all.first { $0.name == "Paper" }!
    let cardArt = CaptureArtifact(
        kind: .screenshot, filename: "card.png", title: "Card", pixelSize: CGSize(width: 200, height: 150),
        duration: 0, thumbnail: nil, fileURL: URL(fileURLWithPath: "/tmp/none.png"), isTemporary: true, bytes: 512,
        copiedToClipboard: false)
    let card = CaptureCardOverlay(artifact: cardArt, needsFolderChoice: true, light: false)
    live.captureCard = card
    live.addSubview(card)
    live.paintInk(paperTheme)
    let toastLabel = live.toast?.descendants.compactMap { $0 as? NSTextField }.first
    let toastDarkInk = (toastLabel?.textColor?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.35
    let recDotLight =
        rec.layer?.backgroundColor.map { NSColor(cgColor: $0)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0 } ?? 0
        > 0.85
    let cardCheckInk =
        card.descendants.compactMap { $0 as? NSButton }.first { $0.title == Copy.Capture.rememberFolder }?
        .attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    let cardDarkInk = (cardCheckInk?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.35
    ok(
        "paintInk repaints active toast, recordingPill, and captureCard on live switch to Paper",
        toastDarkInk && recDotLight && cardDarkInk)
    rec.stopTimer()

    let picker = BrowserPickerCardView(ink: paperTheme.ink, onDone: {})
    ok("BrowserPickerCardView avoids redundant self-layer border", (picker.layer?.borderWidth ?? 0) == 0)
}
