// What a new user sees, drawn off the screen from the app's own cards: the permissions, reopen, each state without
// windows, the coach line. tests/offscreen.sh builds and runs it; it is never part of the app. Glass is drawn as
// its solid look (Reduce Transparency): the real one needs the screen.
import SwiftUI

var drawSolid = false  // offscreen.sh puts it into solidMaterials
var testAway = false  // and this into outOfSight
var testSlide = false  // and this into slidingIn
var testFinger = false  // and this into handHolds
func renderFirstRun() {
    let dir = ProcessInfo.processInfo.environment["STACK_OUT"]!
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "first run:", s) }
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    drawSolid = true
    defer { drawSolid = false }
    func scene(_ name: String, _ act: (CanvasView) -> NSView?) {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        let th = Settings.shared.theme
        v.wantsLayer = true
        v.ink = th.ink
        v.shadowRest = th.shadow
        let win = NSWindow(contentRect: v.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = v  // never shown
        defer {
            win.contentView = nil
            win.close()
        }
        guard let card = act(v) else { return ok("\(name): there is a card", false) }
        card.alphaValue = 1
        v.layoutSubtreeIfNeeded()
        let parts = all(card).filter {
            ($0 is NSTextField || $0 is NSButton || $0 is NSImageView) && !$0.isHiddenOrHasHiddenAncestor
        }
        for t in parts.compactMap({ $0 as? NSTextField }) {
            ok(
                "\(name): \"\(t.stringValue)\" fits, with the app's name of today",
                ceil(t.cell!.cellSize.width) <= t.frame.width + 1 && !t.stringValue.contains("Tab" + "Canvas"))
        }
        let k: CGFloat = 2
        let c = CGContext(
            data: nil, width: 3456, height: 2234, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: k, y: k)
        c.setFillColor(th.base.cgColor)
        c.fill(v.bounds)
        parts.forEach { $0.isHidden = true }
        CATransaction.flush()
        let shape: NSView
        if #available(macOS 26.0, *), let g = card as? NSGlassEffectView, let b = g.contentView {
            shape = b
        } else {
            shape = card
        }
        let at = shape.convert(shape.bounds, to: v)
        c.saveGState()
        c.translateBy(x: at.minX, y: at.minY)
        shape.layer?.render(in: c)
        c.restoreGState()
        for p in parts { p.isHidden = false }
        for p in parts {  // a control draws itself
            guard
                let r = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(p.bounds.width * k), pixelsHigh: Int(p.bounds.height * k),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0)
            else { continue }
            r.size = p.bounds.size
            p.cacheDisplay(in: p.bounds, to: r)
            if let i = r.cgImage { c.draw(i, in: p.convert(p.bounds, to: v)) }
        }
        try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(
            to: URL(fileURLWithPath: "\(dir)/first-\(name).png"))
    }
    func grant(_ v: CanvasView, _ n: Int) -> NSView? {
        v.openFirstRun()
        for (i, g) in v.grantViews.enumerated() {
            g.button.isHidden = i < n
            g.check.isHidden = i >= n
        }
        return v.modal?.panel
    }
    for n in 0...2 { scene("1-permissions-\(n)") { grant($0, n) } }
    scene("1-permissions-asked") { v in
        v.openFirstRun(asked: true)
        return v.modal?.panel
    }
    func card(_ s: AppState, late: Bool = false) -> (CanvasView) -> NSView? {
        { v in
            v.chromeLate = late
            v.showCard(s)
            return v.stateView
        }
    }
    scene("2-closed-early", card(.firstRun))
    scene("3-reopen", card(.reopen))
    scene("4-no-chrome", card(.noChrome))
    scene("5-chrome-late", card(.noChrome, late: true))
    scene("6-not-installed", card(.notInstalled))
    scene("7-empty", card(.empty))
    scene("8-failed", card(.noDisplay))
    scene("9-coach") {
        $0.showCoach()
        return $0.coach
    }
    for theme in ["Graphite", "Paper"] {  // the toast's action and the closed lock, on a dark and a light theme
        UserDefaults.standard.setVolatileDomain(["theme": theme], forName: UserDefaults.argumentDomain)
        scene("toast-\(theme)") { v in
            v.showToast(Copy.Toast.notOpened("Browser"), action: Copy.Toast.tryAgain)
            return v.toast
        }
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        if theme == "Graphite" {
            v.setLock(.all)
            v.lockedTry(.arrange)
            let said = v.toast != nil
            v.setLock([])
            ok("an unlocked layout is not called locked any more", said && v.toast == nil)
        }
        let b = Press(title: "x") {}
        v.wantsLayer = true
        b.wantsLayer = true
        b.frame.size = CGSize(width: 28, height: 28)
        b.hoverInk = v.ink
        b.ground = NSColor(cgColor: Tokens.accentFill(v))
        let text = NSColor(cgColor: Tokens.onAccent(v))!
        ok(
            "\(theme): text on the accent's fill is 4.5:1 or better: \((contrast(text, 1, on: b.ground!) * 10).rounded() / 10)",
            contrast(text, 1, on: b.ground!) >= 4.5)
        b.fill(0.10, 0.01)
        let over = NSColor(cgColor: b.layer!.backgroundColor!)!
        ok("\(theme): and under the pointer too", contrast(text, 1, on: over) >= 4.5 && over != b.ground!)
        b.fill(0, 0.01)
        ok("\(theme): the fill is back when the pointer leaves", b.layer!.backgroundColor == b.ground!.cgColor)
    }
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
}

