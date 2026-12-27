// The playing bar against real players, off the screen: the app's own looks, card and keys on real windows of a
// test browser (tests/players/browser.mjs). tests/players.sh builds and runs it; it is never part of the app.
import AppKit

func runPlayers() {
    let base = "http://127.0.0.1:8941/"
    // The standard settings, not yours: with your playing bar off, its half-second look at the keys never ran.
    UserDefaults.standard.setVolatileDomain(Settings.defaults, forName: UserDefaults.argumentDomain)
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    func get(_ s: String) -> String { (try? String(contentsOf: URL(string: base + s)!, encoding: .utf8)) ?? "" }
    func truth() -> [String: String] {
        (try? JSONSerialization.jsonObject(with: Data(get("truth").utf8)) as? [String: String]) ?? [:]
    }
    func js(_ p: String, _ s: String) { _ = value(p, s) }
    func value(_ p: String, _ s: String) -> String {
        get("do?p=\(p)&js=" + s.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
    }
    func row(_ ok: Bool, _ s: String) { log("\(ok ? "PASS" : "FAIL") \(s)") }
    var looked = 0.0
    func until(_ s: Double, _ done: () -> Bool) -> Int? {
        let t = CACurrentMediaTime()
        while CACurrentMediaTime() - t < s {
            if CACurrentMediaTime() - looked > 2 {
                looked = CACurrentMediaTime()
                v.lookMedia()
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            if done() { return Int((CACurrentMediaTime() - t) * 1000) }
        }
        return nil
    }
    func webApp() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.localizedName == "Chukki Test Player" }
    }
    if CommandLine.arguments.contains("real") { return runReal(v, get) }
    let pid = pid_t(get("ready"))!
    // macOS can be slow to start it
    for _ in 0..<100 where webApp() == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    let shim = webApp()
    guard AXIsProcessTrusted(), let shim else {
        return log("FAIL the test could not start: Accessibility \(AXIsProcessTrusted()), web app \(shim != nil)")
    }
    var of: [String: Tile] = [:]
    _ = get("show")
    for _ in 0..<100
    where axWindows(shim.processIdentifier).isEmpty
        || axWindows(pid).filter({ w in
            ["Test Player", "Frame Player", "In front"].contains {
                (axString(w, kAXTitleAttribute) ?? "").hasPrefix($0)
            }
        }).count < 3
    { usleep(100_000) }  // a new Chrome can be slow to name its windows
    for (p, w) in axWindows(shim.processIdentifier).map({ (shim.processIdentifier, $0) })
        + axWindows(pid).map({ (pid, $0) })
    {
        let s = axString(w, kAXTitleAttribute) ?? ""
        let name =
            p != pid
            ? "app"
            : s.hasPrefix("Test Player")
                ? "window" : s.hasPrefix("Frame Player") ? "frame" : s.hasPrefix("In front") ? "tab" : nil
        guard let name, let id = axWindowID(w) else { continue }
        let t = v.add(id: id, window: nil2(), size: CGSize(width: 500, height: 760), centre: .zero, appearing: false)
        t.ax = w
        t.ownerPid = p
        t.tabTitle = s
        t.appName = name == "app" ? "Chukki Test Player" : nil
        t.staged = true
        of[name] = t
    }
    row(
        of.count == 4 && of["app"]?.isWeb == true && of["window"]?.isWeb == false,
        "an installed web app, a window, a page with a player in a frame and a window with the player in a tab behind: \(of.keys.sorted())"
    )
    guard of.count == 4, truth().count == 4 else { return log("FAIL no answer from the pages: \(truth())") }
    func card(_ n: String) -> Track? { of[n].flatMap { t in v.playing.first { $0.tile == t.id } } }
    func says(_ n: String, _ on: Bool) -> Bool { card(n)?.on == on || !on && card(n) == nil }
    func plays(_ n: String) -> Bool { truth()[n]?.hasPrefix("plays") == true }
    /// The keys are pressed one after the other; each page does it soon and leaves the others alone. All pages and
    /// cards are still right 6 s after the last press (a press counts 5 s by itself), so one wait serves them all.
    func press(_ keys: [(String, Bool)], _ how: String, last: () -> Void = {}) {
        var want = Dictionary(uniqueKeysWithValues: of.keys.map { ($0, plays($0)) })
        var took: [Int?] = []
        for (n, on) in keys {
            guard let t = card(n) else {
                took.append(nil)
                continue
            }
            want[n] = on
            v.playPause(t)
            let ms = until(3) { plays(n) == on }
            took.append(want.allSatisfy { plays($0) == $1 } ? ms : nil)
        }
        last()
        _ = until(6.5) { false }
        let now = want.keys.sorted().map { (n: $0, page: plays($0), card: says($0, true)) }
        let right = now.allSatisfy { $0.page == want[$0.n] && $0.card == want[$0.n] }
        for ((n, on), ms) in zip(keys, took) {
            row(
                ms != nil && right,
                "\(how): \(on ? "play" : "stop") on \(n), the page did it after \(ms ?? -1) ms, 6 s after the last press \(now.map { "\($0.n) page \($0.page) card \($0.card)" })"
            )
        }
    }
    /// How long the window in the back takes to stand where it is told, at its new size.
    func move(_ d: CGFloat) -> Int {
        guard let ax = of["tab"]?.ax, let r = axFrame(ax) else { return -1 }
        var p = CGPoint(x: r.minX + d, y: r.minY + d)
        var s = CGSize(width: r.width + d, height: r.height - d)
        let t = CACurrentMediaTime()
        AXUIElementSetAttributeValue(ax, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
        AXUIElementSetAttributeValue(ax, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
        while CACurrentMediaTime() - t < 2 {
            if let n = axFrame(ax), abs(n.minX - p.x) < 1, abs(n.minY - p.y) < 1, abs(n.width - s.width) < 1,
                abs(n.height - s.height) < 1
            {
                return Int((CACurrentMediaTime() - t) * 1000)
            }
            usleep(4_000)
        }
        log(
            "moves: told \(Int(p.x)),\(Int(p.y)) \(Int(s.width))x\(Int(s.height)), stands \(axFrame(ax).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "nowhere"), was \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))"
        )
        return -1
    }
    // One dark window over the whole screen, so that Stage Manager's strip is covered too. Chrome can answer a minimise
    // with yes and do nothing, and in an app hidden with Command-H its titles stand still (the canvas brings such an
    // app back).
    let lid = NSWindow(
        contentRect: NSScreen.screens.first?.frame ?? .zero, styleMask: .borderless, backing: .buffered, defer: false)
    lid.isReleasedWhenClosed = false
    lid.level = .floating
    lid.backgroundColor = .darkGray
    func cover(_ on: Bool) {
        on ? lid.orderFrontRegardless() : lid.orderOut(nil)
        _ = on ? shim.hide() : shim.unhide()  // in the strip, a web app does not notice what covers it
    }
    let slow = [move(24), move(-24), move(24), move(-24)]
    // a page shows itself to Accessibility once it was painted; on the canvas the saver sees to that
    // (Saver.swift)
    _ = get("show")
    for n in ["app", "window"] { js(n, "a.play()") }
    row(until(12) { says("app", true) && says("window", true) } != nil, "two players play, both are in the bar")
    row(
        until(8) { card("app")?.title == "Song 1" && of["app"]!.songKeys.allSatisfy { $0 != nil } } != nil,
        "the web app's song and its three keys: \(card("app")?.title ?? "-") by \(card("app")?.by ?? "-")")
    let open = [move(24), move(-24), move(24), move(-24)]
    row(
        !open.contains(-1) && open.max()! <= max(slow.max()! + 60, 120),
        "windows go where they are told as fast with the keys open: before \(slow) ms, now \(open) ms")
    if CommandLine.arguments.contains("moves") {
        for _ in 0..<4 { log("moves: \([move(24), move(-24), move(24), move(-24)]) ms") }
        return closeKeys()
    }
    func seek(_ how: String) {
        func sec() -> Double { Double(get("do?p=app&js=a.currentTime")) ?? -1 }
        for (f, at) in [(0.7, 42.0), (0.1, 6)] {
            guard let t = card("app") else { return row(false, "\(how): no web app in the bar") }
            v.seek(t, to: f)
            let ms = until(5) { abs(sec() - at) < 4 }
            let is1 = sec()
            _ = until(1) { false }
            row(
                ms != nil && plays("app"),
                "\(how): the line let go at \(Int(f * 100))% of 60 s, the page is at \(Int(is1)) s after \(ms ?? -1) ms and plays"
            )
        }
    }
    /// YouTube Music beside Spotify: no title, no cover, a grey key, and a seek that did nothing.
    func hard(_ how: String) {
        func sec() -> Double { Double(get("do?p=app&js=a.currentTime")) ?? -1 }
        let all = "[...document.body.children].filter(e=>e!=a)"
        let app = of["app"]!
        let song = card("app")?.title ?? "-"
        // Two places asked for at once: the last one counts.
        if let t = card("app") {
            v.seek(t, to: 0.7)
            _ = until(0.15) { false }
            v.seek(t, to: 0.2)
        }
        let two = until(6) { abs(sec() - 12) < 4 }
        _ = until(1.5) { false }
        row(
            two != nil && abs(sec() - 14) < 6,
            "\(how): two places 0.15 s apart, the page is at \(Int(sec())) s, the last asked for was 12")
        // The page makes a new slider.
        js("app", "{const o=s,n=o.cloneNode();n.oninput=o.oninput;o.replaceWith(n)}")
        if let t = card("app") { v.seek(t, to: 0.7) }
        let new = until(6) { abs(sec() - 42) < 4 }
        row(new != nil, "\(how): a seek when the page has a new slider, at \(Int(sec())) s after \(new ?? -1) ms")
        // A page that does not take steps that come at once, and puts its slider back.
        js(
            "app",
            "{const r=s,o=document.createElement('div');window.range=r;o.id='s';o.tabIndex=0;o.role='slider';o.ariaLabel='Seek';o.ariaValueMin=0;o.ariaValueMax=60;o.style='width:88%;height:20px;margin:30px auto;background:#555';let l=0,x=0;const tell=v=>o.ariaValueNow=Math.round(v);tell(a.currentTime);window.tellS=()=>tell(a.currentTime);a.addEventListener('timeupdate',tellS);o.onkeydown=e=>{const k={ArrowRight:1,ArrowUp:1,ArrowLeft:-1,ArrowDown:-1}[e.key];if(!k)return;const n=performance.now(),d=n-l;l=n;x=+o.ariaValueNow+k;tell(x);if(d>25)a.currentTime=x};r.replaceWith(o)}"
        )
        app.songAt = -99
        app.songName = nil
        _ = until(5) { app.songSlider != nil && app.songBar.flatMap { axString($0, kAXRoleAttribute) } != nil }
        if let t = card("app") { v.seek(t, to: 0.2) }
        let slow = until(12) { abs(sec() - 12) < 3 }
        row(slow != nil, "\(how): a page that takes one step at a time, at \(Int(sec())) s after \(slow ?? -1) ms")
        js("app", "a.removeEventListener('timeupdate',tellS);s.replaceWith(range)")
        // The page shows nothing to a reader while its sound goes on.
        js("app", "document.title=h.textContent+' | Chukki Test Player'")
        _ = until(3) { false }
        js("app", all + ".forEach(e=>e.inert=true)")
        let gone = until(8) { app.songKeysHeard[1] == nil }
        _ = until(2.5) { false }
        row(
            gone != nil && card("app")?.title == song && card("app")?.on == true,
            "\(how): the page is empty, the card still says \(card("app")?.title ?? "-") and plays \(card("app")?.on == true)"
        )
        js("app", "setTimeout(()=>" + all + ".forEach(e=>e.inert=false),1000)")
        if let t = card("app") { v.playPause(t) }
        let off = until(5) { !plays("app") }
        _ = until(1) { false }
        row(
            off != nil && says("app", false) && !app.deaf && plays("window"),
            "\(how): stop asked while it is empty, it stood after \(off ?? -1) ms, the key is \(app.deaf ? "off" : "on"), the other plays \(plays("window"))"
        )
        if let t = card("app") { v.playPause(t) }
        _ = until(4) { plays("app") && says("app", true) }
        js("app", all + ".forEach(e=>e.inert=true)")
        _ = until(8) { app.songKeysHeard[1] == nil }
        _ = until(5) { false }
        js("app", all + ".forEach(e=>e.inert=false)")
        let back = until(6) {
            app.songKeys.allSatisfy { $0 != nil } && app.songKeysHeard[1] != nil && card("app")?.title == song
                && card("app")?.by == "Test Band" && app.songSlider != nil
        }
        row(back != nil, "\(how): the page is there again, title, artist, line and keys after \(back ?? -1) ms")
        js("app", "document.title='Test Player'")
    }
    let quick = CommandLine.arguments.contains("quick")  // only the song's line and the page of posts
    for (how, state) in CommandLine.arguments.contains("last") ? [] : [("in sight", "show"), ("covered", "hide")] {
        if quick {
            cover(state == "hide")
            _ = until(2) { false }
            seek(how)
            hard(how)
            continue
        }
        cover(state == "hide")
        let there = until(5) {
            let t = truth()
            return ["app", "window"].allSatisfy { t[$0]?.contains(state == "hide" ? "hidden" : "visible") == true }
        }
        row(there != nil, "\(how): \(truth())")
        // A page that was never in sight shows no buttons, so every row after this would fail for that reason
        if there == nil { return log("FAIL stopped: the test windows must be \(how), is another window over them?") }
        js("frame", "a.play()")
        row(until(12) { says("frame", true) } != nil, "\(how): the player in a frame is in the bar")
        // the web app and the window each play on while the other one stands
        press([("app", false), ("frame", false)], how)
        press([("app", true), ("window", false), ("frame", true)], how)
        press([("window", true)], how) {
            for _ in 0..<2 {
                if let t = card("app") { v.playPause(t) }
                _ = until(0.15) { false }
            }
        }
        row(
            plays("app") && says("app", true),
            "\(how): stop and play 0.15 s apart, it plays: page \(plays("app")) card \(says("app", true))")
        js("frame", "a.pause()")
        _ = until(6) { says("frame", false) }
        guard card("app") != nil else {
            row(false, "\(how): the web app left the bar")
            continue
        }
        let old = card("app")?.title
        if let t = card("app") { v.press(t, 2) }
        let ms = until(4) { card("app")?.title != old }
        row(
            ms != nil && truth()["app"]?.hasSuffix(card("app")?.title ?? "-") == true,
            "\(how): next, the card says \(card("app")?.title ?? "-") after \(ms ?? -1) ms")
        seek(how)
        hard(how)
        for n in ["app", "window"] {
            js(n, "a.pause()")
            let off = until(6) { says(n, false) }
            js(n, "a.play()")
            let on = until(6) { says(n, true) }
            row(
                off.map { $0 <= 1200 } == true && on != nil,
                "\(how): \(n) stopped on its page, the card knew after \(off ?? -1) ms; played there, after \(on ?? -1) ms"
            )
        }
    }
    for n in ["app", "window"] { js(n, "a.pause()") }
    _ = until(6) { says("app", false) && says("window", false) }
    cover(false)
    if !quick {
        js("tab", "a.play()")
        row(until(12) { says("tab", true) } != nil, "a player in a tab behind another is in the bar")
        if ProcessInfo.processInfo.arguments.contains("mackey") {
            press([("tab", false)], "a tab behind, with the Mac's key")
            press([("tab", true)], "a tab behind, with the Mac's key")
        }
    }
    // A page of posts: the first has a stopped video with a Play button, the one that sounds has no button.
    js("tab", "a.pause()")
    _ = until(6) { says("tab", false) }
    _ = get("show")
    // both pages at once, so each wait serves the two
    let posts = ["app", "window"]
    for n in posts { js(n, "location='/?posts'") }
    for n in posts {
        _ = until(4) { value(n, "document.title") == "Home / Posts" }
        js(n, "a.play()")
    }
    var at: [String: [Double]] = [:]
    for n in posts {
        let seen = until(8) {
            let p = value(
                n,
                "(()=>{const r=v.getBoundingClientRect(),y=outerHeight-innerHeight;return [r.left/outerWidth,(r.top+y)/outerHeight,r.width/outerWidth,r.height/outerHeight].join()})()"
            ).split(separator: ",").compactMap { Double($0) }
            at[n] = p
            return p.count == 4 && p.allSatisfy(\.isFinite) && p[2] > 0
        }  // a window that comes back from hidden is 0 wide for a moment
        if seen == nil { row(false, "the page of posts, \(n), is on the screen: \(at[n] ?? [])") }
    }
    for n in posts {
        let ms = until(12) {
            // what the app finds in the window's pictures (VideoPart.swift) while it sounds; none are taken here
            for m in posts {
                guard let t = of[m], let p = at[m], p.count == 4, t.media == .audio else { continue }
                t.videoPart = CGRect(x: p[0], y: p[1], width: p[2], height: p[3])
                Tile.lock.lock()
                t.video.part = t.videoPart
                Tile.lock.unlock()
            }
            return card(n)?.on == true && card(n)?.title == "Every time I talk about this"
        }
        row(
            ms != nil && card(n)?.by == "Aaron" && of[n]!.song?.cover == nil,
            "a video in a page of posts, \(n): \(card(n).map { "\($0.title) by \($0.by), plays \($0.on)" } ?? "not in the bar") after \(ms ?? -1) ms, no avatar as its cover \(of[n]!.song?.cover == nil)"
        )
    }
    _ = until(6) { false }
    for n in posts { row(says(n, true), "it stays while it plays, \(n)") }
    for n in posts {
        js(n, "a.pause()")
        row(until(8) { says(n, false) } != nil, "and stops with it, \(n)")
    }
    if let c = card("app") {
        v.playPause(c)
        let ms = until(3) { plays("app") }
        _ = until(5) { false }
        row(
            ms != nil && says("app", true) && says("window", false),
            "play in the bar starts that video and no other, after \(ms ?? -1) ms")
    } else {
        row(false, "the stopped video left the bar")
    }
    // Synthetic YouTube-watch-style fixture on the installed web app (`app`): video + scrubber above bottom 112 pt
    // strip, channel avatar + stat row inside bottom strip. PlayBar must show video title + channel name and leave
    // song.cover == nil.
    if let wt = of["app"] {
        js("app", "a.pause()")
        js("window", "a.pause()")
        _ = until(4) { says("app", false) && says("window", false) }
        _ = get("show")
        wt.song = nil
        wt.art = nil
        wt.artOf = nil
        wt.soundOf = nil
        wt.videoPart = .null
        wt.videoAt = 0
        wt.songName = nil
        wt.songAt = -99
        wt.songTitle = ""
        wt.songHeard = Song()
        wt.songKeys = [nil, nil, nil]
        wt.songKeysHeard = [nil, nil, nil]
        wt.songSlider = nil
        wt.songBar = nil
        Tile.lock.lock()
        wt.video = VideoPart()
        Tile.lock.unlock()
        v.mediaState.cache.invalidate(for: wt.id)
        js("app", "location='/?watch&t=Sample+Video+Title&app=Chukki+Test+Player'")
        _ = until(4) { value("app", "document.title") == "Sample Video Title - Chukki Test Player" }
        wt.tabTitle = "Sample Video Title - Chukki Test Player"
        js("app", "a.play()")
        let watchMS = until(10) {
            card("app")?.on == true && card("app")?.title == "Sample Video Title"
                && card("app")?.by == "Channel Name"
        }
        row(
            watchMS != nil && card("app")?.by == "Channel Name" && wt.song?.cover == nil,
            "watch fixture rejects channel row/avatar: title=\"\(card("app")?.title ?? "-")\" by=\"\(card("app")?.by ?? "-")\" coverNil=\(wt.song?.cover == nil) after \(watchMS ?? -1) ms"
        )
        // Navigate Video A -> Video B while playing: title updates promptly and artOf does not stay pinned to Video A.
        js("app", "document.title='Video A - Chukki Test Player';h.textContent='Video A'")
        wt.tabTitle = "Video A - Chukki Test Player"
        wt.artOf = "Video A"
        _ = until(6) { card("app")?.title == "Video A" }
        js("app", "document.title='Video B - Chukki Test Player';h.textContent='Video B'")
        wt.tabTitle = "Video B - Chukki Test Player"
        v.invalidateStaleMediaForTitleChange(wt, newPage: "Video B - Chukki Test Player")
        let navMS = until(8) { card("app")?.title == "Video B" }
        row(
            navMS != nil && wt.artOf != "Video A",
            "watch fixture Video A -> Video B updates title and clears stale artOf after \(navMS ?? -1) ms")
        js("app", "a.pause()")
    }
    closeKeys()
}

/// tests/players.sh real: the app against real pages, not ours: all play at once, and each is stopped, started and
/// moved while the others go on. YouTube Music and Spotify are not tested here.
func runReal(_ v: CanvasView, _ get: (String) -> String) {
    func js(_ n: String, _ s: String) -> String {
        get("do?p=\(n)&js=" + s.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
    }
    func row(_ ok: Bool, _ s: String) { log("\(ok ? "PASS" : "FAIL") \(s)") }
    var looked = 0.0
    func until(_ s: Double, _ done: () -> Bool) -> Int? {
        let t = CACurrentMediaTime()
        while CACurrentMediaTime() - t < s {
            if CACurrentMediaTime() - looked > 2 {
                looked = CACurrentMediaTime()
                v.lookMedia()
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            if done() { return Int((CACurrentMediaTime() - t) * 1000) }
        }
        return nil
    }
    func sec(_ n: String) -> Double { Double(js(n, "tcPlayer.currentTime")) ?? -1 }
    func plays(_ n: String) -> Bool { js(n, "!tcPlayer.paused") == "true" }
    let pid = pid_t(get("ready")) ?? 0
    let places = (try? JSONSerialization.jsonObject(with: Data(get("real").utf8)) as? [String: [Double]]) ?? [:]
    guard AXIsProcessTrusted(), !places.isEmpty else {
        return log("FAIL no real page started: Accessibility \(AXIsProcessTrusted())")
    }
    var of: [String: Tile] = [:]
    _ = until(3) { false }
    _ = until(90) {
        usleep(200_000)
        return axWindows(pid).count >= places.count
    }  // none is told while you are in another Space
    for w in axWindows(pid) {
        guard let f = axFrame(w), let id = axWindowID(w),
            let n = places.first(where: { abs($0.value[0] - f.minX) < 8 && abs($0.value[1] - f.minY) < 8 })?.key
        else { continue }
        let t = v.add(id: id, window: nil2(), size: f.size, centre: .zero, appearing: false)
        t.ax = w
        t.ownerPid = pid
        t.tabTitle = axString(w, kAXTitleAttribute)
        t.appName = n
        t.staged = true
        hookWeb.insert(id)
        of[n] = t
    }
    row(of.count == places.count, "\(of.count) real pages play at once: \(of.keys.sorted())")
    func card(_ n: String) -> Track? { v.playing.first { $0.tile == of[n]!.id } }
    var known: [String: Int] = [:]
    let t0 = CACurrentMediaTime()
    _ = until(30) {
        for n in of.keys where known[n] == nil && card(n)?.on == true && of[n]!.songKeys[1] != nil {
            known[n] = Int((CACurrentMediaTime() - t0) * 1000)
        }
        return known.count == of.count
    }
    for (how, state) in [("in sight", "show"), ("covered", "hide")] {
        _ = get("real?" + state)
        _ = until(2) { false }
        for n in of.keys.sorted() {
            let t = of[n]!
            if !plays(n) { _ = js(n, "tcPlayer.play()") }
            _ = until(8) { card(n)?.on == true && t.songKeys[1] != nil }
            let of1 = Double(js(n, "tcPlayer.duration")) ?? 0
            if !plays(n) {
                log(
                    "INFO \(how) \(n): the page itself does not play, left out: \(js(n, "[document.title, window.tcPlayer ? [tcPlayer.currentTime, tcPlayer.duration, tcPlayer.ended, tcPlayer.muted] : 'no player', document.querySelector('.ytp-error, .yt-playability-error-supported-renderers')?.innerText].join(' | ')").prefix(260))"
                )
                continue
            }
            row(
                card(n)?.on == true && t.songKeys[1] != nil,
                "\(how) \(n): known after \(known[n] ?? -1) ms, \"\(card(n)?.title.prefix(60) ?? "-")\" by \"\(card(n)?.by.prefix(40) ?? "-")\", cover \(t.song?.cover != nil), keys \(t.songKeys.map { $0 == nil ? "-" : "+" }.joined()), line \(t.songSlider != nil), its length says \(Int(v.songSpots["\(t.id)"]?.of ?? -1)) of \(Int(of1)) s"
            )
            if t.songKeys[1] == nil, let page = t.ax.flatMap(pageIn) {
                var v: CFTypeRef?
                AXUIElementCopyParameterizedAttributeValue(
                    page, "AXUIElementsForSearchPredicate" as CFString,
                    [
                        "AXSearchKey": "AXAnyTypeSearchKey", "AXDirection": "AXDirectionNext", "AXResultsLimit": 3000,
                        "AXVisibleOnly": false, "AXImmediateDescendantsOnly": false,
                    ] as CFDictionary, &v)
                let says = (v as? [AXUIElement] ?? []).compactMap { e -> String? in
                    let r = axString(e, kAXRoleAttribute) ?? ""
                    let u = axString(e, kAXSubroleAttribute) ?? ""
                    guard r == "AXButton" || r.contains("ideo") || u.contains("ideo") || u.contains("udio") else {
                        return nil
                    }
                    var a: CFArray?
                    AXUIElementCopyActionNames(e, &a)
                    let f = axFrame(e) ?? .zero
                    return
                        "\(r) \(u) \(axWords(e).prefix(22)) \(Int(f.width))x\(Int(f.height)) \((a as? [String] ?? []).contains(kAXPressAction))"
                }
                log(
                    "INFO \(how) \(n): no key found in \((v as? [AXUIElement] ?? []).count) elements: \(says.filter { $0.lowercased().contains("pla") || $0.lowercased().contains("pau") || $0.contains("ideo") || $0.contains("udio") }.prefix(14)), buttons \(says.count)"
                )
            }
            guard card(n) != nil else { continue }
            for on in [false, true] {
                let others = of.keys.filter { $0 != n && plays($0) }.sorted()
                if let c = card(n) { v.playPause(c) }
                let ms = until(4) { plays(n) == on }
                _ = until(1.5) { false }
                let still = others.filter(plays)
                row(
                    ms != nil && plays(n) == on && card(n)?.on == on && still == others,
                    "\(how) \(n): \(on ? "play" : "stop"), the page did it after \(ms ?? -1) ms, then page \(plays(n)) card \(card(n)?.on == true), others \(still == others ? "go on" : "changed: \(others) to \(still)")"
                )
            }
            if state == "show" {
                for on in [false, true] {
                    _ = js(n, on ? "tcPlayer.play()" : "tcPlayer.pause()")
                    let ms = until(6) { card(n)?.on == on }
                    row(
                        ms.map { $0 < 1500 } == true,
                        "\(how) \(n): \(on ? "played" : "stopped") on the page, the bar knew after \(ms ?? -1) ms")
                }
            }
            if n == "TED" {
                guard let c = card(n) else { continue }
                v.seek(c, to: 0.6)
                _ = until(5) { false }
                let at = sec(n)
                let says =
                    v.songSpots["\(t.id)"].map { Double($0.part(c.on ? CACurrentMediaTime() : $0.read)) * of1 } ?? -1
                row(
                    abs(at - 0.6 * of1) > 60 && abs(says - at) < 5,
                    "\(how) \(n): its line takes no steps, so the bar goes back to where the page is: \(Int(at)) s, the bar says \(Int(says)) s"
                )
                continue
            }
            guard t.songSlider != nil, of1 > 0 else {
                log("INFO \(how) \(n): no line to seek on")
                continue
            }
            for (f, g, what) in [
                (0.6, 0.6, "on"), (0.2, 0.2, "back"), (0.8, 0.3, "two at once"), (0.5, 0.5, "while it stands"),
            ].prefix(state == "show" ? 4 : 2) {
                if what == "while it stands" {
                    _ = js(n, "tcPlayer.pause()")
                    _ = until(3) { card(n)?.on == false }
                }
                guard let c = card(n) else {
                    row(false, "\(how) \(n): left the bar")
                    break
                }
                v.seek(c, to: f)
                if g != f {
                    _ = until(0.15) { false }
                    v.seek(c, to: g)
                }
                let give = max(of1 * 0.03, 3)
                let ms = until(9) { abs(sec(n) - g * of1) < give }
                _ = until(2.5) { false }
                let at = sec(n)
                let says =
                    v.songSpots["\(t.id)"].map { Double($0.part(c.on ? CACurrentMediaTime() : $0.read)) * of1 } ?? -1
                row(
                    ms.map { $0 < 1000 } == true && abs(at - g * of1) < give + 5 && abs(says - at) < max(of1 * 0.02, 4),
                    "\(how) \(n): seek \(what) to \(Int(g * 100))% of \(Int(of1)) s, there after \(ms ?? -1) ms, 2.5 s later the page is at \(Int(at)) s, the bar says \(Int(says)) s"
                )
            }
            _ = js(n, "tcPlayer.play()")
        }
    }
    closeKeys()
}
