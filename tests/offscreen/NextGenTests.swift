// End-to-end and visual verification suite for Features 1–6 (Scenes, Tab Switcher, BrowserAdapter,
// Smart Rules, Split-View Pair Focus, ExtensionBridge) + centered vertical-tab-safe toolbar.
import AVFoundation
import AppKit
import Carbon.HIToolbox
import Darwin
import SwiftUI
import UniformTypeIdentifiers

func renderNextGen() {
    func ok(_ name: String, _ cond: Bool) { print(cond ? "PASS" : "FAIL", "nextgen:", name) }
    guard let dir = ProcessInfo.processInfo.environment["STACK_OUT"] else { return }

    // MARK: 1. BrowserAdapter & BrowserRegistry
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "browserEngines": "Chromium", "disabledBrowsers": ""],
        forName: UserDefaults.argumentDomain)
    ok(
        "BrowserRegistry Chromium default matches Chrome and Arc, excludes Safari/Firefox",
        BrowserRegistry.shared.isSupported(bundleID: "com.google.Chrome", executable: "Google Chrome")
            && BrowserRegistry.shared.isSupported(bundleID: "company.thebrowser.Browser", executable: nil)
            && !BrowserRegistry.shared.isSupported(bundleID: "com.apple.Safari", executable: "Safari")
            && !BrowserRegistry.shared.isSupported(bundleID: "org.mozilla.firefox", executable: "firefox"))
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "browserEngines": "Chromium+Safari", "disabledBrowsers": ""],
        forName: UserDefaults.argumentDomain)
    ok(
        "BrowserRegistry Chromium+Safari enables Safari, excludes Firefox",
        BrowserRegistry.shared.isSupported(bundleID: "com.apple.Safari", executable: "Safari")
            && !BrowserRegistry.shared.isSupported(bundleID: "app.zen-browser.zen", executable: "zen"))
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "browserEngines": "All", "disabledBrowsers": ""],
        forName: UserDefaults.argumentDomain)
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
    let shortSockPath = "/tmp/cb-\(getpid())-\(UInt32.random(in: 0...UInt32.max)).sock"
    let sockURL = URL(fileURLWithPath: shortSockPath)
    defer { try? FileManager.default.removeItem(at: sockURL) }
    let bridge = ExtensionBridge(socketURL: sockURL)
    defer { bridge.stop() }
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
        let provider = BrowserRegistry.externalTabsProvider
        BrowserRegistry.externalTabsProvider = { bridge.tabs(forWindowID: $0, title: $1) }
        let asked = { (app: String?) in
            BrowserRegistry.shared.bridgeTabs(forWindowID: 99, title: "Code Review", bundleID: app).count
        }
        ok(
            "the extension's tabs go to a Chromium window only, never to Safari or Firefox with the same title",
            asked("com.google.Chrome") == 2 && asked("com.brave.Browser") == 2 && asked("com.apple.Safari") == 0
                && asked("org.mozilla.firefox") == 0)
        BrowserRegistry.externalTabsProvider = provider
        ok("ExtensionBridge audibleTabs finds playing tab", bridge.audibleTabs().first?.title == "Ambient Mix")
        ok("ExtensionBridge sends activateTab command back to client", bridge.activateTab("43"))
        func readExact(_ fd: Int32, count: Int) -> [UInt8]? {
            var out = [UInt8](repeating: 0, count: count)
            var got = 0
            while got < count {
                let n = out.withUnsafeMutableBytes { raw in
                    read(fd, raw.baseAddress!.advanced(by: got), count - got)
                }
                if n <= 0 { return nil }
                got += n
            }
            return out
        }
        func frame() -> String {
            guard let hdr = readExact(cfd, count: 4) else { return "" }
            let n = Data(hdr).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
            let body = n > 0 && n < 4096 ? readExact(cfd, count: Int(n)) : nil
            return body.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        }
        ok("a hello is answered, so the extension's next wait is short again", frame().contains("ping"))
        let cmdText = frame()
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
    do {
        ok(
            "ExtensionBridge stages extension folder outside .app bundle",
            !ExtensionBridge.stagedExtensionURL.path.contains(".app/"))
        let srcExt = tmpDir.appendingPathComponent("src-ext", isDirectory: true)
        let dstExt = tmpDir.appendingPathComponent("dst-ext", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: srcExt.appendingPathComponent("host", isDirectory: true), withIntermediateDirectories: true)
        for (rel, body) in [
            ("manifest.json", "{\"version\":\"1\"}"),
            ("background.js", "// v1"),
            ("README.md", "# v1"),
            ("host/chukki-bridge-host.py", "#!/usr/bin/env python3\n# v1\n"),
        ] {
            try? body.data(using: .utf8)?.write(to: srcExt.appendingPathComponent(rel))
        }
        _ = ExtensionBridge.prepareExtensionFolder(from: srcExt, to: dstExt)
        // Update source and verify re-staging overwrites existing files cleanly.
        try? "// v2".data(using: .utf8)?.write(to: srcExt.appendingPathComponent("background.js"))
        let staged = ExtensionBridge.prepareExtensionFolder(from: srcExt, to: dstExt)
        let allCopied = ["manifest.json", "background.js", "README.md", "host/chukki-bridge-host.py"].allSatisfy {
            FileManager.default.fileExists(atPath: staged.appendingPathComponent($0).path)
        }
        let updated =
            (try? String(contentsOf: staged.appendingPathComponent("background.js"), encoding: .utf8)) == "// v2"
        let hostAttrs = try? FileManager.default.attributesOfItem(
            atPath: staged.appendingPathComponent("host/chukki-bridge-host.py").path)
        let perms = (hostAttrs?[.posixPermissions] as? NSNumber)?.intValue ?? 0
        ok(
            "prepareExtensionFolder mirrors extension files, overwrites updates, and sets host executable bit",
            staged == dstExt && allCopied && updated && (perms & 0o100) != 0)
    }
    bridge.stop()
    ok("ExtensionBridge cleans up socket on stop", !FileManager.default.fileExists(atPath: sockURL.path))
    ok("ExtensionBridge removes token file on stop", !FileManager.default.fileExists(atPath: bridge.tokenURL.path))

    // MARK: 3. Canvas setup for Switcher, Scenes, SmartRules, SplitFocus, and visual snapshots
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
        if !v.guideLayer.isHidden, v.guideLayer.opacity > 0.01 {
            c.saveGState()
            v.guideLayer.render(in: c)
            c.restoreGState()
        }
        if !v.dropBar.isHidden {  // Stack, Split or Swap, above the canvas
            c.saveGState()
            c.translateBy(x: v.dropBar.frame.minX, y: v.dropBar.frame.minY)
            v.dropBar.render(in: c)
            c.restoreGState()
        }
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
        v.places = [
            CGRect(x: 4000, y: 4000, width: 1440, height: 900),
            CGRect(x: 5500, y: 4000, width: 1440, height: 900),
        ]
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
        v.splits = []  // what an earlier canvas of this run saved
        v.piles = []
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
        if let sup = sw.field.superview,
            let icon = sup.subviews.compactMap({ $0 as? NSImageView }).first(where: {
                $0.frame.maxX <= sw.field.frame.minX + 1
            })
        {
            ok(
                "Switcher search field uses VerticallyCenteredTextFieldCell aligned with icon",
                sw.field.cell is VerticallyCenteredTextFieldCell
                    && abs(icon.frame.midY - sw.field.frame.midY) <= 0.5)
        } else {
            ok("Switcher leading search icon found", false)
        }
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
    // A scene on disk: its zones over a restart, and nothing of a private page (Scenes.swift).
    do {
        let (win, v, ts) = makeCanvas(theme: "Graphite")
        v.setZoneStore(CanvasZoneStore(defaults: MemoryDefaults()))
        _ = v.createZone(named: "Work", around: [ts[0]])
        ts[1].incognito = true
        ts[1].tabTitle = "Secret clinic"
        let url = tmpDir.appendingPathComponent("scenes-disk.json")
        _ = v.saveScene(named: "Disk", store: SceneStore(url: url))
        ok("a scene keeps its zones over a restart", SceneStore(url: url).scenes.first?.zones?.count == 1)
        let disk = String(decoding: (try? Data(contentsOf: url)) ?? Data(), as: UTF8.self)
        ok("a scene keeps no word of a private page", !disk.isEmpty && !disk.lowercased().contains("clinic"))
        let words = TileFingerprint(
            lastWindowID: 1, appName: nil, profile: nil, domain: "clinic.example", customName: nil,
            titleTokens: ["clinic"], incognito: true)
        let card = SceneTile(
            fingerprint: words, x: 0, y: 0, zoom: 1, width: 900, height: 600, colour: nil, customName: nil,
            pinnedLive: false, stackGroup: nil)
        let old = CanvasScene(
            id: "old", name: "Old", icon: "book", updatedAt: 1, camera: SavedCamera(scale: 1, offsetX: 0, offsetY: 0),
            tiles: [card])
        try? JSONEncoder().encode([old]).write(to: url)
        let read = SceneStore(url: url).scenes.first?.tiles.first?.fingerprint
        ok("a private page's words in an older scene are not read back", read?.titleTokens == [] && read?.domain == nil)
        win.contentView = nil
    }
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
    if let sc = scView.scenesPanel, let sup = sc.field.superview,
        let icon = sup.subviews.compactMap({ $0 as? NSImageView }).first(where: {
            $0.frame.maxX <= sc.field.frame.minX + 1
        })
    {
        ok(
            "Scenes input uses VerticallyCenteredTextFieldCell aligned with icon",
            sc.field.cell is VerticallyCenteredTextFieldCell
                && abs(icon.frame.midY - sc.field.frame.midY) <= 0.5)
    } else {
        ok("Scenes leading icon found", false)
    }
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
    for t in spTiles { t.region = CGRect(origin: CGPoint(x: 5000, y: 40), size: t.size) }
    spView.focusSplitPair(.even)
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    ok("SplitFocus enters 50/50 side-by-side mode", spView.splitPair?.ratio == .even && spView.splitSeam != nil)
    ok(
        "SplitFocus queues real browser resizes before setSize overwrites tile size",
        spTiles[0].want != nil && spTiles[1].want != nil)
    ok(
        "SplitFocus captures each half at its new size, not the old part stretched",
        spTiles[0].region?.size == spTiles[0].size && spTiles[1].region?.size == spTiles[1].size)
    let halves = [spTiles[0], spTiles[1]].map(\.layer.frame)
    // the picture's points across and down for a point of the tile: the same, or it is stretched
    let shape = { (t: Tile) in
        let r = t.layer.contentsRect
        return (r.width * t.size.width / t.layer.bounds.width) / (r.height * t.size.height / t.layer.bounds.height)
    }
    ok(
        "until the browsers answer, the halves do not overlap and no picture is stretched",
        halves[0].intersection(halves[1]).width < 1 && abs(shape(spTiles[0]) - 1) < 0.02
            && abs(shape(spTiles[1]) - 1) < 0.02)
    snap(spView, "\(dir)/nextgen-split-5050-dark.png")
    let (earlyWin, early, earlyTiles) = makeCanvas(theme: "Graphite")
    early.choose([earlyTiles[0].id, earlyTiles[1].id])
    early.focusSplitPair(.even)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    early.endSplitPair(animated: false)
    ok(
        "a split ended before the browsers answer goes back unstretched",
        earlyTiles[0].morphHold == nil && earlyTiles[1].morphHold == nil && abs(shape(earlyTiles[0]) - 1) < 0.02
            && abs(shape(earlyTiles[1]) - 1) < 0.02)
    earlyWin.contentView = nil
    let beforeSwapLeft = spView.splitPair?.left
    spView.swapSplitPair()
    ok("SplitFocus swap flips left and right tiles", spView.splitPair?.right == beforeSwapLeft)
    spView.setSplitRatio(.wideLeft)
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

    // MARK: 7b. A split is a stack of two that lie side by side (SplitFocus.swift)
    func half(_ v: CanvasView) -> (CGSize, CGSize) { (v.halves(.even).left, v.halves(.even).right) }
    func beside(_ a: CGRect, _ b: CGRect) -> Bool {
        b.minX >= a.maxX - 1 && b.minX - a.maxX < 12 && abs(a.maxY - b.maxY) < 2
    }
    /// What the browsers would answer: each window takes the size it was asked for, and sends no picture of it.
    func answer(_ v: CanvasView, _ ts: [Tile]) {
        for t in ts {
            guard let s = t.want else { continue }
            t.want = nil
            t.morphHold = nil
            t.sizing = nil
            v.setSize(t, size: s, centre: t.layer.position)
            v.fitPicture(t)
        }
        v.layPiles()
    }
    for theme in ["Graphite", "Paper"] {
        let tag = theme == "Graphite" ? "dark" : "light"
        let (win, v, ts) = makeCanvas(theme: theme)
        win.undoManager?.removeAllActions()
        let (a, b, c) = (ts[0], ts[1], ts[2])
        let at = v.centres()
        let view = v.cam
        // the left one held over the right one, the hand in the middle
        v.dragBegin(a)
        v.dragBy(
            CGPoint(x: (b.layer.position.x - a.layer.position.x) * v.cam.scale, y: 0), free: false,
            hand: v.cam.toView(b.layer.frame).applying(.init(translationX: b.layer.frame.width * v.cam.scale / 2, y: 0))
                .origin)
        ok("\(tag): a window held over another offers Split", v.target === b && v.dropBar.choice == .split)
        snap(v, "\(dir)/split-1-offer-\(tag).png")
        let frame = v.swapGhost.frame
        let over = v.cam.toView(b.layer.frame)
        for (d, name) in [(-over.width, "stack"), (over.width, "swap"), (0, "split")] {
            v.offer(CGPoint(x: over.midX + d, y: over.midY))
            if name != "split" { snap(v, "\(dir)/split-1-offer-\(name)-\(tag).png") }
        }
        v.dragEnd(free: false)
        ok(
            "\(tag): the drop makes one split, each window on its side, the view stays",
            v.piles == [[a.id, b.id]] && v.splits.count == 1 && v.splitPair == nil && v.cam == view)
        ok("\(tag): both are asked for half of the screen", a.want == half(v).0 && b.want == half(v).1)
        answer(v, [a, b])
        ok(
            "\(tag): where the frame said",
            abs(frame.midX - v.block(a).midX) < 3 && abs(frame.width - v.block(a).width) < 3)
        ok("\(tag): they lie side by side, tops in line", beside(a.layer.frame, b.layer.frame))
        ok(
            "\(tag): you see both, each with its name, and one handle",
            !b.layer.isHidden && !a.strip.isHidden && !b.strip.isHidden && b.opener?.isHidden != false
                && a.badge?.isHidden != false && a.opener != nil && !v.isHiddenCard(b))
        ok("\(tag): no window lies under it", !v.block(a).intersects(c.layer.frame))
        ok(
            "\(tag): no half's shadow falls on the other",
            [a, b].allSatisfy { t in
                let i = { (l: CALayer) in v.world.sublayers?.firstIndex { $0 === l } ?? -1 }
                return max(i(a.shadow), i(b.shadow)) < i(t.layer)
            })
        v.showOpeners(CGPoint(x: -1e4, y: -1e4))
        snap(v, "\(dir)/split-2-rest-\(tag).png")
        v.hover(b)
        v.layoutHover()
        ok("\(tag): pointed at, the ring is round both", v.halo.frame.contains(v.block(a)))
        snap(v, "\(dir)/split-3-hover-\(tag).png")
        v.hover(nil)

        let rest = [a.layer.frame, b.layer.frame]
        v.jump(to: b)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        ok(
            "\(tag): a tap on either half opens the split, that half has the keyboard",
            v.splitPair != nil && v.splitSeam != nil && v.focus === b)
        ok("\(tag): going in asks the browsers for nothing", a.want == nil && b.want == nil)
        let open = [a, b].map { v.cam.toView($0.layer.frame) }
        ok(
            "\(tag): open, it fills the screen at the windows' own size",
            open[0].minX == 0 && open[1].maxX == v.bounds.width && open[0].height == v.bounds.height && v.cam.scale == 1
                && a.zoom == 1)
        ok(
            "\(tag): what is kept while it is open is its place on the canvas",
            v.centres().filter { [a.id, b.id].contains($0.key) }.allSatisfy { k, p in
                let r = k == a.id ? rest[0] : rest[1]
                return abs(p.x - r.midX) < 2 && abs(p.y - r.midY) < 2
            })
        snap(v, "\(dir)/split-4-open-\(tag).png")
        let locked = v.cam
        if let e = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 60, wheel2: 60, wheel3: 0
        )
        .flatMap(NSEvent.init(cgEvent:)) {
            v.scrollWheel(with: e)
        }
        ok("\(tag): a scroll moves nothing in an open split", (v.steering?.to ?? v.cam) == locked && v.splitPair != nil)
        v.jump(to: a)
        ok("\(tag): the other half takes the keyboard, the split stays", v.splitPair != nil && v.focus === a)
        v.endSplitPair(stay: true)
        let out = [a, b].map { v.cam.toView($0.layer.frame) }
        ok(
            "\(tag): the way out starts from the same picture",
            zip(open, out).allSatisfy { abs($0.minX - $1.minX) < 3 && abs($0.width - $1.width) < 3 })
        ok(
            "\(tag): put back it is one thing at its place, not two windows",
            v.piles == [[a.id, b.id]] && v.splits.count == 1
                && zip(rest, [a, b]).allSatisfy {
                    abs($0.midX - $1.layer.position.x) < 2 && abs($0.width - $1.layer.frame.width) < 2
                })
        v.cam = v.allView()!
        v.apply()

        let p0 = [a, b].map(\.layer.position)
        v.dragBegin(b)
        v.dragBy(CGPoint(x: 0, y: -600 * v.cam.scale), free: true)
        v.dragEnd(free: true)
        ok(
            "\(tag): dragged by either half, both go",
            zip(p0, [a, b]).allSatisfy { abs($0.y - 600 - $1.layer.position.y) < 2 }
                && beside(a.layer.frame, b.layer.frame))
        for (kind, name) in [(Layout.grid, "grid"), (.fill, "fill"), (.around, "around")] {
            v.arrange(kind)
            v.layPiles()
            let boxes = [v.block(a), c.layer.frame, ts[3].layer.frame]
            ok(
                "\(tag): \(name) places it as one window",
                beside(a.layer.frame, b.layer.frame) && !boxes[0].insetBy(dx: 2, dy: 2).intersects(boxes[1])
                    && !boxes[0].insetBy(dx: 2, dy: 2).intersects(boxes[2]))
            if kind == .fill {
                ok("\(tag): Fill Screen gives both halves one scale", abs(v.ownZoom(a) - v.ownZoom(b)) < 0.01)
            }
            v.fly = nil
            v.cam = v.allView()!
            v.apply()
            snap(v, "\(dir)/split-5-\(name)-\(tag).png")
        }

        v.unstack(a)
        ok(
            "\(tag): Unstack gives two windows and their own sizes",
            v.piles.isEmpty && v.splits.isEmpty && a.want == CGSize(width: 1200, height: 780)
                && b.want == CGSize(width: 1200, height: 780))
        answer(v, [a, b])
        ok("\(tag): and room for them", !a.layer.frame.intersects(b.layer.frame))
        v.cam = v.allView()!
        v.apply()
        snap(v, "\(dir)/split-6-unstacked-\(tag).png")
        win.undoManager?.undo()
        ok(
            "\(tag): Undo makes the split again",
            v.splits.count == 1 && v.piles == [[a.id, b.id]] && a.want == half(v).0)
        answer(v, [a, b])
        ok("\(tag): side by side again", beside(a.layer.frame, b.layer.frame))
        while win.undoManager?.canUndo == true { win.undoManager?.undo() }
        answer(v, [a, b])
        ok(
            "\(tag): and Undo to the start leaves every window where it was",
            v.splits.isEmpty && v.piles.isEmpty
                && at.allSatisfy { id, p in
                    v.tiles[id].map { hypot($0.layer.position.x - p.x, $0.layer.position.y - p.y) < 3 } == true
                })

        // a third card, a card torn off and a closed window all end it
        _ = v.makeSplit(a, b, mid: a.layer.position)
        answer(v, [a, b])
        // a start: a half is as high as the screen, a window under its title is not
        let high = [0, 0, 0, 1, 800, Double(CanvasView.tileSize.height)]
        ok(
            "\(tag): a half comes back from a start at its full height, another window under its title",
            v.savedSize(high, of: a.id).height == CanvasView.tileSize.height
                && v.savedSize(high, of: c.id).height == CanvasView.workSize.height)
        v.stack([c], onto: a)
        ok(
            "\(tag): with a third card it is a stack, not a split",
            v.splits.isEmpty && v.piles.first?.count == 3 && a.want?.width == 1200)
        v.unstack(c)
        answer(v, ts)
        _ = v.makeSplit(a, b, mid: a.layer.position)
        answer(v, [a, b])
        v.dragBegin(b, tear: true)
        v.dragBy(CGPoint(x: 400, y: -400), free: true)
        v.dragEnd(free: true)
        ok(
            "\(tag): a half pulled out ends it",
            v.splits.isEmpty && v.piles.isEmpty && a.want?.width == 1200 && b.want?.width == 1200)
        win.contentView = nil
    }
    // A scene puts splits and stacks back as they lay (Scenes.swift).
    do {
        let (win, v, ts) = makeCanvas(theme: "Graphite")
        win.undoManager?.removeAllActions()
        let store = SceneStore(url: tmpDir.appendingPathComponent("scenes-split.json"))
        let (a, b) = (ts[0], ts[1])  // the left one is the weaker match, so not the first by score
        let own = [a.size, b.size]
        _ = v.makeSplit(a, b, mid: .zero)
        answer(v, ts)
        let split = v.saveScene(named: "Split", store: store)
        v.applyScene(split)
        answer(v, ts)
        ok("a scene puts a split back as a split, each window on its side", v.split(of: a)?.left == a.id)
        ok(
            "a scene keeps a split window's own size, not the half's",
            split.tiles.prefix(2).map(\.width) == own.map { Double($0.width) })
        v.unstack(a)
        answer(v, ts)
        v.applyScene(split)
        answer(v, ts)
        let back = v.split(of: a)
        ok(
            "a split taken apart since comes back, with each window's own size behind it",
            back?.left == a.id && back?.leftWas == own[0] && back?.rightWas == own[1])
        v.piles = [[ts[2].id, ts[0].id, ts[1].id]]
        v.setSplits([])
        v.settlePiles()
        let three = v.saveScene(named: "Three", store: store)
        v.applyScene(three)
        ok("a scene keeps the order of a stack, the top card on top", v.piles == [[ts[2].id, ts[0].id, ts[1].id]])
        win.contentView = nil
    }
    // Undo of a scene or of Smart Rules under an open stack (Scenes.swift, SmartRules.swift).
    do {
        let (win, v, ts) = makeCanvas(theme: "Graphite")
        win.undoManager?.removeAllActions()
        v.piles = [[ts[0].id, ts[1].id]]
        v.settlePiles()
        v.applyScene(v.saveScene(named: "Open", store: SceneStore(url: tmpDir.appendingPathComponent("open.json"))))
        v.fanOut(ts[0])
        var open = v.fan != nil
        win.undoManager?.undo()
        ok("Undo of a scene closes an open stack first", open && v.fan == nil && v.shade.isHidden)
        win.contentView = nil
        let (win2, v2, ts2) = makeCanvas(theme: "Graphite")
        win2.undoManager?.removeAllActions()
        v2.piles = [[ts2[0].id, ts2[1].id]]
        v2.settlePiles()
        v2.applySmartRules(store: rulesStore)  // a pin and colours: a step to undo
        v2.fanOut(ts2[0])
        open = v2.fan != nil
        win2.undoManager?.undo()
        ok("Undo of Smart Rules closes an open stack first", open && v2.fan == nil && v2.shade.isHidden)
        win2.contentView = nil
    }
    // Escape in a window drag, and a window that closes in your hand (Guides.swift).
    do {
        let esc = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape))!
        /// a is held over b, the hand in the middle or at b's right edge
        func over(_ v: CanvasView, _ a: Tile, _ b: Tile, right: Bool = false) {
            let on = v.cam.toView(b.layer.frame)
            v.dragBy(
                CGPoint(x: (b.layer.position.x - a.layer.position.x) * v.cam.scale, y: 0), free: false,
                hand: CGPoint(x: on.midX + (right ? on.width : 0), y: on.midY))
        }
        let (win, v, ts) = makeCanvas(theme: "Graphite")
        win.undoManager?.removeAllActions()
        let (a, b) = (ts[0], ts[1])
        var (home, was) = (a.layer.position, b.layer.position)
        v.dragBegin(a)
        over(v, a, b)
        let aimed = v.target === b
        v.keyDown(with: esc)
        ok(
            "Escape in a drag drops nothing and puts the window back",
            aimed && v.drag == nil && v.piles.isEmpty && a.layer.position == home && b.layer.position == was)
        v.piles = [[a.id, b.id]]
        v.settlePiles()
        v.dragBegin(b, tear: true)
        v.dragBy(CGPoint(x: 500, y: 300), free: false)
        let torn = v.drag?.torn == true
        v.keyDown(with: esc)
        ok("Escape after a card came off its stack puts it back", torn && v.piles == [[a.id, b.id]])
        win.contentView = nil
        let (win2, v2, ts2) = makeCanvas(theme: "Graphite")
        let (c, d) = (ts2[0], ts2[1])
        (home, was) = (c.layer.position, d.layer.position)
        v2.dragBegin(c)
        over(v2, c, d, right: true)
        v2.forget(c)
        over(v2, c, d, right: true)
        v2.dragEnd(free: false)
        ok("a window that closes in your hand moves no other", d.layer.position == was && v2.piles.isEmpty)
        win2.contentView = nil
    }
    // Undo after one half of a split closed (Stacks.swift).
    do {
        let (win, v, ts) = makeCanvas(theme: "Graphite")
        win.undoManager?.removeAllActions()
        v.launchIDs = []  // none of these is a window of a last run, still on its way
        _ = v.makeSplit(ts[0], ts[1], mid: .zero)
        answer(v, ts)
        v.unstack(ts[0])
        answer(v, ts)
        v.forget(ts[1])
        win.undoManager?.undo()
        ok("Undo of Separate with one window gone asks nothing of the other", ts[0].want == nil && v.piles.isEmpty)
        win.contentView = nil
    }
    // MARK: 7c. A drop: each thing you can hold over each thing it can lie on, each choice, and Undo
    do {
        enum Held: String, CaseIterable {
            case window = "a window"
            case stack = "a stack"
            case split = "a split"
            case card = "a card out of a stack"
            case half = "a half out of a split"
        }
        enum Under: String, CaseIterable {
            case window = "a window"
            case stack = "a stack"
            case left = "the left half"
            case right = "the right half"
        }
        let (win, v, first) = makeCanvas(theme: "Graphite")
        var ts = first
        for i in 4..<6 {
            let t = v.add(
                id: CGWindowID(201 + i), window: nil2(), size: CGSize(width: 1000, height: 700),
                centre: CGPoint(x: 0, y: 4000), appearing: false)
            t.layer.contents = mockup(i % 4, t.size)
            t.staged = true
            ts.append(t)
        }
        let (h0, h1, u0, u1) = (ts[0], ts[1], ts[2], ts[3])  // held: h0 (h1 its mate); under: u0 (u1 its mate)
        let spots = [(0, 0), (1700, 0), (0, -3000), (1700, -3000), (6000, 0), (6000, -3000)]
        func sum(_ ps: [[CGWindowID]]) -> Set<Set<CGWindowID>> { Set(ps.map(Set.init)) }
        for held in Held.allCases {
            for under in Under.allCases {
                for d in Drop.allCases {
                    let what = "\(held.rawValue) on \(under.rawValue), \(d.title)"
                    v.piles = []
                    v.setSplits([])
                    v.fitted = [:]
                    v.cells = [:]
                    for (t, c) in zip(ts, spots) {
                        t.want = nil
                        t.sizing = nil
                        v.setSize(
                            t, size: CGSize(width: 1000, height: 700), zoom: 1, centre: CGPoint(x: c.0, y: c.1))
                    }
                    win.undoManager?.removeAllActions()
                    if held == .stack || held == .card { v.stack([h0], onto: h1) }
                    if held == .split || held == .half { _ = v.makeSplit(h0, h1, mid: h0.layer.position) }
                    if under == .stack { v.stack([u0], onto: u1) }
                    if under == .left { _ = v.makeSplit(u0, u1, mid: u0.layer.position) }
                    if under == .right { _ = v.makeSplit(u1, u0, mid: u0.layer.position) }
                    answer(v, ts)
                    win.undoManager?.removeAllActions()
                    v.cam = v.allView()!
                    v.apply()
                    let (piles, splits, at, zooms) = (v.piles, v.splits, v.centres(), v.zooms())
                    let (blockH, blockU) = (v.block(h0), v.block(u0))
                    let tear = held == .card || held == .half
                    let one = held != .stack && held != .split
                    let onSplit = under == .left || under == .right

                    let k = v.cam.scale
                    let (p, q) = (h0.layer.position, u0.layer.position)
                    v.dragBegin(h0, tear: tear)
                    let hand = v.cam.toView(CGRect(origin: q, size: .zero)).origin
                    // in two steps: a card is out of its stack after the first
                    for f in [0.5, 0.5] {
                        v.dragBy(CGPoint(x: (q.x - p.x) * k * f, y: (q.y - p.y) * k * f), free: false, hand: hand)
                    }
                    let offered: [Drop] = onSplit || held == .split ? [.stack, .swap] : Drop.allCases
                    // a whole thing is about the left half, which stands for both
                    let got =
                        v.target === (!one && under == .right ? u1 : u0) && v.dropBar.parts == offered
                        && !v.dropBar.isHidden
                    ok("\(what): the bar offers \(offered.map(\.title).joined(separator: ", "))", got)
                    guard v.target != nil, offered.contains(d) else {
                        v.dragEnd(free: true)
                        continue
                    }
                    v.offer(
                        CGPoint(
                            x: v.dropBar.position.x
                                + DropBar.part.width
                                * (CGFloat(offered.firstIndex(of: d)!) - CGFloat(offered.count - 1) / 2), y: hand.y))
                    ok("\(what): is lit", v.dropBar.choice == d)
                    let ghost = v.swapGhost.frame
                    if k > 0, held == .window || held == .split || held == .card {
                        snap(v, "\(dir)/drop-\(held)-\(under)-\(d).png")
                    }
                    v.dragEnd(free: false)
                    answer(v, ts)

                    let (H, U, M, N) = (h0.id, u0.id, h1.id, u1.id)
                    var want: [Set<CGWindowID>] = []
                    var pairs: [Set<CGWindowID>] = []
                    switch d {
                    case .stack:
                        want = [Set([H, U] + (one ? [] : [M]) + (under == .window ? [] : [N]))]
                    case .split:
                        want = [[H, U]]
                        pairs = want
                    case .swap where one && onSplit:
                        want = [[H, N]]
                        pairs = want
                    case .swap:
                        want = (one ? [] : [[H, M]]) + (under == .window ? [] : [[U, N]])
                        pairs = (held == .split ? [[H, M]] : []) + (onSplit ? [[U, N]] : [])
                    }
                    ok(
                        "\(what): the right windows are together",
                        sum(v.piles) == Set(want) && Set(v.splits.map { Set($0.pile) }) == Set(pairs))
                    ok(
                        "\(what): each half lies beside the other",
                        v.splits.allSatisfy { p in
                            beside(v.tiles[p.left]!.layer.frame, v.tiles[p.right]!.layer.frame)
                        })
                    let sizes = Set(v.splits.flatMap(\.pile))
                    ok(
                        "\(what): halves have the size of a half, all others their own",
                        ts.allSatisfy {
                            sizes.contains($0.id)
                                ? $0.size.height == v.bounds.height : $0.size == CGSize(width: 1000, height: 700)
                        })
                    if d == .swap {
                        ok(
                            "\(what): what leaves goes where the frame said",
                            abs(ghost.midX - v.block(u0).midX) < 3 && abs(ghost.midY - v.block(u0).midY) < 3
                                && abs(ghost.width - v.block(u0).width) < 3)
                        let r = v.block(h0)
                        ok(
                            "\(what): what you held lies in its place",
                            blockU.insetBy(dx: -3, dy: -3).contains(r)
                                || (one && onSplit && r.width <= blockU.width + 3))
                        if !tear {
                            ok(
                                "\(what): and it lies in the place you took from",
                                blockH.insetBy(dx: -3, dy: -3).contains(v.block(u0)))
                        }
                    }
                    let tops = ts.filter { !v.isHiddenCard($0) }
                    ok(
                        "\(what): no window lies on another",
                        tops.allSatisfy { a in
                            tops.allSatisfy { b in
                                a === b
                                    || !a.layer.frame.insetBy(dx: 3, dy: 3).intersects(
                                        b.layer.frame.insetBy(dx: 3, dy: 3))
                            }
                        })
                    win.undoManager?.undo()
                    answer(v, ts)
                    ok(
                        "\(what): Undo puts all of it back",
                        v.piles == piles && v.splits == splits
                            && v.zooms().allSatisfy { id, z in abs(z - zooms[id]!) < 0.01 }
                            && v.centres().allSatisfy { id, p in hypot(p.x - at[id]!.x, p.y - at[id]!.y) < 3 })
                    win.undoManager?.redo()
                    answer(v, ts)
                    ok("\(what): and Redo does it again", sum(v.piles) == Set(want))
                }
            }
        }
        // between the halves the bar goes along with your hand, and stays with one at the line
        v.piles = []
        v.setSplits([])
        _ = v.makeSplit(u0, u1, mid: u0.layer.position)
        answer(v, ts)
        v.cam = v.allView()!
        v.apply()
        let line = v.cam.toView(u1.layer.frame).minX
        v.dragBegin(h0)
        let box = v.block(u0)
        for (x, half, name) in [
            (-40.0, u0, "left of the line it is the left one"), (3, u0, "a hand at the line changes nothing"),
            (12, u1, "past it, the right one"), (-3, u1, "and nothing on the way back"),
        ] {
            v.aim(box, skip: [h0], hand: CGPoint(x: line + x, y: 0))
            ok("a window over a split: \(name)", v.target === half)
        }
        v.aim(nil, skip: [])
        v.dragEnd(free: true)
        ok(
            "what you aim at comes to rest at its own size",
            [u0, u1].allSatisfy { CATransform3DIsIdentity($0.layer.transform) })
        // the keyboard's way: the same choices in the menus
        let stackIt = #selector(CanvasView.stackWithItem(_:))
        let swapIt = #selector(CanvasView.swapWithItem(_:))
        let splitIt = #selector(CanvasView.splitWithItem(_:))
        ok(
            "the menus offer a split what a drop does",
            v.stackItems(for: u0, stackIt).count == 4 && v.stackItems(for: u0, swapIt).count == 4
                && v.stackItems(for: u0, splitIt).isEmpty && v.stackItems(for: h0, swapIt).count == 5
                && v.stackItems(for: h0, splitIt).count == 3)
        v.swapWithItem(v.stackItems(for: h0, swapIt).first { $0.representedObject as? CGWindowID == u1.id }!)
        ok("Swap With takes the place of that half", v.splits.map(\.pile) == [[u0.id, h0.id]])
        answer(v, ts)

        v.openSplit(v.splits[0], on: u0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let open = v.splitPair != nil
        v.stackWithItem(v.stackItems(for: u0, stackIt).first { $0.representedObject as? CGWindowID == h1.id }!)
        ok(
            "Stack With in an open split closes it",
            open && v.splitPair == nil && v.splitSeam == nil && v.piles.map(\.count) == [3])
        answer(v, ts)
        win.undoManager?.undo()
        answer(v, ts)
        ok("and Undo makes the split again", v.splits.map(\.pile) == [[u0.id, h0.id]] && v.splitPair == nil)

        // Regression checks + visual verification shots for drag-drop target selection, clamped DropBar hit zones,
        // whole-split drag snapping/targeting, and companion strip hiding.
        do {
            let savedToolbarPlace = UserDefaults.standard.string(forKey: "toolbarPlace")
            UserDefaults.standard.set("Top", forKey: "toolbarPlace")
            defer {
                if let savedToolbarPlace {
                    UserDefaults.standard.set(savedToolbarPlace, forKey: "toolbarPlace")
                } else {
                    UserDefaults.standard.removeObject(forKey: "toolbarPlace")
                }
            }
            let (dw, dv, _) = makeCanvas(theme: "Midnight")
            defer { dw.contentView = nil }
            dv.layoutToolbar()
            for id in Array(dv.tiles.keys) { if let t = dv.tiles[id] { dv.forget(t) } }
            dv.piles = []
            dv.setSplits([])
            let topLeft = dv.add(
                id: 9750, window: nil2(), size: CGSize(width: 600, height: 380), centre: CGPoint(x: 340, y: 660),
                appearing: false)
            let topMid = dv.add(
                id: 9751, window: nil2(), size: CGSize(width: 600, height: 380), centre: CGPoint(x: 980, y: 660),
                appearing: false)
            let topRight = dv.add(
                id: 9752, window: nil2(), size: CGSize(width: 600, height: 380), centre: CGPoint(x: 1620, y: 660),
                appearing: false)
            let botLeft = dv.add(
                id: 9753, window: nil2(), size: CGSize(width: 920, height: 540), centre: CGPoint(x: 500, y: 120),
                appearing: false)
            let botRight = dv.add(
                id: 9754, window: nil2(), size: CGSize(width: 920, height: 540), centre: CGPoint(x: 1460, y: 120),
                appearing: false)
            let labels = ["Left Window", "Center Window", "Right Window", "Bottom Left", "Dragged Wide"]
            for (idx, t) in [topLeft, topMid, topRight, botLeft, botRight].enumerated() {
                t.tabTitle = labels[idx]
                t.layer.contents = mockup(idx, t.size)
                dv.layoutStrip(t)
            }
            dv.raise(topLeft)  // Give topLeft higher z-order than topMid
            dv.cam = dv.allView()!
            dv.apply()
            let midView = dv.cam.toView(topMid.layer.frame)
            let dragFrom = botRight.layer.position
            let dragTo = CGPoint(x: 820, y: 550)  // ~87% over topMid, ~45% over topLeft
            dv.dragBegin(botRight)
            dv.dragBy(
                CGPoint(x: (dragTo.x - dragFrom.x) * dv.cam.scale, y: (dragTo.y - dragFrom.y) * dv.cam.scale),
                free: false, hand: CGPoint(x: midView.midX, y: midView.midY))
            ok(
                "wide tile dragged over middle tile targets middle (not higher-z-order left) and centers DropBar on middle",
                dv.target === topMid && !dv.dropBar.isHidden && dv.dropBar.choice == .split
                    && abs(dv.dropBar.position.x - midView.midX.rounded()) <= 1
                    && dv.dropBar.shadowPath != nil)
            snap(dv, "\(dir)/drag-overlap-middle.png")
            dv.dragEnd(free: true)

            // Clamped DropBar near left screen edge keeps all 3 hit zones aligned with the visible pill.
            dv.put(botRight, CGPoint(x: 1460, y: 120))
            dv.cam = Camera(scale: 1.0, offset: CGPoint(x: -540, y: 20))
            dv.apply()
            let edgeStart = botRight.layer.position
            dv.dragBegin(botRight)
            dv.dragBy(
                CGPoint(
                    x: (topLeft.layer.position.x - edgeStart.x) * dv.cam.scale,
                    y: (topLeft.layer.position.y - edgeStart.y) * dv.cam.scale),
                free: false, hand: CGPoint(x: 130, y: 700))
            let barPos = dv.dropBar.position
            dv.offer(CGPoint(x: barPos.x, y: barPos.y))
            let midSplit = dv.dropBar.choice == .split
            dv.offer(CGPoint(x: barPos.x - 30, y: barPos.y))
            let midInnerSplit = dv.dropBar.choice == .split
            dv.offer(CGPoint(x: barPos.x - DropBar.part.width, y: barPos.y))
            let leftStack = dv.dropBar.choice == .stack
            dv.offer(CGPoint(x: barPos.x + DropBar.part.width, y: barPos.y))
            let rightSwap = dv.dropBar.choice == .swap
            dv.offer(CGPoint(x: barPos.x, y: barPos.y))
            ok(
                "clamped DropBar at left screen edge aligns Stack/Split/Swap hit zones to visible pill",
                dv.target === topLeft && dv.dropBar.parts == Drop.allCases && midSplit && midInnerSplit && leftStack
                    && rightSwap)
            snap(dv, "\(dir)/drag-edge-clamp.png")
            dv.dragEnd(free: true)

            // Target near top-center floating toolbar clamps DropBar cleanly below the toolbar.
            dv.put(botRight, CGPoint(x: 1460, y: 120))
            dv.cam = Camera(
                scale: 1.0, offset: CGPoint(x: 720 - topMid.layer.position.x, y: 880 - topMid.layer.position.y))
            dv.apply()
            dv.dragBegin(botRight)
            dv.dragBy(
                CGPoint(
                    x: (topMid.layer.position.x - botRight.layer.position.x) * dv.cam.scale,
                    y: (topMid.layer.position.y - botRight.layer.position.y) * dv.cam.scale),
                free: false, hand: CGPoint(x: 720, y: 840))
            let topBarPos = dv.dropBar.position
            let clearOfTopBar: Bool = {
                guard let bar = dv.toolbar, !bar.isHidden, bar.alphaValue > 0.01, bar.frame.minY > dv.bounds.height / 2
                else { return false }
                return topBarPos.y + dv.dropBar.bounds.height / 2 + 8 <= bar.frame.minY + 1
            }()
            ok(
                "DropBar over a top-edge tile clamps cleanly below the visible floating toolbar",
                dv.target === topMid && !dv.dropBar.isHidden && clearOfTopBar)
            snap(dv, "\(dir)/drag-toolbar-clamp.png")
            dv.dragEnd(free: true)

            // Whole-split drag targets a tile covered by the right half and hides title strips under both halves.
            dv.put(botRight, CGPoint(x: 1460, y: 120))
            let sLeft = dv.add(
                id: 9755, window: nil2(), size: CGSize(width: 480, height: 360), centre: CGPoint(x: 760, y: 120),
                appearing: false)
            let sRight = dv.add(
                id: 9756, window: nil2(), size: CGSize(width: 480, height: 360), centre: CGPoint(x: 1260, y: 120),
                appearing: false)
            for (idx, t) in [sLeft, sRight].enumerated() {
                t.tabTitle = idx == 0 ? "Split Left" : "Split Right"
                t.layer.contents = mockup(idx + 5, t.size)
                dv.layoutStrip(t)
            }
            _ = dv.makeSplit(sLeft, sRight, mid: CGPoint(x: 1010, y: 120), zoom: 1)
            answer(dv, [sLeft, sRight])
            dv.cam = Camera(scale: 0.45, offset: CGPoint(x: 240, y: 240))
            dv.apply()
            let stripVisibleBefore = topRight.strip.opacity == 1
            let rightStart = sRight.layer.position
            let targetPos = topRight.layer.position
            dv.dragBegin(sLeft)
            dv.dragBy(
                CGPoint(x: (targetPos.x - rightStart.x) * dv.cam.scale, y: (targetPos.y - rightStart.y) * dv.cam.scale),
                free: false, hand: dv.cam.toView(topRight.layer.frame).origin)
            let splitRightHit = dv.target === topRight && !dv.dropBar.isHidden
            let rightCompanionHidStrip = topRight.strip.opacity == 0
            ok(
                "dragging a split pair targets a tile under its right half and fades title strips under companion mates",
                stripVisibleBefore && splitRightHit && rightCompanionHidStrip)
            snap(dv, "\(dir)/drag-split-right-half.png")
            dv.dragEnd(free: true)
            ok("title strip restores when split drag ends", topRight.strip.opacity == 1)

            // PageFilm enter/wait/close visual verification: aspect-locked film layer, black-alone enter when
            // videoPart is null, and covered exit that survives page = nil when started early.
            if let surf = IOSurface(properties: [
                .width: 960, .height: 600, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
            ]) {
                surf.lock(options: [], seed: nil)
                let ptr = surf.baseAddress.assumingMemoryBound(to: UInt8.self)
                let bpr = surf.bytesPerRow
                for y in 0..<600 {
                    for x in 0..<960 {
                        let o = y * bpr + x * 4
                        let inVideo = x >= 60 && x < 720 && y >= 70 && y < 440
                        ptr[o] = inVideo ? UInt8((x * 200) / 960 + 40) : 26
                        ptr[o + 1] = inVideo ? UInt8((y * 180) / 600 + 30) : 24
                        ptr[o + 2] = inVideo ? 210 : 28
                        ptr[o + 3] = 255
                    }
                }
                surf.unlock(options: [], seed: nil)
                let vt = dv.add(
                    id: 9757, window: nil2(), size: CGSize(width: 960, height: 600), centre: CGPoint(x: 0, y: 0),
                    appearing: false)
                vt.layer.contents = surf
                vt.videoPart = CGRect(x: 60.0 / 960, y: 70.0 / 600, width: 660.0 / 960, height: 370.0 / 600)
                dv.cam = dv.tileView(vt)
                dv.apply()
                dv.openFilm(vt)
                let openedCover = dv.pageCover
                let openCurtainOk =
                    openedCover?.closing == false && openedCover?.layer?.zPosition == 7
                    && openedCover?.black.backgroundColor == .black
                openedCover?.wait(2.0)
                CATransaction.flush()
                snap(dv, "\(dir)/pagefilm-wait.png")
                dv.pageCover?.removeFromSuperview()
                dv.pageCover = nil
                // Null videoPart: enter shows pure black curtain at zPosition 7 with zero crop ghosting.
                vt.videoPart = .null
                dv.openFilm(vt)
                let blackAloneEnter =
                    dv.pageCover != nil && dv.pageCover?.black.backgroundColor == .black
                    && dv.pageCover?.layer?.zPosition == 7
                dv.pageCover?.removeFromSuperview()
                dv.pageCover = nil
                dv.page = (vt.id, vt.size, false)
                dv.closeFilm(vt)
                let earlyCloseCover = dv.pageCover
                dv.page = nil  // Must NOT tear down an active closing cover
                let closeSurvivesPageNil =
                    earlyCloseCover?.closing == true && dv.pageCover === earlyCloseCover
                    && earlyCloseCover?.layer?.zPosition == 7 && earlyCloseCover?.black.backgroundColor == .black
                dv.pageCover?.removeFromSuperview()
                dv.pageCover = nil
                ok(
                    "PageFilm uses pure cinema black curtain at zPosition 7 on enter/exit and preserves early exit cover across page = nil",
                    openCurtainOk && blackAloneEnter && closeSurvivesPageNil)
            }
        }

        // a lock says no at the drop: the card is back in its stack, which looks as before
        v.piles = []
        v.setSplits([])
        v.stack([h0], onto: h1)
        answer(v, ts)
        v.setLock([.sizes])
        v.dragBegin(h0, tear: true)
        let gap = CGPoint(x: u0.layer.position.x - h0.layer.position.x, y: u0.layer.position.y - h0.layer.position.y)
        for _ in 0..<2 {
            v.dragBy(
                CGPoint(x: gap.x * v.cam.scale / 2, y: gap.y * v.cam.scale / 2), free: false,
                hand: v.cam.toView(CGRect(origin: u0.layer.position, size: .zero)).origin)
        }
        let lit = v.dropBar.choice == .split && !v.dropBar.isHidden
        v.dragEnd(free: false)
        ok(
            "a card that a lock sends back is in its stack, with the badge and the handle",
            lit && v.piles == [[h0.id, h1.id]] && h0.badge?.isHidden == false && h0.opener != nil)
        v.setLock([])

        // half of what you aim at closes: the other one is not left smaller
        v.piles = []
        v.setSplits([])
        _ = v.makeSplit(u0, u1, mid: u0.layer.position)
        v.stack([h0], onto: h1)
        answer(v, ts)
        v.dragBegin(h0)
        v.aim(v.block(u0), skip: [h0, h1])
        let small = !CATransform3DIsIdentity(u1.layer.transform)
        v.forget(u0)
        ok(
            "a half that closes under your hand leaves the other at its size",
            small && CATransform3DIsIdentity(u1.layer.transform) && v.target == nil)
        v.dragEnd(free: true)
        win.contentView = nil
    }
    // MARK: 7d. Hide in an open split, and what the menus of a split and a stack offer
    for theme in ["Graphite", "Paper"] {
        let tag = theme == "Graphite" ? "dark" : "light"
        let (win, v, ts) = makeCanvas(theme: theme)
        win.undoManager?.removeAllActions()
        let (a, b, c, d) = (ts[0], ts[1], ts[2], ts[3])
        _ = v.makeSplit(a, b, .wideLeft, mid: a.layer.position)
        answer(v, [a, b])
        func lines(_ t: Tile) -> [String] { v.tileMenu(t).items.map(\.title) }
        func line(_ t: Tile, _ s: String) -> NSMenuItem? { v.tileMenu(t).items.first { $0.title == s } }
        func pick(_ i: NSMenuItem?) { i.map { _ = v.perform($0.action, with: $0) } }

        ok(
            "\(tag): a half's menu has one Open Split, Swap Sides and Separate",
            lines(a).filter { $0 == "Open Split" }.count == 1 && lines(a).contains("Swap Sides")
                && lines(a).contains(Copy.Strip.separate) && !lines(a).contains(Copy.Strip.unstack)
                && !lines(a).contains(Copy.key("fit").title) && !lines(a).contains(Copy.key("focus").title)
                && !lines(a).contains(Copy.Strip.takeOut))
        ok(
            "\(tag): a single window's menu stays as it was",
            lines(c).contains(Copy.key("fit").title) && !lines(c).contains("Swap Sides")
                && !lines(c).contains(Copy.Strip.wholeStack))

        // the eye on a narrow half
        let cam = v.cam
        v.cam.scale = 240 / a.layer.bounds.width
        v.apply()
        v.layoutLabel(a)
        ok("\(tag): at 240 points a half has its eye", !a.hideMark.isHidden && a.focusMark.isHidden)
        v.cam.scale = 240 / c.layer.bounds.width
        v.layoutLabel(c)
        ok("\(tag): a single window of that width has the focus mark", c.hideMark.isHidden && !c.focusMark.isHidden)
        v.cam = cam
        v.apply()

        // the sides change on the canvas
        let (room, at, splits) = (v.block(a), v.centres(), v.splits)
        pick(line(b, "Swap Sides"))
        answer(v, [a, b])
        ok(
            "\(tag): Swap Sides turns a split on the canvas, in its place",
            v.splits.map(\.pile) == [[b.id, a.id]] && beside(b.layer.frame, a.layer.frame)
                && abs(v.block(a).midX - room.midX) < 3 && abs(v.block(a).midY - room.midY) < 3)
        ok("\(tag): the wide side stays the left one", b.size.width > a.size.width)
        ok("\(tag): Undo names it", win.undoManager?.undoMenuItemTitle == "Undo Swap Sides")
        win.undoManager?.undo()
        answer(v, [a, b])
        ok(
            "\(tag): and Undo turns it back",
            v.splits == splits && v.centres().allSatisfy { id, p in hypot(p.x - at[id]!.x, p.y - at[id]!.y) < 3 })

        v.setLock([.sizes])
        v.swapSplitPair(of: a)
        ok("\(tag): with sizes locked an uneven split keeps its sides", v.splits == splits && a.want == nil)
        v.setLock([])
        v.page = (a.id, a.size, true)
        v.swapSplitPair(of: a)
        ok("\(tag): nor does it turn under a page in full screen", v.splits == splits && a.want == nil)
        v.page = nil
        v.hold = holdStep(v.hold, .enter(a))
        v.swapSplitPair(of: a)
        ok("\(tag): the pointer comes out of a window before it moves", v.inside == nil && v.splits != splits)
        win.undoManager?.undo()
        answer(v, [a, b])

        // the bar of an open split
        v.openSplit(v.splits[0], on: a)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let seam = v.splitSeam!
        func buttons() -> [Press] { seam.subviews.flatMap(\.subviews).compactMap { $0 as? Press } }
        func button(_ tip: String) -> Press? { buttons().first { $0.toolTip == tip } }
        func inSeam(_ b: Press) -> NSRect { b.convert(b.bounds, to: seam) }
        let visibleButtons = buttons().filter { !$0.isHidden }
        ok(
            "\(tag): each button on the bar says what it does",
            buttons().count == 10 && visibleButtons.count == 6 && button(Copy.Tip.more) != nil
                && buttons().allSatisfy { !($0.toolTip ?? "").isEmpty }
                && visibleButtons.allSatisfy { b in
                    visibleButtons.allSatisfy { $0 === b || !inSeam(b).intersects(inSeam($0)) }
                })
        let (left, right) = (button("Hide the left window")!, button("Hide the right window")!)
        let bar = left.superview!
        ok(
            "\(tag): the eyes are as far from the line on both sides",
            left.isHidden && right.isHidden && abs(bar.frame.width - 164) < 0.5
                && abs(bar.frame.midX - seam.bounds.midX) < 0.5)
        seam.pointer(at: NSPoint(x: seam.bounds.midX, y: seam.bounds.midY))
        bar.alphaValue = 1
        snap(v, "\(dir)/split-7-bar-\(tag).png")
        left.fire()
        ok(
            "\(tag): the left eye hides the left window alone, the split stays open",
            v.isConcealed(a) && !v.isConcealed(b) && v.splitPair != nil && left.toolTip == "Show the left window"
                && left.ground != nil && right.ground == nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        bar.alphaValue = 1
        snap(v, "\(dir)/split-8-hidden-\(tag).png")
        v.swapSplitPair()
        ok(
            "\(tag): the eyes go with the windows when they change sides",
            right.toolTip == "Show the right window" && left.toolTip == "Hide the left window")
        v.toggleConcealed([a])
        ok("\(tag): shown another way, the eye knows", right.toolTip == "Hide the right window")
        v.endSplitPair(animated: false)

        // a stack: one card out, or all of them
        v.unstack(a)
        answer(v, ts)
        v.stack([a, b], onto: c)
        let piles = v.piles
        let spot = a.layer.position
        ok(
            "\(tag): a stack of three offers Take Out, Unstack and Whole Stack",
            lines(a).contains(Copy.Strip.takeOut) && lines(a).contains(Copy.Strip.unstack)
                && line(a, Copy.Strip.wholeStack)?.submenu?.items.map(\.title) == [
                    "Hide Contents", "Copy 3 Links", "Move 3 Windows Out of Chukki", "Close 3 Windows",
                ])
        pick(line(a, Copy.Strip.wholeStack)?.submenu?.items[0])
        ok("\(tag): Whole Stack hides all its cards", [a, b, c].allSatisfy(v.isConcealed) && !v.isConcealed(d))
        ok(
            "\(tag): and then shows them",
            line(a, Copy.Strip.wholeStack)?.submenu?.items[0].title == Copy.Strip.reveal)
        pick(line(a, Copy.Strip.wholeStack)?.submenu?.items[0])
        ok("\(tag): all of them", ![a, b, c].contains(where: v.isConcealed))
        for (t, stay) in [(a, b), (b, a)] {
            v.hold = holdStep(v.hold, .enter(t))
            v.takeOut(t)
            ok("\(tag): the pointer comes out of a card that is taken out", v.inside == nil)
            let r = t.layer.frame
            ok(
                "\(tag): \(t === a ? "the top" : "a lower") card goes beside the stack, at its own size",
                v.piles.count == 1 && !v.piles[0].contains(t.id) && v.piles[0].first == stay.id
                    && hypot(stay.layer.position.x - spot.x, stay.layer.position.y - spot.y) < 2
                    && ts.allSatisfy { $0 === t || !$0.layer.frame.intersects(r) } && v.ownZoom(t) == t.zoom)
            win.undoManager?.undo()
            ok("\(tag): Undo puts it back", v.piles == piles)
        }
        v.cam = v.tileView(a)
        v.takeOut(a)
        ok(
            "\(tag): the view goes along with the window you work in",
            (v.fly?.to ?? v.steering?.to ?? v.cam).near(v.tileView(a)))
        v.takeOut(b)
        ok("\(tag): of two no card is taken out, that is Unstack", v.piles.map(\.count) == [2])
        v.unstack(b)
        v.choose([])
        v.focus = nil
        ok("\(tag): with no split the menu bar's Swap Sides is grey", v.aimedSplit == nil)
        win.contentView = nil
    }
    do {  // the crop, the live places, what is saved
        let (win, v, ts) = makeCanvas(theme: "Graphite")
        let (a, b) = (ts[0], ts[1])
        let big = a.layer.contents
        // the picture's own pixels across and down for a point of the tile: the same, or it is stretched
        let shape = { (t: Tile) -> CGFloat in
            let (r, i) = (t.layer.contentsRect, t.layer.contents as! CGImage)
            return (r.width * CGFloat(i.width) / t.layer.bounds.width)
                / (r.height * CGFloat(i.height) / t.layer.bounds.height)
        }
        _ = v.makeSplit(a, b, mid: a.layer.position)
        let p = v.splits[0]
        v.openSplit(p, on: a)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        answer(v, [a, b])
        let first = shape(a)
        for r in [SplitRatio.wideRight, .wideLeft, .wideRight, .even] {
            v.setSplitRatio(r)
            answer(v, [a, b])
        }
        ok(
            "a window that sends no picture between five sizes is cut, never stretched",
            abs(first - 1) < 0.02 && abs(shape(a) - 1) < 0.02 && abs(shape(b) - 1) < 0.02
                && a.layer.contentsRect.width > 0.4)
        a.layer.contentsRect = CGRect(x: 0, y: 0, width: 0.165, height: 1)
        v.fitPicture(a)
        ok(
            "a cut left by an older size does not count",
            abs(shape(a) - 1) < 0.02 && a.layer.contents as AnyObject === big as AnyObject)
        v.endSplitPair(animated: false)
        v.openSplit(v.splits[0], on: a)
        v.swapSplitPair()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        ok(
            "swapped on the way in, it lands the other way round",
            v.splitSeam != nil && v.splitPair?.left == b.id && a.layer.position.x > b.layer.position.x)
        v.swapSplitPair()
        v.endSplitPair(animated: false)
        a.slot = 0
        b.slot = 0
        ts[2].slot = 1
        v.places = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1500, y: 0, width: 1440, height: 900)]
        v.openSplit(p, on: a)
        v.pausedLooks()
        ok(
            "both halves are live, each at its own place, also where another window was in front",
            !v.samePlace(a, b) && a.paused == nil && b.paused == nil)
        v.endSplitPair(animated: false)
        a.staged = true
        b.staged = true
        v.places = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        v.openSplit(p, on: a)
        v.pausedLooks()
        let leftOne = v.place(a)
        let rightOne = v.place(b)
        ok(
            "with one live place, split opens side-by-side non-overlapping inside places[0] with both halves live",
            v.splitPair == p && leftOne != nil && rightOne != nil && leftOne?.intersects(rightOne!) == false
                && a.region == leftOne && b.region == rightOne && a.paused == nil && b.paused == nil)
        v.endSplitPair(animated: false)
        v.places = []
        let small = CanvasView(frame: CGRect(x: 0, y: 0, width: 1180, height: 760)).halves(.wideRight)
        let least = CanvasView(frame: CGRect(x: 0, y: 0, width: 860, height: 600)).halves(.wideLeft)
        ok(
            "on a small screen no half is narrower than a browser goes",
            small.left.width == 500 && small.right.width == 674 && least.left.width == 427 && least.right.width == 427)
        ok("what is saved comes back the same", SplitPair(saved: p.saved) == p)
        ok(
            "and nonsense does not",
            SplitPair(saved: [1, 2, 0.5]) == nil && SplitPair(saved: [-1, 2, 0.5, 800, 600, 800, 600, 1, 1]) == nil
                && SplitPair(saved: [1, 2, 0.04, 800, 600, 800, 600, 1, 1]) == nil
                && SplitPair(saved: [1, 2, 0.5, .nan, 600, 800, 600, 1, 1]) == nil
                && SplitPair(saved: [1, 2, 0.5, 800, 600, 800, 600, 1, 1]) != nil)
        win.contentView = nil
    }
    do {  // windows with scales of their own, and every way out of an open split
        let (win, v, ts) = makeCanvas(theme: "Graphite")
        let (a, b, c, d) = (ts[0], ts[1], ts[2], ts[3])
        v.setSize(a, zoom: 0.5, centre: a.layer.position)
        v.setSize(b, zoom: 0.8, centre: b.layer.position)
        let wait = { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        func make() -> SplitPair {
            _ = v.makeSplit(a, b, mid: a.layer.position)
            answer(v, [a, b])
            return v.splits[0]
        }
        func scales(_ x: CGFloat, _ y: CGFloat) -> Bool {
            abs(v.ownZoom(a) - x) < 0.01 && abs(v.ownZoom(b) - y) < 0.01
        }
        var p = make()
        ok("both halves show at one scale", scales(0.5, 0.5) && a.zoom == b.zoom)
        v.openSplit(p, on: a)
        wait()
        v.fanOut(a)
        v.endSplitPair(animated: false)
        ok("Fan Out in an open split keeps the scale it goes back to", scales(0.5, 0.5) && a.zoom == 0.5)
        v.unstack(a)
        answer(v, [a, b])
        ok("Unstack gives each window its own scale back", scales(0.5, 0.8))

        p = make()
        v.openSplit(p, on: a)
        wait()
        v.setSplitRatio(.wideLeft)
        v.swapSplitPair()
        v.endSplitPair(animated: false)
        v.unstack(b)
        answer(v, [a, b])
        ok("also after a swap of the halves", scales(0.5, 0.8))

        p = make()
        v.openSplit(p, on: a)
        wait()
        v.tiles[b.id] = nil
        v.endSplitPair(animated: false)
        ok("a half that closes leaves the other at its scale", abs(v.ownZoom(a) - 0.5) < 0.01)
        v.tiles[b.id] = b
        v.piles = []
        v.settlePiles()
        answer(v, [a, b])
        ok("and then its own size", v.splits.isEmpty && scales(0.5, 0.8) && a.size.width == 1200)

        p = make()
        v.openSplit(p, on: a)
        wait()
        v.focusWindow(a)
        ok("the focus key in an open split goes out of it", v.splitPair == nil && v.full == nil && v.splits.count == 1)
        v.openSplit(p, on: a)
        wait()
        v.glide(to: v.tileView(c))
        ok("a view that goes to another window ends it", v.splitPair == nil && v.splitSeam == nil && !v.bg.isHidden)
        _ = v.makeSplit(c, d, mid: c.layer.position)
        answer(v, [c, d])
        v.openSplit(p, on: a)
        wait()
        v.jump(to: d)
        wait()
        ok(
            "from one split to another: the first is whole on the canvas, the second is open",
            v.splitPair?.has(d.id) == true && v.splitSeam != nil && a.zoom == 0.5
                && beside(a.layer.frame, b.layer.frame)
                && v.subviews.filter { $0 is SplitSeamView }.count == 1)
        v.endSplitPair(animated: false)

        // the bar on the line between the halves
        let seam = SplitSeamView(frame: NSRect(x: 0, y: 0, width: SplitSeamView.viewWidth, height: 900))
        let line = NSPoint(x: SplitSeamView.viewWidth / 2, y: 100)
        seam.pointer(at: line, 10)
        ok("the seam's bar shows when the pointer comes to the line", seam.shown)
        seam.pointer(at: line, 11.4)
        ok("not yet gone after 1.4 s of rest", seam.shown)
        seam.pointer(at: line, 11.6)
        ok("gone after 1.5 s", !seam.shown)
        seam.pointer(at: line, 20)
        ok("a pointer that still rests does not bring it back", !seam.shown)
        seam.pointer(at: NSPoint(x: line.x, y: 104), 21)
        ok("one that moves does", seam.shown)
        let onBar = NSPoint(x: line.x + 40, y: seam.testPill.frame.midY)
        seam.pointer(at: onBar, 21.2)
        seam.pointer(at: onBar, 26)
        ok("on its buttons it waits longer", seam.shown)
        seam.pointer(at: onBar, 26.3)
        ok("but not for ever: they are the middle of the line", !seam.shown)
        seam.pointer(at: line, 30)
        seam.pointer(at: nil, 30.1)
        ok("a pointer that went into a window takes it away at once", !seam.shown)
        seam.pointer(at: line, 31)
        let page = NSPoint(x: line.x + 80, y: 100)
        ok(
            "with the bar out, only the line and the bar take the pointer, not the page above and below",
            seam.shown && seam.takes(line) && seam.takes(NSPoint(x: page.x, y: seam.testPill.frame.midY))
                && !seam.takes(page))
        seam.pointer(at: page, 31.1)
        ok("and a hand in the page does not hold the bar", !seam.shown)

        // the handle and the seam in your hand
        let middle = NSPoint(x: seam.bounds.midX, y: seam.bounds.midY)
        ok("the handle rests in the middle, in sight", seam.hold == .rest && seam.takes(middle))
        seam.pointer(at: middle, 40)
        ok(
            "the handle grows under the pointer, and no button lies on it",
            seam.hold == .near && seam.testPill.frame.maxY < middle.y - SplitSeamView.Hold.held.size.height / 2
                && seam.testLeftTitlePill.frame.maxY < middle.y - SplitSeamView.Hold.held.size.height / 2)
        seamInHand()

        let before = (v.piles, v.splits)
        v.rekey(String(a.id), to: "777")
        ok(
            "a browser that started again: its window has its place in the split",
            v.piles.contains([777, b.id]) && v.splits.contains { $0.left == 777 && $0.right == b.id })
        (v.piles, v.splits) = before
        win.contentView = nil
    }
    ok(
        "the three choices of a drop, with rest at each border",
        Drop.at(-80, part: 84, now: nil) == .stack && Drop.at(0, part: 84, now: nil) == .split
            && Drop.at(80, part: 84, now: nil) == .swap && Drop.at(39, part: 84, now: .swap) == .swap
            && Drop.at(45, part: 84, now: .split) == .split && Drop.at(-45, part: 84, now: .split) == .split
            && Drop.at(-39, part: 84, now: .stack) == .stack)

    // MARK: 7c. The card of a window you moved out, with its cross (MoveOut.swift)
    for theme in ["Graphite", "Paper"] {
        let tag = theme == "Graphite" ? "dark" : "light"
        let (win, v, _) = makeCanvas(theme: theme)
        UserDefaults.standard.set(false, forKey: "outTold")
        let icon = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        v.movedOut[901] = AXUIElementCreateSystemWide()
        v.outNames[901] = "Release notes"
        let ph = v.markOut(
            901, at: CGPoint(x: 600, y: -900), "Release notes", CGSize(width: 1200, height: 780), 1, icon)
        v.cam = v.allView()!
        v.apply()
        v.layoutCard(ph)
        let r = v.cam.toView(ph.layer.frame)
        let (mid, corner) = (CGPoint(x: r.midX, y: r.midY), CGPoint(x: r.maxX - 14, y: r.maxY - 14))
        ok("\(tag): the cross is the card's top right corner only", v.onCross(ph, corner) && !v.onCross(ph, mid))
        snap(v, "\(dir)/out-1-card-\(tag).png")
        v.hoverMark(ph, cross: false)
        ok("\(tag): on the card it says what a click does", ph.says?.string as? String == Copy.Strip.bringIt)
        snap(v, "\(dir)/out-2-card-hover-\(tag).png")
        v.hoverMark(ph, cross: true)
        ok("\(tag): and on the cross", ph.says?.string as? String == Copy.Strip.leaveIt)
        snap(v, "\(dir)/out-3-cross-hover-\(tag).png")
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard
                let e = NSEvent.mouseEvent(
                    with: kind, location: v.convert(corner, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { continue }
            kind == .leftMouseDown ? v.mouseDown(with: e) : v.mouseUp(with: e)
        }
        ok(
            "\(tag): a click on the cross: the card goes, the window stays out, and the Dock still knows it",
            v.outMarks.isEmpty && v.movedOut[901] != nil && v.outName(901) == "Release notes" && v.toast != nil)
        win.contentView = nil
    }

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

    // MARK: 9. Multi-browser launcher model + visual popover snapshots (dark, private, light)
    let allModelBrowsers: [BrowserDescriptor] = [
        (
            "com.google.Chrome", "Chrome", "Google Chrome", BrowserEngine.chromium, "Incognito",
            "/Applications/Google Chrome.app", true
        ),
        ("com.apple.Safari", "Safari", "Safari", .webkit, "Private", "/Applications/Safari.app", true),
        (
            "com.apple.SafariTechnologyPreview", "Safari TP", "Safari Technology Preview", .webkit, "Private",
            "/Applications/Safari Technology Preview.app", false
        ),
        ("org.mozilla.firefox", "Firefox", "Firefox", .gecko, "Private", "/Applications/Firefox.app", false),
        ("com.brave.Browser", "Brave", "Brave Browser", .chromium, "Private", "/Applications/Brave Browser.app", false),
        (
            "com.microsoft.edgemac", "Edge", "Microsoft Edge", .chromium, "InPrivate",
            "/Applications/Microsoft Edge.app", false
        ),
        ("company.thebrowser.dia", "Dia", "Dia", .chromium, "Incognito", "/Applications/Dia.app", false),
    ].map { bid, short, full, eng, priv, path, running in
        BrowserDescriptor(
            bundleID: bid, shortName: short, fullName: full, engine: eng, privateLabel: priv,
            url: URL(fileURLWithPath: path), isRunning: running, pid: running ? 1 : nil)
    }
    let sampleBrowsers = allModelBrowsers.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    let sampleProfiles: [String: [String]] = [
        "com.google.Chrome": ["Personal", "Work"],
        "com.apple.Safari": ["Personal", "Research"],
    ]
    var launcherModel = NewWindowLauncherModel(
        browsers: allModelBrowsers,
        profiles: sampleProfiles,
        webApps: BrowserRegistry.shared.webAppURLs(),
        openWebAppBundleIDs: [],
        selectedBrowserID: "com.google.Chrome",
        query: "")
    ok(
        "Launcher shows Chrome profiles in normal mode without top Private toggle",
        launcherModel.selectedBrowserEntries().count == 2
            && launcherModel.selectedBrowserEntries().allSatisfy { !$0.incognito })
    launcherModel.selectedBrowserID = "org.mozilla.firefox"
    ok(
        "Launcher shows Normal and Private rows for single-profile Firefox",
        launcherModel.selectedBrowserEntries().count == 2
            && launcherModel.selectedBrowserEntries().contains { $0.title == "New Window" && !$0.incognito }
            && launcherModel.selectedBrowserEntries().contains { $0.title == "New Private Window" && $0.incognito })
    launcherModel.query = "edge inprivate"
    ok(
        "Launcher searches across all browsers and private modes",
        launcherModel.searchResults().first?.browserID == "com.microsoft.edgemac"
            && launcherModel.searchResults().first?.incognito == true)
    launcherModel.query = "priv"
    ok(
        "Launcher prefix query 'priv' marks multi-profile Chrome rows as incognito",
        launcherModel.searchResults().contains { $0.browserID == "com.google.Chrome" && $0.incognito })

    // Verify anchored edge stays pinned when switching browsers or filtering (0 pt drift).
    do {
        let (_, lv, _) = makeCanvas(theme: "Graphite")
        let anchorDown = CGPoint(x: 100, y: 760)
        let m = NewWindowLauncherModel(
            browsers: allModelBrowsers, profiles: sampleProfiles,
            webApps: Array(BrowserRegistry.shared.webAppURLs().prefix(8)),
            openWebAppBundleIDs: [], selectedBrowserID: "com.google.Chrome", query: "")
        let popDown = NewWindowPopoverView(
            model: m, ink: lv.ink, light: false, anchor: anchorDown, opensDown: true)
        lv.addSubview(popDown)
        popDown.position(in: lv.bounds)
        var maxYs: [CGFloat] = [popDown.frame.maxY]
        for bid in ["com.apple.Safari", "org.mozilla.firefox", "company.thebrowser.dia", "com.google.Chrome"] {
            popDown.selectBrowser(bid)
            maxYs.append(popDown.frame.maxY)
        }
        popDown.setQuery("priv")
        maxYs.append(popDown.frame.maxY)
        ok(
            "NewWindowPopover top edge stays pinned when switching browsers (opensDown=true)",
            maxYs.allSatisfy { abs($0 - anchorDown.y) < 1 })
        popDown.removeFromSuperview()

        let anchorUp = CGPoint(x: 100, y: 60)
        let popUp = NewWindowPopoverView(
            model: m, ink: lv.ink, light: false, anchor: anchorUp, opensDown: false)
        lv.addSubview(popUp)
        popUp.position(in: lv.bounds)
        var minYs: [CGFloat] = [popUp.frame.minY]
        for bid in ["com.apple.Safari", "org.mozilla.firefox", "company.thebrowser.dia"] {
            popUp.selectBrowser(bid)
            minYs.append(popUp.frame.minY)
        }
        ok(
            "NewWindowPopover bottom edge stays pinned when switching browsers (opensDown=false)",
            minYs.allSatisfy { abs($0 - anchorUp.y) < 1 })
        popUp.removeFromSuperview()

        let many = NewWindowPopoverView(
            model: NewWindowLauncherModel(
                browsers: allModelBrowsers, profiles: ["com.google.Chrome": (1...8).map { "Profile \($0)" }],
                webApps: [], openWebAppBundleIDs: [], selectedBrowserID: "com.google.Chrome", query: ""),
            ink: lv.ink, light: false, anchor: anchorUp, opensDown: false)
        lv.addSubview(many)
        many.position(in: lv.bounds)
        lv.layoutSubtreeIfNeeded()  // the glass gives its content the panel's new height here
        let field = many.descendants.compactMap { $0 as? NSTextField }.first(where: \.isEditable)!
        let mid = lv.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), from: field)
        ok("NewWindowPopover search field takes a click", many.hitTest(mid)?.isDescendant(of: field) == true)
        for _ in 0..<7 {
            _ = many.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
        }
        let rows = many.descendants.compactMap { $0.accessibilityLabel() }
        ok(
            "NewWindowPopover shows the row the arrow keys picked",
            rows.contains { $0.hasPrefix("Profile 8") } && !rows.contains { $0.hasPrefix("Profile 1") })
        many.removeFromSuperview()
    }

    // Render dark Chrome, dark Safari, and light Chrome popover screenshots directly over the canvas.
    func renderLauncherShot(theme: String, browserID: String, file: String) {
        let (lw, lv, _) = makeCanvas(theme: theme)
        let m = NewWindowLauncherModel(
            browsers: sampleBrowsers.isEmpty ? allModelBrowsers : sampleBrowsers, profiles: sampleProfiles,
            webApps: Array(BrowserRegistry.shared.webAppURLs().prefix(8)),
            openWebAppBundleIDs: [],
            selectedBrowserID: browserID, query: "")
        let isTop = Settings.shared.string(.toolbarPlace) != "Left"
        let anchor = CGPoint(
            x: lv.toolbar?.frame.minX ?? (lv.bounds.midX - 131),
            y: isTop ? (lv.toolbar?.frame.minY ?? lv.bounds.maxY - 50) - 8 : 58)
        let pop = NewWindowPopoverView(
            model: m, ink: lv.ink, light: Settings.shared.theme.light,
            anchor: anchor, opensDown: isTop)
        lv.addSubview(pop)
        pop.position(in: lv.bounds)
        lv.layoutSubtreeIfNeeded()
        if file == "new-window-popover-dark.png" {
            let fields = pop.descendants.compactMap { $0 as? NSTextField }.filter(\.isEditable)
            let icons = pop.descendants.compactMap { $0 as? NSImageView }
            if let f = fields.first {
                let fRect = pop.convert(f.bounds, from: f)
                let ic = icons.first {
                    let r = pop.convert($0.bounds, from: $0)
                    return r.maxX <= fRect.minX + 1 && abs(r.midY - fRect.midY) < 20
                }
                ok(
                    "NewWindowPopover search field uses VerticallyCenteredTextFieldCell aligned with icon",
                    f.cell is VerticallyCenteredTextFieldCell && ic != nil
                        && abs(pop.convert(ic!.bounds, from: ic!).midY - fRect.midY) <= 0.5)
            } else {
                ok("NewWindowPopover search field found", false)
            }
            for sz in [13.5, 20.0] as [CGFloat] {
                let testField = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 44))
                configureCenteredInput(
                    testField, font: Tokens.font((sz, .regular, 0)), textColor: .white, placeholder: "Test",
                    placeholderColor: .gray)
                let dr = testField.cell!.drawingRect(forBounds: testField.bounds)
                ok(
                    "VerticallyCenteredTextFieldCell centers \(sz) pt font in 44 pt field",
                    abs(dr.midY - testField.bounds.midY) <= 0.5)
            }
        }
        if let img = pop.renderSnapshot() {
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: "\(dir)/\(file)"))
        }
        snap(lv, "\(dir)/canvas-\(file)")
        pop.removeFromSuperview()
        lw.contentView = nil
    }
    renderLauncherShot(theme: "Graphite", browserID: "com.google.Chrome", file: "new-window-popover-dark.png")
    renderLauncherShot(theme: "Graphite", browserID: "com.apple.Safari", file: "new-window-popover-safari-dark.png")
    renderLauncherShot(theme: "Paper", browserID: "com.google.Chrome", file: "new-window-popover-light.png")
    ok(
        "NewWindowPopover snapshots rendered (chrome dark, safari dark, chrome light)",
        ["new-window-popover-dark.png", "new-window-popover-safari-dark.png", "new-window-popover-light.png"]
            .allSatisfy { FileManager.default.fileExists(atPath: "\(dir)/\($0)") })

    // Verify BrowserRegistry All enables all 7 target browser bundle IDs cleanly (portable on CI)
    UserDefaults.standard.setVolatileDomain(
        ["theme": "Graphite", "browserEngines": "All", "disabledBrowsers": ""],
        forName: UserDefaults.argumentDomain)
    let enabledIDs = BrowserRegistry.shared.enabledBundleIDs
    ok(
        "BrowserRegistry All enables Chrome, Safari, Safari TP, Firefox, Brave, Edge, Dia",
        [
            "com.google.Chrome", "com.apple.Safari", "com.apple.SafariTechnologyPreview",
            "org.mozilla.firefox", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.dia",
        ]
        .allSatisfy(enabledIDs.contains))
    ok(
        "SafariAdapter detects locked Private Browsing and excludes Settings tabs",
        SafariAdapter().isBrowserWindow(title: "Private Browsing is Locked", bundleID: "com.apple.Safari")
            && SafariAdapter().isPrivateWindow(title: "Private Browsing is Locked")
            && !SafariAdapter().isBrowserWindow(title: "Web Inspector", bundleID: "com.apple.Safari")
            && !SafariAdapter().isBrowserWindow(title: "Privacy", bundleID: "com.apple.Safari"))
    ok(
        "Dia omits private marker in title while other browsers require it in isAskedWindow",
        !BrowserRegistry.shared.marksPrivateInTitle(for: "company.thebrowser.dia")
            && BrowserRegistry.shared.marksPrivateInTitle(for: "com.google.Chrome")
            && BrowserRegistry.shared.marksPrivateInTitle(for: "com.apple.Safari")
            && BrowserRegistry.shared.marksPrivateInTitle(for: "org.mozilla.firefox")
            && BrowserRegistry.shared.marksPrivateInTitle(for: "com.brave.Browser")
            && BrowserRegistry.shared.marksPrivateInTitle(for: "com.microsoft.edgemac")
            && isAskedWindow("New Tab", profile: nil, incognito: true, profiles: 2, bundleID: "company.thebrowser.dia")
            && !isAskedWindow("New Tab", profile: nil, incognito: true, profiles: 2, bundleID: "com.google.Chrome"))
    ok(
        "Multi-browser audio prefixes and MediaRemote matching cover Safari WebKit, Firefox, and Chrome",
        BrowserRegistry.shared.audioBundlePrefixes(for: ["com.apple.Safari"])
            .isSuperset(of: ["com.apple.Safari", "com.apple.WebKit.GPU", "com.apple.WebKit.WebContent"])
            && BrowserRegistry.shared.audioBundlePrefixes(for: ["org.mozilla.firefox"])
                .isSuperset(of: ["org.mozilla.firefox", "org.mozilla.plugincontainer"])
            && BrowserRegistry.shared.audioBundlePrefixes(for: ["com.brave.Browser"]) == ["com.brave.Browser"]
            && matchNowPlayingTileID(
                bundleID: "com.apple.WebKit.GPU", pid: 500, title: "Big Buck Bunny",
                candidates: [
                    (10, "com.apple.Safari", 400, "Wikipedia", false, 9, 9),
                    (11, "com.apple.Safari", 400, "Big Buck Bunny - YouTube", false, 1, 1),
                ]) == 11
    )
    ok(
        "a sound helper that many apps share gives a song to no window it does not name",
        matchNowPlayingTileID(
            bundleID: "com.apple.WebKit.GPU", pid: 500, title: "Big Buck Bunny",
            candidates: [(10, "com.apple.Safari", 400, "Wikipedia", true, 9, 9)]) == nil
            && CanvasView.singleWindowAudioFallback(
                for: "org.mozilla.firefox",
                candidates: [(1, "org.mozilla.firefox", false, false), (2, "app.zen-browser.zen", false, false)]) == nil
            && CanvasView.singleWindowAudioFallback(
                for: "org.mozilla.firefox", candidates: [(1, "org.mozilla.firefox", false, false)]) == 1
    )
    ok(
        "a page's title about muting is not a sound, the tab's own mute button is",
        !axTextsSayPlaying(["How to mute audio"], titles: ["News", "How to mute audio"])
            && axTextsSayPlaying(["How to mute audio", "Mute tab"], titles: ["News", "How to mute audio"]))
    ok(
        "only a sign-in prompt of macOS is one, not every system prompt",
        !isSystemAuthOwner(name: "CoreServicesUIAgent", bundleID: "com.apple.coreservicesuiagent"))
    let npView = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    let npTile = Tile(id: 77, window: nil, size: CGSize(width: 800, height: 600), origin: .zero)
    npTile.tabTitle = "Wikipedia"
    npTile.song = Song(title: "Big Buck Bunny")
    npView.nowPlayingTileID = 77
    npView.nowPlayingOn = true
    let behind = npView.soundsInFront(npTile)
    npTile.tabTitle = "Big Buck Bunny - YouTube"
    ok("a song in a tab behind is not the front tab's", !behind && npView.soundsInFront(npTile))
    let stopped = npView.add(
        id: 78, window: nil2(), size: CGSize(width: 800, height: 600), centre: .zero, appearing: false)
    let behindOne = npView.add(
        id: 79, window: nil2(), size: CGSize(width: 800, height: 600), centre: .zero, appearing: false)
    behindOne.media = .audio
    stopped.tabTitle = "Song \u{2013} Audio playing"
    let unknown = npView.canSendMediaKey(for: behindOne, trackKey: "79", want: false)
    stopped.quietAt = 1
    ok(
        "a window that went quiet, its title still says it plays, does not hold back the Mac's key for another",
        !unknown && npView.canSendMediaKey(for: behindOne, trackKey: "79", want: false))
    npView.playHeld.insert(78)
    stopped.soundAt = CACurrentMediaTime()  // it stopped now: the bar keeps it for 5 minutes
    ok(
        "the Mac's key plays the one that stopped last beside one that stands, and no other",
        npView.canSendMediaKey(for: behindOne, trackKey: "79", want: true, last: true)
            && !npView.canSendMediaKey(for: behindOne, trackKey: "79", want: true))
    ok(
        "Multi-browser PiP detection covers Chromium and Firefox Picture-in-Picture",
        isPipTitle("Picture in Picture") && isPipTitle("Picture-in-Picture")
            && !GeckoAdapter().isBrowserWindow(title: "Picture-in-Picture", bundleID: "org.mozilla.firefox")
            && !ChromiumAdapter().isBrowserWindow(title: "Picture-in-Picture", bundleID: "com.brave.Browser"))
    ok(
        "Chrome audio control labels distinguish playing from muted/unmute states",
        axChromeAudioTextIndicatesPlaying("Mute this tab")
            && axChromeAudioTextIndicatesPlaying("Mute tab")
            && axChromeAudioTextIndicatesPlaying("Audio playing")
            && axChromeAudioTextIndicatesPlaying("AudioIndicator")
            && axChromeAudioTextIndicatesPlaying("Click to mute")
            && axChromeAudioTextIndicatesPlaying("PLAYING")
            && axChromeAudioTextIndicatesPlaying("\u{1F50A}")
            && !axChromeAudioTextIndicatesPlaying("Unmute this tab")
            && !axChromeAudioTextIndicatesPlaying("MutedAudioIndicator")
            && !axChromeAudioTextIndicatesPlaying("Click to unmute")
            && !axChromeAudioTextIndicatesPlaying("Mute All Tabs")
            && !axChromeAudioTextIndicatesPlaying("Muted")
            && !axChromeAudioTextIndicatesPlaying("Play")
            && !axChromeAudioTextIndicatesPlaying("Reload this page"))
    ok(
        "matchesAudioOutput maps WebKit and Gecko audio helpers strictly to matching browsers",
        BrowserRegistry.shared.matchesAudioOutput(
            tileBundleID: "com.apple.Safari", outputBundles: ["com.apple.WebKit.GPU"])
            && BrowserRegistry.shared.matchesAudioOutput(
                tileBundleID: "com.apple.SafariTechnologyPreview", outputBundles: ["com.apple.WebKit.GPU"])
            && !BrowserRegistry.shared.matchesAudioOutput(
                tileBundleID: "com.google.Chrome", outputBundles: ["com.apple.WebKit.GPU"])
            && !BrowserRegistry.shared.matchesAudioOutput(
                tileBundleID: "org.mozilla.firefox", outputBundles: ["com.apple.WebKit.GPU"])
            && BrowserRegistry.shared.matchesAudioOutput(
                tileBundleID: "org.mozilla.firefox", outputBundles: ["org.mozilla.plugincontainer"])
            && !BrowserRegistry.shared.matchesAudioOutput(
                tileBundleID: "com.apple.Safari", outputBundles: ["org.mozilla.plugincontainer"])
            && BrowserRegistry.shared.matchesAudioOutput(
                tileBundleID: "com.google.Chrome", outputBundles: ["com.google.Chrome"])
    )
    do {
        let narrowCanvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let tile = Tile(id: 0, window: nil2(), size: CGSize(width: 240, height: 180), origin: .zero)
        tile.appIcon = NSImage(size: NSSize(width: 16, height: 16))
        tile.monoText.string = "P"
        tile.label.string = "Sample Page"
        tile.titleW = 90
        narrowCanvas.dress(tile)
        narrowCanvas.cam.scale = 1.0
        narrowCanvas.layoutStrip(tile)
        narrowCanvas.layoutLabel(tile)
        let x1 = tile.label.position.x
        let iconShownNarrow = !tile.browserMark.isHidden && tile.browserMark.frame.maxX <= x1
        let hiddenNarrow = tile.mono.isHidden && tile.mono.animation(forKey: "blend") == nil
        narrowCanvas.layoutLabel(tile)
        let stableNarrow =
            tile.mono.isHidden && tile.mono.animation(forKey: "blend") == nil && tile.label.position.x == x1
        tile.layer.bounds = CGRect(x: 0, y: 0, width: 320, height: 220)
        narrowCanvas.layoutLabel(tile)
        let shownWide =
            !tile.browserMark.isHidden && !tile.mono.isHidden
            && tile.browserMark.frame.maxX < tile.mono.frame.minX
            && tile.mono.frame.maxX <= tile.label.position.x
            && tile.label.position.x > x1
        ok(
            "Tile header shows browser icon at W=240 while hiding profile monogram with zero flicker, and shows both cleanly at W=320",
            iconShownNarrow && hiddenNarrow && stableNarrow && shownWide)
    }
    ok(
        "SoundWatch forced lookMedia bypasses 15s idle backoff",
        !CanvasView.shouldSkipLookMedia(
            force: true, hasSoundWatch: true, mediaOn: false, anyActive: false, mediaAgain: false, elapsed: 0.2)
            && CanvasView.shouldSkipLookMedia(
                force: false, hasSoundWatch: true, mediaOn: false, anyActive: false, mediaAgain: false, elapsed: 0.2)
            && !CanvasView.shouldSkipLookMedia(
                force: false, hasSoundWatch: true, mediaOn: false, anyActive: false, mediaAgain: false, elapsed: 15.0)
            && !CanvasView.shouldSkipLookMedia(
                force: false, hasSoundWatch: true, mediaOn: true, anyActive: false, mediaAgain: false, elapsed: 0.2)
    )
    ok(
        "lidOverlapsMain rejects clamped main-screen lids and allows adjacent stage lids",
        CanvasView.lidOverlapsMain(
            NSRect(x: 0, y: 32, width: 1732, height: 1089),
            mainFrame: NSRect(x: 0, y: 0, width: 1728, height: 1117))
            && !CanvasView.lidOverlapsMain(
                NSRect(x: 1728, y: -18, width: 1732, height: 1089),
                mainFrame: NSRect(x: 0, y: 0, width: 1728, height: 1117))
    )
    ok(
        "singleWindowAudioFallback selects sole outputting window and never guesses when 2+ windows exist",
        CanvasView.singleWindowAudioFallback(
            for: "com.microsoft.edgemac",
            candidates: [
                (1, "com.microsoft.edgemac", false, false),
                (2, "com.google.Chrome", false, false),
            ]) == 1
            && CanvasView.singleWindowAudioFallback(
                for: "com.microsoft.edgemac",
                candidates: [
                    (1, "com.microsoft.edgemac", false, false),
                    (2, "com.microsoft.edgemac", false, false),
                ]) == nil
            && CanvasView.singleWindowAudioFallback(
                for: "com.microsoft.edgemac",
                candidates: [(1, "com.microsoft.edgemac", false, true)]) == nil
            && CanvasView.singleWindowAudioFallback(
                for: "com.google.Chrome",
                candidates: [
                    (1, "com.google.Chrome", false, false),
                    (2, "com.google.Chrome.app.music", true, true),
                ]) == nil
            && CanvasView.singleWindowAudioFallback(
                for: "com.apple.Safari", candidates: [(1, "com.apple.Safari", false, false)]) == nil
    )
    ok(
        "short non-player audio blip does not pin a quiet tile in playHeld",
        {
            let c = CanvasView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
            let t = Tile(id: 99_406, window: nil, size: CGSize(width: 800, height: 600), origin: .zero)
            t.frontAudio = true
            c.tiles[t.id] = t
            c.setMedia(t, .audio)
            c.setMedia(t, .quiet)
            let held = c.playHeld.contains(t.id)
            c.tiles[t.id] = nil
            return !held
        }()
    )
    ok(
        "LOD.pickCrisp keeps 0.5x Retina crispness from 20% overview scale",
        LOD.pickCrisp(zoom: 0.20, visible: 1).res >= 0.5
            && LOD.pickCrisp(zoom: 0.35, visible: 1).res >= 0.5
            && LOD.pickCrisp(zoom: 0.68, visible: 1).res == 1.0
    )
    let chromiumAdapter = ChromiumAdapter()
    ok(
        "ChromiumAdapter omits Chromium CLI flags for Dia and Arc cold starts",
        chromiumAdapter.coldStartArguments(incognito: false, bundleID: "company.thebrowser.dia").isEmpty
            && chromiumAdapter.coldStartArguments(incognito: true, bundleID: "company.thebrowser.dia").isEmpty
            && chromiumAdapter.coldStartArguments(incognito: true, bundleID: "company.thebrowser.Browser").isEmpty
            && chromiumAdapter.coldStartArguments(incognito: true, bundleID: "com.google.Chrome") == ["--incognito"]
            && chromiumAdapter.coldStartArguments(incognito: true, bundleID: "com.microsoft.edgemac") == ["--inprivate"]
    )
    ok(
        "shouldKeepPipOnStage lets native video PiP float over full-screen Chukki while keeping Document PiP on stage",
        !shouldKeepPipOnStage(seen: true, inFullScreen: true, title: "Picture-in-Picture")
            && !shouldKeepPipOnStage(seen: true, inFullScreen: true, title: "Picture in Picture")
            && shouldKeepPipOnStage(seen: true, inFullScreen: true, title: "Meet - abc-defg-hij")
            && shouldKeepPipOnStage(seen: true, inFullScreen: true, title: nil)
            && !shouldKeepPipOnStage(seen: false, inFullScreen: true, title: "Meet - abc-defg-hij")
    )
    // Per-browser toggle tests (clear volatile overrides so Settings.shared.set takes effect).
    let prevArg = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    BrowserRegistry.shared.enableAllInstalledBrowsers()
    let allBrowsers = BrowserRegistry.shared.allInstalledBrowsers()
    ok(
        "BrowserRegistry parses and formats disabledBrowsers deterministically",
        BrowserRegistry.parseDisabled(" com.brave.Browser , ,org.mozilla.firefox,com.brave.Browser ")
            == Set(["com.brave.Browser", "org.mozilla.firefox"])
            && BrowserRegistry.formatDisabled(Set(["org.mozilla.firefox", "com.brave.Browser"]))
                == "com.brave.Browser,org.mozilla.firefox"
    )
    if allBrowsers.count >= 4 {
        for b in allBrowsers.dropFirst(3) {
            _ = BrowserRegistry.shared.setBrowserEnabled(b.bundleID, enabled: false)
        }
        let subset = BrowserRegistry.shared.installedBrowsers()
        ok(
            "setBrowserEnabled narrows active browsers to an exact chosen subset of 3",
            subset.count == 3 && BrowserRegistry.shared.adapter(for: allBrowsers[3].bundleID) == nil
                && BrowserRegistry.shared.adapter(for: allBrowsers[0].bundleID) != nil
        )
        // Try disabling down to 1, then verify disabling the last remaining browser is refused.
        _ = BrowserRegistry.shared.setBrowserEnabled(allBrowsers[2].bundleID, enabled: false)
        _ = BrowserRegistry.shared.setBrowserEnabled(allBrowsers[1].bundleID, enabled: false)
        let refusedLast = !BrowserRegistry.shared.setBrowserEnabled(allBrowsers[0].bundleID, enabled: false)
        ok(
            "setBrowserEnabled refuses disabling the last remaining enabled browser",
            refusedLast && BrowserRegistry.shared.isBrowserEnabled(allBrowsers[0].bundleID)
        )
        // Switch back to Chromium-only, then enable Safari directly in one click.
        Settings.shared.set(.browserEngines, "Chromium")
        Settings.shared.set(.disabledBrowsers, "")
        if let safari = allBrowsers.first(where: { $0.engine == .webkit }),
            let gecko = allBrowsers.first(where: { $0.engine == .gecko })
        {
            _ = BrowserRegistry.shared.setBrowserEnabled(safari.bundleID, enabled: true)
            ok(
                "enabling a WebKit browser from Chromium-only promotes engines without unexpectedly turning on Gecko",
                BrowserRegistry.shared.isBrowserEnabled(safari.bundleID)
                    && !BrowserRegistry.shared.isBrowserEnabled(gecko.bundleID)
            )
        }
        BrowserRegistry.shared.enableAllInstalledBrowsers()
    }
    Backgrounds.clearCache()

    // MARK: Core overlay, menu, and theme checks
    do {
        // 1. PlayBar unhide after Zen Mode + PlayBar.place() uses canvas bounds, not its own bounds.
        let (pbWin, pbView, pbTiles) = makeCanvas(theme: "Graphite")
        let pbBar = NSView(frame: NSRect(x: 600, y: 12, width: 240, height: 36))
        pbView.toolbar = pbBar
        pbView.addSubview(pbBar)
        pbView.setZen(true, animated: false)
        let pb = PlayBar(Track(title: "Test Song", by: "Artist", tile: pbTiles[0].id, on: true, at: 1), pbView)
        pbView.playBar = pb
        pbView.addSubview(pb)
        pb.isHidden = true
        pb.alphaValue = 0
        pb.place()
        ok(
            "PlayBar.place computes positive wordsWant against canvas bounds (got \(Int(pb.wordsWant)))",
            pb.wordsWant > 40)
        pb.alphaValue = 1
        let wide = pbView.bounds
        pbView.bounds.size.width = 160  // no room for the words: they fold
        pb.place()
        let wordsAt = pb.words
        pbView.fly = Fly(from: pbView.cam, to: pbView.cam, view: pbView.bounds.size, at: CACurrentMediaTime())
        pb.step(1 / 120)
        let held = pb.words == wordsAt
        pbView.fly = nil
        pb.step(1 / 120)
        ok(
            "the song's words do not fold while the view flies, and do after (\(wordsAt), \(pb.words), \(pb.wordsWant))",
            held && pb.words != wordsAt)
        pbView.bounds = wide
        pb.place()
        pbView.setZen(false, animated: false)
        pbView.fadeBars()
        ok("PlayBar unhides cleanly after exiting Zen Mode", !pb.isHidden)
        pb.removeFromSuperview()
        pbWin.close()

        // 2. instantPIDAudioWindow & singleWindowAudioFallback never hijack audio from a sibling web app.
        let pwaHit = instantPIDAudioWindow(
            for: 100, freshOnset: true,
            candidates: [
                PIDWindowAudioCandidate(
                    id: 1, pid: 100, isMinimized: false, isAudio: false, isActiveOrFocused: true,
                    hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome", isWeb: false),
                PIDWindowAudioCandidate(
                    id: 2, pid: 200, isMinimized: false, isAudio: false, isActiveOrFocused: false,
                    hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome.app.xyz", isWeb: true),
            ])
        ok("instantPIDAudioWindow skips silent Chrome when a sibling PWA exists", pwaHit == nil)
        let fallbackHit = CanvasView.singleWindowAudioFallback(
            for: "com.google.Chrome",
            candidates: [
                (1, "com.google.Chrome", false, false),
                (2, "com.google.Chrome.app.xyz", true, false),
            ])
        ok("singleWindowAudioFallback skips silent Chrome when a sibling PWA exists", fallbackHit == nil)

        // 3. DiagnosticsRedactor scrubs scenes.json sensitive keys and fails closed on corrupt JSON.
        let rawScene = Data(
            #"{"domain":"private.example","name":"Work","profile":"Corp","titleTokens":["secret"],"title":"Inbox"}"#
                .utf8)
        let redData = DiagnosticsRedactor.sanitizeJSONData(rawScene, enabled: true)
        let redText = String(decoding: redData, as: UTF8.self)
        ok(
            "DiagnosticsRedactor scrubs domain, name, profile, titleTokens, and title",
            !redText.contains("private.example") && !redText.contains("\"Work\"")
                && !redText.contains("\"Corp\"") && !redText.contains("secret") && !redText.contains("Inbox"))
        let corrupt = Data("{not json: secret-title".utf8)
        let failClosed = String(decoding: DiagnosticsRedactor.sanitizeJSONData(corrupt, enabled: true), as: UTF8.self)
        ok(
            "DiagnosticsRedactor fails closed on corrupt JSON",
            !failClosed.contains("secret-title") && failClosed.contains("unparseable-json-omitted"))

        // 4. openIssueReporter works cleanly even when another modal (Switcher) is already open.
        let (irWin, irView, _) = makeCanvas(theme: "Graphite")
        irView.openSwitcher()
        irView.openIssueReporter()
        ok(
            "openIssueReporter replaces an existing modal without clearing issueSession",
            irView.modal?.kind == .issue && irView.issueSession != nil)
        irView.closeModal(animated: false)
        ok("closeModal clears issueSession cleanly", irView.issueSession == nil)
        irWin.close()

        // 5. Switcher Cmd+Delete on an AX-discovered tab never closes the parent browser window.
        let (swTabWin, swTabView, swTabTiles) = makeCanvas(theme: "Graphite")
        let parentTile = swTabTiles[0]
        swTabView.openSwitcher()
        if let sw = swTabView.switcher {
            let axTab = BrowserTab(
                id: "ax:\(parentTile.id):0", windowID: parentTile.id, index: 0, title: "Docs Tab", active: true)
            sw.shownItems = [
                .tab(tile: parentTile, tab: axTab, windowName: "Docs", detail: "Tab", text: "Docs Tab", used: 1)
            ]
            sw.pick = 0
            sw.closeCurrent()
            ok(
                "Switcher Cmd+Delete on AX tab keeps parent browser window open",
                swTabView.tiles[parentTile.id] === parentTile && !parentTile.closing)
        }
        swTabView.closeModal(animated: false)
        swTabWin.close()

        // 6. Wave Seigaiha texture has continuous top/bottom tile edge luminance (no 16 px tear).
        if let wave = Backgrounds.tile(.waves, .white),
            let data = wave.dataProvider?.data as Data?
        {
            let bpr = wave.bytesPerRow
            let topRow = 0
            let botRow = wave.height - 1
            var maxDiff = 0
            for x in stride(from: 0, to: wave.width, by: 4) {
                let ta = Int(data[topRow * bpr + x * 4 + 3])
                let ba = Int(data[botRow * bpr + x * 4 + 3])
                maxDiff = max(maxDiff, abs(ta - ba))
            }
            ok("Wave Seigaiha texture wraps cleanly across tile seam (maxAlphaDiff=\(maxDiff))", maxDiff < 120)
        }

        // 8. Tile.digestValid check: axTextsSayPlaying rejects substrings of page title.
        ok(
            "axTextsSayPlaying rejects substrings of window/tab title",
            !axTextsSayPlaying(["mute audio"], titles: ["How to mute audio in Chrome"])
                && axTextsSayPlaying(["Mute this tab"], titles: ["Inbox"]))

        // Compact ShortcutSheet, Toast width clamp, underPointer toast edge,
        // ZenMode rapid toggle, FocusMode slide(by: 0), SplitFocus mode transition cleanup, SoundFX no-op.
        let compactWin = CanvasWindow(
            contentRect: CGRect(x: 0, y: 0, width: 860, height: 600), styleMask: .borderless, backing: .buffered,
            defer: false)
        compactWin.isReleasedWhenClosed = false
        let compactView = CanvasView(frame: CGRect(x: 0, y: 0, width: 860, height: 600))
        compactWin.contentView = compactView
        compactView.openShortcuts()
        let sheetH = compactView.modal?.panel.frame.height ?? 0
        ok("ShortcutSheet clamps height to compact 860x600 window (got \(Int(sheetH)))", sheetH > 0 && sheetH <= 552)
        compactView.closeModal(animated: false)

        compactView.showToast(String(repeating: "A very long toast message ", count: 10))
        let toastW = compactView.toast?.frame.width ?? 0
        ok("Toast clamps width inside 860 pt canvas (got \(Int(toastW)))", toastW > 0 && toastW <= 828)
        if let tv = compactView.toast {
            if let cross = tv.descendants.last(where: { $0 is Press }) {
                tv.alphaValue = 1
                let cr = cross.convert(cross.bounds, to: compactView)
                let edgePt = CGPoint(x: cr.maxX + 3, y: cr.midY)
                let insideHit = compactView.underPointer(edgePt, tiles: false).0
                let farPt = CGPoint(x: tv.frame.maxX + 24, y: tv.frame.midY)
                let farHit = compactView.underPointer(farPt, tiles: false).0
                tv.isHidden = true
                let hiddenHit = compactView.underPointer(edgePt, tiles: false).0
                tv.isHidden = false
                ok(
                    "underPointer gives visible toast close button a 4 pt forgiving edge",
                    insideHit == .bar && farHit == .empty && hiddenHit == .empty)
            }
        }
        compactView.hideToast()

        let dummyBar = NSView(frame: NSRect(x: 20, y: 540, width: 200, height: 36))
        dummyBar.wantsLayer = true
        compactView.toolbar = dummyBar
        compactView.addSubview(dummyBar)
        compactView.setZen(true, animated: false)
        compactView.setZen(false, animated: false)
        compactView.setZen(true, animated: false)
        compactView.setZen(false, animated: false)
        ok(
            "ZenMode rapid toggle leaves toolbar visible with identity transform",
            !dummyBar.isHidden && CATransform3DIsIdentity(dummyBar.layer?.transform ?? CATransform3DIdentity))

        let slideView = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 30))
        slideView.wantsLayer = true
        compactView.addSubview(slideView)
        compactView.slide(slideView, in: false, by: 0)
        let sy = slideView.layer?.position.y ?? .nan
        ok("FocusMode.slide(by: 0) keeps finite layer position.y", sy.isFinite)
        compactWin.contentView = nil
        compactWin.close()

        let (trWin, trView, trTiles) = makeCanvas(theme: "Graphite")
        trView.choose([trTiles[0].id, trTiles[1].id])
        trView.focusSplitPair(.even)
        trView.arrange(.grid)
        ok(
            "arrange clears active splitPair and splitSeam cleanly",
            trView.splitPair == nil && trView.splitSeam == nil)
        trView.choose([trTiles[0].id, trTiles[1].id])
        trView.focusSplitPair(.even)
        trView.jump(to: trTiles[2])
        ok(
            "jump clears active splitPair and splitSeam cleanly",
            trView.splitPair == nil && trView.splitSeam == nil)
        ok("CanvasView.cursorHasArtwork starts false", !trView.cursorHasArtwork)
        trWin.contentView = nil
        trWin.close()

        // Hand.put completes cleanly without deadlocking while sampling seen.
        if let testHand = Hand(compactView, moved: {}) {
            var posted = false
            testHand.put(CGPoint(x: 100, y: 100), shown: false) { posted = true }
            _ = testHand.seen
            testHand.aim(nil)
            ok("Hand.put completes non-blocking while reading seen", posted)
        } else {
            ok("Hand.put skipped safely when CAContext unavailable", true)
        }

        // SoundFX no-op safety check (never throws or crashes without audio route).
        SoundFX.play(.press)
        ok("SoundFX.play(.press) executes cleanly", true)

        // Settings Appearance visual snapshots: Taj (dark/light), Citadel (dark), Void (dark),
        // Your Images empty (dark/light), and Your Images populated with 3 synthetic images (dark/light).
        func renderAppearanceShot(
            file: String, theme: String, dark: Bool, selectYourImages: Bool = false
        ) -> Bool {
            UserDefaults.standard.setVolatileDomain(["theme": theme], forName: UserDefaults.argumentDomain)
            AppearancePane.cache.removeAll()
            AppearancePane.clearDrawGenerations()
            AppearancePane.testInitialCategory = selectYourImages ? .custom : nil
            defer { AppearancePane.testInitialCategory = nil }
            let host = NSHostingView(
                rootView: AppearancePane().formStyle(.grouped).frame(width: 684).fixedSize(
                    horizontal: false, vertical: true))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame.size = host.fittingSize
            let win = NSWindow(contentRect: host.frame, styleMask: .titled, backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.contentView = host
            win.appearance = host.appearance
            defer {
                win.contentView = nil
                win.close()
            }
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { return false }
            try? png.write(to: URL(fileURLWithPath: "\(dir)/\(file)"))
            return FileManager.default.fileExists(atPath: "\(dir)/\(file)")
        }
        let shotWallsDir = tmpDir.appendingPathComponent("appearance-walls", isDirectory: true)
        let prevWallDir = CustomWallStore.storageDirectory
        CustomWallStore.storageDirectory = shotWallsDir
        CustomWallStore.invalidateCache()
        defer {
            CustomWallStore.storageDirectory = prevWallDir
            CustomWallStore.invalidateCache()
            AppearancePane.cache.removeAll()
            AppearancePane.clearDrawGenerations()
        }
        ok(
            "appearance-graphite-dark.png renders",
            renderAppearanceShot(file: "appearance-graphite-dark.png", theme: "Graphite", dark: true))
        ok(
            "appearance-paper-light.png renders",
            renderAppearanceShot(file: "appearance-paper-light.png", theme: "Paper", dark: false))
        ok(
            "appearance-void-dark.png renders",
            renderAppearanceShot(file: "appearance-void-dark.png", theme: "Void", dark: true))
        ok(
            "appearance-your-images-empty-dark.png renders",
            renderAppearanceShot(
                file: "appearance-your-images-empty-dark.png", theme: "Graphite", dark: true, selectYourImages: true))
        ok(
            "appearance-your-images-empty-light.png renders",
            renderAppearanceShot(
                file: "appearance-your-images-empty-light.png", theme: "Paper", dark: false, selectYourImages: true))
        // Populate 3 synthetic custom images (dark slate, amber dusk, warm paper) and render populated states.
        let synthSpecs: [(String, NSColor, NSColor)] = [
            ("Midnight Ridge.png", hex(0x0F172A), hex(0x38BDF8)),
            ("Amber Dune.png", hex(0x451A03), hex(0xF59E0B)),
            ("Warm Linen.png", hex(0xF5F3EE), hex(0xD6D3CD)),
        ]
        try? FileManager.default.createDirectory(at: shotWallsDir, withIntermediateDirectories: true)
        var synthFiles: [URL] = []
        for (fname, bg, fg) in synthSpecs {
            let u = shotWallsDir.appendingPathComponent(fname)
            if let ctx = Backgrounds.context(640, 400) {
                ctx.setFillColor(bg.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
                ctx.setFillColor(fg.withAlphaComponent(0.65).cgColor)
                ctx.fillEllipse(in: CGRect(x: 200, y: 80, width: 360, height: 260))
                if let img = ctx.makeImage(),
                    let dest = CGImageDestinationCreateWithURL(
                        u as CFURL, UTType.png.identifier as CFString, 1, nil)
                {
                    CGImageDestinationAddImage(dest, img, nil)
                    CGImageDestinationFinalize(dest)
                    synthFiles.append(u)
                }
            }
        }
        let imgSem = DispatchSemaphore(value: 0)
        var importedIDs: [String] = []
        CustomWallStore.add(urls: synthFiles) { added, _, _ in
            importedIDs = added.map(\.id)
            imgSem.signal()
        }
        let imgDeadline = Date().addingTimeInterval(5)
        while imgSem.wait(timeout: .now()) != .success && Date() < imgDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let darkCustomTheme = importedIDs.first.map { "custom:\($0)" } ?? "Graphite"
        ok(
            "appearance-your-images-populated-dark.png renders",
            importedIDs.count == 3
                && renderAppearanceShot(
                    file: "appearance-your-images-populated-dark.png", theme: darkCustomTheme, dark: true,
                    selectYourImages: true)
        )
        ok(
            "appearance-your-images-populated-light.png renders",
            importedIDs.count == 3
                && renderAppearanceShot(
                    file: "appearance-your-images-populated-light.png", theme: darkCustomTheme, dark: false,
                    selectYourImages: true)
        )
    }
    // MARK: 120 FPS performance invariants
    do {
        // a Mac with a 60 Hz screen has a stage of 60: there 60 is the full rate
        let at120 = stageHz == 120
        ok(
            "Tile.gate at a stage of \(stageHz): 60, 120 and 0",
            Tile.gate(60) == (at120 ? 66 : 120) && Tile.gate(120) == (at120 ? 240 : 120) && Tile.gate(0) == 1)
        ok(
            "Tile.pool sizes match 120/60/15/1 fps budgets",
            Tile.pool(120) == 8 && Tile.pool(60) == (at120 ? 5 : 8) && Tile.pool(15) == 3 && Tile.pool(1) == 2)

        let hadClock = UserDefaults.standard.object(forKey: "clock")
        defer {
            if let hadClock {
                UserDefaults.standard.set(hadClock, forKey: "clock")
            } else {
                UserDefaults.standard.removeObject(forKey: "clock")
            }
            HotSettings.shared.refresh()
        }
        UserDefaults.standard.set(false, forKey: "clock")
        let clockOff = !HotSettings.shared.clock
        UserDefaults.standard.set(true, forKey: "clock")
        let clockOn = HotSettings.shared.clock
        ok("HotSettings.shared updates synchronously on setting change", clockOff && clockOn)

        ok(
            "SystemPressure takes pictures and sharpness from windows you do not work in, from no other",
            SystemPressure.shedFPS(60, focused: false, hovered: false, underPressure: true) <= 5
                && SystemPressure.shedRes(1.0, focused: false, hovered: false, underPressure: true) <= 0.5
                && SystemPressure.shedFPS(120, focused: true, hovered: false, underPressure: true) == 120
                && SystemPressure.shedRes(1.0, focused: true, hovered: false, underPressure: true) == 1.0)

        let (swWin, swView, _) = makeCanvas(theme: "Graphite")
        let switcher = Switcher(swView)
        switcher.show()
        let initialRowIDs = switcher.rows.subviews.map(ObjectIdentifier.init)
        switcher.field.stringValue = "a"
        switcher.filter()
        switcher.pick = 0
        switcher.show()
        switcher.field.stringValue = ""
        switcher.filter()
        switcher.pick = min(1, max(0, switcher.shownItems.count - 1))
        switcher.show()
        let afterRowIDs = switcher.rows.subviews.map(ObjectIdentifier.init)
        ok(
            "Switcher pools 7 row views across repeated queries and moves",
            initialRowIDs.count == 7 && afterRowIDs == initialRowIDs)
        swWin.contentView = nil

        swWin.contentView = swView  // the spring runs for a canvas in a window only
        let still = CALayer()
        still.addSublayer(CALayer())
        Backgrounds.steerParallax(
            in: still, view: swView, cameraOffset: .zero, scale: 1, pointer: CGPoint(x: 0.9, y: 0.1), intensity: 1,
            calm: false)
        ok("Backgrounds.steerParallax starts the spring", Backgrounds.isParallaxSpringRunning)
        var settled = false
        for _ in 0..<240 {
            if !Backgrounds.stepParallax(dt: 1.0 / 120.0) {
                settled = true
                break
            }
        }
        ok("Backgrounds.stepParallax settles cleanly to false", settled && !Backgrounds.isParallaxSpringRunning)
        swWin.contentView = nil

        var fall = LidFall()
        let start = fall.take(120, at: 0.0)
        let gentle = fall.take(118, at: 0.12)
        let fast = fall.take(108, at: 0.24)
        var reopened = LidFall()
        _ = reopened.take(68, at: 0.0)
        let lowDrop = reopened.take(65, at: 0.12)
        let rise = reopened.take(75, at: 0.24)
        ok(
            "LidFall distinguishes aborted/gentle movement from real close",
            !start && !gentle && fast && lowDrop && !rise)

        // Concurrent HotSettings reads + refreshes under OSAllocatedUnfairLock (zero exclusivity traps).
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            for _ in 0..<250 {
                if i % 2 == 0 {
                    HotSettings.shared.refresh()
                } else {
                    _ = HotSettings.shared.calm
                    _ = HotSettings.shared.depth
                    _ = HotSettings.shared.focusBackdrop
                    _ = HotSettings.shared.themeLight
                }
            }
        }
        ok(
            "HotSettings holds the settings after concurrent reads and refreshes",
            HotSettings.shared.focusBackdrop == Settings.shared.string(.focusBackdrop))

        // Tile + Ears setup barrier drains per-tile setupQueues and Ears.setupQueue cleanly.
        let barrierTile = Tile(id: 9901, window: nil2(), size: CGSize(width: 800, height: 600), origin: .zero)
        barrierTile.rest()
        let setupGroup = DispatchGroup()
        Tile.drainAllSetups(tiles: [barrierTile], includeEars: true, in: setupGroup)
        ok(
            "Tile.drainAllSetups drains per-tile setupQueue, Ears.setupQueue, and Tile.setup",
            setupGroup.wait(timeout: .now() + 1) == .success)
        ok("CanvasView.drainPIDAXQueues completes promptly", CanvasView.drainPIDAXQueues(timeout: 1))

        // CanvasView.latestSurface(for:) syncs fresh surface/rect from directFeed when armed.
        let (lsWin, lsView, lsTiles) = makeCanvas(theme: "Graphite")
        let lsTile = lsTiles[0]
        if let surf = IOSurface(properties: [
            .width: 32, .height: 32, .bytesPerElement: 4, .bytesPerRow: 128,
            .pixelFormat: kCVPixelFormatType_32BGRA,
        ]),
            let p = Presenter(CGSize(width: 32, height: 32), CGColorSpaceCreateDeviceRGB())
        {
            let cropRect = CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.7)
            lsView.directTile = lsTile
            lsView.directLast = nil
            lsTile.armDirectFeed(
                presenter: p, width: 32, height: 32, crop: CGRect(x: 0, y: 0, width: 32, height: 32),
                rect: cropRect, surface: surf, reportMeter: false)
            let (gotSurface, gotRect) = lsView.latestSurface(for: lsTile)
            ok(
                "CanvasView.latestSurface(for:) syncs newest directFeed surface and rect",
                (gotSurface as AnyObject?) === surf && gotRect == cropRect)
            _ = lsTile.clearDirectFeed()
            lsView.directTile = nil
            lsView.directLast = nil
            p.teardown()
        }
        lsWin.contentView = nil

        // Zero-shift launch restore: showSaved -> takeOver preserves frame & waking veil/light;
        // finishWaking clears both cleanly; calm: the light stands still.
        do {
            let savedArg = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            defer {
                UserDefaults.standard.setVolatileDomain(savedArg, forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
            }
            UserDefaults.standard.setVolatileDomain(
                ["theme": "Graphite", "motion": true], forName: UserDefaults.argumentDomain)
            HotSettings.shared.refresh()

            let lWin = CanvasWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: .borderless,
                backing: .buffered, defer: false)
            lWin.isReleasedWhenClosed = false
            let lView = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
            lWin.contentView = lView
            lView.piles = []
            lView.splits = []
            lView.savedPlaces = ["501": [100, 50, 0, 1.0, 1200, 780]]
            lView.tileTitles = ["501": "Saved Docs"]
            lView.showSaved()
            let ph = lView.loaders.first
            let phFrame = ph?.layer.frame ?? .zero
            let phWaking = ph.map { lView.isWaking($0) } ?? false
            let phHasVeil = (ph?.veil?.opacity ?? 0) > 0
            let phHasDot = ph?.shimmer?.superlayer != nil
            var framePreserved = false
            var takeoverWaking = false
            var takeoverVeil = false
            var takeoverDot = false
            var clearedAfterFinish = false
            var calmNoPulse = false
            if let ph {
                let real = lView.add(
                    id: 501, window: nil2(), size: ph.size, centre: ph.layer.position, appearing: false)
                lView.takeOver(ph, by: real)
                framePreserved = real.layer.frame == phFrame
                takeoverWaking = lView.isWaking(real)
                takeoverVeil = (real.veil?.opacity ?? 0) > 0
                takeoverDot = real.shimmer?.superlayer === real.layer
                lView.finishWaking(real, animated: false)
                clearedAfterFinish =
                    !lView.isWaking(real) && (real.veil?.opacity ?? 0) == 0 && real.shimmer == nil

                UserDefaults.standard.setVolatileDomain(
                    ["theme": "Graphite", "motion": false], forName: UserDefaults.argumentDomain)
                HotSettings.shared.refresh()
                lView.setWaking(real, true, animated: false)
                calmNoPulse =
                    real.shimmer != nil && real.shimmer?.sublayers == nil && real.shimmer?.animationKeys() == nil
                lView.finishWaking(real, animated: false)
            }
            ok(
                "showSaved -> takeOver preserves frame and waking veil/light, finishWaking clears both",
                phWaking && phHasVeil && phHasDot && framePreserved && takeoverWaking && takeoverVeil && takeoverDot
                    && clearedAfterFinish)
            ok("calm mode: the light on a waking window stands still", calmNoPulse)
            lWin.contentView = nil
            lWin.close()
        }

        // Waking placeholder click-to-prioritize sets launchClickTarget instead of falling through to empty canvas.
        do {
            let pWin = CanvasWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: .borderless,
                backing: .buffered, defer: false)
            pWin.isReleasedWhenClosed = false
            let pView = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
            pWin.contentView = pView
            pView.piles = []
            pView.splits = []
            pView.savedPlaces = ["601": [0, 0, 0, 1.0, 1200, 780]]
            pView.tileTitles = ["601": "Priority Window"]
            pView.showSaved()
            var hitLoader = false
            var prioritizedID: CGWindowID?
            if let ph = pView.loaders.first {
                let r = pView.cam.toView(ph.layer.frame)
                let pt = CGPoint(x: r.midX, y: r.midY)
                hitLoader = pView.underPointer(pt).1 === ph
                for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard
                        let e = NSEvent.mouseEvent(
                            with: kind, location: pView.convert(pt, to: nil), modifierFlags: [], timestamp: 0,
                            windowNumber: pWin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                    else { continue }
                    kind == .leftMouseDown ? pView.mouseDown(with: e) : pView.mouseUp(with: e)
                }
                prioritizedID = pView.launchClickTarget?.id
            }
            pView.clearLaunchClickTarget()
            ok(
                "clicking a waking placeholder hits the loader and sets launchClickTarget",
                hitLoader && prioritizedID == 601 && pView.launchClickTarget == nil)
            pWin.contentView = nil
            pWin.close()
        }

        // SwitcherRow clears stale bold/semibold highlight when query is cleared on the same item.
        do {
            let (hlWin, hlView, hlTiles) = makeCanvas(theme: "Graphite")
            let hlSw = Switcher(hlView)
            hlTiles[0].used = 1000
            let bodyFont = Tokens.font(Tokens.body)
            let matchFont = NSFont.systemFont(ofSize: Tokens.body.size, weight: .semibold)
            func hasMatchFontRun(in attr: NSAttributedString) -> Bool {
                var found = false
                attr.enumerateAttribute(.font, in: NSRange(location: 0, length: attr.length)) { val, _, stop in
                    if let f = val as? NSFont, f == matchFont, f != bodyFont {
                        found = true
                        stop.pointee = true
                    }
                }
                return found
            }
            hlSw.field.stringValue = "Window 1"
            hlSw.filter()
            hlSw.show()
            let targetName = hlSw.shownItems.first?.name ?? ""
            let row = hlSw.rows.subviews.first as? SwitcherRow
            let titleField = row?.subviews.compactMap { $0 as? NSTextField }.first {
                $0.attributedStringValue.string == targetName
            }
            let boldWhenQueried = titleField.map { hasMatchFontRun(in: $0.attributedStringValue) } ?? false
            hlSw.field.stringValue = ""
            hlSw.filter()
            hlSw.show()
            let clearedTitleField = row?.subviews.compactMap { $0 as? NSTextField }.first {
                $0.attributedStringValue.string == targetName
            }
            let sameItemTop = hlSw.shownItems.first?.name == targetName
            let boldCleared =
                clearedTitleField.map { !hasMatchFontRun(in: $0.attributedStringValue) } ?? false
            ok(
                "SwitcherRow clears stale bold highlight when query is cleared on the same item",
                sameItemTop && boldWhenQueried && boldCleared)
            hlWin.contentView = nil
            hlWin.close()
        }

        // MARK: 9. Multi-tab close confirmation end-to-end, keyboard safety, privacy & dark/light visual snapshots
        do {
            let oldSetting = Settings.shared.bool(.confirmCloseMultiTab)
            Settings.shared.set(.confirmCloseMultiTab, true)
            defer {
                CloseConfirm.testTabCountProvider = nil
                Settings.shared.set(.confirmCloseMultiTab, oldSetting)
            }

            func keyEvt(_ code: Int, mods: NSEvent.ModifierFlags = [], chars: String = "") -> NSEvent {
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil,
                    characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code))!
            }

            // 9a. Tier 0 bypass: standalone web app & setting OFF close immediately with zero probe calls.
            let (ccWin, ccView, ccTiles) = makeCanvas(theme: "Graphite")
            for t in ccTiles { t.ownerPid = 99_999_999 }
            var probeCalls = 0
            CloseConfirm.testTabCountProvider = { _ in
                probeCalls += 1
                return .exact(14)
            }

            hookWeb.insert(ccTiles[2].id)
            defer { hookWeb.remove(ccTiles[2].id) }
            ccView.requestClose(ccTiles[2])
            hookWeb.remove(ccTiles[2].id)
            ok(
                "CloseConfirm Tier 0: standalone web app closes immediately without probing or opening sheet",
                ccTiles[2].closing && ccView.modal == nil && probeCalls == 0)

            Settings.shared.set(.confirmCloseMultiTab, false)
            ccView.requestClose(ccTiles[3])
            ok(
                "CloseConfirm Tier 0: setting OFF closes immediately without probing or opening sheet",
                ccTiles[3].closing && ccView.modal == nil && probeCalls == 0)
            Settings.shared.set(.confirmCloseMultiTab, true)

            // 9b. Tier 1 single-tab instant close.
            CloseConfirm.testTabCountProvider = { t in
                t.id == ccTiles[1].id ? .exact(1) : .exact(14)
            }
            ccView.requestClose(ccTiles[1])
            ok(
                "CloseConfirm Tier 1: confirmed single-tab window closes immediately",
                ccTiles[1].closing && ccView.modal == nil)

            // 9c. Multi-tab single window opens confirmation sheet; keyboard safety checks.
            ccTiles[0].tabTitle = "Design System — Documentation"
            ccView.requestClose(ccTiles[0])
            let openedSingle =
                ccView.modal?.kind == .closeConfirm
                && ccView.closeConfirm?.model.headline == "Close window with 14 tabs?"
                && ccView.closeConfirm?.focused == .cancel && !ccTiles[0].closing
            ok("CloseConfirm opens glass sheet for 14-tab window with safe Cancel focus", openedSingle)
            snap(ccView, "\(dir)/close-confirm-single-dark.png")

            // Escape cancels without closing.
            ccView.keyDown(with: keyEvt(kVK_Escape))
            ok("CloseConfirm Escape cancels safely without closing tile", ccView.modal == nil && !ccTiles[0].closing)

            // Bare Return on default Cancel focus cancels safely; "Don't ask again" must NOT commit on Cancel.
            ccView.requestClose(ccTiles[0])
            ccView.closeConfirm?.checkbox.toggle()
            let checkedBeforeCancel = ccView.closeConfirm?.dontAskAgain == true
            ccView.keyDown(with: keyEvt(kVK_Return, chars: "\r"))
            ok(
                "CloseConfirm bare Return cancels safely and never commits Don't ask again",
                checkedBeforeCancel && ccView.modal == nil && !ccTiles[0].closing
                    && Settings.shared.bool(.confirmCloseMultiTab))

            // Pressing close hotKey (⌃⌥W, index 3 -> id 63) while sheet is open cancels without re-opening.
            ccView.requestClose(ccTiles[0])
            ccView.hotKey(63)
            ok(
                "CloseConfirm ⌃⌥W while open cancels cleanly without flicker loop",
                ccView.modal == nil && !ccTiles[0].closing)

            // Tab moves focus Cancel -> Confirm -> Don't ask again -> Cancel; Cmd+Return confirms & commits Don't ask again.
            ccView.requestClose(ccTiles[0])
            ccView.keyDown(with: keyEvt(kVK_Tab, chars: "\t"))
            let tabbedToConfirm = ccView.closeConfirm?.focused == .confirm
            ccView.keyDown(with: keyEvt(kVK_Tab, chars: "\t"))
            let tabbedToCheck = ccView.closeConfirm?.focused == .dontAsk
            ccView.keyDown(with: keyEvt(kVK_Space, chars: " "))
            let toggledBySpace = ccView.closeConfirm?.dontAskAgain == true
            ccView.keyDown(with: keyEvt(kVK_Tab, mods: .shift, chars: "\t"))
            let shiftTabbedBack = ccView.closeConfirm?.focused == .confirm
            ccView.keyDown(with: keyEvt(kVK_Return, mods: .command, chars: "\r"))
            ok(
                "CloseConfirm Tab/Shift-Tab/Space focus loop and Cmd+Return confirm + commit Don't ask again",
                tabbedToConfirm && tabbedToCheck && toggledBySpace && shiftTabbedBack
                    && ccView.modal == nil && ccTiles[0].closing && !Settings.shared.bool(.confirmCloseMultiTab))
            Settings.shared.set(.confirmCloseMultiTab, true)
            ccWin.contentView = nil
            ccWin.close()

            // 9d. Multi-select (3 windows / 14 tabs), selection preservation on Cancel, concealed privacy, unknown fallback,
            // Switcher closeCurrent integration, and Dark + Light visual snapshots.
            let (msWin, msView, msTiles) = makeCanvas(theme: "Graphite")
            for t in msTiles { t.ownerPid = 99_999_999 }
            msTiles[0].tabTitle = "Roadmap & Specs"
            msTiles[1].tabTitle = "Top Secret Page Title"
            msTiles[2].tabTitle = "Pull Requests"
            msTiles[3].appName = "Firefox"
            msTiles[3].tabTitle = "Release Notes"
            msView.concealed.insert(String(msTiles[1].id))
            defer { msView.concealed.remove(String(msTiles[1].id)) }

            CloseConfirm.testTabCountProvider = { t in
                switch t.id {
                case msTiles[0].id: return .exact(8)
                case msTiles[1].id: return .exact(5)
                case msTiles[2].id: return .exact(1)
                default: return .unknown
                }
            }
            msView.choose([msTiles[0].id, msTiles[1].id, msTiles[2].id])
            msView.requestClose(msView.picks)
            let multiModel = msView.closeConfirm?.model
            let concealedRow = multiModel?.rows.first { $0.id == msTiles[1].id }
            ok(
                "CloseConfirm multi-select aggregates 3 windows / 14 tabs and masks concealed window title",
                msView.modal?.kind == .closeConfirm && multiModel?.headline == "Close 3 windows with 14 tabs?"
                    && multiModel?.rows.map(\.id) == [msTiles[0].id, msTiles[1].id, msTiles[2].id]
                    && concealedRow?.displayName == Copy.Strip.hiddenTitle
                    && concealedRow?.displayName.contains("Top Secret") == false)
            snap(msView, "\(dir)/close-confirm-multi-dark.png")

            msView.closeConfirm?.cancel()
            ok(
                "CloseConfirm Cancel preserves multi-select chosen set and pickBar intact",
                msView.modal == nil && msView.chosen == Set([msTiles[0].id, msTiles[1].id, msTiles[2].id])
                    && msView.pickBar != nil && msTiles.prefix(3).allSatisfy { !$0.closing })
            msView.choose([])

            // Unknown tab count (e.g. single-tab Firefox, Zen, or collapsed Arc sidebar) must NOT trigger a false prompt.
            msView.requestClose(msTiles[3])
            ok(
                "CloseConfirm skips false confirmation sheet for unknown single-tab Firefox window",
                msView.modal == nil && msTiles[3].closing)
            msTiles[3].closing = false

            // Switcher closeCurrent: multi-tab opens confirmation sheet (replaces Switcher); 1-tab prunes immediately.
            msView.openSwitcher()
            if let sw = msView.switcher,
                let idx = sw.shownItems.firstIndex(where: { $0.tile.id == msTiles[0].id && $0.browserTab == nil })
            {
                sw.pick = idx
                sw.closeCurrent()
            }
            ok(
                "Switcher closeCurrent on multi-tab window opens closeConfirm without closing tile yet",
                msView.modal?.kind == .closeConfirm && !msTiles[0].closing)
            msView.closeModal(animated: false)

            msView.openSwitcher()
            if let sw = msView.switcher,
                let idx = sw.shownItems.firstIndex(where: { $0.tile.id == msTiles[2].id && $0.browserTab == nil })
            {
                sw.pick = idx
                sw.closeCurrent()
                let pruned = !sw.windowItems.contains { $0.tile.id == msTiles[2].id }
                ok(
                    "Switcher closeCurrent on 1-tab window closes immediately and prunes Switcher row",
                    msTiles[2].closing && msView.modal?.kind == .switcher && pruned)
            } else {
                ok("Switcher located 1-tab window row", false)
            }
            msView.closeModal(animated: false)
            // Dismissing Switcher cancels in-flight Tier 2 close probes so sheet never pops after Switcher closed;
            // closing a disjoint web app (Tier 0) does not cancel an unrelated pending probe.
            msView.openSwitcher()
            msView.closeProbes[777] = [msTiles[0].id]
            msView.closeModal(animated: false)
            let switcherClearedProbe = msView.closeProbes.isEmpty
            msView.closeProbes[778] = [msTiles[0].id]
            let webTile = msView.add(
                id: 99_779, window: nil2(), size: CGSize(width: 600, height: 400), centre: CGPoint(x: 900, y: 0),
                appearing: false)
            webTile.ownerPid = 99_999_999
            hookWeb.insert(webTile.id)
            defer { hookWeb.remove(webTile.id) }
            msView.requestClose(webTile)
            let disjointKept = msView.closeProbes[778] == [msTiles[0].id] && webTile.closing
            msView.cancelCloseProbes()
            ok(
                "Switcher closeModal cancels pending probes and disjoint Tier 0 web-app close preserves unrelated probes",
                switcherClearedProbe && disjointKept)
            msView.concealed.remove(String(msTiles[1].id))
            // Focus Mode bar hides cleanly when a confirmation modal opens.
            msView.fly = nil
            msView.focus = msTiles[0]
            msView.full = (msTiles[0].id, msTiles[0].size)
            msView.cam = msView.tileView(msTiles[0])
            msView.showHead(msTiles[0])
            let headShownBefore = msView.headUp && msView.focusBar != nil
            msView.requestClose(msTiles[0])
            let closeModalDeadline = Date().addingTimeInterval(1.5)
            while msView.modal?.kind != .closeConfirm || msView.focusBar != nil, Date() < closeModalDeadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            ok(
                "openModal(.closeConfirm) hides Focus Mode top bar cleanly",
                headShownBefore && msView.modal?.kind == .closeConfirm && !msView.headUp && msView.focusBar == nil)
            msView.closeModal(animated: false)
            msView.full = nil
            msWin.contentView = nil
            msWin.close()

            // Light theme (Paper) single-window + multi-window PNG snapshots + live paintInk verification.
            let (ltWin, ltView, ltTiles) = makeCanvas(theme: "Paper")
            for t in ltTiles { t.ownerPid = 99_999_999 }
            ltTiles[0].tabTitle = "Architecture Specification"
            ltTiles[1].tabTitle = "Private Research"
            ltTiles[1].incognito = true
            ltTiles[2].tabTitle = "Pull Requests"
            CloseConfirm.testTabCountProvider = { t in
                switch t.id {
                case ltTiles[0].id: return .exact(14)
                case ltTiles[1].id: return .atLeast(45)
                default: return .exact(1)
                }
            }
            ltView.requestClose(ltTiles[0])
            snap(ltView, "\(dir)/close-confirm-single-light.png")
            ltView.closeModal(animated: false)

            ltView.requestClose([ltTiles[0], ltTiles[1], ltTiles[2]])
            ltView.paintInk(Settings.shared.theme)
            snap(ltView, "\(dir)/close-confirm-multi-light.png")
            ok(
                "CloseConfirm renders cleanly in Paper light theme with private/atLeast multi-window rows",
                ltView.modal?.kind == .closeConfirm && ltView.closeConfirm?.model.hasPrivateWindow == true)
            ltView.closeModal(animated: false)
            ltWin.contentView = nil
            ltWin.close()
        }
    }

    // MARK: 8. Core Upgrades (reboot layout, instant ⌘N, Switcher split/stability, CloseConfirm, Split hover pills, live display adapt)
    do {
        // 8.1 Keep layout across Mac restarts (LaunchMeta backwards-compat + rebootHeirMap 1-to-1 + rekey)
        let oldMetaJSON = Data(#"{"bundleID":"com.google.Chrome","profile":"Work","incognito":false,"number":1}"#.utf8)
        let oldMeta = try? JSONDecoder().decode(LaunchMeta.self, from: oldMetaJSON)
        ok(
            "LaunchMeta decodes legacy JSON without domain/titleTokens/appName",
            oldMeta?.bundleID == "com.google.Chrome" && oldMeta?.profile == "Work" && oldMeta?.domain == nil)

        let (rbWin, rbView, rbTiles) = makeCanvas(theme: "Graphite")
        rbView.savedPlaces = [
            "101": [100, 200, 50, 0.85, 1100, 720],
            "102": [1400, 200, 40, 1.0, 1100, 720],
            "103": [2600, 200, 30, 0.9, 900, 700],
        ]
        rbView.tileTitles = [
            "101": "Pull Requests - github.com",
            "102": "Documentation - docs.example.com",
            "103": "Reference - developer.apple.com",
        ]
        rbView.launchMeta = [
            "101": LaunchMeta(
                bundleID: "com.google.Chrome", profile: "Work", incognito: false, number: 1,
                domain: "github.com", titleTokens: ["pull", "requests", "github"]),
            "102": LaunchMeta(
                bundleID: "com.google.Chrome", profile: "Personal", incognito: false, number: 2,
                domain: "docs.example.com", titleTokens: ["documentation", "docs", "example"]),
            "103": LaunchMeta(
                bundleID: "com.apple.Safari", profile: nil, incognito: false, number: 3,
                domain: "developer.apple.com", titleTokens: ["reference", "developer", "apple"]),
        ]
        rbView.launchIDs = ["101", "102", "103"]
        rbView.savedAt = Date()
        rbView.piles = [[101, 102]]
        rbView.splits = [
            SplitPair(
                left: 101, right: 102, leftWas: CGSize(width: 1100, height: 720),
                rightWas: CGSize(width: 1100, height: 720), leftZoom: 0.85, rightZoom: 1.0, ratio: .even)
        ]
        let heirs = rbView.rebootHeirMap(
            candidates: [
                (
                    id: 5001, bundleID: "com.google.Chrome", appName: nil, profile: "Work", incognito: false,
                    title: "Pull Requests - github.com"
                ),
                (
                    id: 5002, bundleID: "com.google.Chrome", appName: nil, profile: "Personal", incognito: false,
                    title: "Documentation - docs.example.com"
                ),
                (
                    id: 5003, bundleID: "com.apple.Safari", appName: "Safari", profile: nil, incognito: false,
                    title: "Reference - developer.apple.com"
                ),
            ],
            excludingLiveIDs: [])
        ok(
            "rebootHeirMap matches all 3 rebooted windows 1-to-1 with zero duplicate slots",
            heirs[5001] == "101" && heirs[5002] == "102" && heirs[5003] == "103" && Set(heirs.values).count == 3)
        ok(
            "savedPlaceCompatible rejects reused CGWindowID from different browser or incognito state",
            rbView.savedPlaceCompatible(key: "101", bundleID: "com.google.Chrome", incognito: false)
                && !rbView.savedPlaceCompatible(key: "101", bundleID: "com.apple.Safari", incognito: false)
                && !rbView.savedPlaceCompatible(key: "101", bundleID: "com.google.Chrome", incognito: true))
        rbView.rekey("101", to: "5001")
        rbView.rekey("102", to: "5002")
        ok(
            "rekey carries saved place, launchMeta, stack membership, and split pair across reboot",
            rbView.savedPlaces["5001"] != nil && rbView.launchMeta["5001"]?.domain == "github.com"
                && rbView.piles == [[5001, 5002]] && rbView.splits.first?.left == 5001
                && rbView.splits.first?.right == 5002)
        rbWin.contentView = nil
        rbWin.close()
        _ = rbTiles

        // 8.2 Instant ⌘N for every browser (remembers lastBrowserBundleID & lastBrowserProfile safely)
        let testDefaults = MemoryDefaults()
        let dummyURL = URL(fileURLWithPath: "/Applications")
        let allBrowsers = [
            BrowserDescriptor(
                bundleID: "com.google.Chrome", shortName: "Chrome", fullName: "Google Chrome",
                engine: .chromium, privateLabel: "Incognito", url: dummyURL, isRunning: true, pid: 100),
            BrowserDescriptor(
                bundleID: "com.apple.Safari", shortName: "Safari", fullName: "Safari",
                engine: .webkit, privateLabel: "Private", url: dummyURL, isRunning: true, pid: 101),
            BrowserDescriptor(
                bundleID: "org.mozilla.firefox", shortName: "Firefox", fullName: "Firefox",
                engine: .gecko, privateLabel: "Private", url: dummyURL, isRunning: true, pid: 102),
            BrowserDescriptor(
                bundleID: "com.brave.Browser", shortName: "Brave", fullName: "Brave Browser",
                engine: .chromium, privateLabel: "Private", url: dummyURL, isRunning: false, pid: nil),
            BrowserDescriptor(
                bundleID: "com.microsoft.edgemac", shortName: "Edge", fullName: "Microsoft Edge",
                engine: .chromium, privateLabel: "InPrivate", url: dummyURL, isRunning: false, pid: nil),
            BrowserDescriptor(
                bundleID: "company.thebrowser.Browser", shortName: "Arc", fullName: "Arc",
                engine: .chromium, privateLabel: "Incognito", url: dummyURL, isRunning: true, pid: 105),
            BrowserDescriptor(
                bundleID: "company.thebrowser.dia", shortName: "Dia", fullName: "Dia",
                engine: .chromium, privateLabel: "Incognito", url: dummyURL, isRunning: true, pid: 106),
        ]
        NewWindowPopoverView.rememberBrowser(bundleID: "com.google.Chrome", profile: "Work", defaults: testDefaults)
        let chromeTarget = NewWindowPopoverView.resolveNewWindowTarget(
            browsers: allBrowsers,
            savedBrowserID: testDefaults.string(forKey: NewWindowPopoverView.lastBrowserKey),
            savedProfile: testDefaults.string(forKey: NewWindowPopoverView.lastBrowserProfileKey))
        ok(
            "Instant ⌘N remembers Chrome + Work profile",
            chromeTarget?.bundleID == "com.google.Chrome" && chromeTarget?.profile == "Work")
        NewWindowPopoverView.rememberBrowser(bundleID: "org.mozilla.firefox", profile: nil, defaults: testDefaults)
        let firefoxTarget = NewWindowPopoverView.resolveNewWindowTarget(
            browsers: allBrowsers,
            savedBrowserID: testDefaults.string(forKey: NewWindowPopoverView.lastBrowserKey),
            savedProfile: testDefaults.string(forKey: NewWindowPopoverView.lastBrowserProfileKey))
        ok(
            "Switching last browser to Firefox clears stale Chrome profile and resolves Firefox",
            firefoxTarget?.bundleID == "org.mozilla.firefox" && firefoxTarget?.profile == nil)
        let allResolved = allBrowsers.allSatisfy { b in
            NewWindowPopoverView.rememberBrowser(bundleID: b.bundleID, profile: nil, defaults: testDefaults)
            return NewWindowPopoverView.resolveNewWindowTarget(
                browsers: allBrowsers,
                savedBrowserID: testDefaults.string(forKey: NewWindowPopoverView.lastBrowserKey),
                savedProfile: testDefaults.string(forKey: NewWindowPopoverView.lastBrowserProfileKey))?.bundleID
                == b.bundleID
        }
        ok("Instant ⌘N resolves every supported browser (Chrome/Safari/Firefox/Brave/Edge/Arc/Dia)", allResolved)

        // 8.3 Switcher ⌥↩ Open in Split + stable live refresh filtering
        let prevTabsProvider = Switcher.testTabsProvider
        Switcher.testTabsProvider = nil
        defer { Switcher.testTabsProvider = prevTabsProvider }
        let (swsWin, swsView, swsTiles) = makeCanvas(theme: "Graphite")
        for t in swsTiles { t.region = CGRect(origin: CGPoint(x: 4000, y: 0), size: t.size) }
        swsView.focus = swsTiles[0]
        swsView.openSwitcher()
        if let sw = swsView.switcher {
            ok("Switcher footer shows ⌥↩ Split hint", sw.hintBar.stringValue.contains("Split"))
            // Verify live refresh preserves row order and keeps selected row pinned under cursor.
            let winRowsBefore = sw.shownItems.map { $0.tile.id }
            let pickedIDBefore = sw.currentItem?.tile.id
            let lateTab = BrowserTab(
                id: "late-1", windowID: swsTiles[3].id, index: 0, title: "Docs Late Arrival",
                url: "https://example.com/late", active: true)
            sw.tabItems.append(
                .tab(
                    tile: swsTiles[3], tab: lateTab, windowName: "Spotify", detail: "Tab",
                    text: "Docs Late Arrival", used: 999_999))
            sw.filter(isLiveRefresh: true)
            ok(
                "Switcher live refresh preserves existing row order and selected item",
                sw.shownItems.count == winRowsBefore.count + 1
                    && sw.shownItems.prefix(winRowsBefore.count).map { $0.tile.id } == winRowsBefore
                    && sw.currentItem?.tile.id == pickedIDBefore)
            // Select tile 1 and open side-by-side in Split with focused tile 0 via ⌥↩ flow.
            if let idx = sw.shownItems.firstIndex(where: { $0.tile.id == swsTiles[1].id && $0.browserTab == nil }) {
                sw.pick = idx
                sw.openInSplit()
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            ok(
                "Switcher openInSplit opens active + selected windows side-by-side in Split",
                swsView.splitPair?.has(swsTiles[0].id) == true && swsView.splitPair?.has(swsTiles[1].id) == true
                    && swsView.splitSeam != nil)
        } else {
            ok("Switcher openInSplit setup", false)
        }
        swsView.endSplitPair(animated: false)
        swsWin.contentView = nil
        swsWin.close()

        // 8.4 Smarter multi-tab close prompt unit checks
        ok(
            "TabCountResult only requires confirmation when count is confirmed > 1",
            !TabCountResult.unknown.requiresConfirmation
                && !TabCountResult.exact(0).requiresConfirmation
                && !TabCountResult.exact(1).requiresConfirmation
                && TabCountResult.exact(2).requiresConfirmation
                && TabCountResult.atLeast(2).requiresConfirmation)
        let mixedMulti = CloseConfirmModel(targets: [
            CloseTargetSummary(
                id: 1, displayName: "Work", browserName: "Chrome", bundleID: chromeID,
                isWebApp: false, incognito: false, concealed: false, tabCount: .exact(4), appIcon: nil),
            CloseTargetSummary(
                id: 2, displayName: "Docs", browserName: "Firefox", bundleID: "org.mozilla.firefox",
                isWebApp: false, incognito: false, concealed: false, tabCount: .unknown, appIcon: nil),
        ])
        ok(
            "Mixed multi-window close with confirmed > 1 still prompts and includes unknown detail",
            mixedMulti.needsConfirmation && mixedMulti.subtitle.contains("4"))

        // 8.5 Split divider hover labels (Graphite + Paper, quick-close callbacks, resetForReuse)
        for theme in ["Graphite", "Paper"] {
            UserDefaults.standard.setVolatileDomain(["theme": theme], forName: UserDefaults.argumentDomain)
            let seam = SplitSeamView(frame: NSRect(x: 0, y: 0, width: SplitSeamView.viewWidth, height: 700))
            seam.setTitles(left: "Left Research Window", right: "Right Editor Window")
            seam.paintTheme()
            var closedSides: [Bool] = []
            seam.onCloseSide = { closedSides.append($0) }
            seam.testSetShown(true)
            seam.testLeftCloseBtn.fire()
            seam.testRightCloseBtn.fire()
            let shownOK =
                !seam.testLeftTitlePill.isHidden && !seam.testRightTitlePill.isHidden
                && seam.testLeftTitle == "Left Research Window"
                && seam.testRightTitle == "Right Editor Window"
                && closedSides == [true, false]
                && seam.takes(NSPoint(x: seam.testLeftTitlePill.frame.midX, y: seam.testLeftTitlePill.frame.midY))
                && !seam.takes(NSPoint(x: 10, y: 10))
            var under = false
            seam.whileMenu {
                seam.pointer(at: nil, CACurrentMediaTime() + 10)
                under = seam.shown
            }
            ok("the split's bar stays while its menu is open in \(theme)", under)
            seam.testSetShown(true)
            seam.resetForReuse()
            ok(
                "SplitSeamView hover title pills & quick-close work in \(theme) and reset cleanly",
                shownOK && seam.testLeftTitlePill.isHidden && seam.testRightTitlePill.isHidden && !seam.shown)
        }
        UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)

        // 8.6 Live display sizing & refresh adaptation (Retina <-> 4K + DisplayGate guard)
        let to4K = planDisplayAdaptation(
            screenSize: CGSize(width: 3840, height: 2160), safeAreaTop: 0, screenMaxHz: 60, stageHzCap: 120,
            allRealScreens: [(width: 3840, backing: 1)], currentTileSize: CGSize(width: 1728, height: 1080),
            currentStageScale: 2, currentActiveHz: 120)
        ok(
            "planDisplayAdaptation adapts 1728@120Hz -> 3840x2160@60Hz (1x stage, rate & swap flagged)",
            to4K.tileSize == CGSize(width: 3840, height: 2160) && to4K.pixelScale == 1 && to4K.maxHz == 60
                && to4K.needsStageSwap && to4K.needsRateUpdate)
        let toRetina = planDisplayAdaptation(
            screenSize: CGSize(width: 1728, height: 1117), safeAreaTop: 37, screenMaxHz: 120, stageHzCap: 120,
            allRealScreens: [(width: 1728, backing: 2)], currentTileSize: CGSize(width: 3840, height: 2160),
            currentStageScale: 1, currentActiveHz: 60)
        ok(
            "planDisplayAdaptation adapts 4K@60Hz -> notched Retina 1728x1080@120Hz (2x stage)",
            toRetina.tileSize == CGSize(width: 1728, height: 1080) && toRetina.pixelScale == 2 && toRetina.maxHz == 120
                && toRetina.needsStageSwap && toRetina.needsRateUpdate)
        let jitter = planDisplayAdaptation(
            screenSize: CGSize(width: 1728.4, height: 1080.2), safeAreaTop: 0, screenMaxHz: 120, stageHzCap: 120,
            allRealScreens: [(width: 1728, backing: 2)], currentTileSize: CGSize(width: 1728, height: 1080),
            currentStageScale: 2, currentActiveHz: 120)
        ok("planDisplayAdaptation ignores sub-2pt jitter", !jitter.needsStageSwap && !jitter.needsRateUpdate)
        ok(
            "canAdaptDisplayStage blocks swaps when DisplayGate is busy or another swap is dying",
            canAdaptDisplayStage(
                displayQuiet: true, dyingEmpty: true, growing: false, hasStage: true, lidClosed: false,
                systemAsleep: false, sessionInactive: false, pageUp: false, inInteraction: false)
                && !canAdaptDisplayStage(
                    displayQuiet: false, dyingEmpty: true, growing: false, hasStage: true, lidClosed: false,
                    systemAsleep: false, sessionInactive: false, pageUp: false, inInteraction: false)
                && !canAdaptDisplayStage(
                    displayQuiet: true, dyingEmpty: false, growing: false, hasStage: true, lidClosed: false,
                    systemAsleep: false, sessionInactive: false, pageUp: false, inInteraction: false)
        )
        let prevTileSize = CanvasView.tileSize
        defer { CanvasView.setTileSize(prevTileSize) }
        CanvasView.setTileSize(CGSize(width: 2560, height: 1440))
        ok(
            "CanvasView.setTileSize updates both tileSize and workSize live",
            CanvasView.tileSize == CGSize(width: 2560, height: 1440)
                && CanvasView.workSize.width == 2560 - 2 * CanvasView.margin)
        // Regression: adaptToCurrentDisplay must not recurse synchronously when DisplayGate is quiet and an
        // interaction/growing flag blocks adaptation; it must mark deferredSetLive = true and retry async.
        if let scr = canvasScreen() {
            let prevLastChange = DisplayGate.lastChange
            let prevHz = Tile.activeMaxHz
            let prevAdaptTileSize = CanvasView.tileSize
            let (_, adaptView, _) = makeCanvas(theme: "Graphite")
            defer {
                adaptView.deferredSetLive = false
                adaptView.growing = false
                adaptView.testStage = false
                Tile.activeMaxHz = prevHz
                CanvasView.setTileSize(prevAdaptTileSize)
                DisplayGate.lastChange = prevLastChange
            }
            DisplayGate.lastChange = CACurrentMediaTime() - DisplayGate.quietSeconds - 1
            CanvasView.setTileSize(CGSize(width: 900, height: 600))
            adaptView.testStage = true
            adaptView.growing = true
            adaptView.deferredSetLive = false
            adaptView.adaptToCurrentDisplay(screen: scr)
            ok(
                "adaptToCurrentDisplay defers asynchronously without recursion when DisplayGate is quiet and blocked",
                adaptView.deferredSetLive)
        }

        // MARK: 9. Workbench — Park & Wake, Quick Open + Paste Links, Tab Drawer, Canvas Zones
        // 9.1 Park & Wake Workspaces + ScenesPanel a11y
        let parkStoreURL = tmpDir.appendingPathComponent("park-scenes.json")
        let parkStore = SceneStore(url: parkStoreURL)
        let (pwWin, pwView, pwTiles) = makeCanvas(theme: "Graphite")
        pwTiles[0].layer.position = CGPoint(x: 120, y: 240)
        pwTiles[1].layer.position = CGPoint(x: 820, y: 240)
        pwTiles[2].incognito = true  // Private window: MUST be strictly skipped
        pwView.concealed.insert(String(pwTiles[3].id))  // Concealed window: MUST be strictly skipped
        pwView.piles = [[pwTiles[0].id, pwTiles[1].id]]
        pwView.tileColours[String(pwTiles[0].id)] = "Blue"
        pwView.tileNames[String(pwTiles[0].id)] = "Repo Docs"
        let (eligiblePark, skippedPark) = parkableTiles(
            from: pwTiles, isConcealed: { pwView.isConcealed($0) })
        ok(
            "parkableTiles strictly skips Private/Incognito and Concealed windows",
            eligiblePark.count == 2 && skippedPark == 2
                && !eligiblePark.contains { $0.id == pwTiles[2].id || $0.id == pwTiles[3].id })
        let subFact = parkedSceneSubtitle(windowCount: 2, splitCount: 1, skippedCount: 2)
        ok(
            "parkedSceneSubtitle reports factual window count with zero fake RAM estimates",
            subFact.contains("2 windows") && subFact.contains("Parked") && subFact.contains("1 split")
                && !subFact.localizedCaseInsensitiveContains("mb")
                && !subFact.localizedCaseInsensitiveContains("gb")
                && !subFact.localizedCaseInsensitiveContains("ram"))
        var parkedResult: CanvasScene?
        pwView.parkScene(
            named: "Sprint Alpha",
            store: parkStore,
            urlsByID: [
                pwTiles[0].id: URL(string: "https://example.org/docs")!,
                pwTiles[1].id: URL(string: "https://example.net/board")!,
            ],
            closeWindows: false
        ) { parkedResult = $0 }
        let reloadedParkStore = SceneStore(url: parkStoreURL)
        ok(
            "parkScene persists parked workspace with URLs, stacks, metadata, and skipped count",
            parkedResult?.parked == true && parkedResult?.tiles.count == 2
                && parkedResult?.skippedPrivateOrHidden == 2
                && reloadedParkStore.scenes.first?.parked == true
                && reloadedParkStore.scenes.first?.tiles.first?.url == "https://example.org/docs"
                && reloadedParkStore.scenes.first?.tiles.first?.stackGroup == 0)
        var wokenURLs: [(URL, String?, String?)] = []
        if let ps = parkedResult {
            let wakeCount = pwView.wakeScene(ps) { u, b, p in wokenURLs.append((u, b, p)) }
            ok(
                "wakeScene reopens saved URLs in original browsers and arms PendingWakePlan",
                wakeCount == 2 && wokenURLs.count == 2
                    && wokenURLs[0].0.absoluteString == "https://example.org/docs"
                    && pwView.activePendingWakePlan?.remaining.count == 2)
            // Verify arriving windows land right back in place and rebuild stack.
            let arrivingA = Tile(id: 99_001, window: nil, size: CGSize(width: 900, height: 600), origin: .zero)
            arrivingA.tabTitle = "example.org"
            let arrivingB = Tile(id: 99_002, window: nil, size: CGSize(width: 900, height: 600), origin: .zero)
            arrivingB.tabTitle = "example.net"
            pwView.tiles[arrivingA.id] = arrivingA
            pwView.tiles[arrivingB.id] = arrivingB
            pwView.piles = []
            let landedA = pwView.applyPendingWakeIfNeeded(for: arrivingA, urlHint: "https://example.org/docs")
            let landedB = pwView.applyPendingWakeIfNeeded(for: arrivingB, urlHint: "https://example.net/board")
            ok(
                "applyPendingWakeIfNeeded restores exact coordinates, custom name, colour, and stack",
                landedA && landedB
                    && abs(arrivingA.layer.position.x - 120) <= 1
                    && abs(arrivingA.layer.position.y - 240) <= 1
                    && arrivingB.layer.position != .zero
                    && pwView.tileNames[String(arrivingA.id)] == "Repo Docs"
                    && pwView.tileColours[String(arrivingA.id)] == "Blue"
                    && pwView.piles.contains { Set($0) == Set([arrivingA.id, arrivingB.id]) }
                    && pwView.activePendingWakePlan == nil)
        } else {
            ok("parkScene produced CanvasScene", false)
        }
        // ScenesPanel a11y: .sheet role, row .button + selected + label, Tab focus loop
        pwView.openScenes(parkStore)
        if let sp = pwView.scenesPanel {
            let row0 = sp.rows.subviews.first
            sp.cycleFocus(reverse: false)
            let afterTab1 = sp.focusStop
            sp.cycleFocus(reverse: false)
            let afterTab2 = sp.focusStop
            sp.cycleFocus(reverse: false)
            let afterTab3 = sp.focusStop
            sp.cycleFocus(reverse: false)
            let wrappedBack = sp.focusStop
            ok(
                "ScenesPanel exposes .sheet role, row .button VO label, and Tab focus loop",
                sp.panel.accessibilityRole() == .sheet
                    && sp.panel.accessibilityLabel() == "Scenes"
                    && row0?.accessibilityRole() == .button
                    && row0?.isAccessibilitySelected() == true
                    && (row0?.accessibilityLabel()?.contains("Parked") == true)
                    && afterTab1 == .rows && afterTab2 == .park && afterTab3 == .save
                    && wrappedBack == .field)
        } else {
            ok("ScenesPanel created for a11y test", false)
        }
        pwView.closeModal(animated: false)
        pwWin.contentView = nil
        pwWin.close()

        // 9.2 Quick Open Bar in Switcher + Shift-Tab reverse scope + Responder restore + 80 ms LOD cancel + Paste Links
        ok(
            "classifyQuickOpenQuery recognizes bare domains, https URLs, localhost, and fallback search",
            {
                let a = classifyQuickOpenQuery("github.com/org/repo")
                let b = classifyQuickOpenQuery("https://example.com/path")
                let c = classifyQuickOpenQuery("localhost:3000/api")
                let d = classifyQuickOpenQuery("swift concurrency guide")
                let e = classifyQuickOpenQuery("   ")
                if case .url(let u1, _) = a, case .url(let u2, _) = b, case .url(let u3, _) = c,
                    case .search(let q4, let u4) = d
                {
                    return u1.absoluteString == "https://github.com/org/repo"
                        && u2.absoluteString == "https://example.com/path"
                        && u3.absoluteString == "http://localhost:3000/api"
                        && q4 == "swift concurrency guide"
                        && u4.absoluteString.contains("swift%20concurrency%20guide")
                        && e == nil
                }
                return false
            }())

        let parsedLinks = parsePastedURLs(
            from: """
                Check [Docs](https://example.org/docs) and <https://example.net/app>.
                Also github.com/org/repo, https://example.org/docs, not-a-link, javascript:alert(1)
                """)
        ok(
            "parsePastedURLs extracts deduplicated http/https URLs from plain, angle, and Markdown text",
            parsedLinks.map(\.absoluteString) == [
                "https://example.org/docs",
                "https://example.net/app",
                "https://github.com/org/repo",
            ])
        let twoPlan = planPastedLinksLayout(count: 2, origin: CGPoint(x: 500, y: 400))
        let threePlan = planPastedLinksLayout(count: 3, origin: CGPoint(x: 500, y: 400))
        ok(
            "planPastedLinksLayout places 1-2 links side-by-side and groups 3+ links into a stack",
            !twoPlan.shouldStack && twoPlan.spots.count == 2 && twoPlan.spots[0].x < twoPlan.spots[1].x
                && threePlan.shouldStack && threePlan.spots.count == 3)

        let (qoWin, qoView, qoTiles) = makeCanvas(theme: "Graphite")
        let priorField = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
        qoView.addSubview(priorField)
        qoWin.makeFirstResponder(priorField)
        qoView.openSwitcher()
        let hadPendingLOD = qoView.hasPendingSwitcherLODWork
        if let sw = qoView.switcher {
            // Shift-Tab reverse scope cycle
            sw.setScope(.all)
            let reverseHandled = sw.control(
                sw.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertBacktab(_:)))
            let afterBacktab = sw.scope
            // Quick Open URL row & preview card + ↩ / ⌥↩ / ⇧↩ actions
            var qoCalls: [(url: String, incognito: Bool, hasSplitAnchor: Bool)] = []
            let prevQOHandler = Switcher.testQuickOpenHandler
            Switcher.testQuickOpenHandler = { url, _, inc, anchor in
                qoCalls.append((url.absoluteString, inc, anchor != nil))
            }
            defer { Switcher.testQuickOpenHandler = prevQOHandler }
            sw.field.stringValue = "example.org/guide"
            sw.filter()
            let urlRowReady = sw.quickOpenItem?.isURL == true && sw.isQuickOpenSelected && !sw.quickOpenCard.isHidden
            sw.go(focusMode: false)  // ↩ new window
            qoView.openSwitcher("example.org/private")
            qoView.switcher?.go(focusMode: true)  // ⇧↩ private window
            qoView.openSwitcher("example.org/split")
            qoView.focus = qoTiles[0]
            qoView.switcher?.openInSplit()  // ⌥↩ split
            ok(
                "Switcher Quick Open supports URL row, preview card, Shift-Tab reverse scope, and ↩/⇧↩/⌥↩",
                reverseHandled && afterBacktab == .tabs && urlRowReady && qoCalls.count == 3
                    && qoCalls[0].url == "https://example.org/guide" && !qoCalls[0].incognito
                    && !qoCalls[0].hasSplitAnchor
                    && qoCalls[1].url == "https://example.org/private" && qoCalls[1].incognito
                    && qoCalls[2].url == "https://example.org/split" && qoCalls[2].hasSplitAnchor)
            // insertLineBreak: selector (emitted by Shift+Return under custom keybindings) routes through Quick Open.
            qoView.openSwitcher("example.org/linebreak")
            let lbHandled =
                qoView.switcher?.control(
                    qoView.switcher!.field, textView: NSTextView(),
                    doCommandBy: #selector(NSResponder.insertLineBreak(_:))) == true
            ok(
                "Switcher handles insertLineBreak: selector for Shift+Return",
                lbHandled && qoCalls.count == 4 && qoCalls[3].url == "https://example.org/linebreak")
        } else {
            ok("Switcher Quick Open created", false)
        }
        // planBrowserURLLaunch sets createsNewInstance=true when browser is already running so CLI flags take effect.
        do {
            let u = URL(string: "https://example.org/test")!
            let chrom = ChromiumAdapter()
            let gecko = GeckoAdapter()
            let safari = SafariAdapter()
            let dia = DiaAdapter()
            let arcOK =
                planBrowserURLLaunch(
                    u, bundleID: "company.thebrowser.Browser", incognito: true, newWindow: true, isRunning: true,
                    adapter: chrom) == .unsupportedPrivate
            ok(
                "planBrowserURLLaunch forwards flags with createsNewInstance=true when running and refuses private fallback on Safari/Dia/Arc",
                planBrowserURLLaunch(
                    u, bundleID: "com.google.Chrome", incognito: true, newWindow: true, isRunning: true,
                    adapter: chrom)
                    == .openApplication(arguments: ["--incognito", u.absoluteString], createsNewInstance: true)
                    && planBrowserURLLaunch(
                        u, bundleID: "com.google.Chrome", incognito: false, newWindow: true, isRunning: true,
                        adapter: chrom)
                        == .openApplication(arguments: ["--new-window", u.absoluteString], createsNewInstance: true)
                    && planBrowserURLLaunch(
                        u, bundleID: "com.google.Chrome", incognito: true, newWindow: true, isRunning: false,
                        adapter: chrom)
                        == .openApplication(arguments: ["--incognito", u.absoluteString], createsNewInstance: false)
                    && planBrowserURLLaunch(
                        u, bundleID: "com.microsoft.edgemac", incognito: true, newWindow: true, isRunning: true,
                        adapter: chrom)
                        == .openApplication(arguments: ["--inprivate", u.absoluteString], createsNewInstance: true)
                    && planBrowserURLLaunch(
                        u, bundleID: "org.mozilla.firefox", incognito: true, newWindow: true, isRunning: true,
                        adapter: gecko)
                        == .openApplication(
                            arguments: ["-private-window", u.absoluteString], createsNewInstance: true)
                    && planBrowserURLLaunch(
                        u, bundleID: "org.mozilla.firefox", incognito: false, newWindow: true, isRunning: true,
                        adapter: gecko)
                        == .openApplication(arguments: ["-new-window", u.absoluteString], createsNewInstance: true)
                    && planBrowserURLLaunch(
                        u, bundleID: "com.apple.Safari", incognito: false, newWindow: true, isRunning: true,
                        adapter: safari) == .safariNewWindow
                    && planBrowserURLLaunch(
                        u, bundleID: "com.apple.Safari", incognito: true, newWindow: true, isRunning: true,
                        adapter: safari) == .unsupportedPrivate
                    && planBrowserURLLaunch(
                        u, bundleID: "company.thebrowser.dia", incognito: true, newWindow: true, isRunning: true,
                        adapter: dia) == .unsupportedPrivate
                    && arcOK)
            // openURLInBrowser arms pending state and applyPendingLinkIfNeeded matches incognito strictly and restores Split anchor.
            qoView.lastMaxID = 420
            qoView.pendingTaken = 99
            var handlerSaw: (Bool, String)?
            qoView.openURLInBrowser(
                u, browserID: "com.google.Chrome", incognito: true, splitWith: nil
            ) { opened, bid, inc in
                handlerSaw = (inc, bid)
                assert(opened == u)
            }
            let armedPendingOK =
                qoView.pendingAfter == 420 && qoView.pendingTaken == nil && qoView.pendingIncognito
                && qoView.pendingProfile == nil && handlerSaw?.0 == true
                && handlerSaw?.1 == "com.google.Chrome"
            let arrivedNonInc = qoView.add(
                id: 421, window: nil2(), size: CGSize(width: 1000, height: 700), centre: .zero, appearing: false)
            arrivedNonInc.incognito = false
            let ignoredNonInc = !qoView.applyPendingLinkIfNeeded(for: arrivedNonInc, urlHint: u.absoluteString)
            let arrivedInc = qoView.add(
                id: 423, window: nil2(), size: CGSize(width: 1000, height: 700), centre: .zero, appearing: false)
            arrivedInc.incognito = true
            let matchedIncOK = qoView.applyPendingLinkIfNeeded(for: arrivedInc, urlHint: u.absoluteString)
            // Private browser swap must reject a non-private arrival and never relabel it private.
            let chromeDesc = BrowserDescriptor(
                bundleID: chromeID, shortName: "Chrome", fullName: "Google Chrome", engine: .chromium,
                privateLabel: "Incognito", url: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
                isRunning: true, pid: 1)
            qoView.testBeginPendingSwap(tile: qoTiles[0], target: chromeDesc, url: u, incognito: true)
            let rejectedNormalSwap = !qoView.adoptPendingBrowserSwapIfMatching(arrivedNonInc)
            let normalRemainedNonInc = !arrivedNonInc.incognito
            qoView.clearSwitchBrowserState(for: qoTiles[0].id)
            let swapClearedOK = qoView.testOverlayCount(for: qoTiles[0].id) == 0
            qoView.endSplitPair(animated: false)
            qoView.openURLInBrowser(
                u, browserID: "com.google.Chrome", incognito: false, splitWith: qoTiles[0]
            ) { _, _, _ in }
            let arrivedSplit = qoView.add(
                id: 422, window: nil2(), size: CGSize(width: 1000, height: 700), centre: .zero, appearing: false)
            arrivedSplit.staged = true
            qoTiles[0].staged = true
            _ = qoView.applyPendingLinkIfNeeded(for: arrivedSplit, urlHint: u.absoluteString)
            let appliedSplitOK =
                qoView.splitPair?.has(qoTiles[0].id) == true && qoView.splitPair?.has(arrivedSplit.id) == true
            qoView.endSplitPair(animated: false)
            qoView.clearPendingLinks()
            ok(
                "openURLInBrowser arms pending state, applyPendingLinkIfNeeded & browser swap enforce incognito matching, and Split anchor restores",
                armedPendingOK && ignoredNonInc && matchedIncOK && rejectedNormalSwap && normalRemainedNonInc
                    && swapClearedOK && appliedSplitOK)
        }
        // Verify 80 ms deferred updateLOD cancels cleanly on immediate close + restores prior firstResponder
        qoWin.makeFirstResponder(priorField)
        qoView.openSwitcher()
        let armedOnOpen = qoView.hasPendingSwitcherLODWork
        qoView.closeModal(animated: false)
        let restoredPriorField =
            qoWin.firstResponder === priorField
            || ((qoWin.firstResponder as? NSTextView)?.delegate as? AnyObject === priorField)
        ok(
            "Switcher cancels 80 ms deferred updateLOD on immediate close and restores prior firstResponder",
            hadPendingLOD && armedOnOpen && !qoView.hasPendingSwitcherLODWork && restoredPriorField)
        var pastedCalls: [URL] = []
        let pasteOK = qoView.pasteLinksToCanvas(parsedLinks) { url, _, _ in pastedCalls.append(url) }
        ok(
            "pasteLinksToCanvas opens 3+ links with stack expectation and toast",
            pasteOK && pastedCalls.count == 3
                && qoView.pendingLinkExpectations.count == 3
                && qoView.pendingLinkExpectations.allSatisfy { $0.stackGroupKey != nil })
        qoView.clearPendingLinks()
        qoWin.contentView = nil
        qoWin.close()

        // 9.3 Tile Tab Drawer & Cleanup
        let sampleTabs = [
            BrowserTab(
                id: "ext:1", windowID: 1, index: 0, title: "Docs",
                url: "https://www.example.org/docs/?utm_source=test#top", active: false),
            BrowserTab(
                id: "ext:2", windowID: 1, index: 1, title: "Docs",
                url: "https://example.org/docs", active: true),
            BrowserTab(
                id: "ext:3", windowID: 1, index: 2, title: "Video",
                url: "https://example.net/watch", active: false, audible: true),
            BrowserTab(
                id: "ext:4", windowID: 1, index: 3, title: "Notes",
                url: "", active: false),
            BrowserTab(
                id: "ext:5", windowID: 1, index: 4, title: "notes",
                url: "", active: false),
        ]
        let dupes = findDuplicateTabIDs(in: sampleTabs)
        ok(
            "TabDrawer dupe detection normalizes URLs/tracking params, preserves active tab, and dedupes AX-only titles",
            dupes == Set(["ext:1", "ext:5"]) && !dupes.contains("ext:2"))
        let idleIDs = findIdleTabIDs(in: sampleTabs)
        ok(
            "TabDrawer idle tab finder excludes active and audible tabs",
            idleIDs == ["ext:1", "ext:4", "ext:5"])
        let clamped = clampedTabDrawerOrigin(
            anchor: CGRect(x: 1200, y: 40, width: 40, height: 28),
            size: CGSize(width: 276, height: 220),
            in: CGRect(x: 0, y: 0, width: 1280, height: 800))
        ok(
            "TabDrawer popover clamps inside viewport and flips above strip near bottom edge",
            clamped.flippedAbove && clamped.origin.x >= 12 && clamped.origin.x + 276 <= 1268
                && clamped.origin.y >= 12)
        let (tdWin, tdView, tdTiles) = makeCanvas(theme: "Graphite")
        let prevTDProvider = CanvasView.testTabDrawerProvider
        CanvasView.testTabDrawerProvider = { _ in sampleTabs }
        defer { CanvasView.testTabDrawerProvider = prevTDProvider }
        tdWin.makeFirstResponder(tdView)
        tdView.openTabDrawer(for: tdTiles[0])
        if let pop = tdView.tabDrawerPopover {
            let isInCanvasNotWorld = pop.superview === tdView && pop.layer?.superlayer !== tdView.world
            let voRoleOK = pop.accessibilityRole() == .popover
            pop.moveSelection(1)
            let movedTo1 = pop.selectedIndex == 1
            pop.cycleFocus(reverse: false)
            let focusedDupes = pop.focusZone == .closeDupes
            var poppedTab: BrowserTab?
            pop.onPopOutTab = { poppedTab = $0 }
            pop.cycleFocus(reverse: true)
            let cmdReturn = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
                keyCode: UInt16(kVK_Return))!
            _ = pop.handleKeyEvent(cmdReturn)
            let escEvt = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false,
                keyCode: UInt16(kVK_Escape))!
            _ = pop.handleKeyEvent(escEvt)
            ok(
                "TabDrawer mounts in CanvasView (never world), handles ↑/↓/Tab/⌘↩/Esc, restores focus, and exposes VO .popover",
                isInCanvasNotWorld && voRoleOK && movedTo1 && focusedDupes
                    && poppedTab?.id == "ext:2"
                    && !tdView.isTabDrawerOpen && tdWin.firstResponder === tdView)
        } else {
            ok("TabDrawer popover opened", false)
        }
        tdWin.contentView = nil
        tdWin.close()

        // 9.4 Canvas Zones + Auto-Hide on Screen Share
        let zoneDefaults = MemoryDefaults()
        let zStore = CanvasZoneStore(defaults: zoneDefaults)
        let (zWin, zView, zTiles) = makeCanvas(theme: "Graphite")
        zView.setZoneStore(zStore)
        zTiles[0].layer.position = CGPoint(x: 200, y: 200)
        zTiles[1].layer.position = CGPoint(x: 500, y: 200)
        zTiles[2].layer.position = CGPoint(x: 2400, y: 200)  // outside zone
        let personalZone = zView.createZone(
            named: "Personal", colorIndex: 0, around: [zTiles[0], zTiles[1]], autoHideOnShare: true)
        let worldHasNoGlassOrBlur =
            (zView.world.sublayers ?? []).allSatisfy { layer in
                !(layer is CanvasZoneLayer) || layer.zPosition < 0
            } && !zView.subviews.contains { $0 is NSVisualEffectView }
        let z0Before = zTiles[0].layer.position
        let z2Before = zTiles[2].layer.position
        let movedIDs = zView.moveZone(id: personalZone.id, by: CGPoint(x: 150, y: -80))
        ok(
            "CanvasZone renders flat behind tiles (0 blur in world) and moves enclosed tiles together",
            worldHasNoGlassOrBlur && Set(movedIDs) == Set([zTiles[0].id, zTiles[1].id])
                && abs(zTiles[0].layer.position.x - (z0Before.x + 150)) < 0.5
                && abs(zTiles[0].layer.position.y - (z0Before.y - 80)) < 0.5
                && zTiles[2].layer.position == z2Before)
        // Auto-Hide on Screen Share: hides marked zone when sharing starts, restores when sharing stops,
        // while preserving manually concealed zones.
        let manualZone = zView.createZone(
            named: "Archive", colorIndex: 2, around: [zTiles[2]], autoHideOnShare: false)
        zView.toggleZoneConceal(id: manualZone.id)
        let shareOn = zView.syncZonesWithScreenShare(isSharing: true)
        let hiddenDuringShare =
            shareOn.hidden == [personalZone.id]
            && zView.isConcealed(zTiles[0]) && zView.isConcealed(zTiles[1])
            && zView.isConcealed(zTiles[2])
        let shareOff = zView.syncZonesWithScreenShare(isSharing: false)
        let restoredAfterShare =
            shareOff.shown == [personalZone.id]
            && !zView.isConcealed(zTiles[0]) && !zView.isConcealed(zTiles[1])
            && zView.isConcealed(zTiles[2])  // manually hidden zone remains hidden
        let voZones = zView.zoneAccessibilityElements()
        let voZoneOK =
            voZones.count == 2
            && voZones.first?.accessibilityRole() == .group
            && (voZones.first?.accessibilityCustomActions()?.count ?? 0) >= 3
        let reloadedZones = CanvasZoneStore(defaults: zoneDefaults).zones
        ok(
            "CanvasZone Auto-Hide on Screen Share conceals/restores protected zones, persists JSON, and exposes VO group/actions",
            hiddenDuringShare && restoredAfterShare && voZoneOK && reloadedZones.count == 2)
        zWin.contentView = nil
        zWin.close()
    }

    // MARK: On-demand Switcher tab loading, catchPinch, and clamped intro PiP drag
    do {
        let wasTabs = Settings.shared.bool(.switcherTabs)
        let wasScope = Settings.shared.string(.switcherScope)
        let prevTabs = Switcher.testTabsProvider
        let prevAsync = Switcher.testAsyncTabsLoader
        defer {
            Settings.shared.set(.switcherTabs, wasTabs)
            Settings.shared.set(.switcherScope, wasScope)
            Switcher.testTabsProvider = prevTabs
            Switcher.testAsyncTabsLoader = prevAsync
        }
        Settings.shared.set(.switcherTabs, false)
        Settings.shared.set(.switcherScope, "All")
        Switcher.testTabsProvider = nil

        let lock = NSLock()
        var asyncCalls = 0
        var gate = DispatchSemaphore(value: 0)
        var returnTabs: [BrowserTab] = []
        Switcher.testAsyncTabsLoader = { wid in
            lock.lock()
            asyncCalls += 1
            let g = gate
            let tabs = returnTabs.filter { $0.windowID == wid }
            lock.unlock()
            _ = g.wait(timeout: .now() + 2)
            return tabs
        }

        let (otWin, otView, otTiles) = makeCanvas(theme: "Graphite")
        otTiles[0].ax = AXUIElementCreateApplication(getpid())
        otTiles[0].ownerPid = getpid()

        // 1. All scope with switcherTabs == false performs zero background AX work.
        otView.openSwitcher()
        if let sw = otView.switcher {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            lock.lock()
            let callsOnAll = asyncCalls
            lock.unlock()
            ok(
                "Switcher All scope skips background tab load when switcherTabs is off",
                callsOnAll == 0 && !sw.isLoadingTabs && sw.tabItems.isEmpty)

            // 2. Switching to Tabs forces on-demand load and shows Loading tabs… until completion.
            lock.lock()
            returnTabs = [
                BrowserTab(
                    id: "od-1", windowID: otTiles[0].id, index: 0, title: "On-Demand Tab",
                    url: "https://example.com/ondemand", active: true)
            ]
            lock.unlock()
            sw.setScope(.tabs)
            let loadingRightAway = sw.isLoadingTabs && sw.empty.stringValue == "Loading tabs\u{2026}"
            gate.signal()
            let deadline = Date().addingTimeInterval(2)
            while sw.isLoadingTabs && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            lock.lock()
            let callsAfterTabs = asyncCalls
            lock.unlock()
            ok(
                "Switcher Tabs scope loads on demand even when switcherTabs is off",
                loadingRightAway && callsAfterTabs >= 1 && !sw.isLoadingTabs
                    && sw.shownItems.count == 1 && sw.shownItems[0].name == "On-Demand Tab"
                    && sw.empty.stringValue.isEmpty)
        } else {
            ok("Switcher on-demand load setup", false)
        }
        otView.closeModal(animated: false)

        // 3. When on-demand load genuinely finds 0 tabs, empty label reads "No open browser tabs."
        lock.lock()
        gate = DispatchSemaphore(value: 0)
        returnTabs = []
        lock.unlock()
        otView.openSwitcher()
        if let sw = otView.switcher {
            sw.setScope(.tabs)
            let sawLoading = sw.isLoadingTabs && sw.empty.stringValue == "Loading tabs\u{2026}"
            gate.signal()
            let deadline = Date().addingTimeInterval(2)
            while sw.isLoadingTabs && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            ok(
                "Switcher Tabs scope shows No open browser tabs after empty on-demand load",
                sawLoading && !sw.isLoadingTabs && sw.empty.stringValue == "No open browser tabs.")
        } else {
            ok("Switcher empty tabs setup", false)
        }
        otView.closeModal(animated: false)
        otWin.contentView = nil
        otWin.close()

        // 4. catchPinch(_:at:) prefers pointer hit and fills on >= 55% area OR >= 80% height at >= 85% scale.
        let (cpWin, cpView, cpTiles) = makeCanvas(theme: "Graphite")
        for t in cpTiles {
            t.staged = true
            t.paused = nil
        }
        // Narrow tall tile: ~34% area (500/1440 * 800/900 = 0.308) but 88.9% height (>= 0.80).
        cpTiles[0].layer.frame = CGRect(x: 100, y: 50, width: 500, height: 800)
        cpTiles[0].zoom = 1.0
        cpTiles[1].layer.frame = CGRect(x: 700, y: 200, width: 300, height: 300)
        cpTiles[1].zoom = 1.0
        cpTiles[2].layer.isHidden = true
        cpTiles[3].layer.isHidden = true
        cpView.cam = Camera(scale: 1.0, offset: .zero)
        let pointerOnTall = CGPoint(x: 250, y: 450)
        let didFillTall = cpView.catchPinch(cpView.cam, at: pointerOnTall)
        ok(
            "catchPinch fills narrow tall tile at pointer when height share >= 80% even below 55% area",
            didFillTall)
        cpView.fly = nil
        let didRejectSmall = cpView.catchPinch(cpView.cam, at: CGPoint(x: 850, y: 350))
        ok("catchPinch does not fill small tile below 55% area and 80% height", !didRejectSmall)
        let didRejectZoomOut = cpView.catchPinch(Camera(scale: 0.80, offset: .zero), at: pointerOnTall)
        ok("catchPinch does not fill when effective scale is below 85%", !didRejectZoomOut)
        // Area >= 55% but height < 80% (1200/1440 * 650/900 = 0.602 area, 0.722 height).
        cpTiles[0].layer.frame = CGRect(x: 100, y: 120, width: 1200, height: 650)
        let didFillWide = cpView.catchPinch(cpView.cam, at: CGPoint(x: 700, y: 440))
        ok("catchPinch fills wide tile when area share >= 55% even below 80% height", didFillWide)
        cpWin.contentView = nil
        cpWin.close()

        // 5. clampedTourPipDrag keeps mini Floating PiP strictly inside stage bounds across all 4 corners.
        let stage = CGSize(width: 300, height: 180)
        let card = CGSize(width: 126, height: 68)
        let inset: CGFloat = 8
        let maxOver: CGFloat = 5
        var allClamped = true
        for corner in 0..<4 {
            for raw in [
                CGSize(width: -10_000, height: -10_000),
                CGSize(width: 10_000, height: 10_000),
                CGSize(width: -10_000, height: 10_000),
                CGSize(width: 10_000, height: -10_000),
            ] {
                let d = clampedTourPipDrag(
                    raw, corner: corner, stageSize: stage, cardSize: card, inset: inset, maxOvershoot: maxOver)
                let isRight = corner == 0 || corner == 1
                let isTop = corner == 0 || corner == 3
                let baseX = isRight ? stage.width - inset - card.width : inset
                let baseY = isTop ? inset : stage.height - inset - card.height
                let x = baseX + d.width
                let y = baseY + d.height
                if x < inset - maxOver || x + card.width > stage.width - inset + maxOver
                    || y < inset - maxOver || y + card.height > stage.height - inset + maxOver
                {
                    allClamped = false
                }
            }
        }
        ok("clampedTourPipDrag keeps PiP strictly inside rounded stage for all corners", allClamped)

        let prevLastLayout = UserDefaults.standard.object(forKey: "lastLayout")
        UserDefaults.standard.removeObject(forKey: "lastLayout")
        let freshWandCanvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        ok("fresh install defaults Arrange wand (lastLayout) to Fill Screen", freshWandCanvas.lastLayout == .fill)
        if let prevLastLayout {
            UserDefaults.standard.set(prevLastLayout, forKey: "lastLayout")
        }
    }

    // MARK: Smart Battery Saver, Settings Search, LazyPaneContainer Jump, and Arrange Wand Two-Way Sync
    do {
        // 1. Smart Battery Saver pure logic across all modes and battery percentages.
        let batMatrixOK =
            !batterySaverActive(mode: "Auto", onBattery: false, batteryPercent: 100, lowPowerMode: false)
            && !batterySaverActive(mode: "Auto", onBattery: false, batteryPercent: 15, lowPowerMode: false)
            && batterySaverActive(mode: "Auto", onBattery: false, batteryPercent: 85, lowPowerMode: true)
            && !batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: 85, lowPowerMode: false)
            && !batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: 21, lowPowerMode: false)
            && batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: 20, lowPowerMode: false)
            && batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: 12, lowPowerMode: false)
            && batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: 85, lowPowerMode: true)
            && batterySaverActive(mode: "On Battery", onBattery: true, batteryPercent: 95, lowPowerMode: false)
            && !batterySaverActive(mode: "On Battery", onBattery: false, batteryPercent: 10, lowPowerMode: true)
            && !batterySaverActive(mode: "Off", onBattery: true, batteryPercent: 5, lowPowerMode: true)
        ok(
            "Smart Battery Saver decision matrix covers plugged in, 85%, 21%, 20%, 12%, Low Power, On Battery, Off",
            batMatrixOK)

        // Legacy Bool migration and apply compatibility (including volatile argumentDomain false).
        let udA = MemoryDefaults()
        udA.set(true, forKey: "batterySaver")
        let udB = MemoryDefaults()
        udB.set(false, forKey: "batterySaver")
        let stA = Settings(udA)
        let stB = Settings(udB)
        let legacyApplyOK =
            stA.string(.batterySaver) == "Auto"
            && stB.string(.batterySaver) == "Off"
            && stA.apply(line: "batterySaver=true") && stA.string(.batterySaver) == "On Battery"
            && stA.apply(line: "batterySaver=false") && stA.string(.batterySaver) == "Off"
            && stA.apply(line: "batterySaver=auto") && stA.string(.batterySaver) == "Auto"
            && stA.set(.batterySaver, false) && stA.string(.batterySaver) == "Off"
            && stA.set(.batterySaver, true) && stA.string(.batterySaver) == "On Battery"

        let prevVol = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(
            prevVol.merging(["batterySaver": false]) { _, new in new },
            forName: UserDefaults.argumentDomain)
        let volatileBoolOffOK = Settings.shared.string(.batterySaver) == "Off" && !isBatterySaverActive()
        UserDefaults.standard.setVolatileDomain(prevVol, forName: UserDefaults.argumentDomain)
        ok(
            "Smart Battery Saver migrates legacy Bool UserDefaults and honors legacy apply/volatile bools",
            legacyApplyOK && volatileBoolOffOK)

        // 2. SettingsSearchIndex natural synonym coverage.
        let searchHitsOK =
            SettingsSearchIndex.search("autofill").contains(where: { $0.id == "canvas.lastLayout" })
            && SettingsSearchIndex.search("magic fit").contains(where: { $0.id == "canvas.lastLayout" })
            && SettingsSearchIndex.search("battery").first?.id == "canvas.batterySaver"
            && SettingsSearchIndex.search("20%").first?.id == "canvas.batterySaver"
            && SettingsSearchIndex.search("extension").first?.id == "canvas.extensionBridge"
            && SettingsSearchIndex.search("drm").first?.id == "canvas.autoRescueDRM"
            && SettingsSearchIndex.search("memory").contains(where: { $0.id == "canvas.liveWindows" })
            && SettingsSearchIndex.search("equalizer").first?.id == "music.equalizer"
            && SettingsSearchIndex.search("chukki").first?.id == "appearance.theme"
            && SettingsSearchIndex.search("voiceover").first?.id == "shortcuts.hotKeyMods"
        ok("SettingsSearchIndex resolves all required natural synonyms", searchHitsOK)

        // 3. LazyPaneContainer stays lazy while searching, and jumping to a collapsed Canvas item materializes
        // only the target pane and sets requestedExpandSection + highlightedID.
        SettingsWindow.release()
        let sw = SettingsWindow.make(initialPane: 0)
        SettingsWindow.window = sw
        let tabs = sw.contentViewController as? Panes
        let lazyBeforeSearch = SettingsWindow.materializedPanes == [0]
        SettingsSearchState.shared.query = "battery"
        let lazyDuringSearch =
            SettingsWindow.materializedPanes == [0]
            && SettingsSearchState.shared.results.first?.id == "canvas.batterySaver"
        let jumped = SettingsSearchState.shared.jumpToSelected()
        let jumpedPerfOK =
            jumped
            && SettingsSearchState.shared.query.isEmpty
            && SettingsSearchState.shared.highlightedID == "canvas.batterySaver"
            && SettingsSearchState.shared.requestedExpandSection == "performance"
            && tabs?.selectedTabViewItemIndex == 1
            && SettingsWindow.materializedPanes == [0, 1]
        // Also verify bridge and smartRules expand sections on jump.
        if let bridgeEntry = SettingsSearchIndex.search("extension").first,
            let rulesEntry = SettingsSearchIndex.search("smart rules").first
        {
            SettingsSearchState.shared.jump(to: bridgeEntry)
            let bridgeOK =
                SettingsSearchState.shared.highlightedID == "canvas.extensionBridge"
                && SettingsSearchState.shared.requestedExpandSection == "bridge"
            SettingsSearchState.shared.jump(to: rulesEntry)
            let rulesOK =
                SettingsSearchState.shared.highlightedID == "canvas.smartRules"
                && SettingsSearchState.shared.requestedExpandSection == "smartRules"
            ok(
                "Settings search stays lazy until jump and sets requestedExpandSection + highlightedID on collapsed Canvas items",
                lazyBeforeSearch && lazyDuringSearch && jumpedPerfOK && bridgeOK && rulesOK)
        } else {
            ok("Settings search collapsed Canvas items setup", false)
        }
        SettingsWindow.release()

        // 4. Arrange wand style two-way sync between Settings and CanvasView.lastLayout.
        let prevWand = Settings.shared.string(.lastLayout)
        defer { Settings.shared.set(.lastLayout, prevWand) }
        Settings.shared.set(.lastLayout, Layout.fill.rawValue)
        let (syncWin, syncView, _) = makeCanvas(theme: "Graphite")
        syncView.lastLayout = .fill
        // Direction A: Settings -> CanvasView.lastLayout + toolbar tooltip.
        Settings.shared.set(.lastLayout, Layout.grid.rawValue)
        syncView.settingChanged(.lastLayout)
        let tipAfterGrid = syncView.toolButtons.count > 2 ? (syncView.toolButtons[2].toolTip ?? "") : ""
        let settingsToCanvasOK =
            syncView.lastLayout == .grid
            && tipAfterGrid == Copy.tip(Copy.Tip.arrange, "layout.grid")
        // Direction B: CanvasView.arrange(...) -> Settings (.lastLayout) + legacy UserDefaults key.
        syncView.arrange(.recent)
        let canvasToSettingsOK =
            syncView.lastLayout == .recent
            && Settings.shared.string(.lastLayout) == Layout.recent.rawValue
            && UserDefaults.standard.string(forKey: "lastLayout") == Layout.recent.rawValue
        // And Fill Screen path in Sizes.swift also syncs back to Settings.
        syncView.arrange(.fill)
        let fillSyncOK =
            syncView.lastLayout == .fill
            && Settings.shared.string(.lastLayout) == Layout.fill.rawValue
            && UserDefaults.standard.string(forKey: "lastLayout") == Layout.fill.rawValue
        ok(
            "Arrange wand style syncs two-way between Settings and CanvasView.lastLayout",
            settingsToCanvasOK && canvasToSettingsOK && fillSyncOK)
        syncWin.contentView = nil
        syncWin.close()
    }

    // Post-lock / post-sleep stage-layout recovery regression tests.
    do {
        // Lid opened behind lock screen keeps deferred layout pending until unlock clears `locked`.
        let deferredWhileLocked = !CanvasView.shouldRecoverStagePlaces(
            hasStages: true, placesEmpty: true, stageLayoutNeeded: true,
            lidAway: false, systemAsleep: false, sessionInactive: false,
            locked: true, waitingScreens: false, waitingMove: false, quitting: false)
        let resumesOnUnlock = CanvasView.shouldRecoverStagePlaces(
            hasStages: true, placesEmpty: true, stageLayoutNeeded: true,
            lidAway: false, systemAsleep: false, sessionInactive: false,
            locked: false, waitingScreens: false, waitingMove: false, quitting: false)
        ok(
            "post-lock stage layout stays deferred while locked and recovers on unlock",
            deferredWhileLocked && resumesOnUnlock)

        // Calling focusOn on an unstaged tile with a valid stage place and stale stageAt retries stageIt
        // (offscreen prepare.py rewrites `t.window != nil` to `t.id > 0`, so this directly exercises the retry path).
        let (recWin, recView, _) = makeCanvas(theme: "Graphite")
        recView.places = [CGRect(x: 2000, y: 0, width: 1200, height: 800)]
        let t = Tile(id: 99123, window: nil, size: CGSize(width: 1200, height: 800), origin: .zero)
        t.slot = 0
        t.staged = false
        t.stageAt = CACurrentMediaTime() - 5
        t.stageAsk = 1
        recView.tiles[t.id] = t
        recView.focusOn(t)
        let retriedStageIt = t.stageAsk == 2
        recView.places = []
        recView.stageLayoutNeeded = true
        recView.focusOn(t)
        ok(
            "focusOn retries stageIt for unstaged tile with stale stageAt and handles empty places",
            retriedStageIt && recView.places.isEmpty)
        recWin.contentView = nil
        recWin.close()
    }

    // TileCapture end-to-end tests: screenshot PNG encode/save/unconfigured popover/discard, VideoToolbox H.264 MP4
    // recording with Pause/Resume, recordingSink cleanup, Settings search synonyms, and unique filenames.
    do {
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("chukki-capture-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let prevFolder = Settings.shared.string(.captureFolder)
        let prevClip = Settings.shared.bool(.captureCopyClipboard)
        defer {
            Settings.shared.set(.captureFolder, prevFolder)
            Settings.shared.set(.captureCopyClipboard, prevClip)
        }

        // 1. Unique filename deduplication & Settings search synonyms.
        let sampleA = tmpDir.appendingPathComponent("shot.png")
        try? Data([1, 2, 3]).write(to: sampleA)
        let uniqueB = CaptureStorage.uniqueURL(in: tmpDir, filename: "shot.png")
        let shotHits = SettingsSearchIndex.search("screenshot")
        let searchOK =
            shotHits.contains(where: { $0.id == "general.captureCopyClipboard" })
            && shotHits.contains(where: { $0.id == "general.captureFolder" })
            && SettingsSearchIndex.search("tooltip").contains(where: { $0.id == "general.captureFolder" })
            && SettingsSearchIndex.search("mp4").contains(where: { $0.id == "general.captureVideoFPS" })
            && SettingsSearchIndex.search("clipboard").contains(where: { $0.id == "general.captureCopyClipboard" })
        ok(
            "CaptureStorage deduplicates filenames and SettingsSearchIndex resolves capture synonyms",
            uniqueB.lastPathComponent == "shot (2).png" && searchOK)

        // 2. Real CGImage screenshot encode -> Unconfigured temp file -> Save Popover chooses folder -> moves cleanly.
        let (capWin, capView, _) = makeCanvas(theme: "Graphite")
        Settings.shared.set(.captureFolder, "")
        Settings.shared.set(.captureCopyClipboard, true)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 256,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.7, blue: 0.65, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let testImg = ctx.makeImage()!

        var gotUnconf: CaptureArtifact?
        capView.encodeAndPresentScreenshot(testImg, title: "Demo Tooltip") { gotUnconf = $0 }
        let unconfDeadline = Date().addingTimeInterval(2)
        while gotUnconf == nil, Date() < unconfDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let unconfTempOK =
            gotUnconf != nil && gotUnconf!.isTemporary
            && FileManager.default.fileExists(atPath: gotUnconf!.fileURL.path)
            && capView.captureCard?.needsFolderChoice == true
        // Simulate choosing tmpDir with "remember default" checked.
        if let card = capView.captureCard, let onChoose = card.onChooseFolder {
            onChoose(tmpDir, true)
        }
        let rememberedOK =
            Settings.shared.string(.captureFolder) == tmpDir.path
            && gotUnconf != nil && !gotUnconf!.isTemporary
            && gotUnconf!.fileURL.deletingLastPathComponent().path == tmpDir.path
            && gotUnconf!.bytes > 100
        // Configured auto-save path writes straight to tmpDir without showing folder popover.
        var gotConf: CaptureArtifact?
        capView.encodeAndPresentScreenshot(testImg, title: "Auto Save") { gotConf = $0 }
        let confDeadline = Date().addingTimeInterval(2)
        while gotConf == nil, Date() < confDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let confOK =
            gotConf != nil && !gotConf!.isTemporary
            && gotConf!.fileURL.deletingLastPathComponent().path == tmpDir.path
            && capView.captureCard?.needsFolderChoice == false
        capView.dismissCaptureCard(animated: false)
        ok(
            "Screenshot unconfigured popover saves + remembers default, configured auto-saves PNG",
            unconfTempOK && rememberedOK && confOK)

        // 3. Hardware H.264 TileVideoRecorder encodes synthetic frames with Pause/Resume into a valid .mp4.
        let rec = TileVideoRecorder(tileID: 8888, title: "Synthetic Video", fps: 30)
        var pbAttrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        var frameIdx = 0
        for step in 0..<12 {
            if step == 5 {
                _ = rec.togglePause()
                Thread.sleep(forTimeInterval: 0.05)
                _ = rec.togglePause()
            }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault, 160, 120, kCVPixelFormatType_32BGRA, pbAttrs as CFDictionary, &pb)
            if let pb {
                CVPixelBufferLockBaseAddress(pb, [])
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    memset(base, Int32(step * 18), CVPixelBufferGetDataSize(pb))
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                let pts = CMTime(value: Int64(frameIdx), timescale: 30)
                rec.append(pixelBuffer: pb, pts: pts, size: CGSize(width: 160, height: 120))
                frameIdx += 1
                Thread.sleep(forTimeInterval: 0.036)
            }
        }
        var recResult: Result<(url: URL, duration: TimeInterval, size: CGSize, bytes: Int64), Error>?
        rec.finish { recResult = $0 }
        let recDeadline = Date().addingTimeInterval(6)
        while recResult == nil, Date() < recDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        var videoValid = false
        if case .success(let info)? = recResult {
            let asset = AVURLAsset(url: info.url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            let hasFrame = (try? gen.copyCGImage(at: .zero, actualTime: nil)) != nil
            videoValid = info.bytes > 500 && info.size == CGSize(width: 160, height: 120) && hasFrame
            try? FileManager.default.removeItem(at: info.url)
        }
        // Recording tile starts nil and stays nil after stop (0% idle overhead).
        let idleTile = Tile(id: 7777, window: nil, size: CGSize(width: 400, height: 300), origin: .zero)
        idleTile.setRecordingSink { _, _, _ in }
        let armedOK = idleTile.isRecording
        idleTile.setRecordingSink(nil)
        let disarmedOK = !idleTile.isRecording
        ok(
            "TileVideoRecorder encodes valid H.264 .mp4 across pause/resume and clears recordingSink",
            videoValid && armedOK && disarmedOK)

        // 4. Focus-mode tile strip capture shortcuts, live recording badge, screenshot checkmark status, and Focus Bar.
        let stripTile = capView.add(
            id: 9912, window: nil2(), size: CGSize(width: 1200, height: 800), centre: CGPoint(x: 600, y: 400),
            appearing: false)
        stripTile.staged = true
        capView.cam.scale = 0.25
        capView.cam.look(at: CGPoint(x: 600, y: 400), in: capView.bounds.size)
        capView.apply()
        // Overview keeps capture controls hidden.
        capView.full = nil
        capView.focus = nil
        capView.layoutLabel(stripTile)
        let overviewHiddenOK =
            stripTile.shotMark.isHidden && stripTile.recMark.isHidden && stripTile.recBadge.isHidden
        // Near-full / Focus Mode exposes shotMark and recMark and routes headerPart hits.
        capView.fly = nil
        capView.focus = stripTile
        capView.full = (stripTile.id, stripTile.size)
        capView.cam = capView.tileView(stripTile)
        capView.apply()
        capView.layoutLabel(stripTile)
        stripTile.actionsBox.isHidden = false
        stripTile.shotMark.opacity = 1
        stripTile.recMark.opacity = 1
        let shotViewX = capView.cam.toView(stripTile.layer.frame).minX + stripTile.shotMark.frame.midX
        let recViewX = capView.cam.toView(stripTile.layer.frame).minX + stripTile.recMark.frame.midX
        let stripY = capView.cam.toView(stripTile.layer.frame).maxY + 12
        let focusShownOK =
            !stripTile.shotMark.isHidden && !stripTile.recMark.isHidden && stripTile.recBadge.isHidden
            && capView.headerPart(stripTile, CGPoint(x: shotViewX, y: stripY)) == "shot"
            && capView.headerPart(stripTile, CGPoint(x: recViewX, y: stripY)) == "rec"
        // Screenshot flash switches shotMark to shotDone checkmark.
        capView.flashStripScreenshotStatus(on: stripTile)
        let shotFlashOK =
            stripTile.shotConfirmed
            && (stripTile.shotMark.contents as AnyObject?) === (capView.headMarks["shotDone"] as AnyObject?)
        // Active recording replaces recMark with persistent recBadge showing "00:00".
        let fakeRec = TileVideoRecorder(tileID: stripTile.id, title: "Strip Test", fps: 30)
        capView.activeVideoRecorder = fakeRec
        capView.syncCaptureChrome(for: stripTile.id)
        let badgeViewX = capView.cam.toView(stripTile.layer.frame).minX + stripTile.recBadge.frame.midX
        let recBadgeOK =
            !stripTile.recBadge.isHidden && stripTile.recMark.isHidden
            && (stripTile.recBadgeText.string as? String) == "00:00"
            && capView.headerPart(stripTile, CGPoint(x: badgeViewX, y: stripY)) == "recBadge"
        // Focus Bar preserves Press[0] (Exit Focus) and Press[1] (Window Menu) and includes Camera + Record.
        capView.showHead(stripTile)
        let barPresses: [Press] = {
            var found: [Press] = []
            func walk(_ v: NSView) {
                for sub in v.subviews {
                    if let p = sub as? Press { found.append(p) }
                    walk(sub)
                }
            }
            if let bar = capView.focusBar { walk(bar) }
            return found
        }()
        let focusBarOK =
            barPresses.count >= 5
            && (barPresses[0].toolTip ?? "").contains(Copy.Tip.exitFocus)
            && barPresses[1].accessibilityRole() == .menuButton
            && capView.focusBarShotBtn != nil && capView.focusBarRecBtn != nil
            && (capView.focusBarRecBtn?.title ?? "") == "00:00"
        // Cleanup fake recorder without waiting for writer finish.
        capView.activeVideoRecorder = nil
        capView.syncCaptureChrome(for: stripTile.id)
        capView.hideHead()
        let recClearedOK = stripTile.recBadge.isHidden && !stripTile.recMark.isHidden
        ok(
            "Focus-mode strip shows shot/rec shortcuts, live recBadge, shot checkmark, and Focus Bar record button",
            overviewHiddenOK && focusShownOK && shotFlashOK && recBadgeOK && focusBarOK && recClearedOK)
        capWin.contentView = nil
        capWin.close()
        pbAttrs.removeAll()
    }

    // Companion apps search synonyms, pull/release/prune lifecycle, and zero interference with browser tiles.
    do {
        let companionSynonyms = ["claude", "terminal", "editor", "ide", "companion", "pull", "canvas apps"]
        let searchOK = companionSynonyms.allSatisfy { q in
            SettingsSearchIndex.search(q).contains(where: { $0.id == "general.canvasApps" })
        }
        let store = CompanionAppStore.shared
        let testID: CGWindowID = 987654
        _ = store.releasePulledWindow(id: testID)
        let pullAdded = store.pullWindow(id: testID)
        let isPulledAfterAdd = store.isPulled(testID)
        store.prunePulled(keeping: [testID, 123456])
        let keptWhenAlive = store.isPulled(testID)
        store.prunePulled(keeping: [123456])
        let prunedWhenGone = !store.isPulled(testID)
        _ = store.pullWindow(id: testID)
        let releasedOK = store.releasePulledWindow(id: testID) && !store.isPulled(testID)

        let prevApps = Settings.shared.string(.canvasApps)
        let refusedSpotlight = !Settings.shared.set(.canvasApps, "com.apple.Spotlight")
        let validSet = Settings.shared.set(.canvasApps, "dev.zed.Zed,com.mitchellh.ghostty")
        let optedOK =
            store.isOptedIn("dev.zed.Zed")
            && !store.isOptedIn("com.apple.Spotlight")
            && !store.isOptedIn("com.google.Chrome")
        Settings.shared.set(.canvasApps, prevApps)

        let cv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let browserTile = cv.addTile(
            id: 777001, window: nil, size: CGSize(width: 900, height: 600), zoom: 1,
            centre: CGPoint(x: 0, y: 0), appearing: false)
        let noInterference = !cv.isCompanionTile(browserTile) && !cv.isPulledCompanionTile(browserTile)
        let pullableSafe = cv.pullableWindows().allSatisfy { w in
            !CompanionAppStore.isHardExcluded(bundleID: w.bundleID)
                && w.frame.width >= CompanionAppStore.minWindowSize.width
                && w.frame.height >= CompanionAppStore.minWindowSize.height
        }
        let copyNoDashes = [
            Copy.Companion.sectionTitle, Copy.Companion.sectionNote, Copy.Companion.sectionHelp,
            Copy.Companion.emptyState, Copy.Companion.sendBack, Copy.Companion.pullHere,
        ].allSatisfy { !$0.contains("\u{2014}") && !$0.contains("\u{2013}") }
        ok(
            "Companion apps search synonyms, pull/release lifecycle, Settings validation, and browser tile isolation",
            searchOK && pullAdded && isPulledAfterAdd && keptWhenAlive && prunedWhenGone && releasedOK
                && refusedSpotlight && validSet && optedOK && noInterference && pullableSafe && copyNoDashes)
    }

    // Context Drop & Live-Frame Vision OCR tests.
    do {
        let win = CanvasWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: .borderless, backing: .buffered, defer: true)
        win.isReleasedWhenClosed = false
        let v = CanvasView(frame: win.contentLayoutRect)
        v.wantsLayer = true
        win.contentView = v
        v.places = [CGRect(x: 0, y: 0, width: 1280, height: 800)]
        let srcTile = v.add(
            id: 7001, window: nil2(), size: CGSize(width: 480, height: 320),
            centre: CGPoint(x: 340, y: 400), appearing: false)
        let dstTile = v.add(
            id: 7002, window: nil2(), size: CGSize(width: 480, height: 320),
            centre: CGPoint(x: 940, y: 400), appearing: false)
        srcTile.staged = true
        dstTile.staged = true
        v.tileNames["7001"] = "Docs [Alpha]"
        v.tileNames["7002"] = "Assistant"
        v.piles = []
        v.cam = v.allView()!
        v.apply()
        let srcHome = srcTile.layer.position

        let board = NSPasteboard(name: NSPasteboard.Name("app.chukki.test.contextdrop.\(getpid())"))
        board.clearContents()
        var pasteEvents: [(CGWindowID, ContextDropPayload)] = []
        v.contextPasteSink = { target, payload in
            pasteEvents.append((target.id, payload))
        }
        v.contextPayloadResolver = { tile, done in
            done(.markdownLink(title: v.baseName(tile), url: "https://example.com/guide"))
        }

        // Option-drag from standalone source strip highlights target ring without moving source tile.
        let srcViewRect = v.cam.toView(srcTile.layer.frame)
        let dstViewRect = v.cam.toView(dstTile.layer.frame)
        let dragStart = CGPoint(x: srcViewRect.midX, y: srcViewRect.maxY + 12)
        let dropPoint = CGPoint(x: dstViewRect.midX, y: dstViewRect.midY)
        v.beginContextDrag(from: srcTile, at: dragStart)
        v.updateContextDrag(at: dropPoint)
        let ringShown =
            v.contextDropTarget === dstTile
            && v.layer?.sublayers?.contains(where: { $0.name == "contextDropRing" }) == true
        let sourceAnchored = srcTile.layer.position == srcHome
        // Explicit release writes Markdown link to clipboard, focuses target, fires paste sink once, clears ring, shows pill.
        let targetBefore = v.contextDropTile(at: dropPoint, excluding: srcTile)
        v.cancelContextDrag()
        let ringCleared =
            v.contextDropTarget == nil && v.layer?.sublayers?.contains(where: { $0.name == "contextDropRing" }) != true
        if let targetBefore {
            v.sendTileContext(from: srcTile, to: targetBefore, pasteboard: board)
        }
        let linkPasted = board.string(forType: .string) == "[Docs Alpha](https://example.com/guide)"
        let sinkFiredOnce = pasteEvents.count == 1 && pasteEvents.first?.0 == dstTile.id
        let sentPillShown = v.contextSentPill != nil
        ok(
            "Context drop Option-drag shows/clears ring, keeps source in place, pastes Markdown link once, and shows Sent pill",
            ringShown && sourceAnchored && ringCleared && linkPasted && sinkFiredOnce && sentPillShown)

        // CaptureCardOverlay shows "Copy Text" for screenshots and omits it for video recordings.
        let tmpShot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("chukki-ctx-\(getpid()).png")
        let shotArtifact = CaptureArtifact(
            kind: .screenshot, filename: "shot.png", title: "Shot", pixelSize: CGSize(width: 400, height: 240),
            thumbnail: nil, fileURL: tmpShot, isTemporary: true, bytes: 128, copiedToClipboard: false)
        let recArtifact = CaptureArtifact(
            kind: .recording, filename: "rec.mp4", title: "Rec", pixelSize: CGSize(width: 400, height: 240),
            duration: 5, thumbnail: nil, fileURL: tmpShot, isTemporary: true, bytes: 256, copiedToClipboard: false)
        let shotCard = CaptureCardOverlay(artifact: shotArtifact, needsFolderChoice: false, light: false)
        let recCard = CaptureCardOverlay(artifact: recArtifact, needsFolderChoice: false, light: false)
        func buttonTitles(in root: NSView) -> [String] {
            var out: [String] = []
            for sub in root.subviews {
                if let b = sub as? NSButton { out.append(b.title) }
                out.append(contentsOf: buttonTitles(in: sub))
            }
            return out
        }
        let shotButtons = buttonTitles(in: shotCard)
        let recButtons = buttonTitles(in: recCard)
        ok(
            "CaptureCardOverlay includes Copy Text button on screenshots only",
            shotButtons.contains(Copy.Context.copyText) && !recButtons.contains(Copy.Context.copyText))

        // Real Vision VNRecognizeTextRequest OCR on a synthetic high-contrast image containing two lines of text.
        func makeTextImage(lines: [String], size: CGSize = CGSize(width: 900, height: 280)) -> CGImage {
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 48, weight: .semibold),
                .foregroundColor: NSColor.black,
            ]
            for (idx, line) in lines.enumerated() {
                let y = size.height - CGFloat(idx + 1) * 92
                (line as NSString).draw(at: NSPoint(x: 48, y: y), withAttributes: attrs)
            }
            NSGraphicsContext.restoreGraphicsState()
            return ctx.makeImage()!
        }

        let ocrBoard = NSPasteboard(name: NSPasteboard.Name("app.chukki.test.ocr.\(getpid())"))
        ocrBoard.clearContents()
        let textImg = makeTextImage(lines: ["Hello Chukki", "OCR Works 2026"])
        var ocrDone = false
        var ocrResult: ContextDropOCRResult?
        v.ocrImage(textImg, tile: srcTile, pasteboard: ocrBoard) { res in
            ocrResult = res
            ocrDone = true
        }
        let deadline = Date().addingTimeInterval(45)
        while !ocrDone && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        let recognized = ocrBoard.string(forType: .string) ?? ""
        let lower = recognized.lowercased()
        let boxesValid = (ocrResult?.boxes ?? []).allSatisfy {
            $0.minX >= -0.01 && $0.minY >= -0.01 && $0.maxX <= 1.01 && $0.maxY <= 1.01
        }
        ok(
            "Vision OCR recognizes synthetic image text and copies to clipboard without auto-paste (got: \(recognized))",
            ocrDone && (ocrResult?.lineCount ?? 0) >= 2 && lower.contains("hello") && lower.contains("ocr")
                && lower.contains("2026") && boxesValid && pasteEvents.count == 1)

        // Blank solid image returns empty OCR result cleanly.
        let blankImg = makeTextImage(lines: [])
        var blankDone = false
        var blankResult: ContextDropOCRResult?
        ocrBoard.clearContents()
        v.ocrImage(blankImg, pasteboard: ocrBoard) { res in
            blankResult = res
            blankDone = true
        }
        let blankDeadline = Date().addingTimeInterval(45)
        while !blankDone && Date() < blankDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        ok(
            "Vision OCR handles blank image with zero lines and untouched pasteboard",
            blankDone && (blankResult?.lineCount ?? -1) == 0 && (ocrBoard.string(forType: .string) ?? "").isEmpty)

        // CPU-only fallback path used automatically on headless VMs without GPU/ANE Vision backends.
        var cpuTextDone = false
        var cpuTextResult: ContextDropOCRResult?
        ContextDropOCR.recognizeText(in: textImg, forceCPUOnly: true) { res in
            cpuTextResult = try? res.get()
            cpuTextDone = true
        }
        let cpuDeadline = Date().addingTimeInterval(45)
        while !cpuTextDone && Date() < cpuDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        let cpuLower = (cpuTextResult?.text ?? "").lowercased()
        var cpuBlankDone = false
        var cpuBlankResult: ContextDropOCRResult?
        ContextDropOCR.recognizeText(in: blankImg, forceCPUOnly: true) { res in
            cpuBlankResult = try? res.get()
            cpuBlankDone = true
        }
        let cpuBlankDeadline = Date().addingTimeInterval(45)
        while !cpuBlankDone && Date() < cpuBlankDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        ok(
            "Vision OCR CPU-only fallback recognizes text and handles blank images cleanly",
            cpuTextDone && (cpuTextResult?.lineCount ?? 0) >= 2 && cpuLower.contains("hello")
                && cpuLower.contains("2026") && cpuBlankDone && (cpuBlankResult?.lineCount ?? -1) == 0)

        win.contentView = nil
        win.close()
    }

    // MARK: One-Tap Split-with-Last + Unified Command Bar + Workbench Menu
    do {
        let prevCmdHandler = Switcher.testCommandHandler
        defer { Switcher.testCommandHandler = prevCmdHandler }

        let (cbWin, cbView, cbTiles) = makeCanvas(theme: "Graphite")
        cbView.concealed = []
        cbView.history = History()
        cbView.history.push(cbTiles[2].id)
        cbView.history.push(cbTiles[0].id)
        cbView.focus = cbTiles[0]

        // 0 ms frame-0 instant open on Command Bar
        cbView.openSwitcher(">")
        let instantOK =
            cbView.modal?.kind == .switcher
            && cbView.modal?.backdrop.alphaValue == 1
            && cbView.modal?.panel.alphaValue == 1
        var actionModeOK = false
        var ocrFilterOK = false
        var distilledOK = false
        var executedCmdID: String?
        if let sw = cbView.switcher {
            actionModeOK =
                sw.isCommandMode
                && sw.shownItems.isEmpty
                && !sw.shownCommands.isEmpty
                && !sw.commandCard.isHidden
                && sw.previewWrap.isHidden
            snap(cbView, "\(dir)/commandbar-actions-dark.png")
            let ids = Set(sw.shownCommands.map(\.id))
            distilledOK = [
                "splitLast", "screenshot", "recordVideo", "ocr", "toggleConceal", "rename", "muteTab",
                "parkWorkspace", "switchBrowser", "tabDrawer", "filterLenses", "wipeCompare", "canvasZones",
                "pageCutout", "pageWatch", "scenes",
            ].allSatisfy(ids.contains)
            sw.field.stringValue = ">ocr"
            sw.filter()
            ocrFilterOK = sw.shownCommands.count == 1 && sw.shownCommands[0].id == "ocr"
            Switcher.testCommandHandler = { executedCmdID = $0 }
            sw.go()
            Switcher.testCommandHandler = nil
        }
        ok("Unified Command Bar opens at frame-0 with alpha 1 and zero fade", instantOK)
        ok("Command Bar > mode renders action cards and hides window preview", actionModeOK)
        ok("Command Bar > includes every core and distilled 1.11.0 workbench action", distilledOK)
        ok("Command Bar >ocr filters cleanly and executes on Return", ocrFilterOK && executedCmdID == "ocr")

        // Inline ACTIONS section appears below matching windows during normal search
        cbView.openSwitcher("split")
        let inlineActionsOK =
            cbView.switcher.map {
                !$0.isCommandMode && $0.shownCommands.contains(where: { $0.id == "splitLast" })
            } ?? false
        snap(cbView, "\(dir)/commandbar-inline-dark.png")
        cbView.closeModal(animated: false)
        ok("Command Bar normal search shows inline ACTIONS section", inlineActionsOK)

        // Light mode Command Bar PNG for contrast review
        let (cbLWin, cbLView, _) = makeCanvas(theme: "Paper")
        cbLView.openSwitcher(">")
        snap(cbLView, "\(dir)/commandbar-actions-light.png")
        cbLView.closeModal(animated: false)
        cbLWin.contentView = nil

        // toggleSplitWithLast pairs current with MRU partner into 50/50 Split, and exits on repeat
        cbView.toggleSplitWithLast()
        let gotPair = cbView.splitPair
        let splitMadeOK =
            gotPair != nil
            && gotPair?.ratio == .even
            && gotPair?.has(cbTiles[0].id) == true
            && gotPair?.has(cbTiles[2].id) == true
        cbView.toggleSplitWithLast()
        let splitExitOK = cbView.splitPair == nil
        ok(
            "toggleSplitWithLast pairs MRU partner into 50/50 Split and exits cleanly",
            splitMadeOK && splitExitOK)
        // Concealed MRU partner is skipped in favor of the next eligible tile
        cbView.concealed = [String(cbTiles[2].id)]
        cbView.toggleSplitWithLast()
        let skipConcealedOK =
            cbView.splitPair?.has(cbTiles[0].id) == true && cbView.splitPair?.has(cbTiles[1].id) == true
        cbView.toggleSplitWithLast()
        cbView.concealed = []
        ok("toggleSplitWithLast skips concealed MRU partner", skipConcealedOK && cbView.splitPair == nil)
        cbWin.contentView = nil
        cbWin.close()

        // Single-window canvas shows concise toast instead of crashing or creating a broken split
        let (oneWin, oneView, _) = makeCanvas(theme: "Graphite")
        oneView.concealed = []
        for extra in oneView.ordered.dropFirst() { oneView.forget(extra) }
        oneView.focus = oneView.ordered.first
        oneView.toggleSplitWithLast()
        let toastOK = oneView.splitPair == nil && oneView.toast != nil
        oneWin.contentView = nil
        oneWin.close()
        ok("toggleSplitWithLast shows toast when no second window exists", toastOK)

        // Switcher open->close preserves focused tile as `away` instead of dropping to `.free`.
        let (swWin, swView, swTiles) = makeCanvas(theme: "Graphite")
        let st = swTiles[0]
        st.staged = true
        swView.focus = st
        swView.full = (st.id, st.size)
        swView.hold = .away(st, nil)
        swView.openSwitcher(">")
        let populatedOnOpen = swView.switcher?.displayRows.isEmpty == false
        swView.closeModal(animated: false)
        let restoredAwayOnClose = swView.away === st
        swView.hold = .free
        swView.full = nil
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        let overviewStaysFree = swView.away == nil
        swWin.contentView = nil
        swWin.close()
        ok(
            "Command Bar populates rows before Frame 0, restores away tile on close, and keeps overview free",
            populatedOnOpen && restoredAwayOnClose && overviewStaysFree)
    }

    // MARK: Workbench Integration (Companion + Split-with-Last + Context Drop + Command Bar)
    do {
        let prevCmdHandler = Switcher.testCommandHandler
        defer { Switcher.testCommandHandler = prevCmdHandler }

        let (xWin, xView, xTiles) = makeCanvas(theme: "Graphite")
        let prevPasteSink = xView.contextPasteSink
        defer { xView.contextPasteSink = prevPasteSink }
        xView.concealed = []
        let browser = xTiles[0]
        let companion = xTiles[1]
        browser.tabTitle = "PR 24 Review"
        companion.appName = "Notes"
        companion.tabTitle = "Scratchpad"
        xView.history = History()
        xView.history.push(companion.id)
        xView.history.push(browser.id)
        xView.focus = browser

        // 1. Companion + browser tile pair via toggleSplitWithLast().
        xView.toggleSplitWithLast()
        let xSplitOK =
            xView.splitPair?.has(browser.id) == true && xView.splitPair?.has(companion.id) == true
        xView.toggleSplitWithLast()

        // 2. Browser -> Companion Context Drop formats Markdown link, focuses target, fires paste sink once.
        var pasteCount = 0
        xView.contextPasteSink = { _, _ in pasteCount += 1 }
        let board = NSPasteboard(name: NSPasteboard.Name("chukki.test.xpillar.\(UUID().uuidString)"))
        board.clearContents()
        xView.sendContext(
            from: browser, to: companion,
            payload: .markdownLink(title: "PR 24 Review", url: "https://github.com/example/repo/pull/24"),
            pasteboard: board)
        let copied = board.string(forType: .string) ?? ""
        let xDropOK =
            pasteCount == 1
            && copied == "[PR 24 Review](https://github.com/example/repo/pull/24)"
            && xView.focus === companion

        // 3. Unified Command Bar exposes `pullWindow` and `ocr` directly.
        xView.openSwitcher(">pull")
        let pullCmdOK =
            xView.switcher?.displayRows.contains(where: {
                if case .command(let cmd) = $0 { return cmd.id == "pullWindow" }
                return false
            }) ?? false
        var ocrCmdOK = false
        if let sw = xView.switcher {
            sw.field.stringValue = ">ocr"
            sw.filter()
            ocrCmdOK = sw.displayRows.contains(where: {
                if case .command(let cmd) = $0 { return cmd.id == "ocr" }
                return false
            })
        }
        xView.closeModal(animated: false)
        xWin.contentView = nil
        xWin.close()
        ok(
            "Cross-pillar integration: Split-with-Last, Browser->Companion Context Drop, and Command Bar pull/ocr",
            xSplitOK && xDropOK && pullCmdOK && ocrCmdOK)
    }

    // MARK: Quick Look Shadow Stripping, Clamp, and Screenshot Camera Hold
    do {
        let tileRect = CGRect(x: 1800, y: -1093, width: 1704, height: 1041)
        let qlPanel = CGRect(x: 3119, y: -1071, width: 834, height: 1036)
        let qlShadow = CGRect(x: 2917, y: -1104, width: 1135, height: 1135)
        let chromeMenu = CGRect(x: 2212, y: -798, width: 240, height: 320)
        let filtered = effectivePopups([
            (chromeMenu, 101), (qlShadow, 9), (qlPanel, 9),
        ])
        let dropShadowOK =
            filtered.count == 2
            && filtered.contains(where: { $0.frame == qlPanel && $0.layer == 9 })
            && filtered.contains(where: { $0.frame == chromeMenu && $0.layer == 101 })
            && !filtered.contains(where: { $0.frame == qlShadow })
        ok("effectivePopups strips Quick Look layer 9 shadow wrapper while keeping panel and menus", dropShadowOK)

        // Decoupled square transition backing (run.log 1590s #2) must still be stripped when it no longer contains the panel.
        let stageTile = CGRect(x: 3608, y: 1159, width: 1704, height: 1041)
        let decoupledPanel = CGRect(x: 2729, y: 1546, width: 1627, height: 299)
        let decoupledBacking = CGRect(x: 3532, y: 778, width: 1854, height: 1853)
        let decoupledFiltered = effectivePopups([(decoupledPanel, 9), (decoupledBacking, 9)])
        let decoupledOK =
            decoupledFiltered.count == 1
            && decoupledFiltered[0].frame == decoupledPanel
            && isClampableQuickLook((decoupledPanel, 9), inside: stageTile)
            && !isClampableQuickLook((chromeMenu, 101), inside: stageTile)
            && !isClampableQuickLook((decoupledBacking, 9), inside: stageTile)
        ok(
            "effectivePopups drops decoupled square Quick Look backing and isClampableQuickLook excludes spawn shift",
            decoupledOK)

        let clamped = clampOverlayIntoTile(qlPanel, inside: tileRect)
        let clampOK =
            clamped.map {
                $0.maxX <= tileRect.maxX && $0.minX >= tileRect.minX
                    && $0.maxY <= tileRect.maxY && $0.minY >= tileRect.minY
                    && $0.size == qlPanel.size
            } == true
        let alreadyInside = clampOverlayIntoTile(
            CGRect(x: 2000, y: -1000, width: 600, height: 700), inside: tileRect)
        ok(
            "clampOverlayIntoTile keeps overflowing Quick Look inside tile and ignores panels already inside",
            clampOK && alreadyInside == nil)

        let (qlWin, qlView, qlTiles) = makeCanvas(theme: "Graphite")
        let t = qlTiles[0]
        let savedAside = qlView.tileView(t)
        qlView.hold = .inside(t)
        qlView.menuPast = 449
        qlView.aside = savedAside
        qlView.systemSheetOver.insert(t.id)
        // Simulate Command+Shift screenshot exit while Quick Look / Downloads sheet is open.
        qlView.hold = .free
        let keptWhileSheetOpen = qlView.aside != nil && qlView.menuPast == 449
        // Once the sheet closes, clearing systemSheetOver resets aside and menuPast.
        qlView.systemSheetOver.remove(t.id)
        qlView.hold = .inside(t)
        qlView.aside = savedAside
        qlView.menuPast = 449
        qlView.hold = .free
        let clearedAfterSheetCloses = qlView.aside == nil && qlView.menuPast == 0
        qlWin.contentView = nil
        qlWin.close()
        ok(
            "systemSheetOver preserves aside/menuPast across screenshot exit and clears once closed",
            keptWhileSheetOpen && clearedAfterSheetCloses)

        // 4-edge MenuOverflow shifts Focus-mode camera so tall context menus stay visible and clickable.
        let viewBounds = CGSize(width: 1440, height: 900)
        let fullRect = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let downShift = menuAsideShift(
            tileViewRect: fullRect, overflow: MenuOverflow(bottom: 52), scale: 1, bounds: viewBounds)
        let rightShift = menuAsideShift(
            tileViewRect: fullRect, overflow: MenuOverflow(right: 40), scale: 1, bounds: viewBounds)
        let leftShift = menuAsideShift(
            tileViewRect: fullRect, overflow: MenuOverflow(left: 30), scale: 1, bounds: viewBounds)
        let topShift = menuAsideShift(
            tileViewRect: fullRect, overflow: MenuOverflow(top: 24), scale: 1, bounds: viewBounds)
        let shiftsOK =
            downShift == CGPoint(x: 0, y: 60)
            && rightShift == CGPoint(x: -48, y: 0)
            && leftShift == CGPoint(x: 38, y: 0)
            && topShift == CGPoint(x: 0, y: -32)

        let (mWin, mView, mTiles) = makeCanvas(theme: "Graphite")
        let mt = mTiles[0]
        mt.size = mView.bounds.size
        mt.layer.bounds = CGRect(origin: .zero, size: mView.bounds.size)
        mView.full = (mt.id, mt.size)
        mView.hold = .inside(mt)
        let baseCam = mView.tileView(mt)
        mView.cam = baseCam
        mView.setAside(mt, MenuOverflow(bottom: 52))
        let shiftedUpOK = (mView.aside?.offset.y ?? baseCam.offset.y) > baseCam.offset.y
        mView.setAside(mt, .zero)
        let clearedBackOK = mView.aside == nil && mView.menuOverflow == .zero
        mWin.contentView = nil
        mWin.close()
        ok(
            "4-edge MenuOverflow keeps overflowing Focus-mode context menus on screen and restores camera",
            shiftsOK && shiftedUpOK && clearedBackOK)

        // Involuntary external-window rescue exits keep the focused tile active (`away`) so scrolling never pans.
        let (ltWin, ltView, ltTiles) = makeCanvas(theme: "Graphite")
        let lt = ltTiles[0]
        ltView.hold = .inside(lt)
        ltView.leaveTile(why: "other window", yours: true)
        let keptAfterInsideExit = ltView.inside == nil && ltView.away === lt
        ltView.leaveTile(why: "other window", yours: true)
        let keptWhileAlreadyAway = ltView.away === lt
        ltView.leaveTile()
        let clearedOnExplicitLeave = ltView.inside == nil && ltView.away == nil
        ltWin.contentView = nil
        ltWin.close()
        ok(
            "leaveTile(yours: true) preserves away tile across external-window rescues while default clears it",
            keptAfterInsideExit && keptWhileAlreadyAway && clearedOnExplicitLeave)

        // Header utility actions and capture overlays preserve focus; Back to canvas explicitly defocuses.
        let keepsOK =
            ["shot", "rec", "recBadge", "more", "state", "title"].allSatisfy(CanvasView.headerActionKeepsFocus)
            && !["close", "conceal", "back"].contains(where: CanvasView.headerActionKeepsFocus)
        let (hfWin, hfView, hfTiles) = makeCanvas(theme: "Graphite")
        let ht = hfTiles[0]
        ht.staged = true
        hfView.focus = ht
        hfView.full = (ht.id, ht.size)
        hfView.hold = .free
        hfView.keepTileAnchored(ht)
        let anchorRestoredOK = hfView.away === ht
        // Verify onBars covers captureCard and recordingPill so clicking them never fires .clickOutside.
        let tmpShotURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
            "chukki-onbars-\(getpid()).png")
        let shotArt = CaptureArtifact(
            kind: .screenshot, filename: "shot.png", title: "Shot", pixelSize: CGSize(width: 200, height: 120),
            thumbnail: nil, fileURL: tmpShotURL, isTemporary: true, bytes: 64, copiedToClipboard: false)
        let cardOverlay = CaptureCardOverlay(artifact: shotArt, needsFolderChoice: false, light: false)
        cardOverlay.frame = NSRect(x: 100, y: 100, width: 220, height: 140)
        hfView.captureCard = cardOverlay
        let pillOverlay = CaptureRecordingPill(light: false, elapsedProvider: { 0 })
        pillOverlay.frame = NSRect(x: 500, y: 820, width: 180, height: 34)
        hfView.recordingPill = pillOverlay
        let captureBarsOK =
            hfView.onBars(CGPoint(x: 150, y: 150)) && hfView.onBars(CGPoint(x: 550, y: 830))
        hfView.captureCard = nil
        hfView.recordingPill = nil
        // Verify Focus Bar exposes accessible Back to canvas without shifting Press[0] / Press[1].
        hfView.hold = .away(ht, nil)
        hfView.cam = hfView.tileView(ht)
        hfView.showHead(ht)
        let barButtons = hfView.focusBar?.descendants.compactMap { $0 as? Press } ?? []
        let barBackOK =
            barButtons.count >= 2
            && barButtons[0].accessibilityLabel()?.contains(Copy.Tip.exitFocus) == true
            && barButtons.contains(where: {
                $0.accessibilityLabel() == Copy.tip(Copy.Tip.backToCanvas, "all")
            })
        hfView.performOverview()
        let overviewDefocusedOK = hfView.away == nil && hfView.full == nil
        hfWin.contentView = nil
        hfWin.close()
        ok(
            "Header capture actions and overlays preserve focus, and Back to canvas button defocuses cleanly",
            keepsOK && anchorRestoredOK && captureBarsOK && barBackOK && overviewDefocusedOK)
    }

    // MARK: Focus, Pointer, Split, Input, and Touch UX Regressions
    do {
        // 1. executeHandoff in Focus Mode and Overview Shift+Return both transition camera + focus cleanly.
        let (hWin, hView, hTiles) = makeCanvas(theme: "Graphite")
        hView.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1117)]
        let ha = hTiles[0]
        let hb = hTiles[1]
        ha.staged = true
        hb.staged = true
        hView.focusWindow(ha)
        hView.fly = nil
        hView.cam = hView.tileView(ha)
        hView.apply()
        hView.executeHandoff(to: hb, reason: .externalActivation)
        let handoffFocusOK =
            hView.full?.id == hb.id
            && (hView.fly?.to ?? hView.cam).near(hView.tileView(hb))
            && !(hView.fly?.to ?? hView.cam).near(hView.tileView(ha))
        hView.endFull(skipNearShade: true)
        hView.fly = nil
        hView.cam = hView.allView() ?? hView.cam
        hView.apply()
        hView.overviewFocusID = ha.id
        let shiftRet = hView.handleOverviewKey(code: kVK_Return, mods: .shift, appActive: true)
        let shiftRetOK =
            shiftRet && hView.full?.id == ha.id
            && (hView.fly?.to ?? hView.cam).near(hView.tileView(ha))
        hView.endFull(skipNearShade: true)
        hb.paused = .concealed
        hView.overviewFocusID = hb.id
        _ = hView.handleOverviewKey(code: kVK_Return, mods: .shift, appActive: true)
        let concealedGuardOK = hView.full == nil && (hView.fly?.to ?? hView.cam).near(hView.tileView(hb))
        hb.paused = nil
        hWin.contentView = nil
        hWin.close()
        ok(
            "executeHandoff in Focus Mode and Overview Shift+Return update camera, focus, and guards",
            handoffFocusOK && shiftRetOK && concealedGuardOK)

        // 2. FocusMode: notchOverlap top offset, capture overlay relayout on showHead/hideHead,
        // syncFocusBarPlayState, clickFocus fan/Near-Full title guard, and menu-end auto-hide.
        let notchOffOK =
            CanvasView.focusHeadBarTopOffset(fullScreen: true, safeAreaTop: 38, notchOverlap: 38, menuBarHeight: 24)
            == 38
            && CanvasView.focusHeadBarTopOffset(fullScreen: false, safeAreaTop: 38, notchOverlap: 0, menuBarHeight: 24)
                == 0
            && CanvasView.focusHeadBarTopOffset(fullScreen: true, safeAreaTop: 0, notchOverlap: 0, menuBarHeight: 24)
                == 30
            && CanvasView.focusHeadBarTopOffset(
                fullScreen: true, safeAreaTop: 38, notchOverlap: 0, menuBarHeight: 24, menuReveal: 32) == 32
            && CanvasView.focusHeadBarTopOffset(
                fullScreen: true, safeAreaTop: 38, notchOverlap: 38, menuBarHeight: 24, menuReveal: 32) == 38
            && CanvasView.focusHeadBarTopOffset(
                fullScreen: true, safeAreaTop: 38, notchOverlap: 38, menuBarHeight: 24, menuReveal: 60) == 60
            && CanvasView.focusHeadBarTopOffset(
                fullScreen: false, safeAreaTop: 38, notchOverlap: 0, menuBarHeight: 24, menuReveal: 32) == 0
        let (fWin, fView, fTiles) = makeCanvas(theme: "Graphite")
        fView.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1117)]
        let ft = fTiles[0]
        ft.staged = true
        fView.focus = ft
        fView.full = (ft.id, ft.size)
        fView.cam = fView.tileView(ft)
        fView.apply()
        let recPill = CaptureRecordingPill(light: false, elapsedProvider: { 0 })
        fView.recordingPill = recPill
        fView.addSubview(recPill)
        fView.syncFocusGrabber()
        fView.layoutCaptureOverlays()
        let pillYHidden = recPill.frame.origin.y
        let track = Track(title: "Track", app: "com.test.app", tile: nil, on: true, at: 1, deaf: true)
        let pb = PlayBar(track, fView)
        fView.playBar = pb
        fView.showHead(ft)
        let pillYShown = recPill.frame.origin.y
        let playBtnDisabled = fView.focusBarPlayBtn != nil && fView.focusBarPlayBtn?.isEnabled == false
        let reachableTrack = Track(title: "Track", app: "com.test.app", tile: nil, on: true, at: 1, deaf: false)
        pb.show(reachableTrack)
        fView.syncFocusBarPlayState()
        let playBtnEnabled = fView.focusBarPlayBtn?.isEnabled == true
        fView.hideHead()
        let pillYRestored = recPill.frame.origin.y
        let pillMovedOK = pillYShown < pillYHidden && abs(pillYRestored - pillYHidden) < 1
        // clickFocus rejects open fan and Near-Full title clicks stay safe for double-click rename.
        fView.endFull(skipNearShade: true)
        fView.fly = nil
        let prevClickFocus = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var cfDom = prevClickFocus
        cfDom["clickFocus"] = true
        UserDefaults.standard.setVolatileDomain(cfDom, forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        fView.fan = Fan(
            pile: [ft.id], anchor: .zero, from: fView.cam, home: fView.cam, view: fView.bounds.size, pick: 0)
        let fanBlockedOK = !fView.clickFocus(ft)
        fView.fan = nil
        fView.cam = fView.tileView(ft)
        fView.apply()
        fView.layoutLabel(ft)
        let stripPt = CGPoint(
            x: fView.cam.toView(ft.layer.frame).minX + ft.label.frame.minX + 12,
            y: fView.cam.toView(ft.layer.frame).maxY + CanvasView.header / 2)
        let md = NSEvent.mouseEvent(
            with: .leftMouseDown, location: stripPt, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)!
        let mu = NSEvent.mouseEvent(
            with: .leftMouseUp, location: stripPt, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)!
        fView.mouseDown(with: md)
        fView.mouseUp(with: mu)
        let nearFullTitleSafeOK = fView.full == nil
        UserDefaults.standard.setVolatileDomain(prevClickFocus, forName: UserDefaults.argumentDomain)
        HotSettings.shared.refresh()
        fWin.contentView = nil
        fWin.close()
        ok(
            "FocusMode: notch top offset, capture overlay shift, PlayBar sync, and clickFocus fan/Near-Full guards",
            notchOffOK && pillMovedOK && playBtnDisabled && playBtnEnabled && fanBlockedOK && nearFullTitleSafeOK)

        // 3. hitOverlayBar covers floating HUDs and routes underPointer(.bar) cleanly.
        let (oWin, oView, _) = makeCanvas(theme: "Graphite")
        let oPill = CaptureRecordingPill(light: false, elapsedProvider: { 0 })
        oPill.frame = NSRect(x: 400, y: 780, width: 160, height: 34)
        oView.recordingPill = oPill
        oView.addSubview(oPill)
        let lensBar = FilterLensBar(frame: NSRect(x: 200, y: 600, width: 240, height: 36))
        lensBar.alphaValue = 1
        lensBar.isHidden = false
        oView.addSubview(lensBar)
        let hitPillOK =
            oView.hitOverlayBar(at: NSPoint(x: 450, y: 795))
            && oView.underPointer(CGPoint(x: 450, y: 795)).0 == .bar
        oView.recordingPill = nil
        oPill.removeFromSuperview()
        lensBar.removeFromSuperview()
        oWin.contentView = nil
        oWin.close()
        ok("hitOverlayBar and underPointer cover floating capture and HUD overlays", hitPillOK)

        // 4. edgeOut stays linear outside [edgeBand, w - edgeBand], handMap disables whole during menu overflow,
        // and asideTileID tracks ownership.
        let linearOutOK =
            abs(edgeOut(-100, 1440) - (-104)) < 0.001
            && abs(edgeOut(1540, 1440) - 1544) < 0.001
            && abs(edgeOut(edgeIn(0, 1440), 1440) - 0) < 0.001
            && abs(edgeOut(edgeIn(1440, 1440), 1440) - 1440) < 0.001
        let (eWin, eView, eTiles) = makeCanvas(theme: "Graphite")
        let et = eTiles[0]
        et.size = eView.bounds.size
        et.layer.bounds = CGRect(origin: .zero, size: eView.bounds.size)
        eView.focus = et
        eView.full = (et.id, et.size)
        eView.cam = eView.tileView(et)
        eView.apply()
        let stageR = CGRect(x: 4000, y: 4000, width: et.size.width, height: et.size.height)
        let wholeNormal = eView.handMap(et, stageR).whole
        eView.menuOverflow = MenuOverflow(right: 120)
        let wholeDuringOverflow = eView.handMap(et, stageR).whole
        eView.menuOverflow = .zero
        et.reach = stageR.insetBy(dx: -100, dy: 0)
        let wholeDuringReach = eView.handMap(et, stageR).whole
        et.reach = nil
        eView.hold = .inside(et)
        eView.setAside(et, MenuOverflow(right: 80))
        let asideOwnedOK = eView.asideTileID == et.id
        eView.setAside(et, .zero)
        let asideClearedOK = eView.asideTileID == nil
        eWin.contentView = nil
        eWin.close()
        ok(
            "edgeOut stays linear outside tile bounds, handMap disables whole during menu spill, and asideTileID tracks owner",
            linearOutOK && wholeNormal && !wholeDuringOverflow && !wholeDuringReach && asideOwnedOK && asideClearedOK)

        // 5. PageFull flush edge release, Near-Full 2 pt edgeBand, Split-half Quick Look center-clamp,
        // and shared third-party panel capture/rescue predicate.
        let pBounds = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let stageD = CGRect(x: 4000, y: 4000, width: 1728, height: 1117)
        let atRightFlush = CGPoint(x: 1727, y: 500)
        let atBottomFlush = CGPoint(x: 864, y: 1)
        let flushOK =
            CanvasView.isAtFlushPageEdge(at: atRightFlush, bounds: pBounds, place: stageD, stage: stageD)
            && CanvasView.isAtFlushPageEdge(at: atBottomFlush, bounds: pBounds, place: stageD, stage: stageD)
            && !CanvasView.isAtFlushPageEdge(
                at: atRightFlush, bounds: pBounds, place: stageD.insetBy(dx: 20, dy: 20), stage: stageD)
            && CanvasView.edgeReleaseDecision(
                at: atRightFlush, bounds: pBounds, past: 0, immersed: false, headUp: false, dwellElapsed: 0.05,
                flushEdge: true) == .armDwell
            && CanvasView.edgeReleaseDecision(
                at: atRightFlush, bounds: pBounds, past: 0, immersed: false, headUp: false, dwellElapsed: 0.12,
                flushEdge: true) == .release(why: "edge")
        let tileF = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let nearBandOK =
            inPage(CGPoint(x: 3, y: 450), of: tileF, 1, band: nearFullEdgeBand)
            && !inPage(CGPoint(x: 3, y: 450), of: tileF)
        let splitHalf = CGRect(x: 4000, y: 4000, width: 860, height: 1041)
        let wideQL = CGRect(x: 4300, y: 4100, width: 1000, height: 600)
        let clampedWide = clampOverlayIntoTile(wideQL, inside: splitHalf)
        let splitQLOK =
            clampedWide.map { abs($0.midX - splitHalf.midX) <= 1 && clampOverlayIntoTile($0, inside: splitHalf) == nil }
            == true
        let mapForCapture = HandMap(r: stageD, v: pBounds, b: pBounds, k: 1, whole: false, stage: stageD)
        let compactPill = CGRect(x: 4200, y: 4200, width: 220, height: 44)
        let largePopover = CGRect(x: 4200, y: 4200, width: 220, height: 120)
        let thirdPartyOK =
            !CanvasView.canCaptureThirdPartyInTile(frame: compactPill, layer: 25, tileMap: mapForCapture)
            && !CanvasView.canCaptureThirdPartyInTile(frame: largePopover, layer: 200, tileMap: mapForCapture)
            && CanvasView.canCaptureThirdPartyInTile(frame: largePopover, layer: 25, tileMap: mapForCapture)
        ok(
            "PageFull flush edge release, Near-Full 2 pt edgeBand, Split-half Quick Look clamp, and third-party capture predicate",
            flushOK && nearBandOK && splitQLOK && thirdPartyOK)

        // 6. SplitSeamView narrow unhovered hit band, center-grip click-to-cycle, and linkedScroll reset on exit.
        let sSeam = SplitSeamView(frame: NSRect(x: 0, y: 0, width: SplitSeamView.viewWidth, height: 900))
        sSeam.relayout()
        let midX = sSeam.bounds.midX
        let narrowHitOK =
            !sSeam.takes(NSPoint(x: midX + 6, y: 200))
            && sSeam.takes(NSPoint(x: midX + 3, y: 200))
        var ratioCycles = 0
        sSeam.onRatioChange = { _ in ratioCycles += 1 }
        let offCenterDown = NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: midX, y: 100), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let offCenterUp = NSEvent.mouseEvent(
            with: .leftMouseUp, location: NSPoint(x: midX, y: 100), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        sSeam.mouseDown(with: offCenterDown)
        sSeam.mouseUp(with: offCenterUp)
        let offCenterIgnored = ratioCycles == 0
        let gripDown = NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: midX, y: sSeam.bounds.midY), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let gripUp = NSEvent.mouseEvent(
            with: .leftMouseUp, location: NSPoint(x: midX, y: sSeam.bounds.midY), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        sSeam.mouseDown(with: gripDown)
        sSeam.mouseUp(with: gripUp)
        let gripCycled = ratioCycles == 1
        let (spWin, spView, spTiles) = makeCanvas(theme: "Graphite")
        spView.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1117)]
        spTiles[0].staged = true
        spTiles[1].staged = true
        let spPair = SplitPair(
            left: spTiles[0].id, right: spTiles[1].id, leftWas: spTiles[0].size, rightWas: spTiles[1].size,
            leftZoom: 1, rightZoom: 1, ratio: .even)
        spView.splitPair = spPair
        spView.linkedScrollEnabled = true
        let restoredSplit = spView.restoreFocusAnchorIfNeeded(reactivate: false)
        let splitAnchorOK = restoredSplit === spTiles[0] && spView.away === spTiles[0]
        spView.endSplitPair(animated: false)
        let linkedResetOK = !spView.linkedScrollEnabled
        spWin.contentView = nil
        spWin.close()
        ok(
            "SplitSeamView protects adjacent scrollbars, restricts cycle click to grip, restores anchor, and resets linked scroll",
            narrowHitOK && offCenterIgnored && gripCycled && splitAnchorOK && linkedResetOK)

        // 7. Input guards (Focus/PageFull drag guard, Pan-locked marquee boxBegin, state hover + narrow recBadge)
        // and Hand/SystemHooks (activeRestInterval cap, per-device swipeFingersNeeded, gestureSwiped, aligned swipe).
        let (iWin, iView, iTiles) = makeCanvas(theme: "Graphite")
        let it = iTiles[0]
        it.staged = true
        iView.focus = it
        iView.full = (it.id, it.size)
        iView.dragTile = it
        iView.downAt = CGPoint(x: 300, y: 300)
        let dragEv = NSEvent.mouseEvent(
            with: .leftMouseDragged, location: CGPoint(x: 340, y: 340), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        iView.mouseDragged(with: dragEv)
        let fullDragBlocked = iView.drag == nil
        iView.endFull(skipNearShade: true)
        iView.dragTile = nil
        iView.setLock([.pan])
        iView.downAt = CGPoint(x: 100, y: 100)
        iView.dragged = false
        iView.mouseDragged(with: dragEv)
        let panLockedBoxOK = iView.box != nil
        iView.boxEnd()
        iView.setLock([])
        // headerPart: stateMark hover works on non-pinned tiles; narrow recBadge behind leftUsed does not steal hits.
        iView.cam = iView.tileView(it)
        iView.apply()
        it.stateMark.isHidden = false
        it.stateMark.opacity = 1
        it.stateMark.frame = CGRect(x: 32, y: 8, width: 16, height: 16)
        it.label.position.x = 60
        let tileViewMinX = iView.cam.toView(it.layer.frame).minX
        let tileViewTopY = iView.cam.toView(it.layer.frame).maxY + 12
        let stateHoverOK =
            !iView.isPinnedLive(it)
            && iView.headerPart(it, CGPoint(x: tileViewMinX + 40, y: tileViewTopY)) == "state"
        it.recBadge.isHidden = false
        it.recBadge.opacity = 1
        it.recBadge.frame = CGRect(x: 20, y: 7, width: 56, height: 18)
        let narrowBadgeBlocked = iView.headerPart(it, CGPoint(x: tileViewMinX + 40, y: tileViewTopY)) != "recBadge"
        iWin.contentView = nil
        iWin.close()

        let restCapOK =
            Hand.activeRestInterval(idleFor: 10.0) <= 0.08 && Hand.restInterval(idleFor: 10.0) == 0.25
        let builtInSuite = MemoryDefaults()
        let btSuite = MemoryDefaults()
        btSuite.set(true, forKey: "TrackpadThreeFingerDrag")
        let perDeviceOK =
            swipeFingersNeeded(isBuiltIn: true, builtIn: builtInSuite, bluetooth: btSuite) == 3
            && swipeFingersNeeded(isBuiltIn: false, builtIn: builtInSuite, bluetooth: btSuite) == 4
        let gestureOK =
            !isTap4(most: 4, moved: 0.03, held: 0.15, swiped: true)
            && isTap4(most: 4, moved: 0.03, held: 0.15, swiped: false)
            && consistentSwipeMovingCount([(0.02, 0.001), (0.022, -0.001), (0.019, 0.002), (0.021, 0)]) == 4
            && consistentSwipeMovingCount([(0.016, 0.005), (-0.016, 0.005), (0.005, -0.016), (-0.005, -0.016)]) < 3
        ok(
            "Input drag/box/headerPart guards and Hand/SystemHooks rest cap, per-device swipe, and gesture coherence",
            fullDragBlocked && panLockedBoxOK && stateHoverOK && narrowBadgeBlocked && restCapOK && perDeviceOK
                && gestureOK)
    }

    // Windowed launch lid-angle gate: never create a hidden display before the lid angle sensor check finishes,
    // and reject setLive/narrowStage/dropStage while lidAway or lidAngleSafe is false.
    do {
        let angleGateOK =
            !CanvasView.lidAngleSafeForStage(lidWatchReady: false, angle: nil, lidAway: false)
            && !CanvasView.lidAngleSafeForStage(lidWatchReady: false, angle: 110, lidAway: false)
            && !CanvasView.lidAngleSafeForStage(lidWatchReady: true, angle: 49, lidAway: false)
            && !CanvasView.lidAngleSafeForStage(lidWatchReady: true, angle: 110, lidAway: true)
            && CanvasView.lidAngleSafeForStage(lidWatchReady: true, angle: 50, lidAway: false)
            && CanvasView.lidAngleSafeForStage(lidWatchReady: true, angle: 115, lidAway: false)
            && CanvasView.lidAngleSafeForStage(lidWatchReady: true, angle: nil, lidAway: false)
        let narrowGateOK =
            !CanvasView.mayNarrowStage(
                displayQuiet: true, outsEmpty: true, dyingEmpty: true, systemAsleep: false, sessionInactive: false,
                outOfSight: false, lidClosed: false, screenLocked: false, hasRealDisplay: true,
                sinceSpaceChange: 2, sinceFingers: 2, lidAway: true, lidAngleSafe: true)
            && !CanvasView.mayNarrowStage(
                displayQuiet: true, outsEmpty: true, dyingEmpty: true, systemAsleep: false, sessionInactive: false,
                outOfSight: false, lidClosed: false, screenLocked: false, hasRealDisplay: true,
                sinceSpaceChange: 2, sinceFingers: 2, lidAway: false, lidAngleSafe: false)
            && CanvasView.mayNarrowStage(
                displayQuiet: true, outsEmpty: true, dyingEmpty: true, systemAsleep: false, sessionInactive: false,
                outOfSight: false, lidClosed: false, screenLocked: false, hasRealDisplay: true,
                sinceSpaceChange: 2, sinceFingers: 2, lidAway: false, lidAngleSafe: true)
        let (lwWin, lwView, _) = makeCanvas(theme: "Graphite")
        lwView.lidWatchReady = false
        lwView.lidWatchStarting = true
        lwView.pendingMakeStageRetry = nil
        lwView.makeStage(retry: false)
        let deferredBeforeSensor =
            granted ? (lwView.pendingMakeStageRetry == false && lwView.stages.isEmpty) : lwView.stages.isEmpty
        lwView.lidWatchStarting = false
        lwView.pendingMakeStageRetry = nil
        lwWin.contentView = nil
        lwWin.close()
        ok(
            "windowed makeStage waits for lid angle sensor and mayNarrowStage blocks unsafe lid states",
            angleGateOK && narrowGateOK && deferredBeforeSensor)
    }

    // Sleep/lock/lid/unlock focus anchor retention: lid fall keeps .away instead of dropping to .free,
    // and untuck() restores Near-Full focus anchor without locking Overview.
    do {
        let (lkWin, lkView, lkTiles) = makeCanvas(theme: "Graphite")
        let t = lkTiles[0]
        t.staged = true
        lkView.focus = t
        lkView.full = nil
        lkView.cam = lkView.tileView(t)
        lkView.hold = .inside(t)
        lkView.leaveTile(why: "no stage", yours: true)
        let keptAwayOnLidFall = lkView.away === t && lkView.locked === t

        lkView.hold = .free
        lkView.untuck()
        let restoredOnUntuck = lkView.away === t && lkView.locked === t

        lkView.hold = .free
        lkView.cam = lkView.allView()!
        lkView.untuck()
        let overviewStaysFree = lkView.hold == .free
        lkWin.contentView = nil
        lkWin.close()
        ok(
            "lid fall and untuck retain Near-Full focus anchor while keeping Overview free",
            keptAwayOnLidFall && restoredOnUntuck && overviewStaysFree)
    }

    // PiP/MiniPlayer accuracy and screenshot stage guard regressions.
    do {
        let wc = CanvasView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        let wt = Tile(id: 99201, window: nil, size: CGSize(width: 1280, height: 900), origin: .zero)
        wt.staged = true
        wt.videoWatchMeta = (title: "Video Tab", size: wt.size, offViewRetried: false)
        wt.tabTitle = "Video Tab"
        wt.media = .audio
        wt.frontAudio = false
        wt.videoPart = CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.6)
        wt.videoAt = CACurrentMediaTime()
        wc.tiles[wt.id] = wt
        wc.cam = Camera(scale: 1, offset: CGPoint(x: 5000, y: 5000))
        wc.watchMini()
        wc.updateMini()
        let bgTabBlocked = wt.videoAt == 0 && wt.videoPart.isNull && wc.mini == nil

        // Tab switch clears videoPart/videoAt and auto-MiniPlayer gate requires valid front-tab crop.
        wt.frontAudio = true
        let cropPart = CGRect(x: 0.1, y: 0.15, width: 0.65, height: 0.55)
        wt.videoPart = cropPart
        wt.videoAt = CACurrentMediaTime()
        wt.videoWatchMeta = (title: "Video Tab", size: wt.size, offViewRetried: false)
        let allowedFrontCrop = shouldAllowAutoMini(
            hasSongCover: false, isPip: false, videoPart: cropPart, tileSize: wt.size, isWeb: false)
        let cropRect = miniContentsRect(
            videoPart: cropPart, tileContentsRect: CGRect(x: 0, y: 0, width: 1, height: 1))
        let miniShownCropped = allowedFrontCrop && cropRect.width < 0.7 && cropRect.height < 0.6
        wt.tabTitle = "Different Website"
        wc.watchMini()
        wc.updateMini()
        let tabSwitchDismissed = wt.videoAt == 0 && wt.videoPart.isNull && wc.mini == nil

        // Carried drag commits cleanly to the target corner without dropping MiniPlayer.
        let (pwWin, pwView, pwTiles) = makeCanvas(theme: "Graphite")
        let t = pwTiles[0]
        t.staged = true
        t.size = CGSize(width: 1280, height: 900)
        t.media = .audio
        t.frontAudio = true
        t.videoPart = cropPart
        t.videoAt = CACurrentMediaTime()
        let m = MiniPlayer(t, pwView)
        m.picture.contentsRect = cropRect
        let f = pwView.miniFrame(m)
        m.placed = f
        m.frame = f
        pwView.mini = m
        pwView.addSubview(m)
        let prevCorner = UserDefaults.standard.object(forKey: "miniCorner")
        let prevPipFree = UserDefaults.standard.object(forKey: CanvasView.pipFreePosKey)
        let prevMiniFree = UserDefaults.standard.object(forKey: CanvasView.miniFreePosKey)
        let startFrame = m.frame
        let startScreen = CGPoint(x: startFrame.midX, y: mainTop() - startFrame.midY)
        m.beginCarriedMoveDrag(fromScreen: startScreen)
        let destWinPt = CGPoint(x: 120, y: 120)
        m.follow(late: false, at: destWinPt)
        m.finishDrag(atWindowPoint: destWinPt, timestamp: CACurrentMediaTime() + 0.05)
        let carriedOK = pwView.mini === m && !m.held && m.placed.width > 0 && m.placed.height > 0
        pwView.mini = nil
        m.removeFromSuperview()
        if let prevCorner {
            UserDefaults.standard.set(prevCorner, forKey: "miniCorner")
        } else {
            UserDefaults.standard.removeObject(forKey: "miniCorner")
        }
        if let prevPipFree {
            UserDefaults.standard.set(prevPipFree, forKey: CanvasView.pipFreePosKey)
        } else {
            UserDefaults.standard.removeObject(forKey: CanvasView.pipFreePosKey)
        }
        if let prevMiniFree {
            UserDefaults.standard.set(prevMiniFree, forKey: CanvasView.miniFreePosKey)
        } else {
            UserDefaults.standard.removeObject(forKey: CanvasView.miniFreePosKey)
        }

        // Screenshot guard blocks both mayAttemptBackIn and goIn.
        pwView.shotCornerActive = true
        let backInBlocked = !CanvasView.mayAttemptBackIn(
            at: CGPoint(x: 400, y: 400), now: CACurrentMediaTime(), shotGuardUntil: 0,
            shotKeysHeld: false, pressedButtons: 0, edgeReleaseAt: 0, edgeX: nil, edgeY: nil,
            shotCornerActive: pwView.shotCornerActive)
        pwView.goIn(t, u: 0.5, v: 0.5, click: false, fly: false)
        let goInBlocked = pwView.inside == nil
        pwView.shotCornerActive = false

        pwWin.contentView = nil
        pwWin.close()
        ok(
            "background tab blocks auto-MiniPlayer, tab switch dismisses it, carried drag commits, and screenshot guard blocks re-entry",
            bgTabBlocked && miniShownCropped && tabSwitchDismissed && carriedOK && backInBlocked && goInBlocked)
    }

    // PageFull 4-finger zoom-out exits cleanly behind the cinema curtain without flashing solid(false) or flying with fullscreen size.
    do {
        let (pfWin, pfView, pfTiles) = makeCanvas(theme: "Graphite")
        let t = pfTiles[0]
        let origSize = CGSize(width: 1120, height: 760)
        t.size = CGSize(width: 1808, height: 1135)
        t.staged = true
        pfView.focus = t
        pfView.full = (t.id, origSize)
        pfView.page = (t.id, origSize, false)
        pfView.pageOrigin = .focus(was: origSize)
        pfView.solid(true)
        pfView.cam = pfView.tileView(t)

        pfView.performOverview()
        let curtainArmed =
            pfView.pageExitToOverview && pfView.pageCover?.closing == true && pfView.bg.isHidden
            && pfView.fly == nil

        var didRestore = false
        pfView.pageEnd(t) { didRestore = true }
        let deadline = Date(timeIntervalSinceNow: PageCover.exitBlack + 0.35)
        while !didRestore && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        let allTarget = pfView.allWindows()
        let restoredOverview =
            didRestore && pfView.page == nil && pfView.full == nil && !pfView.pageExitToOverview
            && abs(t.size.width - origSize.width) < 1 && abs(t.size.height - origSize.height) < 1
            && !pfView.bg.isHidden
            && (allTarget.map { pfView.cam.near($0) } ?? pfView.showsVisibleTile(at: pfView.cam))
            && !pfView.cam.near(pfView.tileView(t))

        pfWin.contentView = nil
        pfWin.close()
        ok(
            "PageFull 4-finger zoom-out stays behind curtain without solid flicker and restores Overview atomically",
            curtainArmed && restoredOverview)
    }

    // LaunchPill starts visually quiet for fast startups, reveals on click interaction, and dismisses cleanly.
    do {
        let (lpWin, lpView, _) = makeCanvas(theme: "Graphite")
        let ph = Tile(id: 0, window: nil, size: CGSize(width: 1120, height: 760), origin: .zero)
        ph.expect = 99301
        ph.layer.frame = CGRect(x: 0, y: 0, width: 1120, height: 760)
        lpView.loaders = [ph]
        lpView.setWaking(ph, true)
        lpView.cam = Camera(scale: 1, offset: .zero)
        lpView.startLaunchPill()
        let startsQuiet = lpView.launchPill != nil && (lpView.launchPill?.alphaValue ?? 1) < 0.01
        lpView.prioritizeWakingTile(ph, at: CGPoint(x: 200, y: 200))
        let revealedOnClick = (lpView.launchPill?.alphaValue ?? 0) > 0.01
        lpView.finishWaking(ph, animated: false)
        let completedOK = lpView.launchPill == nil
        lpWin.contentView = nil
        lpWin.close()
        ok(
            "LaunchPill starts visually quiet, reveals on waking tile click, and dismisses when waking finishes",
            startsQuiet && revealedOnClick && completedOK)
    }

    // Magic Fit (fillScreen), allView(), and allWindows() keep top-row tile headers clear of the centered top toolbar
    // across 5 regular tiles and a split tile in the top row.
    do {
        UserDefaults.standard.setVolatileDomain(
            ["theme": "Graphite", "toolbarPlace": "Top"], forName: UserDefaults.argumentDomain)
        let (fitWin, fitView, fitTiles) = makeCanvas(theme: "Graphite")
        fitView.layoutToolbar()
        let extra = fitView.add(
            id: 205, window: nil2(), size: CGSize(width: 1120, height: 760), centre: CGPoint(x: 4800, y: 0),
            appearing: false)
        extra.number = 5
        extra.used = 50
        fitView.fillScreen()
        let barMinY = fitView.toolbar?.frame.minY ?? fitView.bounds.height
        let fitCam = fitView.fly?.to ?? fitView.cam
        let regularClear = fitView.tiles.values.allSatisfy {
            fitCam.toView($0.layer.frame).maxY + CanvasView.header <= barMinY - 8
        }
        let allViewCam = fitView.allView()!
        let allViewClear = fitView.tiles.values.allSatisfy {
            allViewCam.toView($0.layer.frame).maxY + CanvasView.header <= barMinY - 8
        }
        fitView.lookout = fitCam
        let allWinCam = fitView.allWindows()!
        let allWinClear = fitView.tiles.values.allSatisfy {
            allWinCam.toView($0.layer.frame).maxY + CanvasView.header <= barMinY - 8
        }
        fitView.fly = nil
        _ = fitView.makeSplit(fitTiles[1], fitTiles[2], .even, mid: fitTiles[1].layer.position)
        answer(fitView, [fitTiles[1], fitTiles[2]])
        fitView.fillScreen()
        let splitCam = fitView.fly?.to ?? fitView.cam
        let splitClear = fitView.tiles.values.allSatisfy {
            splitCam.toView($0.layer.frame).maxY + CanvasView.header <= barMinY - 8
        }
        fitWin.contentView = nil
        fitWin.close()
        ok(
            "Magic Fit, allView, and allWindows keep top-row tile headers (including split) clear of top toolbar",
            regularClear && allViewClear && allWinClear && splitClear)
    }

    // sneak() lowers the waking veil so crisp preview screenshots are not greyed out while keeping shimmer mounted.
    do {
        let (snWin, snView, _) = makeCanvas(theme: "Graphite")
        let ph = Tile(id: 0, window: nil, size: CGSize(width: 960, height: 640), origin: .zero)
        ph.expect = 99302
        ph.layer.frame = CGRect(x: 0, y: 0, width: 960, height: 640)
        snView.loaders = [ph]
        snView.setWaking(ph, true)
        let img = mockup(0, ph.size)
        snView.sneak(img, over: ph)
        let veilLow = (ph.veil?.opacity ?? 1) < 0.1
        let shimmerKept = ph.shimmer?.superlayer === ph.layer
        snWin.contentView = nil
        snWin.close()
        ok(
            "sneak lowers waking veil opacity below 0.1 while keeping shimmer mounted",
            veilLow && shimmerKept)
    }

    // clearStaleShotGuardOnCanvasClick clears lingering screenshot guard state on real canvas click when keys are up.
    do {
        let (sgWin, sgView, _) = makeCanvas(theme: "Graphite")
        sgView.stageBounds = Area(each: [CGRect(x: 2000, y: 2000, width: 1000, height: 800)])
        sgView.armShotCornerGuard()
        sgView.shotGuardUntil = CACurrentMediaTime() + 1.0
        sgView.shotProbeUntil = CACurrentMediaTime() + 0.8
        sgView.clearStaleShotGuardOnCanvasClick(shotKeysHeld: true)
        let keptWhenHeld =
            sgView.shotCornerActive && sgView.shotCornerTimer != nil && sgView.shotGuardUntil > 0
            && sgView.shotProbeUntil > 0
        sgView.capWas = false
        sgView.clearStaleShotGuardOnCanvasClick(shotKeysHeld: false)
        let clearedWhenUp =
            !sgView.shotCornerActive && sgView.shotCornerTimer == nil && sgView.shotGuardUntil == 0
            && sgView.shotProbeUntil == 0 && sgView.capWas && !shotStarts(false, false, true, sgView.capWas)
        sgWin.contentView = nil
        sgWin.close()
        ok(
            "clearStaleShotGuardOnCanvasClick preserves guard while keys held and clears stale guard on click",
            keptWhenHeld && clearedWhenUp)
    }

    // goIn() promotes an offSpaceSlow 1 fps tile immediately on frame 0 without waiting for deferred updateLOD.
    do {
        let (giWin, giView, giTiles) = makeCanvas(theme: "Graphite")
        let t = giTiles[0]
        t.staged = true
        t.paused = nil
        t.offSpaceSlow = true
        t.lod = LOD(res: 1.0, fps: 1)
        t.wanted = t.lod
        t.testForceActiveStream = true
        giView.stageBounds = Area(each: giView.places)
        giView.cam = giView.tileView(t)
        giView.apply()
        let savedWarp = warpHook
        warpHook = { _ in }
        giView.goIn(t, u: 0.5, v: 0.5, click: false, fly: false)
        warpHook = savedWarp
        let promotedNow = !t.offSpaceSlow && t.wanted == LOD(res: 1.0, fps: giView.effectiveMaxHz) && t.lod == t.wanted
        let promoCheck = CanvasView.shouldDeferLODOnGoIn(
            hasActiveStream: true, paused: nil, lod: LOD(res: 1.0, fps: 10))
        giView.endInside(why: "overview")
        giWin.contentView = nil
        giWin.close()
        ok(
            "goIn promotes offSpaceSlow 1 fps tile to full rate on frame 0 without waiting for deferred updateLOD",
            promotedNow && promoCheck)
    }

    // .shared wakeUp does not move/zoom the camera.
    do {
        let (shWin, shView, shTiles) = makeCanvas(theme: "Graphite")
        let t = shTiles[0]
        t.staged = true
        shView.setPaused(t, .shared)
        shView.cam = Camera(scale: 0.45, offset: CGPoint(x: 120, y: 80))
        shView.apply()
        let before = shView.cam
        shView.wakeUp(t)
        let stayedPut = shView.fly == nil && shView.cam == before
        shWin.contentView = nil
        shWin.close()
        ok("wakeUp(.shared) wakes tile in place without shifting or zooming camera", stayedPut)
    }

    // Zone hit-testing yields to member tile bodies and header strips while keeping the raised zone header clickable.
    do {
        let zDefaults = MemoryDefaults()
        let (zhWin, zhView, zhTiles) = makeCanvas(theme: "Graphite")
        zhView.setZoneStore(CanvasZoneStore(defaults: zDefaults))
        let zt = zhTiles[0]
        zt.layer.frame = CGRect(x: 400, y: 300, width: 900, height: 600)
        zt.strip.isHidden = false
        zt.strip.opacity = 1
        let z = zhView.createZone(named: "Work", colorIndex: 0, around: [zt])
        zhView.cam = Camera(scale: 0.5, offset: CGPoint(x: 100, y: 100))
        zhView.apply()
        let memberMaxY = zt.layer.frame.maxY
        let stripWorldPt = CGPoint(x: zt.layer.frame.minX + 120, y: memberMaxY + 10)
        let stripViewPt = zhView.cam.toView(CGRect(origin: stripWorldPt, size: .zero)).origin
        let bodyWorldPt = CGPoint(x: zt.layer.frame.midX, y: zt.layer.frame.midY)
        let bodyViewPt = zhView.cam.toView(CGRect(origin: bodyWorldPt, size: .zero)).origin
        let dz = z.visualZone(memberMaxY: memberMaxY, camScale: zhView.cam.scale)
        let zhHeader = dz.headerRect(camScale: zhView.cam.scale)
        let headerWorldPt = CGPoint(x: zhHeader.minX + 40, y: zhHeader.midY)
        let headerViewPt = zhView.cam.toView(CGRect(origin: headerWorldPt, size: .zero)).origin
        let stripNotStolen =
            !zhView.handleZoneMouseDown(at: stripViewPt) && zhView.zoneContextMenu(at: stripViewPt) == nil
        let bodyNotStolen = !zhView.handleZoneMouseDown(at: bodyViewPt) && zhView.zoneContextMenu(at: bodyViewPt) == nil
        let headerMenuOK = zhView.zoneContextMenu(at: headerViewPt) != nil
        let headerDragOK = zhView.handleZoneMouseDown(at: headerViewPt)
        _ = zhView.handleZoneMouseUp(at: headerViewPt)
        zhWin.contentView = nil
        zhWin.close()
        ok(
            "CanvasZone hit-testing yields to tile body and strip while keeping raised header interactive at 0.5x",
            stripNotStolen && bodyNotStolen && headerMenuOK && headerDragOK)
    }

    // Trackpad scroll forwarding & global pinch zoom without click.
    do {
        let (spWin, spView, spTiles) = makeCanvas(theme: "Graphite")
        let t = spTiles[0]
        t.staged = true
        t.paused = nil
        spView.stageBounds = Area(each: spView.places)
        spView.cam = Camera(scale: 0.45, offset: CGPoint(x: 100, y: 100))
        spView.apply()
        let beforeScale = spView.cam.scale
        spView.handleMagnify(
            magnification: 0.25, phase: .began, timestamp: CACurrentMediaTime(), at: CGPoint(x: 400, y: 300))
        spView.handleMagnify(
            magnification: 0.1, phase: .changed, timestamp: CACurrentMediaTime() + 0.01, at: CGPoint(x: 400, y: 300))
        spView.handleMagnify(
            magnification: 0, phase: .ended, timestamp: CACurrentMediaTime() + 0.02, at: CGPoint(x: 400, y: 300))
        let zoomedScale = spView.fly?.to.scale ?? spView.steering?.to.scale ?? spView.cam.scale
        let pinchZoomedOK = zoomedScale > beforeScale

        // Verify .mayBegin over locked tile arms scrollWaits so subsequent .changed enters and forwards.
        spView.steering = nil
        spView.fly = nil
        spView.focus = t
        spView.full = (t.id, t.size)
        spView.cam = spView.tileView(t)
        spView.apply()
        spView.hold = .free
        spView.scrollWaits = false
        let fRect = spView.screenRect(t)
        let savedCursor = cursorHook
        let savedWarp = warpHook
        cursorHook = { CGPoint(x: fRect.midX, y: fRect.midY) }
        warpHook = { _ in }
        var mayBeginArmed = false
        var zeroChangedStayedArmed = false
        if let cgMay = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)
        {
            cgMay.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cgMay.setIntegerValueField(.scrollWheelEventScrollPhase, value: 128)
            if let evMay = NSEvent(cgEvent: cgMay) {
                spView.scrollWheel(with: evMay)
                mayBeginArmed = spView.locked === t && spView.scrollWaits && !spView.canvasScroll
            }
        }
        if let cgZero = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)
        {
            cgZero.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cgZero.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
            if let evZero = NSEvent(cgEvent: cgZero) {
                spView.scrollWheel(with: evZero)
                zeroChangedStayedArmed = spView.scrollWaits && !spView.canvasScroll
            }
        }
        var endedClearedForwarding = false
        spView.hold = .inside(t)
        spView.forwardingPageScroll = true
        spView.canvasScroll = false
        if let cgEnd = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)
        {
            cgEnd.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cgEnd.setIntegerValueField(.scrollWheelEventScrollPhase, value: 4)
            if let evEnd = NSEvent(cgEvent: cgEnd) {
                spView.scrollWheel(with: evEnd)
                endedClearedForwarding = !spView.forwardingPageScroll
            }
        }
        cursorHook = savedCursor
        warpHook = savedWarp
        spView.full = nil

        spView.forwardingPageScroll = true
        spView.hold = .inside(t)
        spView.endInside(why: "overview")
        let clearedOnExit = !spView.forwardingPageScroll
        spWin.contentView = nil
        spWin.close()
        ok(
            "handleMagnify zooms Overview canvas about pointer, .mayBegin/zero-delta .changed arm scrollWaits, .ended clears forwardingPageScroll, and endInside resets it",
            pinchZoomedOK && mayBeginArmed && zeroChangedStayedArmed && endedClearedForwarding && clearedOnExit)
    }

    // Consistent close (×) buttons across popovers, panels, and crop overlay.
    do {
        let (cbWin, cbView, cbTiles) = makeCanvas(theme: "Graphite")
        let t = cbTiles[0]
        t.staged = true
        t.paused = nil

        // TabDrawerPopover
        let prevTD = CanvasView.testTabDrawerProvider
        CanvasView.testTabDrawerProvider = { _ in
            [
                BrowserTab(
                    id: "cb:1", windowID: t.id, index: 0, title: "Docs", url: "https://example.com",
                    active: true, audible: false)
            ]
        }
        cbView.openTabDrawer(for: t)
        let td = cbView.tabDrawerPopover
        let tdLayoutOK =
            td.map {
                $0.bounds.contains($0.closeBtn.frame)
                    && !$0.closeBtn.frame.intersects($0.closeDupesBtn.frame)
                    && ($0.sleepIdleBtn.isHidden || !$0.closeBtn.frame.intersects($0.sleepIdleBtn.frame))
            } ?? false
        td?.closeBtn.performClick(nil)
        let tdClosedOK = !cbView.isTabDrawerOpen
        CanvasView.testTabDrawerProvider = prevTD

        // NewWindowPopoverView
        cbView.askNewWindow(at: CGPoint(x: 400, y: 400))
        let nw = cbView.newWindowPopover
        let nwBoundsOK = nw.map { $0.bounds.contains($0.closeBtn.frame) } ?? false
        nw?.closeBtn.performClick(nil)
        let nwClosedOK = cbView.newWindowPopover == nil

        // ScenesPanel
        let scURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "scenes-cb-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: scURL) }
        let scStore = SceneStore(url: scURL)
        cbView.openScenes(scStore)
        let sp = cbView.scenesPanel
        let spLayoutOK =
            sp.map {
                $0.content.bounds.contains($0.closeBtn.frame)
                    && !$0.closeBtn.frame.intersects($0.saveBtn.frame)
                    && !$0.closeBtn.frame.intersects($0.parkBtn.frame)
            } ?? false
        sp?.closeBtn.performClick(nil)
        let spClosedOK = cbView.modal == nil

        // Switcher
        cbView.openSwitcher()
        let sw = cbView.switcher
        let swLayoutOK =
            sw.map {
                $0.panel.bounds.contains($0.closeBtn.frame)
                    && !$0.closeBtn.frame.intersects($0.previewWrap.frame)
            } ?? false
        sw?.closeBtn.performClick(nil)
        let swClosedOK = cbView.modal == nil

        // CutoutCropOverlay
        let crop = CutoutCropOverlay(
            frame: NSRect(x: 0, y: 0, width: 1200, height: 800),
            tileID: t.id,
            targetRect: NSRect(x: 100, y: 100, width: 600, height: 400))
        var cropCancelled = false
        crop.onCancel = { cropCancelled = true }
        let cropBoundsOK = crop.bounds.contains(crop.closeBtn.frame)
        crop.closeBtn.performClick(nil)

        cbWin.contentView = nil
        cbWin.close()
        ok(
            "TabDrawer, NewWindowPopover, ScenesPanel, Switcher, and CutoutCropOverlay expose non-overlapping close buttons that dismiss cleanly",
            tdLayoutOK && tdClosedOK && nwBoundsOK && nwClosedOK && spLayoutOK && spClosedOK
                && swLayoutOK && swClosedOK && cropBoundsOK && cropCancelled)
    }

    // Involuntary "off the stage" and "no stage" exits keep away === t while alive, and clear to .free when closing.
    do {
        let (flWin, flView, flTiles) = makeCanvas(theme: "Graphite")
        let t = flTiles[0]
        t.staged = true
        t.paused = nil
        let savedWarp = warpHook
        warpHook = { _ in }
        lastWarp = 0
        flView.stageBounds = Area(each: flView.places)

        // "off the stage" with alive tile -> away === t
        flView.hold = .inside(t)
        seenAt = CGPoint(x: 200, y: 200)
        flView.testPointerEvent(type: .mouseMoved, preReadStage: CGPoint(x: 200, y: 200))
        let offStageKept = flView.inside == nil && flView.away === t

        // "no stage" with alive tile -> away === t
        flView.hold = .inside(t)
        flView.stageBounds = Area(each: [])
        flView.testPointerEvent(type: .mouseMoved, preReadStage: CGPoint(x: 200, y: 200))
        let noStageKept = flView.inside == nil && flView.away === t

        // "no stage" with closing tile -> free
        t.closing = true
        flView.hold = .inside(t)
        flView.testPointerEvent(type: .mouseMoved, preReadStage: CGPoint(x: 200, y: 200))
        let closingCleared = flView.hold == .free

        warpHook = savedWarp
        flWin.contentView = nil
        flWin.close()
        ok(
            "involuntary off-the-stage and no-stage exits preserve away === t for live tiles and clear closing tiles to free",
            offStageKept && noStageKept && closingCleared)
    }

    // Progressive off-Space scan ranges advance past 5,000 up to 150,000 and seeded AX handles survive pruning
    // for alive IDs while closed IDs are dropped cleanly.
    do {
        let s0 = nextOtherDesktopScanRange(cursor: 0)
        let s1 = nextOtherDesktopScanRange(cursor: s0.nextCursor)
        let s2 = nextOtherDesktopScanRange(cursor: s1.nextCursor)
        let s3 = nextOtherDesktopScanRange(cursor: s2.nextCursor)
        let s4 = nextOtherDesktopScanRange(cursor: s3.nextCursor)
        let s5 = nextOtherDesktopScanRange(cursor: s4.nextCursor)
        let sEnd = nextOtherDesktopScanRange(cursor: s5.nextCursor)
        let rangesOK =
            s0.range == 0..<5_000 && !s0.exhausted
            && s1.range == 5_000..<15_000 && !s1.exhausted
            && s2.range == 15_000..<35_000 && !s2.exhausted
            && s3.range == 35_000..<65_000 && !s3.exhausted
            && s4.range == 65_000..<105_000 && !s4.exhausted
            && s5.range == 105_000..<150_000 && s5.exhausted
            && sEnd.range.isEmpty && sEnd.exhausted

        let fakeAppEl = AXUIElementCreateApplication(getpid())
        let fakeID1: CGWindowID = 999_901
        let fakeID2: CGWindowID = 999_902
        seedOtherDesktopWindows([fakeID1: fakeAppEl, fakeID2: fakeAppEl])
        let hitBefore = cachedOtherDesktopWindows(for: [fakeID1, fakeID2])
        pruneOtherDesktopWindows(keeping: [fakeID1])
        let hitAfter = cachedOtherDesktopWindows(for: [fakeID1, fakeID2])
        pruneOtherDesktopWindows(keeping: [])
        let hitCleared = cachedOtherDesktopWindows(for: [fakeID1, fakeID2])
        ok(
            "progressive off-Space AX scan advances past 5,000 to 150,000 and preserves seeded handles until closed",
            rangesOK && hitBefore.count == 2 && hitAfter.count == 1 && hitAfter[fakeID1] != nil
                && hitAfter[fakeID2] == nil && hitCleared.isEmpty)
    }

    // isForeignClickBlocker ignores WindowManager, Window Server, Dock, and tiny same-owner helpers while still
    // blocking real foreign windows, larger same-owner bubbles when allowedPID is nil, and layer-101 menus.
    do {
        let pt = CGPoint(x: 200, y: 200)
        let box = CGRect(x: 100, y: 100, width: 400, height: 300)
        let smallBox = CGRect(x: 180, y: 180, width: 80, height: 24)
        let bubbleBox = CGRect(x: 120, y: 120, width: 280, height: 120)
        let ignoresWM = !isForeignClickBlocker(
            ownerName: "WindowManager", ownerPID: 500, selfPID: 10, allowedPID: 20, tileOwnerPID: 20,
            layer: 19, alpha: 1, frame: box, at: pt, cursorLayer: 2000)
        let ignoresWS = !isForeignClickBlocker(
            ownerName: "Window Server", ownerPID: 501, selfPID: 10, allowedPID: 20, tileOwnerPID: 20,
            layer: 14, alpha: 1, frame: box, at: pt, cursorLayer: 2000)
        let ignoresDock = !isForeignClickBlocker(
            ownerName: "Dock", ownerPID: 502, selfPID: 10, allowedPID: 20, tileOwnerPID: 20,
            layer: 20, alpha: 1, frame: box, at: pt, cursorLayer: 2000)
        let ignoresTinyHelper = !isForeignClickBlocker(
            ownerName: "Google Chrome", ownerPID: 20, selfPID: 10, allowedPID: nil, tileOwnerPID: 20,
            layer: 0, alpha: 1, frame: smallBox, at: pt, cursorLayer: 2000)
        let blocksForeign = isForeignClickBlocker(
            ownerName: "Other App", ownerPID: 600, selfPID: 10, allowedPID: 20, tileOwnerPID: 20,
            layer: 0, alpha: 1, frame: box, at: pt, cursorLayer: 2000)
        let blocksBubbleWhenUnallowed = isForeignClickBlocker(
            ownerName: "Google Chrome", ownerPID: 20, selfPID: 10, allowedPID: nil, tileOwnerPID: 20,
            layer: 0, alpha: 1, frame: bubbleBox, at: pt, cursorLayer: 2000)
        let blocksMenuWhenUnallowed = isForeignClickBlocker(
            ownerName: "Google Chrome", ownerPID: 20, selfPID: 10, allowedPID: nil, tileOwnerPID: 20,
            layer: 101, alpha: 1, frame: smallBox, at: pt, cursorLayer: 2000)
        ok(
            "isForeignClickBlocker ignores shell overlays and tiny same-owner helpers while blocking real overlays",
            ignoresWM && ignoresWS && ignoresDock && ignoresTinyHelper
                && blocksForeign && blocksBubbleWhenUnallowed && blocksMenuWhenUnallowed)
    }

    // Near-Full decorative margin click guard keeps focus on accidental 2-12 pt gutter clicks while releasing
    // outside the margin, in Overview, on the tile itself, or when clicking another tile.
    do {
        let tileViewRect = CGRect(x: 12, y: 12, width: 1704, height: 1041)
        let leftGutter = CGPoint(x: 2, y: 500)
        let rightGutter = CGPoint(x: 1726, y: 500)
        let farOutside = CGPoint(x: -50, y: 500)
        let insideTile = CGPoint(x: 500, y: 500)
        let marginOK =
            CanvasView.shouldKeepNearFullFocusOnMarginClick(
                isNearFull: true, tileViewRect: tileViewRect, clickViewPoint: leftGutter, onOtherTile: false)
            && CanvasView.shouldKeepNearFullFocusOnMarginClick(
                isNearFull: true, tileViewRect: tileViewRect, clickViewPoint: rightGutter, onOtherTile: false)
            && !CanvasView.shouldKeepNearFullFocusOnMarginClick(
                isNearFull: true, tileViewRect: tileViewRect, clickViewPoint: farOutside, onOtherTile: false)
            && !CanvasView.shouldKeepNearFullFocusOnMarginClick(
                isNearFull: false, tileViewRect: tileViewRect, clickViewPoint: leftGutter, onOtherTile: false)
            && !CanvasView.shouldKeepNearFullFocusOnMarginClick(
                isNearFull: true, tileViewRect: tileViewRect, clickViewPoint: insideTile, onOtherTile: false)
            && !CanvasView.shouldKeepNearFullFocusOnMarginClick(
                isNearFull: true, tileViewRect: tileViewRect, clickViewPoint: leftGutter, onOtherTile: true)

        let lidConfirmOK =
            !shouldConfirmHighAngleLidFall(seen: 103, nowAngle: 103)
            && !shouldConfirmHighAngleLidFall(seen: 91, nowAngle: 91)
            && !shouldConfirmHighAngleLidFall(seen: 85, nowAngle: 86)
            && shouldConfirmHighAngleLidFall(seen: 107, nowAngle: 95)
            && shouldConfirmHighAngleLidFall(seen: 91, nowAngle: 89)
            && shouldConfirmHighAngleLidFall(seen: 85, nowAngle: 84)
            && shouldConfirmHighAngleLidFall(seen: 70, nowAngle: 70)
        ok(
            "Near-Full margin click keeps focus and high-angle lid-fall confirmation rejects stopped screen tilts",
            marginOK && lidConfirmOK)
    }

    // Screenshot backdrop, clickOutside hold.didSet preservation, Escape guard reset, paired madeClick, and external drop.
    do {
        let (sdWin, sdView, sdTiles) = makeCanvas(theme: "Graphite")
        let t = sdTiles[0]
        t.staged = true
        t.paused = nil
        sdView.stageBounds = Area(each: sdView.places)

        // 1. hold.didSet must NOT clobber capWas/capBaselinePending when already outside a tile (.away -> .free).
        sdView.hold = .away(t, nil)
        sdView.clearStaleShotGuardOnCanvasClick(shotKeysHeld: false)
        sdView.hold = holdStep(sdView.hold, .clickOutside)
        let keptAcrossOutsideClick = sdView.capWas && sdView.capBaselinePending

        // Actual exit from inside DOES clear capWas, capSeenIDs, capBaselinePending, and dropping.
        sdView.hold = holdStep(sdView.hold, .enter(t))
        sdView.capSeenIDs = [777]
        sdView.capBaselinePending = true
        sdView.dropping = true
        sdView.hold = holdStep(sdView.hold, .end)
        let clearedOnRealExit =
            !sdView.capWas && sdView.capSeenIDs.isEmpty && !sdView.capBaselinePending && !sdView.dropping

        // 2. clearShotGuardOnEscape clears active guard when keys are up and leaves it alone while keys are held.
        sdView.armShotCornerGuard()
        sdView.shotGuardUntil = CACurrentMediaTime() + 1.0
        let escHeldIgnored = !sdView.clearShotGuardOnEscape(shotKeysHeld: true) && sdView.shotCornerActive
        let escUpCleared =
            sdView.clearShotGuardOnEscape(shotKeysHeld: false)
            && !sdView.shotCornerActive && sdView.shotCornerTimer == nil && sdView.shotGuardUntil == 0
        let escSecondFalse = !sdView.clearShotGuardOnEscape(shotKeysHeld: false)

        // 3. madeClick always delivers paired .leftMouseUp even when `still()` turns false after .leftMouseDown,
        //    and skips .leftMouseUp when .leftMouseDown was never posted.
        var postedPaired: [CGEventType] = []
        var stillPaired = true
        sdView.madeClick(
            at: CGPoint(x: 2500, y: 2400),
            delays: [0, 0.01, 0.03],
            post: { type, _ in
                postedPaired.append(type)
                if type == .leftMouseDown { stillPaired = false }
            }
        ) { stillPaired }
        var postedAborted: [CGEventType] = []
        var stillAborted = true
        sdView.madeClick(
            at: CGPoint(x: 2500, y: 2400),
            delays: [0, 0.01, 0.03],
            post: { type, _ in
                postedAborted.append(type)
                if type == .mouseMoved { stillAborted = false }
            }
        ) { stillAborted }
        let waitEnd = Date().addingTimeInterval(0.5)
        while postedPaired.count < 3 && Date() < waitEnd {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        // Give any regressed orphan mouse-up on `postedAborted` time to fire before checking.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let madeClickPairedOK =
            postedPaired == [.mouseMoved, .leftMouseDown, .leftMouseUp] && postedAborted == [.mouseMoved]

        // 4. fadeBars keeps toolbar hidden when exiting a tile for a screenshot and restores when guard clears,
        // while keeping already-visible canvas chrome visible when arming screenshot guard outside a tile.
        let bar = sdView.toolbar
        sdView.shotSuppressesBars = false
        sdView.armShotCornerGuard()
        sdView.shotGuardUntil = CACurrentMediaTime() + 1.0
        sdView.fadeBars()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        let barKeptOnCanvasShot = bar != nil && (bar?.alphaValue ?? 0) > 0.95
        sdView.shotSuppressesBars = true
        sdView.fadeBars()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        let barHiddenDuringShot = barKeptOnCanvasShot && bar != nil && (bar?.alphaValue ?? 1) < 0.05
        sdView.clearStaleShotGuardOnCanvasClick(shotKeysHeld: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        let barRestoredAfterShot = bar != nil && (bar?.alphaValue ?? 0) > 0.95

        // 5. externalDraggedTypes covers file promises, pdf, html, rtf, and public.image/data for macOS drags.
        sdView.registerForDraggedTypes(CanvasView.externalDraggedTypes)
        let registered = Set(sdView.registeredDraggedTypes)
        let dragTypesOK =
            registered.contains(.fileURL) && registered.contains(.pdf) && registered.contains(.html)
            && registered.contains(.rtf) && registered.contains(NSPasteboard.PasteboardType("public.image"))
            && registered.contains(NSPasteboard.PasteboardType("public.jpeg"))
            && registered.contains(NSPasteboard.PasteboardType("public.heic"))
            && registered.contains(NSPasteboard.PasteboardType("public.data"))
            && NSFilePromiseReceiver.readableDraggedTypes.allSatisfy {
                registered.contains(NSPasteboard.PasteboardType($0))
            }

        // 6. External drop enables wide+foreign immediately and settles cleanly on leftMouseUp without header grab.
        let savedWarp = warpHook
        warpHook = { _ in }
        sdView.cam = sdView.tileView(t)
        sdView.apply()
        sdView.goIn(t, u: 0.5, v: 0.5, click: false, fly: false)
        sdView.dropping = true
        sdView.wideTill = CACurrentMediaTime() + 1.0
        sdView.setWide(t, true, ["drag"], foreign: true)
        let dropWideActive =
            sdView.inside === t && sdView.dropping && t.wide && t.foreign
            && !Tile.shouldUseAloneFilter(hasOwner: true, wide: t.wide, foreign: t.foreign)
        let stageCenter = sdView.place(t).map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: 2400, y: 2400)
        sdView.testPointerEvent(type: .leftMouseUp, mine: true, preReadStage: stageCenter)
        let dropEndedCleanly =
            !sdView.dropping && sdView.wideTill <= CACurrentMediaTime() + 0.26 && sdView.grab == nil
        sdView.endInside(why: "overview")

        // 7. Edge-pin clears immediately once pointer moves > 6 pt inward away from the released physical edge.
        sdView.edgeReleaseAt = CACurrentMediaTime()
        sdView.edgeReleaseX = nil
        sdView.edgeReleaseY = 1116
        sdView.testPointerEvent(type: .mouseMoved, mine: true, preReadStage: CGPoint(x: 420, y: 1115))
        let edgePinKeptNear = sdView.edgeReleaseY == 1116
        sdView.testPointerEvent(type: .mouseMoved, mine: true, preReadStage: CGPoint(x: 420, y: 1090))
        let edgePinClearedInward = sdView.edgeReleaseY == nil && sdView.edgeReleaseAt == 0
        warpHook = savedWarp

        sdWin.contentView = nil
        sdWin.close()
        ok(
            "hold.didSet preserves clickOutside capWas/capBaselinePending and clears on real tile exit",
            keptAcrossOutsideClick && clearedOnRealExit)
        ok(
            "clearShotGuardOnEscape clears active guard on Escape when keys are up and ignores held keys",
            escHeldIgnored && escUpCleared && escSecondFalse)
        ok(
            "madeClick always pairs leftMouseUp after leftMouseDown even when still turns false and skips orphan up",
            madeClickPairedOK)
        ok(
            "fadeBars suppresses toolbar reveal during screenshot guard and restores once cleared",
            barHiddenDuringShot && barRestoredAfterShot)
        ok(
            "registeredDraggedTypes covers file promises, documents, and image/data UTIs for external drops",
            dragTypesOK)
        ok(
            "external drop enables wide+foreign live preview and settles cleanly on leftMouseUp without header grab",
            dropWideActive && dropEndedCleanly)
        ok(
            "edge-pin stays active within 3 pt of released edge and clears immediately once moved inward",
            edgePinKeptNear && edgePinClearedInward)
    }

    // Tear-off settlement classification, pendingTearOff pruning grace window, and non-colliding slot selection.
    do {
        let stdFrame = CGRect(x: 4100, y: 100, width: 1200, height: 800)
        let tinyFrame = CGRect(x: 4100, y: 100, width: 220, height: 140)
        let popupFrame = CGRect(x: 4100, y: 100, width: 500, height: 650)
        let screenPopupFrame = CGRect(x: 200, y: 200, width: 500, height: 650)

        let merged = CanvasView.classifyTearOffSettlement(
            windowAlive: false, role: nil, subrole: nil, isModal: false, isFullScreen: false, layer: 0,
            frame: .zero, axTitle: nil, cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false,
            onHiddenStage: false, attempt: 0)
        let retryEmptyAt4 = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
            isModal: false, isFullScreen: false, layer: 0, frame: stdFrame, axTitle: "", cgTitle: nil,
            documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true, attempt: 4)
        let retryEmptyAt15 = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
            isModal: false, isFullScreen: false, layer: 0, frame: stdFrame, axTitle: "", cgTitle: "",
            documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true, attempt: 15)
        let retryTinyFrame = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
            isModal: false, isFullScreen: false, layer: 0, frame: tinyFrame, axTitle: "Example - Google Chrome",
            cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true, attempt: 3)
        let retryNilSubrole = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: nil,
            isModal: false, isFullScreen: false, layer: 0, frame: stdFrame, axTitle: "Example - Google Chrome",
            cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true, attempt: 2)
        let retryUnknownSubrole = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: "AXUnknown",
            isModal: false, isFullScreen: false, layer: 0, frame: stdFrame, axTitle: "Example - Google Chrome",
            cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true, attempt: 2)
        let rescueUnknownSubroleExhausted = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: "AXUnknown",
            isModal: false, isFullScreen: false, layer: 0, frame: stdFrame, axTitle: "Example - Google Chrome",
            cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true,
            attempt: CanvasView.tearOffMaxAttempts)
        let adoptFromCGName = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
            isModal: false, isFullScreen: false, layer: 0, frame: stdFrame, axTitle: "",
            cgTitle: "Example - Google Chrome", documentURL: nil, bundleID: chromeID, isWebApp: false,
            onHiddenStage: true, attempt: 0)
        let adoptCGOverUnsuffixedAX = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
            isModal: false, isFullScreen: false, layer: 0, frame: stdFrame, axTitle: "Example",
            cgTitle: "Example - Google Chrome", documentURL: nil, bundleID: chromeID, isWebApp: false,
            onHiddenStage: true, attempt: 0)
        let deferAfterRetries = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
            isModal: false, isFullScreen: false, layer: 0, frame: stdFrame, axTitle: "", cgTitle: nil,
            documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true,
            attempt: CanvasView.tearOffMaxAttempts)
        let rescuePopupOnStage = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
            isModal: false, isFullScreen: false, layer: 0, frame: popupFrame,
            axTitle: "Sign in - Google Accounts", cgTitle: nil, documentURL: "https://accounts.google.com/o/oauth2",
            bundleID: chromeID, isWebApp: false, onHiddenStage: true, attempt: 0)
        let leavePopupOnScreen = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
            isModal: false, isFullScreen: false, layer: 0, frame: screenPopupFrame,
            axTitle: "Sign in - Google Accounts", cgTitle: nil, documentURL: "https://accounts.google.com/o/oauth2",
            bundleID: chromeID, isWebApp: false, onHiddenStage: false, attempt: 0)
        let rescueTinyExhausted = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
            isModal: false, isFullScreen: false, layer: 0, frame: tinyFrame, axTitle: "Bubble", cgTitle: nil,
            documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true,
            attempt: CanvasView.tearOffMaxAttempts)
        let leaveHoverCardOnStage = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: "AXUnknown",
            isModal: false, isFullScreen: false, layer: 0,
            frame: CGRect(x: 4100, y: 100, width: 270, height: 100), axTitle: "", cgTitle: nil,
            documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true,
            attempt: CanvasView.tearOffMaxAttempts)
        let leaveTitledBubbleOnStage = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: "AXUnknown",
            isModal: false, isFullScreen: false, layer: 0,
            frame: CGRect(x: 4100, y: 100, width: 448, height: 144), axTitle: "Site Info", cgTitle: nil,
            documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true,
            attempt: CanvasView.tearOffMaxAttempts)
        let leaveProfileSwitcherAttempt0 = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: "AXUnknown",
            isModal: false, isFullScreen: false, layer: 0,
            frame: CGRect(x: 4100, y: 100, width: 328, height: 541), axTitle: "Profile", cgTitle: nil,
            documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true, attempt: 0)
        let leaveExtensionsAttempt0 = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: "AXUnknown",
            isModal: false, isFullScreen: false, layer: 0,
            frame: CGRect(x: 4100, y: 100, width: 448, height: 618), axTitle: "", cgTitle: nil,
            documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true, attempt: 0)
        let leaveWideExtPopupAttempt0 = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: "AXUnknown",
            isModal: false, isFullScreen: false, layer: 0,
            frame: CGRect(x: 4100, y: 100, width: 640, height: 600), axTitle: "", cgTitle: nil,
            documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: true, attempt: 0)
        let leavePip = CanvasView.classifyTearOffSettlement(
            windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
            isModal: false, isFullScreen: false, layer: 3, frame: popupFrame, axTitle: "Picture in Picture",
            cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false, onHiddenStage: false, attempt: 0)

        let deferReasonOK: Bool = {
            if case .deferToRefresh(let reason) = deferAfterRetries {
                return reason.contains("role=AXWindow") && reason.contains("subrole=AXStandardWindow")
                    && reason.contains("layer=0") && reason.contains("size=1200x800")
                    && reason.contains("emptyTitle=true") && reason.contains("excluded=false")
            }
            return false
        }()
        let rescuePopupOK: Bool = {
            if case .rescueToScreen(let reason) = rescuePopupOnStage {
                return reason.contains("excluded=true") && reason.contains("size=500x650")
            }
            return false
        }()
        let leavePopupOK: Bool = {
            if case .leaveOnScreen(let reason, let excluded) = leavePopupOnScreen {
                return excluded && reason.contains("excluded=true")
            }
            return false
        }()
        let rescueTinyOK: Bool = {
            if case .rescueToScreen = rescueTinyExhausted { return true }
            return false
        }()
        let leaveHoverCardOK: Bool = {
            if case .leaveOnScreen(_, let excluded) = leaveHoverCardOnStage { return excluded }
            return false
        }()
        let leaveTitledBubbleOK: Bool = {
            if case .leaveOnScreen(_, let excluded) = leaveTitledBubbleOnStage { return excluded }
            return false
        }()
        let leaveToolbarBubblesOK: Bool = {
            let results = [leaveProfileSwitcherAttempt0, leaveExtensionsAttempt0, leaveWideExtPopupAttempt0]
            return results.allSatisfy {
                if case .leaveOnScreen(_, let excluded) = $0 { return excluded }
                return false
            }
        }()
        let leavePipOK = leavePip == .adoptFloatingPip
        let rescueUnknownSubroleOK: Bool = {
            if case .rescueToScreen(let reason) = rescueUnknownSubroleExhausted {
                return reason.contains("subrole=AXUnknown")
            }
            return false
        }()
        let settleOK =
            merged == .mergedBack && retryEmptyAt4 == .retry && retryEmptyAt15 == .retry
            && retryTinyFrame == .retry && retryNilSubrole == .retry && retryUnknownSubrole == .retry
            && rescueUnknownSubroleOK && adoptFromCGName == .adopt(title: "Example - Google Chrome")
            && adoptCGOverUnsuffixedAX == .adopt(title: "Example - Google Chrome")
            && deferReasonOK && rescuePopupOK && leavePopupOK && rescueTinyOK && leaveHoverCardOK
            && leaveTitledBubbleOK && leaveToolbarBubblesOK && leavePipOK

        let pruneOK =
            CanvasView.shouldKeepPendingTearOff(
                inWindowList: true, settling: false, startedAt: 10, refreshStart: 15, now: 16)
            && CanvasView.shouldKeepPendingTearOff(
                inWindowList: false, settling: true, startedAt: 10, refreshStart: 15, now: 16)
            && CanvasView.shouldKeepPendingTearOff(
                inWindowList: false, settling: false, startedAt: 14.5, refreshStart: 15, now: 16)
            && CanvasView.shouldKeepPendingTearOff(
                inWindowList: false, settling: false, startedAt: 15.2, refreshStart: 15, now: 18)
            && !CanvasView.shouldKeepPendingTearOff(
                inWindowList: false, settling: false, startedAt: 10, refreshStart: 15, now: 16)

        let pickAvoidsFocus =
            CanvasView.pickSlot(placeCount: 4, occupiedSlots: [0, 1, 2, 3], preferredAvoid: [0]) == 1
        let pickAvoidsSourceEvenWhenLighter =
            CanvasView.pickSlot(placeCount: 4, occupiedSlots: [0, 1, 1, 2, 2, 3, 3], preferredAvoid: [0]) == 1
        let pickRespectsReservedAndAvoid =
            CanvasView.pickSlot(
                placeCount: 4, occupiedSlots: [0, 1, 2], reservedSlots: [1], preferredAvoid: [0]) == 3
        let pickPrimaryFallback =
            CanvasView.pickSlot(placeCount: 2, occupiedSlots: [0, 1], preferredAvoid: [0, 1]) == 1
        let pickSinglePlace =
            CanvasView.pickSlot(placeCount: 1, occupiedSlots: [0], preferredAvoid: [0]) == 0

        let (tsWin, tsView, tsTiles) = makeCanvas(theme: "Graphite")
        tsView.places = (0..<4).map { CGRect(x: 4000 + $0 * 1400, y: 0, width: 1400, height: 900) }
        for (idx, tile) in tsTiles.prefix(4).enumerated() { tile.slot = idx }
        tsView.focus = tsTiles[0]
        let viewSlotAvoidOK =
            tsView.freeSlot() == 0
            && tsView.freeSlot(avoiding: [tsTiles[0], tsView.focus].compactMap { $0 }) == 1
        tsWin.contentView = nil
        tsWin.close()

        ok(
            "tear-off settlement classifies retries/CG title fallback/defer/rescue, keeps pending entries across refresh misses, and avoids source slot",
            settleOK && pruneOK && pickAvoidsFocus && pickAvoidsSourceEvenWhenLighter
                && pickRespectsReservedAndAvoid && pickPrimaryFallback && pickSinglePlace && viewSlotAvoidOK)
    }

    // Lock -> Lid-Close -> Unlock recovery preserves lidFront across loginwindow and follow-up sleep notices,
    // gates Space return on user stillness since unlock, and clears pre-lock state on clamshell/unlock/untuck.
    do {
        let captureOK =
            CanvasView.shouldCaptureFrontBeforeLock(
                onActiveSpace: true, appActive: true, familyFront: false,
                frontIsLoginWindow: false, lastNonLoginFrontWasOurs: false)
            && CanvasView.shouldCaptureFrontBeforeLock(
                onActiveSpace: true, appActive: false, familyFront: true,
                frontIsLoginWindow: false, lastNonLoginFrontWasOurs: false)
            && CanvasView.shouldCaptureFrontBeforeLock(
                onActiveSpace: true, appActive: false, familyFront: false,
                frontIsLoginWindow: true, lastNonLoginFrontWasOurs: true)
            && !CanvasView.shouldCaptureFrontBeforeLock(
                onActiveSpace: true, appActive: false, familyFront: false,
                frontIsLoginWindow: true, lastNonLoginFrontWasOurs: false)
            && !CanvasView.shouldCaptureFrontBeforeLock(
                onActiveSpace: true, appActive: false, familyFront: false,
                frontIsLoginWindow: false, lastNonLoginFrontWasOurs: true)
            && !CanvasView.shouldCaptureFrontBeforeLock(
                onActiveSpace: false, appActive: true, familyFront: true,
                frontIsLoginWindow: true, lastNonLoginFrontWasOurs: true)

        let resolveOK =
            CanvasView.resolveLidFront(
                onActiveSpace: true, appActive: false, familyFront: false,
                wasFrontBeforeLock: true, isLockedOrAsleep: true)
            && !CanvasView.resolveLidFront(
                onActiveSpace: true, appActive: true, familyFront: true,
                wasFrontBeforeLock: false, isLockedOrAsleep: true)
            && !CanvasView.resolveLidFront(
                onActiveSpace: true, appActive: false, familyFront: false,
                wasFrontBeforeLock: true, isLockedOrAsleep: false)
            && CanvasView.resolveLidFront(
                onActiveSpace: true, appActive: false, familyFront: true,
                wasFrontBeforeLock: false, isLockedOrAsleep: false)
            && !CanvasView.resolveLidFront(
                onActiveSpace: false, appActive: true, familyFront: true,
                wasFrontBeforeLock: true, isLockedOrAsleep: false)

        let returnOK =
            CanvasView.shouldReturnAfterLidUnlock(
                lidFront: true, onActiveSpace: false, lockedOrAsleep: false,
                fingersAt: 95, lastClickAt: 96, unlockAt: 100,
                now: 102, maxAge: 10, handsOffSinceUnlock: true, isModalOpen: false)
            && !CanvasView.shouldReturnAfterLidUnlock(
                lidFront: false, onActiveSpace: false, lockedOrAsleep: false,
                fingersAt: 95, lastClickAt: 96, unlockAt: 100,
                handsOffSinceUnlock: true, isModalOpen: false)
            && !CanvasView.shouldReturnAfterLidUnlock(
                lidFront: true, onActiveSpace: true, lockedOrAsleep: false,
                fingersAt: 95, lastClickAt: 96, unlockAt: 100,
                handsOffSinceUnlock: true, isModalOpen: false)
            && !CanvasView.shouldReturnAfterLidUnlock(
                lidFront: true, onActiveSpace: false, lockedOrAsleep: true,
                fingersAt: 95, lastClickAt: 96, unlockAt: 100,
                handsOffSinceUnlock: true, isModalOpen: false)
            && !CanvasView.shouldReturnAfterLidUnlock(
                lidFront: true, onActiveSpace: false, lockedOrAsleep: false,
                fingersAt: 100.5, lastClickAt: 96, unlockAt: 100,
                handsOffSinceUnlock: true, isModalOpen: false)
            && !CanvasView.shouldReturnAfterLidUnlock(
                lidFront: true, onActiveSpace: false, lockedOrAsleep: false,
                fingersAt: 95, lastClickAt: 100.5, unlockAt: 100,
                handsOffSinceUnlock: true, isModalOpen: false)
            && !CanvasView.shouldReturnAfterLidUnlock(
                lidFront: true, onActiveSpace: false, lockedOrAsleep: false,
                fingersAt: 95, lastClickAt: 96, unlockAt: 100,
                handsOffSinceUnlock: false, isModalOpen: false)
            && !CanvasView.shouldReturnAfterLidUnlock(
                lidFront: true, onActiveSpace: false, lockedOrAsleep: false,
                fingersAt: 95, lastClickAt: 96, unlockAt: 100,
                now: 112, maxAge: 10, handsOffSinceUnlock: true, isModalOpen: false)
            && !CanvasView.shouldReturnAfterLidUnlock(
                lidFront: true, onActiveSpace: false, lockedOrAsleep: false,
                fingersAt: 95, lastClickAt: 96, unlockAt: 100,
                handsOffSinceUnlock: true, isModalOpen: true)
            && !CanvasView.shouldReturnAfterLidUnlock(
                lidFront: true, onActiveSpace: false, lockedOrAsleep: false,
                fingersAt: 0, lastClickAt: 0, unlockAt: 0,
                handsOffSinceUnlock: true, isModalOpen: false)

        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        v.wasFrontBeforeLock = true
        v.lockedAt = 100
        v.isScreenLocked = true
        v.captureFrontBeforeLock(now: 105)
        let lockedPreserved = v.wasFrontBeforeLock && v.lockedAt == 100
        v.isScreenLocked = false
        v.systemAsleep = true
        v.captureFrontBeforeLock(now: 106)
        let sleepPreserved = v.wasFrontBeforeLock && v.lockedAt == 100
        v.systemAsleep = false
        v.lidFront = true
        v.lidRests = false
        v.tucked = []
        v.lidRest(shut: true, outside: true, locked: false)
        let clamshellCleared = !v.wasFrontBeforeLock && v.lockedAt == 0 && !v.lidFront
        v.lidRests = false
        v.wasFrontBeforeLock = true
        v.lockedAt = 200
        v.lidFront = true
        v.picturesKept = false
        v.tucked = []
        v.lidAway = false
        v.unlocked()
        let unlockCleared = !v.wasFrontBeforeLock && v.lockedAt == 0 && !v.lidFront
        v.wasFrontBeforeLock = true
        v.lockedAt = 300
        v.lidFront = true
        v.tucked = []
        v.untuck()
        let untuckCleared = !v.wasFrontBeforeLock && v.lockedAt == 0 && !v.lidFront
        // Verify lock-teardown timer cancellation on unlock and sleep, and desktop nudgeLidBack without lidWatch.
        v.isScreenLocked = true
        v.systemAsleep = false
        v.lidAway = false
        let fakeWork = DispatchWorkItem {}
        v.lockStageWork = fakeWork
        let pendingArmed = v.hasPendingLockStageTeardown
        v.handleSystemWakeNotification(Notification(name: .init("com.apple.screenIsUnlocked")))
        let unlockCancelled = !v.hasPendingLockStageTeardown && !v.lidAway && fakeWork.isCancelled
        let fakeWork2 = DispatchWorkItem {}
        v.lockStageWork = fakeWork2
        v.cancelLockStageTeardown()
        let sleepCancelled = !v.hasPendingLockStageTeardown && fakeWork2.isCancelled
        let prevGen = v.lidBackGen
        v.lidWatch = nil
        v.lidAway = true
        v.nudgeLidBack()
        let desktopNudgeOK = v.lidBackGen == prevGen &+ 1
        v.lidAway = false
        v.isScreenLocked = false
        ok(
            "lock-lid-unlock preserves pre-lock front state, gates Space return, and clears stale flags",
            captureOK && resolveOK && returnOK && lockedPreserved && sleepPreserved
                && clamshellCleared && unlockCleared && untuckCleared
                && pendingArmed && unlockCancelled && sleepCancelled && desktopNudgeOK)
    }

    // Full-screen revealed menu-bar/titlebar clearance shifts top chrome down cleanly and restores to 0;
    // exitTileForScreenshot clears away hold, arms thumbnail grace, and blocks backIn.
    do {
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let baseTop = v.topSafeInset()
        let baseCentered = v.centeredTopSafeInset()
        let tb = NSView(frame: NSRect(x: 400, y: 740, width: 240, height: 36))
        v.toolbar = tb
        v.addSubview(tb)
        v.layoutToolbar()
        let tbRestY = tb.frame.minY
        v.fullScreenMenuReveal = 32
        let shiftedTop = v.topSafeInset() == baseTop + 32
        let shiftedCentered = v.centeredTopSafeInset() == max(v.notchOverlap, 32) + Shelf.edge
        v.relayoutTopChromeForMenuReveal(animated: false)
        let tbShiftedDown = abs((tbRestY - tb.frame.minY) - 32) <= 1
        v.fullScreenMenuReveal = 0
        v.relayoutTopChromeForMenuReveal(animated: false)
        let tbRestored =
            abs(tb.frame.minY - tbRestY) <= 1 && v.topSafeInset() == baseTop
            && v.centeredTopSafeInset() == baseCentered

        let t = v.add(
            id: 9701, window: nil2(), size: CGSize(width: 900, height: 600),
            centre: .zero, appearing: false)
        v.hold = holdStep(.free, .paused(t, Spot(u: 0.5, v: 0.5, at: .zero, since: CACurrentMediaTime())))
        v.exitTileForScreenshot(at: nil, kind: .instant)
        let now = CACurrentMediaTime()
        let holdCleared = v.hold == .free
        let graceArmed = v.shotThumbnailGraceUntil > now
        let backInBlocked = !CanvasView.mayAttemptBackIn(
            at: CGPoint(x: 500, y: 500), now: now, shotGuardUntil: v.shotGuardUntil,
            shotKeysHeld: false, pressedButtons: 0, edgeReleaseAt: 0, edgeX: nil, edgeY: nil,
            shotCornerActive: v.shotCornerActive, shotThumbnailActive: now < v.shotThumbnailGraceUntil)
        // Explicit user input (click / scroll clear of thumbnail / right-click / key) unblocks immediately.
        v.clearStaleShotGuardOnCanvasClick(shotKeysHeld: false)
        let afterClick = CACurrentMediaTime()
        let explicitInputUnblocked = CanvasView.mayAttemptBackIn(
            at: CGPoint(x: 500, y: 500), now: afterClick, shotGuardUntil: v.shotGuardUntil,
            shotKeysHeld: false, pressedButtons: 0, edgeReleaseAt: 0, edgeX: nil, edgeY: nil,
            shotCornerActive: v.shotCornerActive, shotThumbnailActive: false)
        let passiveThumbStillBlocks = !CanvasView.mayAttemptBackIn(
            at: CGPoint(x: 500, y: 500), now: afterClick, shotGuardUntil: v.shotGuardUntil,
            shotKeysHeld: false, pressedButtons: 0, edgeReleaseAt: 0, edgeX: nil, edgeY: nil,
            shotCornerActive: v.shotCornerActive, shotThumbnailActive: true)
        v.panelRescueUntil = afterClick + 0.35
        let rescueBlocks = !CanvasView.mayAttemptBackIn(
            at: CGPoint(x: 500, y: 500), now: afterClick, shotGuardUntil: 0,
            shotKeysHeld: false, pressedButtons: 0, edgeReleaseAt: 0, edgeX: nil, edgeY: nil,
            panelRescueActive: afterClick < v.panelRescueUntil)
        let rescueUnblocks = CanvasView.mayAttemptBackIn(
            at: CGPoint(x: 500, y: 500), now: v.panelRescueUntil + 0.01, shotGuardUntil: 0,
            shotKeysHeld: false, pressedButtons: 0, edgeReleaseAt: 0, edgeX: nil, edgeY: nil,
            panelRescueActive: (v.panelRescueUntil + 0.01) < v.panelRescueUntil)
        v.panelRescueUntil = 0
        v.stopShotCornerGuard()
        v.stopShotThumbnailWatch()
        // Taking a screenshot while already on the canvas (outside any tile/PiP) never hides visible chrome.
        let barsBeforeShot = CanvasView.shouldSuppressBarsForScreenshot(
            wasInside: false, alreadySuppressed: v.shotSuppressesBars)
        v.exitTileForScreenshot(at: nil, kind: .interactive)
        let canvasShotKeepsBars = !v.shotSuppressesBars && !barsBeforeShot
        v.stopShotCornerGuard()
        v.stopShotThumbnailWatch()
        // Exiting a tile for a screenshot suppresses bars until guard clears via Escape or canvas click.
        v.shotSuppressesBars = CanvasView.shouldSuppressBarsForScreenshot(
            wasInside: true, alreadySuppressed: v.shotSuppressesBars)
        let tileShotHidesBars = v.shotSuppressesBars
        v.clearStaleShotGuardOnCanvasClick(shotKeysHeld: false)
        let clickClearsShotSuppress = !v.shotSuppressesBars
        v.shotSuppressesBars = true
        v.shotGuardUntil = CACurrentMediaTime() + 1.0
        _ = v.clearShotGuardOnEscape(shotKeysHeld: false)
        let escClearsShotSuppress = !v.shotSuppressesBars
        let shotActivateOK =
            CanvasView.shouldActivateAppForScreenshot(kind: .toolbar)
            && !CanvasView.shouldActivateAppForScreenshot(kind: .instant)
            && !CanvasView.shouldActivateAppForScreenshot(kind: .interactive)
            && !CanvasView.shouldActivateAppForScreenshot(kind: .none)
        let shotTile = Tile(id: 99_401, window: nil, size: CGSize(width: 800, height: 600), origin: .zero)
        v.tiles[shotTile.id] = shotTile
        shotTile.wide = true
        v.exiting = true
        v.hold = .inside(shotTile)
        v.exiting = false
        v.exitTileForScreenshot(at: nil, kind: .interactive)
        let widePreservedOnShot = v.shotPreservingWideTileID == shotTile.id && shotTile.wide
        _ = v.clearShotGuardOnEscape(shotKeysHeld: false)
        let wideClearedAfterShot = v.shotPreservingWideTileID == nil && !shotTile.wide
        v.tiles.removeValue(forKey: shotTile.id)
        v.stopShotCornerGuard()
        v.stopShotThumbnailWatch()
        ok(
            "fullScreenMenuReveal shifts top chrome below revealed titlebar and exitTileForScreenshot releases auto-reentry",
            shiftedTop && shiftedCentered && tbShiftedDown && tbRestored
                && holdCleared && graceArmed && backInBlocked && explicitInputUnblocked
                && passiveThumbStillBlocks && rescueBlocks && rescueUnblocks
                && canvasShotKeepsBars && tileShotHidesBars && clickClearsShotSuppress && escClearsShotSuppress
                && shotActivateOK && widePreservedOnShot && wideClearedAfterShot)
    }

    // Resting apply() and refill() avoid 1 ms lids 0 -> N churn while flights keep the -bounds/2 pre-wake halo;
    // systemPanelHere / screenshot activations never restore the away focus anchor prematurely.
    do {
        let (lcWin, lcView, lcTiles) = makeCanvas(theme: "Graphite")
        let focused = lcTiles[0]
        let haloTile = lcTiles[1]
        let farTile = lcTiles[2]
        focused.layer.position = CGPoint(x: 0, y: 0)
        // Place haloTile outside bounds (1440 pt wide) but inside the -bounds/2 halo (2160 pt),
        // and farTile well outside the halo.
        haloTile.layer.position = CGPoint(x: focused.layer.frame.maxX + 180 + haloTile.layer.frame.width / 2, y: 0)
        farTile.layer.position = CGPoint(x: focused.layer.frame.maxX + 3500, y: 0)
        lcView.focus = focused
        lcView.cam = lcView.tileView(focused)
        lcView.apply()

        let haloRect = lcView.cam.toView(haloTile.layer.frame)
        let farRect = lcView.cam.toView(farTile.layer.frame)
        let haloExpanded = lcView.bounds.insetBy(dx: -lcView.bounds.width / 2, dy: -lcView.bounds.height / 2)
        let geometryOK =
            !haloRect.intersects(lcView.bounds) && haloRect.intersects(haloExpanded)
            && !farRect.intersects(haloExpanded)

        let haloLid = SolidStageWindow(level: .normal, color: .black)
        haloLid.setFrame(NSRect(x: 12000, y: 0, width: 1000, height: 700), display: false)
        let farLid = SolidStageWindow(level: .normal, color: .black)
        farLid.setFrame(NSRect(x: 14000, y: 0, width: 1000, height: 700), display: false)
        lcView.lids[haloTile.id] = haloLid
        lcView.lids[farTile.id] = farLid

        // 1. Resting apply(flying: false) keeps both off-screen lids covered (no bounds/2 churn).
        lcView.apply()
        let restingKeepsHaloLid = lcView.lids[haloTile.id] != nil && lcView.lids[farTile.id] != nil

        // 2. refill(focused) when cam is already near tileView(focused) skips apply() completely.
        lcView.lastMove = 0
        lcView.cam.offset.x += 0.25
        lcView.refill(focused)
        let refillSkipsNoOpApply =
            lcView.lastMove == 0 && lcView.lids[haloTile.id] != nil && lcView.lids[farTile.id] != nil

        // 3. Pure keep rule + flight pre-wake (expandHalo: true) uncovers haloTile while keeping farTile lidded.
        let keepRuleOK =
            !CanvasView.shouldKeepLid(
                tileFrame: focused.layer.frame, cam: lcView.cam, target: lcView.cam, bounds: lcView.bounds,
                expandHalo: false)
            && CanvasView.shouldKeepLid(
                tileFrame: haloTile.layer.frame, cam: lcView.cam, target: lcView.cam, bounds: lcView.bounds,
                expandHalo: false)
            && !CanvasView.shouldKeepLid(
                tileFrame: haloTile.layer.frame, cam: lcView.cam, target: lcView.cam, bounds: lcView.bounds,
                expandHalo: true)
            && CanvasView.shouldKeepLid(
                tileFrame: farTile.layer.frame, cam: lcView.cam, target: lcView.cam, bounds: lcView.bounds,
                expandHalo: true)
        lcView.uncoverForCamera(lcView.cam, expandHalo: true)
        let flightPreWakesHalo = keepRuleOK && lcView.lids[haloTile.id] == nil

        lcView.lids.removeAll()
        haloLid.close()
        farLid.close()
        lcWin.contentView = nil
        lcWin.close()

        let restoreAnchorOK =
            CanvasView.shouldRestoreFocusAnchorOnActivate(
                holdIsFree: true, onActiveSpace: true, modalOpen: false, lockedOrSaver: false,
                shotCornerActive: false, now: 100, shotGuardUntil: 99, systemPanelAt: 0,
                systemKeysHeld: false, shotKeysHeld: false)
            && !CanvasView.shouldRestoreFocusAnchorOnActivate(
                holdIsFree: true, onActiveSpace: true, modalOpen: false, lockedOrSaver: false,
                shotCornerActive: false, now: 100.1, shotGuardUntil: 0, systemPanelAt: 100.0,
                systemKeysHeld: false, shotKeysHeld: false)
            && CanvasView.shouldRestoreFocusAnchorOnActivate(
                holdIsFree: true, onActiveSpace: true, modalOpen: false, lockedOrSaver: false,
                shotCornerActive: false, now: 100.4, shotGuardUntil: 0, systemPanelAt: 100.0,
                systemKeysHeld: false, shotKeysHeld: false)
            && !CanvasView.shouldRestoreFocusAnchorOnActivate(
                holdIsFree: true, onActiveSpace: true, modalOpen: false, lockedOrSaver: false,
                shotCornerActive: true, now: 100, shotGuardUntil: 0, systemPanelAt: 0,
                systemKeysHeld: false, shotKeysHeld: false)
            && !CanvasView.shouldRestoreFocusAnchorOnActivate(
                holdIsFree: true, onActiveSpace: true, modalOpen: false, lockedOrSaver: false,
                shotCornerActive: false, now: 100, shotGuardUntil: 100.5, systemPanelAt: 0,
                systemKeysHeld: false, shotKeysHeld: false)
            && !CanvasView.shouldRestoreFocusAnchorOnActivate(
                holdIsFree: true, onActiveSpace: true, modalOpen: false, lockedOrSaver: false,
                shotCornerActive: false, now: 100, shotGuardUntil: 0, systemPanelAt: 0,
                systemKeysHeld: true, shotKeysHeld: false)
            && !CanvasView.shouldRestoreFocusAnchorOnActivate(
                holdIsFree: true, onActiveSpace: true, modalOpen: false, lockedOrSaver: false,
                shotCornerActive: false, now: 100, shotGuardUntil: 0, systemPanelAt: 0,
                systemKeysHeld: false, shotKeysHeld: true)

        ok(
            "resting apply/refill avoid off-screen lid churn, flights pre-wake halo, and systemPanelHere blocks premature focus restore",
            geometryOK && restingKeepsHaloLid && refillSkipsNoOpApply && flightPreWakesHalo && restoreAnchorOK)
    }

    // MARK: Workbench Checks (WipeCompare, QuickPeek, FilterLens, TabDrawer, PageWatch, CanvasZones)
    do {
        // 1. WipeCompare: validates before teardown, leaves tile, cancels CutoutCrop/TabDrawer/FilterLens/QuickPeek,
        //    dismisses on camera jump / Focus / Split / close / conceal, restores first responder cleanly.
        let (wcWin, wcView, wcTiles) = makeCanvas(theme: "Graphite")
        let (wcA, wcB, wcC) = (wcTiles[0], wcTiles[1], wcTiles[2])
        wcView.cam = wcView.allView()!
        wcView.apply()

        // Invalid start (same tile) must NOT tear down an open TabDrawer.
        let prevTD = CanvasView.testTabDrawerProvider
        CanvasView.testTabDrawerProvider = { _ in
            [
                BrowserTab(
                    id: "t1", windowID: wcA.id, index: 0, title: "Home", url: "https://example.com",
                    active: true)
            ]
        }
        defer { CanvasView.testTabDrawerProvider = prevTD }
        wcView.openTabDrawer(for: wcA)
        wcView.startWipeCompare(left: wcA, right: wcA)
        let invalidPreservedTD = wcView.isTabDrawerOpen && wcView.wipeCompareOverlay == nil

        // Valid start while inside tile + overlapping overlays clears all conflicts and leaves tile.
        wcView.showFilterLensBar()
        wcView.openTabDrawer(for: wcA)
        let crop = CutoutCropOverlay(
            frame: wcView.bounds, tileID: wcA.id, targetRect: CGRect(x: 100, y: 100, width: 400, height: 300))
        wcView.addSubview(crop)
        let savedWarp = warpHook
        warpHook = { _ in }
        wcView.hold = .inside(wcA)
        wcView.startWipeCompare(left: wcA, right: wcB)
        let wipeClearedConflicts =
            wcView.wipeCompareOverlay != nil
            && wcView.inside == nil
            && !wcView.isTabDrawerOpen
            && wcView.filterLensBar == nil
            && !wcView.isCutoutCropActive
            && wcWin.firstResponder === wcView.wipeCompareOverlay
        wcView.dismissWipeCompare()
        let wipeRestoredResponder = wcView.wipeCompareOverlay == nil && wcWin.firstResponder === wcView

        // Opening WipeCompare in Overview and jumping the camera to another tile dismisses it.
        wcView.startWipeCompare(left: wcA, right: wcB)
        wcView.cam = wcView.tileView(wcC)
        wcView.syncWipeCompare()
        let wipeDismissedOnJump = wcView.wipeCompareOverlay == nil

        // Open WipeCompare in Overview -> enter Focus Mode -> syncWipeCompare dismisses.
        wcView.cam = wcView.allView()!
        wcView.startWipeCompare(left: wcA, right: wcB)
        wcView.full = (wcC.id, wcC.size)
        wcView.syncWipeCompare()
        let wipeDismissedOnFocus = wcView.wipeCompareOverlay == nil
        wcView.full = nil

        // Open WipeCompare -> conceal right tile -> syncWipeCompare dismisses.
        wcView.startWipeCompare(left: wcA, right: wcB)
        wcView.concealed.insert(String(wcB.id))
        wcView.syncWipeCompare()
        let wipeDismissedOnConceal = wcView.wipeCompareOverlay == nil
        wcView.concealed.remove(String(wcB.id))

        // Open WipeCompare -> close left tile -> forget dismisses.
        wcView.startWipeCompare(left: wcA, right: wcB)
        wcView.forget(wcA)
        let wipeDismissedOnClose = wcView.wipeCompareOverlay == nil

        warpHook = savedWarp
        wcWin.contentView = nil
        wcWin.close()
        ok(
            "WipeCompare validates targets, leaves tile, clears conflicts, restores focus, and dismisses on jump/focus/conceal/close",
            invalidPreservedTD && wipeClearedConflicts && wipeRestoredResponder
                && wipeDismissedOnJump && wipeDismissedOnFocus && wipeDismissedOnConceal && wipeDismissedOnClose)

        // 2. QuickPeek: exact aspect ratio on ultra-wide, ultra-tall, and narrow viewport; blocked in Focus/Split/TabDrawer;
        //    dismisses on jump/focus/split/conceal/close.
        let wideFrame = QuickPeekPolicy.previewFrame(
            for: CGRect(x: 100, y: 100, width: 240, height: 60), tileAspect: 4.5,
            in: CGRect(x: 0, y: 0, width: 900, height: 700))
        let wideErr = abs((wideFrame.width / max(1, wideFrame.height)) - 4.5) / 4.5
        let tallFrame = QuickPeekPolicy.previewFrame(
            for: CGRect(x: 100, y: 100, width: 80, height: 240), tileAspect: 0.35,
            in: CGRect(x: 0, y: 0, width: 900, height: 700))
        let tallErr = abs((tallFrame.width / max(1, tallFrame.height)) - 0.35) / 0.35
        let clampedWideFrame = QuickPeekPolicy.previewFrame(
            for: CGRect(x: 100, y: 100, width: 300, height: 100), tileAspect: 3.0,
            in: CGRect(x: 0, y: 0, width: 420, height: 400))
        let clampedWideErr = abs((clampedWideFrame.width / max(1, clampedWideFrame.height)) - 3.0) / 3.0
        let croppedAspect = QuickPeekPolicy.pictureAspect(
            tileSize: CGSize(width: 1200, height: 800),
            contentsRect: CGRect(x: 0, y: 0.25, width: 1.0, height: 0.5))
        let qpAspectOK =
            wideErr < 0.02 && tallErr < 0.02 && clampedWideErr < 0.02 && abs(croppedAspect - 3.0) < 0.01

        let qpBase = { (full: Bool, split: Bool, page: Bool, drawer: Bool, zDrag: Bool) in
            QuickPeekPolicy.isEligible(
                optionHeld: true, camScale: 0.35, insideActive: false, overMini: false, dragging: false,
                modalOpen: false, renaming: false, wipeActive: false, cutoutCropActive: false,
                tileExists: true, tileConcealed: false, fullActive: full, splitActive: split,
                pageActive: page, tabDrawerOpen: drawer, zoneDragging: zDrag)
        }
        let qpGateOK =
            qpBase(false, false, false, false, false)
            && !qpBase(true, false, false, false, false)
            && !qpBase(false, true, false, false, false)
            && !qpBase(false, false, true, false, false)
            && !qpBase(false, false, false, true, false)
            && !qpBase(false, false, false, false, true)

        let (qpWin, qpView, qpTiles) = makeCanvas(theme: "Graphite")
        let (qpA, qpB) = (qpTiles[0], qpTiles[1])
        qpView.cam = qpView.allView()!
        qpView.apply()
        let qpPt = CGPoint(x: qpView.cam.toView(qpA.layer.frame).midX, y: qpView.cam.toView(qpA.layer.frame).midY)
        qpView.updateQuickPeek(at: qpPt, optionHeld: true, holdDelay: 0)
        let qpShown = qpView.quickPeekOverlay != nil
        // Opening QuickPeek in Overview and jumping the camera to another tile dismisses it.
        qpView.cam = qpView.tileView(qpB)
        qpView.syncQuickPeek()
        let qpDismissedOnJump = qpView.quickPeekOverlay == nil
        // Conceal dismisses QuickPeek.
        qpView.cam = qpView.allView()!
        qpView.apply()
        qpView.updateQuickPeek(at: qpPt, optionHeld: true, holdDelay: 0)
        qpView.concealed.insert(String(qpA.id))
        qpView.syncQuickPeek()
        let qpDismissedOnConceal = qpView.quickPeekOverlay == nil
        qpView.concealed.remove(String(qpA.id))
        // Focus Mode dismisses QuickPeek even at low scale.
        qpView.updateQuickPeek(at: qpPt, optionHeld: true, holdDelay: 0)
        qpView.full = (qpB.id, qpB.size)
        qpView.syncQuickPeek()
        let qpDismissedOnFocus = qpView.quickPeekOverlay == nil
        qpView.full = nil
        qpWin.contentView = nil
        qpWin.close()
        ok(
            "QuickPeek preserves exact aspect ratio (wide/tall/clamped/cropped), blocks invalid modes, and dismisses on jump/focus/conceal",
            qpAspectOK && qpGateOK && qpShown && qpDismissedOnJump && qpDismissedOnConceal && qpDismissedOnFocus)

        // QuickPeek pure-Option gate + zero mouse-move flicker across card & title strip + Escape dismiss.
        do {
            let pureOptOK =
                QuickPeekPolicy.isPureOptionHeld([.option])
                && !QuickPeekPolicy.isPureOptionHeld([.option, .control])
                && !QuickPeekPolicy.isPureOptionHeld([.option, .command])
                && !QuickPeekPolicy.isPureOptionHeld([.option, .shift])
                && !QuickPeekPolicy.isPureOptionHeld([.control, .option, .command])
                && !QuickPeekPolicy.isPureOptionHeld([.control])
                && !QuickPeekPolicy.isPureOptionHeld([])

            let (qfWin, qfView, qfTiles) = makeCanvas(theme: "Graphite")
            let qfA = qfTiles[0]
            qfView.cam = qfView.allView()!
            qfView.apply()
            qfWin.makeFirstResponder(qfView)
            let tileRect = qfView.cam.toView(qfA.layer.frame)
            let startPt = CGPoint(x: tileRect.midX, y: tileRect.midY)
            qfView.updateQuickPeek(at: startPt, optionHeld: true, holdDelay: 0)
            let firstOverlay = qfView.quickPeekOverlay
            var noFlickerOK = firstOverlay != nil
            if let ov = firstOverlay {
                let underNormal = qfView.underPointer(startPt)
                let underIgnored = qfView.underPointer(startPt, ignoreQuickPeek: true)
                noFlickerOK = noFlickerOK && underNormal.0 == .bar && underIgnored.1 === qfA
                for i in 0..<10 {
                    let frac = CGFloat(i) / 9.0
                    let pTile = CGPoint(
                        x: tileRect.minX + tileRect.width * frac,
                        y: tileRect.minY + tileRect.height * frac)
                    qfView.updateQuickPeek(at: pTile, optionHeld: true, holdDelay: 0)
                    if qfView.quickPeekOverlay !== ov { noFlickerOK = false }
                    let pCard = CGPoint(
                        x: ov.frame.minX + 12 + (ov.frame.width - 24) * frac,
                        y: ov.frame.maxY - 12)
                    qfView.updateQuickPeek(at: pCard, optionHeld: true, holdDelay: 0)
                    if qfView.quickPeekOverlay !== ov { noFlickerOK = false }
                }
            }
            // Holding Control alongside Option dismisses Quick Peek immediately.
            qfView.updateQuickPeek(
                at: startPt, optionHeld: QuickPeekPolicy.isPureOptionHeld([.option, .control]), holdDelay: 0)
            let dismissedOnCtrlOpt = qfView.quickPeekOverlay == nil
            // Pressing Escape dismisses Quick Peek immediately.
            qfView.updateQuickPeek(at: startPt, optionHeld: true, holdDelay: 0)
            let shownBeforeEsc = qfView.quickPeekOverlay != nil
            if let escEv = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: qfWin.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: UInt16(kVK_Escape))
            {
                qfView.keyDown(with: escEv)
            }
            let dismissedOnEsc = shownBeforeEsc && qfView.quickPeekOverlay == nil
            // After Escape while Option stays held, tapping Shift does NOT clear suppression until Option itself is released.
            qfView.updateQuickPeek(at: startPt, optionHeld: true, holdDelay: 0, rawOptionHeld: true)
            let stayedSuppressed = qfView.quickPeekOverlay == nil
            qfView.updateQuickPeek(at: startPt, optionHeld: false, holdDelay: 0, rawOptionHeld: true)
            qfView.updateQuickPeek(at: startPt, optionHeld: true, holdDelay: 0, rawOptionHeld: true)
            let stayedSuppressedAfterShift = qfView.quickPeekOverlay == nil
            qfView.updateQuickPeek(at: startPt, optionHeld: false, holdDelay: 0, rawOptionHeld: false)
            qfView.updateQuickPeek(at: startPt, optionHeld: true, holdDelay: 0, rawOptionHeld: true)
            let reopenedAfterRelease = qfView.quickPeekOverlay != nil
            qfView.dismissQuickPeek(animated: false)
            qfWin.contentView = nil
            qfWin.close()
            ok(
                "QuickPeek requires pure Option, keeps same overlay across 20 moves without flicker, and dismisses/suppresses on Ctrl+Opt or Escape",
                pureOptOK && noFlickerOK && dismissedOnCtrlOpt && dismissedOnEsc && stayedSuppressed
                    && stayedSuppressedAfterShift && reopenedAfterRelease)
        }

        // View menu checkmark validation: CanvasView must not shadow toggleMeter; AppDelegate sets .on/.off ticks.
        do {
            let (vmWin, vmView, vmTiles) = makeCanvas(theme: "Graphite")
            let shadowsMeter = vmView.responds(to: #selector(AppDelegate.toggleMeter))
            let ad = AppDelegate()
            defer {
                ad.onTerm.cancel()
                ad.onTerm.resume()
            }
            ad.window = vmWin
            let meterItem = NSMenuItem(
                title: "Show Frame Rate", action: #selector(AppDelegate.toggleMeter), keyEquivalent: "")
            let zenItem = NSMenuItem(title: "Zen Mode", action: #selector(AppDelegate.toggleZen), keyEquivalent: "")
            let prevDebug = Settings.shared.bool(.debugMode)
            Settings.shared.set(.debugMode, true)
            defer { Settings.shared.set(.debugMode, prevDebug) }
            vmView.fpsBox = nil
            _ = ad.validateMenuItem(meterItem)
            let meterOffOK = meterItem.state == .off
            vmView.fpsBox = NSView(frame: .zero)
            _ = ad.validateMenuItem(meterItem)
            let meterOnOK = meterItem.state == .on
            vmView.fpsBox = nil
            vmView.setZen(false)
            _ = ad.validateMenuItem(zenItem)
            let zenOffOK = zenItem.state == .off
            vmView.setZen(true)
            _ = ad.validateMenuItem(zenItem)
            let zenOnOK = zenItem.state == .on
            vmView.setZen(false)
            let stackItem = NSMenuItem(title: "Stack", action: #selector(AppDelegate.stackPicks), keyEquivalent: "")
            vmView.choose([])
            let stackOffOK = !vmView.validateMenuItem(stackItem)
            vmView.choose([vmTiles[0].id, vmTiles[1].id])
            let stackOnOK = vmView.validateMenuItem(stackItem)
            vmView.choose([])
            let goVidItem = NSMenuItem(title: "Go to Video", action: #selector(AppDelegate.goVideo), keyEquivalent: "")
            let goVidValid = vmView.validateMenuItem(goVidItem) == (vmView.videoTile != nil)
            vmWin.contentView = nil
            vmWin.close()
            ok(
                "View menu checkmarks validate Show Frame Rate, Zen Mode, stackPicks, and goVideo cleanly without responder shadowing",
                !shadowsMeter && meterOffOK && meterOnOK && zenOffOK && zenOnOK && stackOffOK && stackOnOK && goVidValid
            )
        }

        // 3. FilterLens: hides when Command Pill hides, anchors under Zen Pill, resets on Focus/Split/dimmed-tile jump,
        //    never recurses, and updates cleanly when the filtered profile's last tile closes.
        let (flWin, flView, flTiles) = makeCanvas(theme: "Graphite")
        flView.cam = flView.allView()!
        flView.apply()
        flView.toolbar?.isHidden = false
        flView.toolbar?.alphaValue = 1
        flView.showFilterLensBar()
        let flOpened = flView.filterLensBar != nil && flView.filterLensBar?.isHidden == false
        // Command Pill hides during zoom-in or deferral -> FilterLensBar hides with it (no orphan pill).
        flView.toolbar?.alphaValue = 0
        flView.layoutFilterLensBar()
        let flHiddenWithBar = flView.filterLensBar != nil && flView.filterLensBar?.isHidden == true
        // Command Pill deferred while still alpha 1 -> FilterLensBar hides immediately on frame 0.
        flView.toolbar?.alphaValue = 1
        flView.toolbarDeferred = true
        flView.layoutFilterLensBar()
        let flHiddenWhenDeferred = flView.filterLensBar != nil && flView.filterLensBar?.isHidden == true
        flView.toolbarDeferred = false
        // Command Pill comes back -> FilterLensBar returns cleanly below it.
        flView.toolbar?.alphaValue = 1
        flView.layoutFilterLensBar()
        let flRestoredWithBar = flView.filterLensBar?.isHidden == false
        // Zen Mode hides toolbar and shows Zen pill -> FilterLensBar tracks Zen pill.
        flView.setZen(true, animated: false)
        flView.zenPill?.isHidden = false
        flView.zenPill?.alphaValue = 1
        flView.layoutFilterLensBar()
        let flUnderZen =
            flView.filterLensBar != nil && flView.filterLensBar?.isHidden == false
            && flView.zenPill.map { abs(flView.filterLensBar!.frame.maxY - ($0.frame.minY - 8)) <= 2 } == true
        flView.setZen(false, animated: false)
        flView.toolbar?.isHidden = false
        flView.toolbar?.alphaValue = 1
        // Set lens to Personal (flTiles[2], flTiles[3]), then jump directly onto dimmed Work tile (flTiles[0]) -> resets.
        flView.setFilterLens(.profile("Personal"), announce: false)
        let workDimmed = flView.isTileDimmedByLens(flTiles[0])
        flView.focus = flTiles[0]
        flView.cam = flView.tileView(flTiles[0])
        flView.layoutFilterLensBar()
        let flResetOnDimmedJump = flView.activeFilterLens == .all && flView.filterLensBar == nil
        // Focus Mode refuses showFilterLensBar and resets active lens without recursion.
        flView.cam = flView.allView()!
        flView.showFilterLensBar()
        flView.setFilterLens(.profile("Personal"), announce: false)
        flView.full = (flTiles[0].id, flTiles[0].size)
        flView.layoutFilterLensBar()
        let flResetInFocus = flView.activeFilterLens == .all && flView.filterLensBar == nil
        flView.showFilterLensBar()
        let flBlockedInFocus = flView.filterLensBar == nil
        flView.full = nil
        // Removing all tiles of active profile lens auto-resets lens to .all.
        flView.showFilterLensBar()
        flView.setFilterLens(.profile("Personal"), announce: false)
        flView.forget(flTiles[2])
        flView.forget(flTiles[3])
        flView.layoutFilterLensBar()
        let flResetOnTileClose = flView.activeFilterLens == .all && flTiles[0].layer.opacity > 0.99
        flWin.contentView = nil
        flWin.close()
        ok(
            "FilterLens tracks Command/Zen pill visibility, resets on Focus/dimmed-tile jump without recursion, and updates on tile close",
            flOpened && flHiddenWithBar && flHiddenWhenDeferred && flRestoredWithBar && flUnderZen && workDimmed
                && flResetOnDimmedJump && flResetInFocus && flBlockedInFocus && flResetOnTileClose)

        // 4. TabDrawer: privacy block on concealed tile, leaves tile on open, clears conflicts, dismisses on jump/focus/conceal/close,
        //    and respects narrow/notched bounds.
        let (tdWin, tdView, tdTiles) = makeCanvas(theme: "Graphite")
        let (tdA, tdB) = (tdTiles[0], tdTiles[1])
        tdView.cam = tdView.allView()!
        tdView.apply()
        CanvasView.testTabDrawerProvider = { t in
            [
                BrowserTab(
                    id: "td:\(t.id):0", windowID: t.id, index: 0, title: "Secret Tab",
                    url: "https://example.com/secret", active: true)
            ]
        }
        tdView.concealed.insert(String(tdA.id))
        tdView.openTabDrawer(for: tdA)
        let tdBlockedConcealed = !tdView.isTabDrawerOpen
        tdView.concealed.remove(String(tdA.id))

        warpHook = { _ in }
        tdView.hold = .inside(tdA)
        tdView.openTabDrawer(for: tdA)
        let tdLeftTile = tdView.isTabDrawerOpen && tdView.inside == nil
        // Opening TabDrawer on one tile and jumping the camera via apply(flying:) dismisses it automatically.
        tdView.cam = tdView.tileView(tdB)
        tdView.apply(flying: true)
        let tdDismissedOnJump = !tdView.isTabDrawerOpen
        // Conceal Tile A while open -> dismisses.
        tdView.cam = tdView.allView()!
        tdView.openTabDrawer(for: tdA)
        tdView.concealed.insert(String(tdA.id))
        tdView.syncTabDrawer()
        let tdDismissedOnConceal = !tdView.isTabDrawerOpen
        tdView.concealed.remove(String(tdA.id))
        // Focus Mode entry while open -> dismisses.
        tdView.openTabDrawer(for: tdA)
        tdView.full = (tdB.id, tdB.size)
        tdView.syncTabDrawer()
        let tdDismissedOnFocus = !tdView.isTabDrawerOpen
        tdView.full = nil
        // Tile close while open -> dismisses.
        tdView.openTabDrawer(for: tdA)
        tdView.forget(tdA)
        tdView.syncTabDrawer()
        let tdDismissedOnClose = !tdView.isTabDrawerOpen
        // Window resize preserves in-flight loading state instead of switching to empty state.
        CanvasView.testTabDrawerProvider = { _ in [] }
        tdWin.setContentSize(NSSize(width: 900, height: 600))
        tdView.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        tdView.openTabDrawer(for: tdB)
        let tdWasLoading = tdView.tabDrawerPopover?.isLoading == true
        tdWin.setContentSize(NSSize(width: 820, height: 600))
        tdView.frame = NSRect(x: 0, y: 0, width: 820, height: 600)
        tdView.syncTabDrawer()
        let tdKeptLoading = tdWasLoading && tdView.tabDrawerPopover?.isLoading == true
        // Narrow canvas clamp never overflows horizontally.
        tdWin.setContentSize(NSSize(width: 280, height: 500))
        tdView.frame = NSRect(x: 0, y: 0, width: 280, height: 500)
        tdView.openTabDrawer(for: tdB, anchorViewRect: CGRect(x: 260, y: 480, width: 20, height: 28))
        let tdNarrowOK =
            tdView.tabDrawerPopover.map { $0.frame.width <= 256 && $0.frame.minX >= 12 && $0.frame.maxX <= 268 }
            ?? false
        tdView.closeTabDrawer(animated: false)
        warpHook = savedWarp
        tdWin.contentView = nil
        tdWin.close()
        ok(
            "TabDrawer blocks concealed tiles, leaves tile on open, dismisses on jump/focus/conceal/close, preserves loading on resize, and clamps on narrow screens",
            tdBlockedConcealed && tdLeftTile && tdDismissedOnJump && tdDismissedOnConceal
                && tdDismissedOnFocus && tdDismissedOnClose && tdKeptLoading && tdNarrowOK)

        // 5. PageWatch badges: never show or eat clicks in Focus Mode, Split Focus, Page Full, solid(true), or hidden stack cards.
        let (pwWin, pwView, pwTiles) = makeCanvas(theme: "Graphite")
        let (pwA, pwB) = (pwTiles[0], pwTiles[1])
        pwView.cam = pwView.allView()!
        pwView.apply()
        pwView.togglePageWatch(for: pwA, mode: .untilStill)
        pwView.syncPageWatchBadges()
        let pwBadgeVisible = pwView.pageWatchBadge(for: pwA.id)?.isHidden == false
        let pwCenter =
            pwView.pageWatchBadge(for: pwA.id).map {
                NSPoint(x: $0.frame.midX, y: $0.frame.midY)
            } ?? .zero
        let pwHitInOverview = pwView.hitPageWatchBadge(at: pwCenter)
        // Enter Focus Mode on Tile B -> badge for Tile A hides and stops accepting hits.
        pwView.full = (pwB.id, pwB.size)
        pwView.syncPageWatchBadges()
        let pwHiddenInFocus =
            pwView.pageWatchBadge(for: pwA.id)?.isHidden == true && !pwView.hitPageWatchBadge(at: pwCenter)
        pwView.full = nil
        // Split Focus -> badge hides and stops accepting hits.
        pwView.splitPair = SplitPair(
            left: pwA.id, right: pwB.id, leftWas: pwA.size, rightWas: pwB.size, leftZoom: 1, rightZoom: 1,
            ratio: .even)
        pwView.syncPageWatchBadges()
        let pwHiddenInSplit =
            pwView.pageWatchBadge(for: pwA.id)?.isHidden == true && !pwView.hitPageWatchBadge(at: pwCenter)
        pwView.splitPair = nil
        // solid(true) even without full/split flags -> hitPageWatchBadge returns false & badge hides.
        pwView.bg.isHidden = true
        let pwHitBlockedInSolid = !pwView.hitPageWatchBadge(at: pwCenter)
        pwView.syncPageWatchBadges()
        let pwHiddenInSolid = pwView.pageWatchBadge(for: pwA.id)?.isHidden == true
        pwView.bg.isHidden = false
        // Concealed / closed clears watch & badge.
        pwView.forget(pwA)
        let pwClearedOnClose = !pwView.isWatchingPage(pwA.id) && pwView.pageWatchBadge(for: pwA.id) == nil
        pwWin.contentView = nil
        pwWin.close()
        ok(
            "PageWatch badges show in Overview, hide and yield clicks in Focus/Split/solid, and clear on close",
            pwBadgeVisible && pwHitInOverview && pwHiddenInFocus && pwHiddenInSplit
                && pwHitBlockedInSolid && pwHiddenInSolid && pwClearedOnClose)

        // 6. CanvasZones: hide layers, block context menus/clicks/drags, and suppress VO elements in Focus/Split/solid/Fan.
        let (czWin, czView, czTiles) = makeCanvas(theme: "Graphite")
        let zDefaults = MemoryDefaults()
        czView.setZoneStore(CanvasZoneStore(defaults: zDefaults))
        let z = czView.createZone(named: "Audit", colorIndex: 0, around: [czTiles[0]])
        czView.cam = czView.allView()!
        czView.layoutZones()
        let headerWorld = z.headerRect(camScale: czView.cam.scale)
        let headerPt = czView.cam.toView(CGRect(x: headerWorld.midX, y: headerWorld.midY, width: 0, height: 0)).origin
        let czVOInOverview = !czView.zoneAccessibilityElements().isEmpty
        // solid(true) hides zone layers, blocks context menu, blocks mouseDown, and clears VO elements.
        czView.bg.isHidden = true
        czView.layoutZonesIfScaleChanged()
        let czLayerHiddenInSolid =
            czView.world.sublayers?.compactMap({ $0 as? CanvasZoneLayer }).allSatisfy(\.isHidden) == true
        let czMenuBlockedInSolid = czView.zoneContextMenu(at: headerPt) == nil
        let czClickBlockedInSolid = !czView.handleZoneMouseDown(at: headerPt)
        let czVOBlockedInSolid = czView.zoneAccessibilityElements().isEmpty
        czView.bg.isHidden = false
        czView.layoutZonesIfScaleChanged()
        let czRestoredAfterSolid =
            czView.world.sublayers?.compactMap({ $0 as? CanvasZoneLayer }).allSatisfy({ !$0.isHidden }) == true
        // Split Focus suppresses zone context menu, VO, and layers.
        czView.splitPair = SplitPair(
            left: czTiles[0].id, right: czTiles[1].id, leftWas: czTiles[0].size, rightWas: czTiles[1].size,
            leftZoom: 1, rightZoom: 1, ratio: .even)
        czView.layoutZonesIfScaleChanged()
        let czHiddenInSplit =
            czView.world.sublayers?.compactMap({ $0 as? CanvasZoneLayer }).allSatisfy(\.isHidden) == true
            && czView.zoneContextMenu(at: headerPt) == nil
            && czView.zoneAccessibilityElements().isEmpty
        czView.splitPair = nil
        czWin.contentView = nil
        czWin.close()
        ok(
            "CanvasZones hide layers and suppress clicks/context-menus/VO in Focus/Split/solid, restoring in Overview",
            czVOInOverview && czLayerHiddenInSolid && czMenuBlockedInSolid && czClickBlockedInSolid
                && czVOBlockedInSolid && czRestoredAfterSolid && czHiddenInSplit)
    }

    // Emoji picker & IME overlay classification, chord detection, and text-forwarding guards.
    do {
        let imMatches =
            CanvasView.isSystemInputMethodOverlay(
                owner: "CharacterPalette", path: "/System/Library/Input Methods/CharacterPalette.app",
                bundleID: "com.apple.CharacterPaletteIM")
            && CanvasView.isSystemInputMethodOverlay(
                owner: "CursorUIViewService", path: "", bundleID: "com.apple.CursorUIViewService")
            && !CanvasView.isSystemInputMethodOverlay(
                owner: "Google Chrome", path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome")
            && !CanvasView.isSystemInputMethodOverlay(
                owner: "Spotlight", path: "/System/Library/CoreServices/Spotlight.app",
                bundleID: "com.apple.Spotlight")
        let chordMatches =
            CanvasView.isEmojiPickerChord(flags: [.maskCommand, .maskControl], spaceDown: true, eDown: false)
            && CanvasView.isEmojiPickerChord(flags: [.maskSecondaryFn], spaceDown: false, eDown: true)
            && !CanvasView.isEmojiPickerChord(flags: [.maskCommand], spaceDown: true, eDown: false)
        let forwardMatches =
            CanvasView.canForwardSystemTextToTile(
                text: "👍", inside: false, modalOpen: false, popoverOpen: false, renaming: false,
                tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false, hasTargetTile: true)
            && CanvasView.canForwardSystemTextToTile(
                text: "👍", inside: true, modalOpen: false, popoverOpen: false, renaming: false,
                tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false, hasTargetTile: true)
            && !CanvasView.canForwardSystemTextToTile(
                text: "👍", inside: false, modalOpen: false, popoverOpen: false, renaming: true,
                tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false, hasTargetTile: true)
            && CanvasView.shouldRedirectCharacterPaletteToTile(
                appActive: true, inside: false, modalOpen: false, popoverOpen: false, renaming: false,
                tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false, hasTargetTile: true)
            && !CanvasView.shouldRedirectCharacterPaletteToTile(
                appActive: true, inside: false, modalOpen: true, popoverOpen: false, renaming: false,
                tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false, hasTargetTile: true)
        ok(
            "emoji picker overlay, chord, and forwarding guards keep selections routed to the active tile",
            imMatches && chordMatches && forwardMatches)
    }

    // Zero-lag asymmetric motion tokens and landing-only flight activation guard.
    do {
        let tokensSnappy =
            Tokens.hoverIn <= 0.002 && Tokens.hoverOut <= 0.11 && Tokens.press <= 0.04
            && Tokens.focusRingFade <= 0.002 && Tokens.guideIn <= 0.002
            && Tokens.Flight.response <= 0.16 && Tokens.Flight.damping >= 0.95
        let afterFlightOK =
            CanvasView.shouldDispatchAfterFlight(flyNil: true, flyNear: false, modalOpen: false, hasCallback: true)
            && !CanvasView.shouldDispatchAfterFlight(flyNil: false, flyNear: true, modalOpen: false, hasCallback: true)
            && !CanvasView.shouldDispatchAfterFlight(flyNil: false, flyNear: false, modalOpen: false, hasCallback: true)
            && !CanvasView.shouldDispatchAfterFlight(flyNil: true, flyNear: true, modalOpen: true, hasCallback: true)
            && !CanvasView.shouldDispatchAfterFlight(flyNil: true, flyNear: true, modalOpen: false, hasCallback: false)
            && CanvasView.shouldDeferOverviewActivation(flying: true)
            && !CanvasView.shouldDeferOverviewActivation(flying: false)
        ok(
            "zero-lag hover/press tokens and landing-only flight activation guard match responsiveness targets",
            tokensSnappy && afterFlightOK)
    }

    polishRows()
    coldPathRows()

    Backgrounds.clearCache()
    UserDefaults.standard.setVolatileDomain(prevArg, forName: UserDefaults.argumentDomain)
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
}

/// The seam of an open split in your hand: any ratio, drawn to three, and pictures that are never scaled.
func seamInHand() {
    func ok(_ name: String, _ cond: Bool) { print(cond ? "PASS" : "FAIL", "seam:", name) }
    let win = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1728, height: 1085), styleMask: [.borderless], backing: .buffered,
        defer: false)
    win.isReleasedWhenClosed = false
    let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 1728, height: 1085))
    win.contentView = v
    defer {
        win.contentView = nil
        win.close()
    }
    v.piles = []
    v.places = [
        CGRect(x: 4000, y: 4000, width: 1728, height: 1085), CGRect(x: 6000, y: 4000, width: 1728, height: 1085),
    ]
    let ts = (0..<2).map { i in
        v.add(
            id: CGWindowID(9811 + i), window: nil2(), size: CGSize(width: 900, height: 700),
            centre: CGPoint(x: 1000 * CGFloat(i), y: 0), appearing: false)
    }
    for t in ts { t.staged = true }
    guard let pair = v.makeSplit(ts[0], ts[1], .even, mid: ts[0].layer.position) else {
        return ok("a split to pull the seam of", false)
    }
    v.openSplit(pair, on: ts[0])
    v.fly = nil
    v.layoutSplitPair(pair, animated: false)
    let (a, b) = (ts[0], ts[1])
    let all = v.halves(.even).left.width + v.halves(.even).right.width
    let seamX = { (share: CGFloat) in all * share + SplitSeamView.seamWidth / 2 }
    func letGo() { for _ in 0..<240 where !v.testStepSplitGlide(dt: 1.0 / 120.0) {} }

    v.dragSplitSeam(to: seamX(0.58))
    ok(
        "the seam goes with the hand, one half grows as the other shrinks",
        abs(a.layer.bounds.width - all * 0.58) <= 1 && abs(a.layer.bounds.width + b.layer.bounds.width - all) <= 1
            && a.layer.frame.maxX + SplitSeamView.seamWidth == b.layer.frame.minX)
    v.endSplitSeamDrag(at: seamX(0.58), velocityX: 0)
    letGo()
    ok(
        "it stays where you leave it, and the ratio says so",
        abs(a.layer.bounds.width - all * 0.58) <= 1 && v.splitSeam?.testRatioLabel == "58 / 42"
            && v.splits.first?.ratio == v.splitPair?.ratio)
    ok(
        "and is kept as it is for the next start",
        SplitPair.kept().first?.ratio == v.splitPair?.ratio
            && v.splitPair.flatMap { p in SplitPair(saved: p.saved) }?.ratio == .wideLeft
            && SplitRatio(rawValue: 0) == nil && SplitRatio(rawValue: .nan) == nil)
    v.dragSplitSeam(to: seamX(0.5) + 3)
    v.endSplitSeamDrag(at: seamX(0.5) + 3, velocityX: 0)
    letGo()
    ok("close to the middle it goes to the middle", v.splitPair?.ratio == .even)
    v.dragSplitSeam(to: 40)
    v.endSplitSeamDrag(at: 40, velocityX: 0)
    letGo()
    ok("a browser keeps 500 points", abs(a.layer.bounds.width - 500) <= 1)
    v.setSplitRatio(.even)
    letGo()
    v.dragSplitSeam(to: seamX(0.56))
    v.layoutSplitPair(v.splitPair!, animated: false)  // a screen settles
    ok(
        "nothing else lays out a split whose seam you hold",
        v.splitState.draggingSeam && a.want != v.halves(v.splitPair!.ratio).left)
    v.dragSplitSeam(to: seamX(0.52))
    v.endSplitSeamDrag(at: seamX(0.52), velocityX: 1600)
    letGo()
    ok("a throw takes it further", v.splitPair.map { $0.ratio.rawValue > 0.6 } == true)

    // no step where the pull of a ratio begins, and never past your hand
    var last = CanvasView.drawn(80, to: [100], near: 12).x
    var smooth = true
    for i in 1...400 {
        let x = CanvasView.drawn(80 + CGFloat(i) / 10, to: [100], near: 12).x
        if x < last - 0.001 || x - last > 0.25 { smooth = false }
        last = x
    }
    ok("a ratio draws the seam with no step", smooth && CanvasView.drawn(101, to: [100], near: 12).on == 100)

    let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
    let small = v.halfPart((whole, CGSize(width: 2000, height: 2000)), into: CGSize(width: 800, height: 1000))
    let large = v.halfPart((whole, CGSize(width: 2000, height: 2000)), into: CGSize(width: 1100, height: 1000))
    ok(
        "a half smaller than its picture cuts it at the right, at the same scale",
        small.rect == CGRect(x: 0, y: 0, width: 0.8, height: 1) && small.center == whole && small.scale == 2)
    let under = v.halfPart(
        (whole, CGSize(width: 2000, height: 2000)), into: CGSize(width: 800, height: 1000), right: true)
    ok(
        "the right half lies still at the right while the seam goes over its left",
        abs(under.rect.minX - 0.2) < 1e-9 && abs(under.rect.maxX - 1) < 1e-9 && under.scale == 2)
    ok(
        "a larger one shows all of it at the same scale and goes on in its edge's colour",
        large.rect == whole && large.scale == 2 && large.center.width * 2000 == 1 && large.center.maxX < 1)

    // the browser's first picture of a half's size is shown, also on a page that stands still
    a.want = nil
    let whole0 = a.size
    a.size = CGSize(width: 1400, height: whole0.height)
    v.takeSize(a, CGSize(width: 861, height: whole0.height))
    a.px = (1722, Int(whole0.height) * 2)
    if let s = IOSurface(properties: [
        .width: a.px.w, .height: a.px.h, .bytesPerElement: 4, .pixelFormat: 0x4247_5241,
    ]) {
        v.show(a, s)
        ok("a new half shows the browser's first picture at once", a.sizing == nil)
    }

    // a smaller window: laid out anew, or the old page cut off
    func page(_ w: Int, _ ink: (Int, Int) -> UInt8) -> IOSurface? {
        guard let s = IOSurface(properties: [.width: w, .height: 400, .bytesPerElement: 4, .pixelFormat: 0x4247_5241])
        else { return nil }
        s.lock(options: [], seed: nil)
        defer { s.unlock(options: [], seed: nil) }
        let p = s.baseAddress.assumingMemoryBound(to: UInt8.self)
        for y in 0..<400 { for x in 0..<w { memset(p + y * s.bytesPerRow + x * 4, Int32(ink(x, y)), 4) } }
        return s
    }
    let text = { (x: Int, y: Int) in UInt8((x / 7 + y / 9) % 5 * 40) }
    if let old = page(800, text), let cutOff = page(400, text), let laidOut = page(400, { text($0 + 13, $1) }),
        let small = page(200, text)
    {
        let (was, now) = (CGSize(width: 800, height: 400), CGSize(width: 400, height: 400))
        ok(
            "the old page cut off is told from one laid out anew, with one picture",
            SurfaceProbe.isOldLayout(cutOff, old, oldSize: was, newSize: now) == true
                && SurfaceProbe.isOldLayout(laidOut, old, oldSize: was, newSize: now) == false
                && SurfaceProbe.isOldLayout(small, old, oldSize: was, newSize: now) == nil)
    }

    // the canvas is on another screen: the halves come with the sizes of the last one
    if let p = v.splits.first, let l = v.tiles[p.left], let r = v.tiles[p.right] {
        let (open, was) = (v.splitPair, (l.size, r.size))
        v.splitPair = nil
        (l.want, r.want) = (nil, nil)
        (l.size, r.size) = (CGSize(width: 1728, height: 1085), CGSize(width: 1728, height: 1085))
        v.fitHalves()
        ok("a closed split larger than this screen takes its sizes", l.want == v.halves(p.ratio).left)
        (l.want, r.want) = (nil, nil)
        (l.size, r.size) = (CGSize(width: 500, height: 400), CGSize(width: 500, height: 400))
        v.fitHalves()
        ok("a closed split smaller than this screen keeps its size", l.want == nil && r.want == nil)
        (v.splitPair, l.want, r.want, l.size, r.size) = (open, nil, nil, was.0, was.1)
    }

    // the screen a start goes to
    ok(
        "only your own move of the canvas to another screen is remembered, not an unplugged one",
        movedByHand(from: "a", to: "b", attached: ["a", "b"]) && !movedByHand(from: "a", to: "b", attached: ["b"])
            && !movedByHand(from: "a", to: "a", attached: ["a", "b"])
            && !movedByHand(from: nil, to: "b", attached: ["b"]))
    UserDefaults.standard.set("gone", forKey: "canvasScreen")
    ok("a screen that is not there leaves the fastest", canvasScreen() == fastestScreen())
    let there = NSScreen.screens.last { $0.uuid != nil }
    UserDefaults.standard.set(there?.uuid, forKey: "canvasScreen")
    ok("one that is there gets the canvas", canvasScreen() == there)
    UserDefaults.standard.removeObject(forKey: "canvasScreen")

    // where a split goes: by the real outlines of the windows around it
    let other = CGRect(x: 900, y: -200, width: 500, height: 300)
    let wide = CGSize(width: 1100, height: 700)
    let roomy = freeSpot(near: CGPoint(x: 280, y: 0), clearOf: [other], size: wide)
    let tight = freeSpot(near: CGPoint(x: 600, y: 0), clearOf: [other], size: wide)
    ok(
        "a split stays where you drop it, beside a small window, and moves only as far as it must",
        roomy == CGPoint(x: 280, y: 0) && abs(tight.x - 310) < 1 && tight.y == 0)

    // a window of 300 in a room of 512 pixels
    if let s = IOSurface(properties: [.width: 512, .height: 64, .bytesPerElement: 4, .pixelFormat: 0x4247_5241]) {
        s.lock(options: [], seed: nil)
        memset(s.baseAddress, 0, s.allocationSize)
        for y in 0..<64 { memset(s.baseAddress + y * s.bytesPerRow, 255, 300 * 4) }
        s.unlock(options: [], seed: nil)
        ok("the picture itself says how wide the browser drew it", Tile.drawnWidth(s) == 300)
    }

    // ahead of the hand by what the browser's picture is late, and exact again once the hand holds still
    var lead = SeamLead()
    var ahead: CGFloat = 0
    for i in 0...30 { ahead = lead.at(CGFloat(i) * 5, 100 + Double(i) / 120) }  // 600 points a second to the right
    let moving = ahead
    let fast = {
        var l = SeamLead(); return (0...30).map { l.at(CGFloat($0) * 200, 100 + Double($0) / 120) }.last ?? 0
    }()
    ok(
        "the half that grows is asked for what the hand will have reached",
        abs(moving - 600 * SeamLead.time) < 1 && fast == 160)
    ok(
        "a hand that holds still gets the exact size once",
        !lead.rests(100.26) && lead.rests(100.32) && lead.at(150, 100.32) == 0 && !lead.rests(100.5))

    // the seam goes to your hand on every frame, as far as the pages reach
    if let p = v.splitPair {
        var (j, now) = (SeamJoin(x: 503), 100.0)
        j.drawn = [p.left: 500, p.right: 494]
        func frames(_ n: Int, _ hand: (Int) -> CGFloat = { _ in 560 }) -> [CGFloat] {
            (0..<n).map { i in
                now += 1.0 / 120
                j.hand = hand(i)
                j.step(p, 1000, now)
                return j.x
            }
        }
        let waits = frames(12)
        j.drawn[p.left] = 620
        let after = frames(20)
        ok(
            "no half is ever wider than its page, and after a wait the seam catches up with no leap",
            waits.allSatisfy { $0 == 503 } && after.first.map { $0 < 530 } == true && after.last == 560
                && zip(after, after.dropFirst()).allSatisfy(<=))
        ok(
            "it is at your hand on every frame",
            frames(10) { 560 + CGFloat($0) * 6 }.enumerated().allSatisfy { $1 == 560 + CGFloat($0) * 6 })
        j.drawn[p.right] = 494
        ok("the same to the other side", frames(30) { _ in 300 }.last == 503)
        let dead = [503] + frames(120) { _ in 300 }
        ok(
            "a page that does not draw holds the seam for 0.3 s, and then it goes without it, with no leap",
            dead.last == 300 && dead[5] == 503 && zip(dead, dead.dropFirst()).allSatisfy { $0 - $1 < 32 })
    }

    // both browsers get a step together, and the pages set the pace
    do {
        let (one, two, lock) = (DispatchQueue(label: "l"), DispatchQueue(label: "r"), NSLock())
        var log: [String] = []
        func step(_ n: Int) {
            SeamPace.ask([
                .init(id: 1, width: CGFloat(n), queue: one) { lock.withLock { log.append("l\(n)") } },
                .init(id: 2, width: CGFloat(n), queue: two) { lock.withLock { log.append("r\(n)") } },
            ])
        }
        func sent() -> [String] {
            Thread.sleep(forTimeInterval: 0.03)
            return lock.withLock { log.sorted() }
        }
        let patient = CACurrentMediaTime()
        SeamPace.start()
        for n in 1...9 {
            step(n)
            Thread.sleep(forTimeInterval: 0.002)
        }
        let first = sent()
        let third = CACurrentMediaTime()
        SeamPace.drew(1, 1)
        let half = sent()
        SeamPace.drew(2, 1)
        let both = sent()
        // as slow as a busy Mac may be, the patience of 0.1 s would let one through
        if CACurrentMediaTime() - patient < 0.1 {
            ok("two sizes under way at most, and the newest waits", first.filter { $0.hasPrefix("l") }.count == 2)
            ok(
                "it goes out once its page has drawn, each at its own pace",
                half.contains("l9") && !half.contains("r9") && both.contains("r9"))
        }
        step(9)
        ok("the same size is not asked twice", sent() == both)
        step(10)
        SeamPace.stop()
        let inTime = CACurrentMediaTime() - third < 0.1
        Thread.sleep(forTimeInterval: 0.12)
        SeamPace.go()
        if inTime { ok("after the end no size of the seam is sent", !sent().contains("l10")) }
        step(11)
        Thread.sleep(forTimeInterval: 0.12)
        SeamPace.go()
        ok("a page that draws nothing does not stop the other for good", sent().contains("l11"))
        SeamPace.start()
    }

    // a hidden display that macOS moved: the windows may stay there while only corners touch
    let (mac, above) = (
        CGRect(x: 0, y: 0, width: 1728, height: 1117), CGRect(x: -1043, y: -2160, width: 3840, height: 2160)
    )
    let hidden = { (x: CGFloat, y: CGFloat) in CGRect(x: x, y: y, width: 3616, height: 1135) }
    ok(
        "a corner is told from a side the pointer could cross",
        touchesCornersOnly(hidden(1728, 1117), [mac, above]) && touchesCornersOnly(hidden(-4659, -3295), [mac, above])
            && !touchesCornersOnly(hidden(1728, 0), [mac, above]) && !touchesCornersOnly(hidden(1728, 1000), [mac]))

    // room: one part of the hidden display for all of a drag, given back at its end
    a.region = CGRect(x: 4000, y: 4000, width: a.size.width, height: a.size.height)
    a.room = CGRect(x: 4000, y: 4000, width: 1222, height: a.size.height)
    v.takeSize(a, CGSize(width: 900, height: a.size.height))
    ok(
        "at rest the picture is the window's own part again, with no wait",
        a.room == nil && a.sizing == nil && a.size.width == 900 && a.region?.width == 900)
    a.room = CGRect(x: 4000, y: 4000, width: 1222, height: a.size.height)
    a.region = nil
    ok("the room goes with the hidden display", a.room == nil)
    v.setSplitRatio(.even)
    letGo()

    // a click on the handle: the seam goes by itself, and the pages have drawn nothing yet
    do {
        let (from, to) = (seamX(0.5), seamX(0.65))
        for t in [a, b] { t.room = CGRect(x: 4000, y: 4000, width: 1222, height: t.size.height) }
        v.splitState.join = SeamJoin(x: from)
        v.splitState.join?.drawn = [a.id: a.layer.bounds.width, b.id: b.layer.bounds.width]
        var now = CACurrentMediaTime()
        v.splitState.glide = CanvasView.SplitGlide(
            x: from, velocity: 0, targetX: to, leftOrigin: .zero, totalW: all + SplitSeamView.seamWidth,
            height: a.size.height, k: 1, rimX: 0, leftID: a.id, rightID: b.id, response: 0.24, damping: 1, lastAt: now)
        func frames(_ s: Double) -> [CGFloat] {
            (0..<Int(s * 120)).map { _ in
                now += 1.0 / 120
                v.stepSplitGlide(now: now)
                return v.splitState.join?.x ?? a.layer.bounds.width + SplitSeamView.seamWidth / 2
            }
        }
        let still = frames(0.15)
        v.splitState.join?.drawn[a.id] = to  // its last width, at once
        let goes = [from] + frames(0.6)
        let steps = zip(goes.dropFirst(), goes).map { $0 - $1 }
        ok(
            "on its way by itself it waits for the page that grows, then goes on every frame to the end",
            still.allSatisfy { $0 == from } && abs((goes.last ?? 0) - to) < 1 && v.splitState.glide == nil
                && steps.allSatisfy { $0 >= 0 && $0 < (to - from) * 0.1 }
                && steps.prefix(30).allSatisfy { $0 > 0 })
        let box = a.layer.bounds.size
        if let s = IOSurface(properties: [
            .width: Int(box.width) + 10, .height: Int(box.height), .bytesPerElement: 4, .pixelFormat: 0x4247_5241,
        ]) {
            func holds(_ was: CGFloat) -> Bool {
                v.splitState.join = SeamJoin(x: to)
                v.splitState.join?.drawn[a.id] = box.width + was
                v.splitState.join?.since = 1
                return v.showHalf(a, s, nil) && v.splitState.join?.since != nil
            }
            ok("only the page that grows ends the wait for it", holds(50) && !holds(0))
        }
        v.splitState.join = nil
        (a.room, b.room) = (nil, nil)
        v.setSplitRatio(.even)
        letGo()
    }
    ok(
        "a picture never fades into the next by itself: the old one was seen stretched into the new one's cut",
        ["contents", "contentsRect", "contentsCenter", "contentsScale"].allSatisfy {
            a.layer.actions?[$0] is NSNull
        })
    a.room = CGRect(x: 4000, y: 4000, width: 1222, height: a.size.height)
    v.dragSplitSeam(to: seamX(0.62))
    b.room = CGRect(x: 6000, y: 4000, width: 1222, height: b.size.height)
    v.endSplitPair(animated: false)
    ok(
        "left in the middle of a drag, a window gets back the size that is kept",
        a.room == nil && a.want == v.halves(.even).left && v.splits.first?.ratio == .even && !SeamRun.moving)
    a.want = nil
    a.room = CGRect(x: 4000, y: 4000, width: 1222, height: a.size.height)
    a.region = a.room
    v.chromeSized(a.id, CGSize(width: 640, height: a.size.height))
    ok("a size that the seam gave is no size the browser chose", a.room != nil && a.size.width != 640)
}

/// Hover, menus, key caps and motion of the small surfaces: a button keeps its label and its fill, and answers.
func polishRows() {
    func ok(_ name: String, _ cond: Bool) { print(cond ? "PASS" : "FAIL", "polish:", name) }
    guard let dir = ProcessInfo.processInfo.environment["STACK_OUT"] else { return }
    let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    defer { UserDefaults.standard.setVolatileDomain(args, forName: UserDefaults.argumentDomain) }
    let wasSolid = drawSolid
    drawSolid = true
    defer { drawSolid = wasSolid }

    func presses(_ v: NSView) -> [Press] { v.descendants.compactMap { $0 as? Press } }
    /// In and out with the pointer, as mouseEntered and mouseExited do it.
    func comesBack(_ b: Press) -> Bool {
        b.fill(0.10, 0)
        b.fill(0, 0)
        return b.ground != nil && b.layer?.backgroundColor == b.ground?.cgColor
    }

    for theme in ["Graphite", "Paper"] {
        UserDefaults.standard.setVolatileDomain(["theme": theme], forName: UserDefaults.argumentDomain)
        let th = Settings.shared.theme
        let ink = th.ink
        let light = th.light
        let v = CanvasView(frame: NSRect(x: 0, y: 0, width: 900, height: 620))
        v.wantsLayer = true
        v.ink = ink
        let win = NSWindow(contentRect: v.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = v
        defer {
            win.contentView = nil
            win.close()
        }

        let see = Press(title: "x") {}
        see.frame.size = CGSize(width: 60, height: 28)
        see.wantsLayer = true
        see.hoverInk = ink
        see.ground = ink.withAlphaComponent(0.10)
        see.fill(0.10, 0)
        let alpha = see.layer!.backgroundColor!.alpha
        ok("\(theme): a see-through ground gets stronger under the pointer, never solid", alpha > 0.10 && alpha < 0.2)

        let art = CaptureArtifact(
            kind: .screenshot, filename: "shot.png", title: "Screenshot", pixelSize: CGSize(width: 400, height: 300),
            duration: 0, thumbnail: nil, fileURL: URL(fileURLWithPath: "/tmp/nonexistent.png"), isTemporary: true,
            bytes: 1024, copiedToClipboard: false)
        let card = CaptureCardOverlay(artifact: art, needsFolderChoice: true, light: light)
        card.frame.origin = NSPoint(x: 20, y: 20)
        v.addSubview(card)
        let cardButtons = presses(card)
        ok(
            "\(theme): the capture card's buttons keep their fill after the pointer left",
            cardButtons.count > 3 && cardButtons.allSatisfy(comesBack))

        let pill = CaptureRecordingPill(light: light) { 65 }
        let dot = pill.layer?.sublayers?.compactMap { $0.animation(forKey: "pulse") }.first
        pill.stopTimer()  // it takes the pulse off too
        pill.frame.origin = NSPoint(x: 400, y: 560)
        v.addSubview(pill)
        let pillButtons = presses(pill)
        ok(
            "\(theme): Pause and Stop answer the pointer",
            pillButtons.count == 2 && pillButtons.allSatisfy { $0.hoverInk != nil && comesBack($0) })
        ok(
            "\(theme): the recording dot does not pulse at the screen's full rate",
            dot?.preferredFrameRateRange.maximum == Equalizer.pace(0).maximum)

        let hint = FirstRunHintPill(ink: ink, onTour: {}, onShortcuts: {}, onBrowsers: {}, onDismiss: {})
        hint.frame.origin = NSPoint(x: 20, y: 250)
        v.addSubview(hint)
        hint.layoutSubtreeIfNeeded()
        let hintButtons = presses(hint).filter { !$0.title.isEmpty }
        ok(
            "\(theme): the first-run hint's buttons keep their fill after the pointer left",
            hintButtons.count == 3 && hintButtons.allSatisfy(comesBack))

        let crop = CutoutCropOverlay(
            frame: NSRect(x: 0, y: 320, width: 300, height: 220), tileID: 1,
            targetRect: CGRect(x: 10, y: 10, width: 280, height: 200))
        v.addSubview(crop)
        crop.layoutSubtreeIfNeeded()
        ok(
            "\(theme): the cutout's cross keeps its dark plate after the pointer left",
            comesBack(crop.closeBtn) && crop.closeBtn.layer?.cornerRadius == 13)

        let drawer = TabDrawerPopover(
            canvas: v, tileID: 1, windowTitle: "Docs", bundleID: nil, anchorViewRect: .zero,
            initialTabs: [BrowserTab(id: "a", windowID: 1, index: 0, title: "Reference", active: true)],
            previousResponder: nil)
        drawer.frame.origin = NSPoint(x: 560, y: 150)
        v.addSubview(drawer)
        let chores = presses(drawer).filter { $0.title == "Close Dupes" || $0.title == "Sleep Idle" }
        ok(
            "\(theme): Close Dupes and Sleep Idle answer the pointer",
            chores.count == 2 && chores.allSatisfy { $0.hoverInk != nil })

        let prompt = GlassPromptView(
            title: "Rename", subtitle: "A new name for this window", initialText: "Docs", placeholder: "Name",
            confirmTitle: "Rename", cancelTitle: "Cancel", ink: ink, light: light,
            accentFill: Tokens.accentFill(v), onAccent: Tokens.onAccent(v), validate: nil, onConfirm: { _ in },
            onCancel: {})
        prompt.frame.origin = NSPoint(x: 400, y: 340)
        v.addSubview(prompt)

        // the look: every first button under the pointer
        for b in [cardButtons.first, pillButtons.first, hintButtons.first, prompt.cancelButton].compactMap({ $0 }) {
            b.fill(0.10, 0)
        }
        v.layoutSubtreeIfNeeded()
        v.displayIfNeeded()
        CATransaction.flush()
        if let c = CGContext(
            data: nil, width: 1800, height: 1240, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            c.scaleBy(x: 2, y: 2)
            c.setFillColor(th.base.cgColor)
            c.fill(v.bounds)
            // glass draws nothing off the screen: its plate in the solid colour, then what stands on it
            var panels: [(at: CGRect, content: NSView)] = []
            if #available(macOS 26.0, *) {
                for g in v.descendants.compactMap({ $0 as? NSGlassEffectView }) {
                    if let content = g.contentView { panels.append((g.convert(g.bounds, to: v), content)) }
                    g.isHidden = true
                }
            }
            CATransaction.flush()
            v.layer?.render(in: c)
            for (at, content) in panels {
                c.saveGState()
                c.setFillColor(Tokens.solid(light: light).cgColor)
                c.addPath(CGPath(roundedRect: at, cornerWidth: 16, cornerHeight: 16, transform: nil))
                c.fillPath()
                c.translateBy(x: at.minX, y: at.minY)
                content.layer?.render(in: c)
                c.restoreGState()
            }
            try? NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: "\(dir)/polish-buttons-\(light ? "light" : "dark").png"))
        }
        prompt.removeFromSuperview()
        drawer.removeFromSuperview()
        hint.removeFromSuperview()

        v.presentCaptureCard(art, needsFolderChoice: false)
        ok(
            "\(theme): the capture card comes as a toast does, and moves as it fades",
            v.captureCard?.layer?.animation(forKey: "rise") != nil)
        v.dismissCaptureCard(animated: false)

        let rec = Press(title: "") {}
        v.styleFocusBarRecButton(rec, tileID: 7)
        ok(
            "\(theme): the record mark in the focus bar is as quiet as its neighbours",
            rec.contentTintColor == v.ink.withAlphaComponent(Tokens.inkSecondary))
    }

    // the window's menu, key caps, VoiceOver, the way back from Zen
    UserDefaults.standard.setVolatileDomain(["theme": "Graphite"], forName: UserDefaults.argumentDomain)
    let win = CanvasWindow(
        contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: .borderless, backing: .buffered,
        defer: false)
    win.isReleasedWhenClosed = false
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    win.contentView = v
    defer {
        win.contentView = nil
        win.close()
    }
    v.places = [CGRect(x: 4000, y: 4000, width: 1440, height: 900), CGRect(x: 5500, y: 4000, width: 1440, height: 900)]
    v.makeMap()
    v.paintInk(Settings.shared.theme)
    let tiles = [CGWindowID(9901), 9902].enumerated().map { i, id in
        let t = v.add(
            id: id, window: nil2(), size: CGSize(width: 1200, height: 780),
            centre: CGPoint(x: 1340 * CGFloat(i), y: 0), appearing: false)
        t.staged = true
        return t
    }

    let lines = v.tileMenu(tiles[0]).items
    func parted(_ i: Int?) -> Bool { i.map { $0 > 0 && lines[$0 - 1].isSeparatorItem } ?? false }
    let live = [Copy.Strip.needMoreLive, Copy.Strip.keepLive(0, v.maxPinnedLive)]
    ok(
        "the window's menu parts the window's lines, the browser's and the picture's",
        parted(lines.firstIndex { live.contains($0.title) })
            && parted(lines.firstIndex { $0.title == Copy.key("screenshot").title }))

    v.openSwitcher()
    let caps = (v.switcher?.field.window?.contentView?.descendants ?? [])
        .compactMap { $0 as? NSTextField }.filter { $0.layer?.cornerRadius == Tokens.Radius.keyCap }
    ok(
        "the switcher's key caps hold their text in the middle (\(caps.count))",
        !caps.isEmpty && caps.allSatisfy { $0.cell is VerticallyCenteredTextFieldCell })
    v.closeModal(animated: false)

    let item = v.accessibilityChildren()?.compactMap { $0 as? AXItem }.first
    let menu = item.flatMap { Mirror(reflecting: $0).children.first { $0.label == "menu" }?.value }
    ok("VoiceOver can open a window's menu", menu.map { "\($0)" != "nil" } ?? false)

    v.layoutToolbar()
    v.setZen(true, animated: false)
    v.setZen(false, animated: true)
    let back = (v.toolbar?.layer?.animation(forKey: "zenExpand") as? CABasicAnimation)?.fromValue as? NSValue
    ok("the toolbar comes back from above, the way it left", (back?.caTransform3DValue.m42 ?? 0) > 0)
}

/// Work done ahead or done later, so that no frame waits for it.
func coldPathRows() {
    func ok(_ name: String, _ cond: Bool) { print(cond ? "PASS" : "FAIL", "cold path:", name) }
    func wait(_ done: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !done(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }

    var icon: Any?
    CanvasView.loadAppIconAsync(bundleID: "com.apple.finder") { icon = $0?.layerContents }
    wait { icon != nil }
    ok(
        "a window's app icon is finished pixels before the commit that shows it",
        icon.map { CFGetTypeID($0 as CFTypeRef) == CGImage.typeID } ?? false)

    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    v.places = [CGRect(x: 4000, y: 4000, width: 1728, height: 1085)]
    for i in 0..<2 {
        v.add(
            id: CGWindowID(9911 + i), window: nil2(), size: CGSize(width: 900, height: 700),
            centre: CGPoint(x: 1000 * CGFloat(i), y: 0), appearing: false
        ).staged = true
    }
    v.cam = v.allView()!
    v.apply()
    v.boxBegin(CGPoint(x: 1, y: 1), adds: false, flips: false)
    v.boxTo(CGPoint(x: 1727, y: 1116))
    ok("a box drag marks its windows and builds no bar", v.chosen.count == 2 && v.pickBar == nil)
    v.boxEnd()
    ok("the selection's bar comes when you let go", v.pickBar != nil)
    ok(
        "the eye is the mark of Hide Contents alone",
        Copy.icons.filter { $0.value.hasPrefix("eye.") }.keys.sorted() == ["conceal", "reveal"]
            && Copy.icon("zen") != nil)
    v.choose([])

    let app = URL(fileURLWithPath: "/System/Applications/Calculator.app")
    let key = "\(app.resolvingSymlinksInPath().path)#30" as NSString
    NewWindowPopoverView.warmIcons(browsers: [app], webApps: [])
    wait { NewWindowPopoverView.sharedIconCache.object(forKey: key) != nil }
    ok("the launcher's icons are drawn ahead", NewWindowPopoverView.sharedIconCache.object(forKey: key) != nil)
}
