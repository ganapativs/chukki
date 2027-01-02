// Debug Mode (Perf.swift): what it writes, what it keeps, and that it is nothing while it is off. No dot on the screen.
import AppKit

func renderPerf() {
    func ok(_ name: String, _ cond: Bool) { print(cond ? "PASS" : "FAIL", "perf:", name) }
    guard let out = ProcessInfo.processInfo.environment["STACK_OUT"] else { return }
    let fm = FileManager.default
    let dir = URL(fileURLWithPath: out).appendingPathComponent("perf-test", isDirectory: true)
    try? fm.removeItem(at: dir)
    func files() -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
    func rows() -> [[String: Any]] {
        files().filter { $0.hasPrefix("perf-") }.flatMap { n -> [[String: Any]] in
            let s = (try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8)) ?? ""
            return s.split(separator: "\n").map {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] ?? ["k": "BROKEN"]
            }
        }
    }
    func wait(_ s: Double, _ until: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(s)
        while Date() < end, !until() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    ok("off by default", Settings.defaults["debugMode"] as? Bool == false && !Perf.on)
    ok(
        "off: only necessary rows go to the log",
        necessary("quit: gone") && necessary("lid: it falls") && !necessary("tiles=4 updating=1")
            && !necessary("slow: tick 5.0 ms") && !necessary("flight: in window 4"))
    ok("a failure is one", necessary("open: failed to start"))
    ok("a stream that macOS ended is one", necessary("capture stopped 4: ended by the system (-3821)"))

    // every row is JSON, and each file says what made it
    var p = Perf(dir: dir)
    p.row(
        "late",
        ["gap": 16.700000001, "doing": "pan \"x\"\n", "n": 3, "yes": true, "bad": Double.nan, "list": [1.5, 2.0]])
    p.settle()
    var r = rows()
    ok(
        "a file begins with the app, macOS and the Mac",
        r.first?["k"] as? String == "run" && r.first?["version"] is String && r.first?["build"] is String
            && r.first?["macos"] is String && (r.first?["screens"] as? [Any]) != nil)
    let one = r.last ?? [:]
    ok(
        "a row is whole",
        one["k"] as? String == "late" && one["gap"] as? Double == 16.7 && one["doing"] as? String == "pan \"x\"\n"
            && one["yes"] as? Bool == true && one["bad"] is NSNull && (one["list"] as? [Double]) == [1.5, 2])
    p.row("sec") { ["front": "a", "keys": 3] }
    p.settle()
    ok("a row can be made on the queue", rows().last?["keys"] as? Int == 3)
    ok(
        "readable by you alone",
        (try? fm.attributesOfItem(atPath: dir.appendingPathComponent(files()[0]).path)[.posixPermissions] as? Int)
            == 0o600)

    // the next start goes on in the same file: nothing is lost with an update
    p = Perf(dir: dir)
    p.row("off", [:])
    p.settle()
    r = rows()
    ok(
        "another start, or another version, adds to it",
        files().count == 1 && r.filter { $0["k"] as? String == "run" }.count == 2
            && r.contains { $0["k"] as? String == "late" })

    // a week, and a size
    let old = dir.appendingPathComponent("perf-2020-01-01-000.jsonl")
    try? Data("{}\n".utf8).write(to: old)
    try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 86_400)], ofItemAtPath: old.path)
    let mine = dir.appendingPathComponent("notes.txt")
    try? Data("mine".utf8).write(to: mine)
    p = Perf(dir: dir, fileMost: 4_000, keep: 16_000)
    for i in 0..<60 {
        p.row("log", ["m": String(repeating: "x", count: 900), "i": i])
        if i % 4 == 0 { p.settle() }
    }
    p.settle()
    let sum = files().filter { $0.hasPrefix("perf-") }.reduce(0) {
        $0 + ((try? fm.attributesOfItem(atPath: dir.appendingPathComponent($1).path)[.size] as? Int) ?? 0)!
    }
    ok("after 8 days a file is gone", !fm.fileExists(atPath: old.path))
    ok(
        "the oldest go when the size is reached (\(sum) of 16000)",
        sum <= 16_000 && rows().contains { $0["i"] as? Int == 59 })
    ok("another file in the folder stays", fm.fileExists(atPath: mine.path))
    ok("the real limits: 3 days and 50 MB", Perf.days == 3 && Perf.most == 50_000_000)
    ok("default perf file size fits inside the 50 MB cap", Perf.defaultFileMost < Perf.most)
    let quietTrimmed = Perf.trimQuietTileGaps(
        [["id": 1, "gaps": [8.3, 8.4], "pics": 2]], late: 0, verbose: false)
    let lateKept = Perf.trimQuietTileGaps(
        [["id": 1, "gaps": [8.3, 25.0], "pics": 2]], late: 1, verbose: false)
    let verboseKept = Perf.trimQuietTileGaps(
        [["id": 1, "gaps": [8.3, 8.4], "pics": 2]], late: 0, verbose: true)
    ok(
        "quiet seconds omit verbose gaps arrays while late and verbose seconds keep them",
        quietTrimmed.first?["gaps"] == nil && (lateKept.first?["gaps"] as? [Double])?.count == 2
            && (verboseKept.first?["gaps"] as? [Double])?.count == 2)
    ok("no row is broken", !rows().contains { $0["k"] as? String == "BROKEN" })

    // the oldest file of a day is gone: the next one has a number of its own
    let day = dir.appendingPathComponent("a-day", isDirectory: true)
    try? fm.createDirectory(at: day, withIntermediateDirectories: true)
    let name = "perf-\(Perf.dayName(Date()))-"
    for n in 1...2 { try? Data(count: 3_000).write(to: day.appendingPathComponent(name + "00\(n).jsonl")) }
    let d = Perf(dir: day, fileMost: 4_000, keep: 16_000)
    d.row("log", ["m": "x"])
    d.settle()
    ok(
        "a new file never goes on in a full one",
        fm.fileExists(atPath: day.appendingPathComponent(name + "003.jsonl").path))

    // off: old files go without a new one
    let week = day.appendingPathComponent("perf-2020-01-01-000.jsonl")
    try? Data("{}\n".utf8).write(to: week)
    try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 86_400)], ofItemAtPath: week.path)
    d.tidy()
    d.settle()
    ok("off: a file of 8 days ago goes too", !fm.fileExists(atPath: week.path))

    // no file can be made: rows are dropped, not kept in memory
    let shut = dir.appendingPathComponent("notes.txt/perf", isDirectory: true)
    let none = Perf(dir: shut)
    for _ in 0..<50 { none.row("log", ["m": "x"]) }
    none.settle()
    ok("no folder: nothing piles up", none.held == 0)

    // frames
    p = Perf(dir: dir)
    let t0 = CACurrentMediaTime()
    for i in 0..<30 {
        p.frame(
            t0 + Double(i) / 120, gap: i == 20 ? 0.025 : 1.0 / 120, work: 0.002, commit: 0.001, period: 1.0 / 120,
            doing: "flight")
    }
    p.frame(t0 + 0.3, gap: 1.0 / 120, work: 0.001, commit: 0.001, period: 1.0 / 120, doing: nil)
    wait(0.4)
    p.settle()
    r = rows()
    let move = r.last { $0["k"] as? String == "move" }
    ok(
        "a flight is one row with each of its frames",
        (move?["gaps"] as? [Double])?.count == 29 && move?["what"] as? String == "flight")
    ok(
        "its late frame has a row, and the count is taken once",
        r.contains { $0["gap"] as? Double == 25 } && p.takeLate() == 1 && p.takeLate() == 0)
    let glass = GlassProbe.count([1, 1.00833, 1.01667, 1.04167, 1.05], lost: 2, period: 1.0 / 120)
    ok(
        "on the glass: late and lost are counted",
        glass["glassLate"] as? Int == 1 && glass["glassLost"] as? Int == 2 && glass["hz"] as? Int == 120)

    // typing: one row a key, at the first picture after it
    p.came(at: 99.980, in: 7)
    p.pressed(at: 99.988, in: 7)
    p.shown(at: 99.990, via: "layer")
    p.came(at: 99.995, in: 8)
    p.came(at: 100, in: 7)
    p.came(at: 100.008, in: 7)
    p.shown(at: 99, via: "metal")
    p.shown(at: 100.010, via: "layer")
    p.shown(at: 100.020, via: "layer")
    p.pressed(at: 197, in: 7)
    p.came(at: 200, in: 7)
    p.shown(at: 200.1, via: "layer")
    p.settle()
    let keys = rows().filter { $0["k"] as? String == "key" }
    ok(
        "a key is timed once, to its first picture",
        keys.count == 1 && keys[0]["came"] as? Double == 12 && keys[0]["shown"] as? Double == 22)
    ok("and nothing says which key", Set(keys.first?.keys.map { $0 } ?? []) == ["t", "k", "came", "shown", "via"])

    // Typing stays off the path that costs a frame more; a scroll and a film take it.
    ok("a key's pictures do not start Metal, a scroll does", !CanvasView.runs(26) && CanvasView.runs(30))
    ok(
        "12 pictures a second are typing, 24 are a film",
        CanvasView.rests(pictures: 12, in: 1) && !CanvasView.rests(pictures: 24, in: 1))
    ok(
        "while you type, 30 pictures a second end it and a scroll's 110 do not",
        CanvasView.rests(pictures: 30, in: 1, typing: true) && !CanvasView.rests(pictures: 110, in: 1, typing: true))
    ok("a film is one when the timer comes early", !CanvasView.rests(pictures: 19, in: 0.8))

    // Faster direct scanout entry: 8-frame warmup with 150 ms read-pause hold across scroll bursts.
    var burstRun = 0
    for _ in 0..<5 { burstRun = CanvasView.directStep(run: burstRun, dt: 0.0083, scrolling: true, holdPause: true) }
    burstRun = CanvasView.directStep(run: burstRun, dt: 0.120, scrolling: true, holdPause: true)
    for _ in 0..<3 { burstRun = CanvasView.directStep(run: burstRun, dt: 0.0083, scrolling: true, holdPause: true) }
    let resetAfterLongPause = CanvasView.directStep(run: burstRun, dt: 0.200, scrolling: true, holdPause: true)
    ok(
        "directStep holds warmup across 120 ms read pause and activates Metal at 8 scroll frames",
        burstRun == 8 && CanvasView.runs(burstRun, activeMotion: true) && resetAfterLongPause == 0)

    // Adaptive battery reading cadence: 120 -> 60 fps after 2.5 s static on battery, 1.0x Retina kept,
    // instant frame-0 snap-back on input, and fast goIn transition without synchronous stalls.
    let v = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let stagePlace = CGRect(x: 2000, y: 0, width: 1440, height: 900)
    v.places = [stagePlace]
    v.stageBounds = Area(each: [stagePlace])
    let ft = v.addTile(
        id: 77_001, window: nil, size: CGSize(width: 1440, height: 900), zoom: 1,
        centre: CGPoint(x: 720, y: 450), appearing: false)
    ft.staged = true
    ft.slot = 0
    ft.region = stagePlace
    v.cam.show(ft.layer.frame, in: v.bounds.size, margin: 1)
    let savedWarp = warpHook
    warpHook = { _ in }
    defer {
        warpHook = savedWarp
        Tile.resetDirectInputForTest()
    }
    let goInMs = (0..<5).map { _ -> Double in
        v.hold = holdStep(v.hold, .end)
        let g0 = CACurrentMediaTime()
        v.goIn(ft, u: 0.5, v: 0.5, click: false, fly: false)
        return (CACurrentMediaTime() - g0) * 1000.0
    }.min()!
    ok(
        String(format: "goIn transition stays fast (%.3f ms < 4 ms) with inside set", goInMs),
        goInMs < 4.0 && v.inside === ft)
    v.focus = ft
    v.hold = holdStep(v.hold, .enter(ft))
    let capHz = v.effectiveMaxHz
    ft.lod = LOD(res: 1.0, fps: capHz)
    v.lastMove = CACurrentMediaTime() - 1.0
    v.testOnBatteryOverride = true
    let nowT = CACurrentMediaTime()
    Tile.resetDirectInputForTest()
    Tile.noteDirectInput(scroll: false, at: nowT)
    v.inAt = nowT
    v.updateLOD(force: true)
    ok(
        "battery reading stays at full maxHz before 2.5 s static dwell",
        ft.wanted.fps == capHz && ft.wanted.res == 1.0 && !ft.batteryReadingCapped)
    Tile.resetDirectInputForTest()
    Tile.noteDirectInput(scroll: false, at: nowT - 3.0)
    v.inAt = nowT - 3.0
    v.updateLOD(force: true)
    let expectedStaticFps = min(capHz, 60)
    ok(
        "battery static reading caps focused inside tile to 60 fps while preserving 1.0x Retina",
        ft.lod.fps == expectedStaticFps && ft.lod.res == 1.0 && ft.wanted.res == 1.0
            && ft.batteryReadingCapped == (capHz > 60))
    Tile.noteDirectInput(scroll: true, at: CACurrentMediaTime())
    v.snapFocusReadingRateOnInput()
    ok(
        "any input snaps battery-capped focused tile back to maxHz on frame 0 at 1.0x Retina",
        ft.lod.fps == capHz && ft.lod.res == 1.0 && !ft.batteryReadingCapped)
    v.testOnBatteryOverride = false
    Tile.resetDirectInputForTest()
    Tile.noteDirectInput(scroll: false, at: nowT - 5.0)
    v.inAt = nowT - 5.0
    v.updateLOD(force: true)
    ok(
        "plugged-in static reading stays at full maxHz without capping",
        ft.lod.fps == capHz && ft.lod.res == 1.0 && !ft.batteryReadingCapped)
    v.hold = holdStep(v.hold, .end)
    v.testOnBatteryOverride = nil
    Tile.resetDirectInputForTest()

    // Passive focus battery cap, peripheral resolution cap while inside on battery, stationary-finger touch gate,
    // and paced display link wake policy.
    ok(
        "batteryPassiveFocusFPS caps quiet Overview to 30 fps and active tier to 60 fps on battery while leaving AC and recording uncapped",
        CanvasView.batteryPassiveFocusFPS(
            maxHz: 120, rateForZoom: 120, activeTier: false, onBattery: true, isRecording: false)
            == 30
            && CanvasView.batteryPassiveFocusFPS(
                maxHz: 120, rateForZoom: 10, activeTier: false, onBattery: true, isRecording: false) == 10
            && CanvasView.batteryPassiveFocusFPS(
                maxHz: 120, rateForZoom: 120, activeTier: true, onBattery: true, isRecording: false) == 60
            && CanvasView.batteryPassiveFocusFPS(
                maxHz: 120, rateForZoom: 120, activeTier: false, onBattery: false, isRecording: false) == 120
            && CanvasView.batteryPassiveFocusFPS(
                maxHz: 120, rateForZoom: 120, activeTier: false, onBattery: true, isRecording: true) == 120
    )
    do {
        let bv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let focusTile = bv.addTile(
            id: 77_011, window: nil, size: CGSize(width: 1200, height: 800), zoom: 1,
            centre: CGPoint(x: 620, y: 450), appearing: false)
        let neighbor = bv.addTile(
            id: 77_012, window: nil, size: CGSize(width: 1200, height: 800), zoom: 1,
            centre: CGPoint(x: 1860, y: 450), appearing: false)
        bv.cam = Camera(scale: 1.0, offset: .zero)
        bv.focus = focusTile
        bv.lastMove = CACurrentMediaTime() - 1.0
        focusTile.lod = LOD(res: 1.0, fps: 120)
        neighbor.lod = LOD(res: 1.0, fps: 1)
        neighbor.media = .quiet
        bv.testOnBatteryOverride = true
        bv.hold = .free
        Tile.noteDirectInput(scroll: false)
        bv.updateLOD(force: true)
        let overviewFocusCapped = focusTile.wanted.fps == min(bv.effectiveMaxHz, 30) && focusTile.wanted.res == 1.0
        Tile.resetDirectInputForTest()
        bv.updateLOD(force: true)
        let overviewIdleCapped = focusTile.wanted.fps == min(bv.effectiveMaxHz, 10) && focusTile.wanted.res == 1.0
        // Regression check: report() on idle Overview with a tile above overviewCap must wake without deadlocking.
        focusTile.staged = true
        focusTile.lod = LOD(res: 1.0, fps: 60)
        focusTile.wanted = LOD(res: 1.0, fps: 60)
        bv.settled = true
        Tile.lock.lock()
        Tile.asleep = true
        Tile.lock.unlock()
        bv.report()
        Tile.lock.lock()
        let reportReturned = !Tile.asleep
        Tile.lock.unlock()
        focusTile.staged = false
        focusTile.lod = LOD(res: 1.0, fps: 120)

        bv.hold = holdStep(bv.hold, .enter(focusTile))
        bv.inAt = CACurrentMediaTime()
        bv.updateLOD(force: true)
        let peripheralCappedOnBattery = neighbor.wanted.res <= 0.5 && focusTile.wanted.res == 1.0

        bv.pinnedLive = [neighbor.id]
        bv.updateLOD(force: true)
        let pinnedExempt = neighbor.wanted.res == 1.0
        bv.pinnedLive = []

        bv.testOnBatteryOverride = false
        bv.updateLOD(force: true)
        let pluggedInRestores = neighbor.wanted.res == 1.0

        bv.hold = holdStep(bv.hold, .end)
        bv.testOnBatteryOverride = nil
        ok(
            "battery Overview focus caps to 30 fps at 1.0x (10 fps after 3 s idle), idle report() does not deadlock, and inside-mode peripheral quiet neighbors cap to <= 0.5x",
            overviewFocusCapped && overviewIdleCapped && reportReturned && peripheralCappedOnBattery && pinnedExempt
                && pluggedInRestores)

        // Zoomed-out playing video (standalone and Split half) keeps smooth overviewVideoFPS even after 10 s idle,
        // while static Overview tiles remain capped at 10/15 fps.
        let ov = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let standaloneVid = ov.addTile(
            id: 77_021, window: nil, size: CGSize(width: 1200, height: 800), zoom: 1.0,
            centre: CGPoint(x: 700, y: 450), appearing: false)
        let splitVid = ov.addTile(
            id: 77_022, window: nil, size: CGSize(width: 800, height: 800), zoom: 0.5,
            centre: CGPoint(x: 1650, y: 450), appearing: false)
        let staticTile = ov.addTile(
            id: 77_023, window: nil, size: CGSize(width: 1000, height: 800), zoom: 1.0,
            centre: CGPoint(x: 2500, y: 450), appearing: false)
        ov.cam = Camera(scale: 0.39, offset: .zero)
        ov.lastMove = CACurrentMediaTime() - 1.0
        standaloneVid.lod = LOD(res: 1.0, fps: 60)
        standaloneVid.rate = 24
        standaloneVid.media = .audio
        standaloneVid.videoAt = CACurrentMediaTime()
        splitVid.lod = LOD(res: 1.0, fps: 10)
        splitVid.rate = 10
        splitVid.media = .audio
        splitVid.videoAt = CACurrentMediaTime()
        staticTile.lod = LOD(res: 1.0, fps: 15)
        staticTile.rate = 0
        staticTile.media = .quiet
        Tile.resetDirectInputForTest()
        let movingAt60 = ov.moving(standaloneVid)
        ov.testOnBatteryOverride = false
        ov.updateLOD(force: true)
        let acVideoSmooth =
            standaloneVid.wanted.fps == ov.effectiveMaxHz
            && splitVid.wanted.fps == ov.effectiveMaxHz
            && staticTile.wanted.fps <= 15
        staticTile.room = CGRect(x: 4000, y: 4000, width: 1222, height: 800)
        ov.updateLOD(force: true)
        ok(
            "a quiet half has the full rate while the seam beside it moves",
            staticTile.wanted.fps == ov.effectiveMaxHz)
        staticTile.room = nil
        ov.testOnBatteryOverride = true
        ov.updateLOD(force: true)
        let batVideoSmooth =
            standaloneVid.wanted.fps == min(ov.effectiveMaxHz, 60)
            && splitVid.wanted.fps == min(ov.effectiveMaxHz, 60)
            && staticTile.wanted.fps <= 10
        ov.testOnBatteryOverride = nil
        ok(
            "zoomed-out playing video keeps maxHz on AC and 60 fps on battery while static tiles stay idle-capped",
            movingAt60 && acVideoSmooth && batVideoSmooth)

        // Hidden lower stacked card with playing video must stay at 1 fps instead of streaming at up to 120 fps.
        let sv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let topCard = sv.addTile(
            id: 77_031, window: nil, size: CGSize(width: 1200, height: 800), zoom: 1.0,
            centre: CGPoint(x: 700, y: 450), appearing: false)
        let buriedVid = sv.addTile(
            id: 77_032, window: nil, size: CGSize(width: 1200, height: 800), zoom: 1.0,
            centre: CGPoint(x: 700, y: 450), appearing: false)
        sv.piles = [[topCard.id, buriedVid.id]]
        sv.cam = Camera(scale: 0.45, offset: .zero)
        sv.lastMove = CACurrentMediaTime() - 1.0
        buriedVid.lod = LOD(res: 1.0, fps: 60)
        buriedVid.rate = 24
        buriedVid.media = .audio
        buriedVid.videoAt = CACurrentMediaTime()
        sv.testOnBatteryOverride = false
        sv.updateLOD(force: true)
        sv.testOnBatteryOverride = nil
        ok(
            "hidden stacked card with playing video stays at 1 fps",
            buriedVid.wanted.fps == 1)
    }
    ok(
        "shouldStampDirectInput stamps touch-down and motion but ignores stationary resting fingers and swipes",
        shouldStampDirectInput(touchCount: 1, prevFingers: 0, padNeed: 3, maxDelta: 0)
            && shouldStampDirectInput(touchCount: 2, prevFingers: 1, padNeed: 3, maxDelta: 0)
            && !shouldStampDirectInput(touchCount: 1, prevFingers: 1, padNeed: 3, maxDelta: 0.001)
            && !shouldStampDirectInput(touchCount: 1, prevFingers: 1, padNeed: 3, maxDelta: 0.0015)
            && shouldStampDirectInput(touchCount: 1, prevFingers: 1, padNeed: 3, maxDelta: 0.002)
            && shouldStampDirectInput(touchCount: 2, prevFingers: 2, padNeed: 3, maxDelta: 0.003)
            && !shouldStampDirectInput(touchCount: 3, prevFingers: 0, padNeed: 3, maxDelta: 0.02)
            && !shouldStampDirectInput(touchCount: 0, prevFingers: 0, padNeed: 3, maxDelta: 0.05))
    ok(
        "allowPacedLinkWake blocks Overview at rest and static battery reading while allowing video, stage, motion, input, backlog, and AC",
        !CanvasView.allowPacedLinkWake(
            inside: false, activeStage: false, hasLiveVideo: false, moving: false, onBattery: false, more: true,
            recentInput: true)
            && CanvasView.allowPacedLinkWake(
                inside: false, activeStage: false, hasLiveVideo: true, moving: false, onBattery: true, more: false,
                recentInput: false)
            && CanvasView.allowPacedLinkWake(
                inside: false, activeStage: true, hasLiveVideo: false, moving: false, onBattery: false, more: false,
                recentInput: false)
            && CanvasView.allowPacedLinkWake(
                inside: false, activeStage: false, hasLiveVideo: false, moving: true, onBattery: true, more: false,
                recentInput: false)
            && !CanvasView.allowPacedLinkWake(
                inside: true, activeStage: false, hasLiveVideo: false, moving: false, onBattery: true, more: false,
                recentInput: false)
            && CanvasView.allowPacedLinkWake(
                inside: true, activeStage: false, hasLiveVideo: false, moving: false, onBattery: true, more: false,
                recentInput: true)
            && CanvasView.allowPacedLinkWake(
                inside: true, activeStage: false, hasLiveVideo: false, moving: false, onBattery: true, more: true,
                recentInput: false)
            && CanvasView.allowPacedLinkWake(
                inside: true, activeStage: false, hasLiveVideo: false, moving: false, onBattery: false, more: false,
                recentInput: false)
    )

    // the report: a page that stood still for 30 s and then scrolled had no picture 30 s late
    let told = dir.appendingPathComponent("told", isDirectory: true)
    let teller = Perf(dir: told)
    let gaps = [30_000.0] + [Double](repeating: 8.3, count: 90)
    teller.row(
        "sec",
        [
            "tiles": [
                [
                    "id": 1, "app": "a", "pics": 91, "fast": true, "gaps": gaps, "lag": 5.0, "lagMost": 6.0,
                    "notSent": 0,
                    "replaced": 0,
                ] as [String: Any]
            ]
        ])
    teller.settle()
    let py = Process()
    let pipe = Pipe()
    py.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    py.arguments = ["python3", "scripts/perf.py", "--dir", told.path]
    py.standardOutput = pipe
    try? py.run()
    let report = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    ok(
        "the report leaves a rest out of a moving page's times",
        report.contains("while it moved") && report.contains("worst 8.3 ms"))

    // 120 notices a second while the screen fades its brightness
    var burst = NoticeBurst()
    ok("a screen change is looked at at once", burst.wait(50) == 0)
    burst.looked(50)
    var looks = [Double](), coming: Double?
    for i in 1...240 {
        let now = 50 + Double(i) / 120
        if let n = coming, n <= now {
            burst.looked(n)
            looks.append(n)
            coming = nil
        }
        if let w = burst.wait(now) { coming = now + w }
    }
    ok("240 notices in 2 s are at most 20 looks (\(looks.count))", (15...20).contains(looks.count))
    ok("and the last one is looked at", coming.map { $0 >= 51.95 && $0 < 52.2 } == true)

    // the Mac
    let load = SystemLoad()
    _ = load.sample()
    Thread.sleep(forTimeInterval: 0.3)
    let s = load.sample()
    ok(
        "CPU of each core",
        (s["cores"] as? [Int])?.count == ProcessInfo.processInfo.processorCount && (s["cpu"] as? Double ?? -1) >= 0)
    ok(
        "memory, and this app's own",
        (s["freeMB"] as? Int ?? 0) > 0 && ((s["app"] as? [String: Any])?["mb"] as? Int ?? 0) > 0)
    ok(
        "the busiest apps by name",
        (s["top"] as? [[String: Any]])?.contains { ($0["mb"] as? Int ?? 0) > 0 && $0["name"] is String } == true)
    ok(
        "ps's times are read",
        SystemLoad.seconds("414:27.32") == 24867.32 && SystemLoad.seconds("1-02:03:04") == 93784
            && SystemLoad.seconds("x") == nil)

    // a window's second
    let t = Tile(id: 77, window: nil, size: CGSize(width: 800, height: 600), origin: .zero)
    Tile.lock.lock()
    for i in 0..<5 { t.noteCame(10 + Double(i) / 120, 0) }
    let sec = t.takeSecond()
    let next = t.takeSecond()
    Tile.lock.unlock()
    ok(
        "the time between a window's pictures, then from zero",
        (sec["gaps"] as? [Double])?.count == 4 && (next["gaps"] as? [Double])?.isEmpty == true)

    // Exposé freeze cap, silent-stream timeout, Presenter drawables/video/teardown,
    // soft mesh backdrop cap, single-bucket grid eviction, and bounded playerIn AX walk.
    ok(
        "Tile keeps full Retina resolution on focused/Split Exposé freeze while capping background tiles at 1280 px",
        Tile.exposeFreezeMaxDim(isFocused: true) == .greatestFiniteMagnitude
            && Tile.exposeFreezeMaxDim(isFocused: false) == 1280
            && Tile.silentStreamTimeout(pressureActive: false) == 1.0
            && Tile.silentStreamTimeout(pressureActive: true) == 2.0)
    ok(
        "Presenter uses 2 drawables on battery/non-scroll and 3 only during AC active scroll",
        Presenter.preferredDrawableCount(onBattery: true, activeScroll: true) == 2
            && Presenter.preferredDrawableCount(onBattery: true, activeScroll: false) == 2
            && Presenter.preferredDrawableCount(onBattery: false, activeScroll: false) == 2
            && Presenter.preferredDrawableCount(onBattery: false, activeScroll: true) == 3)
    ok(
        "Presenter keeps 24/30/60 fps video on CALayer.contents and tightens non-PageFull teardown grace",
        !CanvasView.shouldPromoteVideoToMetal(videoAt: 1, hasAudio: true, fps: 24, scrolling: false)
            && !CanvasView.shouldPromoteVideoToMetal(videoAt: 1, hasAudio: true, fps: 30, scrolling: false)
            && !CanvasView.shouldPromoteVideoToMetal(videoAt: 1, hasAudio: true, fps: 60, scrolling: false)
            && CanvasView.shouldPromoteVideoToMetal(videoAt: 1, hasAudio: true, fps: 90, scrolling: false)
            && CanvasView.shouldPromoteVideoToMetal(videoAt: 1, hasAudio: true, fps: 24, scrolling: true)
            && CanvasView.presenterTeardownLimit(
                isPageFull: false, typing: false, recentScroll: false, onBattery: false)
                == 1
            && CanvasView.presenterTeardownLimit(isPageFull: false, typing: false, recentScroll: true, onBattery: false)
                == 2
            && CanvasView.presenterTeardownLimit(isPageFull: false, typing: false, recentScroll: true, onBattery: true)
                == 1
            && CanvasView.presenterTeardownLimit(isPageFull: true, typing: false, recentScroll: false, onBattery: true)
                == 4
    )
    let meshPic = Backgrounds.backdrop(Theme.named("Tide"), size: CGSize(width: 1704, height: 1041), scale: 2)
    let halftonePic = Backgrounds.backdrop(
        Theme.named("Halftone"), size: CGSize(width: 100, height: 60), cell: 1, scale: 2)
    ok(
        "soft mesh backdrops cap at 1024 px on Retina while Halftone stays full resolution",
        Backgrounds.meshMaxSide(scale: 2) == 1024 && meshPic != nil && max(meshPic!.width, meshPic!.height) <= 1024
            && halftonePic?.width == 200 && halftonePic?.height == 120)
    if let sampleTile = meshPic {
        var ladder: [Int: CGImage] = [0: sampleTile, 1: sampleTile, 2: sampleTile, 3: sampleTile]
        CanvasView.evictUnusedGridBuckets(&ladder, keeping: 2)
        let keptOne = ladder.count == 1 && ladder[2] != nil
        CanvasView.evictUnusedGridBuckets(&ladder, keeping: -1)
        ok("grid bucket cache keeps only active bucket and clears when grid is off", keptOne && ladder.isEmpty)
    } else {
        ok("grid bucket cache keeps only active bucket and clears when grid is off", false)
    }
    let quietWalk = playerIn(AXUIElementCreateApplication(getpid()), mediaQuiet: true)
    ok(
        "playerIn enforces 400-element / 120 ms walk budget and skips walks when media is quiet",
        playerWalkMaxElements == 400 && playerWalkMaxSeconds == 0.12 && quietWalk.asked == 0 && quietWalk.name == nil)

    // Off-Space deepSleep downscales oversized full-res Exposé freeze CGImages to <= 1280 px,
    // keeps active focused/Split freeze resolution sharp, and resets deepSleepDone on brief Space peeks.
    do {
        let dv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let dt = dv.addTile(
            id: 77_041, window: nil, size: CGSize(width: 1440, height: 900), zoom: 1,
            centre: CGPoint(x: 720, y: 450), appearing: false)
        let bigCtx = CGContext(
            data: nil, width: 2560, height: 1600, bitsPerComponent: 8, bytesPerRow: 2560 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        let bigImg = bigCtx?.makeImage()
        dt.setDisplayedContents(bigImg, sampleBuffer: nil, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
        let startedOversized = dt.hasOversizedExposeFreeze()
        dt.peekPx = 2560
        var sleepDone = false
        dv.hideGen = 5
        dv.deepSleepGen = 5
        dv.performDeepSleep(shouldCommit: { true }) { sleepDone = true }
        wait(2.0) { sleepDone }
        let shrunkCG = asCGImage(dt.layer.contents)
        let shrunkOK =
            sleepDone && shrunkCG != nil && max(shrunkCG!.width, shrunkCG!.height) <= Int(Tile.deepSleepFreezeMaxDim)
            && !dt.hasOversizedExposeFreeze() && dv.deepSleepDone && dt.peekPx <= Tile.deepSleepFreezeMaxDim
        // Simulate brief 1 s Space peek (`unlidVisibleForSlide` resets deepSleepDone/deepSleepGen).
        dv.unlidVisibleForSlide()
        let resetAfterPeek = !dv.deepSleepDone && dv.deepSleepGen == -1
        let schedulePolicyOK =
            CanvasView.shouldScheduleDeepSleep(
                modalOpen: false, deepSleepDone: false, deepSleepGen: -1, hideGen: 6, hasOversizedFreeze: false)
            && !CanvasView.shouldScheduleDeepSleep(
                modalOpen: false, deepSleepDone: true, deepSleepGen: 6, hideGen: 6, hasOversizedFreeze: false)
            && CanvasView.shouldScheduleDeepSleep(
                modalOpen: false, deepSleepDone: true, deepSleepGen: 5, hideGen: 7, hasOversizedFreeze: true)
            && !CanvasView.shouldScheduleDeepSleep(
                modalOpen: true, deepSleepDone: false, deepSleepGen: -1, hideGen: 7, hasOversizedFreeze: true)
        ok(
            "deepSleep downscales oversized Exposé freeze CGImages to <= 1280 px and resets on brief Space peeks",
            startedOversized && shrunkOK && resetAfterPeek && schedulePolicyOK)
    }

    // gridCell.contents is released when grid style is .off.
    do {
        let gv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        gv.gridLook = (style: .dots, color: .white, minor: 0.2, major: 0.4)
        gv.gridRows.isHidden = false
        gv.layoutGrid()
        let hadGridContents = gv.gridCell.contents != nil
        gv.gridLook = (style: .off, color: .white, minor: 0.2, major: 0.4)
        gv.gridRows.isHidden = true
        gv.layoutGrid()
        ok(
            "layoutGrid clears gridCell.contents and gridPictures when grid style is .off",
            hadGridContents && gv.gridCell.contents == nil && gv.gridPictures.isEmpty)
    }

    // Chrome native popovers (Extensions, Profile, Downloads, Address bar) are never closed
    // by focusOn or whenFocused hammering kAXMain/kAXRaise on the parent browser window.
    do {
        let tracked: Set<CGWindowID> = [101, 102]
        let preserveOnPopover = CanvasView.shouldPreserveActiveBrowserPopover(
            sameFocus: true, frontMatchesTilePID: true, hasActivePopups: true, reuseActiveFront: false,
            focusedWindowID: 999, mainWindowID: 101, tileID: 101, trackedTileIDs: tracked)
        let preserveOnBackInPopover = CanvasView.shouldPreserveActiveBrowserPopover(
            sameFocus: true, frontMatchesTilePID: true, hasActivePopups: false, reuseActiveFront: true,
            focusedWindowID: 999, mainWindowID: 101, tileID: 101, trackedTileIDs: tracked)
        let raiseOtherTrackedTile = !CanvasView.shouldPreserveActiveBrowserPopover(
            sameFocus: true, frontMatchesTilePID: true, hasActivePopups: true, reuseActiveFront: true,
            focusedWindowID: 102, mainWindowID: 102, tileID: 101, trackedTileIDs: tracked)
        let raiseDifferentFocus = !CanvasView.shouldPreserveActiveBrowserPopover(
            sameFocus: false, frontMatchesTilePID: true, hasActivePopups: true, reuseActiveFront: false,
            focusedWindowID: 999, mainWindowID: 101, tileID: 101, trackedTileIDs: tracked)
        let whenFocusedPopoverByMain = CanvasView.isFocusedOrHoldingTilePopover(
            focusedWindowID: 999, focusedSubrole: nil, mainWindowID: 101, tileID: 101,
            frontMatchesTilePID: true, hasActivePopups: false, trackedTileIDs: tracked)
        let whenFocusedPopoverBySubrole = CanvasView.isFocusedOrHoldingTilePopover(
            focusedWindowID: 999, focusedSubrole: "AXDialog", mainWindowID: nil, tileID: 101,
            frontMatchesTilePID: true, hasActivePopups: false, trackedTileIDs: tracked)
        let whenFocusedRejectsOtherTile = !CanvasView.isFocusedOrHoldingTilePopover(
            focusedWindowID: 102, focusedSubrole: kAXStandardWindowSubrole, mainWindowID: 102, tileID: 101,
            frontMatchesTilePID: true, hasActivePopups: true, trackedTileIDs: tracked)
        let whenFocusedRejectsOtherBrowserWin = !CanvasView.isFocusedOrHoldingTilePopover(
            focusedWindowID: 999, focusedSubrole: kAXStandardWindowSubrole, mainWindowID: 999, tileID: 101,
            frontMatchesTilePID: true, hasActivePopups: false, trackedTileIDs: tracked)
        // Another browser window is main (an untracked one, or a tracked tile with a dialog open): its popover or
        // dialog is not this tile's, so focusOn raises and held keys never reach that dialog.
        let raiseWhenOtherWindowMain = !CanvasView.shouldPreserveActiveBrowserPopover(
            sameFocus: true, frontMatchesTilePID: true, hasActivePopups: false, reuseActiveFront: true,
            focusedWindowID: 999, mainWindowID: 555, tileID: 101, trackedTileIDs: tracked)
        let raiseWhenOtherWindowMainWithPopups = !CanvasView.shouldPreserveActiveBrowserPopover(
            sameFocus: true, frontMatchesTilePID: true, hasActivePopups: true, reuseActiveFront: false,
            focusedWindowID: 999, mainWindowID: 102, tileID: 101, trackedTileIDs: tracked)
        let whenFocusedRejectsOtherMainDialog = !CanvasView.isFocusedOrHoldingTilePopover(
            focusedWindowID: 999, focusedSubrole: "AXDialog", mainWindowID: 102, tileID: 101,
            frontMatchesTilePID: true, hasActivePopups: false, trackedTileIDs: tracked)
        ok(
            "focusOn and whenFocused preserve active Chrome native popovers while still raising other browser windows",
            preserveOnPopover && preserveOnBackInPopover && raiseOtherTrackedTile && raiseDifferentFocus
                && whenFocusedPopoverByMain && whenFocusedPopoverBySubrole && whenFocusedRejectsOtherTile
                && whenFocusedRejectsOtherBrowserWin)
        ok(
            "a popover or dialog of another main browser window never counts as this tile's: focusOn raises the tile and held keys wait",
            raiseWhenOtherWindowMain && raiseWhenOtherWindowMainWithPopups && whenFocusedRejectsOtherMainDialog)
    }

    // The lid-open hidden display waits in the display queue: when it runs, the lid, swipe and finger checks that
    // lidBack made are asked again.
    do {
        func safe(
            angle: Int = 110, shut: Bool = false, sinceFall: Double = 60, sinceSpace: Double = 5,
            sinceFingers: Double = 5, lidAway: Bool = true, noStage: Bool = true, mainAsleep: Bool = false
        ) -> Bool {
            CanvasView.lidBackStillSafe(
                quitting: false, asleep: false, mainAsleep: mainAsleep, sessionInactive: false, lidAway: lidAway,
                shut: shut, angle: angle, sinceFall: sinceFall, sinceSpace: sinceSpace, sinceFingers: sinceFingers,
                noStage: noStage)
        }
        ok(
            "queued lid-open display re-checks a recent lid fall, a lid below 50 degrees, a shut lid, a fresh swipe, fresh fingers, a sleeping display and an existing stage",
            safe() && !safe(sinceFall: 0.5) && !safe(angle: 40) && !safe(shut: true) && !safe(sinceSpace: 0.2)
                && !safe(sinceFingers: 0.5) && !safe(mainAsleep: true) && !safe(noStage: false)
                && !safe(lidAway: false))
        // The live wiring the queue's shouldRun uses: a lid that fell just now stops it.
        let lv = CanvasView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        lv.lidAway = true
        lv.fellAt = CACurrentMediaTime()
        ok("the queued lid-open display's live check refuses right after the lid fell", !lv.lidBackSafeNow())
    }

    // Active pan/flight deferral for virtual-display creation (capped at 1.5 s so it never starves).
    ok(
        "makeStage defers while actively moving up to 1.5 s, then proceeds cleanly",
        !CanvasView.shouldDeferStageForMotion(activelyMoving: false, now: 10, deferStartedAt: 0)
            && CanvasView.shouldDeferStageForMotion(activelyMoving: true, now: 10, deferStartedAt: 0)
            && CanvasView.shouldDeferStageForMotion(activelyMoving: true, now: 11.2, deferStartedAt: 10)
            && !CanvasView.shouldDeferStageForMotion(activelyMoving: true, now: 11.6, deferStartedAt: 10))

    // scripts/perf.py handles quiet sec rows where Perf.trimQuietTileGaps omitted `gaps`.
    do {
        let omittedDir = dir.appendingPathComponent("omitted-gaps", isDirectory: true)
        let writer = Perf(dir: omittedDir)
        writer.row(
            "sec",
            [
                "tiles": [
                    [
                        "id": 2, "app": "com.google.Chrome", "pics": 91, "fast": true,
                        "lag": 4.2, "lagMost": 5.0, "notSent": 0, "replaced": 0,
                    ] as [String: Any]
                ]
            ])
        writer.settle()
        let pyOmit = Process()
        let pipeOmit = Pipe()
        pyOmit.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        pyOmit.arguments = ["python3", "scripts/perf.py", "--dir", omittedDir.path]
        pyOmit.standardOutput = pipeOmit
        pyOmit.standardError = pipeOmit
        try? pyOmit.run()
        pyOmit.waitUntilExit()
        let outOmit = String(decoding: pipeOmit.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ok(
            "scripts/perf.py succeeds when quiet tile rows omit gaps",
            pyOmit.terminationStatus == 0 && outOmit.contains("window 2"))
    }

    try? fm.copyItem(at: dir, to: URL(fileURLWithPath: out).appendingPathComponent("perf-kept"))
}
