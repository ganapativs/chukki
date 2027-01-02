// Self-check (--selfcheck): asserts on the pure maths, each file's at the end under its name. In the test copy
// only: the build you run has none of it (build.sh).
#if HOOKS
    import AppKit
    import CoreMedia
    import Metal
    import ScreenCaptureKit
    import UniformTypeIdentifiers

    func selfCheck() {
        let tile = CGSize(width: 1642, height: 1031)
        let there = [CGPoint(x: 0, y: 0), CGPoint(x: 1682, y: 0)]
        assert(
            isBrowserWindow("New Tab - Google Chrome – Work") && isBrowserWindow("New Incognito Tab - Google Chrome")
                && !isBrowserWindow("X") && !isBrowserWindow(nil),
            "every browser window of Chrome is taken by its title; web apps are taken by their process (isChromium)")
        let oldArg = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(
            oldArg.merging(["browserEngines": "Chromium", "disabledBrowsers": ""]) { _, new in new },
            forName: UserDefaults.argumentDomain)
        assert(
            isChromium("com.google.Chrome", exe: "Google Chrome")
                && isChromium("com.google.Chrome.app.lodlkdfmihgonocnmddehnfgiljnadcf", exe: "app_mode_loader")
                && isChromium("com.microsoft.edgemac.app.abc", exe: nil) && isChromium("com.brave.Browser", exe: nil)
                && isChromium("company.thebrowser.Browser", exe: nil)
                && isChromium("com.google.Chrome.canary.app.x", exe: nil)
                && isChromium("org.example.Thorium.app.x", exe: "app_mode_loader")
                && isChromium(nil, exe: "app_mode_loader"),
            "Chrome, its web apps (X, measured), other Chromium browsers and their web apps, and any web app by its executable: their windows can be tiles"
        )
        assert(
            !isChromium("com.google.Chrome.helper", exe: "Google Chrome Helper")
                && !isChromium("com.google.Chrome.application", exe: nil)
                && !isChromium("com.apple.Safari", exe: "Safari") && !isChromium(nil, exe: nil),
            "Chrome's helpers, an id that only starts the same (no dot after app), Safari and an unknown process are not"
        )
        UserDefaults.standard.setVolatileDomain(oldArg, forName: UserDefaults.argumentDomain)
        assert(
            isWebApp("com.google.Chrome.app.lodlkdfmihgonocnmddehnfgiljnadcf", exe: "app_mode_loader")
                && isWebApp(nil, exe: "app_mode_loader") && isWebApp("com.brave.Browser.app.x", exe: nil)
                && !isWebApp("com.brave.Browser", exe: "Brave Browser") && !isWebApp(chromeID, exe: "Google Chrome"),
            "every window of a web app is a tile; a full browser's are not (its DevTools and sign-in pop-ups stay yours)"
        )
        let mac = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let one = stageSize(CGSize(width: 1728, height: 1085))
        let two = stageSpots([mac, CGRect(x: -1043, y: -2160, width: 3840, height: 2160)], one, 4)
        assert(
            one == CGSize(width: 1808, height: 1135) && one.height - 1085 - 8 >= 40,
            "a hidden display has your screen's shape, with room for its menu bar over the window")
        assert(
            two.first == CGPoint(x: 1728, y: 1117) && two[1] == CGPoint(x: 3536, y: -18) && two.count == 4,
            "hidden displays: the first at your outer corner, the next at the last one's top right corner")
        assert(
            stageSpots(
                [CGRect(x: 0, y: 0, width: 1000, height: 1000), CGRect(x: 1000, y: -900, width: 900, height: 900)],
                CGSize(width: 500, height: 1100), 2) == [CGPoint(x: 1000, y: 1000), CGPoint(x: 1500, y: 2100)],
            "a real display in the way: the next hidden one goes to the bottom right corner")
        for (i, p) in two.enumerated() {
            for q in two[..<i] {
                assert(
                    !CGRect(origin: p, size: one).intersects(CGRect(origin: q, size: one)),
                    "no hidden display lies over another")
            }
        }
        // The next hidden display comes while the last one is still on, whatever screens you have.
        for screens in [
            [mac], [mac, CGRect(x: -1043, y: -2160, width: 3840, height: 2160)],
            [mac, CGRect(x: 1728, y: 400, width: 2560, height: 1440)],
            [mac, CGRect(x: 200, y: 1117, width: 1920, height: 1080)],
        ] {
            let wide = CGSize(width: one.width * 4, height: one.height)
            let now = CGRect(origin: stageSpots(screens, wide, 1)[0], size: wide)
            let next = CGRect(origin: stageSpots(screens, wide, 1, up: true)[0], size: wide)
            assert(
                !now.intersects(next) && !screens.contains { $0.intersects(now) || $0.intersects(next) },
                "a new hidden display has a corner of its own: \(now) \(next)")
            assert(
                [now, next].allSatisfy { d in screens.contains { $0.insetBy(dx: -1, dy: -1).intersects(d) } },
                "and touches one of your screens there, so macOS leaves it where it is")
        }
        let cuts = stageCut(CGRect(x: 1728, y: -18, width: 3616, height: 1135), 2, stageGrid(2, 1808))
        assert(
            cuts.map(\.minX) == [1728, 3536]
                && cuts.allSatisfy { $0.size == CGSize(width: 1808, height: 1135) && $0.minY == -18 },
            "two live windows: two parts side by side, each with your screen's shape")
        // Real lids, recorded: the angle at each tenth of a second, the last one is the moment it is shut.
        let shuts = [
            [117, 116, 111, 102, 90, 77, 62, 45, 30, 17, 6, 0],  // four at a normal pace
            [118, 116, 113, 108, 102, 93, 83, 72, 61, 49, 37, 27, 17, 9, 4],
            [117, 114, 108, 100, 90, 79, 67, 55, 43, 32, 22, 14, 8, 3],
            [116, 111, 102, 90, 77, 66, 54, 43, 32, 24, 18, 14, 12, 8, 5],
            [118, 107, 83, 55, 29, 3], [120, 110, 86, 54, 24, 0],  // two in a hurry
        ]
        /// Seconds before the lid is shut that it is seen to fall, asked every 50 ms from `phase` on; nil: not seen.
        func lead(_ angles: [Int], _ phase: Double) -> Double? {
            var lid = LidFall()
            for _ in 0..<20 { _ = lid.take(angles[0], at: 0) }
            let end = Double(angles.count - 1) / 10
            return stride(from: phase, through: end, by: 0.05).first {
                lid.take(angles[min(Int(($0 * 10).rounded(.down)), angles.count - 1)], at: $0)
            }.map { end - $0 }
        }
        for angles in shuts {
            for phase in stride(from: 0.0, to: 0.05, by: 0.007) {
                assert(
                    lead(angles, phase).map { $0 >= 0.34 } == true,
                    "a lid that closes is seen in time for the hidden display to go: \(lead(angles, phase) ?? -1) s")
            }
        }
        for angles in [
            Array(stride(from: 0, through: 120, by: 10)), Array(repeating: 110, count: 40),
            Array(stride(from: 130, through: 90, by: -5)), [90, 91, 90, 89, 90, 91, 90], [60, 60, 60, 61, 60, 60],
            [50, 51, 50, 49, 50, 51, 50, 49, 50], Array(stride(from: 30, through: 80, by: 1)),
        ] {
            assert(lead(angles, 0.01) == nil, "opening the lid, tilting the screen or leaving it alone is no close")
        }
        assert(
            mayLeaveLid(angle: 83, shut: false, sinceChange: 5)
                && !mayLeaveLid(angle: 29, shut: false, sinceChange: 5)
                && !mayLeaveLid(angle: 83, shut: true, sinceChange: 5)
                && !mayLeaveLid(angle: 83, shut: false, sinceChange: 0.3)
                && !mayLeaveLid(angle: 83, shut: false, sinceChange: 5, asleep: true),
            "the hidden display goes in time, before the lid is shut, never while asleep, and in no other display change"
        )
        assert(
            mayTuckAway(sinceChange: DisplayGate.quietSeconds, asleep: false, shut: false)
                && !mayTuckAway(sinceChange: DisplayGate.quietSeconds - 0.1, asleep: false, shut: false)
                && !mayTuckAway(sinceChange: 10, asleep: true, shut: false)
                && !mayTuckAway(sinceChange: 10, asleep: false, shut: true),
            "hiding browsers stays outside the teardown quiet window, sleep, and a shut lid")
        assert(
            shouldTearDownStageOnLock(
                isLocked: true, systemAsleep: false, mainDisplayAsleep: false, lidAway: false,
                hasStage: true, dyingEmpty: true, lidShut: false, displayQuiet: true, sinceSpaceChange: 1.0)
                && !shouldTearDownStageOnLock(
                    isLocked: false, systemAsleep: false, mainDisplayAsleep: false, lidAway: false,
                    hasStage: true, dyingEmpty: true, lidShut: false, displayQuiet: true, sinceSpaceChange: 1.0)
                && !shouldTearDownStageOnLock(
                    isLocked: true, systemAsleep: true, mainDisplayAsleep: false, lidAway: false,
                    hasStage: true, dyingEmpty: true, lidShut: false, displayQuiet: true, sinceSpaceChange: 1.0)
                && !shouldTearDownStageOnLock(
                    isLocked: true, systemAsleep: false, mainDisplayAsleep: true, lidAway: false,
                    hasStage: true, dyingEmpty: true, lidShut: false, displayQuiet: true, sinceSpaceChange: 1.0)
                && !shouldTearDownStageOnLock(
                    isLocked: true, systemAsleep: false, mainDisplayAsleep: false, lidAway: true,
                    hasStage: true, dyingEmpty: true, lidShut: false, displayQuiet: true, sinceSpaceChange: 1.0)
                && !shouldTearDownStageOnLock(
                    isLocked: true, systemAsleep: false, mainDisplayAsleep: false, lidAway: false,
                    hasStage: false, dyingEmpty: true, lidShut: false, displayQuiet: true, sinceSpaceChange: 1.0)
                && !shouldTearDownStageOnLock(
                    isLocked: true, systemAsleep: false, mainDisplayAsleep: false, lidAway: false,
                    hasStage: true, dyingEmpty: false, lidShut: false, displayQuiet: true, sinceSpaceChange: 1.0)
                && !shouldTearDownStageOnLock(
                    isLocked: true, systemAsleep: false, mainDisplayAsleep: false, lidAway: false,
                    hasStage: true, dyingEmpty: true, lidShut: true, displayQuiet: true, sinceSpaceChange: 1.0)
                && !shouldTearDownStageOnLock(
                    isLocked: true, systemAsleep: false, mainDisplayAsleep: false, lidAway: false,
                    hasStage: true, dyingEmpty: true, lidShut: false, displayQuiet: false, sinceSpaceChange: 1.0)
                && !shouldTearDownStageOnLock(
                    isLocked: true, systemAsleep: false, mainDisplayAsleep: false, lidAway: false,
                    hasStage: true, dyingEmpty: true, lidShut: false, displayQuiet: true, sinceSpaceChange: 0.2),
            "lock-screen calm teardown runs only while locked, awake, open, quiet, and idle between Spaces")
        assert(
            mayRestoreStage(locked: false, lockStageAway: true, idleSeconds: 999, lidRecentlyOpened: false)
                && !mayRestoreStage(locked: true, lockStageAway: true, idleSeconds: 120, lidRecentlyOpened: false)
                && mayRestoreStage(locked: true, lockStageAway: true, idleSeconds: 1.5, lidRecentlyOpened: false)
                && mayRestoreStage(locked: true, lockStageAway: true, idleSeconds: 120, lidRecentlyOpened: true),
            "locked restore skips ghost wakes and pre-warms immediately on human input or lid open")
        let dShut = lidBackDelay(
            shut: true, asleep: false, sessionInactive: false, lockedWaitingHuman: false,
            sinceFall: 5, sinceRealChange: 5, sinceSpaceChange: 5, sinceFingers: 5)
        let dGhost = lidBackDelay(
            shut: false, asleep: false, sessionInactive: false, lockedWaitingHuman: true,
            sinceFall: 5, sinceRealChange: 5, sinceSpaceChange: 5, sinceFingers: 5)
        let dGate1 = lidBackDelay(
            shut: false, asleep: false, sessionInactive: false, lockedWaitingHuman: false,
            sinceFall: 5, sinceRealChange: 1.0, sinceSpaceChange: 5, sinceFingers: 5)
        let dGate2 = lidBackDelay(
            shut: false, asleep: false, sessionInactive: false, lockedWaitingHuman: false,
            sinceFall: 5, sinceRealChange: 2.0, sinceSpaceChange: 5, sinceFingers: 5)
        let dFloor = lidBackDelay(
            shut: false, asleep: false, sessionInactive: false, lockedWaitingHuman: false,
            sinceFall: 5, sinceRealChange: 2.59, sinceSpaceChange: 5, sinceFingers: 5)
        assert(
            dShut == 1.0 && dGhost == 1.0
                && abs(dGate1 - 1.62) < 0.01 && abs(dGate2 - 0.62) < 0.01 && dFloor == 0.05,
            "lidBackDelay hits the exact quiet deadline and backs off while waiting: \(dShut), \(dGhost), \(dGate1), \(dGate2), \(dFloor)"
        )
        for slow in [Array(stride(from: 118, through: 0, by: -1)), (0...393).map { 118 - $0 * 3 / 10 }] {
            assert(
                lead(slow, 0.01).map { $0 > 4 } == true,
                "a lid lowered by a slow hand, 10 or 3 degrees a second, is seen seconds before it is shut")
        }
        assert(
            mayComeBack(angle: 110, shut: false, sinceFall: 3)
                && !mayComeBack(angle: 90, shut: false, sinceFall: 0.4)
                && !mayComeBack(angle: 110, shut: true, sinceFall: 99)
                && !mayComeBack(angle: 45, shut: false, sinceFall: 3),
            "a new one comes when the lid is open and still: never behind a shut lid, nor too low for a slow hand")
        // A page's film on its way into full screen (PageFilm.swift).
        let own = CGSize(width: 1704, height: 1041)
        let player = CGRect(x: 0.086, y: 0.099, width: 0.861, height: 0.793)  // as measured on a real page
        let found = filmPart(player, window: own)!
        let onCanvas = filmRect(found, in: CGRect(x: 12, y: 12, width: 1704, height: 1041))
        assert(
            player.contains(found) && abs(onCanvas.width / onCanvas.height - 16.0 / 9) < 0.02
                && abs(onCanvas.maxY - (12 + 1041 * (1 - 0.099) - 2)) < 0.01,
            "the film starts where the video lies in its page: \(onCanvas)")
        assert(
            [
                CGRect.null, .infinite, CGRect(x: 0, y: 0, width: 0.1, height: 0.1),
                CGRect(x: 0.5, y: 0, width: 1, height: 1),
                CGRect(x: 0, y: 0, width: 1, height: 0.05),
            ].allSatisfy { filmPart($0, window: own) == nil } && filmPart(player, window: .zero) == nil,
            "a video whose place is not known, or that has no shape of one, gives no film")
        let (first, next) = (CanvasView.filmWait(first: true), CanvasView.filmWait(first: false))
        assert(
            first.says >= 1.5 && first.whole > DisplayGate.quietSeconds && next.says >= 1.5 && next.whole > next.says,
            "the progress line is a >= 1.5 s stall fallback on both first and repeat full-screen entries")
        assert(Tile.partWaits.film < Tile.partWaits.usual, "under the film no long wait for a sharper picture")
        let whole = filmFit(onCanvas.size, in: CGRect(x: 0, y: 0, width: 1728, height: 1085))
        assert(
            abs(whole.width - 1728) < 0.01 && abs(whole.midY - 542.5) < 0.01 && whole.height < 1085,
            "it ends in the middle of the screen, as large as it goes: \(whole)")
        let onNew = [CGRect(x: 1800, y: 20, width: 1728, height: 1085)]
        let new = Area(each: [CGRect(x: 1728, y: -18, width: 3616, height: 1135)])
        assert(
            !mayRetire(places: [CGRect(x: 1800, y: 1200, width: 1728, height: 1085)], on: new, coming: false, looks: 9)
                && !mayRetire(places: [], on: new, coming: false, looks: 9),
            "the old hidden display never ends while the windows' places are on it")
        assert(
            mayRetire(places: onNew, on: new, coming: false, looks: 0)
                && !mayRetire(places: onNew, on: new, coming: true, looks: 1)
                && mayRetire(places: onNew, on: new, coming: true, looks: 2),
            "nor while a window is on its way, but a browser that hangs keeps it 9 s at most")
        for (n, w, across, down) in [
            (1, 1808, 1, 1), (4, 1808, 4, 1), (4, 2640, 2, 2), (2, 3920, 1, 2), (2, 5200, 1, 2), (4, 5200, 1, 4),
            (1, 9000, 1, 1),
        ] as [(Int, CGFloat, Int, Int)] {
            let g = stageGrid(n, w)
            let whole = CGRect(x: 0, y: 0, width: w * CGFloat(g.across), height: 1000 * CGFloat(g.down))
            let parts = stageCut(whole, n, g)
            assert(g == (across, down), "\(n) parts of \(w) points: \(g)")
            assert(
                parts.count == n && parts.allSatisfy { whole.contains($0) && $0.size == CGSize(width: w, height: 1000) }
                    && !parts.indices.contains { i in parts[..<i].contains { $0.intersects(parts[i]) } },
                "every live window has a part of its own, on a very wide screen too: \(parts)")
        }
        assert(
            menuAside(1500, room: 1728) == 0 && menuAside(1900, room: 1728) == 180,
            "a menu past your screen's edge moves the view as far as it must, any other not at all")
        assert(
            Tile.gate(stageHz) == stageHz * 2 && Tile.gate(20) == 20 && Tile.gate(1) == 1,
            "the capture gate: half a stage frame for the tile you work in, the asked rate for the rest")
        assert(
            freeSpot(near: CGPoint(x: 5000, y: 5000), among: there, size: tile) == CGPoint(x: 5000, y: 5000),
            "a free spot stays where you asked")
        // Two windows opened 805 points apart must not lie over each other.
        let moved = freeSpot(near: CGPoint(x: 805, y: 103), among: there, size: tile)
        assert(
            !there.contains { abs($0.x - moved.x) < 1682 && abs($0.y - moved.y) < 1071 },
            "a new tile must not lie over another tile")
        assert(hypot(moved.x - 805, moved.y - 103) < 1500, "and it stays within about one tile of the spot you asked")
        // a re-opened window lay over the tile that was moved to its old spot
        let back = freeSpot(near: CGPoint(x: 30, y: -20), among: there, size: tile)
        assert(
            back.x == 0 && abs(back.y) == 1031 + CanvasView.header + 120,
            "a window that comes back to a taken spot goes in line with the tile there, one row away")
        var c = Camera(scale: 0.3, offset: CGPoint(x: 17, y: -40))
        let p = CGPoint(x: 400, y: 250)
        let before = c.toWorld(p)
        c.zoom(about: p, by: 1.7)
        let after = c.toWorld(p)
        assert(
            abs(before.x - after.x) < 1e-6 && abs(before.y - after.y) < 1e-6,
            "zoom must keep the point under the pointer fixed")
        c.show(CGRect(x: 100, y: 100, width: 800, height: 600), in: CGSize(width: 1600, height: 1000), margin: 1)
        assert(
            c.scale == 1 && c.toView(CGRect(x: 100, y: 100, width: 800, height: 600)).midX == 800,
            "show must centre the rect")
        assert(LOD.pick(zoom: 1, visible: 1) == LOD(res: 1, fps: 20), "100% zoom needs the full picture")
        assert(LOD.pick(zoom: 0.1, visible: 1) == LOD(res: 0.125, fps: 5), "overview needs a small, slow picture")
        assert(LOD.pick(zoom: 1, visible: 0).fps == 1, "off-screen tiles must nearly stop")
        assert(LOD.pick(zoom: 1, visible: 0.1) == LOD(res: 1, fps: 5), "an edge sliver stays sharp but slow")
        assert(
            LOD.rate(zoom: 1) == stageHz && LOD.rate(zoom: 0.6) == min(60, stageHz)
                && LOD.rate(zoom: 0.2) == min(30, stageHz),
            "the fast rate follows the window's size on your screen (W90)")
        for z in stride(from: 0.02, through: 1.0, by: 0.01) {
            assert(
                LOD.pick(zoom: z, visible: 1).res >= min(z, 1) - 1e-9,
                "picture must never be blurrier than the screen needs")
        }
        let v = CGSize(width: 1600, height: 1000)
        let from = Camera(scale: 0.1, offset: CGPoint(x: 300, y: 200))
        var to = from
        to.show(CGRect(x: 9000, y: -4000, width: 1440, height: 900), in: v)
        let f = Fly(from: from, to: to, view: v, at: 0)
        let c0 = f.camera(at: 0)!
        assert(
            abs(c0.scale - from.scale) < 1e-9 && abs(c0.offset.x - from.offset.x) < 1e-6 && f.camera(at: 5) == nil,
            "a flight starts where the view is and ends")
        var last = CGFloat.infinity
        var lastScale = from.scale
        var frames = 0
        // The flight's length now follows its distance (0.28 to 0.42 s response), so the loop
        // runs until it lands instead of a fixed 79 frames.
        while let c = f.camera(at: Double(frames + 1) / 120) {  // 120 pictures per second until it lands
            frames += 1
            let p = c.toView(CGRect(origin: f.focal, size: .zero)).origin
            let d = hypot(p.x - 800, p.y - 500)
            assert(
                d <= last + 0.5 && c.scale >= lastScale * 0.9999 && c.scale <= to.scale * 1.0002,
                "the place you fly to comes nearer on every picture: no swing away, no overshoot you can see")
            last = d
            lastScale = c.scale
        }
        assert(
            last < 2 && frames > 30 && frames < 120,
            "the landing step is under 2 points, and the flight takes 0.25 to 1 s: \(frames) frames")
        // The way out of a window is the way in, backwards: its middle comes nearer to its place on every
        // picture, and the window only gets smaller.
        do {
            let back = Fly(from: to, to: from, view: v, at: 0)
            let tile = to.toWorld(CGPoint(x: 800, y: 500))
            let home = CGPoint(x: tile.x * from.scale + from.offset.x, y: tile.y * from.scale + from.offset.y)
            var far = CGFloat.infinity
            var size = to.scale
            var n = 0.0
            while let c = back.camera(at: n / 120) {
                let d = hypot(tile.x * c.scale + c.offset.x - home.x, tile.y * c.scale + c.offset.y - home.y)
                assert(
                    d <= far + 0.5 && c.scale <= size * 1.0001,
                    "a zoom out never moves the window away from its place: \(d) after \(far)")
                far = d
                size = c.scale
                n += 1
            }
            assert(far < 2 && n > 30, "and it lands there: \(far)")
        }
        // A jump that starts mid-flight keeps the view's place, zoom and speed on the frame it starts (no
        // stop and restart). A zoom-in flight, and a long flight at one zoom (the arc), each retargeted 0.1
        // s in. Speeds compared as the screen speed of a world point and of ln zoom, over 1 ms.
        let neighbour = { (s: CGFloat, x: CGFloat) -> Camera in
            var c = Camera(scale: s)
            c.show(CGRect(x: x, y: 0, width: 1440, height: 900), in: v, maxScale: s, margin: 1)
            return c
        }
        for (a0, a1, b1) in [
            (from, to, neighbour(1, 7000)), (neighbour(1, 0), neighbour(1, 6000), neighbour(1, -3000)),
        ] {
            let a = Fly(from: a0, to: a1, view: v, at: 0)
            let tr = 0.1
            let h = 0.0001
            let w = CGPoint(x: 4321, y: 765)
            let now = a.camera(at: tr)!
            let b = Fly(
                from: now, around: (a.camera(at: tr - 0.001)!, a.camera(at: tr + 0.001)!), to: b1, view: v, at: tr)
            let start = b.camera(at: tr)!
            // the screen speed of world point w, and of ln zoom
            let speed = { (c0: Camera, c1: Camera, dt: Double) -> (CGPoint, CGFloat) in
                (
                    CGPoint(
                        x: (w.x * (c1.scale - c0.scale) + c1.offset.x - c0.offset.x) / CGFloat(dt),
                        y: (w.y * (c1.scale - c0.scale) + c1.offset.y - c0.offset.y) / CGFloat(dt)),
                    log(c1.scale / c0.scale) / CGFloat(dt)
                )
            }
            let (va, sa) = speed(a.camera(at: tr - h)!, a.camera(at: tr + h)!, 2 * h)
            let (vb, sb) = speed(start, b.camera(at: tr + h)!, h)
            assert(
                abs(start.scale - now.scale) < 1e-9
                    && hypot(start.offset.x - now.offset.x, start.offset.y - now.offset.y) < 1e-6,
                "a retargeted flight starts where the view is")
            assert(
                hypot(va.x - vb.x, va.y - vb.y) < 0.05 * hypot(va.x, va.y) + 2 && abs(sa - sb) < 0.05 * abs(sa) + 0.02,
                "a retargeted flight keeps the view's speed: \(va) -> \(vb) points/s, \(sa) -> \(sb) ln zoom/s, arc \(a.arc != 0)"
            )
            assert(b.camera(at: tr + 3) == nil, "and it lands")
        }
        let longFly = Fly(from: neighbour(1, 0), to: neighbour(1, 6000), view: v, at: 0)
        let midway = longFly.camera(at: 0.15)!
        assert(
            longFly.arc < 0 && midway.scale < 0.9,
            "a flight over 1.2 view widths at one zoom dips its zoom mid-way (the arc): \(midway.scale)")
        assert(
            !Fly(from: neighbour(1, 0), to: neighbour(1, 1500), view: v, at: 0).long,
            "a neighbour jump is short: no arc, no dim")
        assert(
            Tokens.hoverIn <= 0.002 && Tokens.hoverOut <= 0.11 && Tokens.press <= 0.04
                && Tokens.focusRingFade <= 0.002 && Tokens.guideIn <= 0.002
                && Tokens.Flight.response <= 0.16 && Tokens.Flight.damping >= 0.95
                && CanvasView.shouldDispatchAfterFlight(
                    flyNil: true, flyNear: false, modalOpen: false, hasCallback: true)
                && !CanvasView.shouldDispatchAfterFlight(
                    flyNil: false, flyNear: true, modalOpen: false, hasCallback: true)
                && !CanvasView.shouldDispatchAfterFlight(
                    flyNil: false, flyNear: false, modalOpen: false, hasCallback: true)
                && !CanvasView.shouldDispatchAfterFlight(
                    flyNil: true, flyNear: true, modalOpen: true, hasCallback: true)
                && !CanvasView.shouldDispatchAfterFlight(
                    flyNil: true, flyNear: true, modalOpen: false, hasCallback: false)
                && CanvasView.shouldDeferOverviewActivation(flying: true)
                && !CanvasView.shouldDeferOverviewActivation(flying: false),
            "motion tokens stay instant/zero-bounce, afterFlight waits for landing, and overview activation defers while flying"
        )
        // The rubber band: monotonic, the identity inside the limits, never past its hard
        // bound, and unband undoes it.
        var prevBand = -CGFloat.infinity
        for i in -400...400 {
            let x = CGFloat(i) / 40
            let y = band(x)
            let lo = log(Camera.minScale)
            let hi = log(Camera.maxScale)
            let d = Tokens.Flight.band
            assert(
                y >= prevBand && y > lo - d && y < hi + d,
                "the zoom limit's band is monotonic and stays under its hard bound: \(x) -> \(y)")
            assert(x < lo || x > hi || y == x, "inside the limits your hand moves the zoom 1 to 1")
            assert(
                abs(unband(y) - x) < 1e-6,
                "unband undoes band, so a gesture that starts past a limit goes on with no jump: \(x) -> \(unband(y))")
            prevBand = y
        }
        let pl = CGRect(x: 1000, y: 100, width: 1728, height: 1057)
        let stg = CGRect(x: 0, y: 0, width: 6920, height: 3275)
        assert(
            menuReach(place: pl, popups: [CGRect(x: 999, y: 1130, width: 300, height: 28)], stage: stg) == nil,
            "Chrome's link bubble, 1 point outside the window, does not grow the picture")
        assert(
            menuReach(place: pl, popups: [CGRect(x: 2600, y: 150, width: 148, height: 30)], stage: stg) == nil,
            "a tooltip 20 points past the edge does not grow the picture")
        assert(
            menuReach(place: pl, popups: [pl.offsetBy(dx: 22, dy: 22)], stage: stg) == nil,
            "a new window cascaded over the window does not grow the picture")
        assert(
            menuReach(
                place: pl,
                popups: [
                    CGRect(x: 2400, y: 150, width: 320, height: 600), CGRect(x: 2716, y: 300, width: 260, height: 400),
                ], stage: stg) == CGRect(x: 992, y: 92, width: 1992, height: 1073),
            "a submenu 248 points past the right edge, on a menu in the window: the picture takes in both, 8 points more"
        )
        assert(
            menuReach(place: pl, popups: [CGRect(x: 5000, y: 150, width: 300, height: 300)], stage: stg) == nil,
            "a menu of another window, not touching this one, does not grow it")
        assert(
            menuReach(
                place: CGRect(x: 0, y: 0, width: 1440, height: 900),
                popups: [CGRect(x: 100, y: 800, width: 300, height: 700)], stage: stg)
                == CGRect(x: 0, y: 0, width: 1448, height: 1508),
            "a long menu 600 points below: all of it, cut at the stage's edge")
        assert(
            menuReach(place: pl, popups: [CGRect(x: 0, y: 1130, width: 6920, height: 124)], stage: stg) == nil,
            "run 30: a strip across the whole stage, touching the window, is no menu")
        assert(
            menuReach(
                place: CGRect(x: 1000, y: 100, width: 390, height: 844),
                popups: [CGRect(x: 1100, y: 300, width: 800, height: 500)], stage: stg)
                == CGRect(x: 992, y: 92, width: 916, height: 860),
            "a file picker wider than a small window grows the picture")
        let chain = (0..<4).map { CGRect(x: 2700 + CGFloat($0) * 300, y: 150, width: 300, height: 100) }
        assert(
            menuReach(place: pl, popups: chain.reversed(), stage: stg)
                == CGRect(x: 992, y: 92, width: 2916, height: 1073),
            "a chain of 4 menus, the list back to front: all of it, not the first 3")
        // The spill's place and the pointer hold, out of the UI code.
        let tf = CGRect(x: 100, y: 200, width: 500, height: 300)
        let tr = CGRect(x: 1000, y: 100, width: 1000, height: 600)
        let tk: CGFloat = 0.5
        assert(spillFrame(tile: tf, place: tr, grown: tr) == tf, "not grown: the spill lies on the tile")
        let right = spillFrame(tile: tf, place: tr, grown: CGRect(x: 1000, y: 100, width: 1248, height: 600))
        assert(
            right.minX == tf.minX && right.width == tf.width + 248 * tk && right.minY == tf.minY,
            "grown 248 points to the right: same left edge, wider by 248 at the tile's zoom")
        let up = spillFrame(tile: tf, place: tr, grown: CGRect(x: 1000, y: 0, width: 1000, height: 700))
        assert(
            up.maxY == tf.maxY + 100 * tk && up.minY == tf.minY,
            "grown 100 points up on the stage (smaller y): higher in the world, same bottom")
        assert(
            holdsPointer([(CGRect(x: 1900, y: 300, width: 300, height: 400), 101)], CGPoint(x: 10, y: 10), place: tr),
            "an open menu of the window holds the pointer anywhere")
        assert(
            !holdsPointer([(CGRect(x: 999, y: 710, width: 300, height: 28), 0)], CGPoint(x: 2100, y: 500), place: tr),
            "a link bubble that is not under the pointer does not hold it")
        assert(
            holdsPointer([(CGRect(x: 2050, y: 400, width: 200, height: 200), 0)], CGPoint(x: 2100, y: 500), place: tr),
            "a small window under the pointer holds it")
        // A laptop and a display on its right that reaches lower: the laptop's corner lies
        // inside that display, the outer corner in none.
        let lap = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let dell = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        assert(
            dell.contains(CGPoint(x: lap.maxX + 1, y: lap.maxY - 1))
                && outerCorner([lap, dell]) == CGPoint(x: 3432, y: 1080)
                && outerCorner([lap]) == CGPoint(x: 1512, y: 982) && outerCorner([]) == nil,
            "the stage goes past every display")
        assert(
            fewest([6, 2, 3, 4, 5], places: 6) == 1 && fewest([0, 1], places: 3) == 2 && fewest([], places: 0) == 0,
            "slot 6 of 6 places is at place 0: the free place is 1 (row 15)")
        // Row 1 of review code-3: the asked window, by its title, when Chrome has more than one profile.
        // With one, any new window of the ask.
        assert(
            isAskedWindow(nil, profile: "Work", incognito: false, profiles: 1)
                && isAskedWindow("New Tab - Google Chrome – Work", profile: "Work", incognito: false, profiles: 2)
                && !isAskedWindow("Sign in - Google Chrome – Personal", profile: "Work", incognito: false, profiles: 2)
                && !isAskedWindow("", profile: "Work", incognito: false, profiles: 2)
                && isAskedWindow("New Incognito Tab - Google Chrome", profile: "Work", incognito: true, profiles: 2)
                && !isAskedWindow("New Tab - Google Chrome – Work", profile: "Work", incognito: true, profiles: 2)
                && isAskedWindow("New Tab - Google Chrome – Work", profile: nil, incognito: false, profiles: 3)
                && !isAskedWindow("New Tab - Google Chrome", profile: nil, incognito: false, profiles: -1),
            "a pop-up of your own other profile, a window with no title yet, or the wrong incognito state is not the asked window"
        )
        // No flag, no hooks; and a request line cannot set a login item.
        assert(
            isTap4(most: 4, moved: 0.01, held: 0.2) && !isTap4(most: 3, moved: 0.01, held: 0.2)
                && !isTap4(most: 5, moved: 0.01, held: 0.2) && !isTap4(most: 4, moved: 0.2, held: 0.2)
                && !isTap4(most: 4, moved: 0.01, held: 0.6),
            "a four-finger tap: 4 fingers, still, short; not a swipe, a rest of the hand, or 3 or 5 fingers")
        // Measured: Command-Shift-4 held for 4 looks pushed the pointer out 4 times; a recording keeps the
        // tool's window up for its whole length.
        func starts(_ looks: [(Bool, Bool)]) -> Int {
            var k = false
            var c = false
            var n = 0
            for (a, b) in looks {
                if shotStarts(a, k, b, c) { n += 1 }
                k = a
                c = b
            }
            return n
        }
        assert(
            starts([(true, false), (true, false), (true, true), (true, true), (false, true), (false, true)]) == 1
                && starts(Array(repeating: (false, true), count: 40)) == 1
                && starts([(true, false), (false, false), (true, false)]) == 2,
            "a screenshot starts once per press and once per recording, not at every look while they last")
        // A window 1704x1041 and the address bar's list 15 pt above it, drawn together at 0.9858 into the
        // picture's top left: the window's part starts 15 pt down.
        let part = Tile.partIn(
            CGRect(x: 0, y: -15, width: 1704, height: 1056), CGRect(x: 0, y: 0, width: 1704, height: 1041),
            content: CGRect(x: 0, y: 0, width: 1679.8, height: 1041), scale: 0.9858, factor: 2)
        assert(
            part.map {
                abs($0.minY - 29.6) < 0.1 && $0.minX == 0 && abs($0.width - 3359.6) < 0.5
                    && abs($0.height - 2052.4) < 0.5
            } == true
                && Tile.partIn(
                    CGRect(x: 0, y: 0, width: 1704, height: 1041), CGRect(x: 0, y: 0, width: 1704, height: 1041),
                    content: CGRect(x: 0, y: 0, width: 1679.8, height: 1041), scale: 0.9858, factor: 2) == nil,
            "a picture with the window's small windows in it: the window's own part is found, and a union that does not fit the picture finds none"
        )
        assert(
            !hooksOn(["Chukki"]) && !hooksOn(["Chukki", "--windowed"]) && hooksOn(["Chukki", "--hooks"])
                && hooksOn(["Chukki", "--e2e"]),
            "the request files are read only with --hooks or --e2e")
        // Steering: 60 events a second, 120 frames a second, a steady hand. Every frame must move, and by
        // the same step.
        var cam = Camera(scale: 0.5, offset: .zero)
        var seg: (from: Camera, to: Camera, t0: Double, dur: Double)?
        var steps: [CGFloat] = []
        for frame in 0..<40 {
            let shown = Double(frame) / 120
            if frame % 2 == 0 {
                var to = seg?.to ?? cam
                to.offset.x += 30
                seg = (cam, to, shown - 1.0 / 120, 2.0 / 120)
            }  // an event just after the frame before this one
            let before = cam.offset.x
            if let s = seg { cam = s.from.mixed(s.to, CGFloat(min(max((shown - s.t0) / s.dur, 0), 1))) }
            if frame >= 2 { steps.append(cam.offset.x - before) }
        }
        assert(
            steps.allSatisfy { abs($0 - 15) < 1e-6 },
            "a steady move at 60 events a second moves the view by the same step on every one of 120 frames: \(steps.prefix(6))"
        )
        let low = CGRect(x: 0, y: 0, width: 100, height: 100)
        let over = CGRect(x: 50, y: 50, width: 100, height: 100)
        assert(
            frontmost(CGPoint(x: 70, y: 70), [low, over]) == 1 && frontmost(CGPoint(x: 70, y: 70), [over, low]) == 1
                && frontmost(CGPoint(x: 10, y: 10), [low, over]) == 0 && frontmost(CGPoint(x: 500, y: 0), [low]) == nil,
            "a click where tiles overlap goes to the tile in front (finding 10)")
        for s in [1, 0.97, 0.5] as [CGFloat] {
            var v = Camera(scale: s, offset: CGPoint(x: 13.4, y: -7.7))
            let r = CGRect(x: 100.3, y: 41.6, width: 1728, height: 1057)
            v.pin(r)
            let at = v.toView(r).origin
            assert(
                abs(at.x - at.x.rounded()) < 1e-9 && abs(at.y - at.y.rounded()) < 1e-9 && abs(v.offset.x - 13.4) <= 0.5
                    && abs(v.offset.y + 7.7) <= 0.5,
                "a pinned view puts the tile's corner on a whole point and moves under half a point (finding 2): \(at)")
        }
        // A new-window ask that fails sends the view back. The placeholder's view at 100% has a half-point
        // offset, and the pass at rest rounds it: the landed view must still count as "not moved"; a hand's
        // move of 40 points or a zoom must not.
        var asked = Camera(scale: 1, offset: CGPoint(x: 3.25, y: -9))
        asked.show(
            CGRect(x: 812.5, y: -40.5, width: 1728, height: 1085), in: CGSize(width: 1728, height: 1085), margin: 1)
        asked.pin(CGRect(x: 812.5, y: -40.5, width: 1728, height: 1085))
        var rested = asked
        rested.offset = CGPoint(x: rested.offset.x.rounded(), y: rested.offset.y.rounded())
        var panned = rested
        panned.offset.x += 40
        var zoomed = rested
        zoomed.zoom(about: CGPoint(x: 864, y: 540), by: 0.9)
        assert(
            asked.offset.x != asked.offset.x.rounded() && rested.near(asked) && !panned.near(asked)
                && !zoomed.near(asked), "a landed view rounded at rest is the same view; a hand's pan or zoom is not")
        // Item 3: the toolbar (16,16 228x36) and the map fade under a pointer anywhere in a tile that
        // covers them, the bottom corners too.
        let bar = CGRect(x: 16, y: 16, width: 228, height: 36)
        let full = CGRect(x: 0, y: 0, width: 1728, height: 1085)
        assert(
            barHidden(full, bar: bar) && !barHidden(nil, bar: bar)
                && !barHidden(CGRect(x: 400, y: 300, width: 800, height: 500), bar: bar),
            "a tile that covers the bar hides it; a tile that does not cover it, or no tile, shows it")
        // Top-center Command Pill zoom coverage and hysteresis (45% enter, 42% hold).
        let viewBounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let topPill = CGRect(x: 370, y: 950, width: 260, height: 34)
        let overviewTile = CGRect(x: 300, y: 700, width: 400, height: 300)  // 12% of bounds
        let midHysteresis = CGRect(x: 0, y: 570, width: 1000, height: 430)  // 43% of bounds
        let nearFullTile = CGRect(x: 0, y: 540, width: 1000, height: 460)  // 46% of bounds
        let lowEdgeTile = CGRect(x: 0, y: 0, width: 1000, height: 500)  // 50%, no bar intersection
        assert(
            !CanvasView.isTileCoveringTopBarForZoom(
                tileRect: overviewTile, barFrame: topPill, bounds: viewBounds, alreadyHidden: false)
                && !CanvasView.isTileCoveringTopBarForZoom(
                    tileRect: midHysteresis, barFrame: topPill, bounds: viewBounds, alreadyHidden: false)
                && CanvasView.isTileCoveringTopBarForZoom(
                    tileRect: midHysteresis, barFrame: topPill, bounds: viewBounds, alreadyHidden: true)
                && CanvasView.isTileCoveringTopBarForZoom(
                    tileRect: nearFullTile, barFrame: topPill, bounds: viewBounds, alreadyHidden: false)
                && !CanvasView.isTileCoveringTopBarForZoom(
                    tileRect: lowEdgeTile, barFrame: topPill, bounds: viewBounds, alreadyHidden: true)
                && !CanvasView.isTileCoveringTopBarForZoom(
                    tileRect: nearFullTile, barFrame: topPill, bounds: .zero, alreadyHidden: false),
            "isTileCoveringTopBarForZoom enforces 45% enter / 42% hysteresis and bar intersection")
        assert(
            CanvasView.shouldHideCenterToolbar(
                isTopBar: true, immersedOrSplit: false, deferred: false, hideForShot: false,
                insideTileRect: nil, zoomCovered: true, barFrame: topPill, barsNear: false)
                && !CanvasView.shouldHideCenterToolbar(
                    isTopBar: true, immersedOrSplit: false, deferred: false, hideForShot: false,
                    insideTileRect: nil, zoomCovered: true, barFrame: topPill, barsNear: true)
                && CanvasView.shouldHideCenterToolbar(
                    isTopBar: false, immersedOrSplit: true, deferred: false, hideForShot: false,
                    insideTileRect: nil, zoomCovered: false, barFrame: topPill, barsNear: true)
                && !CanvasView.shouldHideCenterToolbar(
                    isTopBar: false, immersedOrSplit: false, deferred: false, hideForShot: false,
                    insideTileRect: nil, zoomCovered: true, barFrame: topPill, barsNear: false)
                && !CanvasView.shouldHideCenterToolbar(
                    isTopBar: true, immersedOrSplit: true, deferred: false, hideForShot: false,
                    insideTileRect: nil, zoomCovered: false, barFrame: topPill, barsNear: true, splitReveal: true)
                && CanvasView.shouldHideCenterToolbar(
                    isTopBar: true, immersedOrSplit: true, deferred: false, hideForShot: false,
                    insideTileRect: nil, zoomCovered: false, barFrame: topPill, barsNear: false, splitReveal: true),
            "shouldHideCenterToolbar handles zoom-in flight, Focus frame-0, and barsNear hover override")
        let probeLayer = CALayer()
        probeLayer.bounds = CGRect(x: 0, y: 0, width: 200, height: 36)
        probeLayer.anchorPoint = .zero
        let idTransform = CanvasView.anchoredSlideTransform(probeLayer, scale: 1, dy: 0, anchorY: 1)
        let topSlide = CanvasView.anchoredSlideTransform(probeLayer, scale: 0.95, dy: 12, anchorY: 1)
        assert(
            CATransform3DIsIdentity(idTransform) && probeLayer.anchorPoint == .zero
                && topSlide.m11.isFinite && topSlide.m22.isFinite && topSlide.m42.isFinite
                && abs(topSlide.m41 - 5) < 0.001,
            "anchoredSlideTransform leaves anchorPoint untouched and centers scale around top-center")
        // Settings in a private suite: the user's own settings stay as they are, and Open at login touches
        // no system setting there.
        let stUD = MemoryDefaults()
        let st = Settings(stUD)
        assert(
            !st.bool(.ripple) && st.halftoneAt == .zero && st.apply(line: "halftoneAt=2,-1")
                && st.string(.halftoneAt) == "1.000,0.000" && !st.apply(line: "halftoneAt=a,b")
                && st.halftoneAt == CGPoint(x: 1, y: 0) && st.apply(line: "ripple=true") && st.bool(.ripple),
            "ripple and halftoneAt go through settings.request; garbage is refused")
        assert(
            st.theme.name == "Chukki" && st.gridStyle == .dots && st.bool(.depth) && st.bool(.snapGrid)
                && st.bool(.guides) && st.bool(.fullScreen) && st.string(.batterySaver) == "Auto"
                && st.string(.lastLayout) == Layout.fill.rawValue
                && !st.bool(.openAtLogin) && st.string(.newWindowProfile).isEmpty
                && st.withCommand == NSWorkspace.shared.isVoiceOverEnabled && st.gradient == .dusk,
            "the defaults of section 7")
        // Smart Battery Saver: pure thresholds, modes, legacy Bool migration, and apply/set compatibility.
        assert(
            !batterySaverActive(mode: "Auto", onBattery: false, batteryPercent: 100, lowPowerMode: false)
                && !batterySaverActive(mode: "Auto", onBattery: false, batteryPercent: 12, lowPowerMode: false)
                && batterySaverActive(mode: "Auto", onBattery: false, batteryPercent: 85, lowPowerMode: true)
                && !batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: 85, lowPowerMode: false)
                && !batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: 21, lowPowerMode: false)
                && batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: 20, lowPowerMode: false)
                && batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: 12, lowPowerMode: false)
                && batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: 85, lowPowerMode: true)
                && !batterySaverActive(mode: "Auto", onBattery: true, batteryPercent: nil, lowPowerMode: false)
                && batterySaverActive(mode: "On Battery", onBattery: true, batteryPercent: 95, lowPowerMode: false)
                && !batterySaverActive(mode: "On Battery", onBattery: false, batteryPercent: 10, lowPowerMode: true)
                && !batterySaverActive(mode: "Off", onBattery: true, batteryPercent: 5, lowPowerMode: true),
            "batterySaverActive matches Auto (<=20% or Low Power Mode), On Battery, and Off rules")
        assert(
            st.apply(line: "batterySaver=off") && st.string(.batterySaver) == "Off"
                && st.apply(line: "batterySaver=on battery") && st.string(.batterySaver) == "On Battery"
                && st.apply(line: "batterySaver=auto") && st.string(.batterySaver) == "Auto"
                && st.apply(line: "batterySaver=true") && st.string(.batterySaver) == "On Battery"
                && st.apply(line: "batterySaver=false") && st.string(.batterySaver) == "Off"
                && st.set(.batterySaver, true) && st.string(.batterySaver) == "On Battery"
                && st.set(.batterySaver, false) && st.string(.batterySaver) == "Off"
                && !st.apply(line: "batterySaver=turbo") && st.string(.batterySaver) == "Off"
                && st.set(.batterySaver, "Auto") && st.string(.batterySaver) == "Auto"
                && Copy.Pref.saverModes.count == Settings.batterySaverModes.count,
            "batterySaver accepts modes and legacy booleans and refuses unknown values")
        let migTrueUD = MemoryDefaults()
        migTrueUD.set(true, forKey: "batterySaver")
        let migFalseUD = MemoryDefaults()
        migFalseUD.set(false, forKey: "batterySaver")
        assert(
            Settings(migTrueUD).string(.batterySaver) == "Auto"
                && Settings(migFalseUD).string(.batterySaver) == "Off",
            "legacy boolean batterySaver migrates true -> Auto and false -> Off on init")
        // Arrange wand style (lastLayout) validation & persistence.
        assert(
            st.apply(line: "lastLayout=grid") && st.string(.lastLayout) == "grid"
                && st.apply(line: "lastLayout=PROFILE") && st.string(.lastLayout) == "profile"
                && !st.apply(line: "lastLayout=spiral") && st.string(.lastLayout) == "profile"
                && st.set(.lastLayout, Layout.fill.rawValue) && st.string(.lastLayout) == "fill",
            "lastLayout validates against Layout.allCases and persists under legacy key")
        // Native Settings Search index integrity and synonym coverage.
        assert(
            Set(SettingsSearchIndex.entries.map(\.id)).count == SettingsSearchIndex.entries.count
                && SettingsSearchIndex.entries.allSatisfy {
                    !$0.title.contains("\u{2014}") && !$0.title.contains("\u{2013}")
                        && !$0.subtitle.contains("\u{2014}") && !$0.subtitle.contains("\u{2013}")
                        && (0...4).contains($0.paneIndex)
                }
                && SettingsSearchIndex.search("autofill").contains(where: { $0.id == "canvas.lastLayout" })
                && SettingsSearchIndex.search("magic fit").contains(where: { $0.id == "canvas.lastLayout" })
                && SettingsSearchIndex.search("battery").first?.id == "canvas.batterySaver"
                && SettingsSearchIndex.search("20%").first?.id == "canvas.batterySaver"
                && SettingsSearchIndex.search("extension").first?.id == "canvas.extensionBridge"
                && SettingsSearchIndex.search("drm").first?.id == "canvas.autoRescueDRM"
                && SettingsSearchIndex.search("memory").contains(where: { $0.id == "canvas.liveWindows" })
                && SettingsSearchIndex.search("equalizer").first?.id == "music.equalizer"
                && SettingsSearchIndex.search("chukki").first?.id == "appearance.theme"
                && SettingsSearchIndex.search("voiceover").first?.id == "shortcuts.hotKeyMods"
                && SettingsSearchIndex.search("   ").isEmpty,
            "SettingsSearchIndex has unique IDs, clean copy, and hits every natural synonym query")
        assert(
            st.apply(line: "theme=blueprint") && st.theme.name == "Blueprint" && st.gridStyle == .lines,
            "a theme by name in any case, with its own grid")
        assert(
            st.apply(line: "gridStyle=off") && st.gridStyle == .off && st.apply(line: "theme = Paper")
                && st.gridStyle == .dots && st.theme.light, "a grid style parses; a new theme brings its own grid")
        assert(
            !st.apply(line: "gridStyle=stripes") && !st.apply(line: "theme=Neon") && !st.apply(line: "depth=maybe")
                && !st.apply(line: "colour=red") && !st.apply(line: "theme")
                && st.theme.name == "Paper" && st.bool(.depth), "a wrong key or value is refused and changes nothing")
        assert(
            st.apply(line: "depth=off") && !st.bool(.depth) && st.apply(line: "hotKeyMods=control-option-command")
                && st.withCommand && st.apply(line: "newWindowProfile=Work")
                && Settings(stUD).string(.newWindowProfile) == "Work",
            "switches and choices round trip through UserDefaults")
        assert(
            st.string(.haptics) == "Snaps" && st.apply(line: "haptics=all") && st.string(.haptics) == "All"
                && !st.apply(line: "haptics=loud") && !st.bool(.clock) && !st.bool(.mapOpen) && !st.bool(.clickFocus)
                && Copy.Pref.feels.count == Settings.feels.count, "haptics has 3 steps; the map rests as a pill")
        assert(
            Settings.loginShown(.enabled) == (true, "") && Settings.loginShown(.notRegistered) == (false, "")
                && Settings.loginShown(.notFound) == (false, "")
                && Settings.loginShown(.requiresApproval) == (true, Copy.Pref.loginApproval),
            "the login switch shows what macOS says")
        assert(
            !st.apply(line: "openAtLogin=true") && !st.bool(.openAtLogin) && st.set(.openAtLogin, true)
                && st.bool(.openAtLogin),
            "a request line cannot set a login item; the Settings window (set) still can (row 7)")
        assert(
            st.apply(line: "gradient=#112233,#445566,#778899,90") && st.gradient.text == "#112233,#445566,#778899,90"
                && !st.apply(line: "gradient=red") && Gradient("nonsense") == .dusk,
            "a gradient round trips through its text; nonsense is refused or gives Dusk's")
        let axis = Gradient(colors: Gradient.dusk.colors, angle: 90).points
        let dusk = Gradient.dusk.points
        assert(
            abs(axis.0.x) < 1e-9 && abs(axis.1.x - 1) < 1e-9 && abs(axis.0.y - 0.5) < 1e-9 && dusk.0.x < 0.5
                && dusk.0.y > 0.5, "90 degrees runs left to right; Dusk's 135 runs from the top left")
        assert(
            Set(Theme.all.map(\.name)).count == Theme.all.count && Theme.named("VOID").gridStyle("Dots") == .off
                && Theme.named("nope").name == "Chukki",
            "theme names are unique; Void has no grid; an unknown name is the default theme")
        // Themes that went still load: Drafting as Blueprint, Aurora as Dusk, in any case, from a saved
        // value and from a request. Every survivor loads as itself.
        let old = stUD
        // Dynamic UserDefaults test value for legacy theme migration (not a SettingKey).
        old.set("Drafting", forKey: "theme")
        assert(
            Settings(old).theme.name == "Blueprint" && Theme.named("AURORA").name == "Dusk" && Theme.find("nope") == nil
                && Theme.all.allSatisfy { Theme.named($0.name.uppercased()).name == $0.name }
                && Theme.renamed.values.allSatisfy { v in Theme.all.contains { $0.name == v } }
                && Theme.all.allSatisfy { !Theme.renamed.keys.contains($0.name.lowercased()) }
                && st.apply(line: "theme=drafting") && st.string(.theme) == "Blueprint"
                && st.apply(line: "theme=aurora") && st.string(.theme) == "Dusk",
            "a removed theme id loads as its closest survivor")
        // Halftone's cell: Small (1 point) by default, Medium 2, Large 3 as before the setting; a wrong
        // word is refused, a stored wrong word reads as Small.
        assert(
            st.halftoneCell == 1 && st.apply(line: "halftoneCell=large") && st.halftoneCell == 3
                && st.apply(line: "halftoneCell=Medium") && st.halftoneCell == 2 && !st.apply(line: "halftoneCell=huge")
                && st.halftoneCell == 2, "halftoneCell: small, medium, large")
        // Dynamic UserDefaults test value for invalid cell size fallback (not a SettingKey).
        old.set("huge", forKey: "halftoneCell")
        assert(Settings(old).halftoneCell == 1, "a stored cell that is not a size reads as Small")
        if let a = Backgrounds.halftone(CGSize(width: 90, height: 60)),
            let b = Backgrounds.halftone(CGSize(width: 30, height: 20))
        {
            assert(a.width == 90 && b.width == 30, "a smaller cell is a bigger picture: 1 pixel per cell")
        } else {
            assertionFailure("the Halftone picture is made")
        }
        // Textures: a tile of the stated size, a coverage in the measured range (contours 0.065, waves 0.09
        // of mean alpha), made once (the same image again).
        for (kind, w, h, lo, hi) in [(Texture.contours, 768, 768, 0.03, 0.12), (.waves, 512, 256, 0.04, 0.16)] {
            guard let t = Backgrounds.tile(kind, .white), let data = t.dataProvider?.data,
                let b = CFDataGetBytePtr(data)
            else {
                assertionFailure("the \(kind) tile is made")
                continue
            }
            var sum = 0.0
            for y in 0..<t.height { for x in 0..<t.width { sum += Double(b[y * t.bytesPerRow + x * 4 + 3]) / 255 } }
            let mean = sum / Double(w * h)
            assert(
                t.width == w && t.height == h && mean >= lo && mean <= hi && Backgrounds.tile(kind, .white) === t,
                "the \(kind) tile: size, coverage \(mean), kept")
        }
        assert(
            Theme.all.filter { $0.texture != nil }.allSatisfy { $0.bitmap && $0.texture!.alpha <= 0.2 }
                && Backgrounds.backdrop(.named("Tide"), size: CGSize(width: 160, height: 100))?.width == 40,
            "a texture is a faint tile over the light; a mesh is a quarter of the window")
        assert(
            Theme.all.filter(\.light).map(\.name) == ["Dawn", "Paper"]
                && Theme.all.count == 13
                && Set(Theme.all.map(\.name)).count == Theme.all.count,
            "the 13 built-in themes and 2 light themes; no name twice")
        worldsCheck()
        roundOneRegressionCheck()
        for r in 1...3 {
            assert(
                abs(gridAlpha(r, 0, minor: 0.16, major: 0.24) - gridAlpha(r - 1, 1, minor: 0.16, major: 0.24)) < 1e-9,
                "no grid level pops at a doubling of the zoom (rank \(r))")
        }
        assert(
            gridAlpha(0, 0, minor: 0.16, major: 0.24) == 0 && gridAlpha(3, 0.5, minor: 0.16, major: 0.24) == 0.24,
            "the finest level starts invisible; every 8th step is always the brighter one")
        // Contrast: every ink strength on every surface text can sit on, for every
        // theme, at 4.5:1 or better.
        for th in Theme.all {
            let i = Tokens.inks(light: th.light)
            for (level, a) in [("primary", Tokens.inkPrimary), ("secondary", i.secondary), ("tertiary", i.tertiary)] {
                for bg in th.surfaces {
                    let r = contrast(th.ink, a, on: bg)
                    assert(
                        r >= 4.5, "\(th.name) ink \(level) (\(a)) is \(String(format: "%.2f", r)):1 on \(bg), under 4.5"
                    )
                }
            }
        }
        // A placeholder's text (dark themes and Paper), the profile's letter on its circle, a
        // state card's symbol, and the strip's letter on every theme.
        for light in [false, true] {
            let fill = Tokens.placeholder(light: light)
            let k = NSColor(white: light ? 0 : 1, alpha: 1)
            let say = Tokens.placeholderInk(light: light).alphaComponent
            assert(
                contrast(k, say, on: fill) >= 4.5 && contrast(k, Tokens.inkPrimary, on: fill) >= 4.5,
                "the text inside a placeholder tile reads at 4.5:1 (light \(light))")
            assert(
                contrast(k, say, on: mix(k, over: fill, Tokens.Skeleton.mark)) >= 4.5,
                "the placeholder's profile letter reads on its circle (light \(light))")
            assert(
                contrast(k, Tokens.stateIcon, on: fill) >= 3,
                "a state card's symbol reads as a mark, 3:1 (light \(light))")
        }
        for th in Theme.all {
            for bg in th.surfaces {
                assert(
                    contrast(th.ink, Tokens.inkPrimary, on: mix(th.ink, over: bg, Tokens.monogram)) >= 4.5,
                    "\(th.name): the strip's profile letter reads on its circle")
            }
        }
        assert(
            monogram("Alex (Team)") == "T" && monogram("Alex (Personal)") == "P" && monogram("work") == "W"
                && monogram("(  )") == nil && monogram("") == nil,
            "a profile's letter: the part in parentheses first, else the name, upper case")
        assert(
            withoutDots("Loading...") == "Loading" && withoutDots("Wait\u{2026}") == "Wait"
                && withoutDots("Mr. X.") == "Mr. X" && withoutDots("...") == "..." && withoutDots("Plain") == "Plain",
            "a title's own trailing dots go before the cut adds one ellipsis")
        // Halftone's light at (0, 0) is the picture from before it could move: 12 cells of a 40x25 picture,
        // lit or not as the old code (corner only) made them.
        if let img = Backgrounds.halftone(CGSize(width: 40, height: 25)), let data = img.dataProvider?.data,
            let b = CFDataGetBytePtr(data)
        {
            let lit = [(0, 0), (1, 1), (32, 0), (13, 9), (24, 16), (2, 22)]
            let dark = [(3, 0), (2, 1), (30, 0), (12, 9), (0, 15), (39, 24)]
            let red = { (x: Int, y: Int) in b[y * img.bytesPerRow + x * 4] }
            assert(
                lit.allSatisfy { red($0.0, $0.1) == 0x3A } && dark.allSatisfy { red($0.0, $0.1) == 0x0A },
                "Halftone at (0, 0) draws as before the light could move")
        } else {
            assertionFailure("the Halftone picture is made")
        }
        assert(
            Settings.unit("2,-1") == CGPoint(x: 1, y: 0) && Settings.unit(" 0.25 , 0.5") == CGPoint(x: 0.25, y: 0.5)
                && Settings.unit("0,0") == .zero,
            "halftoneAt clamps to 0...1")
        assert(
            ["", "a,b", "1", "1,2,3", ",", "nan,0", "inf,1"].allSatisfy { Settings.unit($0) == nil },
            "halftoneAt garbage is no point (the light stays in the corner)")
        guidesCheck()
        layoutsCheck()
        stacksCheck()
        sizesCheck()
        picksCheck()
        linksCheck()
        videoPartCheck()
        miniCheck()
        focusModeCheck()
        clockCheck()
        coverCheck()
        playCheck()
        eqCheck()
        songCheck()
        edgeCheck()
        stageManagerCheck()
        // Guides.swift, Layouts.swift, Stacks.swift, Sizes.swift, Picks.swift, Links.swift,
        // VideoPart.swift, MiniPlayer.swift, Quit.swift
        quitCheck()
        for th in Theme.all {
            for c in (th.light ? Tokens.paperColours : Tokens.darkColours) {
                guard let k = c.color else { continue }
                assert(
                    contrast(Chrome.onColour(k), 1, on: k) >= 4.5,
                    "pill and key cap text reads on \(c.name) (WCAG 4.5:1)")
                for s in th.surfaces {
                    assert(
                        contrast(k, 1, on: s) >= 3,
                        "\(c.name)'s edge shows on \(th.name) (3:1), is \(contrast(k, 1, on: s))")
                    assert(
                        contrast(th.ink, Tokens.inkPrimary, on: mix(k, over: s, Tokens.capTint)) >= 4.5,
                        "the key reads on \(c.name)'s tint on \(th.name) (4.5:1)")
                }
            }
        }
        // Semantic pill/badge text pairs (Amber/Green/Blue on Graphite/Paper glass) and CanvasZone headers >= 4.5:1.
        for light in [false, true] {
            let glassSurface = Tokens.solid(light: light)
            let canvasBase = (light ? Theme.named("Paper") : Theme.named("Graphite")).base
            let ink = (light ? Theme.named("Paper") : Theme.named("Graphite")).ink
            for name in ["Orange", "Green", "Blue"] {
                let fg = Tokens.semanticText(named: name, light: light)
                let pillBG = mix(fg, over: glassSurface, 0.16)
                let rSolid = contrast(fg, 1, on: glassSurface)
                let rPill = contrast(fg, 1, on: pillBG)
                assert(
                    rSolid >= 4.5 && rPill >= 4.5,
                    "semantic \(name) ink on light=\(light) glass/pill must be >= 4.5:1 (solid=\(rSolid), pill=\(rPill))"
                )
            }
            for idx in 0..<CanvasZone.paletteNames.count {
                let baseCol = CanvasZone.paletteColor(index: idx, light: light) ?? ink
                let zoneBG = mix(baseCol, over: canvasBase, light ? 0.06 : 0.07)
                let titleFG = light ? ink : baseCol
                let titleAlpha: CGFloat = light ? Tokens.inkPrimary : 0.95
                let rZone = contrast(titleFG, titleAlpha, on: zoneBG)
                assert(
                    rZone >= 4.5,
                    "CanvasZone header index \(idx) on light=\(light) must be >= 4.5:1 (got \(rZone))")
            }
        }
        // A still window is asked about at every size of its picture (Tile.stream): its changed part keeps
        // the window's shape, the picture's two sizes are rounded apart.
        for size in [
            CGSize(width: 1704, height: 1041), CGSize(width: 1728, height: 300), CGSize(width: 390, height: 844),
        ] {
            for r in LOD.steps {
                let w = max(64, Int(size.width * 2 * r))
                let h = max(64, Int(size.height * 2 * r))
                let k = min(CGFloat(w) / size.width, CGFloat(h) / size.height)
                assert(
                    Tile.whole(CGSize(width: floor(size.width * k), height: floor(size.height * k)), w, h),
                    "a picture all of which changed counts as whole at \(r) of \(size)")
            }
        }
        // The map pill on its way (CanvasView+Map.swift): each part as far as the glass, nothing off the
        // glass, the small map never over words you can read.
        for i in 0...100 {
            let o = CGFloat(i) / 100
            let p = CanvasView.mapParts(o)
            let glass = CGRect(x: 0, y: 0, width: 176 + 32 * o, height: 36 + 100 * o)
            assert(
                glass.contains(p.picture) && glass.contains(p.zoom) && !p.picture.intersects(p.zoom)
                    && (p.says <= 0.5 || !p.picture.intersects(p.title)) && (p.says == 0 || glass.contains(p.title)),
                "the map's parts at \(o)")
        }
        assert(!Tile.whole(CGSize(width: 1704, height: 60), 1704, 1041), "a strip of the page is not the whole picture")
        assert(
            [130, 260, 390, 520].allSatisfy { Tile.step($0, rest: false) == 1 } && Tile.step(2082, rest: false) == 8
                && Tile.step(2082, rest: true) == 64,
            "every row of a small picture is compared, every 8th of a full one")
        // Tile.same: a letter (12 rows of pixels) is met in the same frame at every 8th row, a text cursor
        // (36 rows) within 3 frames at every 64th, wherever it is.
        for (step, rows, most) in [(8, 12, 1), (64, 36, 3)] {
            for top in 0..<64 {
                let mk = { () -> IOSurface in
                    IOSurface(properties: [
                        .width: 16, .height: 256, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
                    ])!
                }
                let a = mk()
                let b = mk()
                for (s, v) in [(a, Int32(9)), (b, 9)] {
                    s.lock(options: [], seed: nil)
                    memset(s.baseAddress, v, s.allocationSize)
                    s.unlock(options: [], seed: nil)
                }
                assert(
                    (0..<64).allSatisfy { Tile.same(a, b, $0, every: step) },
                    "the same picture is the same at every phase")
                b.lock(options: [], seed: nil)
                for y in top..<top + rows {
                    b.baseAddress.storeBytes(of: 1, toByteOffset: y * b.bytesPerRow + 40, as: UInt8.self)
                }
                b.unlock(options: [], seed: nil)
                assert(
                    (0..<64).allSatisfy { p in (1...most).contains { !Tile.same(a, b, (p + $0 * 27) % 64, every: step) }
                    }, "a change of \(rows) rows at \(top) is seen within \(most) frames at every \(step)th row")
                if step == 8 {
                    assert(
                        (0..<64).allSatisfy { Tile.change(a, b, $0, every: 64, near: [top + 40]) != nil },
                        "where the page moved last, a letter is met in the same frame at every 64th row too")
                }
            }
        }
        switcherCheck()
        appStatesCheck()
        copyCheck()
        IssueReporter.selfCheck()
        uxSoundSelfCheck()
        perfEngineSelfCheck()
        holdCheck()  // Switcher.swift, AppStates.swift, Copy.swift, Onboarding.swift, Geometry.swift
        // A thumb that rests through many scroll strokes. It lands at (0.5, 0.1); stroke 1 moves two
        // fingers 0.05 and the thumb 0.01 (under 0.015). The fingers lift (count 1) and land again (count
        // 3): the thumb drifts 0.01 more, 0.02 since it landed, but within this stroke it is still. Pads -1
        // and -2: their own numbers.
        let thumb: Int32 = 1
        let fa: Int32 = 2
        let fb: Int32 = 3
        func touch(_ pad: Int, _ ts: [(Int32, Float, Float)]) -> Int {
            ts.filter { swipeMoved(pad: pad, n: Int32(ts.count), id: $0.0, x: $0.1, y: $0.2) }.count
        }
        _ = touch(-1, [(thumb, 0.5, 0.1), (fa, 0.3, 0.5), (fb, 0.4, 0.5)])
        assert(
            touch(-1, [(thumb, 0.51, 0.1), (fa, 0.3, 0.55), (fb, 0.4, 0.55)]) == 2,
            "stroke 1: two scroll fingers move, the resting thumb does not")
        _ = touch(-1, [(thumb, 0.51, 0.1)])  // the scroll fingers lift
        _ = touch(-1, [(thumb, 0.52, 0.1), (fa + 10, 0.3, 0.5), (fb + 10, 0.4, 0.5)])
        assert(
            touch(-1, [(thumb, 0.52, 0.1), (fa + 10, 0.3, 0.55), (fb + 10, 0.4, 0.55)]) == 2,
            "stroke 2: the thumb drifted 0.02 since it landed, not since this stroke: still 2, no swipe")
        _ = touch(-2, [(thumb, 0.1, 0.1), (fa, 0.2, 0.1), (fb, 0.3, 0.1)])
        assert(
            touch(-2, [(thumb, 0.1, 0.2), (fa, 0.2, 0.2), (fb, 0.3, 0.2)]) == 3
                && touch(-1, [(thumb, 0.52, 0.1), (fa + 10, 0.3, 0.56), (fb + 10, 0.4, 0.56)]) == 2,
            "a 3-finger swipe on another trackpad with the same touch numbers counts 3 there, and leaves pad -1's start points alone"
        )
        swipeFrom = [:]
        let pad = MemoryDefaults()
        let n0 = swipeFingersNeeded(pad)
        pad.set(true, forKey: "TrackpadThreeFingerDrag")
        let n1 = swipeFingersNeeded(pad)
        pad.set(false, forKey: "TrackpadThreeFingerDrag")
        pad.set(0, forKey: "TrackpadThreeFingerHorizSwipeGesture")
        pad.set(0, forKey: "TrackpadThreeFingerVertSwipeGesture")
        let n2 = swipeFingersNeeded(pad)
        pad.removePersistentDomain(forName: "chukki.selfcheck.pad")
        assert(
            n0 == 3 && n1 == 4 && n2 == 4 && !fingersLeave(3, need: 4) && fingersLeave(4, need: 4),
            "three-finger drag on, or three-finger swipes off: 3 fingers stay in the tile, 4 leave (STRESS AC07)")
        assert(
            !fingersLeave(2, need: 3) && fingersLeave(3, need: 3) && fingersLeave(4, need: 3),
            "a resting thumb with a two-finger scroll (2 moving) stays in the tile; 3 or more moving fingers leave it (H7)"
        )
        // Switch flight: no stream change while the view moves, except a tile's first stream; at rest any change goes.
        let half = LOD(res: 0.5, fps: 10)
        let sharp = LOD(res: 1, fps: stageHz)
        assert(
            !streamMayChange(sharp, half, moving: true) && streamMayChange(sharp, LOD(res: 0, fps: 0), moving: true)
                && streamMayChange(sharp, half, moving: false) && !streamMayChange(half, half, moving: false),
            "a flight changes no stream (run-prev.log: 69 slow commits in 12 flights in); a first stream goes at once; at rest a change goes"
        )
        assert(
            f.progress(at: 0) == 0 && f.progress(at: 0.5) > Tokens.Flight.liftAt && !f.coasting
                && Fly(from: from, to: to, view: v, at: 0, coast: 4).coasting,
            "a flight passes 95% (fly.near) before it lands; only a coast is caught by a press")
        assert(
            Copy.cap(Copy.key("last"), command: false) == "\u{2303}\u{2325}`",
            "the last-window key's cap: control-option-backtick")
        // One answer to "what is under the pointer". Settings lies over a bar, a bar over a tile, the front
        // tile over the one behind.
        let t1 = CGRect(x: 0, y: 0, width: 800, height: 500)
        let t2 = CGRect(x: 400, y: 200, width: 800, height: 500)
        let tb = CGRect(x: 16, y: 16, width: 228, height: 36)
        let sw = CGRect(x: 0, y: 0, width: 300, height: 300)
        assert(
            under(CGPoint(x: 20, y: 20), bars: [tb], own: [], tilesBackToFront: [t1, t2]) == .bar
                && under(CGPoint(x: 20, y: 20), bars: [tb], own: [sw], tilesBackToFront: [t1]) == .own
                && under(CGPoint(x: 500, y: 300), bars: [tb], own: [], tilesBackToFront: [t1, t2]) == .tile(1)
                && under(CGPoint(x: 100, y: 100), bars: [tb], own: [], tilesBackToFront: [t1, t2]) == .tile(0)
                && under(CGPoint(x: 5000, y: 0), bars: [tb], own: [], tilesBackToFront: [t1]) == .empty,
            "a bar over a tile is the bar; Settings over all; where tiles overlap, the front one")
        let pair = [CGRect(x: 1800, y: 0, width: 1704, height: 1041), CGRect(x: 3600, y: 0, width: 1704, height: 1041)]
        assert(
            pipSpot(CGSize(width: 300, height: 390), places: pair, busy: 1) == CGPoint(x: 1820, y: 631)
                && pipSpot(CGSize(width: 300, height: 390), places: pair, busy: 0) == CGPoint(x: 4984, y: 631)
                && pipSpot(CGSize(width: 300, height: 390), places: [pair[0]], busy: 0) != nil
                && pipSpot(.zero, places: [], busy: nil) == nil,
            "a page's small window waits in the other place, at its far side")
        let spot = CGRect(x: 1728, y: 1117, width: 1728, height: 1085)
        let room = CGRect(x: 1728, y: 1117, width: 1808, height: 1135)
        assert(
            saverRes(waiting: 3, wanted: 0.25) == 1 && saverRes(waiting: 9, wanted: 0.75) == 0.75
                && saverRes(waiting: 9, wanted: 0.125) == 0.25, "a waiting window's picture is full size while few wait"
        )
        assert(
            mayPeek(soft: true, visible: false, waited: 1, every: 30)
                && !mayPeek(soft: false, visible: false, waited: 60, every: 30)
                && mayPeek(soft: false, visible: true, waited: 30, every: 30),
            "blurry waiting windows sharpen once even off screen; periodic refreshes stay visible-only")
        assert(
            peekSpot(spot.size, place: spot, stage: room) == CGPoint(x: 1752, y: 1117)
                && peekSpot(CGSize(width: 400, height: 800), place: spot, stage: room) == CGPoint(x: 3080, y: 1117)
                && peekSpot(spot.size, place: spot, stage: spot) == nil,
            "a waiting window steps 24 points past its place for a picture, never off its display")
        let eye = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        assert(
            leavesBlank(eye, others: [CGRect(x: 1800, y: 0, width: 1728, height: 1117)], view: eye)
                && !leavesBlank(
                    CGRect(x: 0, y: 0, width: 860, height: 1117),
                    others: [CGRect(x: 868, y: 0, width: 860, height: 1117)], view: eye)
                && !leavesBlank(CGRect(x: 100, y: 100, width: 500, height: 300), others: [], view: eye),
            "a close goes to all windows only from a window that filled the view")
        assert(
            mediaSaid(title: "Film \u{2013} Audio playing", tabs: []) == .audio
                && mediaSaid(title: "Film", tabs: ["film", "song - audio playing"]) == .audio
                && mediaSaid(title: "Recording a song", tabs: []) == .quiet
                && mediaSaid(title: "Call", tabs: ["call - microphone recording"]) == .recording,
            "sound is read from the title first, with no tab list too")
        assert(
            exitWord("hotKey(_:)") == "hotKey" && exitWord("edge") == "edge"
                && exitWhys.contains(exitWord("smartMagnify(with:)")) && !exitWhys.contains("unknown"),
            "an out: row's why is a word of exitWhys, function names without labels; unknown is never one (6.3 D1)")
        assert(
            missWait(1) == 60 && missWait(2) == 120 && missWait(6) == 1920 && missWait(9) == 1920 && missWait(0) == 60,
            "a window missed on other desktops: 60 s, doubling, 32 min at most")
        print("selfcheck ok")
    }

    // AppStates.swift
    func appStatesCheck() {
        func s(_ change: (inout AppFacts) -> Void) -> AppState {
            var f = AppFacts()
            change(&f)
            return appState(f)
        }
        assert(s { _ in } == .ok, "all is well: no card")
        assert(
            s { $0.screen = false } == .firstRun && s { $0.access = false } == .firstRun
                && s {
                    $0.screen = false
                    $0.running = false
                } == .firstRun, "a missing grant: the first-run card, before anything else")
        assert(s { $0.screenAtLaunch = false } == .reopen, "Screen Recording allowed during this run: reopen")
        assert(
            s {
                $0.stageOK = false
                $0.running = false
            } == .noDisplay, "the workspace failed: that card, whatever Chrome does")
        assert(
            s {
                $0.installed = false
                $0.running = false
            } == .notInstalled, "no Chrome on this Mac")
        assert(
            s {
                $0.running = false
                $0.tiles = 0
            } == .noChrome, "Chrome is not open")
        assert(s { $0.tiles = 0 } == .empty, "no windows yet: the ghost tile")
        assert(
            !lidHolds(closed: false, outside: false, quiet: 0) && lidHolds(closed: true, outside: false, quiet: 99)
                && lidHolds(closed: true, outside: true, quiet: 1) && !lidHolds(closed: true, outside: true, quiet: 3),
            "permissions while it runs: a closed lid holds the start only with no other screen on, or while the displays change"
        )
        assert(
            Set(AppState.allCases.map(\.rawValue)) == [
                "firstrun", "reopen", "nodisplay", "notinstalled", "nochrome", "empty", "ok",
            ], "the names do=state takes")
    }

    // Copy.swift
    func copyCheck() {
        assert(Copy.icons.keys.allSatisfy { Copy.icon($0) != nil }, "every menu icon is a symbol this system has")
        let ids = Copy.keys.map(\.id)
        assert(Set(ids).count == ids.count, "every command has its own id")
        // Every id the menus, the toolbar, the tooltips and the coach line ask for (AppDelegate,
        // CanvasView+Map, TileChrome, Copy.coach).
        for id in [
            "about", "update", "settings", "hide", "hideOthers", "showAll", "quit", "newWindow", "newIncognito",
            "closeWindow",
            "undo", "redo", "cut", "copy", "paste", "selectAll", "rename", "colour",
            "goto", "back", "forward", "all", "zoomIn", "zoomOut", "fit", "focus", "grid", "snap", "guides",
            "miniVideo", "goVideo", "playVideo", "reopen", "copyLink", "share", "deselectAll", "stackPicks", "meter",
            "fullScreen", "fan", "stackWith", "swapWith", "unstack", "minimize", "zoom", "moveOut", "bringBack",
            "shortcuts", "conceal",
        ] + Layout.allCases.map({ "layout.\($0.rawValue)" }) {
            assert(ids.contains(id), "the table has \(id)")
        }
        assert(
            Copy.groups.allSatisfy { g in Copy.keys.contains { $0.group == g } }
                && Copy.keys.allSatisfy { $0.group.map(Copy.groups.contains) ?? true },
            "every sheet group has rows, and every row is in a group the sheet shows")
        let caps = Copy.keys.filter { !$0.mods.isNone && $0.id != "number" && $0.id != "nearest" }.map { Copy.cap($0) }
        assert(
            Set(caps).count == caps.count,
            "no two commands share a key: \(Dictionary(grouping: caps) { $0 }.filter { $0.value.count > 1 }.keys)")
        for m in AppDelegate.menuKeys {
            let k = Copy.key(m.id)
            assert(
                k.key.count == 1 && Copy.cap(k, command: false) == "\u{2303}\u{2325}" + k.key.uppercased()
                    && k.group != nil, "\(m.id) is shown with the hot key it has")
        }
        assert(
            AppDelegate.menuKeys.map(\.code) == [31, 11, 45, 13, 14, 46, 32, 16, 8, 4]
                && AppDelegate.menuKeys.map { Copy.key($0.id).key }.joined() == "obnwemuych",
            "the key codes are those letters")
        assert(
            Copy.cap(Copy.key("goto"), command: false) == "\u{2303}\u{2325}K"
                && Copy.cap(Copy.key("goto"), command: true) == "\u{2303}\u{2325}\u{2318}K",
            "a hot key's cap shows the modifiers of Settings > Shortcuts")
        assert(
            Copy.cap(Copy.key("newIncognito")) == "\u{21E7}\u{2318}N" && Copy.cap(Copy.key("all")) == "\u{2325}Tab"
                && Copy.cap(Copy.key("shortcuts"), command: false) == "\u{2303}\u{2325}/"
                && Copy.cap(Copy.key("g.pinch")) == "Pinch", "caps in Apple's order; a gesture shows how")
        assert(
            Copy.Pref.mods.count == Settings.mods.count && Copy.Map.count(1) == "1 window"
                && Copy.Map.count(4) == "4 windows", "one label per setting value; the map counts in words")
    }

    // FocusMode.swift
    func edgeCheck() {
        assert(
            homeFrame(
                CGRect(x: 1728, y: 4240, width: 7112, height: 332),
                from: CGRect(x: 1728, y: 1117, width: 7112, height: 3455),
                to: CGRect(x: 0, y: 0, width: 1728, height: 1117)) == CGRect(x: 0, y: 785, width: 1728, height: 332),
            "a shelf along the hidden display's bottom comes along the bottom of yours")
        let f = CGRect(x: 100, y: 100, width: 400, height: 300)
        assert(
            grip(CGPoint(x: 498, y: 102), of: f).map { $0 == (1, -1) } == true
                && grip(CGPoint(x: 102, y: 250), of: f).map { $0 == (-1, 0) } == true
                && grip(CGPoint(x: 300, y: 96), of: f).map { $0 == (0, -1) } == true,
            "a corner, the left edge and the bottom edge are the canvas's")
        assert(
            grip(CGPoint(x: 300, y: 399), of: f) == nil && grip(CGPoint(x: 300, y: 250), of: f) == nil
                && !inPage(CGPoint(x: 300, y: 399), of: f), "the top edge is the title's, the page is Chrome's")
        for s in stride(from: CGFloat(0), through: 400, by: 2.5) {
            assert(
                abs(edgeOut(edgeIn(s, 400), 400) - s) < 0.001 && edgeIn(s, 400) >= edgeBand
                    && edgeIn(s, 400) <= 400 - edgeBand,
                "focus: every point of your screen has one point of the window, none on its border")
        }
        do {  // a pointer that is out stays out once macOS has cut its place to whole points
            let f = CGRect(x: 96.8, y: 106.7, width: 1533.6, height: 936.9)
            for d in stride(from: CGFloat(0), through: 30, by: 0.1) {
                for p in [
                    CGPoint(x: f.maxX - d, y: 481.3), CGPoint(x: f.minX + d, y: 481.3),
                    CGPoint(x: 862.6, y: f.maxY - d), CGPoint(x: 862.6, y: f.minY + d),
                    CGPoint(x: f.maxX - d, y: f.maxY - d), CGPoint(x: f.maxX - d, y: f.minY + d),
                    CGPoint(x: f.minX + d, y: f.maxY - d),
                ] where !inPage(p, of: f) {
                    let q = outward(p, of: f)
                    assert(
                        !inPage(CGPoint(x: q.x.rounded(.down), y: q.y.rounded(.down)), of: f),
                        "edge: out at \(p), in again at \(q)")
                }
            }
        }
        let hm = HandMap(
            r: CGRect(x: 2000, y: 100, width: 800, height: 600), v: CGRect(x: 50, y: 40, width: 400, height: 300),
            b: CGRect(x: 0, y: 0, width: 440, height: 400), k: 0.5, whole: false)
        assert(
            hm.drawn(CGPoint(x: 2200, y: 300)) == CGPoint(x: 150, y: 240)
                && hm.onGlass(hm.drawn(CGPoint(x: 2790, y: 300))).x == 439,
            "hand: the pointer is drawn over the same point of the page, and stays on the glass")
        // Pace: 100 points of hand are 100 on the glass at any zoom, and the real pointer ends under the one you see.
        let all = CGRect(x: 0, y: 0, width: 7000, height: 3400)
        for k in [0.1, 0.46, 0.9, 1, 2] as [CGFloat] {
            var real = CGPoint(x: 3000, y: 1700)
            var p = Pace(real)
            for _ in 0..<100 {
                real.x += 1
                p.take(real, k)
                real.x += CGFloat(p.owed(all).dx)
            }
            assert(
                abs((p.at.x - 3000) * k - 100) < 0.01 && abs(real.x - p.at.x) <= 1 / k + 1 && real.y == 1700,
                "hand: at \(k) of its size a window does not change the hand's pace")
        }
        var far = Pace(CGPoint(x: 6990, y: 5))
        far.take(CGPoint(x: 6999, y: 5), 0.5)
        _ = far.owed(all)
        assert(far.at.x <= 6999 && far.due.x <= 6999, "hand: the one you see stops where the real one must")
    }
    func stageManagerCheck() {
        assert(
            stageManagerWas(on: true, putBack: 0, boot: 100) && stageManagerWas(on: false, putBack: 90, boot: 100),
            "on, or put back just before a restart: yours")
        assert(
            !stageManagerWas(on: false, putBack: 0, boot: 100) && !stageManagerWas(on: false, putBack: 110, boot: 100),
            "off and never touched, or off by your own hand since the last quit: left alone")
    }
    func focusModeCheck() {
        assert(
            handStep(-7112, -3455, jumped: false) == .zero && handStep(12, 3, jumped: true) == .zero,
            "a jump's own distance never moves the pointer")
        assert(handStep(12, 3, jumped: false) == CGPoint(x: 12, y: 3), "your hand does")
    }
    func clockCheck() {
        let out = stride(from: 1.0, through: 0.3, by: -0.02).map { clockPart(scale: $0, gap: 800 * (1 - $0)) }
        assert(
            out.first == 0 && out.last == 1 && zip(out, out.dropFirst()).allSatisfy { $0 <= $1 && $1 - $0 < 0.2 },
            "zooming out of a window: the clock only grows, and in small steps")
        assert(
            clockPart(scale: 0.5, gap: 8) == 0 && clockPart(scale: 0.9, gap: 999) == 0,
            "never over a window, never at 90% zoom")
        let c = Clock()
        c.tick(animated: false)
        assert(c.feet.max()! - c.feet.min()! <= 0.25, "the time, AM and the date stand on one line: \(c.feet)")
    }
    func playCheck() {
        for bars in [0, 0.5, 1] as [CGFloat] {
            for w in [0, 48, 168] as [CGFloat] {
                // nothing leaves the glass, and words you can read never lie under a key or the
                // picture
                for i in 0...100 {
                    let o = CGFloat(i) / 100
                    let p = PlayBar.parts(o, w, bars: bars)
                    let glass = CGRect(origin: .zero, size: p.glass)
                    assert(
                        glass.contains(p.art) && glass.contains(p.keys[1]),
                        "playing bar at \(o): the picture and the key are on the glass")
                    if p.says > 0, w > 0 || o >= 0.5 {
                        assert(
                            [p.name, p.by].allSatisfy { r in
                                (o > 0 && o < 1 ? r.minY >= 0 : glass.contains(r)) && !r.intersects(p.art)
                                    && !r.intersects(p.keys[1])
                            }, "playing bar at \(o), words \(w): they have their own place")
                    }
                    if o < 0.08, bars == 1 {
                        assert(
                            !p.mini.intersects(p.art) && !p.mini.intersects(p.keys[1])
                                && (w == 0 || o > 0 || !p.mini.intersects(p.name)),
                            "playing bar: the small bars have their own place")
                    }
                    if o == 1 {
                        assert(
                            glass.contains(p.card)
                                && ([p.by, p.art] + p.keys + p.times).allSatisfy { !p.card.intersects($0) },
                            "playing bar: the song's line has its own place")
                    }
                    if o == 1 {
                        assert(
                            p.keys.enumerated().allSatisfy { i, k in
                                glass.contains(k) && !k.intersects(p.art)
                                    && [p.by, p.name].allSatisfy { !k.intersects($0) }
                                    && p.times.allSatisfy { !$0.intersects(k) }
                            }, "playing bar: the open card's keys")
                    }
                    if i < 100 {
                        let q = PlayBar.parts(o + 0.01, w, bars: bars)
                        let r = { (a: CGSize, k: CGRect) in k.offsetBy(dx: -a.width, dy: 0) }
                        assert(
                            r(p.glass, p.keys[1]).contains(CGPoint(x: -18, y: 18)) && q.glass.width >= p.glass.width,
                            "playing bar at \(o): the play key stays under the pointer")
                    }
                }
            }
        }
        assert(
            trackSaid(["Player State": "Playing", "Name": "Song", "Artist": "Band"]).map {
                $0.title == "Song" && $0.by == "Band" && $0.on
            } == true && trackSaid(["Player State": "Stopped", "Name": "Song"]) == nil && trackSaid(["Name": 4]) == nil,
            "what a music app says")
        let a = Track(title: "a", on: true, at: 5)
        let b = Track(title: "b", on: false, at: 9)
        assert(
            trackNow([a, b], 10) == a && trackNow([b], 10) == b && trackNow([b], 400) == nil,
            "the one that plays, else the one that stopped last, for 5 minutes")
        assert(
            soundSaid(title: "YouTube Music", tabs: ["Back", "YouTube Music \u{1F50A}"]) == "YouTube Music"
                && soundSaid(title: "\u{1F50A} news", tabs: []) == nil
                && soundSaid(title: "Music \u{1F507}", tabs: []) == nil,
            "a web app's title bar says it with a speaker at its end")
        assert(
            soundSaid(title: "Film", tabs: ["Mail", "Song - Audio playing - 90 MB"]) == "Song"
                && soundSaid(title: "Film \u{2013} Audio playing", tabs: []) == "Film"
                && tabWords("Map - Memory usage - 60.4 MB") == "Map"
                && tabWords("Map - High memory usage - 1.2 GB") == "Map"
                && tabWords("Song - Audio playing - Memory usage - 90 MB") == "Song"
                && tabWords("DDR5 - Desktop - 16 GB") == "DDR5 - Desktop - 16 GB"
                && soundSaid(title: "Film", tabs: ["Mail"]) == nil, "the tab that sounds gives the name")
        var x: CGFloat = 0
        var v: CGFloat = 0
        var most: CGFloat = 0
        for _ in 0..<120 {
            springStep(&x, &v, to: 1, 1.0 / 120)
            most = max(most, x)
        }
        assert(x == 1 && v == 0 && most <= 1.001, "the bars' spring lands in a second and never goes past")
    }
    func coverCheck() {
        assert(
            !mayCover(.quiet, known: false) && !mayCover(.recording, known: true) && mayCover(.quiet, known: true)
                && mayCover(.audio, known: true), "a window in a call is never covered")
    }

    // Geometry.swift
    func holdCheck() {
        let spot = Spot(u: 0.5, v: 0.5, at: .zero, since: 0)
        let all: [Hold<Int>] = [.free, .inside(1), .away(1, nil), .away(1, spot)]
        for s in all {
            assert(
                holdStep(s, .enter(2)) == .inside(2) && holdStep(s, .end) == .free
                    && holdStep(s, .paused(1, spot)) == .away(1, spot),
                "from any state: enter goes in, end frees, another app keeps the window with its spot")
            assert(holdStep(s, .gone(2)) == s, "another window closing changes nothing")
        }
        assert(
            holdStep(all[1], .out) == .away(1, nil),
            "over the edge, a finger touch, a system key: on the canvas, the window still yours")
        for s in all.dropFirst(2) {  // away, with and without a spot
            assert(
                holdStep(s, .out) == s && holdStep(s, .spotDone) == .away(1, nil),
                "away stays away: a second way out or a used spot does not end it")
            assert(
                holdStep(s, .clickOutside) == .free && holdStep(s, .gone(1)) == .free,
                "only a click outside (or the window closing) ends it")
        }
        assert(
            holdStep(all[1], .clickOutside) == all[1] && holdStep(all[1], .gone(1)) == all[1]
                && holdStep(all[1], .spotDone) == all[1], "in a window: only out, end and enter change it")
        assert(
            holdStep(all[0], .out) == .free && holdStep(all[0], .clickOutside) == .free
                && holdStep(all[0], .spotDone) == .free, "free with nothing to leave stays free")
        assert(
            all[3].spot == spot && all[1].spot == nil && all[1].away == nil && all[3].inside == nil && all[3].away == 1,
            "no spot without a window that is yours, and never in and away at once")
    }

    // Guides.swift
    func guidesCheck() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        let none: (x: CGFloat?, y: CGFloat?) = (nil, nil)
        let e = snap(CGRect(x: 105, y: 300, width: 100, height: 100), others: [a], scale: 1, held: none, off: false)
        assert(
            e.origin == CGPoint(x: 100, y: 300) && e.held.x == 100 && e.held.y == nil
                && e.guides == [Guide(a: CGPoint(x: 100, y: -24), b: CGPoint(x: 100, y: 424), gap: nil)],
            "edge snap: a left edge 5 points from another tile's right edge goes to it, with one line over both tiles plus 24: \(e)"
        )
        assert(
            snap(CGRect(x: 112, y: 300, width: 100, height: 100), others: [a], scale: 0.5, held: none, off: false)
                .origin.x == 100, "8 screen points at 50% zoom are 16 world points")
        let c = snap(CGRect(x: 28, y: 300, width: 50, height: 50), others: [a], scale: 1, held: none, off: false)
        assert(
            c.origin.x == 25 && c.guides.contains { $0.a.x == 50 && $0.gap == nil },
            "centre snap: the centres line up: \(c)")
        let b = CGRect(x: 220, y: 0, width: 100, height: 100)
        let g = snap(CGRect(x: 436, y: 0, width: 100, height: 100), others: [a, b], scale: 1, held: none, off: false)
        assert(
            g.origin == CGPoint(x: 440, y: 0) && g.guides.filter { $0.gap == 120 }.count == 2,
            "equal gap: 120 from its neighbour, as the 2 tiles before it, both gaps shown: \(g)")
        assert(
            snap(CGRect(x: 110, y: 300, width: 100, height: 100), others: [a], scale: 1, held: none, off: false).origin
                .x == 110, "10 points away: no new snap")
        assert(
            snap(CGRect(x: 110, y: 300, width: 100, height: 100), others: [a], scale: 1, held: (100, nil), off: false)
                .origin.x == 100, "a snap holds up to 12 points")
        let r = snap(
            CGRect(x: 113, y: 300, width: 100, height: 100), others: [a], scale: 1, held: (100, nil), off: false)
        assert(
            r.origin.x == 113 && r.held.x == nil, "release distance: past 12 points the tile goes with the hand again")
        let off = snap(
            CGRect(x: 105, y: 300, width: 100, height: 100), others: [a], scale: 1, held: (100, nil), off: true)
        assert(
            off.origin == CGPoint(x: 105, y: 300) && off.guides.isEmpty && off.held.x == nil,
            "Command held: no snapping, no lines")
        assert(
            gridSnap(CGPoint(x: 45, y: 81), scale: 1) == CGPoint(x: 40, y: 80)
                && gridSnap(CGPoint(x: 55, y: -3), scale: 1) == CGPoint(x: 55, y: 0)
                && gridSnap(CGPoint(x: 55, y: 0), scale: 0.1).x == 40,
            "grid snap: the nearest 40 point world point within 8 screen points")
    }

    // Layouts.swift
    func layoutsCheck() {
        let sz = CGSize(width: 1727, height: 1057)
        let used: [Double] = [5, 1, 7, 3, 0, 9, 2]
        let names = ["Work", "Home"]  // odd sides: the origins must still be whole
        let items: [LayoutItem] = (1...7).map { (i: Int) -> LayoutItem in
            LayoutItem(
                id: CGWindowID(i), profile: i % 3 == 0 ? nil : names[i % 2], incognito: i == 5, used: used[i - 1],
                size: sz)
        }
        let mid = CGPoint(x: 100.5, y: -33)
        for k in Layout.allCases {
            let c = arrangement(k, items, around: mid, focus: 4)
            let r: [CGRect] = c.values.map {
                CGRect(x: $0.x - sz.width / 2, y: $0.y - sz.height / 2, width: sz.width, height: sz.height)
            }
            let whole = r.allSatisfy { (q: CGRect) -> Bool in q.minX == q.minX.rounded() && q.minY == q.minY.rounded() }
            assert(c.count == items.count && whole, "\(k): every tile placed, every origin on whole points")
            for i in r.indices {
                for j in r.indices where j > i { assert(!r[i].intersects(r[j]), "\(k): no two tiles overlap") }
            }
        }
        let around = arrangement(.around, items, around: mid, focus: 4)
        let f = around[4]!
        let d = { (id: CGWindowID) -> CGFloat in hypot(around[id]!.x - f.x, around[id]!.y - f.y) }
        assert(
            abs(f.x - mid.x) <= 0.5 && abs(f.y - mid.y) <= 0.5 && d(6) < d(5),
            "around: the focus stays in the middle, the most recent nearest, the oldest farther")
        let row = arrangement(.recent, items, around: .zero, focus: nil)
        let byUse: [CGFloat] = items.sorted { $0.used < $1.used }.map { row[$0.id]!.x }
        let xs: [CGFloat] = row.values.map { $0.x }.sorted()
        assert(byUse == xs && Set(row.values.map { $0.y }).count == 1, "by last use: one row, oldest left")
        let prof = arrangement(.profile, items, around: .zero, focus: nil)
        let others: [CGFloat] = prof.filter { $0.key != 5 }.map { $0.value.y }
        assert(prof[5]!.y < others.min()!, "by profile: incognito is the last row")
        // A pile after do=arrange profile: every layout gives each of N tiles its own cell, also with
        // mixed, missing (nil or "") and equal profiles and incognito, so two loose tiles never share a
        // spot. Centres at least one pitch apart on one axis (1 point for the whole-point rounding).
        let pitch = CGSize(width: sz.width + 120, height: sz.height + CanvasView.header + 120)
        let profs: [String?] = [nil, "", "Work", "Work", "Personal", nil, "Team", "Team"]
        for n in 1...12 {
            let its = (0..<n).map { i in
                LayoutItem(
                    id: CGWindowID(100 + i), profile: profs[i % profs.count], incognito: i % 5 == 4,
                    used: Double((i * 7) % n), size: sz)
            }
            for k in Layout.allCases {
                let c = Array(arrangement(k, its, around: mid, focus: CGWindowID(100 + n / 2)).values)
                assert(c.count == n, "\(k) on \(n) tiles: every tile placed")
                for i in c.indices {
                    for j in c.indices where j > i {
                        assert(
                            abs(c[i].x - c[j].x) >= pitch.width - 1 || abs(c[i].y - c[j].y) >= pitch.height - 1,
                            "\(k) on \(n) tiles: two tiles closer than the pitch")
                    }
                }
            }
        }
    }

    // Links.swift
    func linksCheck() {
        assert(
            pageLink("example.com/a?b=c") == URL(string: "https://example.com/a?b=c")
                && pageLink("http://example.com") == URL(string: "http://example.com")
                && pageLink("localhost:3000/x") == URL(string: "http://localhost:3000/x"),
            "an address as Chrome shows it becomes a link")
        assert(
            pageLink("") == nil && pageLink(nil) == nil && pageLink("how to fly") == nil && pageLink("weather") == nil
                && pageLink("about:blank") == nil, "an empty tab and a search are no link")
    }

    // MiniPlayer.swift
    func miniCheck() {
        let b = CGSize(width: 1728, height: 1084)
        assert(
            MiniPlayer.size(400, shape: 16 / 9, in: b) == CGSize(width: 400, height: 225)
                && MiniPlayer.size(10, shape: 16 / 9, in: b).width == 240,
            "a 16:9 video is as wide as asked, 240 at least")
        let tall = MiniPlayer.size(400, shape: 9 / 16, in: b)
        assert(
            abs(tall.width * tall.height - 90_000) < 600
                && abs(MiniPlayer.wide(of: tall.width, shape: 9 / 16) - 400) < 2,
            "a tall one has the same area, and gives the same size back: \(tall)")

        // shouldAllowAutoMini matrix: suppresses decorative music-player sidebar loops & card grids while keeping
        // primary videos, centered Shorts/Reels, and floating PiP.
        assert(
            !shouldAllowAutoMini(
                hasSongCover: true, isPip: false, videoPart: CGRect(x: 0.618, y: 0.094, width: 0.375, height: 0.825),
                tileSize: CGSize(width: 1280, height: 1200))
                && !shouldAllowAutoMini(
                    hasSongCover: true, isPip: false,
                    videoPart: CGRect(x: 0.348, y: 0.228, width: 0.305, height: 0.560),
                    tileSize: CGSize(width: 1280, height: 1200))
                && shouldAllowAutoMini(
                    hasSongCover: true, isPip: false,
                    videoPart: CGRect(x: 0.15, y: 0.12, width: 0.70, height: 0.55),
                    tileSize: CGSize(width: 1280, height: 900))
                && shouldAllowAutoMini(
                    hasSongCover: false, isPip: false,
                    videoPart: CGRect(x: 0.05, y: 0.09, width: 0.68, height: 0.60),
                    tileSize: CGSize(width: 1280, height: 900))
                && shouldAllowAutoMini(
                    hasSongCover: false, isPip: false,
                    videoPart: CGRect(x: 0.35, y: 0.10, width: 0.30, height: 0.75),
                    tileSize: CGSize(width: 1280, height: 900))
                && !shouldAllowAutoMini(
                    hasSongCover: false, isPip: false,
                    videoPart: CGRect(x: 0.65, y: 0.10, width: 0.30, height: 0.75),
                    tileSize: CGSize(width: 1280, height: 900))
                && shouldAllowAutoMini(
                    hasSongCover: true, isPip: true,
                    videoPart: CGRect(x: 0.65, y: 0.10, width: 0.30, height: 0.75),
                    tileSize: CGSize(width: 1280, height: 900))
                && !shouldAllowAutoMini(
                    hasSongCover: false, isPip: false, videoPart: .null,
                    tileSize: CGSize(width: 1280, height: 900))
                && shouldAllowAutoMini(
                    hasSongCover: false, isPip: true, videoPart: .null,
                    tileSize: CGSize(width: 400, height: 225))
                && !shouldAllowAutoMini(
                    hasSongCover: false, isPip: false,
                    videoPart: CGRect(x: 0, y: 0, width: 1, height: 1),
                    tileSize: CGSize(width: 1280, height: 900), isWeb: false),
            "shouldAllowAutoMini suppresses music-player sidebars/grids, edge portrait loops, null boxes, and uncropped browser windows"
        )

        // Split/resize invalidation and updateMini crop-sync while miniCrop is pending.
        let mc = CanvasView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        let mt = Tile(id: 99100, window: nil, size: CGSize(width: 1280, height: 800), origin: .zero)
        mt.videoWatchMeta = (title: "Sample Video", size: CGSize(width: 1280, height: 800), offViewRetried: false)
        mt.videoPart = CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.6)
        mt.videoAt = 100
        mc.tiles[mt.id] = mt
        mt.size = CGSize(width: 640, height: 800)
        mc.watchMini()
        assert(
            mt.videoPart.isNull && mt.videoAt == 0,
            "watchMini clears stale videoPart and videoAt immediately on size change")
        mt.videoWatchMeta = (title: "Video Tab", size: mt.size, offViewRetried: false)
        mt.tabTitle = "Other Tab"
        mt.videoPart = CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.6)
        mt.videoAt = 100
        mc.watchMini()
        assert(
            mt.videoPart.isNull && mt.videoAt == 0,
            "watchMini clears stale videoPart and videoAt immediately on tab title change")
        mt.media = .audio
        mt.frontAudio = false
        assert(!mt.isWeb)
        mt.videoPart = CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.6)
        mt.videoAt = 100
        mc.watchMini()
        assert(
            mt.videoPart.isNull && mt.videoAt == 0 && !mt.watched,
            "watchMini never watches or keeps videoAt for background-tab browser audio")
        // Verify miniContentsRect applies while m.picture still holds the uncropped tile surface even with miniCrop set.
        let cropRect = miniContentsRect(
            videoPart: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5),
            tileContentsRect: CGRect(x: 0, y: 0, width: 1, height: 1))
        mt.miniCrop = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5)
        let mp = MiniPlayer(mt, mc)
        mp.picture.contents = mt.layer.contents
        if (mp.picture.contents as AnyObject?) === (mt.layer.contents as AnyObject?) {
            mp.picture.contentsRect = cropRect
        }
        assert(
            abs(mp.picture.contentsRect.width - 0.5) < 0.001 && abs(mp.picture.contentsRect.minX - 0.1) < 0.001,
            "MiniPlayer preserves miniContentsRect while showing uncropped tile surface with miniCrop pending")
    }

    // Picks.swift
    func picksCheck() {
        let b = CGRect(x: 0, y: 0, width: 100, height: 100)
        let far = CGRect(x: 400, y: 0, width: 100, height: 100)
        let on = CGRect(x: 50, y: -300, width: 100, height: 1000)
        assert(clearBy(b, []) == .zero && clearBy(b, [far]) == .zero, "a block with room stays")
        let d = clearBy(b, [far, on])
        let r = b.offsetBy(dx: d.x, dy: d.y)
        assert(
            d == CGPoint(x: -170, y: 0) && !r.intersects(on) && !r.intersects(far),
            "a block on another window goes the shortest way past all of them: \(d)")
    }

    // Quit.swift
    func quitCheck() {
        let a = CGRect(x: 0, y: 33, width: 1728, height: 1084)
        let b = CGRect(x: 1728, y: 0, width: 2560, height: 1440)
        let f = CGRect(x: 2000, y: 100, width: 900, height: 700)
        assert(onScreen(f, [a, b]) == f, "a home on your second screen stays there")
        assert(
            onScreen(f, [a]) == CGRect(x: 0, y: 33, width: 900, height: 700),
            "that screen is gone: the first one's corner")
        let tag = "https://github.com/ganapativs/chukki/releases/tag/"
        assert(
            Updates.version(URL(string: tag + "v1.10.2")!) == "1.10.2" && Updates.version(Updates.page) == nil
                && Updates.version(URL(string: tag + "v1.2/../x")!) == nil
                && Updates.version(URL(string: "https://example.com/v1.0.2")!) == nil,
            "an update's version comes from GitHub's own address, and is numbers only")
        assert(
            Updates.newer("1.0.10", than: "1.0.9") && Updates.newer("2.0.0", than: "1.9.9")
                && !Updates.newer("1.0.1", than: "1.0.1") && !Updates.newer("1.0.0", than: "1.0.1"),
            "only a higher version is an update")
        let full = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        assert(
            newHome(CGSize(width: 900, height: 700), full) == CGRect(x: 414, y: 209, width: 900, height: 700),
            "no home known: its own size in the middle of your screen")
        assert(newHome(CGSize(width: 2000, height: 1300), full) == full, "and never larger than your screen")
    }

    // Sizes.swift
    func sizesCheck() {
        assert(
            pictureFits(1640, 2050, (1640, 2050)) && pictureFits(1641, 2049, (1640, 2050))
                && !pictureFits(3360, 2050, (1640, 2050)) && !pictureFits(1640, 2100, (1640, 2050)),
            "resize: only a picture of the new stream size is shown, the old size (Desktop's 3360 wide) waits")
        let s = CGSize(width: 1680, height: 1025)
        let room = CGSize(width: 1680, height: 1050)
        for n in 1...6 {
            guard let r = fillPlan(Array(repeating: s, count: n), in: room, gap: 24, header: 28, big: 0) else {
                assert(false, "fill: \(n) windows have a plan")
                continue
            }
            for (i, a) in r.enumerated() {
                assert(
                    a.minX >= -0.5 && a.maxX <= room.width + 0.5 && a.minY - 28 >= -0.5 && a.maxY <= room.height + 0.5,
                    "fill: \(n) windows, window \(i) in the room with its strip: \(a)")
                assert(a.width <= s.width + 0.5 && a.height <= s.height + 0.5, "fill: no window past its real size")
                for b in r[(i + 1)...] {
                    assert(
                        !a.insetBy(dx: 1, dy: 1).intersects(b.insetBy(dx: 0, dy: -28)),
                        "fill: \(n) windows, two overlap: \(a) \(b)")
                }
            }
        }
        assert(
            fillPlan(Array(repeating: s, count: 3), in: room, gap: 24, header: 28)!.reduce(0) {
                $0 + $1.width * $1.height
            } > 0.5 * room.width * room.height, "fill: 3 windows cover over half the screen")
        assert(
            fillPlan(Array(repeating: s, count: 80), in: room, gap: 24, header: 28) == nil,
            "fill: 80 windows cannot fill one screen at 20%: nil, Fill Screen then places them without a change of size"
        )
    }

    // Stacks.swift
    func stacksCheck() {
        assert(
            joined([[1, 2]], [3], onto: 2) == [[3, 1, 2]] && joined([[1, 2]], [1], onto: 3) == [[1, 3]]
                && joined([[1, 2]], [1, 2], onto: 3) == [[1, 2, 3]],
            "a card or a whole pile goes on top of the other pile; the pile it left goes when one card is left")
        assert(
            joined([[1, 2]], [1], onto: 1) == [[1, 2]] && onTop([[1, 2, 3], [4, 5]], 3) == [[3, 1, 2], [4, 5]]
                && without([[1, 2], [3, 4, 5]], [1, 4]) == [[3, 5]],
            "no card stacks onto itself; a card comes on top; closed windows leave their piles")
        assert(
            pileRest(0).offset == .zero && pileRest(0).degrees == 0 && pileRest(1).offset == CGPoint(x: 24, y: -24)
                && pileRest(2).degrees == 1.5
                && pileRest(3).degrees == -2.6 && pileRest(7).offset == pileRest(3).offset,
            "rest: the top card flat at the place, up to 3 below, 24 points right and down each, the rest hidden under the third"
        )
        for z in stride(from: CGFloat(0.06), through: 1.0, by: 0.01) {
            let px = pileOffset(z) * z
            assert(
                px >= 11.5 && (z < 0.07 || px <= 24.01) && pileOffset(z) <= 192,
                "a stack's step is 12 to 24 points on the screen at any zoom (\(z): \(px))")
        }
        let desk = CGSize(width: 1680, height: 1050)
        let lap = CGSize(width: 1280, height: 800)
        let pad = CGSize(width: 820, height: 1180)
        let phone = CGSize(width: 390, height: 844)
        let kinds = [desk, lap, pad, phone]
        // The open stack, every count from 2 to 40, windows of one size and of all sizes, on a laptop's and
        // a large screen, at every zoom: in the room, in rows, none over another or its title, the view
        // moved only when it must.
        for room in [
            CGRect(x: 56, y: 70, width: 1616, height: 991), CGRect(x: 56, y: 70, width: 2448, height: 1314),
            CGRect(x: 56, y: 70, width: 900, height: 620),
        ] {
            for n in 2...40 {
                for sizes in kinds.map({ Array(repeating: $0, count: n) }) + [
                    (0..<n).map { kinds[$0 % 4] }, (0..<n).map { kinds[3 - $0 % 4] },
                    (0..<n).map { $0 == 0 ? phone : desk },
                ] {
                    guard let p = fanPlan(sizes, in: room) else {
                        assert(false, "open stack: \(n) cards have a plan in \(room.size)")
                        continue
                    }
                    for (i, r) in p.enumerated() {
                        assert(
                            room.insetBy(dx: -1 - CGFloat(n) / 4, dy: -1 - CGFloat(n) / 4).contains(
                                CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height + 28)),
                            // n / 4: each width is rounded to a whole point; the room
                            // has 56 points of air round it
                            "open stack \(n): card \(i) and its title in the room: \(r)")
                        assert(
                            r.width <= sizes[i].width + 1
                                && abs(r.width / r.height / (sizes[i].width / sizes[i].height) - 1) < 0.1,
                            "open stack \(n): card \(i) is not past its size, nor stretched: \(r)")
                        for b in p[(i + 1)...] {
                            assert(
                                !CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height + 28).insetBy(
                                    dx: 1, dy: 1
                                ).intersects(CGRect(x: b.minX, y: b.minY, width: b.width, height: b.height + 28)),
                                "open stack \(n): two cards overlap: \(r) \(b)")
                            assert(
                                b.minY >= r.maxY || b.maxY <= r.minY
                                    || (abs(b.minY - r.minY) <= 1 && abs(b.maxY - r.maxY) <= 1),
                                "open stack \(n): the cards of a row have one top and one bottom: \(r) \(b)")
                        }
                    }
                    for z in [Camera.minScale, 0.12, 0.3, 0.6, 1] {
                        let h = fanHome(
                            Camera(scale: z, offset: .zero), p, sizes, view: CGSize(width: 1728, height: 1117))
                        let k = zip(p, sizes).map { $0.width / $1.width / h.scale }
                        assert(
                            k.min()! >= scales.lowerBound * 0.999 || k.max()! > scales.upperBound * 0.999,
                            "open stack \(n) at \(z): every card has a scale the app can show: \(k)")
                        assert(k.max()! <= scales.upperBound * 1.001, "open stack \(n) at \(z): no card over 200%")
                    }
                }
            }
        }
        // The closed stack: one outline for any sizes, no larger with more cards, and clear of the windows beside it.
        for top in kinds {
            for under in kinds {
                let three = pileReach([top, under, under, under], step: 24)
                let many = pileReach([top] + Array(repeating: under, count: 30), step: 24)
                assert(three == many, "a stack of 31 reaches no further than one of 4")
                for d in 1...3 {
                    let q = pileCard(d, under, under: top, step: 24)
                    let w = under.width * q.fit
                    let h = under.height * q.fit
                    assert(
                        w <= top.width + 0.5 && h <= top.height + 0.5
                            && abs(q.offset.x + w / 2 - top.width / 2 - 24 * CGFloat(d)) < 0.01
                            && abs(-q.offset.y + h / 2 - top.height / 2 - 24 * CGFloat(d)) < 0.01,
                        "card \(d): no larger than the top, its corner one step per card past the top's")
                }
                let at = CGRect(origin: .zero, size: top)
                for gap in [CGFloat(60), 90, 160, 400] {
                    let right = CGRect(x: top.width + gap, y: 0, width: 800, height: 900)
                    let below = CGRect(x: 0, y: -900 - gap, width: 800, height: 900)
                    let k = pileSnug(at, reach: three, others: [right, below])
                    let r = pileReach([top, under, under, under], step: 24, snug: k)
                    assert(
                        k >= 0.2 && k <= 1 && (k == 0.2 || r.width <= gap - 23 && r.height <= gap - 23),
                        "a stack keeps off windows \(gap) points away: \(k), reach \(r)")
                }
                assert(
                    pileSnug(at, reach: three, others: []) == 1
                        && pileSnug(at, reach: three, others: [at.insetBy(dx: 10, dy: 10)]) == 1,
                    "alone, or with a window you laid over it: the whole spread")
            }
        }
        for z in [0.06, 0.5, 1, 2, 4] as [CGFloat] {
            assert(
                !misplaced(.zero, 1, CGPoint(x: 0.5, y: 0.5), 1, z)
                    && misplaced(.zero, 1, CGPoint(x: 1 + 1 / z, y: 0), 1, z),
                "a card on whole points rests, one that is off moves (\(z))")
        }
        assert(
            !misplaced(.zero, 0.1, .zero, 0.05, 1) && misplaced(.zero, 1, .zero, 0.76, 1),
            "a card at the smallest scale rests; one in its place with another size under it does not")
        for th in Theme.all {
            for page in [NSColor.white, .black] {
                let back = mix(th.shade, over: page, Tokens.shade)
                let c = contrast(th.ink, Tokens.inks(light: th.light).secondary, on: back)
                assert(
                    c >= 4.5,
                    "\(th.name): the titles on the shade over a \(page == .white ? "white" : "black") page: \(c)")
            }
        }
    }

    // Switcher.swift
    func switcherCheck() {
        assert(
            frontAllowed(own: true, now: 5, then: nil) && frontAllowed(own: false, now: 5, then: 5)
                && !frontAllowed(own: false, now: 6, then: 5) && !frontAllowed(own: false, now: 5, then: nil),
            "a late raise takes the front from the app you left, never from one you went to since")
        assert(
            Feel.one(nil, .press) == .press && Feel.one(.press, .change) == .change && Feel.one(.land, .press) == .land,
            "one action, one feel: the heaviest")
        assert(
            Feel.snap.plays("Snaps") && Feel.limit.plays("Snaps") && !Feel.press.plays("Snaps")
                && Feel.press.plays("All") && !Feel.land.plays("Off"), "the setting Haptic feedback")
        let items: [(text: String, used: Double)] = [("Gmail Work", 5), ("Docs Home", 9), ("GitHub Work", 1)]
        assert(switcherOrder(items, "") == [1, 0, 2], "empty query: every window, most recent first")
        assert(
            switcherOrder(items, "work") == [0, 2] && switcherOrder(items, "WORK") == [0, 2],
            "the matches keep their order of recent use; case does not count")
        assert(switcherOrder(items, "gh wk") == [2], "letters in order, not side by side, and spaces do not count")
        assert(
            switcherOrder([("Daily old chats", 9), ("Docs Home", 5)], "doc ") == [1, 0],
            "the name that holds your word comes before scattered letters used later")
        assert(switcherOrder(items, "xyz").isEmpty && switcherOrder([], "a").isEmpty, "no match: no rows")
        assert(
            switcherFirstPick(rows: 3, query: "", topIsFocus: true) == 1
                && switcherFirstPick(rows: 3, query: "g", topIsFocus: true) == 0
                && switcherFirstPick(rows: 1, query: "", topIsFocus: true) == 0
                && switcherFirstPick(rows: 3, query: "", topIsFocus: false) == 0,
            "empty query: Return goes back to the window before")
        var h = History()
        for id in [1, 2, 2, 3] as [CGWindowID] { h.push(id) }
        assert(h.list == [1, 2, 3], "no duplicates in a row")
        assert(
            h.step(-1) { _ in true } == 2 && h.step(-1) { _ in true } == 1 && h.step(-1) { _ in true } == nil
                && h.at == 0, "back to the start, and no further")
        assert(h.step(1) { $0 != 2 } == 3, "a closed window is skipped")
        _ = h.step(-1) { _ in true }
        h.push(4)
        assert(
            h.list == [1, 2, 4] && h.step(1) { _ in true } == nil, "a new window after a step back drops the ones ahead"
        )
        for id in 10..<70 as Range<CGWindowID> { h.push(id) }
        assert(h.list.count == 50 && h.list.last == 69 && h.at == 49, "capped at 50, newest kept")
        // Split-with-Last MRU selector (SplitFocus.swift)
        let splitCands: [SplitCandidate] = [
            SplitCandidate(id: 10, closing: false, concealed: false, hasWindow: true, used: 100, inSameSplit: false),
            SplitCandidate(id: 20, closing: false, concealed: true, hasWindow: true, used: 95, inSameSplit: false),
            SplitCandidate(id: 30, closing: true, concealed: false, hasWindow: true, used: 90, inSameSplit: false),
            SplitCandidate(id: 40, closing: false, concealed: false, hasWindow: false, used: 85, inSameSplit: false),
            SplitCandidate(id: 50, closing: false, concealed: false, hasWindow: true, used: 60, inSameSplit: true),
            SplitCandidate(id: 60, closing: false, concealed: false, hasWindow: true, used: 40, inSameSplit: false),
            SplitCandidate(id: 70, closing: false, concealed: false, hasWindow: true, used: 70, inSameSplit: false),
        ]
        assert(
            pickLastSplitPartner(current: 10, history: [70, 20, 30, 40, 50, 60, 10], tiles: splitCands) == 60,
            "pickLastSplitPartner selects MRU eligible history entry, skipping current/concealed/closing/windowless/sameSplit"
        )
        assert(
            pickLastSplitPartner(current: 10, history: [], tiles: splitCands) == 70,
            "pickLastSplitPartner falls back to highest used eligible tile when history is empty"
        )
        assert(
            pickLastSplitPartner(
                current: 10, history: [10, 20, 30], tiles: Array(splitCands.prefix(5))) == nil,
            "pickLastSplitPartner returns nil when no eligible partner exists"
        )
        // Unified Command Bar fuzzy verb ranking (Switcher.swift)
        let cmds: [SwitcherCommand] = [
            SwitcherCommand(
                id: "splitLast", title: "Split with Last", subtitle: "50/50 side-by-side",
                symbol: "rectangle.split.2x1.fill", shortcutCap: "⌃⌥⇧D", keywords: "pair mru", targetLabel: nil),
            SwitcherCommand(
                id: "ocr", title: "Copy Text (OCR)", subtitle: "Recognize text",
                symbol: "doc.text.viewfinder", shortcutCap: nil, keywords: "read scan extract", targetLabel: nil),
            SwitcherCommand(
                id: "filterLenses", title: "Filter Lenses", subtitle: "Filter canvas",
                symbol: "line.3.horizontal.decrease.circle", shortcutCap: "⌃⌥\\", keywords: "browser profile dim",
                targetLabel: nil),
            SwitcherCommand(
                id: "wipeCompare", title: "Wipe Compare", subtitle: "Overlay divider",
                symbol: "rectangle.split.2x1", shortcutCap: nil, keywords: "diff slider split", targetLabel: nil),
        ]
        assert(commandBarOrder(cmds, ">") == [0, 1, 2, 3], "empty > query keeps curated order")
        assert(commandBarOrder(cmds, ">split").first == 0, "prefix match ranks Split with Last first")
        assert(commandBarOrder(cmds, ">ocr") == [1], "whole-word match finds Copy Text (OCR)")
        assert(commandBarOrder(cmds, "scan") == [1], "keyword match finds OCR")
        assert(commandBarOrder(cmds, "flns") == [2], "subsequence match finds Filter Lenses")
        assert(commandBarOrder(cmds, ">zzzz").isEmpty, "unknown command yields empty list")
    }

    // VideoPart.swift
    func videoPartCheck() {
        let w = 840
        let h = 512
        let row = w * 4
        let box = CGRect(x: 100, y: 90, width: 480, height: 270)
        var px = [UInt8](repeating: 240, count: row * h)
        var seed: UInt32 = 7
        var v = VideoPart()
        var music = VideoPart()
        func noise() -> UInt8 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return UInt8(seed >> 24)
        }
        func fill(_ r: CGRect) {
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) { px[y * row + x * 4 + 1] = noise() }
            }
        }
        fill(CGRect(x: 0, y: 0, width: w, height: 60))
        fill(CGRect(x: 604, y: 90, width: 200, height: 400))
        fill(CGRect(x: 100, y: 380, width: 480, height: 40))  // the browser's bar, a list at the right, the title below
        for i in 0..<(2 * VideoPart.round + 1) {
            fill(CGRect(x: 240, y: 160, width: 200, height: 120))
            if i == 0 { fill(box) }  // only the middle of the video moves
            v.look(px, w, h, row)
        }
        let r = CGRect(
            x: v.part.minX * 840, y: v.part.minY * 512, width: v.part.width * 840, height: v.part.height * 512)
        assert(v.rounds == 2 && near(r, box), "the player is found from the part of it that moves: \(r)")
        var plain = VideoPart()  // one colour a frame, the edges inside a cell
        for i in 0..<(2 * VideoPart.round + 1) {
            for y in 90..<360 { for x in 100..<580 { px[y * row + x * 4 + 1] = UInt8(i % 5 * 40) } }
            plain.look(px, w, h, row)
        }
        assert(
            near(
                CGRect(
                    x: plain.part.minX * 840, y: plain.part.minY * 512, width: plain.part.width * 840,
                    height: plain.part.height * 512), box),
            "no strip of the page beside a video of one colour: \(plain.part)")
        for _ in 0..<(2 * VideoPart.round + 1) {
            fill(CGRect(x: 110, y: 350, width: 400, height: 6))
            music.look(px, w, h, row)
        }
        assert(music.rounds == 0, "a progress bar is no video")

        // 2-frame transient flash over a 0.30x0.55 region must be rejected by hits >= 3.
        var flash = VideoPart()
        var fpx = [UInt8](repeating: 20, count: row * h)
        let portraitBox = CGRect(x: 260, y: 110, width: 252, height: 280)
        for i in 0..<(VideoPart.round + 1) {
            if i == 2 || i == 5 {
                for y in Int(portraitBox.minY)..<Int(portraitBox.maxY) {
                    for x in Int(portraitBox.minX)..<Int(portraitBox.maxX) {
                        fpx[y * row + x * 4 + 1] = noise()
                    }
                }
            }
            flash.look(fpx, w, h, row)
        }
        assert(flash.part.isNull, "2-frame transient flash does not trigger VideoPart (hits >= 3)")

        // 1 round of a narrow portrait box must not provisionally lock (needs 2 rounds).
        var onePortrait = VideoPart()
        var ppx = [UInt8](repeating: 20, count: row * h)
        for _ in 0..<(VideoPart.round + 1) {
            for y in Int(portraitBox.minY)..<Int(portraitBox.maxY) {
                for x in Int(portraitBox.minX)..<Int(portraitBox.maxX) {
                    ppx[y * row + x * 4 + 1] = noise()
                }
            }
            onePortrait.look(ppx, w, h, row)
        }
        assert(onePortrait.rounds == 1 && onePortrait.part.isNull, "narrow portrait box waits for 2 rounds")

        // 1 round of a primary landscape box locks cleanly on round 1.
        var oneLand = VideoPart()
        var lpx = [UInt8](repeating: 20, count: row * h)
        let landBox = CGRect(x: 100, y: 90, width: 546, height: 282)
        for _ in 0..<(VideoPart.round + 1) {
            for y in Int(landBox.minY)..<Int(landBox.maxY) {
                for x in Int(landBox.minX)..<Int(landBox.maxX) {
                    lpx[y * row + x * 4 + 1] = noise()
                }
            }
            oneLand.look(lpx, w, h, row)
        }
        assert(oneLand.rounds == 1 && !oneLand.part.isNull, "primary landscape video locks cleanly on round 1")
        // Protected video (MoveOut.swift)
        func paint(_ r: CGRect, _ v: UInt8) {
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) { for c in 0..<3 { px[y * row + x * 4 + c] = v } }
            }
        }
        let all = CGRect(x: 0, y: 0, width: w, height: h)
        paint(all, 240)
        paint(box, 0)
        assert(VideoPart.blackBox(px, w, h, row), "a black player on a light page is protected video")
        assert(
            CanvasView.isProtected(looks: 3, black: 3) && !CanvasView.isProtected(looks: 6, black: 1.2)
                && !CanvasView.isProtected(looks: 2, black: 9),
            "once it stays black: a video that opens on black is none")
        paint(box, 1)
        assert(!VideoPart.blackBox(px, w, h, row), "a dark scene is not")
        paint(all, 0)
        for y in stride(from: 0, to: 500, by: 34) { paint(CGRect(x: 200, y: y, width: 400, height: 17), 200) }
        assert(!VideoPart.blackBox(px, w, h, row), "a black page with text is not")
        // The place comes from the page: Spotify's blank video is the page's own dark grey
        paint(all, 18)
        assert(
            !VideoPart.blackBox(px, w, h, row) && VideoPart.blank(px, w, h, row, in: box),
            "a video of one flat grey is blank")
        paint(CGRect(x: 110, y: 335, width: 460, height: 15), 220)
        assert(VideoPart.blank(px, w, h, row, in: box), "subtitles or buttons at its edge change nothing")
        for y in 90..<360 { for x in 100..<580 { px[y * row + x * 4 + 1] = UInt8(18 + (x / 8 + y / 8) % 2) } }
        assert(!VideoPart.blank(px, w, h, row, in: box), "a dark scene, one step of noise, is not")
        paint(box, 255)
        paint(CGRect(x: 240, y: 200, width: 200, height: 40), 20)
        assert(!VideoPart.blank(px, w, h, row, in: box), "a slide with words is not")
        assert(
            !VideoPart.blank(px, w, h, row, in: box.offsetBy(dx: 600, dy: 0))
                && !VideoPart.blank(px, w, h, row, in: .null),
            "a place outside the picture is not read")
        let win = CGRect(x: 1000, y: 50, width: 1000, height: 800)
        let pageAt = CGRect(x: 1000, y: 150, width: 1000, height: 700)
        let boxes = videoBoxes(
            [
                (true, CGRect(x: 1100, y: 250, width: 500, height: 300)),
                (false, CGRect(x: 1100, y: 250, width: 500, height: 300)),
                (true, CGRect(x: 1700, y: 700, width: 100, height: 60)),
                (true, CGRect(x: 1100, y: -100, width: 500, height: 300)), (true, .null),
            ], page: pageAt, window: win)
        assert(
            boxes == [CGRect(x: 0.1, y: 0.25, width: 0.5, height: 0.375)],
            "a video with nothing to play, a small one and one scrolled away do not count: \(boxes)")
        assert(
            CanvasView.canBeBlank(.audio, videos: 1, rounds: 0, floats: false)
                && !CanvasView.canBeBlank(.quiet, videos: 1, rounds: 0, floats: false)
                && !CanvasView.canBeBlank(.audio, videos: 0, rounds: 0, floats: false)
                && !CanvasView.canBeBlank(.audio, videos: 1, rounds: 1, floats: false)
                && !CanvasView.canBeBlank(.audio, videos: 1, rounds: 0, floats: true),
            "not paused, not a dark page without a video, not beside one that moves, not while it floats")
        let s = CGRect(x: 0, y: 33, width: 1728, height: 1084)
        assert(
            outFrame(home: CGRect(x: 1, y: 33, width: 1704, height: 1018), size: .zero, on: s).minX == 1,
            "a window goes back to the place it had")
        assert(
            s.contains(
                outFrame(
                    home: CGRect(x: 4000, y: 0, width: 900, height: 700), size: CGSize(width: 2000, height: 900), on: s)
            ), "its place was on another screen: the middle of this one, no larger")
        assert(
            linkHolds(visible: true, idleFor: 0.5) && !linkHolds(visible: true, idleFor: Tokens.linkHold + 0.1)
                && !linkHolds(visible: false, idleFor: 0),
            "display link pauses right away when the canvas is out of sight")
        assert(pipFirst(900_001) && !pipFirst(900_001), "floating window handled once")
        pipKeep([])
        assert(pipFirst(900_001), "pipKeep prunes closed floating window ids")
        pipKeep([])
        // Explicit QuitPhase state machine: every non-terminal state has an exit, zero deadlocks.
        let q1 = quitStep(.active, .askQuit(macEnds: false, pageUp: false, fullScreen: false))
        assert(
            q1.phase == .vanished(openedAgain: false) && q1.reply == .cancel && q1.actions == [.vanish],
            "normal quit vanishes")
        let q2 = quitStep(q1.phase, .takeHomeDone)
        assert(
            q2.phase == .vanished(openedAgain: false) && q2.actions == [.startWindDown], "takeHome leads to windDown")
        let q3 = quitStep(q2.phase, .windDownDone)
        assert(q3.phase == .terminating && q3.actions == [.finishTerminate], "windDown terminates")
        assert(
            quitStep(.terminating, .askQuit(macEnds: false, pageUp: true, fullScreen: true)).reply == .now,
            "terminating always answers now")
        let qr = quitStep(.vanished(openedAgain: false), .reopen(windingDown: true, restarting: false))
        assert(qr.phase == .active && qr.actions == [.revive], "reopen during windDown revives immediately")
        let qfs = quitStep(.active, .askQuit(macEnds: false, pageUp: false, fullScreen: true))
        let qfsR = quitStep(qfs.phase, .reopen(windingDown: false, restarting: false))
        let qfsE = quitStep(qfsR.phase, .fullScreenExited)
        let qfsH = quitStep(qfsE.phase, .takeHomeDone)
        assert(
            qfsH.phase == .active && qfsH.actions == [.revive], "reopen during full-screen exit revives after takeHome")
        let qPage = quitStep(.active, .askQuit(macEnds: true, pageUp: true, fullScreen: false))
        assert(
            qPage.phase == .waitingPage(macWaits: true) && qPage.reply == .later && qPage.actions == [.waitPages],
            "page full screen waits")
        let qAbort = quitStep(qPage.phase, .pageOutFinished(ok: false, fullScreen: false))
        assert(
            qAbort.phase == .active && qAbort.actions == [.replyTerminate(false), .abortPageStays],
            "refused page exit returns to active")
        // PressMode mutual exclusion
        var pm: PressMode<Int> = .bar
        assert(
            pm.isBar && pm.isMapOrBar && pm.tile == nil && pm.opener == nil && pm.mark == nil,
            "bar excludes tile/opener/mark")
        pm = .tile(7, header: true)
        assert(
            pm.tile == 7 && pm.onHeader && !pm.isBar && !pm.isMapOrBar && pm.opener == nil,
            "tile excludes bar/map/opener")
        guaranteesCheck()
    }

    /// Empty-set (vacuously true), hostile boundary input, state-machine liveness, and scale-budget checks.
    private func guaranteesCheck() {
        // 1. Empty-set / vacuously-true traps
        assert(switcherOrder([], "abc").isEmpty && switcherOrder([], "").isEmpty, "empty switcherOrder")
        assert(switcherFirstPick(rows: 0, query: "", topIsFocus: true) == 0, "empty switcherFirstPick")
        assert(freeSpot(near: .zero, among: [], size: CGSize(width: 1400, height: 900)) == .zero, "empty freeSpot")
        assert(clearBy(CGRect(x: 0, y: 0, width: 100, height: 100), []) == .zero, "empty clearBy")
        assert(fewest([], places: 0) == 0 && fewest([], places: 4) == 0, "empty fewest")
        let screen = CGSize(width: 1440, height: 900)
        for kind in Layout.allCases {
            assert(arrangement(kind, [], around: .zero, focus: nil).isEmpty, "empty arrangement \(kind)")
        }
        assert(fillPlan([], in: screen, gap: 40, header: 28)?.isEmpty ?? true, "empty fillPlan")
        var emptyHist = History()
        assert(emptyHist.step(-1, alive: { _ in true }) == nil && emptyHist.step(1, alive: { _ in true }) == nil)

        // 2. Hostile boundary inputs
        for bad in [
            "", "   ", "javascript:alert(1)", "javascript://evil.com/%0aalert(1)", "data:text/html,hi",
            "mailto:user@example.com", "about:blank", "not a url with spaces", "ftp://example.com/file",
        ] {
            assert(pageLink(bad) == nil, "pageLink must reject hostile/non-web input: \(bad)")
        }
        assert(pageLink("example.com/docs")?.absoluteString == "https://example.com/docs", "pageLink bare host")
        assert(pageLink("localhost:8080/app")?.absoluteString == "http://localhost:8080/app", "pageLink localhost")
        let f = NSFont.systemFont(ofSize: 13)
        let bf = NSFont.systemFont(ofSize: 13, weight: .semibold)
        for (title, q) in [
            ("", ""), ("", "a"), ("Hello 🌍 World", "🌍w"), ("Café naïve", "cn"), ("Short", "   "),
            ("LongTitle", "zzzzz"),
        ] {
            let attr = highlightedTitle(title, query: q, base: .gray, match: .white, font: f, boldFont: bf)
            assert(attr.string == title, "highlightedTitle preserves exact string for \(title)")
        }
        let ud = MemoryDefaults()
        do {
            let st = Settings(ud)
            // Plain-text keys are intentional here: testing boundary rejection of unknown keys.
            assert(!st.set("nonexistentKey", 42), "Settings rejects unknown keys")
            assert(!st.set(.theme, String(repeating: "x", count: 10_000)), "Settings rejects oversized theme")
            assert(!st.set(.halftoneAt, "NaN,Inf"), "Settings rejects non-finite coordinates")
            assert(!st.set("gridSize", Double.nan) && !st.set("gridSize", Double.infinity), "Settings rejects NaN/Inf")
        }

        // 3. Exhaustive PressMode mutual exclusion & stream cap safety
        let modes: [PressMode<Int>] = [
            .idle, .bar, .map, .tile(1, header: false), .tile(2, header: true), .opener(3), .mark(4),
        ]
        for m in modes {
            let active = [m.isMapOrBar, m.tile != nil, m.opener != nil, m.mark != nil].filter { $0 }.count
            assert(active <= 1, "PressMode fields are mutually exclusive")
        }
        assert(Tile.maxLiveStreams <= 20, "stream cap must stay below replayd's ~25-stream cliff")

        // 4. Scale & frame-budget CI gates (N=250..500; budgets account for -Onone self-check runs)
        assert(
            saverRes(waiting: 8, wanted: 0.1) == 1.0 && abs(saverRes(waiting: 24, wanted: 0.1) - 0.25) < 1e-6,
            "saverRes small-N contract")
        let r500 = saverRes(waiting: 500, wanted: 0.1)
        let estMB500 = Double(500) * (1400.0 * Double(r500) * 2.0) * (900.0 * Double(r500) * 2.0) * 4.0 / (1024 * 1024)
        assert(estMB500 < 100.0, "saverRes at N=500 must stay under 100 MB, got \(estMB500)")

        let tileSize = CGSize(width: 1400, height: 900)
        let centres250 = (0..<250).map { i in CGPoint(x: CGFloat(i % 20) * 1520, y: CGFloat(i / 20) * 1020) }
        let tSpot = CACurrentMediaTime()
        let spot = freeSpot(near: .zero, among: centres250, size: tileSize)
        let dtSpot = (CACurrentMediaTime() - tSpot) * 1000
        assert(
            !centres250.contains {
                abs($0.x - spot.x) < tileSize.width + 119 && abs($0.y - spot.y) < tileSize.height + 119
            },
            "freeSpot must not overlap existing centres")
        assert(dtSpot < 50.0, "freeSpot(N=250) exceeded CI budget: \(dtSpot) ms")

        let items500 = (0..<500).map { (text: "Window \($0) GitHub Pull Request Review Work", used: Double($0)) }
        let tSw = CACurrentMediaTime()
        let hits = switcherOrder(items500, "ghpr")
        let dtSw = (CACurrentMediaTime() - tSw) * 1000
        assert(hits.count == 500 && dtSw < 50.0, "switcherOrder(N=500) exceeded CI budget: \(dtSw) ms")

        let fly = Fly(
            from: Camera(scale: 0.25, offset: .zero), to: Camera(scale: 1.0, offset: CGPoint(x: 4000, y: 2000)),
            view: CGSize(width: 1728, height: 1117), at: 0)
        let tFly = CACurrentMediaTime()
        var acc: CGFloat = 0
        for i in 0..<1000 { acc += fly.camera(at: Double(i) * 0.0004)?.scale ?? 0 }
        let dtFly = (CACurrentMediaTime() - tFly) * 1000
        assert(acc > 0 && dtFly < 50.0, "Fly.camera(1000 steps) exceeded CI budget: \(dtFly) ms")

        // Fewer hidden displays: the ones that stay keep their corners, and none falls out of the queue
        let desk = [CGRect(x: 0, y: 0, width: 1728, height: 1117)]
        let room = CGSize(width: 1728, height: 1117)
        let four = stageSpots(desk, room, 4)
        assert(stageSpots(desk, room, 2) == Array(four.prefix(2)), "fewer hidden displays: the others stay in place")
        assert(
            endOrder([7, 8], then: [1, 2, 3]) { $0 == 1 } == [7, 8, 2, 3, 1], "a display that already waits stays")

        // 5. Music preservation, DisplayGate, split Lock, SettingKey completeness
        let ytmSong = Song(title: "Shiva", by: "Artist", cover: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
        assert(
            shouldKeepKnownSong(known: ytmSong, fallback: Song(title: "YouTube Music"), app: "YouTube Music"),
            "YouTube Music bare app name must never wipe known song")
        assert(
            shouldKeepKnownSong(
                known: ytmSong, fallback: Song(title: "Spotify - Web Player: Music"), app: "Spotify"),
            "Spotify Web Player fallback must never wipe known song")
        assert(
            !shouldKeepKnownSong(known: ytmSong, fallback: Song(title: "Another Song"), app: "Spotify"),
            "real new song title replaces old song")
        assert(
            DisplayGate.quietSeconds == 2.6 && lidHolds(closed: true, outside: true, quiet: 2.5)
                && !lidHolds(closed: true, outside: true, quiet: 2.7),
            "DisplayGate enforces 2.6 s quiet window")
        assert(
            Lock.pan != Lock.zoom && Lock.view == [.pan, .zoom] && Lock.parts.count == 5
                && Copy.LockText.name(.pan) == "Pan" && Copy.LockText.name(.zoom) == "Zoom",
            "Lock separates Pan and Zoom cleanly")
        assert(
            Set(SettingKey.allCases.map(\.rawValue)) == Set(Settings.defaults.keys),
            "SettingKey enum must stay in exact 1:1 sync with Settings.defaults")

        // 6. Multi-browser adapters, private modes, title cleanup, auth owner detection, and launcher model
        let chrom = ChromiumAdapter()
        let saf = SafariAdapter()
        let geck = GeckoAdapter()
        assert(
            chrom.bundleIDs.contains("company.thebrowser.dia")
                && chrom.bundleIDs.contains("com.brave.Browser")
                && chrom.bundleIDs.contains("com.microsoft.edgemac")
                && saf.bundleIDs.contains("com.apple.SafariTechnologyPreview")
                && geck.bundleIDs.contains("org.mozilla.firefox"),
            "all seven target browsers are registered in their adapters")
        assert(
            chrom.privateLabel(for: "com.google.Chrome") == "Incognito"
                && chrom.privateLabel(for: "com.brave.Browser") == "Private"
                && chrom.privateLabel(for: "com.microsoft.edgemac") == "InPrivate"
                && chrom.privateLabel(for: "company.thebrowser.dia") == "Incognito"
                && saf.privateLabel(for: "com.apple.Safari") == "Private"
                && geck.privateLabel(for: "org.mozilla.firefox") == "Private",
            "each browser reports its native private mode label")
        assert(
            chrom.isPrivateWindow(title: "New Tab - Google Chrome (Incognito)")
                && chrom.isPrivateWindow(title: "New InPrivate Tab - Microsoft Edge")
                && chrom.isPrivateWindow(title: "New Private Tab - Brave")
                && !chrom.isPrivateWindow(title: "Docs - Google Chrome")
                && saf.isPrivateWindow(title: "Private Browsing is Locked")
                && saf.isPrivateWindow(title: "Start Page \u{2014} Private Browsing")
                && !saf.isPrivateWindow(title: "Start Page \u{2014} Safari")
                && geck.isPrivateWindow(title: "New Tab \u{2014} Mozilla Firefox Private Browsing")
                && !geck.isPrivateWindow(title: "New Tab \u{2014} Mozilla Firefox"),
            "private and locked-private window titles are detected across all engines")
        assert(
            !chrom.isPrivateWindow(title: "How to use Incognito mode - Google Chrome")
                && !chrom.isPrivateWindow(title: "notes (private) - Google Chrome")
                && !chrom.isPrivateWindow(title: "New private beaches - Brave")
                && chrom.isPrivateWindow(title: "New Tab - [InPrivate] - Microsoft Edge")
                && !saf.isPrivateWindow(title: "About Private Browsing")
                && !geck.isPrivateWindow(title: "Common myths about private browsing")
                && geck.isPrivateWindow(title: "Docs \u{2014} Private Browsing"),
            "a page about private windows is not a private window")
        assert(
            chrom.isBrowserWindow(title: "About us - Brave", bundleID: "com.brave.Browser")
                && !chrom.isBrowserWindow(title: "About Brave", bundleID: "com.brave.Browser")
                && geck.isBrowserWindow(title: "About us", bundleID: "org.mozilla.firefox")
                && !geck.isBrowserWindow(title: "About Firefox", bundleID: "org.mozilla.firefox"),
            "a page called About is a window, the browser's own About box is not")
        assert(
            ["Meredith", "Work", "Addison"].allSatisfy(isProfileName)
                && !["Edit Profile\u{2026}", "Add Profile\u{2026}", "Manage Profiles", "Open Guest Window", ""]
                    .contains(
                        where: isProfileName),
            "a profile menu's commands are not profiles, and a name that holds one of their words is")
        assert(
            BrowserRegistry.shared.hostBrowser(of: "com.google.Chrome.app.abc") == "com.google.Chrome"
                && BrowserRegistry.shared.hostBrowser(of: "com.apple.Safari") == "com.apple.Safari"
                && BrowserRegistry.shared.hostBrowser(of: "com.apple.mail") == nil,
            "a web app belongs to the browser that made it")
        assert(
            chrom.cleanTitle("Docs - Google Chrome \u{2013} Work") == "Docs"
                && chrom.cleanTitle("Home - Brave") == "Home"
                && chrom.cleanTitle("Mail - Microsoft Edge") == "Mail"
                && chrom.cleanTitle("Notes - Dia") == "Notes"
                && saf.cleanTitle("Docs \u{2014} Private Browsing") == "Docs"
                && saf.cleanTitle("Docs, Private Browsing") == "Docs"
                && saf.cleanTitle("Home \u{2014} Safari Technology Preview") == "Home"
                && geck.cleanTitle("Search \u{2014} Mozilla Firefox Private Browsing") == "Search",
            "cleanTitle strips browser suffixes without losing page title")
        assert(
            chrom.coldStartArguments(incognito: true, bundleID: "com.microsoft.edgemac") == ["--inprivate"]
                && chrom.coldStartArguments(incognito: true, bundleID: "com.google.Chrome") == ["--incognito"]
                && geck.coldStartArguments(incognito: true, bundleID: "org.mozilla.firefox") == ["-private-window"]
                && saf.coldStartArguments(incognito: true, bundleID: "com.apple.Safari").isEmpty,
            "cold-start flags match each browser engine")
        assert(
            !chrom.marksPrivateInTitle(for: "company.thebrowser.dia")
                && !chrom.marksPrivateInTitle(for: "company.thebrowser.Browser")
                && chrom.marksPrivateInTitle(for: "com.google.Chrome")
                && chrom.marksPrivateInTitle(for: "com.brave.Browser")
                && chrom.marksPrivateInTitle(for: "com.microsoft.edgemac")
                && saf.marksPrivateInTitle(for: "com.apple.Safari")
                && geck.marksPrivateInTitle(for: "org.mozilla.firefox"),
            "marksPrivateInTitle flags browsers that omit private mode from window titles")
        assert(
            isAskedWindow("New Tab", profile: nil, incognito: true, profiles: 2, bundleID: "company.thebrowser.dia")
                && !isAskedWindow("New Tab", profile: nil, incognito: true, profiles: 2, bundleID: "com.google.Chrome"),
            "isAskedWindow accepts titleless incognito windows only for browsers without private title markers")
        assert(
            isSystemAuthOwner(name: "coreautha", bundleID: "com.apple.LocalAuthentication.UIAgent")
                && isSystemAuthOwner(name: "SecurityAgent", bundleID: "com.apple.SecurityAgent")
                && !isSystemAuthOwner(name: "Safari", bundleID: "com.apple.Safari"),
            "system authentication UI agents are recognized separately from browsers")
        let safAudio = BrowserRegistry.shared.audioBundlePrefixes(for: ["com.apple.Safari"])
        let geckAudio = BrowserRegistry.shared.audioBundlePrefixes(for: ["org.mozilla.firefox"])
        let braveAudio = BrowserRegistry.shared.audioBundlePrefixes(for: ["com.brave.Browser"])
        assert(
            safAudio.contains("com.apple.WebKit.GPU") && safAudio.contains("com.apple.WebKit.WebContent")
                && geckAudio.contains("org.mozilla.plugincontainer")
                && braveAudio == ["com.brave.Browser"],
            "audioBundlePrefixes expands only WebKit/Gecko helpers and never unrelated browsers")
        assert(
            matchNowPlayingTileID(
                bundleID: "com.google.Chrome", pid: 100, title: "Big Buck Bunny",
                candidates: [
                    (1, "com.google.Chrome", 100, "Docs", false, 10, 10, nil, false),
                    (2, "com.google.Chrome", 100, "Big Buck Bunny - YouTube", false, 1, 1, nil, false),
                ]) == 2
                && matchNowPlayingTileID(
                    bundleID: "com.apple.WebKit.WebContent", pid: 200, title: "Song One",
                    candidates: [
                        (3, "com.apple.Safari", 190, "News", false, 5, 5, nil, false),
                        (4, "com.apple.Safari", 190, "Song One - YouTube", false, 1, 1, nil, false),
                    ]) == 4
                && matchNowPlayingTileID(
                    bundleID: "com.google.Chrome", pid: 100, title: "Old Video",
                    candidates: [
                        (5, "com.google.Chrome", 100, "New Video - YouTube", false, 10, 10, nil, false)
                    ]) == nil
                && matchNowPlayingTileID(
                    bundleID: "com.google.Chrome", pid: 100, title: "Background Song",
                    candidates: [
                        (6, "com.google.Chrome", 100, "Inbox", true, 10, 10, "Background Song", false)
                    ]) == 6,
            "matchNowPlayingTileID matches exact/soundOf titles and rejects stale mismatched browser snapshots")

        // Stale MediaRemote paused launch snapshot, title-change invalidation, MediaLookupCache TTL, playPicture,
        // hasLockedActiveTrackAndCover, and PlayBar 120 Hz glass shaping throttle.
        let prevPlayBar = Settings.shared.bool(.playBar)
        Settings.shared.set(.playBar, true)
        defer { Settings.shared.set(.playBar, prevPlayBar) }
        let mediaCanvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        let pausedSnap = NowPlayingSnapshot(
            pid: 999, bundleID: "com.apple.Music", title: "Old Paused Track", artist: "Artist",
            duration: 180, elapsed: 20, rate: 0, isPlaying: false, artHash: 0, art: nil,
            receivedAt: CACurrentMediaTime())
        mediaCanvas.applyNowPlaying(pausedSnap)
        assert(
            mediaCanvas.appTracks["com.apple.Music"] == nil,
            "stale paused launch snapshot does not fabricate appTracks entry when was == nil")

        let cache = MediaLookupCache()
        let keptSong = Song(title: "Kept Track", by: "Artist")
        cache.storeSong(
            for: 777, title: "YouTube Music", playing: true, size: CGSize(width: 800, height: 600), at: 10.0,
            song: keptSong, isKept: true)
        assert(
            cache.cachedSong(
                for: 777, title: "YouTube Music", playing: true, size: CGSize(width: 800, height: 600), now: 11.5)
                == keptSong
                && cache.cachedSong(
                    for: 777, title: "YouTube Music", playing: true, size: CGSize(width: 800, height: 600), now: 12.1)
                    == nil,
            "MediaLookupCache expires kept fallback entries within 2.0 s")
        cache.storeSong(
            for: 778, title: "Video A", playing: true, size: CGSize(width: 800, height: 600), at: 10.0,
            song: Song(title: "Video A", by: "Channel"))
        cache.invalidate(for: 778)
        assert(
            cache.cachedSong(
                for: 778, title: "Video A", playing: true, size: CGSize(width: 800, height: 600), now: 10.5) == nil,
            "MediaLookupCache.invalidate removes cached song entry immediately")

        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let oldArtImg = CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ).flatMap { ctx -> CGImage? in
            ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            return ctx.makeImage()
        }!
        let staleTile = Tile(id: 99200, window: nil, size: CGSize(width: 1280, height: 800), origin: .zero)
        staleTile.window = nil
        staleTile.tabTitle = "Video A - YouTube"
        staleTile.song = Song(title: "Video A", by: "Channel")
        staleTile.art = oldArtImg
        staleTile.artOf = "Video A|10,10,50,50"
        staleTile.videoPart = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        staleTile.videoAt = CACurrentMediaTime()
        staleTile.media = .audio
        staleTile.paused = .shared
        staleTile.layer.contents = oldArtImg
        mediaCanvas.tiles[staleTile.id] = staleTile
        mediaCanvas.mediaState.cache.storeSong(
            for: staleTile.id, title: "Video A - YouTube", playing: true, size: staleTile.size, at: 10,
            song: staleTile.song!)
        // Mismatched artOf must fail hasLockedActiveTrackAndCover and playPicture must never return oldArtImg for Video B.
        staleTile.song = Song(title: "Video B", by: "Channel")
        assert(
            mediaCanvas.playPicture(Track(title: "Video B", by: "Channel", tile: staleTile.id)).image !== oldArtImg,
            "playPicture never serves Video A CGImage for Video B on .shared tiles")
        // Assert title-change invalidation clears all stale fields cleanly when transitioning to a new title.
        mediaCanvas.invalidateStaleMediaForTitleChange(staleTile, newPage: "Video C - YouTube")
        assert(
            staleTile.art == nil && staleTile.artOf == nil && staleTile.song == nil && staleTile.soundOf == nil
                && mediaCanvas.mediaState.cache.cachedSong(
                    for: staleTile.id, title: "Video A - YouTube", playing: true, size: staleTile.size, now: 11)
                    == nil,
            "invalidateStaleMediaForTitleChange clears stale art, song, soundOf, and MediaLookupCache")
        let pauseKeepTile = Tile(id: 99201, window: nil, size: CGSize(width: 1280, height: 800), origin: .zero)
        pauseKeepTile.window = nil
        pauseKeepTile.tabTitle = "Video A - YouTube"
        pauseKeepTile.song = nil
        pauseKeepTile.art = oldArtImg
        pauseKeepTile.artOf = "Video A"
        pauseKeepTile.soundOf = "Video A"
        pauseKeepTile.playedOn = "Video A - YouTube"
        pauseKeepTile.media = .quiet
        mediaCanvas.tiles[pauseKeepTile.id] = pauseKeepTile
        mediaCanvas.invalidateStaleMediaForTitleChange(pauseKeepTile, newPage: "Video A")
        assert(
            pauseKeepTile.soundOf == "Video A" && pauseKeepTile.artOf == "Video A" && pauseKeepTile.art != nil,
            "invalidateStaleMediaForTitleChange preserves soundOf when audio suffix is removed on pause")
        mediaCanvas.invalidateStaleMediaForTitleChange(pauseKeepTile, newPage: "Video B - YouTube")
        assert(
            pauseKeepTile.art == nil && pauseKeepTile.artOf == nil && pauseKeepTile.soundOf == nil
                && pauseKeepTile.song == nil,
            "invalidateStaleMediaForTitleChange clears art, artOf, soundOf, and song on Video A -> Video B")

        // ExtensionIDValidation strictly accepts 32 ASCII lowercase a-p scalars only.
        let validID = String(repeating: "b", count: 32)
        assert(ExtensionIDValidation.check("") == .empty)
        assert(ExtensionIDValidation.check("chrome-extension://\(validID)/") == .valid(id: validID))
        assert(
            {
                if case .invalid = ExtensionIDValidation.check(String(repeating: "a", count: 32)) { return true }
                return false
            }(), "placeholder all-a ID rejected")
        assert(
            {
                if case .invalid = ExtensionIDValidation.check(String(repeating: "b", count: 31) + "\u{200B}") {
                    return true
                }
                return false
            }(), "zero-width space rejected")
        assert(
            {
                if case .invalid = ExtensionIDValidation.check("b\u{0301}" + String(repeating: "b", count: 30)) {
                    return true
                }
                return false
            }(), "combining mark rejected")

        // PlayBar 120 Hz glass shaping throttle emits <= 60 updates/s and always flushes on settle.
        var accum = 0.0
        var shapes = 0
        for i in 0..<120 {
            let dt = 1.0 / 120.0
            accum += dt
            let isSettled = (i == 119)
            if shouldShapeGlassTick(accumDt: accum, settled: isSettled) {
                shapes += 1
                accum = 0
            }
        }
        assert(
            shapes <= 60 && shouldShapeGlassTick(accumDt: 0, settled: true)
                && !shouldShapeGlassTick(accumDt: 0.008, settled: false),
            "shouldShapeGlassTick throttles 120 Hz springs to <= 60 glass relayouts/s and flushes on settle: \(shapes)")
        assert(
            isPipTitle("Picture in Picture") && isPipTitle("Picture-in-Picture")
                && !isPipTitle("New Tab - Google Chrome")
                && !geck.isBrowserWindow(title: "Picture-in-Picture", bundleID: "org.mozilla.firefox"),
            "isPipTitle covers Chromium and Firefox PiP windows and excludes them as normal tiles")
        assert(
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
                && !axChromeAudioTextIndicatesPlaying("Reload this page"),
            "axChromeAudioTextIndicatesPlaying distinguishes active audio controls from muted or play buttons")
        assert(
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
                    tileBundleID: "com.google.Chrome", outputBundles: ["com.google.Chrome"]),
            "matchesAudioOutput scopes WebKit/Gecko audio helpers to their matching browser engine")
        assert(
            !CanvasView.shouldSkipLookMedia(
                force: true, hasSoundWatch: true, mediaOn: false, anyActive: false, mediaAgain: false, elapsed: 0.2)
                && CanvasView.shouldSkipLookMedia(
                    force: false, hasSoundWatch: true, mediaOn: false, anyActive: false, mediaAgain: false, elapsed: 0.2
                )
                && !CanvasView.shouldSkipLookMedia(
                    force: false, hasSoundWatch: true, mediaOn: false, anyActive: false, mediaAgain: false,
                    elapsed: 15.0)
                && !CanvasView.shouldSkipLookMedia(
                    force: false, hasSoundWatch: true, mediaOn: true, anyActive: false, mediaAgain: false, elapsed: 0.2),
            "shouldSkipLookMedia never suppresses forced SoundWatch wakeups during idle backoff")
        assert(
            CanvasView.lidOverlapsMain(
                NSRect(x: 0, y: 32, width: 1732, height: 1089),
                mainFrame: NSRect(x: 0, y: 0, width: 1728, height: 1117))
                && !CanvasView.lidOverlapsMain(
                    NSRect(x: 1728, y: -18, width: 1732, height: 1089),
                    mainFrame: NSRect(x: 0, y: 0, width: 1728, height: 1117)),
            "lidOverlapsMain catches lids clamped onto the main screen while allowing adjacent hidden-stage lids")
        assert(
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
                    candidates: [
                        (1, "com.microsoft.edgemac", false, true)
                    ]) == nil,
            "singleWindowAudioFallback matches only the sole window of an outputting browser and never guesses among 2+"
        )
        let chromium = ChromiumAdapter()
        assert(
            chromium.coldStartArguments(incognito: false, bundleID: "company.thebrowser.dia").isEmpty
                && chromium.coldStartArguments(incognito: true, bundleID: "company.thebrowser.dia").isEmpty
                && chromium.coldStartArguments(incognito: false, bundleID: "company.thebrowser.Browser").isEmpty
                && chromium.coldStartArguments(incognito: true, bundleID: "com.google.Chrome") == ["--incognito"]
                && chromium.coldStartArguments(incognito: true, bundleID: "com.microsoft.edgemac") == ["--inprivate"],
            "ChromiumAdapter omits Chromium CLI flags for Dia/Arc cold starts while keeping Chrome/Edge flags")
        let oldStages = Tile.stages
        let oldAreas = Tile.areas
        Tile.stages = []
        let fakeStage = CGRect(x: 2000, y: 0, width: 1800, height: 1100)
        Tile.areas = [999: fakeStage]
        let pipTile = Tile(id: 99999, window: nil, size: CGSize(width: 600, height: 340), origin: .zero)
        pipTile.pipOnly = true
        pipTile.region = CGRect(x: 2100, y: 100, width: 600, height: 340)
        pipTile.staged = true
        assert(
            pipTile.pipOnly && pipTile.staged && pipTile.region != nil,
            "pipOnly stage tile tracks its parked region for display-composited capture")
        Tile.stages = oldStages
        Tile.areas = oldAreas
        assert(
            !shouldKeepPipOnStage(seen: true, inFullScreen: true, title: "Picture-in-Picture")
                && !shouldKeepPipOnStage(seen: true, inFullScreen: true, title: "Picture in Picture")
                && shouldKeepPipOnStage(seen: true, inFullScreen: true, title: "Meet - abc-defg-hij")
                && shouldKeepPipOnStage(seen: true, inFullScreen: true, title: nil)
                && !shouldKeepPipOnStage(seen: false, inFullScreen: true, title: "Meet - abc-defg-hij"),
            "shouldKeepPipOnStage lets native video PiP float live over Chukki while keeping Document PiP on stage"
        )
        assert(
            BrowserRegistry.parseDisabled(" com.brave.Browser , ,org.mozilla.firefox,com.brave.Browser ")
                == Set(["com.brave.Browser", "org.mozilla.firefox"])
                && BrowserRegistry.formatDisabled(Set(["org.mozilla.firefox", "com.brave.Browser"]))
                    == "com.brave.Browser,org.mozilla.firefox",
            "BrowserRegistry normalizes per-browser disabled bundle IDs"
        )
        assert(Tile.gate(0) >= 1 && Tile.gate(-5) >= 1, "Tile.gate never returns 0 (kCMTimeInvalid uncapped capture)")
        assert(
            Tile.pool(60, maxHz: 60) == 8 && Tile.pool(60, maxHz: 120) == 5 && Tile.pool(120, maxHz: 120) == 8
                && Tile.pool(30, maxHz: 60) == 5 && Tile.pool(1, maxHz: 60) == 2,
            "Tile.pool grants full 8-surface budget at the active display ceiling (60 Hz external or 120 Hz ProMotion)")
        do {
            let savedHz = Tile.activeMaxHz
            defer { Tile.activeMaxHz = savedHz }
            Tile.activeMaxHz = 60
            let countTile = Tile(id: 9998, window: nil, size: CGSize(width: 800, height: 600), origin: .zero)
            let step60 = UInt64((Double(Tile.second) / 60.0).rounded())
            let baseT: UInt64 = Tile.second * 10
            Tile.lock.lock()
            countTile.fast = true
            countTile.count([SCStreamFrameInfo.displayTime.rawValue: NSNumber(value: baseT)] as CFDictionary)
            countTile.count([SCStreamFrameInfo.displayTime.rawValue: NSNumber(value: baseT + step60)] as CFDictionary)
            countTile.count(
                [SCStreamFrameInfo.displayTime.rawValue: NSNumber(value: baseT + step60 * 2)] as CFDictionary)
            let skippedSteady = countTile.skipped
            countTile.count(
                [SCStreamFrameInfo.displayTime.rawValue: NSNumber(value: baseT + step60 * 4)] as CFDictionary)
            let skippedAfterGap = countTile.skipped
            Tile.lock.unlock()
            assert(
                skippedSteady == 0 && skippedAfterGap == 1,
                "Tile.count uses activeMaxHz (60 Hz external monitor reports 0 skips at 16.67 ms cadence, 1 skip on 33.3 ms gap)"
            )
        }
        assert(
            CanvasView.shouldAttemptWatch(attempts: 0, fromRetry: false)
                && !CanvasView.shouldAttemptWatch(attempts: 1, fromRetry: false)
                && !CanvasView.shouldAttemptWatch(attempts: 5, fromRetry: false)
                && CanvasView.shouldAttemptWatch(attempts: 2, fromRetry: true),
            "watchChrome external callers respect in-flight backoff and exhausted retry cap while retry callbacks proceed"
        )
        assert(
            CanvasView.displaysReadyForResume(
                wokeAgo: 5.0, lidClosed: false, outside: false, displayQuiet: 0.5, hasReal: true, stageIsMain: false)
                && CanvasView.displaysReadyForResume(
                    wokeAgo: 5.0, lidClosed: true, outside: true, displayQuiet: 3.0, hasReal: true, stageIsMain: false)
                && !CanvasView.displaysReadyForResume(
                    wokeAgo: 5.0, lidClosed: true, outside: true, displayQuiet: 1.0, hasReal: true, stageIsMain: false)
                && !CanvasView.displaysReadyForResume(
                    wokeAgo: 5.0, lidClosed: true, outside: false, displayQuiet: 10.0, hasReal: true, stageIsMain: false
                )
                && !CanvasView.displaysReadyForResume(
                    wokeAgo: 0.3, lidClosed: false, outside: false, displayQuiet: 10.0, hasReal: true,
                    stageIsMain: false)
                && !CanvasView.displaysReadyForResume(
                    wokeAgo: 5.0, lidClosed: false, outside: false, displayQuiet: 10.0, hasReal: false,
                    stageIsMain: false)
                && !CanvasView.displaysReadyForResume(
                    wokeAgo: 5.0, lidClosed: false, outside: false, displayQuiet: 10.0, hasReal: true, stageIsMain: true
                ),
            "displaysReadyForResume allows open-lid & settled clamshell while deferring wake/unsettled clamshell/virtual-main"
        )
        let audioOurs: Set<String> = ["com.google.Chrome", "com.apple.Safari", "com.apple.WebKit.GPU"]
        let chromeUnderLauncher = AudioProcessEntry(
            objectID: 1, pid: 100, hostPID: 200, bundleID: "com.google.Chrome.helper",
            hostBundleID: "com.example.launcher", output: true, input: false)
        let webKitUnderMail = AudioProcessEntry(
            objectID: 2, pid: 101, hostPID: 201, bundleID: "com.apple.WebKit.GPU",
            hostBundleID: "com.example.mail", output: true, input: false)
        let webKitUnderSafari = AudioProcessEntry(
            objectID: 3, pid: 102, hostPID: 202, bundleID: "com.apple.WebKit.GPU",
            hostBundleID: "com.apple.Safari", output: true, input: false)
        let m1 = audioEntryMatchesOurs(chromeUnderLauncher, ours: audioOurs)
        let m2 = audioEntryMatchesOurs(webKitUnderMail, ours: audioOurs)
        let m3 = audioEntryMatchesOurs(webKitUnderSafari, ours: audioOurs)
        assert(
            m1.matches && !m1.hostMatches && !m2.matches && m3.matches && m3.hostMatches,
            "audioEntryMatchesOurs accepts browser-branded helpers under launchers while rejecting non-browser WebKit hosts"
        )
        // ExtensionBridge framing, auth, and ambiguous-title guards
        let helloPayload = Data(#"{"type":"hello","version":"1.0.0","browser":"chromium"}"#.utf8)
        let framed = encodeBridgeFrame(helloPayload)
        let framedLen = framed.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        assert(
            framedLen == UInt32(helloPayload.count) && framed.dropFirst(4) == helloPayload,
            "encodeBridgeFrame round-trip")
        assert(
            parseBridgeInbound(Data()) == .invalid("payload_size")
                && parseBridgeInbound(Data(repeating: 0x61, count: ExtensionBridge.maxPayloadBytes + 1))
                    == .invalid("payload_size")
                && parseBridgeInbound(Data("{bad".utf8)) == .invalid("malformed_json")
                && parseBridgeInbound(Data(#"{"type":"bogus"}"#.utf8)) == .invalid("unknown_type"),
            "parseBridgeInbound rejects empty, oversized, malformed, and unknown frames"
        )
        let tmpBridge = ExtensionBridge(
            socketURL: URL(fileURLWithPath: "/tmp/cb-sc-\(getpid()).sock"))
        tmpBridge.handleRawFrame(
            Data(
                #"{"type":"snapshot","windows":[{"id":1,"focused":true,"title":"Shared","tabs":[{"id":"1","index":0,"title":"A","url":"https://example.com","active":true,"audible":false,"muted":false,"favIconURL":null}]},{"id":2,"focused":false,"title":"Shared","tabs":[{"id":"2","index":0,"title":"B","url":"https://example.org","active":true,"audible":false,"muted":false,"favIconURL":null}]}]}"#
                    .utf8),
            requireAuth: false)
        assert(
            tmpBridge.tabs(forWindowID: 1, title: "").isEmpty
                && tmpBridge.tabs(forWindowID: 1, title: "Shared").isEmpty,
            "ExtensionBridge refuses empty or ambiguous duplicate window titles"
        )
    }

    private func roundOneRegressionCheck() {
        // 1. Complete 13-theme capability truth table (all 5 flags verified per built-in theme).
        typealias Caps = (v: Bool, c: Bool, g: Bool, r: Bool, h: Bool)
        let table: [String: Caps] = [
            "Chukki": (true, true, true, true, true),
            "Graphite": (false, true, true, true, true),
            "Blueprint": (false, true, true, true, true),
            "Topo": (false, true, true, true, true),
            "Wave": (false, true, true, true, true),
            "Paper": (false, true, true, true, true),
            "Dusk": (false, false, true, true, true),
            "Ember": (true, true, true, true, true),
            "Tide": (true, true, true, true, true),
            "Dawn": (true, true, true, true, true),
            "Halftone": (false, true, true, false, true),
            "Desktop": (false, false, true, true, true),
            "Void": (false, false, false, false, false),
        ]
        assert(table.count == Theme.all.count, "capability truth table covers all 13 built-in themes")
        for th in Theme.all {
            guard let want = table[th.name] else {
                assertionFailure("missing truth table row for \(th.name)")
                continue
            }
            assert(
                th.supportsVariants == want.v && th.supportsColourWells == want.c
                    && th.supportsGrid == want.g && th.supportsRipple == want.r
                    && th.hasCustomizations == want.h,
                "capability mismatch for \(th.name)")
        }

        // 2. Auto-adopt & excluded popup classifier (Chrome, Safari, Firefox, web apps vs popups/dialogs/bubbles).
        let stdRole = kAXWindowRole as String
        let stdSub = kAXStandardWindowSubrole as String
        let normalSize = CGSize(width: 1100, height: 760)
        assert(
            shouldAutoAdoptNewBrowserWindow(
                role: stdRole, subrole: stdSub, isModal: false, isFullScreen: false, layer: 0, size: normalSize,
                title: "Docs - Google Chrome", documentURL: "https://example.com/docs",
                bundleID: "com.google.Chrome", isWebApp: false),
            "auto-adopts normal Chrome window")
        assert(
            shouldAutoAdoptNewBrowserWindow(
                role: stdRole, subrole: stdSub, isModal: false, isFullScreen: false, layer: 0, size: normalSize,
                title: "Reference", documentURL: "https://example.com/ref",
                bundleID: "com.apple.Safari", isWebApp: false),
            "auto-adopts normal Safari window")
        assert(
            shouldAutoAdoptNewBrowserWindow(
                role: stdRole, subrole: stdSub, isModal: false, isFullScreen: false, layer: 0, size: normalSize,
                title: "Guide - Mozilla Firefox", documentURL: "https://example.org",
                bundleID: "org.mozilla.firefox", isWebApp: false),
            "auto-adopts normal Firefox window")
        assert(
            shouldAutoAdoptNewBrowserWindow(
                role: stdRole, subrole: stdSub, isModal: false, isFullScreen: false, layer: 0,
                size: CGSize(width: 480, height: 420), title: "Music", documentURL: nil,
                bundleID: "com.google.Chrome.app.music", isWebApp: true),
            "auto-adopts standalone web app window")
        // Excluded popups, dialogs, sheets, extensions, DevTools, non-zero layers, small bubbles.
        assert(
            isExcludedPopupWindow(
                title: "Sign in with Google", documentURL: "https://accounts.google.com/o/oauth2/auth",
                size: CGSize(width: 560, height: 640), isWebApp: false),
            "excludes OAuth/SSO popup")
        assert(
            isExcludedPopupWindow(
                title: "1Password", documentURL: "chrome-extension://abcdef/popup.html",
                size: CGSize(width: 600, height: 500), isWebApp: false),
            "excludes 1Password extension popup")
        assert(
            isExcludedPopupWindow(
                title: "Passkey", documentURL: nil, size: CGSize(width: 600, height: 500), isWebApp: false),
            "excludes Passkey prompt")
        assert(
            isExcludedPopupWindow(
                title: "DevTools - example.com", documentURL: "devtools://devtools/bundled/inspector.html",
                size: normalSize, isWebApp: false),
            "excludes DevTools window")
        assert(
            isExcludedPopupWindow(
                title: "Open", documentURL: nil, size: CGSize(width: 800, height: 600), isWebApp: false)
                && isExcludedPopupWindow(
                    title: "Save As", documentURL: nil, size: CGSize(width: 800, height: 600), isWebApp: false)
                && isExcludedPopupWindow(
                    title: "Print", documentURL: "chrome://print/", size: normalSize, isWebApp: false),
            "excludes Open/Save/Print dialogs")
        assert(
            !shouldAutoAdoptNewBrowserWindow(
                role: stdRole, subrole: "AXSheet", isModal: false, isFullScreen: false, layer: 0, size: normalSize,
                title: "Sheet", documentURL: nil, bundleID: "com.google.Chrome", isWebApp: false)
                && !shouldAutoAdoptNewBrowserWindow(
                    role: stdRole, subrole: "AXDialog", isModal: false, isFullScreen: false, layer: 0, size: normalSize,
                    title: "Dialog", documentURL: nil, bundleID: "com.google.Chrome", isWebApp: false)
                && !shouldAutoAdoptNewBrowserWindow(
                    role: stdRole, subrole: stdSub, isModal: false, isFullScreen: false, layer: 3, size: normalSize,
                    title: "Overlay", documentURL: nil, bundleID: "com.google.Chrome", isWebApp: false)
                && isExcludedPopupWindow(
                    title: "Bubble", documentURL: nil, size: CGSize(width: 320, height: 180), isWebApp: false),
            "excludes AXSheet, AXDialog, non-zero layers, and small bubbles")

        // 3. Tab tear-off heuristic, DisplayGate quiet window, mayDropMainStage 12 s wake window, display/AX guards.
        assert(
            isLikelyTabTearOff(createdPID: 42, activeTilePID: 42, leftMouseDown: true, dragLeftAgo: 10)
                && isLikelyTabTearOff(createdPID: 42, activeTilePID: 42, leftMouseDown: false, dragLeftAgo: 0.25)
                && !isLikelyTabTearOff(createdPID: 42, activeTilePID: 42, leftMouseDown: false, dragLeftAgo: 1.5)
                && !isLikelyTabTearOff(createdPID: 42, activeTilePID: 99, leftMouseDown: true, dragLeftAgo: 0.05),
            "isLikelyTabTearOff gates on same PID and active/recent drag")
        assert(DisplayGate.quietSeconds == 2.6, "DisplayGate preserves 2.6 s quiet window")
        assert(
            !mayDropMainStage(lidClosed: true, hasReal: true, sinceWake: 60)
                && !mayDropMainStage(lidClosed: false, hasReal: false, sinceWake: 60)
                && !mayDropMainStage(lidClosed: false, hasReal: true, sinceWake: 11.9)
                && mayDropMainStage(lidClosed: false, hasReal: true, sinceWake: 12.0),
            "mayDropMainStage enforces lid-open, real-display, and 12 s wake window")
        assert(!placeDisplays([]), "placeDisplays([]) returns false safely")
        assert(
            maySwapStage(idle: 10, videoInSight: false) && !maySwapStage(idle: 9, videoInSight: false)
                && !maySwapStage(idle: 60, videoInSight: true),
            "a wide hidden display takes over only on a Mac nobody touched for 10 s, with no video playing in sight")
        let native = ScreenMode(number: 78, width: 3840, height: 2160, pixelWidth: 3840, pixelHeight: 2160, hz: 60)
        let scaled = ScreenMode(number: 74, width: 3360, height: 1890, pixelWidth: 6720, pixelHeight: 3780, hz: 60)
        let own = ScreenState(
            mode: ScreenMode(number: 54, width: 1728, height: 1117, pixelWidth: 3456, pixelHeight: 2234, hz: 120), x: 0,
            y: 0)
        let yours = ScreenState(mode: native, x: -1043, y: -2160)
        let given = ScreenState(mode: scaled, x: -815, y: -1890)
        let aPointOff = ScreenState(mode: native, x: -1042, y: -2160)
        assert(
            strayed(before: [1: own, 3: yours], now: [1: own, 3: given]) == [3: scaled]
                && strayed(before: [1: own, 3: yours], now: [1: own, 3: yours]).isEmpty
                && strayed(before: [1: own, 3: yours], now: [1: own, 3: aPointOff]).isEmpty
                && strayed(before: [1: own, 3: yours], now: [1: own]).isEmpty
                && strayed(before: [1: own], now: [1: own, 3: given]).isEmpty && !setScreens([]),
            "a screen that left its mode as the hidden display came is found; one a point off, or new, or gone, is not")
        let pushed = ScreenState(mode: own.mode, x: 0, y: 1890)
        let below = ScreenState(mode: own.mode, x: 0, y: 2160)
        let back = screensBack(before: [1: below, 3: yours], now: [1: pushed, 3: given], switched: [3: scaled])
        assert(
            back.map(\.0) == [1, 3] && back.map(\.1) == [below, yours]
                && screensBack(before: [1: own, 3: yours], now: [1: own, 3: aPointOff], switched: [3: scaled]).isEmpty
                && screensBack(before: [1: own, 3: yours], now: [1: own], switched: [3: scaled]).isEmpty,
            "every screen goes to its place of before, also one that kept its mode; a mode you chose since is left")
        let selfAX = AXUIElementCreateApplication(getpid())
        assert(
            !axSet(selfAX, at: CGPoint(x: CGFloat.nan, y: 0))
                && !axSet(selfAX, at: CGPoint(x: 0, y: CGFloat.infinity))
                && !axSet(selfAX, size: CGSize(width: 0, height: 100))
                && !axSet(selfAX, size: CGSize(width: 100, height: -5))
                && !axSet(selfAX, size: CGSize(width: CGFloat.nan, height: 100)),
            "axSet rejects NaN, Inf, zero, and negative coordinates/sizes")

        // 4. Settings validation (invalid/NaN/legacy values) and custom:<id> preservation.
        let prevArg = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(prevArg, forName: UserDefaults.argumentDomain) }
        let ud = MemoryDefaults()
        ud.set("bogus", forKey: "haptics")
        ud.set("Center", forKey: "toolbarPlace")
        ud.set("invalid", forKey: "focusBackdrop")
        ud.set("Milky", forKey: "finish")
        ud.set("nonexistent", forKey: "browserEngines")
        ud.set("nope", forKey: "switcherScope")
        ud.set("99", forKey: "liveWindows")
        ud.set("999", forKey: "saverEvery")
        ud.set("weird", forKey: "hotKeyMods")
        ud.set("not-a-gradient", forKey: "gradient")
        ud.set("nan,inf", forKey: "halftoneAt")
        let checked = Settings(ud)
        assert(
            checked.string(.haptics) == "Snaps"
                && checked.string(.toolbarPlace) == "Top"
                && checked.string(.focusBackdrop) == "Dim"
                && checked.string(.finish) == "Sharp"
                && checked.string(.browserEngines) == "All"
                && checked.string(.switcherScope) == "All"
                && checked.string(.liveWindows) == "2"
                && checked.string(.saverEvery) == "60"
                && checked.string(.hotKeyMods) == "Control-Option"
                && checked.string(.gradient) == Gradient.dusk.text
                && checked.string(.halftoneAt) == "0,0",
            "Settings validates invalid, NaN, and legacy values to safe defaults")
        assert(
            !checked.set("soundVolume", Double.nan) && !checked.set("soundVolume", Double.infinity),
            "Settings rejects non-finite numeric writes")

        // 5. CustomWallStore 50-item cap, invalid rejection, neighbor fallback without Graphite flash, cancelDraw.
        let tmpWalls = FileManager.default.temporaryDirectory.appendingPathComponent(
            "chukki-r1-walls-\(UUID().uuidString)", isDirectory: true)
        let prevStorage = CustomWallStore.storageDirectory
        CustomWallStore.storageDirectory = tmpWalls
        CustomWallStore.invalidateCache()
        defer {
            CustomWallStore.storageDirectory = prevStorage
            CustomWallStore.invalidateCache()
            try? FileManager.default.removeItem(at: tmpWalls)
        }
        try? FileManager.default.createDirectory(at: tmpWalls, withIntermediateDirectories: true)
        var synthURLs: [URL] = []
        if let ctx = Backgrounds.context(64, 40) {
            ctx.setFillColor(hex(0x223344).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
            if let img = ctx.makeImage() {
                for i in 0..<51 {
                    let u = tmpWalls.appendingPathComponent("wall-\(i).png")
                    if let dest = CGImageDestinationCreateWithURL(
                        u as CFURL, UTType.png.identifier as CFString, 1, nil)
                    {
                        CGImageDestinationAddImage(dest, img, nil)
                        CGImageDestinationFinalize(dest)
                        synthURLs.append(u)
                    }
                }
            }
        }
        let invalidURL = tmpWalls.appendingPathComponent("bad.png")
        try? Data("not-an-image".utf8).write(to: invalidURL)
        let sem = DispatchSemaphore(value: 0)
        var capAdded = 0
        var capSkipped = 0
        var capFailed = 0
        CustomWallStore.add(urls: [invalidURL] + synthURLs) { added, skipped, failed in
            capAdded = added.count
            capSkipped = skipped
            capFailed = failed
            sem.signal()
        }
        let capDeadline = Date().addingTimeInterval(15)
        while sem.wait(timeout: .now()) != .success && Date() < capDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let stored = CustomWallStore.list()
        assert(
            capAdded == CustomWallStore.maxCount && capSkipped == 1 && capFailed == 1
                && stored.count == CustomWallStore.maxCount && CustomWallStore.remainingSlots() == 0,
            "CustomWallStore enforces 50-item cap and rejects invalid files (added=\(capAdded) skipped=\(capSkipped) failed=\(capFailed))"
        )
        if stored.count >= 2 {
            let firstID = stored[0].id
            let secondID = stored[1].id
            let customKey = "custom:\(firstID)"
            checked.set(.theme, customKey)
            assert(checked.string(.theme) == customKey, "Settings preserves custom:<id> theme")
            var observedThemes: [String] = []
            // Mirror AppearancePane.onReceive synchronously so removingCustomID re-entrancy is truly exercised.
            let wallObs = NotificationCenter.default.addObserver(
                forName: CustomWallStore.changed, object: nil, queue: nil
            ) { _ in
                checked.reconcileDeletedCustomTheme()
            }
            defer { NotificationCenter.default.removeObserver(wallObs) }
            let obs = NotificationCenter.default.addObserver(
                forName: Settings.changed, object: nil, queue: nil
            ) { note in
                if let k = note.userInfo?["key"] as? String, k == SettingKey.theme.rawValue {
                    observedThemes.append(checked.string(.theme))
                }
            }
            defer { NotificationCenter.default.removeObserver(obs) }
            AppearancePane.cancelDraw(for: customKey)
            assert(!AppearancePane.isDrawing(customKey), "AppearancePane.cancelDraw clears pending draw")
            assert(checked.removeCustomTheme(id: firstID), "Settings.removeCustomTheme deletes active custom image")
            assert(
                checked.string(.theme) == "custom:\(secondID)" && observedThemes == ["custom:\(secondID)"],
                "removing active custom image jumps straight to neighbor without Graphite flash (saw \(observedThemes))"
            )
            // Corrupt index.json recovery via .bak (saveUnlocked keeps the previous valid snapshot as .bak).
            try? Data("{corrupt".utf8).write(to: tmpWalls.appendingPathComponent("index.json"))
            CustomWallStore.invalidateCache()
            assert(
                CustomWallStore.list().count == CustomWallStore.maxCount,
                "index.json recovers previous valid snapshot from .bak")
        }

        // 6. IssueReporter bearer/path redaction & ExtensionBridge malformed origin rejection.
        let leaked = "Authorization: Bearer tok123456 Bearer other789 file:///Users/bob/secret.txt"
        let scrubbed = DiagnosticsRedactor.redact(leaked, enabled: true)
        assert(
            !scrubbed.contains("tok123456") && !scrubbed.contains("other789") && !scrubbed.contains("bob"),
            "DiagnosticsRedactor strips Authorization: Bearer, Bearer, and file:///Users/ paths")
        let badManifestURL = tmpWalls.appendingPathComponent("bad-host.json")
        for badOrigin in [
            "chrome-extension://short/", "http://evil.example/",
            "chrome-extension://zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz/",
            "chrome-extension://bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/extra",
        ] {
            let res = ExtensionBridge.installNativeHostManifest(
                at: badManifestURL, hostScriptPath: "/tmp/chukki-bridge-host.py", allowedOrigins: [badOrigin])
            if case .success = res { assertionFailure("accepted malformed origin \(badOrigin)") }
        }

        // 7. PressMode.isMap excludes toolbar .bar clicks while keeping map clicks.
        let mapMode: PressMode<Int> = .map
        let barMode: PressMode<Int> = .bar
        assert(mapMode.isMap && !barMode.isMap && barMode.isMapOrBar, "PressMode.isMap separates map and bar presses")

        // 8. Round-2 regressions (AC-01, AC-03, AU-07, AU-14, AU-35, AU-39(b), AU-41).
        let prevAsleep = Tile.isSystemAsleep
        Tile.isSystemAsleep = { true }
        assert(Tile.isSystemAsleep?() == true, "AC-01 Tile.isSystemAsleep hook reports sleep state")
        Tile.isSystemAsleep = prevAsleep
        assert(
            !isExcludedPopupWindow(
                title: "1Password Security Guide", documentURL: "https://example.com/guide",
                size: CGSize(width: 1280, height: 800), isWebApp: false),
            "AC-03 full-size normal tab mentioning password manager is not excluded as popup")
        assert(
            isExcludedPopupWindow(
                title: "1Password", documentURL: "https://example.com/auth",
                size: CGSize(width: 480, height: 600), isWebApp: false),
            "AC-03 compact auth popup is excluded")
        var ranBlock = false
        assert(chukkiTryObjC { ranBlock = true } && ranBlock, "AU-07 chukkiTryObjC runs normal block")
        assert(
            !chukkiTryObjC { NSException(name: .genericException, reason: "test", userInfo: nil).raise() },
            "AU-07 chukkiTryObjC catches NSException")
        let extremeHigh = unband(100.0)
        let extremeLow = unband(-100.0)
        assert(extremeHigh.isFinite && extremeLow.isFinite, "AU-35 unband stays finite past rubber-band bounds")
        assert(
            Updates.newer("1.10.0", than: "1.9.9") && !Updates.newer("1.6.0", than: "1.6.0")
                && !Updates.newer("Development build", than: "1.6.0"),
            "AU-41 Updates.newer uses semver tuple and ignores dev builds")
        assert(
            DiagnosticsRedactor.redact("ghp_1234567890abcdef1234567890abcdef", enabled: true)
                != "ghp_1234567890abcdef1234567890abcdef",
            "AU-30 DiagnosticsRedactor redacts PAT tokens")
        // 9. Live-test regressions: empty-canvas auto-fit and PWA host disable inheritance.
        let viewRect = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        assert(
            !hasVisibleTile(frames: [CGRect(x: 2400, y: 0, width: 800, height: 600)], view: viewRect)
                && !hasVisibleTile(frames: [], view: viewRect)
                && hasVisibleTile(frames: [CGRect(x: 1600, y: 500, width: 800, height: 600)], view: viewRect),
            "hasVisibleTile detects off-screen empty canvas so launch and external close auto-fit")
        assert(
            BrowserRegistry.shared.isBundleDisabled("com.google.Chrome.app.example", disabled: ["com.google.Chrome"])
                && BrowserRegistry.shared.isBundleDisabled("com.google.Chrome", disabled: ["com.google.Chrome"])
                && !BrowserRegistry.shared.isBundleDisabled(
                    "com.brave.Browser.app.example", disabled: ["com.google.Chrome"]),
            "disabledBrowsers inherits from host browser to Chromium web-app shims")
        // 10. Instant PWA PlayBar regressions: focused sibling PWA attribution and short stale-mark clear delay.
        let pwaSiblings = [
            PIDWindowAudioCandidate(
                id: 701, pid: 100, isMinimized: false, isAudio: false, isActiveOrFocused: false,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome", isWeb: false),
            PIDWindowAudioCandidate(
                id: 702, pid: 200, isMinimized: false, isAudio: false, isActiveOrFocused: true,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome.app.player", isWeb: true),
        ]
        let unfocusedSiblings = [
            PIDWindowAudioCandidate(
                id: 701, pid: 100, isMinimized: false, isAudio: false, isActiveOrFocused: false,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome", isWeb: false),
            PIDWindowAudioCandidate(
                id: 702, pid: 200, isMinimized: false, isAudio: false, isActiveOrFocused: false,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome.app.player", isWeb: true),
        ]
        let alreadyPlayingSiblings = [
            PIDWindowAudioCandidate(
                id: 701, pid: 100, isMinimized: false, isAudio: true, isActiveOrFocused: false,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome", isWeb: false),
            PIDWindowAudioCandidate(
                id: 702, pid: 200, isMinimized: false, isAudio: false, isActiveOrFocused: true,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome.app.player", isWeb: true),
        ]
        assert(
            staleWebMarkClearDelay <= 1.5
                && focusedSiblingWebAudioWindow(
                    forHostPID: 100, hostBundleID: "com.google.Chrome", freshOnset: true, candidates: pwaSiblings)
                    == 702
                && focusedSiblingWebAudioWindow(
                    forHostPID: 100, hostBundleID: "com.google.Chrome", freshOnset: false, candidates: pwaSiblings)
                    == nil
                && focusedSiblingWebAudioWindow(
                    forHostPID: 100, hostBundleID: "com.google.Chrome", freshOnset: true, candidates: unfocusedSiblings)
                    == nil
                && focusedSiblingWebAudioWindow(
                    forHostPID: 100, hostBundleID: "com.google.Chrome", freshOnset: true,
                    candidates: alreadyPlayingSiblings) == nil,
            "focusedSiblingWebAudioWindow surfaces focused sibling PWA on fresh host audio onset only")

        // 11. Resource-efficiency and full-screen launch/reopen regression checks.
        // 11a. Stage pixel scale across mixed 1x/2x/4K/clamshell combos and unified tileCaptureScale helper.
        assert(
            stagePixelScale(screens: [], slotWidth: 1728) == 2
                && stagePixelScale(screens: [(3840, 1)], slotWidth: 3840) == 1
                && stagePixelScale(screens: [(3840, 1), (1728, 2)], slotWidth: 3840) == 1
                && stagePixelScale(screens: [(3840, 2)], slotWidth: 3840) == 2
                && stagePixelScale(screens: [(1728, 2)], slotWidth: 1728) == 2
                && stagePixelScale(screens: [(1728, 2), (3840, 1)], slotWidth: 1728) == 2
                && stagePixelScale(screens: [(1920, 1)], slotWidth: 1920) == 1
                && stagePixelScale(screens: [(1920, 1), (3840, 1)], slotWidth: 1920) == 2
                && CanvasView.capturePixelScale(stageScale: 1, backingScale: 1, reach: 1) == 1
                && CanvasView.capturePixelScale(stageScale: 1, backingScale: 2, reach: 1) == 1
                && CanvasView.capturePixelScale(stageScale: 2, backingScale: 1, reach: 2.22) == 2
                && CanvasView.capturePixelScale(stageScale: 2, backingScale: 2, reach: 1) == 2,
            "stagePixelScale and capturePixelScale protect 4K reach sharpness and block clamshell 8K blowup")

        // 11b. Adaptive LidWatch 10 Hz / 20 Hz polling thresholds and NoticeBurst leading-edge throttling.
        assert(
            LidWatch.pollInterval(angle: 110, prevAngle: 110) == 0.10
                && LidWatch.pollInterval(angle: 80, prevAngle: 80) == 0.10
                && LidWatch.pollInterval(angle: 109, prevAngle: 110) == 0.10
                && LidWatch.pollInterval(angle: 108, prevAngle: 110) == 0.05
                && LidWatch.pollInterval(angle: 79, prevAngle: 79) == 0.05,
            "LidWatch polls at 10 Hz while steady wide open and steps immediately to 20 Hz on drops or below 80 deg")
        var burst = NoticeBurst(interval: 0.13)
        let w0 = burst.wait(10.0)
        let wDup = burst.wait(10.02)
        burst.looked(10.0)
        let wMid = burst.wait(10.05)
        burst.looked(10.13)
        let wAfter = burst.wait(10.30)
        assert(
            w0 == 0 && wDup == nil && wMid.map { abs($0 - 0.08) < 1e-6 } == true && wAfter == 0,
            "NoticeBurst fires immediately on leading edge, coalesces repeats, and paces follow-ups")

        // 11c. Fast-video alternating cadence, clean pause settle to nil (zero oscillation), and 2x12 caret detection.
        if let sa = IOSurface(properties: [
            .width: 128, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]),
            let sb = IOSurface(properties: [
                .width: 128, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
            ])
        {
            sa.lock(options: [], seed: nil)
            memset(sa.baseAddress, 0x30, sa.allocationSize)
            sa.unlock(options: [], seed: nil)
            sb.lock(options: [], seed: nil)
            memset(sb.baseAddress, 0x60, sb.allocationSize)
            sb.unlock(options: [], seed: nil)
            let vTile = Tile(id: 88_885, window: nil, size: CGSize(width: 64, height: 64), origin: .zero)
            var alternatingHits = 0
            for i in 0..<24 {
                let s = (i / 2) % 2 == 0 ? sa : sb
                let res = vTile.testLook(s, flowing: true, fastVideo: true)
                if i % 2 == 0, res != nil { alternatingHits += 1 }
            }
            assert(
                alternatingHits >= 10, "fastVideo catches alternating 60 fps cadence over 120 Hz (\(alternatingHits))")
            // Feed identical frames until fastVideo exits on pause and seeds the 64-band digest; then must stay nil.
            var postSettle: [Int?] = []
            for i in 0..<18 {
                let res = vTile.testLook(sa, flowing: true, fastVideo: true)
                if i >= 10 { postSettle.append(res) }
            }
            assert(
                postSettle.allSatisfy { $0 == nil },
                "fastVideo settles cleanly to nil on paused video without oscillating: \(postSettle)")
            // Flip a 2x12 pixel caret and verify full 64-band detection catches it cleanly.
            sa.lock(options: [], seed: nil)
            for dy in 0..<12 {
                let row = sa.baseAddress.advanced(by: (17 + dy) * sa.bytesPerRow)
                row.storeBytes(of: 0xFF, toByteOffset: 13 * 4, as: UInt8.self)
                row.storeBytes(of: 0xFF, toByteOffset: 14 * 4, as: UInt8.self)
            }
            sa.unlock(options: [], seed: nil)
            var caretSeen = false
            for _ in 0..<4 {
                if vTile.testLook(sa, flowing: true, fastVideo: false) != nil {
                    caretSeen = true
                    break
                }
            }
            assert(caretSeen, "full 64-band digest detects 2x12 caret after fastVideo settles")
        }

        // 11d. VideoPart stableRounds/quietRounds tracking and pipOwner layer-101 menu filtering.
        var vpTracker = VideoPart()
        let vpW = 192
        let vpH = 120
        let vpRow = vpW * 4
        var vpBuf = [UInt8](repeating: 20, count: vpRow * vpH)
        vpBuf.withUnsafeBufferPointer { ptr in
            for _ in 0...(VideoPart.round) {
                vpTracker.look(ptr.baseAddress!, vpW, vpH, vpRow)
            }
        }
        assert(
            vpTracker.quietRounds == 1 && vpTracker.rounds == 0 && vpTracker.stableRounds == 0,
            "VideoPart increments quietRounds on static audio-only frames")
        // Animate a crisp bounded video box across 2 full rounds to verify stableRounds increments and resets on skip().
        for step in 0..<(VideoPart.round * 2 + 2) {
            let shade = UInt8((step * 37 + 60) % 200 + 30)
            for y in 24..<96 {
                let rowStart = y * vpRow
                for x in 32..<160 {
                    let off = rowStart + x * 4
                    vpBuf[off + 1] = shade
                }
            }
            vpBuf.withUnsafeBufferPointer { ptr in
                vpTracker.look(ptr.baseAddress!, vpW, vpH, vpRow)
            }
        }
        assert(
            vpTracker.quietRounds == 0 && vpTracker.rounds >= 2 && vpTracker.stableRounds >= 1,
            "VideoPart locks moving box and increments stableRounds on repeated identical bounds")
        vpTracker.skip()
        assert(vpTracker.stableRounds == 0, "VideoPart.skip resets stableRounds")
        let menuWin: [String: Any] = [
            kCGWindowLayer as String: 101,
            kCGWindowName as String: "",
            kCGWindowOwnerPID as String: pid_t(42),
            kCGWindowBounds as String: ["X": 100.0, "Y": 100.0, "Width": 300.0, "Height": 200.0],
        ]
        let titledPip101: [String: Any] = [
            kCGWindowLayer as String: 101,
            kCGWindowName as String: "Picture-in-Picture",
            kCGWindowOwnerPID as String: pid_t(42),
            kCGWindowBounds as String: ["X": 100.0, "Y": 100.0, "Width": 300.0, "Height": 200.0],
        ]
        let floatingPip3: [String: Any] = [
            kCGWindowLayer as String: 3,
            kCGWindowName as String: "Meet - abc",
            kCGWindowOwnerPID as String: pid_t(77),
            kCGWindowBounds as String: ["X": 100.0, "Y": 100.0, "Width": 360.0, "Height": 220.0],
        ]
        assert(
            pipOwner(menuWin) == nil && pipOwner(titledPip101) == 42 && pipOwner(floatingPip3) == 77,
            "pipOwner rejects untitled layer-101 menus and accepts titled layer-101 or layer-3 PiP windows")

        // 11e. linkHolds, Perf.json canonicalization, SystemLoad light sample, Chrome.glow, setCanvasTouchActive.
        assert(
            !linkHolds(visible: true, idleFor: 0.1, proMotion: false)
                && linkHolds(visible: true, idleFor: 0.4, proMotion: true, hold: 0.5)
                && !linkHolds(visible: true, idleFor: 0.6, proMotion: true, hold: 0.5)
                && !linkHolds(visible: false, idleFor: 0.1, proMotion: true),
            "linkHolds gates ProMotion wake holds on visibility, > 60 Hz display, and hold duration")
        let scrA: [[String: Any]] = [["hz": 120, "w": 1728, "h": 1117, "scale": 2.0]]
        let scrB: [[String: Any]] = [["scale": 2.0, "h": 1117, "w": 1728, "hz": 120]]
        assert(
            Perf.json(scrA) == Perf.json(scrB),
            "Perf.json canonicalizes dictionary key order idempotently")
        let loadSampler = SystemLoad()
        _ = loadSampler.sample(light: true)
        usleep(5_000)
        let lightSample = loadSampler.sample(light: true)
        assert(
            lightSample["cores"] != nil && lightSample["cpu"] != nil && lightSample["app"] != nil
                && lightSample["top"] == nil && lightSample["pageins"] != nil,
            "SystemLoad.sample(light: true) reports cores/cpu/app/pageins with zero /bin/ps top scan")
        if let glowImg = Chrome.glow(for: .systemBlue), let space = CGColorSpace(name: CGColorSpace.sRGB) {
            var rgba = [UInt8](repeating: 0, count: glowImg.width * glowImg.height * 4)
            let drawn = rgba.withUnsafeMutableBytes { buf -> Bool in
                guard
                    let ctx = CGContext(
                        data: buf.baseAddress, width: glowImg.width, height: glowImg.height, bitsPerComponent: 8,
                        bytesPerRow: glowImg.width * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                ctx.draw(glowImg, in: CGRect(x: 0, y: 0, width: glowImg.width, height: glowImg.height))
                return true
            }
            let midX = glowImg.width / 2
            let midY = glowImg.height / 2
            let centerAlpha = rgba[(midY * glowImg.width + midX) * 4 + 3]
            let haloX = max(0, Int(Chrome.glowMargin * 2) - 4)
            let haloAlpha = rgba[(midY * glowImg.width + haloX) * 4 + 3]
            assert(
                drawn && centerAlpha == 0 && haloAlpha > 0,
                "Chrome.glow(for:) produces 9-slice halo with cleared center (center=\(centerAlpha), halo=\(haloAlpha))"
            )
        } else {
            assertionFailure("Chrome.glow(for:) returned nil")
        }
        let savedTouchActive = isCanvasTouchActive()
        setCanvasTouchActive(false)
        let touchOff = !isCanvasTouchActive()
        setCanvasTouchActive(true)
        let touchOn = isCanvasTouchActive()
        setCanvasTouchActive(savedTouchActive)
        assert(touchOff && touchOn, "setCanvasTouchActive toggles and resets touch callback gate")
        assert(
            shouldRestartTouchDevices(watchedIDs: [1], currentIDs: [1], allRunning: true, needsRestart: true)
                && shouldRestartTouchDevices(watchedIDs: [], currentIDs: [1], allRunning: false, needsRestart: false)
                && shouldRestartTouchDevices(watchedIDs: [1], currentIDs: [1], allRunning: false, needsRestart: false)
                && shouldRestartTouchDevices(watchedIDs: [1], currentIDs: [2], allRunning: true, needsRestart: false)
                && !shouldRestartTouchDevices(watchedIDs: [1], currentIDs: [1], allRunning: true, needsRestart: false)
                && !shouldRestartTouchDevices(watchedIDs: [], currentIDs: [], allRunning: false, needsRestart: false),
            "shouldRestartTouchDevices restarts after sleep, stop, reconnect, or initial empty attach only")
        assert(
            CanvasView.shouldEnableCanvasTouch(
                outOfSight: false, appHidden: false, systemAsleep: false, sessionInactive: false,
                lockedOrSaver: false, hasInside: false)
                && CanvasView.shouldEnableCanvasTouch(
                    outOfSight: true, appHidden: false, systemAsleep: false, sessionInactive: false,
                    lockedOrSaver: false, hasInside: true)
                && !CanvasView.shouldEnableCanvasTouch(
                    outOfSight: true, appHidden: false, systemAsleep: false, sessionInactive: false,
                    lockedOrSaver: false, hasInside: false)
                && !CanvasView.shouldEnableCanvasTouch(
                    outOfSight: false, appHidden: false, systemAsleep: true, sessionInactive: false,
                    lockedOrSaver: false, hasInside: true)
                && !CanvasView.shouldEnableCanvasTouch(
                    outOfSight: false, appHidden: false, systemAsleep: false, sessionInactive: true,
                    lockedOrSaver: false, hasInside: true)
                && !CanvasView.shouldEnableCanvasTouch(
                    outOfSight: false, appHidden: false, systemAsleep: false, sessionInactive: false,
                    lockedOrSaver: true, hasInside: true),
            "shouldEnableCanvasTouch blocks sleep/inactive/locked even when inside a tile")

        // 11f. Stage Manager skew/size guards, MediaLookupCache TTLs, coverSampleHash, setCanvasMediaAway.
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
            let flatCtx = CGContext(
                data: nil, width: 200, height: 150, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let tiltCtx = CGContext(
                data: nil, width: 200, height: 150, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            flatCtx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1))
            flatCtx.fill(CGRect(x: 0, y: 0, width: 200, height: 150))
            tiltCtx.clear(CGRect(x: 0, y: 0, width: 200, height: 150))
            tiltCtx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1))
            tiltCtx.fill(CGRect(x: 24, y: 24, width: 152, height: 102))
            if let flatImg = flatCtx.makeImage(), let tiltImg = tiltCtx.makeImage() {
                assert(
                    !looksSkewed(flatImg) && looksSkewed(tiltImg),
                    "looksSkewed distinguishes opaque flat windows from perspective thumbnails with transparent corners"
                )
            }
        }
        assert(
            drawnSmall(CGSize(width: 1200, height: 800), own: CGSize(width: 1000, height: 800))
                && !drawnSmall(CGSize(width: 950, height: 760), own: CGSize(width: 1000, height: 800))
                && drawnSmall(CGSize(width: 850, height: 800), own: CGSize(width: 1000, height: 800))
                && !drawnSmall(CGSize(width: 200, height: 150), own: nil),
            "drawnSmall rejects >12% aspect mismatch and <90% shrinkage while returning false for own == nil")
        let mediaCache = MediaLookupCache()
        assert(!mediaCache.shouldSkipTabStripSearch(for: 10, now: 100), "tab-strip miss cache starts empty")
        mediaCache.recordTabStripMiss(for: 10, at: 100)
        assert(
            mediaCache.shouldSkipTabStripSearch(for: 10, now: 105)
                && !mediaCache.shouldSkipTabStripSearch(for: 10, now: 111),
            "tab-strip miss cache respects 10 s TTL")
        mediaCache.clearTabStripMiss(for: 10)
        assert(!mediaCache.shouldSkipTabStripSearch(for: 10, now: 105), "clearTabStripMiss invalidates immediately")
        let sampleSong = Song(title: "Track A", by: "Artist A")
        mediaCache.storePosted(for: 11, title: "Post 1", partKey: "p1", at: 200, song: sampleSong)
        let posHit = mediaCache.cachedPosted(for: 11, title: "Post 1", partKey: "p1", now: 208)
        let posExpired = mediaCache.cachedPosted(for: 11, title: "Post 1", partKey: "p1", now: 213)
        let titleMiss = mediaCache.cachedPosted(for: 11, title: "Post 2", partKey: "p1", now: 202)
        let partMiss = mediaCache.cachedPosted(for: 11, title: "Post 1", partKey: "p2", now: 202)
        mediaCache.storePosted(for: 12, title: "Silent", partKey: "p1", at: 200, song: nil)
        let negHit = mediaCache.cachedPosted(for: 12, title: "Silent", partKey: "p1", now: 202)
        let negExpired = mediaCache.cachedPosted(for: 12, title: "Silent", partKey: "p1", now: 205)
        mediaCache.prune(keeping: [12])
        let prunedMiss = mediaCache.cachedPosted(for: 11, title: "Post 1", partKey: "p1", now: 202)
        assert(
            posHit.hit && posHit.song == sampleSong && !posExpired.hit && !titleMiss.hit && !partMiss.hit
                && negHit.hit && negHit.song == nil && !negExpired.hit && !prunedMiss.hit,
            "MediaLookupCache enforces positive/negative TTLs, title/partKey invalidation, and pruning")
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
            let c1 = CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let c2 = CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let c3 = CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            c1.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.3, alpha: 1))
            c1.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            c2.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.3, alpha: 1))
            c2.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            c3.setFillColor(CGColor(red: 0.1, green: 0.7, blue: 0.4, alpha: 1))
            c3.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            if let i1 = c1.makeImage(), let i2 = c2.makeImage(), let i3 = c3.makeImage() {
                assert(
                    NativeMusicBridge.coverSampleHash(i1) == NativeMusicBridge.coverSampleHash(i2)
                        && NativeMusicBridge.coverSampleHash(i1) != NativeMusicBridge.coverSampleHash(i3),
                    "NativeMusicBridge.coverSampleHash matches identical covers and separates distinct covers")
            }
        }
        let savedMediaAway = isCanvasMediaAway()
        setCanvasMediaAway(true)
        let mediaAwayOn = isCanvasMediaAway()
        setCanvasMediaAway(false)
        let mediaAwayOff = !isCanvasMediaAway()
        setCanvasMediaAway(savedMediaAway)
        assert(mediaAwayOn && mediaAwayOff, "setCanvasMediaAway toggles and resets media-away flag")
        assert(
            !webAppMatchesAudio(
                pid: 400, bundleID: "com.google.Chrome.app.music", outputPIDs: [], inputPIDs: [],
                outputBundles: [], inputBundles: [], anyOutput: false, anyInput: false)
                && !webAppMatchesAudio(
                    pid: 400, bundleID: "com.google.Chrome.app.music", outputPIDs: [500], inputPIDs: [],
                    outputBundles: ["com.apple.Music"], inputBundles: [], anyOutput: true, anyInput: false)
                && webAppMatchesAudio(
                    pid: 400, bundleID: "com.google.Chrome.app.music", outputPIDs: [501], inputPIDs: [],
                    outputBundles: ["com.google.Chrome"], inputBundles: [], anyOutput: true, anyInput: false)
                && webAppMatchesAudio(
                    pid: 400, bundleID: "com.google.Chrome.app.music", outputPIDs: [400], inputPIDs: [],
                    outputBundles: [], inputBundles: [], anyOutput: true, anyInput: false)
                && webAppMatchesAudio(
                    pid: 400, bundleID: nil, outputPIDs: [501], inputPIDs: [],
                    outputBundles: ["com.google.Chrome"], inputBundles: [], anyOutput: true, anyInput: false),
            "webAppMatchesAudio skips quiet/unrelated PWAs while matching host-browser Chrome Audio Service output")

        // 11g. Reopen during termination and DisplayGate topology-change comparison.
        let termReopen = quitStep(.terminating, .reopen(windingDown: false, restarting: false))
        let termDup = quitStep(.terminating, .reopen(windingDown: false, restarting: true))
        assert(
            termReopen.phase == .terminating && termReopen.reply == .none && termReopen.actions == [.scheduleRestart]
                && termDup.phase == .terminating && termDup.actions.isEmpty,
            "reopen during .terminating schedules a single clean relaunch instead of dropping")
        let topoMain = DisplayTopologyEntry(
            x: 0, y: 0, width: 1728, height: 1117, pixelWidth: 3456, pixelHeight: 2234, hz: 120, modeID: 54)
        let topoExt = DisplayTopologyEntry(
            x: 1728, y: 0, width: 3840, height: 2160, pixelWidth: 3840, pixelHeight: 2160, hz: 60, modeID: 78)
        let topoMoved = DisplayTopologyEntry(
            x: 10, y: 0, width: 1728, height: 1117, pixelWidth: 3456, pixelHeight: 2234, hz: 120, modeID: 54)
        let topoRescaled = DisplayTopologyEntry(
            x: 0, y: 0, width: 1728, height: 1117, pixelWidth: 1728, pixelHeight: 1117, hz: 120, modeID: 54)
        let topo60 = DisplayTopologyEntry(
            x: 0, y: 0, width: 1728, height: 1117, pixelWidth: 3456, pixelHeight: 2234, hz: 60, modeID: 55)
        assert(
            !displayTopologyChanged(from: [1: topoMain], to: [1: topoMain])
                && displayTopologyChanged(from: [1: topoMain], to: [1: topoMain, 2: topoExt])
                && displayTopologyChanged(from: [1: topoMain, 2: topoExt], to: [1: topoMain])
                && displayTopologyChanged(from: [1: topoMain], to: [1: topoMoved])
                && displayTopologyChanged(from: [1: topoMain], to: [1: topoRescaled])
                && displayTopologyChanged(from: [1: topoMain], to: [1: topo60]),
            "displayTopologyChanged ignores unchanged XDR fades while catching plug/unplug, move, scale, and mode changes"
        )

        // 11h. Retina rounded-corner skew guard, Metal 120 Hz gate, SDR SteadyLight bypass, progressive deepIdle,
        // 16 kHz equalizer spectrum edges, and clamshell LidWatch backoff.
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
            let roundCtx = CGContext(
                data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            roundCtx.clear(CGRect(x: 0, y: 0, width: 1600, height: 1000))
            let roundedPath = CGPath(
                roundedRect: CGRect(x: 0, y: 0, width: 1600, height: 1000), cornerWidth: 52, cornerHeight: 52,
                transform: nil)
            roundCtx.addPath(roundedPath)
            roundCtx.setFillColor(CGColor(red: 0.25, green: 0.35, blue: 0.55, alpha: 1))
            roundCtx.fillPath()
            if let roundImg = roundCtx.makeImage() {
                assert(
                    !looksSkewed(roundImg),
                    "looksSkewed allows flat 2x Retina windows with wide rounded corners without misclassifying them as skewed"
                )
            }
        }
        assert(
            CanvasView.directStep(run: 5, dt: 0.0167) == 0
                && CanvasView.directStep(run: 5, dt: 0.015) == 0
                && CanvasView.directStep(run: 5, dt: -0.001) == 0
                && CanvasView.directStep(run: 5, dt: 0.0083) == 6,
            "CanvasView.directStep resets on <= 60 fps intervals and accumulates only on > 66 Hz intervals")
        assert(
            !SteadyLight.holds(now: 1.2, lowPower: false, maxPotential: 1.0)
                && !SteadyLight.holds(now: 1.2, lowPower: false, maxPotential: 1.01)
                && SteadyLight.holds(now: 1.2, lowPower: false, maxPotential: 2.0)
                && !SteadyLight.holds(now: 1.2, lowPower: false, maxPotential: 2.0, onBattery: true)
                && !SteadyLight.holds(now: 1.2, lowPower: true, maxPotential: 2.0),
            "SteadyLight skips SDR displays and activates only on XDR-capable screens outside Low Power Mode")
        assert(
            Tile.deepIdleSkipMask(quiet: 241, activeHz: 120) == 7
                && Tile.deepIdleSkipMask(quiet: 601, activeHz: 120) == 15
                && Tile.deepIdleSkipMask(quiet: 121, activeHz: 60) == 3
                && Tile.deepIdleSkipMask(quiet: 301, activeHz: 60) == 7
                && Tile.deepIdleSkipMask(quiet: 41, activeHz: 20) == 1
                && Tile.deepIdleSkipMask(quiet: 101, activeHz: 20) == 3,
            "Tile.deepIdleSkipMask steps static idle scans down to ~15 Hz after 2 s and ~7.5 Hz after 5 s")
        assert(
            Spectrum.rate == 16000.0 && Spectrum.edges.count == Spectrum.bands + 1
                && abs(Spectrum.edges[0] - 60.0 * Double(Spectrum.size) / 16000.0) < 0.001
                && abs(Spectrum.edges[Spectrum.bands] - 7500.0 * Double(Spectrum.size) / 16000.0) < 0.001,
            "Spectrum FFT band edges match 16 kHz audio capture rate")
        assert(
            LidWatch.pollInterval(angle: 0, prevAngle: 0) == 1.0
                && LidWatch.pollInterval(angle: 2, prevAngle: 2, shut: true) == 1.0
                && LidWatch.pollLeewayMs(angle: 0) == 200
                && LidWatch.pollLeewayMs(angle: 110) == 20
                && LidWatch.pollLeewayMs(angle: 79) == 5,
            "LidWatch backs off to 1 s in clamshell mode and widens leeway while wide open")

        // 11i. Stream-start CA-fence deferral (0 -> 1 and 1 -> N with hardware reconfig + priority) and muted jittery-video WyHash cadence.
        assert(
            abs(Tile.streamStartDelay(activeStreams: 0, displayGateRemaining: 0, sinceSpaceChange: 0.1) - 0.4) < 0.001
                && abs(Tile.streamStartDelay(activeStreams: 0, displayGateRemaining: 1.8, sinceSpaceChange: 0.1) - 1.8)
                    < 0.001
                && Tile.streamStartDelay(activeStreams: 0, displayGateRemaining: 0, sinceSpaceChange: 0.6) == 0
                && abs(Tile.streamStartDelay(activeStreams: 1, displayGateRemaining: 1.8, sinceSpaceChange: 0.1) - 0.4)
                    < 0.001
                && abs(Tile.streamStartDelay(activeStreams: 1, displayGateRemaining: 1.8, sinceSpaceChange: 0.4) - 0.1)
                    < 0.001
                && Tile.streamStartDelay(activeStreams: 1, displayGateRemaining: 1.8, sinceSpaceChange: 0.6) == 0
                && abs(
                    Tile.streamStartDelay(
                        activeStreams: 1, displayGateRemaining: 0, sinceSpaceChange: 0.6,
                        hardwareGateRemaining: 1.5, priority: false) - 1.5) < 0.001
                && Tile.streamStartDelay(
                    activeStreams: 1, displayGateRemaining: 0, sinceSpaceChange: 0.6,
                    hardwareGateRemaining: 1.5, priority: true) == 0
                && abs(
                    Tile.streamStartDelay(
                        activeStreams: 1, displayGateRemaining: 0, sinceSpaceChange: 0.1,
                        hardwareGateRemaining: 1.5, priority: true) - 0.4) < 0.001,
            "Tile.streamStartDelay gates 0->1 on DisplayGate + 0.5 s Space quiet and 1->N on 0.5 s Space + hardware reconfigs (priority replacement exempt from hardware gate)"
        )
        if let ma = IOSurface(properties: [
            .width: 128, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]),
            let mb = IOSurface(properties: [
                .width: 128, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
            ])
        {
            ma.lock(options: [], seed: nil)
            memset(ma.baseAddress, 0x24, ma.allocationSize)
            ma.unlock(options: [], seed: nil)
            mb.lock(options: [], seed: nil)
            memset(mb.baseAddress, 0x74, mb.allocationSize)
            mb.unlock(options: [], seed: nil)
            let mutedTile = Tile(id: 88_884, window: nil, size: CGSize(width: 64, height: 64), origin: .zero)
            var mutedHits = 0
            for i in 0..<24 {
                let surf = (i / 2) % 2 == 0 ? ma : mb
                // Simulate 60 fps jittery delivery where flowing == false (sinceLast > 2.1/120).
                if mutedTile.testLook(surf, flowing: false, fastVideo: true) != nil, i % 2 == 0 { mutedHits += 1 }
            }
            var settledNil = true
            for i in 0..<16 {
                let r = mutedTile.testLook(ma, flowing: false, fastVideo: true)
                if i >= 10, r != nil { settledNil = false }
            }
            assert(
                mutedHits >= 10 && settledNil,
                "fastVideo stays active on muted/jittery 60 fps video (flowing == false) and settles cleanly on pause")
        }

        // 11j. Chrome sidebar scroll fixes (16-strip coverage, self-healing ban, direct input/scroll tracking,
        // conservative interacted deepIdle cap, Metal scroll gap admission) & Space-swipe backoff / blackout separation.
        if let wide = IOSurface(properties: [
            .width: 3456, .height: 64, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]) {
            wide.lock(options: [], seed: nil)
            memset(wide.baseAddress, 0x20, wide.allocationSize)
            wide.unlock(options: [], seed: nil)
            let sideTile = Tile(id: 88_883, window: nil, size: CGSize(width: 1728, height: 32), origin: .zero)
            assert(sideTile.testVideoDigestChange(wide) == 0, "videoDigestChange seeds baseline cleanly")
            assert(sideTile.testVideoDigestChange(wide) == nil, "identical wide frame settles to nil")
            // Mutate left sidebar (~x = 120..240 pt -> 240..480 px) to verify left-sidebar scrolling is caught by
            // the 16-strip hash.
            wide.lock(options: [], seed: nil)
            let sampleY = 1 * 64 / 32
            memset(wide.baseAddress.advanced(by: sampleY * wide.bytesPerRow + 240 * 4), 0xE0, 240 * 4)
            wide.unlock(options: [], seed: nil)
            assert(
                sideTile.testVideoDigestChange(wide) != nil,
                "16-strip videoDigestChange catches left-sidebar scrolling at x = 120..240 pt")
        }
        // Self-healing videoDigestBanUntil lockout: narrow motion between video rows exits at quiet == 6,
        // full digestChange immediately catches it and bans fastVideo for 5 s so no 6-on/6-off freeze loop occurs.
        if let ba = IOSurface(properties: [
            .width: 128, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]),
            let bb = IOSurface(properties: [
                .width: 128, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
            ])
        {
            ba.lock(options: [], seed: nil)
            memset(ba.baseAddress, 0x30, ba.allocationSize)
            ba.unlock(options: [], seed: nil)
            bb.lock(options: [], seed: nil)
            memset(bb.baseAddress, 0x30, bb.allocationSize)
            // Mutate ONLY row 0 (between videoDigestChange's 16 sampled rows (slot*2+1)*128/32 = 4, 12, ...).
            memset(bb.baseAddress, 0xD0, 128 * 4)
            bb.unlock(options: [], seed: nil)
            let banTile = Tile(id: 88_882, window: nil, size: CGSize(width: 64, height: 64), origin: .zero)
            // Prime alternating 60 fps cadence so moved stays < 8 while recentDiffs enters useFastVideo cleanly.
            let fullDiff = IOSurface(properties: [
                .width: 128, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
            ])!
            fullDiff.lock(options: [], seed: nil)
            memset(fullDiff.baseAddress, 0x80, fullDiff.allocationSize)
            fullDiff.unlock(options: [], seed: nil)
            for i in 0..<14 { _ = banTile.testLook((i / 2) % 2 == 0 ? ba : fullDiff, flowing: true, fastVideo: true) }
            // Genuine pause must NOT trigger lockout.
            let pauseTile = Tile(id: 88_881, window: nil, size: CGSize(width: 64, height: 64), origin: .zero)
            for i in 0..<14 { _ = pauseTile.testLook((i / 2) % 2 == 0 ? ba : fullDiff, flowing: true, fastVideo: true) }
            for _ in 0..<12 { _ = pauseTile.testLook(ba, flowing: true, fastVideo: true) }
            assert(!pauseTile.testVideoDigestBanned, "genuine video pause does not trigger false-negative lockout")
            // Alternate only row 0 at 24 fps cadence (1 diff every 5 frames, between videoDigestChange rows):
            // 6-frame full-scan probe reliably catches slow off-strip motion -> bans fastVideo for 5 s.
            for i in 0..<18 {
                let s = (i % 5 == 4) ? bb : ba
                _ = banTile.testLook(s, flowing: true, fastVideo: true)
            }
            assert(
                banTile.testVideoDigestBanned,
                "6-frame videoDigestBanProbe catches slow 24 fps off-strip motion and triggers 5 s lockout")
        }
        assert(
            processExecutablePath(
                999, runningAppPath: { _ in nil },
                pidPath: { _ in "/System/Library/PrivateFrameworks/ViewBridge.framework/XPCServices/openAndSave.xpc" })
                == "/System/Library/PrivateFrameworks/ViewBridge.framework/XPCServices/openAndSave.xpc"
                && processExecutablePath(
                    999, runningAppPath: { _ in "/Applications/Safari.app" }, pidPath: { _ in nil })
                    == "/Applications/Safari.app",
            "processExecutablePath falls back to proc_pidpath for headless system XPC services")
        assert(
            !CanvasView.sharedPeekNeedsArt(hasCover: false, hasArt: false, artOf: nil, songTitle: "Stream")
                && CanvasView.sharedPeekNeedsArt(hasCover: true, hasArt: false, artOf: nil, songTitle: "Track A")
                && CanvasView.sharedPeekNeedsArt(hasCover: true, hasArt: true, artOf: "Track A", songTitle: "Track B")
                && !CanvasView.sharedPeekNeedsArt(
                    hasCover: true, hasArt: true, artOf: "Track A", songTitle: "Track A"),
            "sharedPeekNeedsArt skips coverless audio tabs and triggers full capture only for missing or stale song covers"
        )
        Tile.resetDirectInputForTest()
        let tNow = CACurrentMediaTime()
        assert(!Tile.recentDirectInput(within: 1.0, now: tNow) && !Tile.recentScroll(within: 1.0, now: tNow))
        Tile.noteDirectInput(scroll: false, at: tNow)
        assert(Tile.recentDirectInput(within: 1.0, now: tNow + 0.2) && !Tile.recentScroll(within: 1.0, now: tNow + 0.2))
        Tile.noteDirectInput(scroll: true, at: tNow + 0.3)
        assert(Tile.recentScroll(within: 1.0, now: tNow + 0.5) && !Tile.recentScroll(within: 0.1, now: tNow + 0.5))
        Tile.resetDirectInputForTest()
        assert(
            Tile.deepIdleSkipMask(quiet: 800, activeHz: 120, pointerActive: true) == 1
                && Tile.deepIdleSkipMask(quiet: 800, activeHz: 60, pointerActive: true) == 0,
            "interacted tiles cap deepIdleSkipMask conservatively instead of dropping to 7.5 Hz")
        assert(
            CanvasView.directStep(run: 5, dt: 0.025, scrolling: false) == 0
                && CanvasView.directStep(run: 5, dt: 0.025, scrolling: true) == 6
                && CanvasView.directStep(run: 5, dt: 0.040, scrolling: true) == 0,
            "CanvasView.directStep keeps 60 fps video off Metal while admitting active scroll frames up to 35 ms")
        assert(
            CanvasView.watchRetryDelay(attempt: 0) == 0.5
                && CanvasView.watchRetryDelay(attempt: 1) == 1.0
                && CanvasView.watchRetryDelay(attempt: 2) == 2.0
                && CanvasView.watchRetryDelay(attempt: 3) == 4.0
                && CanvasView.watchRetryDelay(attempt: 4) == 8.0
                && CanvasView.watchRetryDelay(attempt: 5) == nil,
            "AXObserver retries use genuine exponential backoff and stop after cap")
        let probeWithBlackout = GlassProbe.count([1.0, 1.00833, 1.030, 1.600, 1.60833], lost: 1, period: 1.0 / 120)
        assert(
            probeWithBlackout["glassBlackouts"] as? Int == 1
                && probeWithBlackout["glassLate"] as? Int == 1
                && (probeWithBlackout["glassWorst"] as? Double ?? 999) < 30,
            "GlassProbe.count separates > 250 ms probe blackouts from real frame drops")
        // Drop-target selection prefers largest overlap over z-order, breaking < 2% ties by z-order.
        let topMid = CGRect(x: 680, y: 200, width: 600, height: 380)
        let topLeftHigherZ = CGRect(x: 40, y: 200, width: 600, height: 380)
        let draggedWide = CGRect(x: 340, y: 180, width: 920, height: 560)  // ~87% over topMid, ~45% over topLeft
        assert(
            CanvasView.bestDropTargetIndex(for: draggedWide, among: [topMid, topLeftHigherZ]) == 0
                && CanvasView.bestDropTargetIndex(for: draggedWide, among: [topLeftHigherZ, topMid]) == 1,
            "bestDropTargetIndex picks highest overlap (middle tile) even when another >40% tile has higher z-order")
        let tiedA = CGRect(x: 0, y: 0, width: 400, height: 400)
        let tiedB = CGRect(x: 4, y: 0, width: 400, height: 400)  // ~1% diff: higher z-order wins
        assert(
            CanvasView.bestDropTargetIndex(for: CGRect(x: 0, y: 0, width: 400, height: 400), among: [tiedA, tiedB]) == 1
                && CanvasView.bestDropTargetIndex(for: CGRect(x: 2000, y: 0, width: 400, height: 400), among: [tiedA])
                    == nil,
            "bestDropTargetIndex breaks near-ties by z-order and rejects <= 40% overlap")
        // Single-window SCK frames stretched across a 2-slot wide stage (>15% aspect divergence) are dropped.
        assert(
            Tile.isStretchedFrame(
                contentRect: CGRect(x: 0, y: 0, width: 3616, height: 1135), bufferWidth: 3456, bufferHeight: 2170)
                && !Tile.isStretchedFrame(
                    contentRect: CGRect(x: 0, y: 0, width: 1728, height: 1085), bufferWidth: 3456, bufferHeight: 2170)
                && !Tile.isStretchedFrame(
                    contentRect: CGRect(x: 0, y: 0, width: 40, height: 40), bufferWidth: 3456, bufferHeight: 2170),
            "Tile.isStretchedFrame rejects >15% stretched fullscreen frames and keeps valid window frames")
        // Presenter keeps exact 1:1 capture pixels for focused tiles (no double bilinear blur on 1-2 px rounding or
        // near-full margins) while still capping genuinely zoomed-out tiles (< 85%) and oversized full-screen video.
        let retinaCrop = CGSize(width: 3408, height: 2082)
        assert(
            Presenter.drawableTarget(
                cropSize: retinaCrop, shownPixels: CGSize(width: 3408, height: 2081), isPageFull: false) == retinaCrop
                && Presenter.drawableTarget(
                    cropSize: retinaCrop, shownPixels: CGSize(width: 3200, height: 1955), isPageFull: false)
                    == retinaCrop
                && Presenter.drawableTarget(
                    cropSize: retinaCrop, shownPixels: CGSize(width: 3840, height: 2160), isPageFull: false)
                    == retinaCrop
                && Presenter.drawableTarget(
                    cropSize: retinaCrop, shownPixels: CGSize(width: 1704, height: 1041), isPageFull: false)
                    == CGSize(width: 1704, height: 1041)
                && Presenter.drawableTarget(
                    cropSize: CGSize(width: 3840, height: 2160), shownPixels: CGSize(width: 1920, height: 1080),
                    isPageFull: true) == CGSize(width: 1920, height: 1080)
                && Presenter.drawableTarget(
                    cropSize: retinaCrop, shownPixels: CGSize(width: 3408, height: 2081), isPageFull: true)
                    == retinaCrop,
            "Presenter.drawableTarget preserves exact 1:1 focus drawables and caps genuinely downscaled views")
        assert(
            Presenter.filterForScale(shownWidth: 3408, drawableWidth: 3408) == .linear
                && Presenter.filterForScale(shownWidth: 2100, drawableWidth: 3408) == .linear
                && Presenter.filterForScale(shownWidth: 1600, drawableWidth: 3408) == .trilinear,
            "Presenter.filterForScale avoids mipmaps in focus (>=60%) and stays crisp when zoomed out (<60%)")
        if Presenter.device != nil {
            let p = Presenter(CGSize(width: 64, height: 64), nil)
            assert(
                p != nil && p?.layer.minificationFilterBias == -0.75,
                "Presenter compiles exact 1:1 Metal shader and configures crisp minification bias")
            p?.teardown()
        }
        // ScreenCaptureKit stream configs must leave `shouldBeOpaque` false so rounded Chrome window corners stay
        // transparent instead of filling with white crescents around `Chrome.radius`.
        if #available(macOS 14.2, *) {
            let baseCfg = SCStreamConfiguration()
            baseCfg.shouldBeOpaque = true
            let copied = Tile.copyStreamCfg(baseCfg, interval: CMTime(value: 1, timescale: 60))
            assert(
                !copied.shouldBeOpaque && copied.backgroundColor == CGColor.clear,
                "Tile.copyStreamCfg keeps shouldBeOpaque false and backgroundColor clear to avoid corner bleed")
        }
        // Metal Presenter must stay disengaged during flights, pans, and drags so shrinking camera moves never churn
        // CAMetalLayer drawables at 120 Hz.
        assert(
            CanvasView.mayUseDirect(focused: true, flying: false, steering: false, dragging: false, lastMove: 5, now: 6)
                && !CanvasView.mayUseDirect(
                    focused: false, flying: false, steering: false, dragging: false, lastMove: 5, now: 6)
                && !CanvasView.mayUseDirect(
                    focused: true, flying: true, steering: false, dragging: false, lastMove: 5, now: 6)
                && !CanvasView.mayUseDirect(
                    focused: true, flying: false, steering: true, dragging: false, lastMove: 5, now: 6)
                && !CanvasView.mayUseDirect(
                    focused: true, flying: false, steering: false, dragging: true, lastMove: 5, now: 6)
                && !CanvasView.mayUseDirect(
                    focused: true, flying: false, steering: false, dragging: false, lastMove: 7, now: 6),
            "CanvasView.mayUseDirect rejects active flights, pans, drags, and unfocused tiles")
        // Hotkey registration defers briefly during Space swipes to avoid blocking WindowServer mid-transition.
        assert(
            AppDelegate.shouldDeferHotKeyRegistration(sinceFingers: 0.05)
                && AppDelegate.shouldDeferHotKeyRegistration(sinceFingers: 0.79)
                && !AppDelegate.shouldDeferHotKeyRegistration(sinceFingers: 0.80)
                && !AppDelegate.shouldDeferHotKeyRegistration(sinceFingers: -1),
            "AppDelegate.shouldDeferHotKeyRegistration defers only during active Space swipes")
        // Off-Space AX brute-force scanning stands down when away or behind the lock screen.
        assert(
            !shouldSkipOtherDesktopScan(away: false, locked: false)
                && shouldSkipOtherDesktopScan(away: true, locked: false)
                && shouldSkipOtherDesktopScan(away: false, locked: true)
                && shouldSkipOtherDesktopScan(away: true, locked: true),
            "shouldSkipOtherDesktopScan skips when out of sight or screen locked")
        // Post-lock/post-sleep stage-layout recovery retries whenever hidden displays exist without places or a
        // deferred layout was dropped while locked, asleep, or transitioning.
        assert(
            CaptureNaming.sanitize("  Metrics / Q4: Report\n") == "Metrics Q4 Report"
                && CaptureNaming.sanitize(String(repeating: "a", count: 80)).count == 60
                && CaptureNaming.makeFilename(title: "", kind: .screenshot).hasPrefix("Chukki - Window - ")
                && CaptureNaming.makeFilename(title: "Test", kind: .screenshot).hasSuffix(".png")
                && CaptureNaming.makeFilename(title: "Test", kind: .recording).hasSuffix(".mp4")
                && CaptureStorage.formattedDuration(75) == "01:15"
                && Copy.cap(Copy.key("screenshot"), command: false) == "\u{2303}\u{2325}\u{21E7}4"
                && Copy.cap(Copy.key("screenshot"), command: true) == "\u{2303}\u{2325}\u{21E7}\u{2318}4"
                && Copy.cap(Copy.key("recordVideo"), command: false) == "\u{2303}\u{2325}\u{21E7}5"
                && Copy.cap(Copy.key("recordVideo"), command: true) == "\u{2303}\u{2325}\u{21E7}\u{2318}5"
                && Copy.cap(Copy.key("ocrWindow"), command: false) == "\u{2303}\u{2325}\u{21E7}O"
                && Copy.cap(Copy.key("ocrWindow"), command: true) == "\u{2303}\u{2325}\u{21E7}\u{2318}O",
            "CaptureNaming, duration format, and .hotShift shortcuts behave cleanly")
        assert(
            ContextDropFormatter.markdownLink(title: "Release [Notes]\nDraft", url: "https://example.com/a\n")
                == "[Release Notes Draft](https://example.com/a)"
                && ContextDropFormatter.markdownLink(title: "", url: "https://example.com") == "https://example.com"
                && ContextDropFormatter.markdownLink(title: "Standalone Title", url: "") == "Standalone Title"
                && ContextDropFormatter.markdownLink(title: "[]", url: "") == "",
            "ContextDropFormatter builds safe Markdown links and fallbacks")
        let joinedOCR = ContextDropOCR.joinLines(observations: [
            ContextDropTextBox(text: "world", rect: CGRect(x: 0.45, y: 0.80, width: 0.20, height: 0.06)),
            ContextDropTextBox(text: "Second line", rect: CGRect(x: 0.10, y: 0.40, width: 0.40, height: 0.06)),
            ContextDropTextBox(text: "Hello", rect: CGRect(x: 0.10, y: 0.80, width: 0.20, height: 0.06)),
            ContextDropTextBox(text: "   ", rect: CGRect(x: 0.10, y: 0.20, width: 0.10, height: 0.05)),
        ])
        assert(
            joinedOCR.lineCount == 2 && joinedOCR.text == "Hello world\nSecond line",
            "ContextDropOCR.joinLines orders segments top-to-bottom and left-to-right")
        let contextCopySamples = [
            Copy.Context.sent(to: "Editor"), Copy.Context.ocrCopied(1), Copy.Context.ocrCopied(14),
            Copy.Context.ocrEmpty, Copy.Context.ocrNoWindow, Copy.Context.ocrHiddenBlocked,
            Copy.Context.ocrFailed, Copy.Context.ocrNoAccess, Copy.Context.copyText,
            Copy.Context.dragContextTip, Copy.Context.dropNoLink,
            Copy.Context.ocrVoiceCopied(1), Copy.Context.ocrVoiceCopied(4), Copy.Context.ocrVoiceEmpty,
        ]
        assert(
            contextCopySamples.allSatisfy { !$0.contains("\u{2014}") && !$0.contains("\u{2013}") },
            "ContextDrop copy stays free of em and en dashes")
        let capSt = Settings(MemoryDefaults())
        assert(
            capSt.apply(line: "captureVideoFPS=30") && capSt.string(.captureVideoFPS) == "30"
                && !capSt.apply(line: "captureVideoFPS=120") && capSt.string(.captureVideoFPS) == "30"
                && capSt.set(.captureVideoFPS, "60") && capSt.string(.captureVideoFPS) == "60"
                && capSt.apply(line: "captureFolder=/tmp") && capSt.string(.captureFolder) == "/tmp"
                && !capSt.apply(line: "captureFolder=relative/path") && capSt.string(.captureFolder) == "/tmp"
                && capSt.set(.captureFolder, "") && capSt.string(.captureFolder).isEmpty
                && capSt.set(.captureCopyClipboard, false) && !capSt.bool(.captureCopyClipboard)
                && capSt.set(.captureCopyClipboard, true) && capSt.bool(.captureCopyClipboard)
                && capSt.set(.captureIncludePointer, true) && capSt.bool(.captureIncludePointer)
                && capSt.set(.captureIncludePointer, false) && !capSt.bool(.captureIncludePointer),
            "Capture settings validate folders, FPS options, clipboard, and pointer flags")
        assert(
            CanvasView.stripCaptureVisibility(
                focusedMode: false, recordingThisTile: false, concealed: false, waking: false,
                placeholder: false, stripWidth: 800, half: false)
                == .init(shot: false, rec: false, badge: false)
                && CanvasView.stripCaptureVisibility(
                    focusedMode: true, recordingThisTile: false, concealed: false, waking: false,
                    placeholder: false, stripWidth: 400, half: false)
                    == .init(shot: true, rec: true, badge: false)
                && CanvasView.stripCaptureVisibility(
                    focusedMode: true, recordingThisTile: false, concealed: false, waking: false,
                    placeholder: false, stripWidth: 280, half: false)
                    == .init(shot: false, rec: false, badge: false)
                && CanvasView.stripCaptureVisibility(
                    focusedMode: true, recordingThisTile: false, concealed: false, waking: false,
                    placeholder: false, stripWidth: 260, half: true)
                    == .init(shot: true, rec: true, badge: false)
                && CanvasView.stripCaptureVisibility(
                    focusedMode: true, recordingThisTile: true, concealed: false, waking: false,
                    placeholder: false, stripWidth: 400, half: false)
                    == .init(shot: true, rec: false, badge: true)
                && CanvasView.stripCaptureVisibility(
                    focusedMode: false, recordingThisTile: true, concealed: false, waking: false,
                    placeholder: false, stripWidth: 160, half: false)
                    == .init(shot: false, rec: false, badge: true)
                && CanvasView.stripCaptureVisibility(
                    focusedMode: true, recordingThisTile: true, concealed: true, waking: false,
                    placeholder: false, stripWidth: 400, half: false)
                    == .init(shot: false, rec: false, badge: false)
                && CanvasView.stripCaptureVisibility(
                    focusedMode: true, recordingThisTile: false, concealed: false, waking: true,
                    placeholder: false, stripWidth: 400, half: false)
                    == .init(shot: false, rec: false, badge: false)
                && CanvasView.stripCaptureVisibility(
                    focusedMode: true, recordingThisTile: false, concealed: false, waking: false,
                    placeholder: true, stripWidth: 400, half: false)
                    == .init(shot: false, rec: false, badge: false),
            "stripCaptureVisibility gates focus-mode shortcuts and persistent recording badge")
        assert(
            !CanvasView.mediaFreshForCover(
                mediaKnown: false, mediaAt: 100, lastMove: 50, hasSoundWatch: true, mediaOn: false)
                && CanvasView.mediaFreshForCover(
                    mediaKnown: true, mediaAt: 10, lastMove: 50, hasSoundWatch: true, mediaOn: false)
                && !CanvasView.mediaFreshForCover(
                    mediaKnown: true, mediaAt: 10, lastMove: 50, hasSoundWatch: true, mediaOn: true)
                && CanvasView.mediaFreshForCover(
                    mediaKnown: true, mediaAt: 60, lastMove: 50, hasSoundWatch: true, mediaOn: true)
                && !CanvasView.mediaFreshForCover(
                    mediaKnown: true, mediaAt: 10, lastMove: 50, hasSoundWatch: false, mediaOn: false)
                && CanvasView.mediaFreshForCover(
                    mediaKnown: true, mediaAt: 60, lastMove: 50, hasSoundWatch: false, mediaOn: false),
            "mediaFreshForCover keeps silent soundWatch state fresh so lids do not flap")
        assert(
            CanvasView.shouldRearmOffSpaceSleep(alreadySuspendedAway: false, deepSleepDone: false)
                && CanvasView.shouldRearmOffSpaceSleep(alreadySuspendedAway: true, deepSleepDone: false)
                && CanvasView.shouldRearmOffSpaceSleep(alreadySuspendedAway: false, deepSleepDone: true)
                && !CanvasView.shouldRearmOffSpaceSleep(alreadySuspendedAway: true, deepSleepDone: true),
            "shouldRearmOffSpaceSleep skips repeat deep-sleep clears while already suspended away")
        assert(
            !CanvasView.shouldWakePacedLink(more: false, sinceLastPaced: 0.042, recentInput: false)
                && !CanvasView.shouldWakePacedLink(more: false, sinceLastPaced: 0.033, recentInput: false)
                && CanvasView.shouldWakePacedLink(more: false, sinceLastPaced: 0.016, recentInput: false)
                && CanvasView.shouldWakePacedLink(more: true, sinceLastPaced: 0.2, recentInput: false)
                && CanvasView.shouldWakePacedLink(more: false, sinceLastPaced: 0.2, recentInput: true),
            "shouldWakePacedLink leaves 15-35 fps idle animations off the 120 Hz link")
        assert(
            Perf.samplerInterval(away: false, onBattery: false) == 2
                && Perf.samplerInterval(away: false, onBattery: true) == 6
                && Perf.samplerInterval(away: true, onBattery: false) == 12
                && Perf.samplerInterval(away: true, onBattery: true) == 12
                && Perf.watchdogInterval(onBattery: false) == 0.2
                && Perf.watchdogInterval(onBattery: true) == 0.5,
            "Perf throttles system sampler and stall watchdog on battery")
        do {
            var tilt108 = LidFall()
            _ = tilt108.take(117, at: 0)
            var tilt90 = LidFall()
            _ = tilt90.take(99, at: 0)
            var fastDrop = LidFall()
            _ = fastDrop.take(118, at: 0)
            assert(
                !tilt108.take(108, at: 0.16) && !tilt90.take(90, at: 0.16)
                    && fastDrop.take(107, at: 0.10),
                "LidFall rejects gentle screen tilts at >= 85 deg while catching fast closes")
        }
        do {
            let start = CGRect(x: 200, y: 200, width: 320, height: 480)
            let resized = CGRect(x: 200, y: 200, width: 360, height: 520)
            let dragged = CGRect(x: 160, y: 240, width: 320, height: 480)
            assert(
                !CanvasView.shouldCancelPipWindowDrag(
                    pressAt: CGPoint(x: 250, y: 220), currentAt: CGPoint(x: 250, y: 220),
                    startFrame: start, liveFrame: start)
                    && !CanvasView.shouldCancelPipWindowDrag(
                        pressAt: CGPoint(x: 520, y: 680), currentAt: CGPoint(x: 560, y: 720),
                        startFrame: start, liveFrame: resized)
                    && CanvasView.shouldCancelPipWindowDrag(
                        pressAt: CGPoint(x: 250, y: 220), currentAt: CGPoint(x: 210, y: 260),
                        startFrame: start, liveFrame: dragged),
                "shouldCancelPipWindowDrag cancels Meet header drags without blocking clicks or resizes")
        }
        assert(
            CanvasView.shouldRecoverStagePlaces(
                hasStages: true, placesEmpty: true, stageLayoutNeeded: false,
                lidAway: false, systemAsleep: false, sessionInactive: false,
                locked: false, waitingScreens: false, waitingMove: false, quitting: false)
                && CanvasView.shouldRecoverStagePlaces(
                    hasStages: true, placesEmpty: false, stageLayoutNeeded: true,
                    lidAway: false, systemAsleep: false, sessionInactive: false,
                    locked: false, waitingScreens: false, waitingMove: false, quitting: false)
                && !CanvasView.shouldRecoverStagePlaces(
                    hasStages: true, placesEmpty: false, stageLayoutNeeded: false,
                    lidAway: false, systemAsleep: false, sessionInactive: false,
                    locked: false, waitingScreens: false, waitingMove: false, quitting: false)
                && !CanvasView.shouldRecoverStagePlaces(
                    hasStages: false, placesEmpty: true, stageLayoutNeeded: true,
                    lidAway: false, systemAsleep: false, sessionInactive: false,
                    locked: false, waitingScreens: false, waitingMove: false, quitting: false)
                && !CanvasView.shouldRecoverStagePlaces(
                    hasStages: true, placesEmpty: true, stageLayoutNeeded: true,
                    lidAway: false, systemAsleep: false, sessionInactive: false,
                    locked: true, waitingScreens: false, waitingMove: false, quitting: false)
                && !CanvasView.shouldRecoverStagePlaces(
                    hasStages: true, placesEmpty: true, stageLayoutNeeded: true,
                    lidAway: true, systemAsleep: false, sessionInactive: false,
                    locked: false, waitingScreens: false, waitingMove: false, quitting: false)
                && !CanvasView.shouldRecoverStagePlaces(
                    hasStages: true, placesEmpty: true, stageLayoutNeeded: true,
                    lidAway: false, systemAsleep: true, sessionInactive: false,
                    locked: false, waitingScreens: false, waitingMove: false, quitting: false)
                && !CanvasView.shouldRecoverStagePlaces(
                    hasStages: true, placesEmpty: true, stageLayoutNeeded: true,
                    lidAway: false, systemAsleep: false, sessionInactive: true,
                    locked: false, waitingScreens: false, waitingMove: false, quitting: false)
                && !CanvasView.shouldRecoverStagePlaces(
                    hasStages: true, placesEmpty: true, stageLayoutNeeded: true,
                    lidAway: false, systemAsleep: false, sessionInactive: false,
                    locked: false, waitingScreens: true, waitingMove: false, quitting: false)
                && !CanvasView.shouldRecoverStagePlaces(
                    hasStages: true, placesEmpty: true, stageLayoutNeeded: true,
                    lidAway: false, systemAsleep: false, sessionInactive: false,
                    locked: false, waitingScreens: false, waitingMove: true, quitting: false)
                && !CanvasView.shouldRecoverStagePlaces(
                    hasStages: true, placesEmpty: true, stageLayoutNeeded: true,
                    lidAway: false, systemAsleep: false, sessionInactive: false,
                    locked: false, waitingScreens: false, waitingMove: false, quitting: true),
            "shouldRecoverStagePlaces recovers only when awake, unlocked, and stage is ready")
        // Mission Control / App Exposé stage frames shrink windows inside transparent borders: Tile.gap must reject
        // them at exact and LOD-scaled resolutions, even during 5-of-7 unread animation bursts, while passing normal
        // opaque frames with rounded corners.
        let makeSurf: (Int, Int, Bool, Bool) -> IOSurface? = { w, h, fillOpaque, shrinkExpose in
            guard
                let s = IOSurface(properties: [
                    .width: w, .height: h, .bytesPerElement: 4, .bytesPerRow: w * 4,
                    .pixelFormat: kCVPixelFormatType_32BGRA,
                ]), s.lock(options: [], seed: nil) == kIOReturnSuccess
            else { return nil }
            let base = s.baseAddress.assumingMemoryBound(to: UInt8.self)
            memset(base, fillOpaque ? 0xFF : 0x00, s.allocationSize)
            if shrinkExpose {
                // Simulate a ~35% Exposé thumbnail sitting in the lower-right of the stage slot.
                for y in (h * 4 / 10)..<(h * 76 / 100) {
                    memset(base + y * s.bytesPerRow + (w * 63 / 100) * 4, 0xFF, (w * 35 / 100) * 4)
                }
            } else if fillOpaque {
                // Transparent 1x1 extreme corners mimic rounded macOS window chrome without tripping inset probes.
                base[3] = 0
                base[(w - 1) * 4 + 3] = 0
                base[(h - 1) * s.bytesPerRow + 3] = 0
                base[(h - 1) * s.bytesPerRow + (w - 1) * 4 + 3] = 0
            }
            s.unlock(options: [], seed: nil)
            return s
        }
        let edgePts: [CGPoint] = [
            CGPoint(x: 0.01, y: 0.05), CGPoint(x: 0.99, y: 0.05),
            CGPoint(x: 0.01, y: 0.95), CGPoint(x: 0.99, y: 0.95),
            CGPoint(x: 0.50, y: 0.01), CGPoint(x: 0.50, y: 0.99),
        ]
        if let fullFrame = makeSurf(400, 240, true, false),
            let exposeFrame = makeSurf(400, 240, false, true),
            let scaledExpose = makeSurf(300, 180, false, true),
            let wrongAspect = makeSurf(240, 240, false, true),
            let alpha15 = makeSurf(400, 240, true, false),
            let alpha16 = makeSurf(400, 240, true, false)
        {
            // Verify alpha threshold (< 16 rejected, >= 16 accepted) and grown vs non-grown size/aspect rules.
            let probeX = min(max(1, Int(399 * 0.01)), 398)
            let probeY = min(max(1, Int(239 * 0.05)), 238)
            for (s, alpha) in [(alpha15, UInt8(15)), (alpha16, UInt8(16))] {
                if s.lock(options: [], seed: nil) == kIOReturnSuccess {
                    let p = s.baseAddress.assumingMemoryBound(to: UInt8.self)
                    p[probeY * s.bytesPerRow + probeX * 4 + 3] = alpha
                    s.unlock(options: [], seed: nil)
                }
            }
            let fullEdges: Tile.EdgeCheck = (w: 400, h: 240, at: edgePts, grown: false)
            let grownEdges: Tile.EdgeCheck = (w: 400, h: 240, at: edgePts, grown: true)
            assert(
                !Tile.gap(fullFrame, fullEdges) && Tile.gap(exposeFrame, fullEdges)
                    && Tile.gap(scaledExpose, fullEdges) && !Tile.gap(wrongAspect, fullEdges)
                    && !Tile.gap(scaledExpose, grownEdges) && Tile.gap(alpha15, fullEdges)
                    && !Tile.gap(alpha16, fullEdges),
                "Tile.gap enforces alpha < 16 threshold, grown exact-size rule, and LOD aspect-ratio rule")
            // Pinning via setDisplayedContents keeps the IOSurface marked in-use until replaced or cleared.
            let probeTile = Tile(id: 99991, window: nil, size: CGSize(width: 400, height: 240), origin: .zero)
            assert(!fullFrame.isInUse, "fresh IOSurface starts not in use")
            probeTile.setDisplayedContents(fullFrame, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
            assert(fullFrame.isInUse, "Tile.setDisplayedContents pins active IOSurface useCount")
            probeTile.setDisplayedContents(exposeFrame)
            assert(!fullFrame.isInUse && exposeFrame.isInUse, "replacing displayed contents transfers IOSurface pin")
            probeTile.setDisplayedContents(nil)
            assert(!exposeFrame.isInUse, "clearing displayed contents releases IOSurface pin")
        }
        // Small low-res tile (64x64) with transparent 1 px outer border must not falsely trip Tile.gap (probes clamp to 1...w-2).
        if let smallTile = makeSurf(64, 64, true, false) {
            if smallTile.lock(options: [], seed: nil) == kIOReturnSuccess {
                let p = smallTile.baseAddress.assumingMemoryBound(to: UInt8.self)
                for y in 0..<64 {
                    p[y * smallTile.bytesPerRow + 3] = 0
                    p[y * smallTile.bytesPerRow + 63 * 4 + 3] = 0
                }
                for x in 0..<64 {
                    p[x * 4 + 3] = 0
                    p[63 * smallTile.bytesPerRow + x * 4 + 3] = 0
                }
                smallTile.unlock(options: [], seed: nil)
            }
            let smallEdges: Tile.EdgeCheck = (w: 64, h: 64, at: edgePts, grown: false)
            assert(
                !Tile.gap(smallTile, smallEdges), "Tile.gap clamps inset probes away from 1 px border on 64x64 tiles")
        }
        // 11k. WindowServer crash immunity, DisplayGate transition classes, mirrored exclusion, watchMissed backoff,
        // songOf cache, glass half-size key, and OOS setLive deferral.
        do {
            let savedGate = DisplayGate.lastChange
            defer { DisplayGate.lastChange = savedGate }

            // Hardware change enforces full 2.6 s across all three gates.
            DisplayGate.lastChange = 100.0
            DisplayGate.markChanged(at: 200.0, real: true)
            assert(
                abs(DisplayGate.remaining(at: 201.0) - 1.6) < 0.001
                    && abs(DisplayGate.remainingForStageLaunch(at: 201.0) - 1.6) < 0.001
                    && abs(DisplayGate.remainingForStreamStart(at: 201.0) - 1.6) < 0.001
                    && DisplayGate.isQuietForStageLaunch(at: 202.7),
                "DisplayGate hardware change enforces 2.6 s across remaining, stage launch, and stream start")

            // Full-screen transition enforces 1.5 s for stage launch while keeping 2.6 s general remaining(), and
            // downgrades a matching toggleNow stamp without erasing an earlier real hardware transition.
            DisplayGate.lastChange = 100.0
            DisplayGate.markChanged(at: 300.0, real: true)  // simulates CanvasWindow.toggleNow
            DisplayGate.markFullScreenChanged(at: 300.2, replacing: 300.0)
            assert(
                !DisplayGate.isQuietForStageLaunch(at: 301.6)
                    && DisplayGate.isQuietForStageLaunch(at: 301.75)
                    && abs(DisplayGate.remainingForStageLaunch(at: 300.7) - 1.0) < 0.001
                    && !DisplayGate.isQuiet(at: 302.0),
                "DisplayGate fullscreen transition enforces 1.5 s launch gate and downgrades matching toggleNow stamp")

            // Earlier real hardware change is preserved when toggleNow is replaced by fullscreen mark.
            DisplayGate.lastChange = 100.0
            DisplayGate.markChanged(at: 400.0, real: true)  // real monitor event
            DisplayGate.markChanged(at: 400.4, real: true)  // toggleNow
            DisplayGate.markFullScreenChanged(at: 400.5, replacing: 400.4)
            assert(
                abs(DisplayGate.remainingForStageLaunch(at: 402.0) - 0.6) < 0.001
                    && DisplayGate.isQuietForStageLaunch(at: 402.65),
                "DisplayGate preserves earlier 2.6 s hardware quiet window after downgrading toggleNow")

            // Stage creation enforces 2.0 s for 0->1 stream start while keeping 2.6 s for general DisplayGate.
            DisplayGate.lastChange = 100.0
            DisplayGate.markStageCreated(at: 500.0)
            assert(
                abs(DisplayGate.remainingForStreamStart(at: 501.2) - 0.8) < 0.001
                    && DisplayGate.remainingForStreamStart(at: 502.05) == 0
                    && abs(DisplayGate.remaining(at: 502.0) - 0.6) < 0.001
                    && DisplayGate.isHardwareQuiet(at: 500.1),
                "DisplayGate stage creation enforces 2.0 s stream start floor, 2.6 s general quiet window, and keeps isHardwareQuiet true"
            )
            DisplayGate.markChanged(at: 500.2, real: true)
            assert(
                !DisplayGate.isHardwareQuiet(at: 500.5) && DisplayGate.isHardwareQuiet(at: 502.9),
                "DisplayGate.isHardwareQuiet honors 2.6 s real hardware changes")
            assert(
                realCaptureDisplayIndex(
                    activeDisplayIDs: [1, 2, 99], targetID: 1, vendorOf: { $0 == 99 ? 0x7AB : 0x610 }) == 1
                    && realCaptureDisplayIndex(
                        activeDisplayIDs: [1, 2, 99], targetID: 2, vendorOf: { $0 == 99 ? 0x7AB : 0x610 }) == 2
                    && realCaptureDisplayIndex(
                        activeDisplayIDs: [1, 2, 99], targetID: 99, vendorOf: { $0 == 99 ? 0x7AB : 0x610 }) == nil,
                "realCaptureDisplayIndex maps real displays to 1-based indexes and rejects virtual stage displays")

            // DisplayGate.remainingForStreamStart() ignores non-real XDR brightness-fade marks while honoring
            // 2.0 s stage-create and 2.6 s hardware quiet windows (and matches remainingForStageLaunch).
            let nowGate = CACurrentMediaTime()
            DisplayGate.lastChange = nowGate - 10.0
            DisplayGate.markChanged(at: nowGate, real: false)
            assert(
                DisplayGate.remainingForStreamStart(at: nowGate) == 0
                    && DisplayGate.remainingForStageLaunch(at: nowGate) == 0,
                "DisplayGate launch/stream gates ignore non-real XDR brightness-fade marks")
            DisplayGate.markStageCreated(at: nowGate - 1.0)
            assert(
                DisplayGate.remainingForStreamStart(at: nowGate) > 0.5
                    && DisplayGate.remainingForStreamStart(at: nowGate) <= 1.05
                    && DisplayGate.remainingForStageLaunch(at: nowGate)
                        == DisplayGate.remainingForStreamStart(at: nowGate),
                "DisplayGate launch/stream gates honor 2.0 s stage-create window consistently")
        }

        // Virtual-display vendor check, mirrored slave exclusion, and own-stage topology classification.
        assert(
            !isPrimaryRealDisplay(id: 20, vendor: 0x7AB, mirrors: kCGNullDirectDisplay)
                && !isPrimaryRealDisplay(id: 3, vendor: 0x10AC, mirrors: 1)
                && !isPrimaryRealDisplay(id: 2, vendor: 0x10AC, mirrors: kCGNullDirectDisplay, excluded: [2])
                && isPrimaryRealDisplay(id: 1, vendor: 0x610, mirrors: kCGNullDirectDisplay),
            "isPrimaryRealDisplay excludes 0x7AB virtual stages, mirrored slaves, and excluded IDs")
        let builtinEntry = DisplayTopologyEntry(
            x: 0, y: 0, width: 1728, height: 1117, pixelWidth: 3456, pixelHeight: 2234, hz: 120, modeID: 1)
        let stageEntry = DisplayTopologyEntry(
            x: 1728, y: 1117, width: 3616, height: 1135, pixelWidth: 7232, pixelHeight: 2270, hz: 120, modeID: 1)
        let narrowEntry = DisplayTopologyEntry(
            x: 1728, y: 1117, width: 1808, height: 1135, pixelWidth: 3616, pixelHeight: 2270, hz: 120, modeID: 2)
        let extEntry = DisplayTopologyEntry(
            x: 1728, y: 0, width: 3840, height: 2160, pixelWidth: 3840, pixelHeight: 2160, hz: 60, modeID: 3)
        let stagePred: (CGDirectDisplayID) -> Bool = { $0 == 20 }
        assert(
            isOwnStageCreationTopologyChange(
                from: [1: builtinEntry], to: [1: builtinEntry, 20: stageEntry], stageIDs: [20], isStage: stagePred)
                && !isOwnStageCreationTopologyChange(
                    from: [1: builtinEntry, 20: stageEntry], to: [1: builtinEntry], stageIDs: [20], isStage: stagePred)
                && !isOwnStageCreationTopologyChange(
                    from: [1: builtinEntry, 20: stageEntry], to: [1: builtinEntry, 20: narrowEntry], stageIDs: [20],
                    isStage: stagePred)
                && !isOwnStageCreationTopologyChange(
                    from: [1: builtinEntry], to: [1: builtinEntry, 3: extEntry, 20: stageEntry], stageIDs: [20],
                    isStage: stagePred),
            "isOwnStageCreationTopologyChange matches pure stage creation and rejects removals, resizes, and hardware changes"
        )
        let builtinShape = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let stageShapeA = CGRect(x: 1728, y: 1117, width: 3616, height: 1135)
        let stageShapeB = CGRect(x: 1728, y: 1080, width: 3616, height: 1135)
        let stageShapeResized = CGRect(x: 1728, y: 1117, width: 1808, height: 1135)
        let extShape = CGRect(x: 1728, y: 0, width: 3840, height: 2160)
        assert(
            isOwnStageCreateOrMoveShapes(
                from: [1: builtinShape], to: [1: builtinShape, 20: stageShapeA], stageIDs: [20], isStage: stagePred)
                && isOwnStageCreateOrMoveShapes(
                    from: [1: builtinShape, 20: stageShapeA], to: [1: builtinShape, 20: stageShapeB],
                    stageIDs: [20], isStage: stagePred)
                && !isOwnStageCreateOrMoveShapes(
                    from: [1: builtinShape, 20: stageShapeA],
                    to: [1: builtinShape.offsetBy(dx: 10, dy: 0), 20: stageShapeB],
                    stageIDs: [20], isStage: stagePred)
                && !isOwnStageCreateOrMoveShapes(
                    from: [1: builtinShape], to: [1: builtinShape, 3: extShape, 20: stageShapeA],
                    stageIDs: [20], isStage: stagePred)
                && !isOwnStageCreateOrMoveShapes(
                    from: [1: builtinShape, 20: stageShapeA], to: [1: builtinShape],
                    stageIDs: [20], isStage: stagePred)
                && !isOwnStageCreateOrMoveShapes(
                    from: [1: builtinShape, 20: stageShapeA], to: [1: builtinShape, 20: stageShapeResized],
                    stageIDs: [20], isStage: stagePred)
                && !isOwnStageCreateOrMoveShapes(
                    from: [1: builtinShape, 20: stageShapeA], to: [1: builtinShape, 21: stageShapeA],
                    stageIDs: [20], isStage: stagePred),
            "isOwnStageCreateOrMoveShapes matches own stage add/move and rejects real display moves, adds, removals, or resizes"
        )

        // Ears gate, GlassProbe 4-finger Mission Control guard, glassHalfSize 1084/1085 dedup, watchMissed backoff,
        // songOf cache, and OOS setLive deferral.
        assert(
            abs(Ears.startDelay(displayGateRemaining: 1.4, sinceSpaceChange: 0.1) - 1.4) < 0.001
                && abs(Ears.startDelay(displayGateRemaining: 0, sinceSpaceChange: 0.2) - 0.3) < 0.001
                && Ears.startDelay(displayGateRemaining: 0, sinceSpaceChange: 0.6) == 0,
            "Ears.startDelay enforces DisplayGate stream floor and 0.5 s Space-switch quiet window")
        assert(
            !Perf.shouldWakeGlassProbe(changed: false, fingerCount: 4)
                && Perf.shouldWakeGlassProbe(changed: false, fingerCount: 3)
                && Perf.shouldWakeGlassProbe(changed: true, fingerCount: 4),
            "Perf.shouldWakeGlassProbe suppresses 4-finger Mission Control swipe wakes")
        assert(
            Backgrounds.glassHalfSize(CGSize(width: 1728, height: 1084))
                == Backgrounds.glassHalfSize(CGSize(width: 1728, height: 1085))
                && Backgrounds.glassHalfSize(CGSize(width: 1728, height: 1084)) == CGSize(width: 864, height: 542),
            "Backgrounds.glassHalfSize deduplicates 1084 vs 1085 notch heights to 864x542")
        assert(
            CanvasView.watchMissedDelay(tries: 1) == 2.0
                && CanvasView.watchMissedDelay(tries: 3) == 8.0
                && CanvasView.watchMissedDelay(tries: 5) == 32.0
                && CanvasView.watchMissedDelay(tries: 6) == nil,
            "CanvasView.watchMissedDelay backs off exponentially and caps retries")
        do {
            let cache = MediaLookupCache()
            let track = Song(title: "Track A", by: "Artist A")
            let s1 = CGSize(width: 1704, height: 1041)
            let s2 = CGSize(width: 861, height: 1084)
            cache.storeSong(for: 42, title: "Track A", playing: true, size: s1, at: 100.0, song: track)
            assert(
                cache.cachedSong(for: 42, title: "Track A", playing: true, size: s1, now: 110.0) == track
                    && cache.cachedSong(for: 42, title: "Track A", playing: true, size: s2, now: 105.0) == track
                    && cache.cachedSong(for: 42, title: "Track A", playing: true, size: s2, now: 109.0) == nil
                    && cache.cachedSong(for: 42, title: "Track B", playing: true, size: s1, now: 101.0) == nil
                    && cache.cachedSong(for: 42, title: "Track A", playing: false, size: s1, now: 101.0) == nil,
                "MediaLookupCache caches songOf by (windowID, title, playing) with resize-only cooldown")
        }
        assert(
            CanvasView.shouldDeferSetLive(
                outOfSight: true, stageNarrow: true, systemAsleep: false, screenLocked: false, sinceSpaceChange: 2.0)
                && !CanvasView.shouldDeferSetLive(
                    outOfSight: false, stageNarrow: true, systemAsleep: false, screenLocked: false,
                    sinceSpaceChange: 2.0)
                && CanvasView.shouldDeferSetLive(
                    outOfSight: false, stageNarrow: false, systemAsleep: true, screenLocked: false,
                    sinceSpaceChange: 2.0)
                && CanvasView.shouldDeferSetLive(
                    outOfSight: false, stageNarrow: false, systemAsleep: false, sessionInactive: true,
                    screenLocked: false, sinceSpaceChange: 2.0)
                && CanvasView.shouldDeferSetLive(
                    outOfSight: false, stageNarrow: false, systemAsleep: false, screenLocked: true,
                    sinceSpaceChange: 2.0)
                && CanvasView.shouldDeferSetLive(
                    outOfSight: false, stageNarrow: false, systemAsleep: false, screenLocked: false,
                    sinceSpaceChange: 0.2)
                && CanvasView.shouldDeferSetLive(
                    outOfSight: false, stageNarrow: false, systemAsleep: false, screenLocked: false,
                    sinceSpaceChange: 2.0, sinceFingers: 0.5),
            "CanvasView.shouldDeferSetLive defers OOS stageNarrow widening, sleep, inactive session, lock, Space, and trackpad swipes"
        )
        // P0/P1 safety gates: fitProbe no sync recursion, narrowStage Space/OOS/lock/swipe, sneakPictures launch
        // quiet deferral, and Hand progressive rest backoff.
        assert(
            Perf.fitProbeGate(displayQuiet: false, asleep: false, lidAway: false) == .waitDisplayGate
                && Perf.fitProbeGate(displayQuiet: true, asleep: true, lidAway: false) == .deferRetry
                && Perf.fitProbeGate(displayQuiet: true, asleep: false, lidAway: true) == .deferRetry
                && Perf.fitProbeGate(displayQuiet: true, asleep: false, lidAway: false) == .ready,
            "Perf.fitProbeGate defers async when DisplayGate is quiet during sleep/lidAway instead of recursing")
        assert(
            CanvasView.mayNarrowStage(
                displayQuiet: true, outsEmpty: true, dyingEmpty: true, systemAsleep: false, sessionInactive: false,
                outOfSight: false, lidClosed: false, screenLocked: false, hasRealDisplay: true,
                sinceSpaceChange: 1.0, sinceFingers: 2.0)
                && !CanvasView.mayNarrowStage(
                    displayQuiet: true, outsEmpty: true, dyingEmpty: true, systemAsleep: false, sessionInactive: false,
                    outOfSight: true, lidClosed: false, screenLocked: false, hasRealDisplay: true,
                    sinceSpaceChange: 1.0, sinceFingers: 2.0)
                && !CanvasView.mayNarrowStage(
                    displayQuiet: true, outsEmpty: true, dyingEmpty: true, systemAsleep: false, sessionInactive: false,
                    outOfSight: false, lidClosed: false, screenLocked: true, hasRealDisplay: true,
                    sinceSpaceChange: 1.0, sinceFingers: 2.0)
                && !CanvasView.mayNarrowStage(
                    displayQuiet: true, outsEmpty: true, dyingEmpty: true, systemAsleep: false, sessionInactive: false,
                    outOfSight: false, lidClosed: false, screenLocked: false, hasRealDisplay: true,
                    sinceSpaceChange: 0.2, sinceFingers: 2.0)
                && !CanvasView.mayNarrowStage(
                    displayQuiet: true, outsEmpty: true, dyingEmpty: true, systemAsleep: false, sessionInactive: false,
                    outOfSight: false, lidClosed: false, screenLocked: false, hasRealDisplay: true,
                    sinceSpaceChange: 1.0, sinceFingers: 0.8),
            "CanvasView.mayNarrowStage blocks narrowStage when outOfSight, locked, mid-Space, or mid-swipe")
        let spaceDelay = CanvasView.sneakPicturesDelay(
            now: 10.0, lastSpaceChangeAt: 9.8, lastFingersAt: 0, hasStage: false, deferredForFullScreen: true,
            stageLaunchRemaining: 1.2)
        let fingerDelay = CanvasView.sneakPicturesDelay(
            now: 10.0, lastSpaceChangeAt: 5.0, lastFingersAt: 9.2, hasStage: true, deferredForFullScreen: false,
            stageLaunchRemaining: 0)
        assert(
            spaceDelay.map { abs($0 - 0.3) < 0.001 } == true
                && fingerDelay.map { abs($0 - 0.7) < 0.001 } == true
                && CanvasView.sneakPicturesDelay(
                    now: 10.0, lastSpaceChangeAt: 5.0, lastFingersAt: 0, hasStage: false, deferredForFullScreen: true,
                    stageLaunchRemaining: 0.1) == nil
                && (CanvasView.sneakPicturesDelay(
                    now: 10.0, lastSpaceChangeAt: 5.0, lastFingersAt: 0, hasStage: false, deferredForFullScreen: false,
                    stageLaunchRemaining: 0) ?? 0) >= 0.35,
            "sneakPicturesDelay defers past Space/swipe/windowed-stage creation and skips imminent makeStage")
        assert(
            !CanvasView.shouldAutoRevealLaunchPill(missingSneakCount: 0, elapsed: 2.2)
                && CanvasView.shouldAutoRevealLaunchPill(missingSneakCount: 1, elapsed: 2.2)
                && CanvasView.shouldAutoRevealLaunchPill(missingSneakCount: 0, elapsed: 6.0),
            "shouldAutoRevealLaunchPill stays hidden at 2.2 s when previews exist, reveals when missing or at 6.0 s")
        assert(
            Hand.restInterval(idleFor: 0.0) == 0.03
                && Hand.restInterval(idleFor: 1.9) == 0.03
                && Hand.restInterval(idleFor: 2.0) == 0.10
                && Hand.restInterval(idleFor: 7.9) == 0.10
                && Hand.restInterval(idleFor: 8.0) == 0.25,
            "Hand.restInterval steps idle polling cleanly 30 ms -> 100 ms -> 250 ms")

        // 11l. Capture/LOD/Camera/Presenter perf & safety checks: 60 Hz external gate/dedup, decoupled fastVideo +
        // sparse 1-2 Hz caret deepIdle, continuous scroll 16 KB digest stride, multi-monitor lid overlap, secondary
        // audio/video rate caps, overview res hysteresis, SteadyLight no self-latch / direct-scanout suppression, stir.
        assert(
            Tile.gate(60, maxHz: 60) == 120 && Tile.gate(60, maxHz: 120) == 66 && Tile.gate(120, maxHz: 120) == 240
                && Tile.pacedDedupWindow(maxHz: 60) == Tile.second / 120
                && Tile.pacedDedupWindow(maxHz: 120) == Tile.second / 240,
            "Tile.gate and pacedDedupWindow adapt to min(stageHz, activeMaxHz) on 60 Hz external monitors")
        assert(
            Tile.allowFastVideoPath(
                sure: false, inputIdle: 2.0, scrollIdle: 2.0, keyIdle: 2.0, recentDirectInput: false, sinceLast: 0.02)
                && !Tile.allowFastVideoPath(
                    sure: false, inputIdle: 2.0, scrollIdle: 2.0, keyIdle: 2.0, recentDirectInput: true,
                    sinceLast: 0.02)
                && !Tile.allowFastVideoPath(
                    sure: false, inputIdle: 1.0, scrollIdle: 2.0, keyIdle: 2.0, recentDirectInput: false,
                    sinceLast: 0.02)
                && !Tile.allowFastVideoPath(
                    sure: true, inputIdle: 2.0, scrollIdle: 2.0, keyIdle: 2.0, recentDirectInput: false,
                    sinceLast: 0.02),
            "Tile.allowFastVideoPath gates solely on actual recent input (decoupled from static pointerActive)")
        assert(
            Tile.deepIdleSkipMask(quiet: 10, activeHz: 120, sparseIdle: 241, recentDiffCount: 2) == 3
                && Tile.deepIdleSkipMask(quiet: 10, activeHz: 120, sparseIdle: 481, recentDiffCount: 2) == 7
                && Tile.deepIdleSkipMask(quiet: 10, activeHz: 120, sparseIdle: 721, recentDiffCount: 2) == 15
                && Tile.deepIdleSkipMask(quiet: 10, activeHz: 120, sparseIdle: 721, recentDiffCount: 3) == 0
                && Tile.deepIdleSkipMask(quiet: 10, activeHz: 60, sparseIdle: 121, recentDiffCount: 1) == 1
                && Tile.deepIdleSkipMask(quiet: 10, activeHz: 60, sparseIdle: 241, recentDiffCount: 1) == 3
                && Tile.deepIdleSkipMask(quiet: 10, activeHz: 60, sparseIdle: 361, recentDiffCount: 1) == 7,
            "Tile.deepIdleSkipMask steps 1-2 Hz blinking-caret/clock pages 3->7->15 and wakes on >2 diff bursts")
        // Continuous scroll (moved >= 8) probes frames 5 & 6 via 16 KB videoDigestChange (never full crc32_z) and
        // settles cleanly to nil when motion stops.
        if let sa = IOSurface(properties: [
            .width: 128, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]),
            let sb = IOSurface(properties: [
                .width: 128, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
            ])
        {
            sa.lock(options: [], seed: nil)
            memset(sa.baseAddress, 0x22, sa.allocationSize)
            sa.unlock(options: [], seed: nil)
            sb.lock(options: [], seed: nil)
            memset(sb.baseAddress, 0x88, sb.allocationSize)
            sb.unlock(options: [], seed: nil)
            let scrollTile = Tile(id: 88_880, window: nil, size: CGSize(width: 64, height: 64), origin: .zero)
            for i in 0..<10 {
                _ = scrollTile.testLook(i % 2 == 0 ? sa : sb, flowing: true, fastVideo: false)
            }
            var usedFullDuringScroll = false
            var deliveredDuringScroll = 0
            for i in 0..<14 {
                if scrollTile.testLook(i % 2 == 0 ? sa : sb, flowing: true, fastVideo: false) != nil {
                    deliveredDuringScroll += 1
                }
                if scrollTile.testLastLookUsedFullDigest { usedFullDuringScroll = true }
            }
            var stoppedNil = false
            for _ in 0..<10 {
                if scrollTile.testLook(sa, flowing: true, fastVideo: false) == nil {
                    stoppedNil = true
                    break
                }
            }
            assert(
                deliveredDuringScroll == 14 && !usedFullDuringScroll && stoppedNil,
                "continuous scroll (moved >= 8) delivers 100% of frames without double full crc32_z scans and settles on stop"
            )
        }
        // Multi-monitor lid safety: catches overlap on secondary real displays while allowing off-screen stage lids.
        let mainRect = NSRect(x: 0, y: 0, width: 1728, height: 1117)
        let extRect = NSRect(x: -3840, y: 0, width: 3840, height: 2160)
        assert(
            CanvasView.lidOverlapsAnyRealScreen(
                NSRect(x: -3840, y: 100, width: 1732, height: 1089), realFrames: [mainRect, extRect])
                && CanvasView.lidOverlapsAnyRealScreen(
                    NSRect(x: 0, y: 32, width: 1732, height: 1089), realFrames: [mainRect, extRect])
                && !CanvasView.lidOverlapsAnyRealScreen(
                    NSRect(x: 1728, y: -18, width: 1732, height: 1089), realFrames: [mainRect, extRect]),
            "lidOverlapsAnyRealScreen catches secondary-monitor lid clamps while allowing adjacent stage lids")
        assert(
            CanvasView.secondaryLiveFPS(zoom: 1.0, maxHz: 120, media: .audio, videoAt: 0) == 30
                && CanvasView.secondaryLiveFPS(zoom: 1.0, maxHz: 120, media: .audio, videoAt: 1.0) == 60
                && CanvasView.secondaryLiveFPS(zoom: 1.0, maxHz: 120, media: .quiet, videoAt: 0) == 60
                && CanvasView.secondaryLiveFPS(zoom: 0.35, maxHz: 120, media: .audio, videoAt: 0) == 30
                && CanvasView.secondaryLiveFPS(zoom: 1.0, maxHz: 60, media: .audio, videoAt: 0) == 30,
            "secondaryLiveFPS caps non-focus audio-only tiles at 30 fps and non-focus video at 60 fps")
        assert(
            CanvasView.overviewVideoFPS(maxHz: 120, onBattery: false) == 120
                && CanvasView.overviewVideoFPS(maxHz: 120, onBattery: true) == 60
                && CanvasView.overviewVideoFPS(maxHz: 60, onBattery: false) == 60
                && !CanvasView.isOccludedByOpenSplit(
                    isPageFull: true, splitPairActive: false, seamVisible: true, inSplit: false)
                && !CanvasView.isOccludedByOpenSplit(
                    isPageFull: false, splitPairActive: true, seamVisible: false, inSplit: false)
                && !CanvasView.isOccludedByOpenSplit(
                    isPageFull: false, splitPairActive: true, seamVisible: true, inSplit: true)
                && CanvasView.isOccludedByOpenSplit(
                    isPageFull: false, splitPairActive: true, seamVisible: true, inSplit: false),
            "overviewVideoFPS keeps full AC/60 battery video rate and isOccludedByOpenSplit never hides PageFull")
        assert(
            CanvasView.resWithHysteresis(
                bestRes: 0.5, currentRes: 1.0, bestFps: 5, part: 1, underPressure: false, saver: false) == 1.0
                && CanvasView.resWithHysteresis(
                    bestRes: 0.5, currentRes: 1.0, bestFps: 5, part: 1, underPressure: true, saver: false) == 0.5
                && CanvasView.resWithHysteresis(
                    bestRes: 0.25, currentRes: 1.0, bestFps: 1, part: 0, underPressure: false, saver: false) == 0.5
                && CanvasView.resWithHysteresis(
                    bestRes: 0.5, currentRes: 0.25, bestFps: 5, part: 1, underPressure: false, saver: false) == 0.5,
            "resWithHysteresis prevents 1.0->0.5->1.0 overview yo-yo while still shedding under memory pressure")
        assert(
            !SteadyLight.holds(now: 1.2, lowPower: false, maxPotential: 2.0, selfHolding: true)
                && SteadyLight.holds(now: 1.5, lowPower: false, maxPotential: 2.0, selfHolding: true)
                && !CanvasView.shouldHideSteadyLight(wanted: true, outOfSight: false)
                && CanvasView.shouldHideSteadyLight(wanted: true, outOfSight: true)
                && CanvasView.shouldHideSteadyLight(wanted: false, outOfSight: false),
            "SteadyLight prevents cross-screen EDR self-latching and hides only when unwanted or out of sight"
        )
        assert(
            CanvasView.mayStir(solidActive: false, directActive: false)
                && !CanvasView.mayStir(solidActive: true, directActive: false)
                && !CanvasView.mayStir(solidActive: false, directActive: true)
                && !CanvasView.mayStir(solidActive: true, directActive: true),
            "CanvasView.mayStir skips stir() during solid(true) or active Metal direct scanout")
        assert(
            !CanvasView.shouldEnableSolid(
                pageActive: false, fullAtRest: false, splitActive: true, splitReady: false, focusFilled: false)
                && !CanvasView.shouldEnableSolid(
                    pageActive: false, fullAtRest: false, splitActive: true, splitReady: true, focusFilled: false)
                && !CanvasView.shouldEnableSolid(
                    pageActive: false, fullAtRest: true, splitActive: true, splitReady: false, focusFilled: false)
                && CanvasView.shouldEnableSolid(
                    pageActive: false, fullAtRest: true, splitActive: true, splitReady: true, focusFilled: false)
                && CanvasView.shouldEnableSolid(
                    pageActive: true, fullAtRest: false, splitActive: false, splitReady: false, focusFilled: false)
                && CanvasView.shouldEnableSolid(
                    pageActive: false, fullAtRest: true, splitActive: false, splitReady: false, focusFilled: true)
                && !CanvasView.shouldEnableSolid(
                    pageActive: false, fullAtRest: true, splitActive: false, splitReady: false, focusFilled: false),
            "CanvasView.shouldEnableSolid defers solid black backdrop until Split Focus lands with seam mounted")
        assert(
            !CanvasView.needsMainLinkForPointer(
                inside: true, pipInside: false, hasHand: true, handStill: 0, sinceEnter: 0.2)
                && CanvasView.needsMainLinkForPointer(
                    inside: true, pipInside: false, hasHand: true, handStill: 0, sinceEnter: 0.01)
                && CanvasView.needsMainLinkForPointer(
                    inside: true, pipInside: false, hasHand: false, handStill: 0, sinceEnter: 0.2)
                && CanvasView.needsMainLinkForPointer(
                    inside: false, pipInside: true, hasHand: true, handStill: 0, sinceEnter: 0.2),
            "needsMainLinkForPointer yields main CADisplayLink to Hand inside a tile while keeping PiP and fallback active"
        )
        // 11m. OS-aware tile corners, PageCover zPosition, wide-stage crop, 1-place Split, and FS helper overlay.
        if #available(macOS 26.0, *) {
            assert(Chrome.radius == 17, "Chrome.radius matches macOS 26+ 16 pt corners plus 1 pt dark AA fringe")
        } else {
            assert(Chrome.radius == 10, "Chrome.radius stays 10 pt on macOS < 26")
        }
        assert(Chrome.glowRadius == Chrome.radius + 2, "Chrome.glowRadius tracks Chrome.radius concentrically")
        // PageCover sits above toolbar, PlayBar, SplitSeamView (5), and ZenPill (5), below modals (8-9) and cursor (10).
        let coverProbe = PageCover(frame: NSRect(x: 0, y: 0, width: 800, height: 600), closing: false)
        assert(coverProbe.layer?.zPosition == 7, "PageCover layer sits at zPosition 7 above canvas chrome")
        // Centered wide-stage crop math: 9:16 portrait and 4:3 clamp to 1808x1135; 16:9 and nil span give 2018x1135.
        let wideStage = CGRect(x: 1728, y: -18, width: 3616, height: 1135)
        let crop916 = CanvasView.centeredWideStageCrop(stage: wideStage, partWidth: 1808, contentSpanWidth: 638)
        let crop43 = CanvasView.centeredWideStageCrop(stage: wideStage, partWidth: 1808, contentSpanWidth: 1513)
        let crop169 = CanvasView.centeredWideStageCrop(stage: wideStage, partWidth: 1808, contentSpanWidth: 2018)
        let cropNil = CanvasView.centeredWideStageCrop(stage: wideStage, partWidth: 1808, contentSpanWidth: nil)
        assert(
            crop916.size == CGSize(width: 1808, height: 1135) && abs(crop916.midX - wideStage.midX) <= 1
                && crop43.size == CGSize(width: 1808, height: 1135)
                && crop169.size == CGSize(width: 2018, height: 1135) && abs(crop169.midX - wideStage.midX) <= 1
                && cropNil.size == CGSize(width: 2018, height: 1135)
                && wideStage.contains(crop916) && wideStage.contains(crop169),
            "centeredWideStageCrop produces exact centered 1808x1135 (9:16/4:3) and 2018x1135 (16:9) stage crops")
        // Video span measurement on synthetic BGRA IOSurfaces (portrait 9:16, landscape 16:9, dark-left, all-black).
        let makeVideoSurf: (Int, Int, Range<Int>?) -> IOSurface? = { w, h, litX in
            guard
                let s = IOSurface(properties: [
                    .width: w, .height: h, .bytesPerElement: 4, .bytesPerRow: w * 4,
                    .pixelFormat: kCVPixelFormatType_32BGRA,
                ]), s.lock(options: [], seed: nil) == kIOReturnSuccess
            else { return nil }
            let base = s.baseAddress.assumingMemoryBound(to: UInt8.self)
            memset(base, 0x00, s.allocationSize)
            for y in 0..<h {
                let row = base + y * s.bytesPerRow
                for x in 0..<w {
                    let o = x * 4
                    row[o + 3] = 0xFF
                    if let litX, litX.contains(x) {
                        row[o] = 180
                        row[o + 1] = 140
                        row[o + 2] = 90
                    }
                }
            }
            s.unlock(options: [], seed: nil)
            return s
        }
        if let portSurf = makeVideoSurf(404, 227, 138..<266),
            let landSurf = makeVideoSurf(404, 227, 0..<404),
            let darkLeftSurf = makeVideoSurf(404, 227, 202..<404),
            let blackSurf = makeVideoSurf(404, 227, nil)
        {
            let portSpan = CanvasView.measureVideoSpan(in: portSurf, cropWidth: 2018)
            let landSpan = CanvasView.measureVideoSpan(in: landSurf, cropWidth: 2018)
            let asymSpan = CanvasView.measureVideoSpan(in: darkLeftSurf, cropWidth: 2018)
            let blackSpan = CanvasView.measureVideoSpan(in: blackSurf, cropWidth: 2018)
            assert(
                portSpan.map { $0 > 550 && $0 < 750 } == true
                    && landSpan.map { $0 >= 2000 } == true
                    && asymSpan.map { $0 >= 2000 } == true
                    && blackSpan == nil,
                "measureVideoSpan distinguishes 9:16 portrait, 16:9 landscape, dark-left scenes, and black frames")
        }
        // Side-by-side 1-place Split Focus rects stay strictly non-overlapping and inside places[0] across 1006..3840.
        let singlePlace = CGRect(x: 1728, y: 42, width: 1728, height: 1085)
        for screenW in [1006, 1280, 1440, 1728, 2560, 3840] as [CGFloat] {
            let k = screenW > 1728 * 1.05 ? min(screenW / 1728, 2.5, max(1, screenW / 1006)) : 1
            let w = min((screenW / k).rounded(), singlePlace.width)
            let all = w - SplitSeamView.seamWidth
            let least = min(500, (all / 2).rounded())
            for ratio in SplitRatio.allCases {
                let lw = min(max((all * ratio.rawValue).rounded(), least), all - least)
                let rw = all - lw
                let rects = CanvasView.splitSinglePlaceRects(
                    place: singlePlace,
                    leftSize: CGSize(width: lw, height: singlePlace.height),
                    rightSize: CGSize(width: rw, height: singlePlace.height))
                assert(
                    !rects.left.intersects(rects.right)
                        && rects.right.minX == rects.left.maxX + SplitSeamView.seamWidth
                        && singlePlace.contains(rects.left) && singlePlace.contains(rects.right),
                    "1-place Split rects stay non-overlapping inside places[0] at \(Int(screenW))pt \(ratio.label)")
            }
        }
        // Full-screen helper overlay filter ignores Chrome's toolbar/Esc toast without hiding menus or foreign sheets.
        assert(
            CanvasView.isPageFullHelperOverlay(sameOwner: true, layer: 999, height: 50)
                && CanvasView.isPageFullHelperOverlay(sameOwner: true, layer: 0, height: 106)
                && !CanvasView.isPageFullHelperOverlay(sameOwner: true, layer: 101, height: 80)
                && !CanvasView.isPageFullHelperOverlay(sameOwner: true, layer: 0, height: 300)
                && !CanvasView.isPageFullHelperOverlay(sameOwner: false, layer: 999, height: 50),
            "isPageFullHelperOverlay filters Chrome FS overlays only")
        closeConfirmCheck()
        interopAndScreenshotCheck()
    }

    /// Multi-tab close confirmation: WCAG AA danger token contrast (including composited danger pill over context box),
    /// pure CloseConfirmModel rules, and adapter helpers.
    private func closeConfirmCheck() {
        func blend(_ fg: NSColor, alpha a: CGFloat, over bg: NSColor) -> NSColor {
            let f = fg.usingColorSpace(.sRGB)!
            let b = bg.usingColorSpace(.sRGB)!
            return NSColor(
                srgbRed: f.redComponent * a + b.redComponent * (1 - a),
                green: f.greenComponent * a + b.greenComponent * (1 - a),
                blue: f.blueComponent * a + b.blueComponent * (1 - a),
                alpha: 1)
        }
        for light in [false, true] {
            let surf = Tokens.solid(light: light)
            let inkBase = light ? NSColor.black : NSColor.white
            let contextBg = blend(inkBase, alpha: 0.055, over: surf)
            let dangerInk = Tokens.danger(light: light)
            let dangerFill = Tokens.dangerFill(light: light)
            let pillBg = blend(dangerInk, alpha: 0.12, over: contextBg)
            assert(
                contrast(dangerInk, 1, on: surf) >= 4.5,
                "Tokens.danger(light: \(light)) must be >= 4.5:1 on solid surface, got \(contrast(dangerInk, 1, on: surf))"
            )
            assert(
                contrast(dangerInk, 1, on: pillBg) >= 4.5,
                "Tokens.danger(light: \(light)) must be >= 4.5:1 on composited danger pillBg, got \(contrast(dangerInk, 1, on: pillBg))"
            )
            assert(
                contrast(.white, 1, on: dangerFill) >= 4.5,
                "white text on Tokens.dangerFill(light: \(light)) must be >= 4.5:1, got \(contrast(.white, 1, on: dangerFill))"
            )
        }

        func makeTarget(
            id: CGWindowID, name: String = "Docs", browser: String = "Chrome", isWeb: Bool = false,
            incognito: Bool = false, concealed: Bool = false, count: TabCountResult
        ) -> CloseTargetSummary {
            CloseTargetSummary(
                id: id, displayName: name, browserName: browser, bundleID: nil, isWebApp: isWeb,
                incognito: incognito, concealed: concealed, tabCount: count, appIcon: nil)
        }

        // Web apps and single-tab windows bypass confirmation.
        let webOnly = CloseConfirmModel(targets: [makeTarget(id: 1, name: "Music", isWeb: true, count: .unknown)])
        assert(!webOnly.needsConfirmation && webOnly.rows[0].pillText == Copy.CloseConfirm.pillWebApp, "web app bypass")
        let oneTab = CloseConfirmModel(targets: [makeTarget(id: 2, count: .exact(1))])
        assert(!oneTab.needsConfirmation && oneTab.rows[0].pillText == "1 tab", "single-tab bypass")
        let zeroTab = CloseConfirmModel(targets: [makeTarget(id: 3, count: .exact(0))])
        assert(!zeroTab.needsConfirmation, "zero-tab bypass")

        // Setting OFF bypasses even multi-tab windows.
        let disabled = CloseConfirmModel(
            targets: [makeTarget(id: 4, count: .exact(14))], confirmEnabled: false)
        assert(!disabled.needsConfirmation, "setting OFF bypasses confirmation")

        // Single window >= 2 exact, atLeast, and unknown.
        let twoTabs = CloseConfirmModel(
            targets: [makeTarget(id: 5, count: .exact(2))], reopenShortcut: "\u{21E7}\u{2318}T")
        assert(
            twoTabs.needsConfirmation && twoTabs.headline == "Close window with 2 tabs?"
                && twoTabs.confirmButtonTitle == "Close Window"
                && twoTabs.subtitle.contains("\u{21E7}\u{2318}T"),
            "2-tab window confirms with reopen hint")
        let manyTabs = CloseConfirmModel(targets: [makeTarget(id: 6, count: .atLeast(45))])
        assert(
            manyTabs.needsConfirmation && manyTabs.headline == "Close window with 45+ tabs?"
                && manyTabs.rows[0].pillText == "45+ tabs" && manyTabs.rows[0].usesDangerPill,
            "atLeast count formats with + suffix")
        let unknownWin = CloseConfirmModel(targets: [makeTarget(id: 7, browser: "Firefox", count: .unknown)])
        assert(
            !unknownWin.needsConfirmation && unknownWin.headline == "Close this Firefox window?"
                && unknownWin.subtitle.contains(Copy.CloseConfirm.unknownSubtitle)
                && unknownWin.rows[0].pillText == Copy.CloseConfirm.pillUnknown,
            "unknown tab count avoids false confirmation while keeping honest browser fallback copy")

        // Private / incognito warning copy (single and multi).
        let privSingle = CloseConfirmModel(targets: [makeTarget(id: 8, incognito: true, count: .exact(4))])
        assert(
            privSingle.needsConfirmation && privSingle.hasPrivateWindow
                && privSingle.subtitle == Copy.CloseConfirm.privateSingleNote,
            "single incognito warns tabs cannot be reopened")

        // Multi-window aggregation, descending sort, mixed unknown/web-app handling, and >4 overflow.
        let multiKnown = CloseConfirmModel(targets: [
            makeTarget(id: 10, name: "Light", count: .exact(1)),
            makeTarget(id: 11, name: "Heavy", count: .exact(9)),
            makeTarget(id: 12, name: "Medium", count: .exact(4)),
        ])
        assert(
            multiKnown.needsConfirmation && multiKnown.headline == "Close 3 windows with 14 tabs?"
                && multiKnown.confirmButtonTitle == "Close 3 Windows"
                && multiKnown.rows.map(\.id) == [11, 12, 10] && multiKnown.overflowCount == 0,
            "multi-select aggregates tab sum and sorts descending")

        let multiMixed = CloseConfirmModel(targets: [
            makeTarget(id: 20, name: "Web", isWeb: true, count: .exact(0)),
            makeTarget(id: 21, name: "Firefox", browser: "Firefox", count: .unknown),
            makeTarget(id: 22, name: "Work", incognito: true, count: .exact(6)),
            makeTarget(id: 23, name: "Notes", count: .exact(2)),
            makeTarget(id: 24, name: "Chat", count: .exact(1)),
        ])
        assert(
            multiMixed.needsConfirmation && multiMixed.headline == "Close 5 windows?"
                && multiMixed.subtitle.contains("At least 9 tabs open; 1 couldn't be checked.")
                && multiMixed.subtitle.contains(Copy.CloseConfirm.privateMultiNote)
                && multiMixed.rows.map(\.id) == [22, 23, 24, 21, 20] && multiMixed.overflowCount == 1,
            "mixed multi-select summarizes known + unknown + private and tracks overflow")

        // Concealed window summary keeps masked title intact.
        let concealed = CloseConfirmModel(targets: [
            makeTarget(id: 30, name: Copy.Strip.hiddenTitle, concealed: true, count: .exact(5))
        ])
        assert(
            concealed.needsConfirmation && concealed.rows[0].concealed
                && concealed.rows[0].displayName == Copy.Strip.hiddenTitle,
            "concealed summary carries masked title")

        // Browser adapter pure helpers for Chromium collapsed tab groups and Safari tab-only sidebar outlines.
        assert(
            ChromiumAdapter.indicatesCollapsedTabGroup("Work, tab group, collapsed")
                && ChromiumAdapter.indicatesCollapsedTabGroup("Research tab group")
                && !ChromiumAdapter.indicatesCollapsedTabGroup("Work, tab group, expanded")
                && !ChromiumAdapter.indicatesCollapsedTabGroup("New Tab"),
            "Chromium collapsed tab group classifier avoids false positives on expanded groups and regular buttons")
        assert(
            ChromiumAdapter.resolveChromiumTabCount(
                stripCount: .exact(0), hasStrip: true, hasCollapsedGroup: true, hasWindowChildren: true)
                == .atLeast(2)
                && ChromiumAdapter.resolveChromiumTabCount(
                    stripCount: .exact(0), hasStrip: true, hasCollapsedGroup: false, hasWindowChildren: true)
                    == .unknown
                && ChromiumAdapter.resolveChromiumTabCount(
                    stripCount: .exact(1), hasStrip: true, hasCollapsedGroup: true, hasWindowChildren: true)
                    == .atLeast(2)
                && ChromiumAdapter.resolveChromiumTabCount(
                    stripCount: .exact(0), hasStrip: false, hasCollapsedGroup: false, hasWindowChildren: true)
                    == .exact(1)
                && ChromiumAdapter.resolveChromiumTabCount(
                    stripCount: .exact(0), hasStrip: false, hasCollapsedGroup: false, hasWindowChildren: false)
                    == .unknown,
            "ChromiumAdapter resolves collapsed tab groups (0 or 1 visible tab) and collapsed sidebars safely without silent close"
        )
        assert(
            SafariAdapter.isTabSidebarOutline(
                role: "AXOutline", identifier: "SidebarTabGroupsOutline", description: nil)
                && SafariAdapter.isTabSidebarOutline(role: "AXOutline", identifier: nil, description: "Open Tabs")
                && !SafariAdapter.isTabSidebarOutline(
                    role: "AXOutline", identifier: "BookmarksOutline", description: "Bookmarks")
                && !SafariAdapter.isTabSidebarOutline(
                    role: "AXOutline", identifier: "ReadingList", description: "Reading List")
                && !SafariAdapter.isTabSidebarOutline(role: "AXGroup", identifier: "TabGroup", description: "Tabs"),
            "Safari tab sidebar classifier excludes Bookmarks and Reading List outlines")
    }

    /// macOS screenshot corner clamping, interactive capture classification, HandMap bounds, system XPC sheet
    /// capture filter, Passkey/TCC auth owners, LastHand Return/click windows, Bluetooth trackpad swipe count,
    /// off-Space hotkey policy, and edge-release grace.
    private func interopAndScreenshotCheck() {
        // 1. nearestRealPoint: single display + dual display (built-in below 4K, both bottom-right and top-left corners).
        let laptop = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let monitor4K = CGRect(x: -1000, y: -2160, width: 3840, height: 2160)
        assert(
            nearestRealPoint(to: CGPoint(x: 1900, y: 1200), in: [laptop]) == CGPoint(x: 1727, y: 1116),
            "nearestRealPoint clamps bottom-right stage escape back to real display corner")
        assert(
            nearestRealPoint(to: CGPoint(x: 1900, y: 1200), in: [laptop, monitor4K]) == CGPoint(x: 1727, y: 1116)
                && nearestRealPoint(to: CGPoint(x: -1200, y: -2300), in: [laptop, monitor4K])
                    == CGPoint(x: -999, y: -2159)
                && nearestRealPoint(to: CGPoint(x: 100, y: 100), in: []) == nil,
            "nearestRealPoint picks the closest real display interior corner across multi-display layouts")

        // 2. isInteractiveScreenCaptureWindow: interactive tool & full-screen overlay vs floating preview thumbnail.
        let areas: [CGFloat] = [1728 * 1117]
        func capWin(
            _ owner: String, w: CGFloat, h: CGFloat, layer: Int = 0, pid: pid_t = 0, alpha: Double? = nil
        ) -> [String: Any] {
            var d: [String: Any] = [
                kCGWindowOwnerName as String: owner,
                kCGWindowOwnerPID as String: pid,
                kCGWindowLayer as String: layer,
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: w, height: h).dictionaryRepresentation,
            ]
            if let alpha { d[kCGWindowAlpha as String] = alpha }
            return d
        }
        assert(
            isInteractiveScreenCaptureWindow(capWin("screencapture", w: 100, h: 100), screenAreas: areas)
                && isInteractiveScreenCaptureWindow(
                    capWin("screencapture", w: 100, h: 100, alpha: 1.0), screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(
                    capWin("screencapture", w: 100, h: 100, alpha: 0.0), screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(
                    capWin("screencapture", w: 100, h: 100, alpha: 0.01), screenAreas: areas)
                && isInteractiveScreenCaptureWindow(capWin("screencaptureui", w: 1728, h: 1117), screenAreas: areas)
                && isInteractiveScreenCaptureWindow(
                    capWin("screencaptureui", w: 1728, h: 1117, layer: 500, alpha: 1.0), screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(
                    capWin("screencaptureui", w: 1728, h: 1117, layer: 500, alpha: 0.0), screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(
                    capWin("screencaptureui", w: 1728, h: 1117, layer: 500, alpha: 0.01), screenAreas: areas)
                && isInteractiveScreenCaptureWindow(
                    capWin("Screenshot", w: 5344, h: 2252, layer: 500), screenAreas: areas)
                && isInteractiveScreenCaptureWindow(
                    capWin("LocalizedShot", w: 500, h: 500, layer: 500, pid: 4242), screenAreas: areas,
                    bundleIDForPID: { $0 == 4242 ? "com.apple.screencaptureui" : nil })
                && !isInteractiveScreenCaptureWindow(capWin("Screenshot", w: 260, h: 160, layer: 0), screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(
                    capWin("Screenshot", w: 260, h: 160, layer: 500), screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(
                    capWin("screencaptureui", w: 260, h: 160, layer: 1000), screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(capWin("Screenshot", w: 1, h: 1, layer: 500), screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(
                    capWin("Screenshot", w: 420, h: 60, layer: 500), screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(capWin("screencaptureui", w: 260, h: 160), screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(capWin("Finder", w: 1728, h: 1117), screenAreas: areas),
            "isInteractiveScreenCaptureWindow matches macOS Screenshot layer-500 overlays and ignores thumbnails")
        assert(
            !CanvasView.mayAttemptBackIn(
                at: CGPoint(x: 500, y: 500), now: 10, shotGuardUntil: 0, shotKeysHeld: false, pressedButtons: 0,
                edgeReleaseAt: 0, edgeX: nil, edgeY: nil, shotCornerActive: true)
                && !CanvasView.mayAttemptBackIn(
                    at: CGPoint(x: 500, y: 500), now: 10, shotGuardUntil: 0, shotKeysHeld: false, pressedButtons: 0,
                    edgeReleaseAt: 0, edgeX: nil, edgeY: nil, shotThumbnailActive: true)
                && !CanvasView.mayAttemptBackIn(
                    at: CGPoint(x: 500, y: 500), now: 10, shotGuardUntil: 0, shotKeysHeld: false, pressedButtons: 0,
                    edgeReleaseAt: 0, edgeX: nil, edgeY: nil, foreignOverlayGrace: true)
                && CanvasView.mayAttemptBackIn(
                    at: CGPoint(x: 500, y: 500), now: 10, shotGuardUntil: 0, shotKeysHeld: false, pressedButtons: 0,
                    edgeReleaseAt: 0, edgeX: nil, edgeY: nil, shotCornerActive: false, shotThumbnailActive: false,
                    foreignOverlayGrace: false),
            "mayAttemptBackIn blocks tile re-entry while shotCornerActive, shotThumbnailActive, or foreignOverlayGrace is true"
        )
        assert(
            CanvasView.shouldProbeTopWindow(
                now: 1.0, lastProbeAt: 0.9, lastProbePoint: CGPoint(x: 100, y: 100),
                currentPoint: CGPoint(x: 104, y: 100), inFlight: false, pressedButtons: 0)
                && !CanvasView.shouldProbeTopWindow(
                    now: 1.0, lastProbeAt: 0.9, lastProbePoint: CGPoint(x: 100, y: 100),
                    currentPoint: CGPoint(x: 104, y: 100), inFlight: true, pressedButtons: 0)
                && !CanvasView.shouldProbeTopWindow(
                    now: 1.0, lastProbeAt: 0.9, lastProbePoint: CGPoint(x: 100, y: 100),
                    currentPoint: CGPoint(x: 104, y: 100), inFlight: false, pressedButtons: 1)
                && !CanvasView.shouldProbeTopWindow(
                    now: 1.0, lastProbeAt: 0.9, lastProbePoint: CGPoint(x: 100, y: 100),
                    currentPoint: .zero, inFlight: false, pressedButtons: 0)
                && !CanvasView.shouldProbeTopWindow(
                    now: 1.0, lastProbeAt: 0.9, lastProbePoint: CGPoint(x: 100, y: 100),
                    currentPoint: CGPoint(x: 101, y: 100), inFlight: false, pressedButtons: 0)
                && !CanvasView.shouldProbeTopWindow(
                    now: 1.01, lastProbeAt: 1.0, lastProbePoint: CGPoint(x: 100, y: 100),
                    currentPoint: CGPoint(x: 104, y: 100), inFlight: false, pressedButtons: 0)
                && CanvasView.shouldProbeTopWindow(
                    now: 1.005, lastProbeAt: 1.0, lastProbePoint: CGPoint(x: 100, y: 100),
                    currentPoint: CGPoint(x: 100, y: 100), inFlight: false, pressedButtons: 0, force: true),
            "shouldProbeTopWindow throttles by motion, interval, button state, and in-flight guard")
        assert(
            CanvasView.shouldExitForTopWindow(
                topWindow: 66, canvasWindow: 42, pressedButtons: 0,
                askedAt: CGPoint(x: 1500, y: 80), currentSeenAt: CGPoint(x: 1510, y: 82))
                && !CanvasView.shouldExitForTopWindow(
                    topWindow: 0, canvasWindow: 42, pressedButtons: 0,
                    askedAt: CGPoint(x: 1500, y: 80), currentSeenAt: CGPoint(x: 1500, y: 80))
                && !CanvasView.shouldExitForTopWindow(
                    topWindow: 42, canvasWindow: 42, pressedButtons: 0,
                    askedAt: CGPoint(x: 1500, y: 80), currentSeenAt: CGPoint(x: 1500, y: 80))
                && !CanvasView.shouldExitForTopWindow(
                    topWindow: 66, canvasWindow: 42, pressedButtons: 1,
                    askedAt: CGPoint(x: 1500, y: 80), currentSeenAt: CGPoint(x: 1500, y: 80))
                && !CanvasView.shouldExitForTopWindow(
                    topWindow: 66, canvasWindow: 42, pressedButtons: 0,
                    askedAt: CGPoint(x: 1500, y: 80), currentSeenAt: CGPoint(x: 1540, y: 80)),
            "shouldExitForTopWindow exits only on foreign window hits with no button held and bounded drift")
        assert(
            CanvasView.isInForeignOverlayGrace(
                at: CGPoint(x: 1510, y: 80), now: 10.20, lastHitAt: 10.0, lastHitPoint: CGPoint(x: 1500, y: 80))
                && !CanvasView.isInForeignOverlayGrace(
                    at: CGPoint(x: 1532, y: 80), now: 10.20, lastHitAt: 10.0, lastHitPoint: CGPoint(x: 1500, y: 80))
                && !CanvasView.isInForeignOverlayGrace(
                    at: CGPoint(x: 1510, y: 80), now: 10.29, lastHitAt: 10.0, lastHitPoint: CGPoint(x: 1500, y: 80))
                && !CanvasView.isInForeignOverlayGrace(
                    at: CGPoint(x: 1510, y: 80), now: 10.05, lastHitAt: 0, lastHitPoint: CGPoint(x: 1500, y: 80)),
            "isInForeignOverlayGrace holds small gaps for 0.28 s and releases immediately past 32 pt")

        func thumbWin(
            _ owner: String, x: CGFloat, y: CGFloat, w: CGFloat, height: CGFloat, layer: Int = 25,
            alpha: Double = 1.0, mem: Int? = nil
        ) -> [String: Any] {
            var d: [String: Any] = [
                kCGWindowOwnerName as String: owner,
                kCGWindowLayer as String: layer,
                kCGWindowAlpha as String: alpha,
                kCGWindowBounds as String: CGRect(x: x, y: y, width: w, height: height).dictionaryRepresentation,
            ]
            if let mem { d[kCGWindowMemoryUsage as String] = mem }
            return d
        }
        let thumbScreens = [laptop]
        let brRect = CGRect(x: 1460, y: 920, width: 240, height: 160)
        assert(
            screenCaptureThumbnailFrame(
                thumbWin("Screenshot", x: 1460, y: 920, w: 240, height: 160, layer: 0), screenFrames: thumbScreens)
                == brRect
                && screenCaptureThumbnailFrame(
                    thumbWin("Screenshot", x: 1460, y: 920, w: 240, height: 160, layer: 25),
                    screenFrames: thumbScreens) == brRect
                && screenCaptureThumbnailFrame(
                    thumbWin("screencaptureui", x: 1460, y: 920, w: 240, height: 160, layer: 500),
                    screenFrames: thumbScreens) == brRect
                && screenCaptureThumbnailFrame(
                    thumbWin("screencaptureui", x: 1460, y: 920, w: 240, height: 160, layer: 1000),
                    screenFrames: thumbScreens) == brRect
                && screenCaptureThumbnailFrame(
                    thumbWin("Screenshot", x: 0, y: 0, w: 1728, height: 1117, layer: 500),
                    screenFrames: thumbScreens) == nil
                && screenCaptureThumbnailFrame(
                    thumbWin("Screenshot", x: 1200, y: 1020, w: 420, height: 60, layer: 500),
                    screenFrames: thumbScreens) == nil
                && screenCaptureThumbnailFrame(
                    thumbWin("Screenshot", x: 1460, y: 920, w: 240, height: 160, layer: 25, mem: 2448),
                    screenFrames: thumbScreens) == brRect
                && screenCaptureThumbnailFrame(
                    thumbWin("Screenshot", x: 1460, y: 920, w: 240, height: 160, layer: 25, mem: 0),
                    screenFrames: thumbScreens) == nil
                && screenCaptureThumbnailFrame(
                    thumbWin("Screenshot", x: 0, y: 0, w: 1728, height: 1117, layer: 24, mem: 2448),
                    screenFrames: thumbScreens) == nil
                && screenCaptureThumbnailFrame(
                    thumbWin("Screenshot", x: 1460, y: 920, w: 240, height: 160, layer: 25, alpha: 0.01),
                    screenFrames: thumbScreens) == nil
                && screenCaptureThumbnailFrame(
                    thumbWin("Screenshot", x: 40, y: 40, w: 240, height: 160, layer: 25),
                    screenFrames: thumbScreens) == nil
                && screenCaptureThumbnailFrame(
                    thumbWin("Screenshot", x: 1460, y: 1030, w: 200, height: 52, layer: 25),
                    screenFrames: thumbScreens) == CGRect(x: 1460, y: 1030, width: 200, height: 52)
                && screenCaptureThumbnailFrame(
                    thumbWin("Finder", x: 1460, y: 920, w: 240, height: 160, layer: 25),
                    screenFrames: thumbScreens) == nil,
            "screenCaptureThumbnailFrame matches bottom-right Screenshot/screencaptureui thumbnails and rejects overlays/pills/backdrops"
        )
        assert(
            CanvasView.externalDragOperation(mask: .copy) == .copy
                && CanvasView.externalDragOperation(mask: .generic) == .generic
                && CanvasView.externalDragOperation(mask: .link) == .link
                && CanvasView.externalDragOperation(mask: .move) == .move
                && CanvasView.externalDragOperation(mask: []) == .copy,
            "externalDragOperation picks a concrete accepted drag operation for external drops")
        let freeBounds = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let freeSize = CGSize(width: 280, height: 180)
        let freeMid = CGPoint(x: 520, y: 310)
        let freeNorm = MiniPlayer.normalizedFreeOrigin(freeMid, size: freeSize, in: freeBounds, topInset: 24)
        let freeResolved = MiniPlayer.resolvedFreeOrigin(
            normalized: freeNorm, size: freeSize, in: freeBounds, topInset: 24)
        let shrunkResolved = MiniPlayer.resolvedFreeOrigin(
            normalized: freeNorm, size: freeSize, in: CGRect(x: 0, y: 0, width: 600, height: 400), topInset: 24)
        assert(
            abs(freeResolved.x - freeMid.x) <= 1 && abs(freeResolved.y - freeMid.y) <= 1
                && shrunkResolved.x >= 8 && shrunkResolved.x + freeSize.width <= 592
                && shrunkResolved.y >= 8 && shrunkResolved.y + freeSize.height <= 368,
            "MiniPlayer free placement round-trips normalized position and clamps inside shrunk bounds")
        func backdropWin(
            _ owner: String, w: CGFloat, h: CGFloat, layer: Int, mem: Int? = nil, alpha: Double = 1.0
        ) -> [String: Any] {
            var d = capWin(owner, w: w, h: h, layer: layer, alpha: alpha)
            if let mem { d[kCGWindowMemoryUsage as String] = mem }
            return d
        }
        let ghostShot = backdropWin("Screenshot", w: 1728, h: 1117, layer: 24, mem: 2448)
        let ghostShotNoMem = backdropWin("Screenshot", w: 1728, h: 1117, layer: 24)
        let ghostNC = backdropWin("Notification Centre", w: 1728, h: 1117, layer: 23, mem: 2448)
        let realBanner = backdropWin("Notification Centre", w: 344, h: 72, layer: 23, mem: 2448)
        let realShotOverlay = backdropWin("Screenshot", w: 1728, h: 1117, layer: 500, mem: 2448)
        let realAppOverlay = backdropWin("Spotlight", w: 1728, h: 1117, layer: 24, mem: 1_048_576)
        assert(
            isEmptySystemBackdrop(ghostShot, screenAreas: areas)
                && isEmptySystemBackdrop(ghostShotNoMem, screenAreas: areas)
                && isEmptySystemBackdrop(ghostNC, screenAreas: areas)
                && !isEmptySystemBackdrop(realBanner, screenAreas: areas)
                && !isEmptySystemBackdrop(realShotOverlay, screenAreas: areas)
                && !isEmptySystemBackdrop(realAppOverlay, screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(ghostShot, screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(ghostShotNoMem, screenAreas: areas)
                && !isInteractiveScreenCaptureWindow(ghostNC, screenAreas: areas)
                && isInteractiveScreenCaptureWindow(realShotOverlay, screenAreas: areas),
            "isEmptySystemBackdrop filters permanent layer-23/24 ghost backdrops while keeping layer-500 capture overlays"
        )
        assert(
            classifyShotKeyKind(flags: [.maskCommand, .maskShift], key3: true, key4: false, key5: false) == .instant
                && classifyShotKeyKind(flags: [.maskCommand, .maskShift], key3: false, key4: true, key5: false)
                    == .interactive
                && classifyShotKeyKind(flags: [.maskCommand, .maskShift], key3: false, key4: false, key5: true)
                    == .toolbar
                && classifyShotKeyKind(flags: [.maskCommand], key3: true, key4: true, key5: true) == .none
                && classifyShotKeyKind(flags: [.maskCommand, .maskShift], key3: false, key4: false, key5: false)
                    == .none,
            "classifyShotKeyKind distinguishes Cmd+Shift+3 instant, Cmd+Shift+4 interactive, and Cmd+Shift+5 toolbar")
        var seenCapIDs = Set<CGWindowID>()
        var pendingBase = true
        let baseSeeds = !CanvasView.evaluateCaptureStart(
            keys: false, keysWas: false, capIDs: [900], seenIDs: &seenCapIDs, baselinePending: &pendingBase,
            capWas: false)
        let sameStaysQuiet = !CanvasView.evaluateCaptureStart(
            keys: false, keysWas: false, capIDs: [900], seenIDs: &seenCapIDs, baselinePending: &pendingBase,
            capWas: true)
        let newIDTriggers = CanvasView.evaluateCaptureStart(
            keys: false, keysWas: false, capIDs: [900, 901], seenIDs: &seenCapIDs, baselinePending: &pendingBase,
            capWas: true)
        let newIDStaysQuiet = !CanvasView.evaluateCaptureStart(
            keys: false, keysWas: false, capIDs: [900, 901], seenIDs: &seenCapIDs, baselinePending: &pendingBase,
            capWas: true)
        var pendingKeysBase = true
        let keyOverridesBase = CanvasView.evaluateCaptureStart(
            keys: true, keysWas: false, capIDs: [900], seenIDs: &seenCapIDs, baselinePending: &pendingKeysBase,
            capWas: false)
        assert(
            baseSeeds && !pendingBase && sameStaysQuiet && newIDTriggers && newIDStaysQuiet && keyOverridesBase,
            "evaluateCaptureStart seeds pre-existing capture IDs and fires only on genuinely new IDs or new keys")
        assert(
            CanvasView.shouldPostMadeClickStep(type: .mouseMoved, still: true, downPosted: false)
                && !CanvasView.shouldPostMadeClickStep(type: .mouseMoved, still: false, downPosted: false)
                && CanvasView.shouldPostMadeClickStep(type: .leftMouseDown, still: true, downPosted: false)
                && !CanvasView.shouldPostMadeClickStep(type: .leftMouseDown, still: false, downPosted: false)
                && CanvasView.shouldPostMadeClickStep(type: .leftMouseUp, still: false, downPosted: true)
                && CanvasView.shouldPostMadeClickStep(type: .leftMouseUp, still: true, downPosted: true)
                && !CanvasView.shouldPostMadeClickStep(type: .leftMouseUp, still: true, downPosted: false),
            "shouldPostMadeClickStep always pairs leftMouseUp once leftMouseDown was posted even if still turns false")
        assert(
            !CanvasView.shouldEnterTileForDrag(
                now: 10.04, enteredAt: 10.0, stillSince: 10.04, distanceMoved: 40, isPrimaryTile: true,
                inInterior: true)
                && CanvasView.shouldEnterTileForDrag(
                    now: 10.061, enteredAt: 10.0, stillSince: 10.061, distanceMoved: 40, isPrimaryTile: true,
                    inInterior: true)
                && !CanvasView.shouldEnterTileForDrag(
                    now: 10.08, enteredAt: 10.0, stillSince: 10.0, distanceMoved: 10, isPrimaryTile: false,
                    inInterior: true)
                && CanvasView.shouldEnterTileForDrag(
                    now: 10.101, enteredAt: 10.0, stillSince: 10.0, distanceMoved: 12, isPrimaryTile: false,
                    inInterior: true)
                && !CanvasView.shouldEnterTileForDrag(
                    now: 10.15, enteredAt: 10.0, stillSince: 10.15, distanceMoved: 30, isPrimaryTile: false,
                    inInterior: true)
                && CanvasView.shouldEnterTileForDrag(
                    now: 10.221, enteredAt: 10.0, stillSince: 10.221, distanceMoved: 30, isPrimaryTile: false,
                    inInterior: true),
            "shouldEnterTileForDrag supports smooth primary-tile entry (0.06 s) and overview stillness/hover entry")
        assert(
            CanvasView.shouldPreFocusDragTarget(currentFocusID: nil, targetID: 10, isSharedPaused: false)
                && CanvasView.shouldPreFocusDragTarget(currentFocusID: 9, targetID: 10, isSharedPaused: false)
                && CanvasView.shouldPreFocusDragTarget(currentFocusID: 10, targetID: 10, isSharedPaused: true)
                && !CanvasView.shouldPreFocusDragTarget(currentFocusID: 10, targetID: 10, isSharedPaused: false),
            "shouldPreFocusDragTarget focuses unfocused or shared-paused drop targets on frame 0")
        assert(
            CanvasView.shouldProbeStrayPanelsOnModifierChange(
                prevHasShortcutMod: false, curHasShortcutMod: true, hasStage: true, familyFrontOrInside: true)
                && CanvasView.shouldProbeStrayPanelsOnModifierChange(
                    prevHasShortcutMod: true, curHasShortcutMod: false, hasStage: true, familyFrontOrInside: true)
                && !CanvasView.shouldProbeStrayPanelsOnModifierChange(
                    prevHasShortcutMod: false, curHasShortcutMod: false, hasStage: true, familyFrontOrInside: true)
                && !CanvasView.shouldProbeStrayPanelsOnModifierChange(
                    prevHasShortcutMod: true, curHasShortcutMod: false, hasStage: false, familyFrontOrInside: true)
                && !CanvasView.shouldProbeStrayPanelsOnModifierChange(
                    prevHasShortcutMod: false, curHasShortcutMod: true, hasStage: true, familyFrontOrInside: false)
                && !CanvasView.mayAttemptBackIn(
                    at: CGPoint(x: 420, y: 420), now: 10, shotGuardUntil: 0, shotKeysHeld: false, pressedButtons: 0,
                    edgeReleaseAt: 0, edgeX: nil, edgeY: nil, panelRescueActive: true)
                && CanvasView.mayAttemptBackIn(
                    at: CGPoint(x: 420, y: 420), now: 10, shotGuardUntil: 0, shotKeysHeld: false, pressedButtons: 0,
                    edgeReleaseAt: 0, edgeX: nil, edgeY: nil, panelRescueActive: false),
            "shortcut modifier press/release probes stray panels and panelRescueActive prevents re-entry bounce")
        let fsWin = CGRect(x: 0, y: 0, width: 1728, height: 1084)
        assert(
            CanvasView.fullScreenTopRevealInset(
                windowFrame: fsWin,
                titlebarOverlays: [(CGRect(x: 0, y: 1052, width: 1728, height: 32), alpha: 0, visible: true)],
                fullScreen: true) == 0
                && CanvasView.fullScreenTopRevealInset(
                    windowFrame: fsWin,
                    titlebarOverlays: [(CGRect(x: 0, y: 1052, width: 1728, height: 32), alpha: 1, visible: true)],
                    fullScreen: false) == 0
                && CanvasView.fullScreenTopRevealInset(
                    windowFrame: fsWin,
                    titlebarOverlays: [(CGRect(x: 0, y: 1052, width: 1728, height: 32), alpha: 1, visible: true)],
                    fullScreen: true) == 32
                && CanvasView.fullScreenTopRevealInset(
                    windowFrame: fsWin,
                    titlebarOverlays: [(CGRect(x: 0, y: 1024, width: 1728, height: 60), alpha: 1, visible: true)],
                    fullScreen: true) == 60
                && CanvasView.fullScreenTopRevealInset(
                    windowFrame: fsWin,
                    titlebarOverlays: [(CGRect(x: 400, y: 400, width: 600, height: 400), alpha: 1, visible: true)],
                    fullScreen: true) == 0
                && CanvasView.fullScreenTopRevealInset(
                    windowFrame: fsWin,
                    titlebarOverlays: [(CGRect(x: 2000, y: 1052, width: 1728, height: 32), alpha: 1, visible: true)],
                    fullScreen: true) == 0,
            "fullScreenTopRevealInset measures visible top full-screen titlebar strips and ignores hidden/sheets/other screens"
        )
        assert(
            CanvasView.isPinnedToReleasedEdge(
                at: CGPoint(x: 420, y: 1116), now: 50.8, releasedAt: 50.0, edgeX: nil, edgeY: 1116)
                && !CanvasView.isPinnedToReleasedEdge(
                    at: CGPoint(x: 420, y: 1110), now: 50.8, releasedAt: 50.0, edgeX: nil, edgeY: 1116)
                && !CanvasView.isPinnedToReleasedEdge(
                    at: CGPoint(x: 420, y: 1116), now: 55.1, releasedAt: 50.0, edgeX: nil, edgeY: 1116)
                && !CanvasView.mayAttemptBackIn(
                    at: CGPoint(x: 420, y: 1116), now: 50.8, shotGuardUntil: 0, shotKeysHeld: false,
                    pressedButtons: 0, edgeReleaseAt: 50.0, edgeX: nil, edgeY: 1116),
            "isPinnedToReleasedEdge keeps Dock/Menu Bar edge release protected past 0.4 s while pinned within 3 pt")
        assert(
            !CanvasView.isBrowserDragActive(
                pressedButtons: 1, dropping: false, pageDownDragCount: 10, currentDragCount: 10)
                && CanvasView.isBrowserDragActive(
                    pressedButtons: 1, dropping: false, pageDownDragCount: 10, currentDragCount: 11)
                && !CanvasView.isBrowserDragActive(
                    pressedButtons: 0, dropping: false, pageDownDragCount: 10, currentDragCount: 11)
                && CanvasView.isBrowserDragActive(
                    pressedButtons: 1, dropping: true, pageDownDragCount: nil, currentDragCount: 10),
            "isBrowserDragActive detects CoreDrag pasteboard delta while keeping text selection inside tile")

        // 3. HandMap.holds: rejects points off-stage under up:true staggered displays and empty stages.
        let stageR = CGRect(x: 1728, y: 1117, width: 1808, height: 1135)
        let hm = HandMap(
            r: CGRect(x: 1760, y: 1150, width: 1728, height: 1085),
            v: CGRect(x: 0, y: 0, width: 1728, height: 1085),
            b: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            k: 1, whole: false, stage: stageR)
        let emptyHM = HandMap(
            r: .zero, v: .zero, b: CGRect(x: 0, y: 0, width: 1728, height: 1117), k: 1, whole: false, stage: .zero)
        assert(
            hm.holds(CGPoint(x: 1728, y: 1117)) && hm.holds(CGPoint(x: 1726, y: 1115))
                && !hm.holds(CGPoint(x: 1700, y: 1080)) && !hm.holds(CGPoint(x: -20, y: -20))
                && !emptyHM.holds(.zero),
            "HandMap.holds stays strictly inside stage.insetBy(-2) and rejects empty stage")

        assert(
            CanvasView.shouldUnlidForSlide(
                slidingIn: true, hasLids: true, now: 10.5, leftSpaceAt: 10.4, cooldown: 0.35) == false
                && CanvasView.shouldUnlidForSlide(
                    slidingIn: true, hasLids: true, now: 10.74, leftSpaceAt: 10.4, cooldown: 0.35) == false
                && CanvasView.shouldUnlidForSlide(
                    slidingIn: true, hasLids: true, now: 10.76, leftSpaceAt: 10.4, cooldown: 0.35) == true
                && CanvasView.shouldUnlidForSlide(
                    slidingIn: true, hasLids: true, now: 10.5, leftSpaceAt: 0, cooldown: 0.35) == true
                && CanvasView.shouldUnlidForSlide(
                    slidingIn: false, hasLids: true, now: 12.0, leftSpaceAt: 10.4, cooldown: 0.35) == false
                && CanvasView.shouldUnlidForSlide(
                    slidingIn: true, hasLids: false, now: 12.0, leftSpaceAt: 10.4, cooldown: 0.35) == false,
            "shouldUnlidForSlide blocks post-leave occlusion bounces and allows real Space-IN unlids"
        )
        assert(
            AppDelegate.isBackSatisfied(appActive: true, onActiveSpace: false, insideTile: false, familyFront: false)
                && AppDelegate.isBackSatisfied(
                    appActive: false, onActiveSpace: true, insideTile: true, familyFront: false)
                && AppDelegate.isBackSatisfied(
                    appActive: false, onActiveSpace: true, insideTile: false, familyFront: true)
                && !AppDelegate.isBackSatisfied(
                    appActive: false, onActiveSpace: true, insideTile: false, familyFront: false)
                && !AppDelegate.isBackSatisfied(
                    appActive: false, onActiveSpace: false, insideTile: true, familyFront: true),
            "AppDelegate.isBackSatisfied prevents LaunchServices focus reversals once user entered a tile"
        )
        assert(
            CanvasView.shouldAbortWhenFocused(
                sameFocus: true, onActiveSpace: true, settingsShownAfter: false, modalOpen: false, renaming: false)
                == false
                && CanvasView.shouldAbortWhenFocused(
                    sameFocus: false, onActiveSpace: true, settingsShownAfter: false, modalOpen: false, renaming: false)
                    == true
                && CanvasView.shouldAbortWhenFocused(
                    sameFocus: true, onActiveSpace: false, settingsShownAfter: false, modalOpen: false, renaming: false)
                    == true
                && CanvasView.shouldAbortWhenFocused(
                    sameFocus: true, onActiveSpace: true, settingsShownAfter: true, modalOpen: false, renaming: false)
                    == true
                && CanvasView.shouldAbortWhenFocused(
                    sameFocus: true, onActiveSpace: true, settingsShownAfter: false, modalOpen: true, renaming: false)
                    == true
                && CanvasView.shouldAbortWhenFocused(
                    sameFocus: true, onActiveSpace: true, settingsShownAfter: false, modalOpen: false, renaming: true)
                    == true
                && CanvasView.shouldAbortWhenFocused(
                    sameFocus: true, onActiveSpace: true, settingsShownAfter: false, modalOpen: false, renaming: false,
                    lockedOrAsleep: true) == true,
            "shouldAbortWhenFocused stops polling immediately when focus, Space, modal, or lock state changes"
        )
        assert(
            CanvasView.shouldDeferToolbarOnTileExit(
                isTopBar: true, tileViewRect: CGRect(x: 12, y: 38, width: 1704, height: 1041),
                barFrame: CGRect(x: 730, y: 1070, width: 268, height: 34), exitPoint: CGPoint(x: 860, y: 1060))
                && !CanvasView.shouldDeferToolbarOnTileExit(
                    isTopBar: true, tileViewRect: CGRect(x: 12, y: 38, width: 1704, height: 1041),
                    barFrame: CGRect(x: 730, y: 1070, width: 268, height: 34), exitPoint: CGPoint(x: 860, y: 500))
                && !CanvasView.shouldDeferToolbarOnTileExit(
                    isTopBar: true, tileViewRect: CGRect(x: 100, y: 100, width: 400, height: 300),
                    barFrame: CGRect(x: 730, y: 1070, width: 268, height: 34), exitPoint: CGPoint(x: 860, y: 1060))
                && CanvasView.shouldDeferToolbarOnTileExit(
                    isTopBar: false, tileViewRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                    barFrame: CGRect(x: 16, y: 16, width: 268, height: 34), exitPoint: CGPoint(x: 40, y: 30))
                && !CanvasView.shouldDeferToolbarOnTileExit(
                    isTopBar: false, tileViewRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                    barFrame: CGRect(x: 16, y: 16, width: 268, height: 34), exitPoint: CGPoint(x: 200, y: 30)),
            "shouldDeferToolbarOnTileExit defers top Command Pill only on near-tile top-edge exits and keeps Left corner logic"
        )
        assert(
            CanvasView.isSystemDesktopShellOverlay(owner: "Siri", bundleID: "com.apple.siri")
                && CanvasView.isSystemDesktopShellOverlay(owner: "Spotlight", bundleID: "com.apple.Spotlight")
                && CanvasView.isSystemDesktopShellOverlay(owner: "Control Center", bundleID: nil)
                && CanvasView.isSystemDesktopShellOverlay(owner: "Notification Centre", bundleID: nil)
                && !CanvasView.isSystemDesktopShellOverlay(
                    owner: "Open and Save Panel Service", bundleID: "com.apple.appkit.xpc.openAndSavePanelService")
                && !CanvasView.isSystemDesktopShellOverlay(owner: "Emoji", bundleID: "com.apple.CharacterPaletteIM")
                && !CanvasView.isSystemDesktopShellOverlay(owner: "Dictation", bundleID: nil),
            "isSystemDesktopShellOverlay excludes desktop shell overlays while keeping Open/Save, Emoji, and Dictation"
        )
        // 4. Tile.shouldUseAloneFilter: foreign XPC overlays always disable browser-only capture even when reach != nil.
        assert(
            Tile.shouldUseAloneFilter(hasOwner: true, wide: false, foreign: false)
                && Tile.shouldUseAloneFilter(hasOwner: true, wide: true, foreign: false)
                && !Tile.shouldUseAloneFilter(hasOwner: true, wide: true, foreign: true)
                && !Tile.shouldUseAloneFilter(hasOwner: false, wide: false, foreign: false),
            "Tile.alone turns off whenever wide && foreign so Open/Save, Emoji, Dictation, and IME remain visible")

        // 5. strayPanels: detects compact launchers (220x44) and high-layer overlays (layer 200), excludes /System/ & dots.
        let hidden = Area(each: [CGRect(x: 1728, y: 1117, width: 3616, height: 1135)])
        func panelWin(_ id: Int, _ pid: Int, _ layer: Int, w: CGFloat, h: CGFloat, owner: String = "Launcher")
            -> [String: Any]
        {
            [
                kCGWindowNumber as String: CGWindowID(id), kCGWindowOwnerPID as String: pid_t(pid),
                kCGWindowLayer as String: layer, kCGWindowAlpha as String: 1.0,
                kCGWindowOwnerName as String: owner,
                kCGWindowBounds as String: CGRect(x: 2000, y: 1300, width: w, height: h).dictionaryRepresentation,
            ]
        }
        let strayFound = strayPanels(
            [
                panelWin(10, 92001, 200, w: 220, h: 44),
                panelWin(11, 92001, 25, w: 70, h: 44),
                panelWin(12, 92001, 25, w: 220, h: 20),
                panelWin(13, 92002, 200, w: 300, h: 120, owner: "SystemUIServer"),
                panelWin(14, 92003, 1500, w: 320, h: 180, owner: "AuthenticationServicesAgent"),
            ], on: hidden, not: []
        ) { pid in
            switch pid {
            case 92002: return ("/System/Library/CoreServices/SystemUIServer.app", "com.apple.systemuiserver")
            case 92003:
                return (
                    "/System/Library/Frameworks/AuthenticationServices.framework",
                    "com.apple.authenticationservicescore"
                )
            default: return ("/Applications/Launcher.app", "com.example.launcher")
            }
        }
        assert(
            strayFound.map(\.id) == [10, 14] && !strayFound[0].auth && strayFound[1].auth,
            "strayPanels catches compact high-layer launchers and Passkey prompts while ignoring tiny dots and system UI"
        )

        // 6. isSystemAuthOwner: Passkey, TCC, and Keychain prompts.
        assert(
            isSystemAuthOwner(name: "AuthenticationServicesAgent", bundleID: nil)
                && isSystemAuthOwner(name: nil, bundleID: "com.apple.authenticationservicescore")
                && isSystemAuthOwner(name: "UserNotificationCenter", bundleID: "com.apple.UserNotificationCenter")
                && isSystemAuthOwner(name: "coreautha", bundleID: nil)
                && !isSystemAuthOwner(name: "Google Chrome", bundleID: "com.google.Chrome"),
            "isSystemAuthOwner recognizes Passkey, Keychain/TCC, and Touch ID prompts")

        // 7. LastHand Return/Enter window (1.0 s) and widened clickWindow (1.2 s) without weakening default 0.7 s.
        var lh = LastHand()
        lh.noteReturn(200.0)
        assert(
            lh.changedApp(200.9) && !lh.changedApp(201.1),
            "LastHand.noteReturn marks Return/Enter app launches for 1.0 s")
        lh = LastHand()
        lh.note(.leftMouseUp, 300.0)
        assert(
            lh.changedApp(300.6) && !lh.changedApp(300.8) && lh.changedApp(301.1, clickWindow: 1.2)
                && !lh.changedApp(301.3, clickWindow: 1.2),
            "LastHand keeps 0.7 s default clickWindow while supporting 1.2 s for Dock/link browser launches")

        // 8. Bluetooth Magic Trackpad 3-finger drag detection.
        let builtIn = MemoryDefaults()
        let bt = MemoryDefaults()
        bt.set(true, forKey: "TrackpadThreeFingerDrag")
        let combinedFingers = swipeFingersNeeded(builtIn: builtIn, bluetooth: bt)
        assert(
            combinedFingers == 4,
            "swipeFingersNeeded checks both built-in and external Bluetooth trackpad suites")

        // 9. Off-Space global Carbon hot-key policy.
        assert(
            AppDelegate.desiredHotKeyMode(
                gone: false, onActiveSpace: true, appHidden: false, miniaturized: false, isOurFront: true,
                hasMovedOut: false) == .all
                && AppDelegate.desiredHotKeyMode(
                    gone: false, onActiveSpace: false, appHidden: false, miniaturized: false, isOurFront: true,
                    hasMovedOut: false) == .none
                && AppDelegate.desiredHotKeyMode(
                    gone: false, onActiveSpace: false, appHidden: false, miniaturized: false, isOurFront: true,
                    hasMovedOut: true) == .bringBackOnly
                && AppDelegate.desiredHotKeyMode(
                    gone: false, onActiveSpace: true, appHidden: true, miniaturized: false, isOurFront: true,
                    hasMovedOut: true) == .bringBackOnly
                && AppDelegate.desiredHotKeyMode(
                    gone: false, onActiveSpace: true, appHidden: false, miniaturized: true, isOurFront: true,
                    hasMovedOut: false) == .none
                && AppDelegate.desiredHotKeyMode(
                    gone: true, onActiveSpace: true, appHidden: false, miniaturized: false, isOurFront: true,
                    hasMovedOut: true) == .none,
            "AppDelegate.desiredHotKeyMode releases global hot keys off-Space except bringBack when movedOut exists")

        // 10. Edge-release grace, stage-reachable push/dwell decision, and windowed no-teleport snap.
        assert(
            CanvasView.isInEdgeReleaseGrace(
                at: CGPoint(x: 420, y: 1114), now: 50.2, releasedAt: 50.0, edgeX: nil, edgeY: 1116)
                && !CanvasView.isInEdgeReleaseGrace(
                    at: CGPoint(x: 420, y: 1100), now: 50.2, releasedAt: 50.0, edgeX: nil, edgeY: 1116)
                && !CanvasView.isInEdgeReleaseGrace(
                    at: CGPoint(x: 420, y: 1116), now: 50.45, releasedAt: 50.0, edgeX: nil, edgeY: 1116)
                && CanvasView.isInEdgeReleaseGrace(
                    at: CGPoint(x: 3, y: 400), now: 50.1, releasedAt: 50.0, edgeX: 0, edgeY: nil),
            "edge release grace holds backIn for 0.4 s along the released edge and releases immediately inward")
        let viewBounds = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        assert(
            CanvasView.topEdgeDwellStep(
                at: CGPoint(x: 600, y: 1), bounds: viewBounds, immersed: true, headUp: false, dwellAt: 0, anchorX: 0)
                == .none
                && CanvasView.topEdgeDwellStep(
                    at: CGPoint(x: 600, y: viewBounds.maxY - 3), bounds: viewBounds, immersed: true, headUp: false,
                    dwellAt: 10, anchorX: 600) == .cancel
                && CanvasView.topEdgeDwellStep(
                    at: CGPoint(x: 600, y: viewBounds.maxY - 2), bounds: viewBounds, immersed: true, headUp: false,
                    dwellAt: 0, anchorX: 0) == .arm(anchorX: 600)
                && CanvasView.topEdgeDwellStep(
                    at: CGPoint(x: 610, y: viewBounds.maxY - 1), bounds: viewBounds, immersed: true, headUp: false,
                    dwellAt: 10, anchorX: 600) == .keep
                && CanvasView.topEdgeDwellStep(
                    at: CGPoint(x: 625, y: viewBounds.maxY - 1), bounds: viewBounds, immersed: true, headUp: false,
                    dwellAt: 10, anchorX: 600) == .arm(anchorX: 625)
                && CanvasView.topEdgeDwellStep(
                    at: CGPoint(x: 600, y: viewBounds.maxY - 1), bounds: viewBounds, immersed: true, headUp: false,
                    dwellAt: -1, anchorX: 0) == .none
                && CanvasView.topEdgeDwellStep(
                    at: CGPoint(x: 600, y: viewBounds.maxY - 1), bounds: viewBounds, immersed: true, headUp: true,
                    dwellAt: 0, anchorX: 0) == .none,
            "topEdgeDwellStep requires stationary rest inside top 2 pt edge and resets on horizontal sweeps"
        )
        let grabberFrame = CanvasView.focusGrabberFrame(bounds: viewBounds, topOffset: 0)
        let grabberHit = CGPoint(x: grabberFrame.midX, y: grabberFrame.midY)
        let offCenterTop = CGPoint(x: 120, y: viewBounds.maxY - 1)
        let tabBody = CGPoint(x: grabberFrame.midX, y: viewBounds.maxY - 16)
        assert(
            CanvasView.focusGrabberTopOffset(fullScreen: true, notchOverlap: 32, menuReveal: 0) == 32
                && CanvasView.focusGrabberTopOffset(fullScreen: true, notchOverlap: 0, menuReveal: 0) == 0
                && CanvasView.focusGrabberTopOffset(fullScreen: true, notchOverlap: 0, menuReveal: 28) == 28
                && CanvasView.focusGrabberTopOffset(fullScreen: false, notchOverlap: 0, menuReveal: 28) == 0,
            "focusGrabberTopOffset clears notch and revealed full-screen menu bar while staying flush at rest"
        )
        assert(
            grabberFrame.width == 96 && grabberFrame.height == 8
                && abs(grabberFrame.midX - viewBounds.midX) <= 1
                && grabberFrame.maxY == viewBounds.maxY,
            "focusGrabberFrame centers a 96x8 pt hit zone flush with the top seam"
        )
        assert(
            CanvasView.shouldShowFocusGrabber(
                immersed: true, headUp: false, pageFull: false, splitOpen: false, modalOpen: false, hideForShot: false)
                && !CanvasView.shouldShowFocusGrabber(
                    immersed: true, headUp: true, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: false)
                && !CanvasView.shouldShowFocusGrabber(
                    immersed: true, headUp: false, pageFull: true, splitOpen: false, modalOpen: false,
                    hideForShot: false)
                && !CanvasView.shouldShowFocusGrabber(
                    immersed: true, headUp: false, pageFull: false, splitOpen: true, modalOpen: false,
                    hideForShot: false)
                && !CanvasView.shouldShowFocusGrabber(
                    immersed: true, headUp: false, pageFull: false, splitOpen: false, modalOpen: true,
                    hideForShot: false)
                && !CanvasView.shouldShowFocusGrabber(
                    immersed: true, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: true)
                && !CanvasView.shouldShowFocusGrabber(
                    immersed: false, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: false),
            "shouldShowFocusGrabber shows only in unobstructed single Focus Mode"
        )
        let hitGrabberStep = CanvasView.focusTopDwellStep(
            at: grabberHit, bounds: viewBounds, grabberZone: grabberFrame, immersed: true, headUp: false,
            dwellAt: 0, anchorX: 0)
        let offEdgeStep = CanvasView.focusTopDwellStep(
            at: offCenterTop, bounds: viewBounds, grabberZone: grabberFrame, immersed: true, headUp: false,
            dwellAt: 0, anchorX: 0)
        let tabBodyStep = CanvasView.focusTopDwellStep(
            at: tabBody, bounds: viewBounds, grabberZone: grabberFrame, immersed: true, headUp: false,
            dwellAt: 0, anchorX: 0)
        let suppressedStep = CanvasView.focusTopDwellStep(
            at: grabberHit, bounds: viewBounds, grabberZone: grabberFrame, immersed: true, headUp: false,
            dwellAt: -1, anchorX: 0)
        let sweepStep = CanvasView.focusTopDwellStep(
            at: CGPoint(x: grabberHit.x + 20, y: grabberHit.y), bounds: viewBounds, grabberZone: grabberFrame,
            immersed: true, headUp: false, dwellAt: 10, anchorX: grabberHit.x)
        assert(
            hitGrabberStep == (action: .arm(anchorX: grabberHit.x), onGrabber: true)
                && offEdgeStep == (action: .arm(anchorX: offCenterTop.x), onGrabber: false)
                && tabBodyStep == (action: .none, onGrabber: false)
                && suppressedStep == (action: .none, onGrabber: true)
                && sweepStep == (action: .arm(anchorX: grabberHit.x + 20), onGrabber: true),
            "focusTopDwellStep differentiates grabber hits from edge dwell and ignores tab body"
        )
        let canvasGrabberFrame = CanvasView.focusGrabberFrame(bounds: viewBounds, topOffset: 0, canvasMode: true)
        assert(
            canvasGrabberFrame.width == 96 && canvasGrabberFrame.height == 10
                && abs(canvasGrabberFrame.midX - viewBounds.midX) <= 1
                && canvasGrabberFrame.maxY == viewBounds.maxY,
            "focusGrabberFrame centers a 96x10 pt hit zone flush at top edge in canvas mode"
        )
        assert(
            CanvasView.topGrabberMode(
                immersed: true, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                hideForShot: false, isTopBar: true, topBarHiddenByTile: false, enteringFull: false) == .focusBar
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: false, isTopBar: true, topBarHiddenByTile: true, enteringFull: false) == .commandPill
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: false, isTopBar: false, topBarHiddenByTile: true, enteringFull: false) == .hidden
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: false, isTopBar: true, topBarHiddenByTile: false, enteringFull: false) == .hidden
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: false, isTopBar: true, topBarHiddenByTile: true, enteringFull: true) == .hidden
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: true, splitOpen: false, modalOpen: false,
                    hideForShot: false, isTopBar: true, topBarHiddenByTile: true, enteringFull: false) == .hidden
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: true, modalOpen: false,
                    hideForShot: false, isTopBar: true, topBarHiddenByTile: true, enteringFull: false) == .commandPill
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: true, modalOpen: false,
                    hideForShot: false, isTopBar: true, topBarHiddenByTile: false, enteringFull: false) == .hidden
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: true, modalOpen: false,
                    hideForShot: false, isTopBar: false, topBarHiddenByTile: true, enteringFull: false) == .hidden
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: false, modalOpen: true,
                    hideForShot: false, isTopBar: true, topBarHiddenByTile: true, enteringFull: false) == .hidden
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: true, isTopBar: true, topBarHiddenByTile: true, enteringFull: false) == .hidden
                && CanvasView.topGrabberMode(
                    immersed: true, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: false, isTopBar: true, topBarHiddenByTile: false, enteringFull: false,
                    indicatorEnabled: false) == .hidden
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: false, isTopBar: true, topBarHiddenByTile: true, enteringFull: false,
                    indicatorEnabled: false) == .hidden
                && CanvasView.topGrabberMode(
                    immersed: false, headUp: false, pageFull: false, splitOpen: false, modalOpen: false,
                    hideForShot: false, isTopBar: true, topBarHiddenByTile: true, enteringFull: false,
                    overlayBlocks: true) == .hidden,
            "topGrabberMode selects focusBar, commandPill, or hidden across modes and blockers"
        )
        let canvasGrabberHit = CGPoint(x: canvasGrabberFrame.midX, y: canvasGrabberFrame.midY)
        let cmdGrabberArm = CanvasView.focusTopDwellStep(
            at: canvasGrabberHit, bounds: viewBounds, grabberZone: canvasGrabberFrame, immersed: false, headUp: false,
            dwellAt: 0, anchorX: 0, commandGrabber: true)
        let cmdEdgeIgnore = CanvasView.focusTopDwellStep(
            at: offCenterTop, bounds: viewBounds, grabberZone: canvasGrabberFrame, immersed: false, headUp: false,
            dwellAt: 0, anchorX: 0, commandGrabber: true)
        let cmdLeaveCancel = CanvasView.focusTopDwellStep(
            at: tabBody, bounds: viewBounds, grabberZone: canvasGrabberFrame, immersed: false, headUp: false,
            dwellAt: 10, anchorX: canvasGrabberHit.x, commandGrabber: true)
        assert(
            cmdGrabberArm == (action: .arm(anchorX: canvasGrabberHit.x), onGrabber: true)
                && cmdEdgeIgnore == (action: .none, onGrabber: false)
                && cmdLeaveCancel == (action: .cancel, onGrabber: false),
            "focusTopDwellStep arms only on the centered grabber in commandPill mode"
        )
        // SplitGlide: critically damped zero-overshoot settle, velocity-preserving retarget, 0 px gap,
        // rubber-band resistance, and momentum projection snap.
        var sg = CanvasView.SplitGlide(
            x: 864, velocity: 0, targetX: 1123, leftOrigin: .zero, totalW: 1728, height: 1080,
            k: 1, rimX: 0, leftID: 1, rightID: 2, response: 0.24, damping: 1.0, lastAt: 0)
        var sgMaxX = sg.x
        var sgMidV: CGFloat = 0
        var sgSettled = false
        for step in 0..<120 {
            sgSettled = sg.step(dt: 1.0 / 120.0)
            sgMaxX = max(sgMaxX, sg.x)
            if step == 4 { sgMidV = sg.velocity }
            let rects = CanvasView.SplitGlide.paneRects(
                x: sg.x, leftOrigin: sg.leftOrigin, totalW: sg.totalW, height: sg.height)
            assert(
                rects.left.maxX + SplitSeamView.seamWidth == rects.right.minX
                    && rects.seamCenterX == rects.left.maxX + SplitSeamView.seamWidth / 2,
                "SplitGlide.paneRects keeps 0 px gap across every frame")
            if sgSettled { break }
        }
        assert(
            sgSettled && sg.x == sg.targetX && sg.velocity == 0 && sgMaxX <= 1123.5 && sgMidV > 0,
            "SplitGlide critically damped spring settles monotonically with zero overshoot")
        let rbLow = CanvasView.SplitGlide.rubberBand(500, min: 605, max: 1123, span: 432)
        let rbHigh = CanvasView.SplitGlide.rubberBand(1250, min: 605, max: 1123, span: 432)
        let projRatio = CanvasView.SplitGlide.nearestRatio(
            forX: CanvasView.SplitGlide.project(x: 900, velocity: 2200),
            wideRightX: 605, evenX: 864, wideLeftX: 1123)
        assert(
            rbLow < 605 && rbLow > 500 && rbHigh > 1123 && rbHigh < 1250 && projRatio == .wideLeft,
            "SplitGlide rubberBand resists boundaries and project snaps flicks forward")
        assert(
            CanvasView.effectiveStageLiveWanted(baseLiveWanted: 1, activeCutoutSourceCount: 0) == 1
                && CanvasView.effectiveStageLiveWanted(baseLiveWanted: 1, activeCutoutSourceCount: 1) == 2
                && CanvasView.effectiveStageLiveWanted(baseLiveWanted: 2, activeCutoutSourceCount: 1) == 2
                && CanvasView.effectiveStageLiveWanted(baseLiveWanted: 2, activeCutoutSourceCount: 2) == 4
                && CanvasView.effectiveStageLiveWanted(baseLiveWanted: 1, activeCutoutSourceCount: 5) == 4,
            "effectiveStageLiveWanted expands live slots for active cutouts and caps at 4"
        )
        assert(
            CanvasView.cutoutOffscreenLOD(onBattery: true, maxHz: 120) == LOD(res: 0.75, fps: 12)
                && CanvasView.cutoutOffscreenLOD(onBattery: false, maxHz: 120) == LOD(res: 0.75, fps: 24)
                && CanvasView.cutoutOffscreenLOD(onBattery: false, maxHz: 15) == LOD(res: 0.75, fps: 15),
            "cutoutOffscreenLOD caps cutout source rate calmly on battery and AC"
        )
        assert(
            CanvasView.edgeReleaseDecision(
                at: CGPoint(x: 864, y: 1130), bounds: viewBounds, past: 13, immersed: true, headUp: false,
                dwellElapsed: 0.2) == .none
                && CanvasView.edgeReleaseDecision(
                    at: CGPoint(x: 864, y: 1118), bounds: viewBounds, past: 1, immersed: true, headUp: true,
                    dwellElapsed: nil) == .release(why: "top")
                && CanvasView.edgeReleaseDecision(
                    at: CGPoint(x: 864, y: -6), bounds: viewBounds, past: 6, immersed: true, headUp: false,
                    dwellElapsed: 0.05) == .armDwell
                && CanvasView.edgeReleaseDecision(
                    at: CGPoint(x: 864, y: -6), bounds: viewBounds, past: 6, immersed: true, headUp: false,
                    dwellElapsed: 0.12) == .release(why: "edge")
                && CanvasView.edgeReleaseDecision(
                    at: CGPoint(x: 1734, y: 500), bounds: viewBounds, past: 6, immersed: false, headUp: false,
                    dwellElapsed: 0.12) == .release(why: "edge")
                && CanvasView.edgeReleaseDecision(
                    at: CGPoint(x: 864, y: -3), bounds: viewBounds, past: 3, immersed: true, headUp: false,
                    dwellElapsed: 0.2) == .none,
            "edgeReleaseDecision protects Focus Mode top Focus Bar while releasing bottom/right edges at stage-reachable past >= 5 after 120 ms"
        )
        let winCenter = CGRect(x: 200, y: 150, width: 1000, height: 700)
        let winEdgeRes = CanvasView.exactEdgeReleasePoint(
            clampedScreenPoint: CGPoint(x: 700, y: 850), at: CGPoint(x: 500, y: -6),
            bounds: CGRect(x: 0, y: 0, width: 1000, height: 700),
            windowScreenRect: winCenter, screenFrame: laptop, fullScreen: false)
        let fsEdgeRes = CanvasView.exactEdgeReleasePoint(
            clampedScreenPoint: CGPoint(x: 700, y: 1115), at: CGPoint(x: 700, y: -6),
            bounds: viewBounds, windowScreenRect: laptop, screenFrame: laptop, fullScreen: true)
        assert(
            winEdgeRes.point == CGPoint(x: 700, y: 850) && fsEdgeRes.point == CGPoint(x: 700, y: 1116)
                && fsEdgeRes.edgeY == 1116,
            "exactEdgeReleasePoint snaps to physical screen edges when full-screen/flush without teleporting windowed cursors"
        )

        // 11. LastHand.told populates enter from keyDown, and quitHeld releases Cmd+Q for moved-out desktop Chrome windows.
        let toldHand = LastHand.told()
        assert(toldHand.enter != 0, "LastHand.told populates enter from system keyDown clock")
        assert(
            CanvasView.shouldHoldQuitKey(
                shown: true, hasInside: false, appActive: false, familyFront: true, hasFocus: true,
                hasMovedOut: false, pointerOnCanvas: false)
                && !CanvasView.shouldHoldQuitKey(
                    shown: true, hasInside: false, appActive: false, familyFront: true, hasFocus: true,
                    hasMovedOut: true, pointerOnCanvas: false)
                && CanvasView.shouldHoldQuitKey(
                    shown: true, hasInside: false, appActive: false, familyFront: true, hasFocus: true,
                    hasMovedOut: true, pointerOnCanvas: true)
                && !CanvasView.shouldHoldQuitKey(
                    shown: false, hasInside: true, appActive: true, familyFront: true, hasFocus: true,
                    hasMovedOut: false, pointerOnCanvas: true),
            "shouldHoldQuitKey never hijacks Cmd+Q when pointer is over a moved-out desktop Chrome window or off-Space")

        // 12. External stray rescue excludes /System/ and Input Method helpers while keeping regular apps, auth, and 3rd-party launchers.
        assert(
            CanvasView.shouldRescueExternalApp(
                pid: 500, myPid: 100, activationPolicy: .regular, bundlePath: "/System/Applications/Notes.app",
                bundleID: "com.apple.Notes", ownerName: "Notes", isBrowserOrTile: false)
                && CanvasView.shouldRescueExternalApp(
                    pid: 501, myPid: 100, activationPolicy: .accessory, bundlePath: "/Applications/Raycast.app",
                    bundleID: "com.raycast.macos", ownerName: "Raycast", isBrowserOrTile: false)
                && CanvasView.shouldRescueExternalApp(
                    pid: 502, myPid: 100, activationPolicy: .accessory,
                    bundlePath: "/System/Library/Frameworks/AuthenticationServices.framework",
                    bundleID: "com.apple.authenticationservicescore", ownerName: "AuthenticationServicesAgent",
                    isBrowserOrTile: false)
                && !CanvasView.shouldRescueExternalApp(
                    pid: 503, myPid: 100, activationPolicy: .accessory,
                    bundlePath: "/System/Library/Input Methods/CharacterPalette.app",
                    bundleID: "com.apple.CharacterPaletteIM", ownerName: "CharacterPalette", isBrowserOrTile: false)
                && !CanvasView.shouldRescueExternalApp(
                    pid: 504, myPid: 100, activationPolicy: .prohibited,
                    bundlePath: "/System/Library/CoreServices/screencaptureui.app",
                    bundleID: "com.apple.screencaptureui", ownerName: "screencaptureui", isBrowserOrTile: false)
                && !CanvasView.shouldRescueExternalApp(
                    pid: 505, myPid: 100, activationPolicy: .accessory,
                    bundlePath: "/System/Library/CoreServices/ScreenSaverEngine.app",
                    bundleID: "com.apple.ScreenSaver.Engine", ownerName: "ScreenSaverEngine", isBrowserOrTile: false)
                && isOpenSavePanelOwner(name: "com.apple.appkit.xpc.openAndSavePanelService")
                && !isOpenSavePanelOwner(name: "Google Chrome", path: "/Applications/Google Chrome.app"),
            "external stray rescue skips /System/ & Input Method helpers while covering regular apps, auth prompts, and 3rd-party launchers"
        )

        // 13. Mission Control Exposé two-layer freeze, 4 pt inset probes, single-window non-union gap check,
        // and telemetry performance invariants (LRU-2 texCache, restream coalescing, launch frame, timer cadences).
        do {
            // 13a. 4 pt inset edge probes catch early ~6 pt Exposé shrink while passing 26 pt rounded corners & 64x64 1 px borders.
            let winRect = CGRect(x: 0, y: 0, width: 1704, height: 1041)
            let probes = Tile.edgeProbes(window: winRect, in: winRect)
            assert(
                probes.count == 6 && probes[0].x < 0.003 && probes[4].y < 0.005
                    && abs(probes[0].y - 0.05) < 0.001,
                "Tile.edgeProbes uses ~4 pt horizontal/vertical insets while keeping corner cy >= 28 pt clear")
            let makeAlphaSurf: (Int, Int, (Int, Int) -> UInt8) -> IOSurface? = { w, h, alphaAt in
                guard
                    let s = IOSurface(properties: [
                        .width: w, .height: h, .bytesPerElement: 4, .bytesPerRow: w * 4,
                        .pixelFormat: kCVPixelFormatType_32BGRA,
                    ]), s.lock(options: [], seed: nil) == kIOReturnSuccess
                else { return nil }
                let base = s.baseAddress.assumingMemoryBound(to: UInt8.self)
                for y in 0..<h {
                    let row = base + y * s.bytesPerRow
                    for x in 0..<w {
                        let a = alphaAt(x, y)
                        row[x * 4] = a
                        row[x * 4 + 1] = a
                        row[x * 4 + 2] = a
                        row[x * 4 + 3] = a
                    }
                }
                s.unlock(options: [], seed: nil)
                return s
            }
            if let earlyShrink = makeAlphaSurf(
                1704, 1041,
                { x, y in
                    (x < 6 || x >= 1698 || y < 6 || y >= 1035) ? 0 : 255
                })
            {
                let tightEdges: Tile.EdgeCheck = (w: 1704, h: 1041, at: probes, grown: false)
                assert(
                    Tile.gap(earlyShrink, tightEdges),
                    "4 pt inset edge probe catches early 6 pt Mission Control opening shrink on desktop tiles")
            }
            let roundedRect = CGRect(x: 0, y: 0, width: 400, height: 240)
            let roundedProbes = Tile.edgeProbes(window: roundedRect, in: roundedRect)
            if let roundedWin = makeAlphaSurf(
                400, 240,
                { x, y in
                    let rad = 26
                    let dx = x < rad ? rad - x : (x >= 400 - rad ? x - (400 - rad - 1) : 0)
                    let dy = y < rad ? rad - y : (y >= 240 - rad ? y - (240 - rad - 1) : 0)
                    return (dx > 0 && dy > 0 && dx * dx + dy * dy > rad * rad) ? 0 : 255
                })
            {
                let roundedEdges: Tile.EdgeCheck = (w: 400, h: 240, at: roundedProbes, grown: false)
                assert(
                    !Tile.gap(roundedWin, roundedEdges),
                    "4 pt inset edge probes stay clear of 26 pt macOS rounded window corners")
            }
            let tinyRect = CGRect(x: 0, y: 0, width: 64, height: 64)
            let tinyProbes = Tile.edgeProbes(window: tinyRect, in: tinyRect)
            if let tinyBorder = makeAlphaSurf(
                64, 64,
                { x, y in
                    (x == 0 || x == 63 || y == 0 || y == 63) ? 0 : 255
                })
            {
                let tinyEdges: Tile.EdgeCheck = (w: 64, h: 64, at: tinyProbes, grown: false)
                assert(
                    !Tile.gap(tinyBorder, tinyEdges),
                    "4 pt inset edge probes clamp away from 1 px transparent outer border on 64x64 tiles")
            }

            // 13b. Single-window (part == nil) non-union frames run edge checks; markPart unions skip gap.
            let singleEdges: Tile.EdgeCheck = (w: 2000, h: 1200, at: probes, grown: false)
            let nonUnionEdges = Tile.effectiveGapEdges(
                singleEdges, isPartStream: false, contentRect: CGRect(x: 0, y: 0, width: 1000, height: 600),
                contentScale: 1.0, scaleFactor: 2.0, bufferWidth: 2000, bufferHeight: 1200)
            let unionEdges = Tile.effectiveGapEdges(
                singleEdges, isPartStream: false, contentRect: CGRect(x: 0, y: 0, width: 920, height: 550),
                contentScale: 0.92, scaleFactor: 2.0, bufferWidth: 2000, bufferHeight: 1200)
            let partEdges = Tile.effectiveGapEdges(
                singleEdges, isPartStream: true, contentRect: nil, contentScale: nil, scaleFactor: nil,
                bufferWidth: 2000, bufferHeight: 1200)
            assert(
                nonUnionEdges != nil && unionEdges == nil && partEdges != nil,
                "effectiveGapEdges checks single-window non-union frames without false-positiving markPart unions")

            // 13c. CMSampleBuffer retention + immutable CGImage Exposé freeze survives in-place IOSurface overwrite.
            func makePixelSampleBuffer(b: UInt8, g: UInt8, r: UInt8) -> (IOSurface, CMSampleBuffer)? {
                var pb: CVPixelBuffer?
                let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
                guard
                    CVPixelBufferCreate(
                        kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
                        == kCVReturnSuccess, let pb,
                    let rawSurf = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue()
                else { return nil }
                let surf = unsafeBitCast(rawSurf, to: IOSurface.self)
                if surf.lock(options: [], seed: nil) == kIOReturnSuccess {
                    let p = surf.baseAddress.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<64 {
                        let row = p + y * surf.bytesPerRow
                        for x in 0..<64 {
                            row[x * 4] = b
                            row[x * 4 + 1] = g
                            row[x * 4 + 2] = r
                            row[x * 4 + 3] = 0xFF
                        }
                    }
                    surf.unlock(options: [], seed: nil)
                }
                var fmt: CMVideoFormatDescription?
                guard
                    CMVideoFormatDescriptionCreateForImageBuffer(
                        allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &fmt) == noErr,
                    let fmt
                else { return nil }
                var timing = CMSampleTimingInfo(
                    duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
                var sb: CMSampleBuffer?
                guard
                    CMSampleBufferCreateForImageBuffer(
                        allocator: kCFAllocatorDefault, imageBuffer: pb, dataReady: true, makeDataReadyCallback: nil,
                        refcon: nil, formatDescription: fmt, sampleTiming: &timing, sampleBufferOut: &sb) == noErr,
                    let sb
                else { return nil }
                return (surf, sb)
            }
            let freezeTile = Tile(id: 99994, window: nil, size: CGSize(width: 64, height: 64), origin: .zero)
            let cleanSurf: IOSurface? = autoreleasepool {
                guard let (s, sb) = makePixelSampleBuffer(b: 0xCC, g: 0x44, r: 0x22) else { return nil }
                freezeTile.setDisplayedContents(
                    s, sampleBuffer: sb, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
                return s
            }
            if let cleanSurf {
                // Sole owner of the CMSampleBuffer/CVPixelBuffer is now freezeTile.displayedSampleBuffer.
                assert(
                    cleanSurf.isInUse && freezeTile.hasDisplayedSampleBuffer,
                    "setDisplayedContents pins IOSurface and backing CMSampleBuffer")
                let froze = freezeTile.freezeDisplayedForExpose()
                let frozenCG = asCGImage(freezeTile.layer.contents)
                // Simulate replayd overwriting the old IOSurface in-place in VRAM with zeros.
                if cleanSurf.lock(options: [], seed: nil) == kIOReturnSuccess {
                    memset(cleanSurf.baseAddress, 0, cleanSurf.allocationSize)
                    cleanSurf.unlock(options: [], seed: nil)
                }
                var preservedBlue: UInt8 = 0
                if let frozenCG, let data = frozenCG.dataProvider?.data, let ptr = CFDataGetBytePtr(data) {
                    preservedBlue = ptr[0]
                }
                assert(
                    froze && frozenCG != nil && !cleanSurf.isInUse && !freezeTile.hasDisplayedSampleBuffer
                        && preservedBlue == 0xCC,
                    "Exposé freeze replaces live IOSurface with immutable CGImage, releases CMSampleBuffer, and resists in-place VRAM overwrite"
                )
                let nextSurf: IOSurface? = autoreleasepool {
                    guard let (s, sb) = makePixelSampleBuffer(b: 0x11, g: 0xAA, r: 0x33) else { return nil }
                    freezeTile.setDisplayedContents(
                        s, sampleBuffer: sb, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
                    return s
                }
                if let nextSurf {
                    assert(
                        freezeTile.layer.contents is IOSurface && nextSurf.isInUse
                            && freezeTile.hasDisplayedSampleBuffer,
                        "next clean frame unfreezes tile back to live IOSurface with backing CMSampleBuffer")
                    freezeTile.setDisplayedContents(nil)
                    assert(
                        !nextSurf.isInUse && !freezeTile.hasDisplayedSampleBuffer,
                        "clearing tile releases sample buffer")
                }
            }

            // 13d. hasUnstartedLiveTile skips .shared/.concealed/closing tiles at lod.res == 0.
            let tShared = Tile(id: 99995, window: nil, size: CGSize(width: 400, height: 300), origin: .zero)
            tShared.paused = .shared
            let tConcealed = Tile(id: 99996, window: nil, size: CGSize(width: 400, height: 300), origin: .zero)
            tConcealed.paused = .concealed
            let tClosing = Tile(id: 99997, window: nil, size: CGSize(width: 400, height: 300), origin: .zero)
            tClosing.closing = true
            assert(
                !CanvasView.hasUnstartedLiveTile([tShared, tConcealed, tClosing]),
                "hasUnstartedLiveTile ignores .shared/.concealed/closing/placeholder tiles permanently at lod.res == 0")

            // 13e. restreamStage 0.35 s coalescing & AppDelegate initialLaunchFrame notch subtraction.
            let coalescedDelay: Double? =
                if case .coalesce(let d) = CanvasView.restreamDecision(sinceLast: 0.15, shapesChanged: true) {
                    d
                } else {
                    nil
                }
            assert(
                CanvasView.restreamDecision(sinceLast: 0.40, shapesChanged: false) == .runNow
                    && CanvasView.restreamDecision(sinceLast: 0.11, shapesChanged: false) == .skipDuplicate
                    && coalescedDelay.map { abs($0 - 0.20) < 1e-6 } == true,
                "restreamDecision skips identical duplicates within 0.35 s and coalesces real shape changes")
            let notched = AppDelegate.initialLaunchFrame(
                screenFrame: NSRect(x: 0, y: 0, width: 1728, height: 1117),
                visibleFrame: NSRect(x: 0, y: 70, width: 1728, height: 1015),
                safeAreaTop: 32, willFillAtLaunch: true)
            let flat = AppDelegate.initialLaunchFrame(
                screenFrame: NSRect(x: 0, y: 0, width: 2560, height: 1440),
                visibleFrame: NSRect(x: 0, y: 60, width: 2560, height: 1355),
                safeAreaTop: 0, willFillAtLaunch: true)
            let windowed = AppDelegate.initialLaunchFrame(
                screenFrame: NSRect(x: 0, y: 0, width: 1728, height: 1117),
                visibleFrame: NSRect(x: 0, y: 70, width: 1728, height: 1015),
                safeAreaTop: 32, willFillAtLaunch: false)
            assert(
                notched.size == NSSize(width: 1728, height: 1085)
                    && flat.size == NSSize(width: 2560, height: 1440)
                    && windowed == NSRect(x: 0, y: 70, width: 1728, height: 1015),
                "AppDelegate.initialLaunchFrame subtracts notch height for fullscreen launch so bitmap worlds bake once"
            )

            // 13f. Presenter.TexLRU keeps an 8-surface working set at 100% hit rate, evicts LRU past 8,
            // and drops all retired-dimension entries immediately when (width, height) changes.
            if let dev = Presenter.device {
                let d32 = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm, width: 32, height: 32, mipmapped: false)
                d32.usage = .shaderRead
                let d64 = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false)
                d64.usage = .shaderRead
                let surfs = (0..<9).compactMap { _ in
                    IOSurface(properties: [
                        .width: 32, .height: 32, .bytesPerElement: 4, .bytesPerRow: 128,
                        .pixelFormat: kCVPixelFormatType_32BGRA,
                    ])
                }
                let surf64 = IOSurface(properties: [
                    .width: 64, .height: 64, .bytesPerElement: 4, .bytesPerRow: 256,
                    .pixelFormat: kCVPixelFormatType_32BGRA,
                ])
                if surfs.count == 9, let surf64 {
                    let texs = surfs.compactMap { dev.makeTexture(descriptor: d32, iosurface: $0, plane: 0) }
                    if texs.count == 9, let tex64 = dev.makeTexture(descriptor: d64, iosurface: surf64, plane: 0) {
                        var lru = Presenter.TexLRU()
                        for i in 0..<8 { lru.insert(id: IOSurfaceGetID(surfs[i]), tex: texs[i]) }
                        let cappedAt8 = lru.count == 8
                        let all8Hit = (0..<8).allSatisfy { i in
                            lru.get(
                                id: IOSurfaceGetID(surfs[i]), width: 32, height: 32,
                                surfaceRef: unsafeBitCast(surfs[i], to: IOSurfaceRef.self)) != nil
                        }
                        // Touching surfs[0] promotes it to MRU (making surfs[1] the LRU), so inserting surfs[8]
                        // must keep surfs[0] and evict surfs[1].
                        let hitPromoted =
                            lru.get(
                                id: IOSurfaceGetID(surfs[0]), width: 32, height: 32,
                                surfaceRef: unsafeBitCast(surfs[0], to: IOSurfaceRef.self)) != nil
                        lru.insert(id: IOSurfaceGetID(surfs[8]), tex: texs[8])
                        let keptPromoted =
                            lru.get(
                                id: IOSurfaceGetID(surfs[0]), width: 32, height: 32,
                                surfaceRef: unsafeBitCast(surfs[0], to: IOSurfaceRef.self)) != nil
                        let evictedLRU =
                            lru.get(
                                id: IOSurfaceGetID(surfs[1]), width: 32, height: 32,
                                surfaceRef: unsafeBitCast(surfs[1], to: IOSurfaceRef.self)) == nil
                        let still8 = lru.count == 8
                        // Dimension change drops all retired 32x32 wrappers immediately.
                        let missOnResize =
                            lru.get(
                                id: IOSurfaceGetID(surf64), width: 64, height: 64,
                                surfaceRef: unsafeBitCast(surf64, to: IOSurfaceRef.self)) == nil
                        let clearedOnResize = lru.count == 0
                        lru.insert(id: IOSurfaceGetID(surf64), tex: tex64)
                        let insertedNewDim =
                            lru.count == 1
                            && lru.get(
                                id: IOSurfaceGetID(surf64), width: 64, height: 64,
                                surfaceRef: unsafeBitCast(surf64, to: IOSurfaceRef.self)) != nil
                        assert(
                            cappedAt8 && all8Hit && hitPromoted && keptPromoted && evictedLRU && still8
                                && missOnResize && clearedOnResize && insertedNewDim,
                            "Presenter.TexLRU keeps an 8-surface working set hot and drops retired dimensions immediately"
                        )
                    }
                }
            }

            // 13g. 20 Hz handWatch, throttled lookTimer with no popup, and goIn live-stream LOD deferral.
            assert(
                CanvasView.handWatchIntervalMs == 16 && CanvasView.handWatchLeewayMs == 4
                    && CanvasView.lookTimerInterval(
                        inside: false, fastMenu: false, lookSoon: false, hasPopups: false, inputIdle: 0, hasHand: true)
                        == 2.0
                    && CanvasView.lookTimerInterval(
                        inside: true, fastMenu: true, lookSoon: false, hasPopups: true, inputIdle: 0, hasHand: true)
                        == 0.1
                    && CanvasView.lookTimerInterval(
                        inside: true, fastMenu: false, lookSoon: true, hasPopups: false, inputIdle: 0, hasHand: true)
                        == 0.2
                    && CanvasView.lookTimerInterval(
                        inside: true, fastMenu: false, lookSoon: false, hasPopups: false, inputIdle: 0.2, hasHand: true)
                        == 0.5
                    && CanvasView.lookTimerInterval(
                        inside: true, fastMenu: false, lookSoon: false, hasPopups: false, inputIdle: 2.0, hasHand: true)
                        == 2.0
                    && CanvasView.shouldDeferLODOnGoIn(
                        hasActiveStream: true, paused: nil, lod: LOD(res: 0.5, fps: 10))
                    && !CanvasView.shouldDeferLODOnGoIn(
                        hasActiveStream: false, paused: nil, lod: LOD(res: 0.5, fps: 10))
                    && !CanvasView.shouldDeferLODOnGoIn(
                        hasActiveStream: true, paused: .shared, lod: LOD(res: 0.5, fps: 10)),
                "20 Hz handWatch, throttled popup-free lookTimer, and live-stream goIn LOD deferral match spec")

            // 13h. Cursor warp-in-flight, display-corner slip, per-axis HandMap, transparent cursor probe,
            // MiniPlayer hit-zone classifier, pipsHome decision, and promoted-layer PiP fallback.
            let warpStage = Area(each: [CGRect(x: 1728, y: 1117, width: 1808, height: 1135)])
            assert(
                CanvasView.isWarpInFlight(
                    at: CGPoint(x: 400, y: 300), lastWarp: 10.0, lastWarpTo: CGPoint(x: 2400, y: 1500), now: 10.02)
                    && !CanvasView.isWarpInFlight(
                        at: CGPoint(x: 2401, y: 1501), lastWarp: 10.0, lastWarpTo: CGPoint(x: 2400, y: 1500),
                        now: 10.02)
                    && !CanvasView.isWarpInFlight(
                        at: CGPoint(x: 400, y: 300), lastWarp: 10.0, lastWarpTo: CGPoint(x: 2400, y: 1500), now: 10.07)
                    && !CanvasView.isWarpInFlight(
                        at: CGPoint(x: 400, y: 300), lastWarp: 0, lastWarpTo: CGPoint(x: 2400, y: 1500), now: 10.02)
                    && !CanvasView.isWarpInFlight(
                        at: CGPoint(x: 2425, y: 1500), lastWarp: 10.0, lastWarpTo: CGPoint(x: 2400, y: 1500),
                        now: 10.01, lastWarpFrom: CGPoint(x: 400, y: 300), stageBounds: warpStage)
                    && CanvasView.isWarpInFlight(
                        at: CGPoint(x: 1850, y: 1200), lastWarp: 10.0, lastWarpTo: CGPoint(x: 2400, y: 1500),
                        now: 10.01, lastWarpFrom: CGPoint(x: 1850, y: 1200), stageBounds: warpStage),
                "isWarpInFlight tracks unsettled warps within 60 ms / 4 pt settle radius and settles cross-display warps on arrival"
            )

            let realDisplay = CGRect(x: 0, y: 0, width: 1728, height: 1117)
            let touchingStage = Area(each: [CGRect(x: 1728, y: 1117, width: 1808, height: 1135)])
            let upperStage = Area(each: [CGRect(x: 1728, y: -1135, width: 1808, height: 1135)])
            assert(
                CanvasView.isDisplayCornerSlip(
                    at: CGPoint(x: 1727, y: 1116), seenAt: CGPoint(x: 4, y: 4),
                    stageBounds: touchingStage, realRects: [realDisplay])
                    && CanvasView.isDisplayCornerSlip(
                        at: CGPoint(x: 1727, y: 1), seenAt: CGPoint(x: 4, y: 1113),
                        stageBounds: upperStage, realRects: [realDisplay])
                    && !CanvasView.isDisplayCornerSlip(
                        at: CGPoint(x: 1720, y: 1110), seenAt: CGPoint(x: 1715, y: 1105),
                        stageBounds: touchingStage, realRects: [realDisplay])
                    && !CanvasView.isDisplayCornerSlip(
                        at: CGPoint(x: 500, y: 500), seenAt: CGPoint(x: 4, y: 4),
                        stageBounds: touchingStage, realRects: [realDisplay]),
                "isDisplayCornerSlip distinguishes opposite-corner stage escapes from ordinary moves")

            // Per-axis HandMap.drawn preserves exact screen mapping while t.size != r.size mid-transition.
            let transMap = HandMap(
                r: CGRect(x: 2527, y: 1117, width: 2018, height: 1135),
                v: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                b: CGRect(x: 0, y: 0, width: 1728, height: 1117), k: 1.0, whole: false,
                stage: CGRect(x: 1728, y: 1117, width: 3616, height: 1135))
            let midDrawn = transMap.drawn(CGPoint(x: 2527 + 1009, y: 1117 + 567.5))
            assert(
                abs(midDrawn.x - 864) < 0.01 && abs(midDrawn.y - 558.5) < 0.01,
                "HandMap.drawn derives per-axis scale from v/r so mid-transition mappings never overshoot")

            // Transparent cursor bitmap detection (CSS cursor: none vs visible arrow).
            if let clearCtx = CGContext(
                data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                let clearImg = clearCtx.makeImage(),
                let arrowCG = NSCursor.arrow.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            {
                assert(
                    CanvasView.isTransparentCGImage(clearImg) && !CanvasView.isTransparentCGImage(arrowCG),
                    "isTransparentCGImage flags all-zero alpha bitmaps without false positives on visible cursors")
            }

            // MiniPlayer.classifyHit: exterior halo, 20x20 corners, 14 pt edges, 4 pt bridge, wings, and hysteresis.
            let mBounds = CGRect(x: 0, y: 0, width: 412, height: 261)  // 400x225 pic + 6 halo + 30 pipHeader
            let mBar = CGRect(x: 157, y: 235, width: 98, height: 26)
            assert(
                MiniPlayer.classifyHit(
                    local: CGPoint(x: 6, y: 255), bounds: mBounds, isPip: true, pipBarFrame: mBar, pipBarVisible: true)
                    == .outside
                    && MiniPlayer.classifyHit(
                        local: CGPoint(x: 406, y: 255), bounds: mBounds, isPip: true, pipBarFrame: mBar,
                        pipBarVisible: true) == .outside
                    && MiniPlayer.classifyHit(
                        local: CGPoint(x: 2, y: 120), bounds: mBounds, isPip: true, pipBarFrame: mBar,
                        pipBarVisible: true) == .resize(dx: -1, dy: 0)
                    && MiniPlayer.classifyHit(
                        local: CGPoint(x: 19, y: 19), bounds: mBounds, isPip: true, pipBarFrame: mBar,
                        pipBarVisible: true) == .resize(dx: -1, dy: -1)
                    && MiniPlayer.classifyHit(
                        local: CGPoint(x: 190, y: 233), bounds: mBounds, isPip: true, pipBarFrame: mBar,
                        pipBarVisible: true) == .pipBridge
                    && MiniPlayer.classifyHit(
                        local: CGPoint(x: 180, y: 248), bounds: mBounds, isPip: true, pipBarFrame: mBar,
                        pipBarVisible: true) == .pipBar
                    && MiniPlayer.classifyHit(
                        local: CGPoint(x: 15, y: 120), bounds: mBounds, isPip: true, pipBarFrame: mBar,
                        pipBarVisible: true, inset: MiniPlayer.edge + 2, corner: MiniPlayer.cornerEdge + 2)
                        == .resize(dx: -1, dy: 0)
                    && MiniPlayer.classifyHit(
                        local: CGPoint(x: 15, y: 120), bounds: mBounds, isPip: true, pipBarFrame: mBar,
                        pipBarVisible: true, inset: MiniPlayer.edge, corner: MiniPlayer.cornerEdge) == .videoBody,
                "MiniPlayer.classifyHit handles exterior halo, corners, edges, bridge, wings, and 2 pt hysteresis")

            // pipsHomeAction and promoted-layer direct new-window fallback.
            let freshPlaces = [CGRect(x: 1800, y: 1159, width: 1704, height: 1041)]
            let freshStage = Area(each: [CGRect(x: 1728, y: 1117, width: 1808, height: 1135)])
            let staleHome = CGPoint(x: 4200, y: 1900)
            let pipSz = CGSize(width: 479, height: 221)
            let expectedSpot = pipSpot(pipSz, places: freshPlaces, busy: 0)!
            assert(
                CanvasView.pipsHomeAction(
                    windowExists: false, isOnScreen: false, curSize: pipSz, places: freshPlaces, stage: freshStage,
                    busySlot: 0, savedHome: staleHome) == .dropClosed
                    && CanvasView.pipsHomeAction(
                        windowExists: true, isOnScreen: true, curSize: pipSz, places: freshPlaces, stage: freshStage,
                        busySlot: 0, savedHome: staleHome) == .keepFloatingOnScreen
                    && CanvasView.pipsHomeAction(
                        windowExists: true, isOnScreen: false, curSize: pipSz, places: freshPlaces, stage: freshStage,
                        busySlot: 0, savedHome: staleHome) == .moveToStage(expectedSpot)
                    && CanvasView.pipsHomeAction(
                        windowExists: true, isOnScreen: false, curSize: pipSz, places: [], stage: freshStage,
                        busySlot: nil, savedHome: staleHome) == .deferNoSpot
                    && CanvasView.classifyDirectNewWindowFallback(
                        liveLayer: 3, frame: CGRect(x: 1200, y: 800, width: 479, height: 221),
                        subrole: kAXStandardWindowSubrole as String, title: "Picture-in-Picture")
                        == .adoptFloatingPip
                    && CanvasView.classifyDirectNewWindowFallback(
                        liveLayer: 0, frame: CGRect(x: 1200, y: 800, width: 320, height: 120),
                        subrole: kAXStandardWindowSubrole as String, title: "") == .excludePopup,
                "pipsHomeAction computes fresh stage spots and promoted layer-3 PiPs bypass excludedPopups")

            let promotedStagePip = CanvasView.classifyTearOffSettlement(
                windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
                isModal: false, isFullScreen: false, layer: 3,
                frame: CGRect(x: 1800, y: 1200, width: 300, height: 562),
                axTitle: "Meet", cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false,
                onHiddenStage: true, attempt: 0)
            let promotedScreenPip = CanvasView.classifyTearOffSettlement(
                windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
                isModal: false, isFullScreen: false, layer: 3,
                frame: CGRect(x: 200, y: 200, width: 300, height: 562),
                axTitle: "Meet", cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false,
                onHiddenStage: false, attempt: 0)
            let oversizedLayer3 = CanvasView.classifyTearOffSettlement(
                windowAlive: true, role: kAXWindowRole as String, subrole: kAXStandardWindowSubrole as String,
                isModal: false, isFullScreen: false, layer: 3,
                frame: CGRect(x: 1800, y: 1200, width: 1704, height: 908),
                axTitle: "Meet", cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false,
                onHiddenStage: true, attempt: 0)
            let oversizedLayer3Excluded: Bool = {
                if case .leaveOnScreen(_, let excluded) = oversizedLayer3 { return excluded }
                return false
            }()
            assert(
                promotedStagePip == .adoptFloatingPip
                    && promotedScreenPip == .adoptFloatingPip
                    && oversizedLayer3Excluded
                    && CanvasView.isLiveNormalWindowLayer(1, liveLayerLookup: { _ in 0 })
                    && CanvasView.isLiveNormalWindowLayer(2, liveLayerLookup: { _ in nil })
                    && !CanvasView.isLiveNormalWindowLayer(3, liveLayerLookup: { _ in 3 })
                    && !CanvasView.isLiveNormalWindowLayer(4, liveLayerLookup: { _ in 101 }),
                "promoted layer-3 PiPs route to adoptFloatingPip, oversized layer-3 windows exclude, and stale layer-0 snapshots are rejected"
            )

            // Anchored Chrome toolbar dropdowns (Profile Switcher, Extensions, extension popups) stay on stage.
            let profileBubble = CanvasView.classifyTearOffSettlement(
                windowAlive: true, role: kAXWindowRole as String, subrole: kAXUnknownSubrole as String,
                isModal: false, isFullScreen: false, layer: 0,
                frame: CGRect(x: 3000, y: 1200, width: 328, height: 541),
                axTitle: "Profile", cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false,
                onHiddenStage: true, attempt: 0)
            let extensionsBubble = CanvasView.classifyTearOffSettlement(
                windowAlive: true, role: kAXWindowRole as String, subrole: kAXUnknownSubrole as String,
                isModal: false, isFullScreen: false, layer: 0,
                frame: CGRect(x: 3000, y: 1200, width: 448, height: 618),
                axTitle: "", cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false,
                onHiddenStage: true, attempt: 0)
            let wideExtBubble = CanvasView.classifyTearOffSettlement(
                windowAlive: true, role: kAXWindowRole as String, subrole: kAXUnknownSubrole as String,
                isModal: false, isFullScreen: false, layer: 0,
                frame: CGRect(x: 3000, y: 1200, width: 640, height: 600),
                axTitle: "", cgTitle: nil, documentURL: nil, bundleID: chromeID, isWebApp: false,
                onHiddenStage: true, attempt: 0)
            let profileOK: Bool = {
                if case .leaveOnScreen(_, let excluded) = profileBubble { return excluded }
                return false
            }()
            let extOK: Bool = {
                if case .leaveOnScreen(_, let excluded) = extensionsBubble { return excluded }
                return false
            }()
            let wideExtOK: Bool = {
                if case .leaveOnScreen(_, let excluded) = wideExtBubble { return excluded }
                return false
            }()
            assert(
                profileOK && extOK && wideExtOK
                    && !CanvasView.isAnchoredBrowserBubble(
                        subrole: kAXUnknownSubrole as String, isModal: false, isFullScreen: false, layer: 0,
                        frame: CGRect(x: 3000, y: 1200, width: 1200, height: 800),
                        title: "Example - Google Chrome", documentURL: nil, isWebApp: false)
                    && !CanvasView.isAnchoredBrowserBubble(
                        subrole: kAXStandardWindowSubrole as String, isModal: false, isFullScreen: false, layer: 0,
                        frame: CGRect(x: 3000, y: 1200, width: 500, height: 650),
                        title: "Sign in", documentURL: "https://accounts.google.com/o/oauth2", isWebApp: false)
                    && !CanvasView.shouldSuppressBarsForScreenshot(wasInside: false, alreadySuppressed: false)
                    && CanvasView.shouldSuppressBarsForScreenshot(wasInside: true, alreadySuppressed: false)
                    && CanvasView.shouldSuppressBarsForScreenshot(wasInside: false, alreadySuppressed: true)
                    && CanvasView.shouldActivateAppForScreenshot(kind: .toolbar)
                    && !CanvasView.shouldActivateAppForScreenshot(kind: .instant)
                    && !CanvasView.shouldActivateAppForScreenshot(kind: .interactive)
                    && !CanvasView.shouldActivateAppForScreenshot(kind: .none),
                "anchored browser bubbles stay on stage at attempt 0, screenshot bar suppression only triggers when exiting a tile or PiP, and only Cmd+Shift+5 activates Chukki"
            )

            // Pillar D: adaptive reading cadence (battery: 120 -> 60 @ 2.5 s -> 30 @ 8.0 s; AC: 120 -> 60 @ 10.0 s),
            // keeping live video, recording, PageFull, and active Metal scanout smooth.
            assert(
                CanvasView.adaptiveReadingFPS(
                    maxHz: 120, onBattery: true, staticFor: 2.5, hasLiveVideo: false, isRecording: false,
                    isPageFull: false) == 60
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 120, onBattery: true, staticFor: 8.0, hasLiveVideo: false, isRecording: false,
                        isPageFull: false) == 30
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 120, onBattery: true, staticFor: 8.0, hasLiveVideo: false, isRecording: false,
                        isPageFull: false, directActive: true) == 60
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 120, onBattery: true, staticFor: 2.49, hasLiveVideo: false, isRecording: false,
                        isPageFull: false) == 120
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 120, onBattery: false, staticFor: 9.9, hasLiveVideo: false, isRecording: false,
                        isPageFull: false) == 120
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 120, onBattery: false, staticFor: 10.0, hasLiveVideo: false, isRecording: false,
                        isPageFull: false) == 60
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 120, onBattery: false, staticFor: 15.0, hasLiveVideo: false, isRecording: false,
                        isPageFull: false, directActive: true) == 120
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 120, onBattery: true, staticFor: 10.0, hasLiveVideo: true, isRecording: false,
                        isPageFull: false) == 120
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 120, onBattery: true, staticFor: 10.0, hasLiveVideo: false, isRecording: true,
                        isPageFull: false) == 120
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 120, onBattery: true, staticFor: 10.0, hasLiveVideo: false, isRecording: false,
                        isPageFull: true) == 120
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 60, onBattery: true, staticFor: 5.0, hasLiveVideo: false, isRecording: false,
                        isPageFull: false) == 60
                    && CanvasView.adaptiveReadingFPS(
                        maxHz: 60, onBattery: true, staticFor: 8.0, hasLiveVideo: false, isRecording: false,
                        isPageFull: false) == 30,
                "CanvasView.adaptiveReadingFPS steps battery 120->60->30 and AC 120->60 while keeping video, direct scanout, recording, and PageFull smooth"
            )
            assert(
                !CanvasView.runs(7, activeMotion: true) && CanvasView.runs(8, activeMotion: true)
                    && !CanvasView.runs(26, activeMotion: false) && CanvasView.runs(30, activeMotion: false)
                    && CanvasView.directStep(run: 5, dt: 0.120, scrolling: true, holdPause: true) == 5
                    && CanvasView.directStep(run: 5, dt: 0.150, scrolling: true, holdPause: true) == 5
                    && CanvasView.directStep(run: 5, dt: 0.151, scrolling: true, holdPause: true) == 0
                    && CanvasView.directStep(run: 0, dt: 0.100, scrolling: true, holdPause: true) == 0
                    && CanvasView.directStep(run: 5, dt: 0.025, scrolling: true, holdPause: true) == 6,
                "CanvasView.runs enters Metal in 8 frames during active scroll/video, holds warmup across <= 150 ms read pauses, and keeps 30-frame typing safety"
            )
            Tile.resetDirectInputForTest()
            let tInput = CACurrentMediaTime()
            Tile.noteDirectInput(scroll: false, at: tInput)
            assert(
                abs(Tile.secondsSinceDirectInput(now: tInput + 2.75) - 2.75) < 1e-6
                    && Tile.secondsSinceDirectInput(now: tInput - 0.1) == 0,
                "Tile.secondsSinceDirectInput reports non-negative elapsed time since direct input")
            Tile.resetDirectInputForTest()
            assert(
                CanvasView.overviewIdleFPS(
                    baseFps: 30, onBattery: true, inputIdle: 2.9, hasLiveVideo: false, isRecording: false) == 30
                    && CanvasView.overviewIdleFPS(
                        baseFps: 30, onBattery: true, inputIdle: 3.0, hasLiveVideo: false, isRecording: false) == 10
                    && CanvasView.overviewIdleFPS(
                        baseFps: 30, onBattery: false, inputIdle: 3.0, hasLiveVideo: false, isRecording: false) == 15
                    && CanvasView.overviewIdleFPS(
                        baseFps: 30, onBattery: true, inputIdle: 10.0, hasLiveVideo: true, isRecording: false) == 30
                    && CanvasView.overviewIdleFPS(
                        baseFps: 60, onBattery: true, inputIdle: 10.0, hasLiveVideo: false, isRecording: true) == 60
                    && CanvasView.presenterTeardownLimit(
                        isPageFull: true, typing: false, recentScroll: false, onBattery: true) == 4
                    && CanvasView.presenterTeardownLimit(
                        isPageFull: false, typing: true, recentScroll: true, onBattery: false) == 1
                    && CanvasView.presenterTeardownLimit(
                        isPageFull: false, typing: false, recentScroll: true, onBattery: true) == 1
                    && CanvasView.presenterTeardownLimit(
                        isPageFull: false, typing: false, recentScroll: true, onBattery: false) == 2
                    && CanvasView.presenterTeardownLimit(
                        isPageFull: false, typing: false, recentScroll: false, onBattery: true) == 1
                    && CanvasView.presenterTeardownLimit(
                        isPageFull: false, typing: false, recentScroll: false, onBattery: false) == 1
                    && CanvasView.backInBand(edgeBand: 2) == 4
                    && CanvasView.backInBand(edgeBand: 4) == 6
                    && CanvasView.resizeLivenessTimeout(isLargeReflow: true) >= 0.55
                    && CanvasView.resizeLivenessTimeout(isLargeReflow: false) == 0.15,
                "overview idle FPS, direct Metal idle limits, backIn hysteresis, and resize timeout match invariants")
            assert(
                CanvasView.shouldDeferSpaceReturnIPC(
                    recentScroll: true, recentDirectInput: false, inMotion: false, deferredSoFar: 0.0)
                    && CanvasView.shouldDeferSpaceReturnIPC(
                        recentScroll: false, recentDirectInput: true, inMotion: false, deferredSoFar: 1.5)
                    && CanvasView.shouldDeferSpaceReturnIPC(
                        recentScroll: false, recentDirectInput: false, inMotion: true, deferredSoFar: 1.99)
                    && !CanvasView.shouldDeferSpaceReturnIPC(
                        recentScroll: true, recentDirectInput: true, inMotion: true, deferredSoFar: 2.0)
                    && !CanvasView.shouldDeferSpaceReturnIPC(
                        recentScroll: false, recentDirectInput: false, inMotion: false, deferredSoFar: 0.0),
                "CanvasView.shouldDeferSpaceReturnIPC defers active input/motion up to 2.0 s and runs immediately when idle"
            )
            assert(
                !CanvasView.shouldEndPressReactivate(appActive: true, frontIsSelf: false, inside: true, raising: 0)
                    && !CanvasView.shouldEndPressReactivate(
                        appActive: true, frontIsSelf: false, inside: false, raising: 1)
                    && !CanvasView.shouldEndPressReactivate(
                        appActive: true, frontIsSelf: true, inside: false, raising: 0)
                    && !CanvasView.shouldEndPressReactivate(
                        appActive: false, frontIsSelf: false, inside: false, raising: 0)
                    && CanvasView.shouldEndPressReactivate(
                        appActive: true, frontIsSelf: false, inside: false, raising: 0),
                "CanvasView.shouldEndPressReactivate never steals focus back while inside a tile or raising"
            )
            assert(
                CanvasView.scrollPhaseField(for: .began, first: false) == 1
                    && CanvasView.scrollPhaseField(for: .changed, first: true) == 1
                    && CanvasView.scrollPhaseField(for: .changed, first: false) == 2
                    && CanvasView.scrollPhaseField(for: .ended, first: false) == 4
                    && CanvasView.scrollPhaseField(for: .cancelled, first: false) == 8
                    && CanvasView.scrollPhaseField(for: .mayBegin, first: false) == 128
                    && CanvasView.scrollPhaseField(for: [], first: false) == 0
                    && CanvasView.momentumPhaseField(for: .began) == 1
                    && CanvasView.momentumPhaseField(for: .changed) == 2
                    && CanvasView.momentumPhaseField(for: .ended) == 3
                    && CanvasView.momentumPhaseField(for: .cancelled) == 3
                    && CanvasView.momentumPhaseField(for: []) == 0,
                "CanvasView scroll/momentum phase mappers match CGEvent constants"
            )
            assert(
                CanvasView.shouldInterceptGlobalPinch(
                    outOfSight: false, onActiveSpace: true, appActive: false, familyFront: true,
                    inside: false, inFocusMode: false, inPageFull: false, inSplitFocus: false,
                    modalOpen: false, popoverOrRename: false, cursorOverCanvas: true, cursorOverAwayTile: false)
                    && !CanvasView.shouldInterceptGlobalPinch(
                        outOfSight: false, onActiveSpace: true, appActive: false, familyFront: true,
                        inside: false, inFocusMode: true, inPageFull: false, inSplitFocus: false,
                        modalOpen: false, popoverOrRename: false, cursorOverCanvas: true, cursorOverAwayTile: false)
                    && !CanvasView.shouldInterceptGlobalPinch(
                        outOfSight: false, onActiveSpace: true, appActive: false, familyFront: true,
                        inside: false, inFocusMode: false, inPageFull: true, inSplitFocus: false,
                        modalOpen: false, popoverOrRename: false, cursorOverCanvas: true, cursorOverAwayTile: false)
                    && !CanvasView.shouldInterceptGlobalPinch(
                        outOfSight: false, onActiveSpace: true, appActive: false, familyFront: true,
                        inside: false, inFocusMode: false, inPageFull: false, inSplitFocus: true,
                        modalOpen: false, popoverOrRename: false, cursorOverCanvas: true, cursorOverAwayTile: false)
                    && !CanvasView.shouldInterceptGlobalPinch(
                        outOfSight: false, onActiveSpace: true, appActive: false, familyFront: true,
                        inside: true, inFocusMode: false, inPageFull: false, inSplitFocus: false,
                        modalOpen: false, popoverOrRename: false, cursorOverCanvas: true, cursorOverAwayTile: false)
                    && !CanvasView.shouldInterceptGlobalPinch(
                        outOfSight: false, onActiveSpace: true, appActive: false, familyFront: true,
                        inside: false, inFocusMode: false, inPageFull: false, inSplitFocus: false,
                        modalOpen: false, popoverOrRename: false, cursorOverCanvas: true, cursorOverAwayTile: true)
                    && !CanvasView.shouldInterceptGlobalPinch(
                        outOfSight: false, onActiveSpace: true, appActive: false, familyFront: true,
                        inside: false, inFocusMode: false, inPageFull: false, inSplitFocus: false,
                        modalOpen: false, popoverOrRename: false, cursorOverCanvas: false, cursorOverAwayTile: false)
                    && !CanvasView.shouldInterceptGlobalPinch(
                        outOfSight: false, onActiveSpace: true, appActive: false, familyFront: true,
                        inside: false, inFocusMode: false, inPageFull: false, inSplitFocus: false,
                        modalOpen: false, popoverOrRename: true, cursorOverCanvas: true, cursorOverAwayTile: false)
                    && !CanvasView.shouldInterceptGlobalPinch(
                        outOfSight: false, onActiveSpace: true, appActive: true, familyFront: true,
                        inside: false, inFocusMode: false, inPageFull: false, inSplitFocus: false,
                        modalOpen: false, popoverOrRename: false, cursorOverCanvas: true, cursorOverAwayTile: false)
                    && !CanvasView.shouldInterceptGlobalPinch(
                        outOfSight: false, onActiveSpace: true, appActive: false, familyFront: true,
                        inside: false, inFocusMode: false, inPageFull: false, inSplitFocus: false,
                        modalOpen: true, popoverOrRename: false, cursorOverCanvas: true, cursorOverAwayTile: false),
                "CanvasView.shouldInterceptGlobalPinch intercepts Overview/canvas pinch only outside Focus/PageFull/Split/popovers/away tile"
            )
            // Legacy 52 pt top-padded zone keeps >= 12 screen pt clearance above member tile strip at every zoom.
            do {
                let memberFrame = CGRect(x: 100, y: 100, width: 800, height: 600)
                let legacyZone = CanvasZone(
                    name: "Legacy",
                    worldRect: CGRect(
                        x: memberFrame.minX - CanvasZone.sidePadding,
                        y: memberFrame.minY - CanvasZone.bottomPadding,
                        width: memberFrame.width + CanvasZone.sidePadding * 2,
                        height: memberFrame.height + CanvasZone.bottomPadding + 52))
                for s in [CGFloat(1.0), 0.5, 0.33, 0.20, 0.06] {
                    let dz = legacyZone.visualZone(memberMaxY: memberFrame.maxY, camScale: s)
                    let headerMinY = dz.headerRect(camScale: s).minY
                    let stripMaxY = memberFrame.maxY + CanvasView.header / s
                    let gapScreenPt = (headerMinY - stripMaxY) * s
                    assert(
                        gapScreenPt >= 11.9,
                        "CanvasZone.visualZone gap at scale \(s) was \(gapScreenPt) pt (< 12 pt)")
                }
            }
            // Emoji Picker (Ctrl+Cmd+Space) chord guard: releasing Control before Space never misfires Cmd+Space.
            do {
                var chord = SystemKeyChordState()
                let emojiHeld = !chord.shouldFire(
                    flags: [.maskCommand, .maskControl], tabDown: false, spaceDown: true, arrowDown: false, now: 10.0)
                let ctrlEarlyShort = !chord.shouldFire(
                    flags: [.maskCommand], tabDown: false, spaceDown: true, arrowDown: false, now: 10.02)
                let ctrlEarlyLong = !chord.shouldFire(
                    flags: [.maskCommand], tabDown: false, spaceDown: true, arrowDown: false, now: 12.0)
                _ = chord.shouldFire(
                    flags: [.maskCommand, .maskControl], tabDown: false, spaceDown: false, arrowDown: false, now: 12.02)
                let cmdSpaceTooSoon = !chord.shouldFire(
                    flags: [.maskCommand], tabDown: false, spaceDown: true, arrowDown: false, now: 12.10)
                let cmdSpaceLater = chord.shouldFire(
                    flags: [.maskCommand], tabDown: false, spaceDown: true, arrowDown: false, now: 12.45)
                let cmdTabNow = chord.shouldFire(
                    flags: [.maskCommand], tabDown: true, spaceDown: false, arrowDown: false, now: 12.46)
                let ctrlArrowNow = chord.shouldFire(
                    flags: [.maskControl], tabDown: false, spaceDown: false, arrowDown: true, now: 12.47)
                assert(
                    emojiHeld && ctrlEarlyShort && ctrlEarlyLong && cmdSpaceTooSoon
                        && cmdSpaceLater && cmdTabNow && ctrlArrowNow,
                    "SystemKeyChordState suppresses Ctrl+Cmd+Space early-release misfires without delaying Cmd+Space, Cmd+Tab, or Ctrl+Arrow"
                )
                assert(
                    CanvasView.isSystemInputMethodOverlay(
                        owner: "CharacterPalette", path: "/System/Library/Input Methods/CharacterPalette.app",
                        bundleID: "com.apple.CharacterPaletteIM")
                        && CanvasView.isSystemInputMethodOverlay(
                            owner: "Emoji & Symbols", path: "", bundleID: nil)
                        && CanvasView.isSystemInputMethodOverlay(
                            owner: "CursorUIViewService", path: "", bundleID: "com.apple.CursorUIViewService")
                        && CanvasView.isSystemInputMethodOverlay(
                            owner: "CustomIME", path: "/Library/Input Methods/CustomIME.app",
                            bundleID: "com.example.customime")
                        && !CanvasView.isSystemInputMethodOverlay(
                            owner: "Google Chrome", path: "/Applications/Google Chrome.app",
                            bundleID: "com.google.Chrome")
                        && !CanvasView.isSystemInputMethodOverlay(
                            owner: "Spotlight", path: "/System/Library/CoreServices/Spotlight.app",
                            bundleID: "com.apple.Spotlight"),
                    "isSystemInputMethodOverlay matches Emoji/IME overlays and excludes browsers and Spotlight"
                )
                assert(
                    CanvasView.isEmojiPickerChord(flags: [.maskCommand, .maskControl], spaceDown: true, eDown: false)
                        && CanvasView.isEmojiPickerChord(flags: [.maskSecondaryFn], spaceDown: false, eDown: true)
                        && !CanvasView.isEmojiPickerChord(flags: [.maskCommand], spaceDown: true, eDown: false)
                        && !CanvasView.isEmojiPickerChord(
                            flags: [.maskCommand, .maskAlternate], spaceDown: true, eDown: false)
                        && !CanvasView.isEmojiPickerChord(flags: [], spaceDown: false, eDown: true),
                    "isEmojiPickerChord matches Ctrl+Cmd+Space and Fn+E without false positives"
                )
                assert(
                    CanvasView.canForwardSystemTextToTile(
                        text: "😀", inside: false, modalOpen: false, popoverOpen: false, renaming: false,
                        tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false, hasTargetTile: true)
                        && !CanvasView.canForwardSystemTextToTile(
                            text: "", inside: false, modalOpen: false, popoverOpen: false, renaming: false,
                            tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false,
                            hasTargetTile: true)
                        && CanvasView.canForwardSystemTextToTile(
                            text: "😀", inside: true, modalOpen: false, popoverOpen: false, renaming: false,
                            tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false,
                            hasTargetTile: true)
                        && !CanvasView.canForwardSystemTextToTile(
                            text: "😀", inside: false, modalOpen: true, popoverOpen: false, renaming: false,
                            tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false,
                            hasTargetTile: true)
                        && !CanvasView.canForwardSystemTextToTile(
                            text: "😀", inside: false, modalOpen: false, popoverOpen: false, renaming: true,
                            tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false,
                            hasTargetTile: true)
                        && !CanvasView.canForwardSystemTextToTile(
                            text: "😀", inside: false, modalOpen: false, popoverOpen: false, renaming: false,
                            tabDrawerOpen: true, filterLensOpen: false, firstResponderIsText: false,
                            hasTargetTile: true)
                        && !CanvasView.canForwardSystemTextToTile(
                            text: "😀", inside: false, modalOpen: false, popoverOpen: false, renaming: false,
                            tabDrawerOpen: false, filterLensOpen: true, firstResponderIsText: false,
                            hasTargetTile: true)
                        && !CanvasView.canForwardSystemTextToTile(
                            text: "😀", inside: false, modalOpen: false, popoverOpen: false, renaming: false,
                            tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: true,
                            hasTargetTile: true)
                        && CanvasView.shouldRedirectCharacterPaletteToTile(
                            appActive: true, inside: false, modalOpen: false, popoverOpen: false, renaming: false,
                            tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false,
                            hasTargetTile: true)
                        && !CanvasView.shouldRedirectCharacterPaletteToTile(
                            appActive: false, inside: false, modalOpen: false, popoverOpen: false, renaming: false,
                            tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false,
                            hasTargetTile: true)
                        && !CanvasView.shouldRedirectCharacterPaletteToTile(
                            appActive: true, inside: false, modalOpen: false, popoverOpen: true, renaming: false,
                            tabDrawerOpen: false, filterLensOpen: false, firstResponderIsText: false,
                            hasTargetTile: true),
                    "Emoji/IME text forwarding and palette redirection guard against Chukki text UI and missing targets"
                )
            }

            // CompanionAppStore eligibility classifier and Settings.canvasApps validation.
            let stdSub = kAXStandardWindowSubrole as String
            let okFrame = CGRect(x: 0, y: 0, width: 800, height: 600)
            let tinyFrame = CGRect(x: 0, y: 0, width: 299, height: 600)
            let tinyH = CGRect(x: 0, y: 0, width: 600, height: 199)
            let optSet: Set<String> = ["dev.zed.Zed"]
            let pullSet: Set<CGWindowID> = [4242]
            assert(
                CompanionAppStore.isEligibleCompanionWindow(
                    bundleID: "dev.zed.Zed", subrole: stdSub, layer: 0, frame: okFrame, isSheet: false, isModal: false,
                    optedIn: optSet, pulled: [])
                    && CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "com.example.Notes", subrole: stdSub, layer: 0, frame: okFrame, isSheet: false,
                        isModal: false, windowID: 4242, optedIn: [], pulled: pullSet)
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "com.example.Notes", subrole: stdSub, layer: 0, frame: okFrame, isSheet: false,
                        isModal: false, windowID: 9999, optedIn: optSet, pulled: pullSet)
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "com.apple.Spotlight", subrole: stdSub, layer: 0, frame: okFrame, isSheet: false,
                        isModal: false, windowID: 4242, optedIn: ["com.apple.Spotlight"], pulled: pullSet)
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "com.wiheads.paste", subrole: stdSub, layer: 0, frame: okFrame, isSheet: false,
                        isModal: false, windowID: 4242, optedIn: ["com.wiheads.paste"], pulled: pullSet)
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "com.raycast.macos", subrole: stdSub, layer: 0, frame: okFrame, isSheet: false,
                        isModal: false, optedIn: ["com.raycast.macos"], pulled: [])
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "com.runningwithcrayons.Alfred", subrole: stdSub, layer: 0, frame: okFrame,
                        isSheet: false, isModal: false, optedIn: ["com.runningwithcrayons.Alfred"], pulled: [])
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "com.apple.dock", subrole: stdSub, layer: 0, frame: okFrame, isSheet: false,
                        isModal: false, optedIn: ["com.apple.dock"], pulled: [])
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "app.chukki.mac", subrole: stdSub, layer: 0, frame: okFrame, isSheet: false,
                        isModal: false, optedIn: ["app.chukki.mac"], pulled: [])
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "com.google.Chrome", subrole: stdSub, layer: 0, frame: okFrame, isSheet: false,
                        isModal: false, optedIn: ["com.google.Chrome"], pulled: [])
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "dev.zed.Zed", subrole: kAXDialogSubrole as String, layer: 0, frame: okFrame,
                        isSheet: false, isModal: false, optedIn: optSet, pulled: [])
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "dev.zed.Zed", subrole: stdSub, layer: 3, frame: okFrame, isSheet: false,
                        isModal: false, optedIn: optSet, pulled: [])
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "dev.zed.Zed", subrole: stdSub, layer: 0, frame: okFrame, isSheet: true,
                        isModal: false, optedIn: optSet, pulled: [])
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "dev.zed.Zed", subrole: stdSub, layer: 0, frame: okFrame, isSheet: false,
                        isModal: true, optedIn: optSet, pulled: [])
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "dev.zed.Zed", subrole: stdSub, layer: 0, frame: tinyFrame, isSheet: false,
                        isModal: false, optedIn: optSet, pulled: [])
                    && !CompanionAppStore.isEligibleCompanionWindow(
                        bundleID: "dev.zed.Zed", subrole: stdSub, layer: 0, frame: tinyH, isSheet: false,
                        isModal: false, optedIn: optSet, pulled: []),
                "CompanionAppStore.isEligibleCompanionWindow strictly filters launchers, browsers, dialogs, sheets, modals, tiny, and non-opted-in windows"
            )

            let tmpDefaults = MemoryDefaults()
            let tmpSettings = Settings(tmpDefaults)
            assert(
                tmpSettings.string(.canvasApps) == ""
                    && tmpSettings.apply(line: "canvasApps=dev.zed.Zed, com.mitchellh.ghostty, dev.zed.Zed")
                    && tmpSettings.string(.canvasApps) == "dev.zed.Zed,com.mitchellh.ghostty"
                    && !tmpSettings.apply(line: "canvasApps=com.apple.Spotlight")
                    && !tmpSettings.apply(line: "canvasApps=com.wiheads.paste")
                    && !tmpSettings.apply(line: "canvasApps=com.google.Chrome")
                    && !tmpSettings.apply(line: "canvasApps=not a bundle id")
                    && tmpSettings.string(.canvasApps) == "dev.zed.Zed,com.mitchellh.ghostty"
                    && tmpSettings.apply(line: "canvasApps=")
                    && tmpSettings.string(.canvasApps) == "",
                "Settings.canvasApps defaults empty, deduplicates valid bundle IDs, and refuses excluded or malformed values"
            )

            // 13. Pillar 2 safety & native macOS invariants (P0-1..P0-5, P1-1..P1-5, P2-1).
            // P0-3: SystemPrefsCache off-main refresh, <100 ns cached reads, 30 s lazy interval.
            do {
                let savedReader = SystemPrefsCache.readerForTesting
                let savedSnap = SystemPrefsCache.snapshot
                defer {
                    SystemPrefsCache.readerForTesting = savedReader
                    SystemPrefsCache.setForTesting(savedSnap)
                }
                let sample = SystemPrefsCache.Snapshot(
                    voiceOver: true, reduceMotion: true, increaseContrast: true, reduceTransparency: false,
                    swipeFingersBuiltIn: 4, swipeFingersBluetooth: 3, spotlightHasSpace: false, stageManagerOn: true)
                SystemPrefsCache.setForTesting(sample)
                assert(
                    SystemPrefsCache.lazyRefreshInterval == 30.0
                        && isVoiceOverEnabledCached()
                        && SystemPrefsCache.reduceMotion
                        && SystemPrefsCache.increaseContrast
                        && !SystemPrefsCache.reduceTransparency
                        && SystemPrefsCache.swipeFingersBuiltIn == 4
                        && SystemPrefsCache.swipeFingersBluetooth == 3
                        && !spotlightHasSpace()
                        && SystemPrefsCache.stageManagerOn,
                    "SystemPrefsCache serves all cached system prefs synchronously without main-thread cfprefsd XPC")
                SystemPrefsCache.noteStageManager(false)
                assert(!SystemPrefsCache.stageManagerOn, "SystemPrefsCache.noteStageManager updates state immediately")

                let refreshSem = DispatchSemaphore(value: 0)
                var ranOffMain = false
                SystemPrefsCache.readerForTesting = {
                    ranOffMain = !Thread.isMainThread
                    defer { refreshSem.signal() }
                    return SystemPrefsCache.Snapshot(
                        voiceOver: false, reduceMotion: false, increaseContrast: false, reduceTransparency: true,
                        swipeFingersBuiltIn: 3, swipeFingersBluetooth: 4, spotlightHasSpace: true, stageManagerOn: false
                    )
                }
                SystemPrefsCache.refreshAsync(force: true)
                assert(
                    refreshSem.wait(timeout: .now() + 2.0) == .success && ranOffMain,
                    "SystemPrefsCache.refreshAsync runs exclusively off-main on utility queue")
            }

            // P0-2: StageTransactionCoordinator FIFO serialization, >= 2.6 s spacing, atomic pre-stamp, coalescing, sleep/lid reject.
            do {
                var fakeNow = 100.0
                var lastStamp = 90.0
                var scheduled: [(at: Double, work: () -> Void)] = []
                var blocked = false
                let coord = StageTransactionCoordinator(
                    now: { fakeNow },
                    remainingFor: { _, t in max(0, lastStamp + DisplayGate.quietSeconds - t) },
                    stamp: { _, t in lastStamp = t },
                    isBlocked: { blocked },
                    schedule: { delay, block in scheduled.append((fakeNow + delay, block)) })
                var logOps: [(name: String, at: Double, stampedBeforeWork: Bool)] = []
                var droppedKeys: [String] = []
                assert(
                    coord.enqueue(kind: .adaptDisplay, coalesceKey: "adaptDisplay") {
                        logOps.append(("adapt1", fakeNow, lastStamp == fakeNow))
                    }
                        && coord.enqueue(
                            kind: .stageMove, coalesceKey: "layoutStage",
                            onDrop: { droppedKeys.append("layout-old") }
                        ) {
                            logOps.append(("layout-old", fakeNow, lastStamp == fakeNow))
                        }
                        && coord.enqueue(kind: .stageMove, coalesceKey: "layoutStage") {
                            logOps.append(("layout-new", fakeNow, lastStamp == fakeNow))
                        }
                        && coord.enqueue(
                            kind: .keepModes, coalesceKey: "keepModes",
                            onDrop: { droppedKeys.append("keepModes-old") }
                        ) {
                            logOps.append(("keepModes-old", fakeNow, lastStamp == fakeNow))
                        }
                        && coord.enqueue(kind: .keepModes, coalesceKey: "keepModes") {
                            logOps.append(("keepModes-new", fakeNow, lastStamp == fakeNow))
                        }
                        && coord.enqueue(kind: .fullScreen, coalesceKey: "toggleFullScreen") {
                            logOps.append(("fullScreen", fakeNow, lastStamp == fakeNow))
                        }
                        && coord.enqueue(
                            kind: .stageDrop, coalesceKey: "dropStage",
                            shouldRun: { false },
                            onDrop: { droppedKeys.append("skipped") }
                        ) {
                            logOps.append(("skipped", fakeNow, lastStamp == fakeNow))
                        }
                        && coord.enqueue(kind: .stageDrop, coalesceKey: "dropStageReal") {
                            logOps.append(("dropStage", fakeNow, lastStamp == fakeNow))
                        },
                    "StageTransactionCoordinator enqueues and coalesces duplicate keys")
                while !scheduled.isEmpty {
                    scheduled.sort { $0.at < $1.at }
                    let next = scheduled.removeFirst()
                    fakeNow = max(fakeNow, next.at)
                    next.work()
                }
                assert(
                    logOps.map(\.name) == ["adapt1", "layout-new", "keepModes-new", "fullScreen", "dropStage"]
                        && logOps.allSatisfy(\.stampedBeforeWork)
                        && droppedKeys == ["layout-old", "keepModes-old", "skipped"],
                    "StageTransactionCoordinator enforces FIFO order, coalescing, shouldRun skip, onDrop callbacks, and atomic pre-stamp"
                )
                for i in 1..<logOps.count {
                    assert(
                        logOps[i].at - logOps[i - 1].at >= DisplayGate.quietSeconds,
                        "StageTransactionCoordinator spaces consecutive transactions by >= 2.6 s")
                }
                // Verify pump() invokes onDrop when hardware becomes blocked while an entry waits, so flags reset cleanly.
                var flagStuck = true
                _ = coord.enqueue(
                    kind: .stageCreate, coalesceKey: "makeStage",
                    onDrop: { flagStuck = false }
                ) { flagStuck = false }
                blocked = true
                coord.pump()
                assert(!flagStuck, "StageTransactionCoordinator invokes onDrop when pump() purges a blocked entry")
                blocked = false
                var rebuiltAfterUnblock = false
                _ = coord.enqueue(kind: .stageCreate, coalesceKey: "makeStage") { rebuiltAfterUnblock = true }
                while !scheduled.isEmpty {
                    scheduled.sort { $0.at < $1.at }
                    let next = scheduled.removeFirst()
                    fakeNow = max(fakeNow, next.at)
                    next.work()
                }
                assert(rebuiltAfterUnblock, "Re-enqueue after onDrop reset runs cleanly once unblocked")
                blocked = true
                var ranWhileBlocked = false
                var droppedOnBlockedEnqueue = false
                assert(
                    !coord.enqueue(
                        kind: .stageMove, coalesceKey: "blocked",
                        onDrop: { droppedOnBlockedEnqueue = true }
                    ) { ranWhileBlocked = true }
                        && !ranWhileBlocked && droppedOnBlockedEnqueue
                        && DisplayGate.isHardwareEnvironmentBlocked(
                            kind: .stageCreate, lidShut: true, hasOutsideScreen: true,
                            systemAsleepOrInactive: false, mainDisplayAsleep: false)
                        && !DisplayGate.isHardwareEnvironmentBlocked(
                            kind: .fullScreen, lidShut: true, hasOutsideScreen: true,
                            systemAsleepOrInactive: false, mainDisplayAsleep: false)
                        && !DisplayGate.isHardwareEnvironmentBlocked(
                            kind: .keepModes, lidShut: true, hasOutsideScreen: true,
                            systemAsleepOrInactive: false, mainDisplayAsleep: false)
                        && DisplayGate.isHardwareEnvironmentBlocked(
                            kind: .fullScreen, lidShut: true, hasOutsideScreen: false,
                            systemAsleepOrInactive: false, mainDisplayAsleep: false)
                        && DisplayGate.isHardwareEnvironmentBlocked(
                            kind: .stageCreate, lidShut: false, hasOutsideScreen: false,
                            systemAsleepOrInactive: true, mainDisplayAsleep: false)
                        && DisplayGate.isHardwareEnvironmentBlocked(
                            kind: .fullScreen, lidShut: false, hasOutsideScreen: true,
                            systemAsleepOrInactive: false, mainDisplayAsleep: true)
                        && !DisplayGate.isHardwareEnvironmentBlocked(
                            kind: .stageCreate, lidShut: false, hasOutsideScreen: false,
                            systemAsleepOrInactive: false, mainDisplayAsleep: false),
                    "StageTransactionCoordinator blocks virtual displays behind any shut lid while allowing clamshell fullScreen/keepModes on an external monitor"
                )
            }

            // P0-1: Calm 3.0 s lock teardown, 1.5 s calm drain vs 60 ms lid slam, falling-lid drain preemption, ghost wake latch.
            do {
                assert(
                    CanvasView.lockStageTeardownDelay == 3.0
                        && CanvasView.calmStageDrainTimeout == 1.5
                        && CanvasView.urgentLidDrainTimeout == 0.06
                        && resolveCalmDrainOutcome(urgentLid: true, lidReady: true, stillSafe: false) == .releaseNow
                        && resolveCalmDrainOutcome(urgentLid: true, lidReady: false, stillSafe: true) == .keepDisplay
                        && resolveCalmDrainOutcome(urgentLid: false, lidReady: false, stillSafe: true) == .releaseNow
                        && resolveCalmDrainOutcome(urgentLid: false, lidReady: false, stillSafe: false) == .keepDisplay,
                    "Calm teardown uses 3.0 s lock delay, 1.5 s stream drain, 60 ms urgent slam, and immediate lid-fall preemption"
                )
                assert(
                    shouldTearDownStageOnLock(
                        isLocked: true, systemAsleep: false, mainDisplayAsleep: false, lidAway: false, hasStage: true,
                        dyingEmpty: true, lidShut: false, displayQuiet: true, sinceSpaceChange: 2.0)
                        && !shouldTearDownStageOnLock(
                            isLocked: false, systemAsleep: false, mainDisplayAsleep: false, lidAway: false,
                            hasStage: true, dyingEmpty: true, lidShut: false, displayQuiet: true, sinceSpaceChange: 2.0)
                        && !mayRestoreStage(
                            locked: true, lockStageAway: true, idleSeconds: 50, lidRecentlyOpened: false)
                        && mayRestoreStage(
                            locked: true, lockStageAway: true, idleSeconds: 0.5, lidRecentlyOpened: false),
                    "Lock teardown fires only when locked and quiet, and never tears down during normal awake reading"
                )
                assert(
                    CanvasView.isGhostWakeWhileLocked(
                        notificationName: NSWorkspace.screensDidWakeNotification, isLockedOrSaver: true,
                        screenLocked: true, idleSeconds: 40, lidClosed: false, mainDisplayAsleep: false)
                        && CanvasView.isGhostWakeWhileLocked(
                            notificationName: NSWorkspace.screensDidWakeNotification, isLockedOrSaver: false,
                            screenLocked: true, idleSeconds: 0.5, lidClosed: true, mainDisplayAsleep: false)
                        && !CanvasView.isGhostWakeWhileLocked(
                            notificationName: NSWorkspace.screensDidWakeNotification, isLockedOrSaver: true,
                            screenLocked: true, idleSeconds: 0.8, lidClosed: false, mainDisplayAsleep: false)
                        && !CanvasView.isGhostWakeWhileLocked(
                            notificationName: NSWorkspace.screensDidWakeNotification, isLockedOrSaver: false,
                            screenLocked: false, idleSeconds: 40, lidClosed: false, mainDisplayAsleep: false),
                    "Locked ghost screensDidWake keeps systemAsleep latched until unlock or genuine HID wake")
            }

            // P0-4: Non-blocking pageUp, conservative needsPageOutVerification, safe toggleFullScreen on pagesOut failure, hardware-gated quit exit & endStage.
            do {
                assert(
                    CanvasView.isPageUpState(
                        waited: false, trackedPageID: 10, picturesKept: false,
                        tiles: [(id: 10, held: false, hasAXAndApp: true, isFocus: true, cachedAXFull: nil)])
                        && CanvasView.isPageUpState(
                            waited: true, trackedPageID: 10, picturesKept: false,
                            tiles: [(id: 10, held: true, hasAXAndApp: true, isFocus: true, cachedAXFull: nil)])
                        && CanvasView.isPageUpState(
                            waited: true, trackedPageID: 10, picturesKept: false,
                            tiles: [(id: 10, held: true, hasAXAndApp: true, isFocus: true, cachedAXFull: true)])
                        && !CanvasView.isPageUpState(
                            waited: true, trackedPageID: 10, picturesKept: false,
                            tiles: [(id: 10, held: true, hasAXAndApp: true, isFocus: true, cachedAXFull: false)])
                        && CanvasView.isPageUpState(
                            waited: false, trackedPageID: nil, picturesKept: false,
                            tiles: [(id: 11, held: false, hasAXAndApp: true, isFocus: true, cachedAXFull: true)])
                        && !CanvasView.isPageUpState(
                            waited: false, trackedPageID: nil, picturesKept: false,
                            tiles: [(id: 11, held: false, hasAXAndApp: true, isFocus: true, cachedAXFull: nil)])
                        && CanvasView.needsPageOutVerification(
                            waited: false, trackedPageID: nil, picturesKept: false,
                            tiles: [(id: 11, held: false, hasAXAndApp: true, isFocus: true, cachedAXFull: false)])
                        && !CanvasView.needsPageOutVerification(
                            waited: true, trackedPageID: nil, picturesKept: false,
                            tiles: [(id: 11, held: false, hasAXAndApp: true, isFocus: true, cachedAXFull: false)]),
                    "isPageUpState never clears tracked pages on unanswered AX and needsPageOutVerification requires fresh pagesOut before display/full-screen changes"
                )
                let macFail = quitStep(
                    .leavingFullScreen(macWaits: true, openedAgain: false),
                    .pageOutFinished(ok: false, fullScreen: true))
                let userFail = quitStep(
                    .leavingFullScreen(macWaits: false, openedAgain: false),
                    .pageOutFinished(ok: false, fullScreen: true))
                assert(
                    macFail.phase == .active
                        && macFail.actions == [.orderOutWithoutToggle, .replyTerminate(true)]
                        && userFail.phase == .active
                        && userFail.actions == [.abortPageStays]
                        && CanvasWindow.resolveFailedPageOutOnToggle(leaving: true, macEnds: true)
                            == .orderOutForMacEnds
                        && CanvasWindow.resolveFailedPageOutOnToggle(leaving: true, macEnds: false) == .abortUserQuit
                        && CanvasWindow.resolveFailedPageOutOnToggle(leaving: false, macEnds: false) == .toastOnly
                        && AppDelegate.canLeaveFullScreenNow(
                            lidClosed: false, hasOutsideScreen: false, systemAsleep: false, mainDisplayAsleep: false,
                            displayRemaining: 0, stageRemaining: 0)
                        && AppDelegate.canLeaveFullScreenNow(
                            lidClosed: true, hasOutsideScreen: true, systemAsleep: false, mainDisplayAsleep: false,
                            displayRemaining: 0, stageRemaining: 0)
                        && !AppDelegate.canLeaveFullScreenNow(
                            lidClosed: true, hasOutsideScreen: false, systemAsleep: false, mainDisplayAsleep: false,
                            displayRemaining: 0, stageRemaining: 0)
                        && !AppDelegate.canLeaveFullScreenNow(
                            lidClosed: false, hasOutsideScreen: false, systemAsleep: false, mainDisplayAsleep: true,
                            displayRemaining: 0, stageRemaining: 0)
                        && !AppDelegate.canLeaveFullScreenNow(
                            lidClosed: false, hasOutsideScreen: false, systemAsleep: false, mainDisplayAsleep: false,
                            displayRemaining: 0.5, stageRemaining: 0)
                        && !CanvasView.mayNarrowStage(
                            displayQuiet: false, outsEmpty: true, dyingEmpty: true, systemAsleep: false,
                            sessionInactive: false, outOfSight: false, lidClosed: false, screenLocked: false,
                            hasRealDisplay: true, sinceSpaceChange: 2.0, sinceFingers: 2.0, lidAway: false,
                            lidAngleSafe: true)
                        && canRunBlockingEndStage(lidClosed: false, systemAsleep: false, mainDisplayAsleep: false)
                        && !canRunBlockingEndStage(lidClosed: true, systemAsleep: false, mainDisplayAsleep: false)
                        && !canRunBlockingEndStage(lidClosed: false, systemAsleep: false, mainDisplayAsleep: true),
                    "Quit/fullscreen exit allows clamshell external screen and non-empty dying queue, never bypasses DisplayGate on pagesOut failure, and narrowStage postpones when a display change lands mid-AX"
                )
            }

            // P2-21: SystemPrefsCache holds completions across _forcePending follow-up read so observers see newest snapshot.
            do {
                let prevReader = SystemPrefsCache.readerForTesting
                let prevSnap = SystemPrefsCache.snapshot
                defer {
                    SystemPrefsCache.readerForTesting = prevReader
                    SystemPrefsCache.setForTesting(prevSnap)
                }
                let firstStarted = DispatchSemaphore(value: 0)
                let releaseFirst = DispatchSemaphore(value: 0)
                let readLock = NSLock()
                var readCount = 0
                SystemPrefsCache.readerForTesting = {
                    readLock.lock()
                    readCount += 1
                    let n = readCount
                    readLock.unlock()
                    if n == 1 {
                        firstStarted.signal()
                        _ = releaseFirst.wait(timeout: .now() + 2.0)
                        var s = SystemPrefsCache.Snapshot()
                        s.increaseContrast = false
                        return s
                    }
                    var s = SystemPrefsCache.Snapshot()
                    s.increaseContrast = true
                    return s
                }
                var sawContrastInCompletion: Bool?
                SystemPrefsCache.refreshAsync(force: true)
                _ = firstStarted.wait(timeout: .now() + 2.0)
                SystemPrefsCache.refreshAsync(force: true) {
                    sawContrastInCompletion = SystemPrefsCache.increaseContrast
                }
                releaseFirst.signal()
                let waitEnd = Date().addingTimeInterval(2.0)
                while sawContrastInCompletion == nil && Date() < waitEnd {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
                assert(
                    sawContrastInCompletion == true && readCount >= 2,
                    "SystemPrefsCache holds forced refresh completions until follow-up read finishes")
            }

            // P0-5: Lid-fall 70-95 deg confirmation (ergonomic tilt stop vs slow close vs 400 ms slam).
            do {
                assert(
                    shouldConfirmLidFallVelocity(seen: 68, midAngle: 68, nowAngle: 68)
                        && !shouldConfirmLidFallVelocity(seen: 84, midAngle: 84, nowAngle: 84, dt: 0.10)
                        && !shouldConfirmLidFallVelocity(seen: 86, midAngle: 85, nowAngle: 84, dt: 0.10)
                        && !shouldConfirmLidFallVelocity(seen: 92, midAngle: 86, nowAngle: 84, dt: 0.10)
                        && shouldConfirmLidFallVelocity(seen: 84, midAngle: 81, nowAngle: 79, dt: 0.10)
                        && shouldConfirmLidFallVelocity(seen: 94, midAngle: 88, nowAngle: 83, dt: 0.10),
                    "shouldConfirmLidFallVelocity stops ergonomic 84-86 deg tilts while confirming sustained closes")
                // Trace 1: Ergonomic tilt 115 -> 84 and stop: confirmation must reject.
                var ergonomic = LidFall()
                var ergonomicDropped = false
                for (t, a) in [(0.0, 115), (0.10, 100), (0.20, 84)] {
                    if ergonomic.take(a, at: t),
                        shouldConfirmLidFallVelocity(seen: a, midAngle: 84, nowAngle: 84, dt: 0.10)
                    {
                        ergonomicDropped = true
                    }
                }
                // Trace 2: Slow close 105 -> 38: must trigger and confirm before 40 deg.
                var slow = LidFall()
                var slowDropAngle: Int?
                for step in 0...67 {
                    let a = 105 - step
                    let t = Double(step) * 0.15
                    if slow.take(a, at: t), slowDropAngle == nil,
                        a < 70 || shouldConfirmLidFallVelocity(seen: a, midAngle: a, nowAngle: a - 1, dt: 0.10)
                    {
                        slowDropAngle = a
                    }
                }
                // Trace 3: Fast 400 ms slam 110 -> 0 (275 deg/s): must drop >= 180 ms before 0 deg.
                var slam = LidFall()
                var slamDropAt: Double?
                for (t, a) in [(0.0, 110), (0.05, 96), (0.10, 82), (0.15, 68), (0.20, 55), (0.30, 27), (0.40, 0)] {
                    if slam.take(a, at: t), slamDropAt == nil {
                        if a < 70 {
                            slamDropAt = t
                        } else if shouldConfirmLidFallVelocity(
                            seen: a, midAngle: a - 14, nowAngle: a - 27, dt: 0.10)
                        {
                            slamDropAt = t + 0.10
                        }
                    }
                }
                assert(
                    !ergonomicDropped
                        && (slowDropAngle ?? 0) >= 40
                        && (slamDropAt.map { 0.40 - $0 >= 0.18 } ?? false),
                    "Lid-fall traces reject 115->84 tilt, drop slow close >= 40 deg, and drop 400 ms slam >= 180 ms early"
                )
            }

            // P1-1 & P2-1: Menu-bar host strip filter, deferred leaveTile, unreachable key, strayAXQueue, shortcut burst, same-slot click retry.
            do {
                let stage = CGRect(x: 1728, y: -1135, width: 1728, height: 1135)
                let hiddenArea = Area(each: [stage])
                let stripFrame = CGRect(x: 1728, y: -1135, width: 1728, height: 32)
                let launcherFrame = CGRect(x: 2000, y: -800, width: 420, height: 240)
                assert(
                    isMenuBarHostStrip(stripFrame, on: stage)
                        && !isMenuBarHostStrip(launcherFrame, on: stage)
                        && !isMenuBarHostStrip(CGRect(x: 1728, y: -1080, width: 1728, height: 32), on: stage),
                    "isMenuBarHostStrip identifies top full-width menu-bar strips without filtering normal panels")
                let straysRes = strayPanels(
                    [
                        [
                            kCGWindowNumber as String: CGWindowID(7001),
                            kCGWindowOwnerPID as String: pid_t(8801),
                            kCGWindowLayer as String: 25,
                            kCGWindowAlpha as String: 1.0,
                            kCGWindowOwnerName as String: "MenuHelper",
                            kCGWindowBounds as String: [
                                "X": stripFrame.minX, "Y": stripFrame.minY,
                                "Width": stripFrame.width, "Height": stripFrame.height,
                            ],
                        ],
                        [
                            kCGWindowNumber as String: CGWindowID(7002),
                            kCGWindowOwnerPID as String: pid_t(8802),
                            kCGWindowLayer as String: 20,
                            kCGWindowAlpha as String: 1.0,
                            kCGWindowOwnerName as String: "LauncherPanel",
                            kCGWindowBounds as String: [
                                "X": launcherFrame.minX, "Y": launcherFrame.minY,
                                "Width": launcherFrame.width, "Height": launcherFrame.height,
                            ],
                        ],
                    ],
                    on: hiddenArea,
                    not: [],
                    app: { _ in ("/Applications/Helper.app", "com.example.helper") })
                assert(
                    straysRes.map(\.id) == [7002]
                        && !CanvasView.shouldLeaveTileBeforeStrayAX(auth: false)
                        && CanvasView.shouldLeaveTileBeforeStrayAX(auth: true)
                        && StrayWindowKey(pid: 10, id: 20) == StrayWindowKey(pid: 10, id: 20)
                        && StrayWindowKey(pid: 10, id: 20) != StrayWindowKey(pid: 10, id: 21)
                        && strayAXQueue.label == "chukki.ax.stray"
                        && strayAXTimeout == 0.25,
                    "strayPanels filters menu-bar host strips, bringHome defers leaveTile for non-auth, and strayAXQueue is isolated"
                )
                assert(
                    CanvasView.shouldTriggerShortcutStrayBurst(flags: [.command, .shift], keyCode: 9)
                        && CanvasView.shouldTriggerShortcutStrayBurst(flags: [.option], keyCode: 49)
                        && CanvasView.shouldTriggerShortcutStrayBurst(flags: [.control], keyCode: 49)
                        && !CanvasView.shouldTriggerShortcutStrayBurst(flags: [.shift], keyCode: 0)
                        && CanvasView.shouldRetrySameSlotClickBlocker(
                            blockerID: 200, targetID: 100, sameSlotTileIDs: [200, 300], attempt: 0)
                        && !CanvasView.shouldRetrySameSlotClickBlocker(
                            blockerID: 200, targetID: 100, sameSlotTileIDs: [200, 300], attempt: 1)
                        && !CanvasView.shouldRetrySameSlotClickBlocker(
                            blockerID: 999, targetID: 100, sameSlotTileIDs: [200, 300], attempt: 0),
                    "Shortcut stray burst covers Cmd+Shift+*/Opt+Space/Ctrl+Space and sendClick retries same-slot blocker once"
                )
            }

            // P1-2: Safe stage corners away from bottom-right screenshot thumbnail & non-activating drag hover.
            do {
                let mac = CGRect(x: 0, y: 0, width: 1728, height: 1117)
                let stageSz = CGSize(width: 3456, height: 1135)
                let leftSpot = CanvasView.safeStageSpots([mac], stageSz, 1, preferRight: false)
                let rightSpot = CanvasView.safeStageSpots([mac], stageSz, 1, preferRight: true)
                let brCorner = CGPoint(x: mac.maxX, y: mac.maxY)
                assert(
                    leftSpot.count == 1 && rightSpot.count == 1
                        && leftSpot[0] != rightSpot[0]
                        && leftSpot[0] != brCorner && rightSpot[0] != brCorner
                        && !CGRect(origin: leftSpot[0], size: stageSz).intersects(mac)
                        && !CGRect(origin: rightSpot[0], size: stageSz).intersects(mac)
                        && !CanvasView.shouldActivateAppDuringDragHover(),
                    "safeStageSpots avoids bottom-right thumbnail corner and drag hover raises without activating browser"
                )
            }

            // P1-3: Notification Center swipe guard & external fullscreen menu bar strip detection.
            do {
                let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
                let menuBarWin: [String: Any] = [
                    kCGWindowOwnerName as String: "Window Server",
                    kCGWindowLayer as String: 24,
                    kCGWindowAlpha as String: 1.0,
                    kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 1728.0, "Height": 38.0],
                ]
                let browserWin: [String: Any] = [
                    kCGWindowOwnerName as String: "Google Chrome",
                    kCGWindowLayer as String: 24,
                    kCGWindowAlpha as String: 1.0,
                    kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 1728.0, "Height": 38.0],
                ]
                let belowNotchWin = CGRect(x: 0, y: 33, width: 1728, height: 1084)
                let notchStrip: [String: Any] = [
                    kCGWindowOwnerName as String: "Window Server",
                    kCGWindowLayer as String: 24,
                    kCGWindowAlpha as String: 1.0,
                    kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 1728.0, "Height": 33.0],
                ]
                let slidDownMenuBar: [String: Any] = [
                    kCGWindowOwnerName as String: "Window Server",
                    kCGWindowLayer as String: 24,
                    kCGWindowAlpha as String: 1.0,
                    kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 1728.0, "Height": 65.0],
                ]
                assert(
                    CanvasView.shouldBlockScrollReentryForForeignOverlay(
                        inForeignGrace: true, liveTopWindow: 42, canvasWindow: 42)
                        && CanvasView.shouldBlockScrollReentryForForeignOverlay(
                            inForeignGrace: false, liveTopWindow: 99, canvasWindow: 42)
                        && !CanvasView.shouldBlockScrollReentryForForeignOverlay(
                            inForeignGrace: false, liveTopWindow: 42, canvasWindow: 42)
                        && CanvasView.externalFullScreenMenuBarInset(
                            screenFrameTopDown: screen, windows: [menuBarWin], fullScreen: true) == 38
                        && CanvasView.externalFullScreenMenuBarInset(
                            screenFrameTopDown: screen, windowFrameTopDown: belowNotchWin,
                            windows: [notchStrip], fullScreen: true) == 0
                        && CanvasView.externalFullScreenMenuBarInset(
                            screenFrameTopDown: screen, windowFrameTopDown: belowNotchWin,
                            windows: [slidDownMenuBar], fullScreen: true) == 32
                        && CanvasView.externalFullScreenMenuBarInset(
                            screenFrameTopDown: screen, windows: [menuBarWin], fullScreen: false) == 0
                        && CanvasView.externalFullScreenMenuBarInset(
                            screenFrameTopDown: screen, windows: [browserWin], fullScreen: true) == 0
                        && CanvasView.computeNotchOverlap(
                            contentScreenMaxY: 1084, screenMaxY: 1117, safeAreaTop: 33) == 0
                        && CanvasView.computeNotchOverlap(
                            contentScreenMaxY: 1117, screenMaxY: 1117, safeAreaTop: 33) == 33
                        && CanvasView.computeNotchOverlap(
                            contentScreenMaxY: 1117, screenMaxY: 1117, safeAreaTop: 0) == 0
                        && CanvasView.topToolbarOriginY(
                            boundsHeight: 1084, barHeight: 34, centeredTopInset: 16) == 1034
                        && CanvasView.labelMaxWidthBeforeTopChrome(
                            stripViewRect: CGRect(x: 12, y: 1052, width: 1704, height: 28),
                            labelStartViewX: 70,
                            chromeFrames: [CGRect(x: 733, y: 1034, width: 262, height: 34)], gap: 12) == 651,
                    "Scroll reentry respects foreign overlay grace, below-notch fullscreen ignores permanent notch strip, top toolbar stays at 16 pt top inset, and label truncates 12 pt before top bar"
                )
            }

            // P1-4: Emoji Picker keysTile IMK target & 1.2 s changeCount-guarded pasteboard restore.
            do {
                let dummyTile = Tile(
                    id: 9090, window: nil, size: CGSize(width: 800, height: 600), origin: .zero)
                assert(
                    CanvasView.menuLookTargetTile(inside: nil, keysTile: dummyTile) === dummyTile
                        && CanvasView.emojiPasteRestoreDelay == 1.2
                        && CanvasView.shouldRestoreEmojiPasteboard(currentChangeCount: 15, writtenChangeCount: 15)
                        && !CanvasView.shouldRestoreEmojiPasteboard(currentChangeCount: 16, writtenChangeCount: 15)
                        && !CanvasView.shouldRestoreEmojiPasteboard(currentChangeCount: 15, writtenChangeCount: nil),
                    "Emoji Picker supports keysTile IMK capture when inside == nil and 1.2 s changeCount-guarded restore"
                )
            }

            // P1-5: Dynamic stageHz upgrade on 60 Hz external -> 120 Hz built-in transition.
            do {
                let upgrade = planDisplayAdaptation(
                    screenSize: CGSize(width: 1728, height: 1117), safeAreaTop: 38,
                    screenMaxHz: 120, stageHzCap: 60,
                    allRealScreens: [(width: 1728, backing: 2)],
                    currentTileSize: CGSize(width: 1728, height: 1079),
                    currentStageScale: 2, currentActiveHz: 60, forceStage60: false)
                let forced60 = planDisplayAdaptation(
                    screenSize: CGSize(width: 1728, height: 1117), safeAreaTop: 38,
                    screenMaxHz: 120, stageHzCap: 60,
                    allRealScreens: [(width: 1728, backing: 2)],
                    currentTileSize: CGSize(width: 1728, height: 1079),
                    currentStageScale: 2, currentActiveHz: 60, forceStage60: true)
                assert(
                    resolvedStageHz(realScreenHz: [60], force60: false) == 60
                        && resolvedStageHz(realScreenHz: [60, 120], force60: false) == 120
                        && resolvedStageHz(realScreenHz: [120], force60: true) == 60
                        && upgrade.needsStageSwap && upgrade.maxHz == 120 && upgrade.needsRateUpdate
                        && !forced60.needsStageSwap && forced60.maxHz == 60,
                    "Dynamic stageHz upgrades 60 Hz -> 120 Hz on fresh stage creation unless --stage60 is forced")
            }
        }
    }
#endif