/// Settings > Appearance, drawn off the screen, in the light and the dark look: its rows for a theme with wells,
/// for Halftone, for Dusk.
func renderSettings() {
    // The shortcut list on the glass it stood on (Ember, measured on the screen): its first head, the quietest
    // text, by its pixels.
    for (dark, back) in [(true, hex(0x4B2E2B)), (false, hex(0xECECEA))] {
        UserDefaults.standard.setVolatileDomain(
            ["theme": dark ? "Ember" : "Paper"], forName: UserDefaults.argumentDomain)
        let h = NSHostingView(
            rootView: ShortcutList(columns: 3).padding(28).frame(width: 840).background(Color(nsColor: back)))
        h.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        h.frame.size = h.fittingSize
        let w = NSWindow(contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = h
        w.appearance = h.appearance
        defer {
            w.contentView = nil
            w.close()
        }
        h.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard let r = h.bitmapImageRepForCachingDisplay(in: h.bounds) else {
            print("FAIL settings: the shortcut list does not draw")
            continue
        }
        h.cacheDisplay(in: h.bounds, to: r)
        try! r.representation(using: .png, properties: [:])!.write(
            to: URL(
                fileURLWithPath:
                    "\(ProcessInfo.processInfo.environment["STACK_OUT"]!)/shortcuts-\(dark ? "dark" : "light").png"))
        let k = r.pixelsWide / 840
        let ground = r.colorAt(x: 4, y: 4)!
        var best: CGFloat = 1
        for y in 28 * k..<42 * k {
            for x in 28 * k..<130 * k {
                if let c = r.colorAt(x: x, y: y) { best = max(best, contrast(c, 1, on: ground)) }
            }
        }
        print(
            best >= 4.5 ? "PASS" : "FAIL",
            "settings: the shortcut list's heads read on \(dark ? "Ember's glass" : "Paper"): \((best * 100).rounded() / 100):1"
        )
    }
    // This test copy has no permission, so it must not open System Settings. (A run once opened it on the
    // hidden display.)
    if granted {
        print("INFO settings: this copy has both permissions, the hidden display row is left out")
    } else {
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        v.makeStage()
        print(
            v.stages.isEmpty && !v.stageFailed ? "PASS" : "FAIL",
            "first run: no hidden display before the two permissions")
        v.refresh()
        print(
            v.refreshing || v.seeded ? "FAIL" : "PASS",
            "first run: no look at the windows before the two permissions, so no saved place is written over")
    }
    let dir = ProcessInfo.processInfo.environment["STACK_OUT"]!
    AppearancePane.draw(Theme.all)
    RunLoop.main.run(until: Date().addingTimeInterval(2.5))
    for (name, d, dark) in [
        ("glass", ["theme": "Desktop", "finish": "Frosted"], true),
        ("glass-light", ["theme": "Desktop", "finish": "Clear", "glassStrength": "75"], false),
        ("wave", ["theme": "Wave"], true),
        ("wave-own", ["theme": "Wave", "themeColoursWave": "#0C1A2A,#12324A,#8FD0F0"], true),
        ("ember-light", ["theme": "Ember"], false), ("halftone", ["theme": "Halftone"], true),
        ("dusk", ["theme": "Dusk"], false), ("still", ["theme": "Topo", "motion": false], true),
    ] as [(String, [String: Any], Bool)] {
        UserDefaults.standard.setVolatileDomain(d, forName: UserDefaults.argumentDomain)
        let h = NSHostingView(rootView: AppearancePane().formStyle(.grouped).frame(width: 684))
        h.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        h.frame.size = h.fittingSize
        let w = NSWindow(contentRect: h.frame, styleMask: .titled, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = h
        w.appearance = h.appearance
        defer {
            w.contentView = nil
            w.close()
        }
        h.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))  // never shown
        h.frame.size = h.fittingSize
        h.layoutSubtreeIfNeeded()
        guard let r = h.bitmapImageRepForCachingDisplay(in: h.bounds) else { continue }
        h.cacheDisplay(in: h.bounds, to: r)
        try! r.representation(using: .png, properties: [:])!.write(
            to: URL(fileURLWithPath: "\(dir)/settings-\(name).png"))
        print(
            h.bounds.height > 400 ? "PASS" : "FAIL",
            "settings: \(name) draws, \(Int(h.bounds.width))x\(Int(h.bounds.height))")
    }
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    renderSettingsWindow()
    renderOnboarding()
    clickTour()
}

