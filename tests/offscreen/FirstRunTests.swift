// What a new user sees, drawn off the screen from the app's own cards: the permissions, reopen, each state without
// windows, the coach line. tests/offscreen.sh builds and runs it; it is never part of the app. Glass is drawn as
// its solid look (Reduce Transparency): the real one needs the screen.
import SwiftUI

var drawSolid = false  // offscreen.sh puts it into solidMaterials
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
        win.contentView = v  // never shown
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
            v.showToast(Copy.Toast.notOpened("Chrome"), action: Copy.Toast.tryAgain)
            return v.toast
        }
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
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
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    for (name, d, dark) in [
        ("wave", ["theme": "Wave"], true),
        ("wave-own", ["theme": "Wave", "themeColoursWave": "#0C1A2A,#12324A,#8FD0F0"], true),
        ("ember-light", ["theme": "Ember"], false), ("halftone", ["theme": "Halftone"], true),
        ("dusk", ["theme": "Dusk"], false), ("still", ["theme": "Topo", "motion": false], true),
    ] as [(String, [String: Any], Bool)] {
        UserDefaults.standard.setVolatileDomain(d, forName: UserDefaults.argumentDomain)
        let h = NSHostingView(rootView: AppearancePane().formStyle(.grouped).frame(width: 560))
        h.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        h.frame.size = h.fittingSize
        let w = NSWindow(contentRect: h.frame, styleMask: .titled, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = h
        w.appearance = h.appearance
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
}
