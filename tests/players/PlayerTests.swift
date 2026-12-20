// The playing bar against real players, off the screen: the app's own looks, card and keys on real windows of a
// test browser (tests/players/browser.mjs). tests/players.sh builds and runs it; it is never part of the app.
import AppKit

func runPlayers() {
    let base = "http://127.0.0.1:8941/"
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    v.wantsLayer = true
    func get(_ s: String) -> String { (try? String(contentsOf: URL(string: base + s)!, encoding: .utf8)) ?? "" }
    func truth() -> [String: String] {
        (try? JSONSerialization.jsonObject(with: Data(get("truth").utf8)) as? [String: String]) ?? [:]
    }
    func js(_ p: String, _ s: String) {
        _ = get("do?p=\(p)&js=" + s.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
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
    /// The key of n is pressed; the page and the card are right soon, and still 6 s later (a press counts 5 s
    /// by itself).
    func press(_ n: String, _ on: Bool, _ how: String) {
        guard let t = card(n) else { return row(false, "\(how): \(n) is not in the bar") }
        let others = of.keys.filter { $0 != n }.sorted()
        let was = others.map(plays)
        v.playPause(t)
        let ms = until(3) { plays(n) == on }
        _ = until(6.5) { false }
        row(
            ms != nil && plays(n) == on && says(n, on) && others.map(plays) == was
                && others.allSatisfy { says($0, plays($0)) },
            "\(how): \(on ? "play" : "stop") on \(n), the page did it after \(ms ?? -1) ms, 6 s later page \(plays(n)) card \(says(n, true)), others \(others.map { "\($0) page \(plays($0)) card \(says($0, true))" })"
        )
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
    for (how, state) in [("in sight", "show"), ("covered", "hide")] {
        if quick {
            _ = get(state)
            _ = until(1) { false }
            seek(how)
            hard(how)
            continue
        }
        _ = get(state)
        _ = until(0.8) { false }
        let t = truth()
        row(
            ["app", "window"].allSatisfy { t[$0]?.contains(state == "hide" ? "hidden" : "visible") == true },
            "\(how): \(t)")
        for n in ["app", "window"] {
            press(n, false, how)
            press(n, true, how)
        }
        js("frame", "a.play()")
        row(until(12) { says("frame", true) } != nil, "\(how): the player in a frame is in the bar")
        press("frame", false, how)
        press("frame", true, how)
        js("frame", "a.pause()")
        _ = until(6) { says("frame", false) }
        guard let t = card("app") else {
            row(false, "\(how): the web app left the bar")
            continue
        }
        v.playPause(t)
        _ = until(0.15) { false }
        if let t = card("app") { v.playPause(t) }
        _ = until(6) { false }
        row(
            plays("app") && says("app", true),
            "\(how): stop and play 0.15 s apart, it plays: page \(plays("app")) card \(says("app", true))")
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
    if !quick {
        js("tab", "a.play()")
        row(until(12) { says("tab", true) } != nil, "a player in a tab behind another is in the bar")
        if ProcessInfo.processInfo.arguments.contains("mackey") {
            press("tab", false, "a tab behind, with the Mac's key")
            press("tab", true, "a tab behind, with the Mac's key")
        }
    }
    // A page of posts: the first has a stopped video with a Play button, the one that sounds has no button.
    js("tab", "a.pause()")
    _ = until(6) { says("tab", false) }
    _ = get("show")
    for n in ["app", "window"] {
        js(n, "location='/?posts'")
        _ = until(4) {
            get("do?p=\(n)&js=" + "document.title".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
                == "Home / Posts"
        }
        js(n, "a.play()")
        var at: [Double] = []
        let t = of[n]!
        let seen = until(8) {
            at = get(
                "do?p=\(n)&js="
                    + "(()=>{const r=v.getBoundingClientRect(),y=outerHeight-innerHeight;return [r.left/outerWidth,(r.top+y)/outerHeight,r.width/outerWidth,r.height/outerHeight].join()})()"
                    .addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            ).split(separator: ",").compactMap { Double($0) }
            return at.count == 4 && at.allSatisfy(\.isFinite) && at[2] > 0
        }  // a window that comes back from hidden is 0 wide for a moment
        if seen == nil { row(false, "the page of posts, \(n), is on the screen: \(at)") }
        // what the app finds in the window's pictures (VideoPart.swift) while it sounds; none are taken
        // here
        let ms = until(12) {
            if at.count == 4, t.media == .audio {
                t.videoPart = CGRect(x: at[0], y: at[1], width: at[2], height: at[3])
                Tile.lock.lock()
                t.video.part = t.videoPart
                Tile.lock.unlock()
            }
            return card(n)?.on == true && card(n)?.title == "Every time I talk about this"
        }
        row(
            ms != nil && card(n)?.by == "Aaron" && t.song?.cover == nil,
            "a video in a page of posts, \(n): \(card(n).map { "\($0.title) by \($0.by), plays \($0.on)" } ?? "not in the bar") after \(ms ?? -1) ms, no avatar as its cover \(t.song?.cover == nil)"
        )
        _ = until(6) { false }
        row(says(n, true), "it stays while it plays, \(n)")
        js(n, "a.pause()")
        row(until(8) { says(n, false) } != nil, "and stops with it, \(n)")
        if n == "app", let c = card(n) {
            v.playPause(c)
            let ms = until(3) { plays(n) }
            _ = until(5) { false }
            row(ms != nil && says(n, true), "play in the bar starts that video and no other, after \(ms ?? -1) ms")
            js(n, "a.pause()")
            _ = until(8) { says(n, false) }
        } else if n == "app" {
            row(false, "the stopped video left the bar")
        }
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