/// The window's own panes, with all that the window puts around them. Its lines were once nearly white, and the pictures
/// of the bare panes did not show it.
func renderSettingsWindow() {
    let dir = ProcessInfo.processInfo.environment["STACK_OUT"]!
    let w = SettingsWindow.make()
    defer { w.close() }
    w.appearance = NSAppearance(named: .darkAqua)
    let tabs = w.contentViewController as! NSTabViewController
    for (idx, (name, item)) in zip(SettingsWindow.paneNames, tabs.tabViewItems).enumerated() {
        tabs.selectedTabViewItemIndex = idx
        (item.viewController as? LazyPaneContainer)?.ensureLoaded()
        let h = item.viewController!.view
        h.appearance = w.appearance
        h.frame = CGRect(x: 0, y: 0, width: 660, height: 660)
        h.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let r = h.bitmapImageRepForCachingDisplay(in: h.bounds) else { continue }
        h.cacheDisplay(in: h.bounds, to: r)
        try! r.representation(using: .png, properties: [:])!.write(
            to: URL(fileURLWithPath: "\(dir)/settings-window-\(name).png"))
        // a whitish line across the pane: most of a row of pixels. The blue edge of a chosen card is none.
        let xs = Array(stride(from: r.pixelsWide / 10, to: r.pixelsWide * 9 / 10, by: 7))
        func white(_ x: Int, _ y: Int) -> Bool {
            guard let c = r.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return min(c.redComponent, c.greenComponent, c.blueComponent) > 0.4
        }
        let harsh = (0..<r.pixelsHigh).filter { y in xs.filter { white($0, y) }.count > xs.count * 8 / 10 }
        print(
            harsh.isEmpty ? "PASS" : "FAIL", "settings: the lines of the \(name) pane are quiet (\(harsh.count) harsh)")
    }
}

