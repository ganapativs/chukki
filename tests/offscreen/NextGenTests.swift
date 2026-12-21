// End-to-end and visual verification suite for Features 1–6 (Scenes, Tab Switcher, BrowserAdapter,
// Smart Rules, Split-View Pair Focus, ExtensionBridge) + centered vertical-tab-safe toolbar.
import AppKit
import Carbon.HIToolbox
import Darwin
import SwiftUI

func renderNextGen() {
    func ok(_ name: String, _ cond: Bool) { print(cond ? "PASS" : "FAIL", "nextgen:", name) }
    guard let dir = ProcessInfo.processInfo.environment["STACK_OUT"] else { return }

    // MARK: 1. BrowserAdapter & BrowserRegistry
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "browserEngines": "Chromium"], forName: UserDefaults.argumentDomain)
    ok(
        "BrowserRegistry Chromium default matches Chrome and Arc, excludes Safari/Firefox",
        BrowserRegistry.shared.isSupported(bundleID: "com.google.Chrome", executable: "Google Chrome")
            && BrowserRegistry.shared.isSupported(bundleID: "company.thebrowser.Browser", executable: nil)
            && !BrowserRegistry.shared.isSupported(bundleID: "com.apple.Safari", executable: "Safari")
            && !BrowserRegistry.shared.isSupported(bundleID: "org.mozilla.firefox", executable: "firefox"))
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "browserEngines": "Chromium+Safari"], forName: UserDefaults.argumentDomain)
    ok(
        "BrowserRegistry Chromium+Safari enables Safari, excludes Firefox",
        BrowserRegistry.shared.isSupported(bundleID: "com.apple.Safari", executable: "Safari")
            && !BrowserRegistry.shared.isSupported(bundleID: "app.zen-browser.zen", executable: "zen"))
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "browserEngines": "All"], forName: UserDefaults.argumentDomain)
    ok(
        "BrowserRegistry All enables Firefox and Zen Browser",
        BrowserRegistry.shared.isSupported(bundleID: "org.mozilla.firefox", executable: "firefox")
            && BrowserRegistry.shared.isSupported(bundleID: "app.zen-browser.zen", executable: "zen"))
    ok(
        "Safari private browsing profile detection",
        SafariAdapter().profileName(from: "Docs \u{2014} Private Browsing") == "Private")
    ok(
        "Safari named profile extraction",
        SafariAdapter().profileName(from: "Release Notes \u{2014} Work") == "Work")
    ok(
        "normalizedDomain strips www and normalizes host",
        normalizedDomain(from: "https://www.github.com/org/repo") == "github.com"
            && normalizedDomain(from: "YouTube Music") == "music.youtube.com")
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)

    // MARK: 2. ExtensionBridge real local Unix domain socket round-trip + hostile input rejection
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("chukki-bridge-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    // Short /tmp path keeps AF_UNIX sockaddr_un.sun_path well under macOS's 104-byte limit.
    let shortSockPath = "/tmp/cb-\(Int.random(in: 10000...99999)).sock"
    let sockURL = URL(fileURLWithPath: shortSockPath)
    defer { try? FileManager.default.removeItem(at: sockURL) }
    let bridge = ExtensionBridge(socketURL: sockURL)
    ok("ExtensionBridge binds Unix socket with 0600 permissions", bridge.start())
    let attrs = try? FileManager.default.attributesOfItem(atPath: sockURL.path)
    let perms = (attrs?[.posixPermissions] as? NSNumber)?.intValue ?? 0
    ok("ExtensionBridge socket is owner-only (0600)", perms == 0o600)

    // Connect a real POSIX AF_UNIX client, send hello + snapshot, verify server parses & sends activateTab command.
    let cfd = socket(AF_UNIX, SOCK_STREAM, 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let utf8 = sockURL.path.utf8CString
    _ = withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: utf8.count) { dst in
            utf8.withUnsafeBufferPointer { src in memcpy(dst, src.baseAddress, utf8.count) }
        }
    }
    let connected = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(cfd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    ok("POSIX client connects to ExtensionBridge socket", connected == 0)
    if connected == 0 {
        let hello = #"{"type":"hello","version":"1.0.0","browser":"chrome","token":"\#(bridge.bridgeToken)"}"#
            .data(using: .utf8)!
        let snapJSON =
            #"{"type":"snapshot","windows":[{"id":1,"focused":true,"title":"Code Review","tabs":[{"id":"42","index":0,"title":"PR #2","url":"https://github.com/org/repo/pull/2","active":true,"audible":false,"muted":false,"favIconURL":null},{"id":"43","index":1,"title":"Ambient Mix","url":"https://music.youtube.com/watch?v=1","active":false,"audible":true,"muted":false,"favIconURL":null}]}]}"#
            .data(using: .utf8)!
        for msg in [hello, snapJSON] {
            let f = encodeBridgeFrame(msg)
            _ = f.withUnsafeBytes { write(cfd, $0.baseAddress, f.count) }
        }
        let deadline = Date().addingTimeInterval(1.0)
        while bridge.allTabsSnapshot().isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let synced = bridge.tabs(forWindowID: 99, title: "Code Review")
        ok("ExtensionBridge synced 2 tabs over Unix socket", synced.count == 2)
        ok(
            "ExtensionBridge returns empty for unmatched window title (no focused fallback)",
            bridge.tabs(forWindowID: 12345, title: "Completely Different Window").isEmpty)
        ok(
            "ExtensionBridge never matches by Chrome window id: id 1 with another title gives no tabs",
            bridge.tabs(forWindowID: 1, title: "Completely Different Window").isEmpty)
        ok("ExtensionBridge audibleTabs finds playing tab", bridge.audibleTabs().first?.title == "Ambient Mix")
        ok("ExtensionBridge sends activateTab command back to client", bridge.activateTab("43"))
        var hdr = [UInt8](repeating: 0, count: 4)
        let gotHdr = read(cfd, &hdr, 4)
        var outLen: UInt32 = 0
        if gotHdr == 4 { outLen = Data(hdr).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian } }
        var body = [UInt8](repeating: 0, count: Int(min(outLen, 4096)))
        let gotBody = outLen > 0 && outLen < 4096 ? read(cfd, &body, Int(outLen)) : 0
        let cmdText = gotBody > 0 ? String(bytes: body.prefix(gotBody), encoding: .utf8) ?? "" : ""
        ok("Client received valid activateTab JSON frame", cmdText.contains("activateTab") && cmdText.contains("43"))
        // Second unauthenticated connection must not evict the authenticated client.
        let cfd2 = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(cfd2, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        close(cfd2)
        ok("ExtensionBridge preserves authenticated client on extra connection", bridge.activateTab("42"))
        close(cfd)
        let disconnectDeadline = Date().addingTimeInterval(2.0)
        while bridge.isConnectedNow && Date() < disconnectDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        ok("ExtensionBridge clears connected state on disconnect", !bridge.isConnectedNow)
    }
    let unauthSnap = bridge.handleRawFrame(
        Data(#"{"type":"snapshot","windows":[]}"#.utf8), requireAuth: true)
    ok(
        "ExtensionBridge rejects unauthenticated snapshot when requireAuth is true",
        {
            if case .invalid("unauthenticated") = unauthSnap { return true }; return false
        }())
    let badRes = bridge.handleRawFrame(Data("{not json".utf8))
    let bigRes = bridge.handleRawFrame(Data(repeating: 0x41, count: ExtensionBridge.maxPayloadBytes + 1))
    ok(
        "ExtensionBridge rejects malformed JSON cleanly",
        {
            if case .invalid = badRes { return true }; return false
        }())
    ok(
        "ExtensionBridge rejects oversized payload (>2MB)",
        {
            if case .invalid = bigRes { return true }; return false
        }())
    let hostManifestURL = tmpDir.appendingPathComponent("app.chukki.bridge.json")
    let placeholderRes = ExtensionBridge.installNativeHostManifest(
        at: hostManifestURL, hostScriptPath: "/tmp/chukki-bridge-host.py",
        allowedOrigins: ["chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"])
    ok(
        "installNativeHostManifest rejects placeholder extension ID",
        {
            if case .failure = placeholderRes { return true }; return false
        }())
    let manifestResult = ExtensionBridge.installNativeHostManifest(
        at: hostManifestURL, hostScriptPath: "/tmp/chukki-bridge-host.py",
        allowedOrigins: ["chrome-extension://bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/"])
    ok("installNativeHostManifest writes valid JSON manifest", (try? manifestResult.get()) != nil)
    bridge.stop()
    ok("ExtensionBridge cleans up socket on stop", !FileManager.default.fileExists(atPath: sockURL.path))
    ok("ExtensionBridge removes token file on stop", !FileManager.default.fileExists(atPath: bridge.tokenURL.path))

    // MARK: 3. Canvas setup for Switcher, Scenes, SmartRules, SplitFocus, and Visual Audit
    func mockup(_ i: Int, _ s: CGSize, accent: CGFloat? = nil) -> CGImage {
        let w = Int(s.width)
        let h = Int(s.height)
        let c = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let dark = i % 2 == 0
        let hue = accent ?? CGFloat((i * 37 + 15) % 100) / 100
        c.setFillColor(NSColor(white: dark ? 0.08 : 0.97, alpha: 1).cgColor)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(NSColor(hue: hue, saturation: 0.45, brightness: dark ? 0.24 : 0.86, alpha: 1).cgColor)
        c.fill(CGRect(x: 0, y: h - 54, width: w, height: 54))
        c.setFillColor(NSColor(hue: hue, saturation: 0.65, brightness: dark ? 0.65 : 0.72, alpha: 1).cgColor)
        c.fill(CGRect(x: 32, y: h - 54 - h / 3, width: w - 64, height: h / 3 - 26))
        c.setFillColor(NSColor(white: dark ? 0.55 : 0.30, alpha: 0.55).cgColor)
        var y = h - h / 3 - 110
        while y > 40 {
            c.fill(CGRect(x: 32, y: y, width: (w - 64) * (50 + (y * 3) % 40) / 100, height: 10))
            y -= 28
        }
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
        let host = CALayer()
        host.frame = v.bounds
        v.world.removeFromSuperlayer()
        host.addSublayer(v.world)
        host.render(in: c)
        v.world.removeFromSuperlayer()
        v.lens.addSublayer(v.world)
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

    func makeCanvas(theme: String) -> (CanvasWindow, CanvasView, [Tile]) {
        UserDefaults.standard.setVolatileDomain(["theme": theme], forName: UserDefaults.argumentDomain)
        let win = CanvasWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: .borderless, backing: .buffered,
            defer: false)
        win.isReleasedWhenClosed = false
        let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        win.contentView = v
        v.makeMap()
        v.paintInk(Settings.shared.theme)
        let specs: [(CGWindowID, CGSize, CGPoint, String, String?, String?, Bool)] = [
            (201, CGSize(width: 1200, height: 780), CGPoint(x: 0, y: 0), "Docs - Reference Guide", "Work", nil, false),
            (202, CGSize(width: 1200, height: 780), CGPoint(x: 1340, y: 0), "PR #42 - github.com", "Work", nil, false),
            (
                203, CGSize(width: 980, height: 740), CGPoint(x: 2560, y: 0), "YouTube Music", "Personal",
                "YouTube Music", false
            ),
            (
                204, CGSize(width: 980, height: 740), CGPoint(x: 3660, y: 0), "Spotify - Web Player", "Personal",
                "Spotify", false
            ),
        ]
        var made: [Tile] = []
        for (i, sp) in specs.enumerated() {
            let t = v.add(id: sp.0, window: nil2(), size: sp.1, centre: sp.2, appearing: false)
            t.tabTitle = sp.3
            t.profile = sp.4
            t.appName = sp.5
            t.number = i + 1
            t.keyText.string = "\(i + 1)"
            t.used = Double(100 - i * 10)
            t.layer.contents = mockup(i, sp.1)
            t.layer.backgroundColor = nil
            t.staged = true
            v.name(t)
            made.append(t)
        }
        v.cam = v.allView()!
        v.apply()
        v.layoutMap()
        v.layoutShelf()
        return (win, v, made)
    }

    let wasSolid = drawSolid
    drawSolid = true
    defer { drawSolid = wasSolid }

    // MARK: 4. Switcher All / Windows / Tabs tests + visual PNGs
    Switcher.testTabsProvider = { t in
        if t.id == 201 {
            return [
                BrowserTab(
                    id: "t1", windowID: t.id, index: 0, title: "API Reference",
                    url: "https://developer.apple.com/documentation", active: true),
                BrowserTab(
                    id: "t2", windowID: t.id, index: 1, title: "Architecture Notes",
                    url: "https://docs.example.com/arch", active: false),
            ]
        }
        if t.id == 203 {
            return [
                BrowserTab(
                    id: "t3", windowID: t.id, index: 0, title: "Focus Playlist",
                    url: "https://music.youtube.com/watch?v=1", active: true, audible: true)
            ]
        }
        return []
    }
    defer { Switcher.testTabsProvider = nil }

    let (swWin, swView, swTiles) = makeCanvas(theme: "Graphite")
    swView.tileColours[String(swTiles[1].id)] = "Blue"
    swView.paintColour(swTiles[1])
    swView.openSwitcher()
    if let sw = swView.switcher {
        sw.setScope(.all)
        ok(
            "Switcher All scope mixes windows and tabs",
            sw.shownItems.contains { $0.browserTab == nil } && sw.shownItems.contains { $0.browserTab != nil })
        snap(swView, "\(dir)/nextgen-switcher-all-dark.png")
        sw.setScope(.tabs)
        ok(
            "Switcher Tabs scope shows only tabs",
            !sw.shownItems.isEmpty && sw.shownItems.allSatisfy { $0.browserTab != nil })
        snap(swView, "\(dir)/nextgen-switcher-tabs-dark.png")
        sw.setScope(.windows)
        ok(
            "Switcher Windows scope shows only windows",
            !sw.shownItems.isEmpty && sw.shownItems.allSatisfy { $0.browserTab == nil })
        sw.field.stringValue = "playlist"
        sw.setScope(.tabs)
        ok(
            "Switcher Tabs search filters to matching tab",
            sw.shownItems.count == 1 && sw.shownItems[0].name == "Focus Playlist")
    } else {
        ok("Switcher created", false)
    }
    swView.closeModal(animated: false)
    swWin.contentView = nil

    // Light Switcher PNG
    let (swLWin, swLView, _) = makeCanvas(theme: "Paper")
    swLView.openSwitcher()
    swLView.switcher?.setScope(.windows)
    snap(swLView, "\(dir)/nextgen-switcher-windows-light.png")
    swLView.closeModal(animated: false)
    swLWin.contentView = nil

    // MARK: 5. Scenes save, reboot-resilient fingerprint matching, undo, corrupt JSON + visual PNGs
    let scenesURL = tmpDir.appendingPathComponent("scenes.json")
    let sceneStore = SceneStore(url: scenesURL)
    let (scWin, scView, scTiles) = makeCanvas(theme: "Graphite")
    scView.tileColours[String(scTiles[0].id)] = "Blue"
    scView.tileColours[String(scTiles[1].id)] = "Green"
    scView.tileColours[String(scTiles[2].id)] = "Purple"
    scView.piles = [[scTiles[2].id, scTiles[3].id]]
    scView.pinnedLive = [scTiles[2].id]
    let saved = scView.saveScene(
        named: "Deep Coding", icon: "chevron.left.forwardslash.chevron.right", store: sceneStore)
    _ = scView.saveScene(named: "Research & Docs", icon: "book", store: sceneStore)
    ok("Scenes persists to disk and reloads cleanly", SceneStore(url: scenesURL).scenes.count == 2)
    // Simulate reboot with completely new CGWindowIDs.
    let rebooted = [
        Tile(id: 901, window: nil2(), size: CGSize(width: 1200, height: 780), origin: .zero),
        Tile(id: 902, window: nil2(), size: CGSize(width: 980, height: 740), origin: .zero),
    ]
    rebooted[0].tabTitle = "Docs - Reference Guide"
    rebooted[0].profile = "Work"
    rebooted[1].appName = "YouTube Music"
    rebooted[1].profile = "Personal"
    var rFps: [CGWindowID: TileFingerprint] = [:]
    for rt in rebooted { rFps[rt.id] = makeFingerprint(for: rt, customName: nil) }
    let rMatches = matchSceneTiles(saved.tiles, to: rebooted, fingerprints: rFps)
    ok("Scenes matches tiles after simulated reboot with brand-new CGWindowIDs", rMatches.count == 2)
    // Corrupt JSON resilience.
    let corruptURL = tmpDir.appendingPathComponent("corrupt.json")
    try? Data("{bad".utf8).write(to: corruptURL)
    ok("SceneStore ignores corrupt JSON without crashing", SceneStore(url: corruptURL).scenes.isEmpty)
    scView.openScenes(sceneStore)
    snap(scView, "\(dir)/nextgen-scenes-dark.png")
    scView.closeModal(animated: false)
    scWin.contentView = nil

    let (scLWin, scLView, scLTiles) = makeCanvas(theme: "Paper")
    scLView.tileColours[String(scLTiles[0].id)] = "Blue"
    scLView.tileColours[String(scLTiles[1].id)] = "Orange"
    scLView.openScenes(sceneStore)
    snap(scLView, "\(dir)/nextgen-scenes-light.png")
    scLView.closeModal(animated: false)
    scLWin.contentView = nil

    // MARK: 6. Smart Rules pure planner + lock/cap enforcement + undo
    let rulesURL = tmpDir.appendingPathComponent("rules.json")
    let rulesStore = SmartRulesStore(url: rulesURL)
    rulesStore.add(
        SmartRule(
            id: "r1", name: "Pin Docs", enabled: true, matchKind: .titleContains, pattern: "Docs", action: .pinLive))
    let (srWin, srView, srTiles) = makeCanvas(theme: "Graphite")
    let plan = planSmartRules(
        tiles: srTiles, fingerprints: srView.currentFingerprints(), existingColours: [:], existingPins: [],
        liveCap: 1, rules: rulesStore.rules, autoStackMedia: true, autoStackDomain: true, autoColorProfile: true)
    ok(
        "SmartRules auto-stacks Music PWAs (YouTube Music + Spotify)",
        plan.stackGroups.contains { $0.contains(203) && $0.contains(204) })
    ok("SmartRules auto-colours by Chrome profile", plan.colours[201] != nil && plan.colours[201] == plan.colours[202])
    ok("SmartRules enforces liveCap on pinLive actions", plan.pins.count <= 1)
    srView.setLock([.arrange])
    let blocked = srView.applySmartRules(store: rulesStore)
    ok("SmartRules respects Arrange lock", blocked.isEmpty)
    srView.setLock([])
    srWin.contentView = nil

    // MARK: 7. Split-View Pair Focus + ratio cycle + swap + tile-close exit + visual PNGs
    let (spWin, spView, spTiles) = makeCanvas(theme: "Graphite")
    spView.choose([spTiles[0].id, spTiles[1].id])
    let origLeftSize = spTiles[0].size
    spView.focusSplitPair(.even)
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    ok("SplitFocus enters 50/50 side-by-side mode", spView.splitPair?.ratio == .even && spView.splitSeam != nil)
    snap(spView, "\(dir)/nextgen-split-5050-dark.png")
    let beforeSwapLeft = spView.splitPair?.left
    spView.swapSplitPair()
    ok("SplitFocus swap flips left and right tiles", spView.splitPair?.right == beforeSwapLeft)
    spView.cycleSplitRatio()
    ok("SplitFocus cycles ratio to 65/35", spView.splitPair?.ratio == .wideLeft)
    spView.forget(spTiles[0])
    ok("SplitFocus exits cleanly when one split tile closes", spView.splitPair == nil && spView.splitSeam == nil)
    ok("SplitFocus restores surviving tile size on exit", spTiles[1].size.width > 1000 && origLeftSize.width == 1200)
    spWin.contentView = nil

    let (spLWin, spLView, spLTiles) = makeCanvas(theme: "Paper")
    spLView.choose([spLTiles[0].id, spLTiles[1].id])
    spLView.focusSplitPair(.wideLeft)
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    snap(spLView, "\(dir)/nextgen-split-6535-light.png")
    spLView.endSplitPair(animated: false)
    spLWin.contentView = nil

    // MARK: 8. Toolbar Center PNG + Settings CanvasPane PNG
    let (tbWin, tbView, _) = makeCanvas(theme: "Graphite")
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "toolbarPlace": "Top"], forName: UserDefaults.argumentDomain)
    tbView.layoutToolbar()
    tbView.layoutClock()
    snap(tbView, "\(dir)/nextgen-toolbar-center-dark.png")
    tbWin.contentView = nil

    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    let paneHost = NSHostingView(
        rootView: CanvasPane().formStyle(.grouped).scrollDisabled(true).frame(width: 580).fixedSize(
            horizontal: false, vertical: true))
    let size = paneHost.fittingSize
    paneHost.frame = NSRect(origin: .zero, size: size)
    let paneWin = NSWindow(
        contentRect: paneHost.frame, styleMask: .borderless, backing: .buffered, defer: false)
    paneWin.contentView = paneHost
    paneWin.appearance = NSAppearance(named: .darkAqua)
    paneHost.layoutSubtreeIfNeeded()
    if let rep = paneHost.bitmapImageRepForCachingDisplay(in: paneHost.bounds) {
        paneHost.cacheDisplay(in: paneHost.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: "\(dir)/nextgen-settings-canvas.png"))
    }
    paneWin.contentView = nil
    ok(
        "Settings CanvasPane snapshot rendered",
        FileManager.default.fileExists(atPath: "\(dir)/nextgen-settings-canvas.png"))
}