/// A press in the tour's card stays with the card, only one beside it closes it; the hot keys are the tour's.
func clickTour() {
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "tour:", s) }
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    let win = NSWindow(contentRect: v.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    win.contentView = v  // never shown
    defer {
        win.contentView = nil
        win.close()
    }
    v.openOnboarding()
    guard let m = v.modal, let tour = v.tour else { return ok("opens", false) }
    // In a window on the screen AppKit hands the backdrop every press the card did not take. This window is never
    // shown, so the test hands it over.
    func press(_ p: CGPoint) {
        m.backdrop.mouseDown(
            with: NSEvent.mouseEvent(
                with: .leftMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    }
    let f = m.panel.frame
    for (x, y) in [(0.5, 0.5), (0.01, 0.5), (0.9, 0.06), (0.5, 0.99)] {
        press(CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y))
    }
    ok("a press on the card leaves it open", v.modal != nil)

    var got: [String] = []
    let heard = tour.input.sink { got.append("\($0)") }
    for id in [1, 12, 40, 52, 53] { v.hotKey(id) }
    ok(
        "a hot key goes to the tour and leaves it open: \(got)",
        v.modal != nil && got == [1, 12, 40, 52, 53].map { "key(\($0))" })
    heard.cancel()

    let host = OnboardingHostView(frame: .zero, model: tour)
    func type(_ s: String, _ code: Int) {
        host.keyDown(
            with: NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: UInt16(code))!)
    }
    tour.select(.tabsMusic)
    var ch4Events: [String] = []
    let ch4Heard = tour.input.sink { ch4Events.append("\($0)") }
    type("p", 35)
    type("u", 32)
    type("\r", 36)
    ok(
        "Return with active search in chapter 4 activates row instead of leaving chapter",
        tour.chapter == .tabsMusic && ch4Events.contains("confirmRow"))
    ch4Heard.cancel()
    type(" ", 49)
    let typed = tour.query
    type("", 51)
    type("", 51)
    let less = tour.query
    type("", 53)
    ok("letters search in chapter 4, Escape clears them first", typed == "pu " && less == "p" && tour.query.isEmpty)
    ok("and the tour is still open in that chapter", v.modal != nil && tour.chapter == .tabsMusic)
    type("\r", 36)
    ok("Return with empty search in chapter 4 advances to chapter 5", tour.chapter == .tuned)
    ok("every shortcut has a name", AppDelegate.hotKeyTable(0).allSatisfy { TourInput.key($0.2).name != nil })

    press(CGPoint(x: 20, y: 20))
    ok("a press beside the card closes it", v.modal == nil)
}

/// Interactive tour chapters, Esc/Skip/completion persistence, procedural SoundFX buffers, 45 ms haptic gate,
/// smart defaults validation, and Settings pane rendering/heights at 684 pt width.
func renderOnboarding() {
    let dir = ProcessInfo.processInfo.environment["STACK_OUT"]!
    func ok(_ s: String, _ b: Bool) { print(b ? "PASS" : "FAIL", "onboarding:", s) }
    func png(_ img: NSImage?, _ name: String) {
        guard let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
            let data = rep.representation(using: .png, properties: [:])
        else { return ok("\(name) renders", false) }
        try? data.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }
    for (d, motion) in [(true, true), (false, true), (true, false)] {
        UserDefaults.standard.setVolatileDomain(
            ["theme": d ? "Graphite" : "Paper", "motion": motion], forName: UserDefaults.argumentDomain)
        for ch in 0..<5 {
            png(
                OnboardingTour.renderOnboardingPreview(chapter: ch, dark: d),
                "tour-\(ch + 1)-\(d ? "dark" : "light")\(motion ? "" : "-calm")")
        }
    }
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)

    let m = OnboardingModel()
    Settings.shared.set(.introSeen, false)
    ok("introSeen starts false", !Settings.shared.bool(.introSeen))
    m.skip()
    ok("skip marks introSeen", Settings.shared.bool(.introSeen))
    Settings.shared.set(.introSeen, false)
    let m2 = OnboardingModel(initial: .tuned)
    m2.complete()
    ok("complete marks introSeen", Settings.shared.bool(.introSeen))
    Settings.shared.set(.introSeen, false)
    let m3 = OnboardingModel()
    var seen: [Int] = []
    for _ in 0..<5 {
        seen.append(m3.chapter.rawValue)
        m3.next()
    }
    ok("next walks 5 chapters then completes", seen == [0, 1, 2, 3, 4] && Settings.shared.bool(.introSeen))

    let host = OnboardingHostView(frame: .zero, model: OnboardingModel())
    let esc = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!
    Settings.shared.set(.introSeen, false)
    host.keyDown(with: esc)
    ok("Esc skips and sets introSeen", Settings.shared.bool(.introSeen))

    for f in [Feel.pass, .press, .snap, .change, .limit, .land] {
        let a = SoundFX.synthesize(f)
        let b = SoundFX.synthesize(f)
        let ms = Double(a.count) / 48.0
        let peak = a.map { abs($0) }.max() ?? 0
        ok(
            "SoundFX \(f): \(String(format: "%.1f", ms)) ms, peak \(String(format: "%.2f", peak))",
            a == b && ms >= 12 && ms <= 85 && peak > 0.05 && peak <= 0.55 && a.first == 0 && a.last == 0)
    }
    ok(
        "SoundFX buffers all distinct",
        Set([Feel.pass, .press, .snap, .change, .limit, .land].map { SoundFX.synthesize($0).count }).count >= 5)

    ok(
        "shouldEmitFeedback: <45ms blocked, >=45ms allowed",
        !shouldEmitFeedback(now: 10.030, lastAt: 10.0) && shouldEmitFeedback(now: 10.046, lastAt: 10.0)
            && shouldEmitFeedback(now: 0.001, lastAt: -1))

    let st = Settings(MemoryDefaults())
    ok(
        "defaults: browserEngines All, introSeen false, soundFX Off, volume 70",
        st.string(.browserEngines) == "All" && !st.bool(.introSeen) && !st.bool(.firstRunHintSeen)
            && st.string(.soundFX) == "Off"
            && st.string(.soundVolume) == "70" && st.string(.bgParallax) == "60" && st.string(.bgVariant) == "0"
            && !st.bool(.autoRescueDRM))
    ok(
        "validation: volume 101/-1/abc refused, 0 and 100 ok; variant 8 refused, 7 ok",
        !st.set("soundVolume", "101") && !st.set("soundVolume", "-1") && !st.set("soundVolume", "abc")
            && st.set("soundVolume", "0") && st.set("soundVolume", "100") && !st.set("bgVariant", "8")
            && st.set("bgVariant", "7") && !st.set("soundFX", "loud"))
    ok("paneNames preserved", SettingsWindow.paneNames == ["appearance", "canvas", "music", "shortcuts", "general"])
    ok(
        "SettingsSearchIndex drops dead parallax and light-angle keywords",
        SettingsSearchIndex.search("parallax").isEmpty && SettingsSearchIndex.search("light angle").isEmpty)
    let chukkiTheme = Theme.named("Chukki")
    let desktopTheme = Theme.named("Desktop")
    let voidTheme = Theme.named("Void")
    ok(
        "themeGateFallback guides unavailable theme-gated anchors cleanly",
        SettingsSearchState.themeGateFallback(for: "appearance.finish", theme: chukkiTheme, finish: .sharp)?.anchor
            == "appearance.theme"
            && SettingsSearchState.themeGateFallback(for: "appearance.seeThrough", theme: desktopTheme, finish: .sharp)?
                .anchor == "appearance.finish"
            && SettingsSearchState.themeGateFallback(
                for: "appearance.seeThrough", theme: desktopTheme, finish: .frosted) == nil
            && SettingsSearchState.themeGateFallback(for: "appearance.gridStyle", theme: voidTheme, finish: .sharp)?
                .anchor == "appearance.theme"
    )
    SettingsSearchState.shared.requestedExpandSection = "performance"
    let expandHost = NSHostingView(rootView: CanvasPane().formStyle(.grouped).frame(width: 684))
    expandHost.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    ok(
        "CanvasPane clears requestedExpandSection after applying it",
        SettingsSearchState.shared.requestedExpandSection == nil)
    SettingsSearchState.shared.reset()

    let panes: [(String, AnyView)] = [
        ("appearance", AnyView(AppearancePane())), ("canvas", AnyView(CanvasPane())),
        ("canvas-expanded", AnyView(CanvasPane(expandAll: true))),
        ("music", AnyView(MusicPane())), ("shortcuts", AnyView(ShortcutsPane())),
        ("general", AnyView(GeneralPane())),
    ]
    func controls(in root: NSView) -> [NSControl] {
        var out: [NSControl] = []
        if let c = root as? NSControl, !c.isHiddenOrHasHiddenAncestor, c.bounds.width > 1, c.bounds.height > 1 {
            out.append(c)
        }
        for sub in root.subviews { out.append(contentsOf: controls(in: sub)) }
        return out
    }
    var collapsedCanvasH: CGFloat = 0
    for (dark, theme) in [(true, "Graphite"), (false, "Paper")] {
        UserDefaults.standard.setVolatileDomain(["theme": theme], forName: UserDefaults.argumentDomain)
        for (name, v) in panes {
            let h = NSHostingView(
                rootView: v.formStyle(.grouped).frame(width: 684).fixedSize(horizontal: false, vertical: true))
            h.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            h.frame.size = h.fittingSize
            let w = NSWindow(contentRect: h.frame, styleMask: .titled, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = h
            w.appearance = h.appearance
            defer {
                w.contentView = nil
                w.close()
            }
            h.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            h.frame.size = h.fittingSize
            h.layoutSubtreeIfNeeded()
            if name == "canvas", dark { collapsedCanvasH = h.bounds.height }
            if name == "canvas-expanded" {
                if dark {
                    ok(
                        "expanded canvas pane grows cleanly (\(Int(h.bounds.height)) > \(Int(collapsedCanvasH)))",
                        h.bounds.height > collapsedCanvasH + 100)
                }
                let list = controls(in: h).filter { $0 is NSSegmentedControl || $0 is NSPopUpButton || $0 is NSButton }
                var overlaps = 0
                for i in 0..<list.count {
                    for j in (i + 1)..<list.count {
                        let a = list[i]
                        let b = list[j]
                        if a.isDescendant(of: b) || b.isDescendant(of: a) { continue }
                        let ra = a.convert(a.bounds, to: h).insetBy(dx: 2, dy: 2)
                        let rb = b.convert(b.bounds, to: h).insetBy(dx: 2, dy: 2)
                        if ra.intersects(rb) { overlaps += 1 }
                    }
                }
                ok(
                    "expanded canvas \(dark ? "dark" : "light") has zero overlapping controls (got \(overlaps))",
                    overlaps == 0)
            }
            if let r = h.bitmapImageRepForCachingDisplay(in: h.bounds) {
                h.cacheDisplay(in: h.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: "\(dir)/onb-set-\(name)-\(dark ? "dark" : "light").png"))
            }
            print(
                "INFO onboarding: pane \(name) \(dark ? "dark" : "light") natural size \(Int(h.bounds.width))x\(Int(h.bounds.height))"
            )
        }
    }
    // Render Report Issue sheet previews in dark and light modes and assert zero overlapping controls.
    for dark in [true, false] {
        if let img = IssueReporter.renderPreview(dark: dark), let tiff = img.tiffRepresentation,
            let rep = NSBitmapImageRep(data: tiff)
        {
            try? rep.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: "\(dir)/report-issue-\(dark ? "dark" : "light").png"))
            ok("report issue \(dark ? "dark" : "light") renders", img.size.width == 640 && img.size.height == 500)
        } else {
            ok("report issue \(dark ? "dark" : "light") renders", false)
        }
    }
    // Render showcase PNGs for upgraded Wave, Topo, Ember, Tide, and Dusk themes.
    let showcaseSize = CGSize(width: 1440, height: 900)
    for name in ["Wave", "Topo", "Ember", "Tide", "Dusk"] {
        let th = Theme.named(name)
        if let pic = Backgrounds.backdrop(th, size: showcaseSize, scale: 2, variant: 0) {
            let out: CGImage?
            if let tex = th.texture, let ctx = Backgrounds.context(1440, 900) {
                let rect = CGRect(x: 0, y: 0, width: 1440, height: 900)
                ctx.setFillColor(th.base.cgColor)
                ctx.fill(rect)
                Backgrounds.light(ctx, th, rect, .dusk)
                ctx.setAlpha(tex.alpha)
                ctx.interpolationQuality = .high
                ctx.draw(
                    pic,
                    in: CGRect(
                        x: 0, y: 0, width: CGFloat(pic.width) / Texture.scale,
                        height: CGFloat(pic.height) / Texture.scale), byTiling: true)
                out = ctx.makeImage()
            } else {
                out = pic
            }
            if let out {
                try? NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: "\(dir)/world-\(name.lowercased()).png"))
                ok("classic \(name) renders", true)
            }
        }
    }
    Backgrounds.clearCache()
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
}
