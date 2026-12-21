// CanvasView stage: the hidden display, staging windows, focus, the window-list refresh.
import AppKit
import ScreenCaptureKit

/// Floating windows already handled (moved, or left as a bubble), each once. Under its lock: refresh's 10 s
/// watchdog starts a second look while the first may still run on another thread.
private var pipLeft = Set<CGWindowID>()  // floating windows that had their one move to your screen
private let pipLock = NSLock()
func pipFirst(_ id: CGWindowID) -> Bool {
    pipLock.lock()
    defer { pipLock.unlock() }
    return pipLeft.insert(id).inserted
}
func pipKeep(_ alive: Set<CGWindowID>) {
    pipLock.lock()
    pipLeft.formIntersection(alive)
    pipLock.unlock()
}

extension CanvasView {
    // MARK: the stage

    /// Hidden display failed (DESIGN.md section 9): one more try after 2 s, then the card that says so
    /// (AppStates.swift).
    func makeStage(retry: Bool = false) {
        guard granted else { return log("stage: none before the two permissions") }
        // One hidden display per live window: a page's full screen (YouTube's f) then has a display of its
        // own with your screen's shape, beside the other window's. One display for all was a strip,
        // 3576x1205 points. The corner of each is its window's corner, so Chrome flips its menus at the
        // edges of your screen as on any Mac. Full size from the start: a stage that grew gave no pictures
        // in its grown part. WindowServer must stay small (limit 1.8 GB). It keeps about 24 bytes per
        // hidden pixel: 12 places cost about 2.3 GB, 4 (2 x 2) about 0.9 GB (2577 MB open, 964 closed), 2
        // (2 x 1) about 0.4 GB (2040 to 2125 MB open). Live windows in Settings: 1, 2 (default) or 4; a
        // window past them shares a place and pauses (Loader.swift). A change while the app runs: setLive.
        let live = liveWanted
        var s = stageSize(CanvasView.tileSize)
        s.width += testRoom
        stages = (0..<live).compactMap { makeHiddenDisplay(Int(s.width), Int(s.height), $0) }
        if !stages.isEmpty {
            stageGen += 1
            // in their corners before the canvas goes full screen: a display change in the middle of
            // that took the canvas off the screen for 0.5 to 0.8 s
            placeDisplays(Array(zip(stageIDs, stageSpots(realDisplays(not: stageIDs), s, stages.count))))
            stageShapeSeen = stageIDs.map(stageShape)  // the streams start on these shapes
            log(
                "stage: \(Int(s.width))x\(Int(s.height)) points, \(stages.count) places, \(stageHz) Hz\(stages.count < live ? ", NOT the \(live) asked" : "")"
            )
        }
        guard !stages.isEmpty else {
            log("stage: could not be made\(retry ? " again, the card says so" : ", one more try in 2 s")")
            if retry {
                stageFailed = true
                checkState()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    if self.stages.isEmpty, !Tile.quitting { self.makeStage(retry: true) }
                }
            }
            return
        }
        stageFailed = false
        // Pointer() puts a pointer that wanders onto the stage back, also before layoutStage
        // runs
        stageBounds = Area(each: stageIDs.map { CGDisplayBounds($0) })
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.layoutStage(move: true) }
    }

    var liveWanted: Int { Int(Settings.shared.string("liveWindows")) ?? 2 }
    /// Live windows changed in Settings: it takes effect now. Fewer: the windows move together at once. The
    /// displays past the count stay, empty, until you quit (endStage): no display ends while you work, because
    /// an end inside another change stopped the window server. More: the spare ones first, then one new display
    /// at a time, each after 2.6 s with no display change, never under a page's full screen or behind a closed
    /// lid. ponytail: a spare display keeps its about 240 MB of WindowServer until you quit; end it here
    /// (dropStage) if that ever matters more than the risk.
    func setLive() {
        guard !stages.isEmpty, !growing, !Tile.quitting else { return }  // no stage: makeStage reads the setting
        let later = { (s: Double) in
            self.growing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + s) {
                self.growing = false
                self.setLive()
            }
        }
        // a page in full screen fills its own display: no window changes places under it
        guard !pageUp else { return later(0.5) }
        trimPinnedLive()
        layoutStage()
        guard stages.count < liveWanted else { return }
        guard dying.isEmpty, !lidClosed(), DisplayGate.isQuiet() else { return later(0.5) }
        let s = CGDisplayBounds(stages[0].displayID).size
        guard let d = makeHiddenDisplay(Int(s.width), Int(s.height), stages.count) else {
            return log("stage: no more hidden displays, \(stages.count) of \(liveWanted) live windows")
        }
        stages.append(d)
        placeDisplays(Array(zip(stageIDs, stageHomes)))
        changedAt = CACurrentMediaTime()  // screenChanged then lays out the places, and every tile gets a new stream
        DisplayGate.markChanged(at: changedAt)
        log("stage: one hidden display more, \(stages.count) of \(liveWanted)")
        later(3)
    }

    /// Where the hidden displays are now: without it a pointer on one that macOS moved counts as off the stage,
    /// and stays there unseen.
    func whereStages() {
        stageBounds = Area(each: stageIDs.map { CGDisplayBounds($0) })
        Tile.areas = Dictionary(uniqueKeysWithValues: zip(stageIDs, stageBounds.each))
    }
    func layoutStage(move: Bool = false, settled: Bool = false) {
        guard !stages.isEmpty, !Tile.quitting else { return }
        let id = CGMainDisplayID()
        let ids = stageIDs
        // the real screen went away (lid closed): do not leave the Mac with only a display nobody can see
        if ids.contains(id) {
            // Not at once: a stage removed 0.1 s after the lid closed, inside macOS's own display
            // change, left the window server waiting for itself for ever (hard restart). Wait 3 s, at
            // rest; with the lid open again by then it stays.
            guard settled else {
                if !stageAlone {
                    stageAlone = true
                    let shut = lidClosed()
                    log("stage: it became the main display, looking again in 3 s")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        self.stageAlone = false
                        if self.stageIDs == ids {
                            self.layoutStage(move: CGMainDisplayID() != id, settled: !shut || lidClosed())
                        }
                    }
                }  // a lid that opens right now: your screen is on its way, one more look
                return
            }
            // Lid closed: the stage stays, and macOS alone decides about sleep. Both freezes seen came
            // right after this display was removed, and behind a closed lid nobody misses a screen.
            // When the lid opens, screenChanged puts it back in its corner.
            guard !lidClosed() else { return log("stage: the lid is closed, it stays until the lid opens") }
            // a page in full screen on it: out first, however long that takes
            guard !pageUp else { return pagesOut { _ in self.layoutStage(settled: true) } }
            log("stage: still the main display, removing it")
            // the main one last: no other hidden one becomes main in the middle of its end
            dying = stages.filter { $0.displayID != id } + stages.filter { $0.displayID == id }
            stages = []
            places = []
            stageBounds = Area()
            Tile.stages = []
            Tile.areas = [:]
            floors.forEach { $0.close() }
            floors = []  // No stream may ask for a part of a display that is gone
            return dropStage()
        }
        if move {
            // The outer bottom-right corner of your displays: it touches one at one point and lies in
            // none, so the pointer does not wander in. Moving a stage that was already in its corner
            // still counted as a display change, and every stream gave 0 pictures.
            let at = stageHomes
            let moved = ids.map { CGDisplayBounds($0).origin } != at
            if moved, pageUp {
                whereStages()
                return pagesOut { self.layoutStage(move: $0) }
                // no display moves under a page's full screen: out first. Chrome keeps it there:
                // they stay where they are, and the app takes that as their place
            }
            if moved { placeDisplays(Array(zip(ids, at))) }
            for i in ids {
                if let m = CGDisplayCopyDisplayMode(i) {
                    log(
                        "stage: \(m.pixelWidth)x\(m.pixelHeight) pixels\(m.pixelWidth == 2 * m.width ? ", Retina" : ", NOT Retina")\(moved ? ", moved to its corner" : ", in its corner")"
                    )
                }
            }
            return DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.layoutStage()
                if moved { self.restreamStage() }
            }
        }
        whereStages()
        let screens = ids.compactMap { i in
            NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == i
            }
        }
        let s = CanvasView.tileSize
        guard screens.count == ids.count else { return }
        // A plain window of this app lies over the stage's desktop under every normal window, so a Chrome
        // window that moves, resizes or has not arrived shows the placeholder's colour. No capture change,
        // no system setting. A theme change paints it again (Backgrounds.swift settingChanged).
        while floors.count < ids.count {
            let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            w.ignoresMouseEvents = true
            w.hasShadow = false
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            floors.append(w)
        }
        for (w, f) in zip(floors, screens) {
            w.backgroundColor = Tokens.placeholder(light: Settings.shared.theme.light)
            w.setFrame(f.frame, display: true)
            w.orderFront(nil)
        }
        // Each place is its display's bottom right corner, 8 points free: the way out and the push for the
        // bars are seen past the window's edge. Never under the menu bar: Chrome's window would not go
        // there.
        let new = zip(stageBounds.each, screens).prefix(liveWanted).map { b, f in
            CGRect(
                x: b.maxX - s.width - 8 - testRoom, y: max(b.maxY - s.height - 8, flipY(f.visibleFrame).minY),
                width: s.width, height: s.height)
        }
        guard new != places else { return }
        let was = Dictionary(uniqueKeysWithValues: tiles.values.map { ($0.id, place($0)?.origin) })
        places = new
        // Windows that got slots before the places were known can share one: each window
        // that shares one moves to a free one.
        var held = Set<Int>()
        for t in tiles.values.sorted(by: { ($0 === focus ? 0 : 1, $0.id) < ($1 === focus ? 0 : 1, $1.id) })
        where !held.insert(t.slot % new.count).inserted {
            t.slot = freeSlot(not: t)
            invalidateSlotCache()
            held.insert(t.slot % new.count)
        }
        log(
            "stage: \(stageBounds.each.map { "\(Int($0.width))x\(Int($0.height))@\(Int($0.minX)),\(Int($0.minY))" }.joined(separator: " ")) | \(places.count) places of \(Int(s.width))x\(Int(s.height))"
        )
        for t in tiles.values where t.staged && page?.id != t.id && was[t.id] != place(t)?.origin {
            t.staged = false
            invalidateSlotCache()
            stageIt(t)
        }  // a window whose place did not change stays put
        for t in tiles.values where t.staged && page?.id != t.id {
            t.region = focus !== t && sharesPlace(t) ? nil : place(t)
        }  // alone at its place now: its picture is that part of the display again
    }

    /// The hidden displays end one at a time, 3 s apart: each end is a display change, and one inside another
    /// stopped the window server. Never behind a closed lid.
    func dropStage() {
        guard !Tile.quitting, !dying.isEmpty else { return }  // a quit ends them itself
        // f between two of them: that page out first
        if focus?.ax.flatMap(axFull) == true { return pagesOut { _ in self.dropStage() } }
        // it opens: your screen is on its way, 2.6 s of quiet first
        if lidClosed() {
            changedAt = CACurrentMediaTime()
            DisplayGate.markChanged(at: changedAt)
        }
        if DisplayGate.isQuiet() {
            dying.removeFirst()
            DisplayGate.markChanged()
            log("stage: one hidden display removed, \(dying.count) to go")
        }
        if !dying.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.dropStage() } }
    }

    /// A display change (wake, a display added): the stage back in its corner, its places laid out again.
    func screenChanged() {
        lookDue = true
        changedAt = CACurrentMediaTime()
        DisplayGate.markChanged(at: changedAt)
        guard !Tile.quitting else { return }
        // The stage was dropped (lid closed). Make it again only while a real display is the
        // main one (the stage's vendor is 0x7AB), else the new stage becomes main, is dropped, and the loop
        // repeats.
        guard !stages.isEmpty else {
            if dying.isEmpty, !NSScreen.screens.isEmpty, CGDisplayVendorNumber(CGMainDisplayID()) != 0x7AB {
                DispatchQueue.main.asyncAfter(deadline: .now() + DisplayGate.quietSeconds) {
                    if !Tile.quitting, self.stages.isEmpty, self.dying.isEmpty, DisplayGate.isQuiet(),
                        CGDisplayVendorNumber(CGMainDisplayID()) != 0x7AB
                    {
                        self.makeStage()
                    }
                }  // after the last of several changes, not inside one
            }
            return
        }
        // After wake or a display change macOS can put the stage elsewhere, where the pointer
        // can wander in. At most 3 moves back to the corner in a row.
        // the same corners layoutStage puts them at
        let home = stageIDs.map { CGDisplayBounds($0).origin } == stageHomes
        // alone behind a closed lid it is moved nowhere: no move to count
        stageMoves = home || stageIDs.contains(CGMainDisplayID()) ? 0 : stageMoves + 1
        layoutStage(move: !home && stageMoves <= 3)
    }

    /// After any change of the stage display every stream gave 0 pictures with no error, because the old
    /// SCDisplay is stale. Take the new one, then give every tile a new stream (the old keeps its picture until
    /// the new one's first). stageGen goes up: an older refresh or restream never puts its older SCDisplay
    /// back, and a second call replaces the first.
    func restreamStage(again: Bool = true) {
        guard !Tile.quitting else { return }
        let ids = stageIDs
        stageGen += 1
        stageShapeSeen = ids.map(stageShape)
        let gen0 = stageGen
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
            DispatchQueue.main.async {
                guard self.stageIDs == ids, self.stageGen == gen0 else { return }  // a newer call restreams for itself
                let d = c?.displays.filter { ids.contains($0.displayID) } ?? []
                guard d.count == ids.count else {
                    log(
                        "stage: \(d.count) of \(ids.count) hidden displays in the content after a display change\(again ? ", asking again in 0.5 s" : ", tiles may stay still")"
                    )
                    if again {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.restreamStage(again: false) }
                    }
                    return
                }
                Tile.stages = d
                // Not a tile whose level is not applied yet (rate 0), nor a paused one: Stale,
                // minimized and shared wake only by their own path.
                for t in self.tiles.values where t.window != nil && t.lod.res > 0 && t.paused == nil {
                    t.setLOD(t.lod, fresh: true)
                }
                self.pip.map { $0.setLOD($0.lod, fresh: true) }
                log("stage: new streams for \(self.tiles.count) windows after a display change")
            }
        }
    }

    /// The tile's part of the stage: its place's top-left corner and the window's own size (a size preset makes
    /// it smaller than the place).
    func place(_ t: Tile) -> CGRect? {
        places.isEmpty
            ? nil : page?.id == t.id ? stageRect(t) : CGRect(origin: places[t.slot % places.count].origin, size: t.size)
    }
    /// Tests only (group p0menus): room to the right of the window, for the rows about menus that go past its
    /// edge. 0 in the app you use.
    var testRoom: CGFloat { hooks && UserDefaults.standard.bool(forKey: "noCorner") ? 400 : 0 }
    /// The whole hidden display the tile's window is on.
    func stageRect(_ t: Tile) -> CGRect? {
        places.isEmpty || stageBounds.each.count < places.count ? nil : stageBounds.each[t.slot % places.count]
    }
    var stageHomes: [CGPoint] {
        stageSpots(
            realDisplays(not: stageIDs), stages.first.map { CGDisplayBounds($0.displayID).size } ?? .zero, stages.count)
    }
    func samePlace(_ a: Tile, _ b: Tile) -> Bool { !places.isEmpty && a.slot % places.count == b.slot % places.count }

    /// Where the tile is on the screen now, in the top-left coordinates that Accessibility and window bounds use.
    func screenRect(_ t: Tile) -> CGRect {
        flipY(window!.convertToScreen(convert(cam.toView(t.layer.frame), to: nil)))
    }

    // Brings a window to its place. A new window can still be opening, full screen, or mid-move: look again
    // every 0.4 s until its frame is right.
    func stageIt(_ t: Tile, tries: Int = 0) {
        let t0 = CACurrentMediaTime()
        defer { slow("stage look", t0) }
        // quitting: the windows are on their way back to you (Quit.swift). page: it is where it belongs,
        // pageEnd looks again
        guard tiles[t.id] === t, !Tile.quitting, page?.id != t.id else { return }
        // BREAK-IT 9: with no stage (a lid closing while a window opened) the look ended for good and the
        // tile said "still opening" for the whole run.
        // one wait per tile (review: each caller that unstages a tile added its own loop)
        guard let r = place(t) else {
            guard placeWait.insert(t.id).inserted else { return }
            return DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.placeWait.remove(t.id)
                if !t.staged { self.stageIt(t, tries: tries) }
            }
        }
        // Chrome hung or the Mac slept through the looks. No path re-stages an unstaged tile, so this one
        // tries again (row 9 of review code-3)
        guard tries < 50 else {
            log("stage: window \(t.id) did not reach its place, again in 5 s")
            return DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if !t.staged { self.stageIt(t, tries: 30) } }
        }
        if tries == 0 {
            for u in tiles.values where u !== t && samePlace(u, t) { u.newcomer = true }
            streamsCheckDue = true
            wake()
        }  // its window comes to their place: their pictures leave it out
        // The first looks 40 ms apart, then every 0.1 s to the end of the first second, so a window that
        // opened on your screen is gone from it fast. After that every 0.4 s.
        let again = {
            DispatchQueue.main.asyncAfter(deadline: .now() + (tries < 3 ? 0.04 : tries < 10 ? 0.1 : 0.4)) {
                self.stageIt(t, tries: tries + 1)
            }
        }  // any thread: it only books the next look
        guard let pid = t.pid else { return again() }
        // Every question and order to Chrome of one look goes to axQueue, in order. Each can wait up to the
        // 1 s Accessibility timeout, and 10 looks a second per opening window on the main thread froze the
        // canvas. Only the result comes back here.
        let known = t.ax
        let id = t.id
        axQueue.async {
            guard let ax = axWindow(id, pid: pid, known: known) else { return again() }
            // before reached() below: focusOn needs it
            DispatchQueue.main.async { if self.tiles[id] === t { t.ax = ax } }
            // One round trip for the 4 answers of this look (the frame was asked up to
            // 4 times, 11 waits on Chrome per look).
            let v = axValues(ax, ["AXFullScreen", kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute])
            let frame = axRect(v[1], v[2])
            let mini = v[3] as? Bool == true
            if v[0] as? Bool == true {
                if tries % 5 == 0, !keepFull {
                    AXUIElementSetAttributeValue(ax, "AXFullScreen" as CFString, kCFBooleanFalse)
                }
                // 15 looks (3 s) and Chrome still keeps it in full screen (a page that asks again,
                // a Chrome that does not answer the order): the picture is held, and the strip says
                // why.
                if tries == 15 {
                    DispatchQueue.main.async {
                        if self.tiles[id] === t {
                            log("stage: window \(id) is still in full screen after 15 looks, the strip says so")
                            self.note(t, Copy.Strip.fullScreen)
                        }
                    }
                }
                return again()
            }
            if let f = frame {
                DispatchQueue.main.async { if self.tiles[id] === t { self.keepHome(t, f, minimized: mini) } }
            }
            // A minimized window keeps its frame, so its place alone does not say it is
            // there; it goes on to the un-minimize below.
            if let f = frame, near(f, r), !mini { return DispatchQueue.main.async { self.reached(t, r, tries) } }
            // At its spot but at another size after 3 looks: Chrome keeps its own smallest window size
            // (a Mobile preset is narrower). The tile takes the real size.
            if tries >= 3, let f = frame, abs(f.minX - r.minX) < 3, abs(f.minY - r.minY) < 3, f.width <= r.width + 3,
                !mini
            {
                return DispatchQueue.main.async {
                    guard self.tiles[id] === t else { return }
                    log("stage: window \(id) keeps \(Int(f.width))x\(Int(f.height)), Chrome's own size")
                    self.takeSize(t, f.size)
                    self.stageIt(t, tries: tries + 1)
                }
            }
            // it keeps its frame, so the frame above still holds
            if mini { AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            // Moved by position, also from your screen and from another desktop. It used to raise each
            // window, make Chrome the active app and press Window > "Move to <display>", which was
            // meant for Stage Manager, now off while this app runs (AppDelegate.swift). At a launch
            // that fought the way into full screen: the canvas came, went, came and went to another
            // app's desktop in 1.9 s.
            self.move(ax, to: r) { again() }
        }
    }
    /// More windows than places share a place, and a picture of that part shows only the front
    /// window. Only the tile with the keyboard keeps the part; the others show their window alone.
    /// O(1) via cached stagedSlotCounts (eliminates O(N^2) inside updateLOD and pausedLooks).
    func sharesPlace(_ t: Tile) -> Bool {
        guard !places.isEmpty else { return false }
        let n = places.count
        let slot = t.slot % n
        if let counts = stagedSlotCounts {
            let c = counts[slot] ?? 0
            return t.staged ? c > 1 : c > 0
        }
        var counts: [Int: Int] = Dictionary(minimumCapacity: n)
        for u in tiles.values where u.staged { counts[u.slot % n, default: 0] += 1 }
        stagedSlotCounts = counts
        let c = counts[slot] ?? 0
        return t.staged ? c > 1 : c > 0
    }
    /// The window is at its place: the end of a stage look, on the main thread.
    func reached(_ t: Tile, _ r: CGRect, _ tries: Int) {
        guard tiles[t.id] === t else { return }
        guard place(t) == r else { return stageIt(t, tries: tries + 1) }  // the places changed while Chrome answered
        t.staged = true
        invalidateSlotCache()
        streamsCheckDue = true
        note(t, nil, from: Copy.Strip.fullScreen)
        if held(t) { t.hold(0.4) }
        // From here its picture is a part of the hidden display, for every tile. Window-alone streams sent
        // 55 to 58 pictures a second for unchanged pages; the part-of-display stream 1 to 78. A change of
        // focus needs no new stream.
        for u in tiles.values where u.staged && samePlace(u, t) {
            u.region = focus !== u && sharesPlace(u) ? nil : place(u)!
        }
        // tick gives the streams their new part of the stage; a sleeping link kept the old one until the
        // next refresh (row 11 of review code-3)
        wake()
        log("stage: window \(t.id) is at place \(t.slot % places.count) after \(tries) looks")
        // a new window is Chrome's front window: it gets the keyboard, and the view goes to it when you
        // asked for it
        if t.fresh {
            t.fresh = false
            if anySmartRuleEnabled { applySmartRules() }
            let front = NSWorkspace.shared.frontmostApplication
            // BREAK-IT 5: you went to another app while it opened: it joins, the keys stay there
            if front?.processIdentifier != getpid(), !isChromiumApp(front) {
                return log(
                    "stage: window \(t.id) joined while \(front?.localizedName ?? "another app") is in front: no flight, no keyboard"
                )
            }
            freshAt = (t.id, CACurrentMediaTime())
            // A page opened several windows at once: only the newest gets the keyboard and
            // the flight
            guard !tiles.values.contains(where: { $0.id > t.id && $0.fresh }) else { return }
            // The view flies away from the tile the pointer is in; the pointer goes to the
            // middle of the screen, where the new tile lands
            leaveTile()
            // The view goes where the keyboard went. The flight first, as jump does: focusOn's pass
            // then only raises what the landing needs and lowers nothing at the start (row 12 of review
            // code-3).
            if full != nil { enterFull(t) }
            glide(to: tileView(t))
            // Chrome showed one of your own windows on the way (it does that for the first window of a
            // profile): come back
            if window?.isOnActiveSpace == false {
                log("stage: the canvas left the screen while window \(t.id) opened, coming back")
                (NSApp.delegate as? AppDelegate)?.back()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    self.focusOn(t)
                    self.whenFocused(t) { _ in }
                }
            } else {
                focusOn(t)
                whenFocused(t) { _ in }
            }
            // A change of Space after this look comes back at once through freshAt, in the Space
            // observer (CanvasView.swift).
        }
    }

    /// A window of Chrome's own goes to its place when your button is up. A tab you drag out of a window is a
    /// new window that still follows your hand; macOS shows the desktop for it and gives another app the front,
    /// so you are out of the canvas. That happens in the same press, so it is not by your ask: the canvas comes
    /// back, and the window's place waits for that.
    func dropped(_ t: Tile) {
        guard tiles[t.id] === t else { return }
        guard NSEvent.pressedMouseButtons & 1 == 0 else {
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.dropped(t) }
        }
        // Not a file you dragged to the Finder a while ago, and no key since: then you are there by your own hand.
        let since = { (e: CGEventType) in CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: e) }
        let left = CACurrentMediaTime() - dragLeft
        guard window?.isOnActiveSpace == false, dragLeft > 0, left < since(.leftMouseDown), left < since(.keyDown),
            left < 10
        else { return stageIt(t) }
        log("new: window \(t.id) is a tab you dragged out, the canvas comes back")
        dragLeft = 0
        (NSApp.delegate as? AppDelegate)?.back()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.stageIt(t) }
    }
    /// On the main thread, when no flight runs. Out of sight no tick lands one: at once.
    func landed(_ go: @escaping () -> Void) {
        DispatchQueue.main.async {
            if self.fly == nil || self.window?.occlusionState.contains(.visible) != true {
                go()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { self.landed(go) }
            }
        }
    }
    // The tile gets the keyboard: its window becomes Chrome's front window and Chrome the active app. The
    // canvas stays on screen (measured).
    func focusOn(_ t: Tile) {
        let t0 = CACurrentMediaTime()
        defer { slow("focus", t0) }
        // a tile that refresh removed is still staged: the switcher's rows and late hops can hold one (row
        // 10 of review code-3)
        guard tiles[t.id] === t else { return }
        // a staged tile has its ax (reached() runs after t.ax is set), so no AX look-up here on the
        // main thread
        guard t.staged, let ax = t.ax, let app = t.app else { return }
        // If focusing an unpinned tile that shares a stage slot with an Always-Live pinned tile, move this tile
        // to an unpinned slot so focusing it never pauses the pinned window.
        if !isPinnedLive(t), !places.isEmpty,
            pinnedLive.contains(where: { id in tiles[id].map { samePlace($0, t) } ?? false })
        {
            let nextSlot = freeSlot(not: t)
            if nextSlot != t.slot % places.count {
                t.slot = nextSlot
                if let dest = place(t) { move(ax, to: dest) {} }
            }
        }
        guard let r = place(t) else { return }
        // a shared place has no region
        if let old = focus, old !== t { old.region = sharesPlace(old) ? nil : place(old) }
        if peeking == t.id { peekEnd(t, ax) }  // Saver.swift
        if let f = fan {
            if let i = f.pile.firstIndex(of: t.id) {
                fan?.pick = i
                showPick(nil)
            } else {
                gather(follow: false)
            }
        }  // you went to a window outside the open stack (Stacks.swift)
        focus = t  // the ring and the key cap follow (TileChrome.swift)
        choose([])  // you work in a window now
        // The window that gets the keyboard (its title, the centre mark, a key, the map, a new window) is
        // yours: a move or a scroll over it goes in, no click. Before, clicking a title and then moving
        // made all the tiles scroll instead.
        if inside == nil { hold = holdStep(hold, .paused(t, nil)) }
        // wall time: it is saved with the places, for By Last Use after a restart
        t.used = Date().timeIntervalSince1970
        // The flight in stuttered. An activation mid-flight makes the window server redraw both Chrome
        // windows and the menu bar, so it waits for the landing (tick, afterFlight); keys typed in the
        // flight go to the app in front. Not if you went to another app or Space during the flight: the
        // landing does not take the front back from it. Asked again after each wait for Chrome: the app
        // that had the front when you asked may lose it, one you went to since may not.
        frontAt = t0
        frontThen = yours ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        let still = { [weak self] in self?.mayFront(t) == true }
        let give = { [weak self] in
            guard still() else { return }
            self?.raising += 1
            focusQueue.async {
                AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                DispatchQueue.main.async {
                    guard still() else {
                        self?.raising -= 1
                        return
                    }
                    bringFront(app, window: ax, if: still) { self?.raising -= 1 }
                    if let s = self, s.inside !== t { s.whenFocused(t) { _ in } }
                }
            }  // the tile's own app: Chrome, another browser or a web app
        }
        if fly != nil {
            afterFlight = give
            if flightLog?.id != t.id { flightLog = (t.id, CACurrentMediaTime(), 0, "") }
        } else {
            afterFlight = nil
            give()
        }
        // Another window shares t's place: raise t's now (no activation), so a press during the flight with
        // the pointer already on the stage (goIn) is t's.
        if fly != nil, sharesPlace(t) { focusQueue.async { AXUIElementPerformAction(ax, kAXRaiseAction as CFString) } }
        t.region = r
        // T's window is raised over theirs at this place
        for u in tiles.values where u !== t && samePlace(u, t) { u.region = nil }
        raise(t)  // the tile you work in lies on top of the others
        fadeBars()
        updateLOD(force: true)
        pausedLooks()  // Loader.swift: the window raised at its place is live, the ones behind it there are paused
    }

    /// The keyboard may still go to t: you have not gone to another window, app or Space since, and no panel or
    /// name field is open.
    func mayFront(_ t: Tile) -> Bool {
        !Tile.quitting && focus === t && SettingsWindow.shownAt < frontAt && modal == nil && renaming == nil
            && !namingSoon && window?.isOnActiveSpace == true
            && frontAllowed(
                own: NSApp.isActive || familyFront, now: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                then: frontThen)
    }

    /// Runs `then` when the tile's window is Chrome's focused window and Chrome is active (asked every 10 ms,
    /// raised again each 4 looks). A click sent earlier only focuses the window, and a menu command goes to the
    /// window focused before, maybe one of your own.
    func whenFocused(_ t: Tile, _ then: @escaping (Bool) -> Void) {
        guard let pid = t.pid else { return then(false) }
        let id = t.id
        let t0 = CACurrentMediaTime()
        // After a jump to another tile, a raise of this one would take the keys back off screen
        let f0 = focus
        func look(_ n: Int) {
            focusQueue.async {
                // Chrome answers on its own main thread: the wait is here, not on this app's main
                // thread
                let focused = chromeFocused(pid) == id
                DispatchQueue.main.async {
                    let ready =
                        focused && self.raising == 0
                        // the tile's own app: Chrome, or X's own process
                        && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                    if ready || CACurrentMediaTime() - t0 > 2 {  // time, not looks: a slow Chrome makes each look long
                        if n > 0 {
                            log(
                                "focus: window \(id) \(ready ? "focused" : "NOT focused") after \(n) looks, \(Int((CACurrentMediaTime() - t0) * 1000)) ms"
                            )
                        }
                        // a click that waited longer is not what you want now
                        return then(ready && CACurrentMediaTime() - t0 < 3)
                    }
                    if n % 4 == 3, self.focus === f0, self.fly == nil, SettingsWindow.shownAt < t0, self.modal == nil,
                        self.renaming == nil, !self.namingSoon, NSApp.isActive || self.familyFront,
                        self.window?.isOnActiveSpace == true, let ax = t.ax, let app = t.app
                    {  // As give(): not after you went to another app or Space.
                        // Its app has the front but gave the keys to the window it had
                        // before: a raise is enough (3 of 13 clicks waited 190 ms for the
                        // 12th look).
                        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                            focusQueue.async { AXUIElementPerformAction(ax, kAXRaiseAction as CFString) }
                        } else if n % 12 == 11 {
                            bringFront(app, window: ax)
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { look(n + 1) }
                }
            }
        }
        look(0)
    }

    // Tile list follows the workbench's Chrome windows: new window = new tile, closed window = tile gone.
    func refresh() {
        resumeTile()  // the screenshot case: no app comes to the front when it ends
        // no first look before both permissions: the saved places come first (begin), and the ask comes
        // with its button on the first-run card
        guard seeded || granted, !denied, !refreshing else { return }
        refreshing = true
        refreshN += 1
        lookDue = false
        lookedAt = CACurrentMediaTime()
        // BREAK-IT 3: a look whose answer never comes left `refreshing` set for the whole run, and no
        // window became a tile again
        let n = refreshN
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            if self.refreshing, self.refreshN == n {
                self.refreshing = false
                log("window list: no answer in 10 s, asked again")
                self.refresh()
            }
        }
        let many = !places.isEmpty && tiles.count > places.count  // The order is needed only when places are shared.
        let closing = Set(tiles.values.filter(\.closing).map(\.id))
        let stageNow = stageBounds
        let gen0 = stageGen
        let yourScreen = canvasScreen().map { flipY($0.visibleFrame) }
        let seen = window?.occlusionState.contains(.visible) == true
        let inFullScreen = window?.styleMask.contains(.fullScreen) == true
        let returning = comingBack  // read here: main thread
        // Off the main thread: it stalled it 15 to 70 ms (measured).
        DispatchQueue.global(qos: .userInitiated).async {
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, err in
                // Off the thread that brings the list: it brings every stream's start and stop too,
                // and they waited behind the questions to Chrome below (7 answers held for 0.4 s at
                // a quit).
                DispatchQueue.global(qos: .userInitiated).async {
                    Tile.lock.lock()
                    let quitting = Tile.quitting
                    Tile.lock.unlock()
                    guard !quitting else { return }
                    let z =
                        many
                        ? ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]])
                            ?? []).compactMap { $0[kCGWindowNumber as String] as? CGWindowID } : []  // front to back
                    // Chrome's normal windows as Chrome knows them, by Chrome's process number.
                    // Stage Manager can show a waiting window as a thumbnail with the
                    // thumbnail's frame (117x170), and ScreenCaptureKit can list a window with
                    // an empty app name for one look (the tile dropped and the window moved to
                    // your real screen). Every Chromium-family process counts: Chrome, other
                    // browsers, and each web app (own process; X: app_mode_loader, measured).
                    // The window's process comes from Accessibility.
                    let apps = NSWorkspace.shared.runningApplications.filter(isChromiumApp)
                    let pids = Set(apps.map(\.processIdentifier))  // 0.5 ms for 100 apps (measured)
                    let cpid = apps.first { $0.bundleIdentifier == chromeID }?.processIdentifier ?? -1
                    let shims = Set(
                        apps.filter { isWebApp($0.bundleIdentifier, exe: $0.executableURL?.lastPathComponent) }.map(
                            // web apps: every window is a tile. Another browser's join
                            // only when asked (DevTools, pop-ups stay yours)
                            \.processIdentifier))
                    var ax: [CGWindowID: AXUIElement] = [:]
                    var owner: [CGWindowID: pid_t] = [:]
                    for p in pids.sorted(by: { $0 == cpid && $1 != cpid }) {
                        for (id, e) in axMap(p) {
                            ax[id] = e
                            owner[id] = p
                        }
                    }  // Chrome first: a web app's own process wins a window both list
                    // Kept for web apps: every open window of one comes onto the canvas. Not
                    // another browser's: your own Edge or Brave stays put. A window with no
                    // title, or on its way out, becomes no tile (the rule for `wins` below), so
                    // Chrome is not asked thousands of questions for it.
                    let small = { (w: SCWindow) in
                        (1...100).contains(w.windowLayer) && pids.contains(w.owningApplication?.processID ?? -1)
                            && w.frame.width >= 160 && w.frame.height >= 90
                    }
                    let behind = { (w: SCWindow) in
                        seen && !stageNow.isEmpty && small(w) && !w.isOnScreen && !stageNow.contains(w.frame.origin)
                    }  // a page's small window on your desktop, behind the canvas (Pip.swift)
                    let away = (content?.windows ?? []).filter {
                        ($0.owningApplication?.processID).map { $0 == cpid || shims.contains($0) } == true
                            && ($0.windowLayer == 0 && $0.frame.height > 300 && $0.title?.isEmpty == false
                                && !closing.contains($0.windowID) || behind($0))
                            && ax[$0.windowID] == nil
                    }
                    let elsewhere = Dictionary(grouping: away) { $0.owningApplication!.processID }.mapValues {
                        Set($0.map(\.windowID))
                    }
                    if !elsewhere.isEmpty {
                        for (id, e) in otherDesktopWindows(elsewhere) where ax[id] == nil {
                            ax[id] = e
                            owner[id] = elsewhere.first { $0.value.contains(id) }?.key
                        }
                    }
                    for (id, e) in returning where ax[id] == nil {
                        var p: pid_t = 0
                        AXUIElementGetPid(e, &p)
                        ax[id] = e
                        owner[id] = p
                    }  // on your desktop, where a list of this Space does not see it
                    let ofChrome = { (w: SCWindow) in
                        pids.contains(w.owningApplication?.processID ?? -1) || ax[w.windowID] != nil
                    }
                    // A page's picture-in-picture window opens on its page's display, the
                    // stage, where nobody sees it. A floating window (levels 1 to 100, not
                    // menus 101) of a Chromium process on the stage goes once to the
                    // bottom-right corner of your screen; your screen's windows are never
                    // touched. A bubble (permission, download) also floats but sits over its
                    // own window: only a floating window over no Chrome window, or titled so,
                    // moves.
                    let normal = (content?.windows ?? []).filter {
                        $0.windowLayer == 0 && pids.contains($0.owningApplication?.processID ?? -1)
                    }.map(\.frame)
                    var pips: [(w: SCWindow, e: AXUIElement)] = []
                    let isPip = { (e: AXUIElement) in
                        axString(e, kAXSubroleAttribute) == kAXStandardWindowSubrole as String
                            || axString(e, kAXTitleAttribute)?.localizedCaseInsensitiveContains("picture in picture")
                                == true
                    }
                    for w in content?.windows ?? [] where behind(w) {
                        _ = pipFirst(w.windowID)
                        if let e = ax[w.windowID], isPip(e) { pips.append((w, e)) }
                    }
                    for w in content?.windows ?? [] where small(w) && stageNow.contains(w.frame.origin) {
                        // While Chukki is visible in full-screen, moving a floating PiP onto your desktop Space
                        // makes macOS leave the canvas for it (Google Meet tab switches). Keep it on the canvas.
                        if seen && inFullScreen {
                            _ = pipFirst(w.windowID)
                            if let e = ax[w.windowID] ?? axMap(w.owningApplication!.processID)[w.windowID], isPip(e) {
                                pips.append((w, e))
                            }
                            continue
                        }
                        guard pipFirst(w.windowID) || !seen else {
                            if let e = ax[w.windowID], isPip(e) { pips.append((w, e)) }
                            continue
                        }  // once while you look at the canvas; on your desktop it comes to you each time
                        guard let vf = yourScreen,
                            let e = ax[w.windowID] ?? axMap(w.owningApplication!.processID)[w.windowID]
                        else {
                            log(
                                "pip: floating window \(w.windowID) \(Int(w.frame.width))x\(Int(w.frame.height)) level \(w.windowLayer): no Accessibility element or no screen, not moved"
                            )
                            continue
                        }
                        let title = axString(e, kAXTitleAttribute) ?? ""
                        // Chrome's PiP came as level 3, AXStandardWindow, with no PiP
                        // title, over its page's window. A bubble is borderless, so a
                        // floating standard window is a PiP. ponytail: reasoned from one
                        // case, not yet seen with a bubble.
                        guard
                            title.localizedCaseInsensitiveContains("picture in picture")
                                || axString(e, kAXSubroleAttribute) == kAXStandardWindowSubrole as String
                                || !normal.contains(where: { $0.intersects(w.frame) })
                        else {
                            log(
                                "pip: floating window \(w.windowID) (\(Int(w.frame.width))x\(Int(w.frame.height)), level \(w.windowLayer), \(axString(e, kAXSubroleAttribute) ?? "-")) over a window, left on the stage"
                            )
                            continue
                        }
                        let home = w.frame.origin
                        var p = CGPoint(x: vf.maxX - w.frame.width - 20, y: vf.maxY - w.frame.height - 20)
                        let moved =
                            AXUIElementSetAttributeValue(
                                e, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!) == .success
                        log(
                            "pip: floating window \(w.windowID) (\(Int(w.frame.width))x\(Int(w.frame.height)), level \(w.windowLayer)) \(moved ? "moved from the stage to your screen" : "could not be moved off the stage")"
                        )
                        if moved {
                            DispatchQueue.main.async {
                                self.pipsOut[w.windowID] = (e, home)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.pipsHome() }
                            }
                        }
                    }
                    // One round trip per window for its 6 answers (7 questions
                    // each, about 280 a second to Chrome's main thread with 12 windows while it
                    // polls fast).
                    let readAt = CACurrentMediaTime()
                    let info = ax.mapValues {
                        axValues(
                            $0,
                            [
                                kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute, "AXFullScreen",
                                kAXMinimizedAttribute, kAXTitleAttribute,
                            ])
                    }
                    .filter { $0.value[0] as? String == "AXStandardWindow" }
                    let known = ax.filter { info[$0.key] != nil }
                    let frames = info.compactMapValues { axRect($0[1], $0[2]) }
                    let full = Set(info.filter { $0.value[3] as? Bool == true }.keys)
                    // A minimized window keeps its frame, so the place check passes
                    let mini = Set(info.filter { $0.value[4] as? Bool == true }.keys)
                    // asked here, not on the main thread: one question per tile cost a late
                    // frame
                    let titles = info.compactMapValues { $0[5] as? String }
                    // The system lists every window of every app (thousands). Only these few go
                    // to the main thread; the walk itself cost 8 to 81 ms there.
                    let every = content?.windows ?? []
                    let me = getpid()
                    let chromeWins = every.filter { $0.windowLayer == 0 && ofChrome($0) }
                    let maxID = every.map(\.windowID).max() ?? 0
                    let there = Set(every.map(\.windowID))
                    let fpid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
                    // the window with the keys, in whichever family app is in front
                    let focusedNow = pids.contains(fpid) ? chromeFocused(fpid) : nil
                    let strays =
                        stageNow.isEmpty
                        ? []
                        : every.filter {
                            $0.windowLayer == 0 && $0.frame.width > 200 && !ofChrome($0)
                                && $0.owningApplication?.processID != me
                                && stageNow.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
                        }
                    let displays = content?.displays  // only these go on: the whole content holds thousands of windows
                    self.landed {  // Not in a flight: its commit cost 11 ms there.
                        // review: an answer that came after the 10 s watchdog asked again
                        // is old; the new look applies
                        guard n == self.refreshN else { return }
                        // review: read before closed tiles go, or Chrome's last tile
                        // closing no longer jumps
                        let wasFamily = self.familyFront
                        // One commit: updateLOD and layoutMap committed up to 3 times, each
                        // a wait while the window server is behind (refresh 89.9 ms at a
                        // YouTube start, frame F2)
                        let t0 = CACurrentMediaTime()
                        CATransaction.begin()
                        defer {
                            let c0 = CACurrentMediaTime()
                            CATransaction.commit()
                            slow("refresh commit", c0)
                            slow("refresh", t0)
                        }
                        self.refreshing = false
                        // the new-window menu's names before its first open (askProfiles
                        // waits 30 s between asks)
                        if self.profileNames.isEmpty { self.askProfiles() }
                        guard let displays else {
                            let allowed = CGPreflightScreenCaptureAccess()
                            log("window list failed: \(err?.localizedDescription ?? "?") | preflight=\(allowed)")
                            // Without the permission every ask can raise a dialog: ask
                            // again only on a click or return to the app. With it, one
                            // failed look stopped every later one until a click
                            // (BREAK-IT 3).
                            if allowed {
                                self.lookDue = true
                            } else {
                                self.denied = true
                                self.deniedAt = CACurrentMediaTime()
                            }  // due: the 2 s timer asks again
                            return
                        }
                        // A fetch begun before a display change holds
                        // the old SCDisplay; it would undo restreamStage and freeze every
                        // later stream.
                        if self.stageGen == gen0 {
                            let ids = self.stageIDs
                            Tile.stages = displays.filter { ids.contains($0.displayID) }
                        }
                        let onStage = { (id: CGWindowID) -> Bool in
                            !full.contains(id)
                                && (frames[id].map { self.stageBounds.contains(CGPoint(x: $0.midX, y: $0.midY)) }
                                    ?? false)
                        }
                        // the window you asked for never came
                        if self.pendingSpot != nil, CACurrentMediaTime() > self.pollFast { self.pendingSpot = nil }
                        // Every Chrome browser window is a workbench window (this desktop,
                        // another, full screen), and so is every window of a web app (X:
                        // its process holds only its windows). Another Chromium browser's
                        // windows only when you asked for it (its DevTools and pop-ups stay
                        // yours). Plus the one you asked for. The asked process: Launch
                        // Services answers late on a cold start, so until then it is found
                        // by bundle id.
                        if self.pendingSpot != nil, self.pendingPid == 0 {
                            let want = self.lastAsk?.app.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? chromeID
                            self.pendingPid = apps.first { $0.bundleIdentifier == want }?.processIdentifier ?? 0
                        }
                        // One window per ask: the one Chrome's notice moved, else the first
                        // new one of the asked profile (row 1 of review code-3).
                        var asked =
                            self.pendingSpot == nil
                            ? nil
                            : self.pendingTaken
                                ?? chromeWins.filter {
                                    $0.windowID > self.pendingAfter && known[$0.windowID] != nil
                                        && $0.title?.isEmpty == false && owner[$0.windowID] == self.pendingPid
                                        && isAskedWindow(
                                            titles[$0.windowID] ?? $0.title, profile: self.pendingProfile,
                                            incognito: self.pendingIncognito, profiles: self.pendingProfiles)
                                }.map(\.windowID).min()
                        self.pipLook(pips)
                        pipKeep(there)
                        self.outMarks.filter { !there.contains($0.expect) }.forEach(self.unmarkOut)
                        self.movedOut = self.movedOut.filter { there.contains($0.key) }
                        // one you closed on the desktop
                        self.comingBack = self.comingBack.filter { there.contains($0.key) }
                        let wins = chromeWins.filter { w in
                            if self.movedOut[w.windowID] != nil { return false }
                            if self.tiles[w.windowID] != nil { return true }
                            guard !self.places.isEmpty, w.title?.isEmpty == false, known[w.windowID] != nil else {
                                return false
                            }
                            return w.windowID == asked || self.comingBack[w.windowID] != nil || onStage(w.windowID)
                                || isBrowserWindow(titles[w.windowID]) || owner[w.windowID].map(shims.contains) == true
                        }.sorted { $0.windowID < $1.windowID }
                        let alive = Set(wins.map(\.windowID))
                        self.choose(self.chosen.intersection(alive))
                        var lostFocus = false
                        var pileChange = false
                        let prevSeeded = self.seeded
                        let prevZ = self.zOrder
                        let prevStaged = Set(self.tiles.values.filter(\.staged).map(\.id))
                        let prevMini = Set(self.tiles.values.filter { $0.paused == .minimized }.map(\.id))
                        let was = Set(self.tiles.keys)
                        for (id, t) in self.tiles where !alive.contains(id) {
                            self.graveyard.append(
                                (t.window?.title ?? "", CGPoint(x: t.layer.frame.midX, y: t.layer.frame.midY)))
                            if self.focus === t {
                                self.focus = nil
                                lostFocus = true
                            }
                            self.forget(t)
                            // page titles (mail subjects) go to the log only in test
                            // runs
                            log("closed: window \(id)\(hooks ? " \"\(t.window?.title ?? "")\"" : "")")
                        }
                        if self.pendingSpot == nil, !alive.isSuperset(of: was),
                            !self.tiles.values.contains(where: \.closing)
                        {
                            self.pollFast = 0
                        }  // the last one is gone: no 3 s of full looks after it
                        self.graveyard.removeFirst(max(0, self.graveyard.count - 50))
                        // names the part of a slow refresh (45 and 95 ms at
                        // a close, run.log 112 s)
                        slow("refresh, up to the closed tiles", t0)
                        // The pointer was in a window that closed; clicks would
                        // land on the bare stage
                        if let i = self.inside, self.tiles[i.id] !== i { self.leaveTile(why: "closed") }
                        // Chrome gives the keyboard to its next window, maybe one of your
                        // own behind the canvas. Only while Chrome is in front
                        // (with Chukki in front the keys are the canvas's, after a close
                        // mark), and the view goes along.
                        if lostFocus, self.pendingSpot == nil, wasFamily {
                            // a card of an open stack closed: the next one is of the
                            // stack too
                            let here = { (t: Tile) in self.fan == nil || self.fanned(t.id) }
                            if let t = focusedNow.flatMap({ self.tiles[$0] }).flatMap({ here($0) ? $0 : nil })
                                ?? self.tiles.values.filter({ $0.staged && here($0) }).max(by: { $0.used < $1.used })
                            {
                                self.jump(to: t, felt: false)
                            } else if self.window?.isOnActiveSpace == true {
                                (NSApp.delegate as? AppDelegate)?.back()
                            }  // never pull you back from another desktop
                        }
                        // Chrome's notices (close, title, full screen, menus) from the
                        // first look. A new pid after a Chrome restart gets a new observer;
                        // the loop below asks for every tile's notices (watchClose).
                        self.unwatch(keep: pids)
                        // one observer per process; a web app that quit loses its observer
                        pids.forEach(self.watchChrome)
                        for w in wins {
                            if let t = self.tiles[w.windowID] {
                                t.window = w
                                if let p = owner[w.windowID] { t.ownerPid = p }
                                if let e = known[w.windowID] {
                                    t.ax = e
                                    self.watchClose(t)
                                    if let pr = profileIn(titles[w.windowID]) { t.profile = pr }
                                }
                                self.name(t)
                                if !t.asked, self.inside !== t, CACurrentMediaTime() - t.born < 2,
                                    // A reopened window whose title came late. Within 2 s only, and not under your pointer:
                                    // a new tab that loads "Google" would slide away while you type.
                                    let i = self.graveyard.lastIndex(where: { $0.title == w.title })
                                {
                                    let old = self.graveyard.remove(at: i).centre
                                    let c = freeSpot(near: old, among: self.occupied(not: t), size: self.spotSize)
                                    // it slides home on the arrange spring, it
                                    // does not jump; whole points
                                    self.glideTiles([t.id: c], from: nil)
                                    log(
                                        "new: window \(w.windowID) is a reopened one, \(c == old ? "back at its old spot" : "its old spot is taken, it goes beside")"
                                    )
                                    if self.focus === t { self.glide(to: self.tileView(t)) }
                                }
                                // You can drag, zoom or minimise the real window
                                // inside its tile; it goes back when no mouse
                                // button is down. A minimized window stays so: its
                                // tile shows the Minimized look (Loader.swift,
                                // DESIGN.md section 4).
                                if t.staged, full.contains(w.windowID), t0 - readAt < 0.1, self.keepsPage(t) {
                                    self.pageStart(t)
                                }  // its notice did not come
                                if self.page?.id == w.windowID {
                                    if !full.contains(w.windowID) {
                                        self.pageCheck(t)
                                    } else if !self.fills(t), self.outs.isEmpty {
                                        self.askPageOut(t)
                                    }
                                    continue
                                }
                                if t.staged, t0 - readAt >= 0.1, let r = self.place(t),
                                    !(frames[w.windowID].map { near($0, r) } ?? true)
                                {
                                    self.lookDue = true
                                }  // an old answer moves nothing, but it asks again
                                if t.staged, t0 - readAt < 0.1, w.windowID != nativeTestID, w.windowID != self.peeking,
                                    NSEvent.pressedMouseButtons == 0, let r = self.place(t), !mini.contains(w.windowID),
                                    full.contains(w.windowID) || !(frames[w.windowID].map { near($0, r) } ?? true)
                                {
                                    if full.contains(w.windowID) { t.hold(nil) }
                                    t.staged = false
                                    self.stageIt(t)
                                }
                                continue
                            }
                            var centre = CGPoint.zero
                            let mine = w.windowID == asked
                            // After Chrome restarts its windows have new numbers: a
                            // last-run window not back yet, with the same title, gives
                            // its place, name and colour to this one. ponytail: title
                            // match; a page whose title changed while Chrome was closed
                            // lands beside the tile you work in.
                            let heir =
                                mine || self.savedPlaces[String(w.windowID)] != nil
                                ? nil
                                : self.launchWaiting().sorted().first { k in
                                    CGWindowID(k).map { !alive.contains($0) } == true && (w.title ?? "").count > 0
                                        && self.tileTitles[k]?.hasPrefix(w.title ?? "") == true
                                }
                            if let k = heir {
                                self.rekey(k, to: String(w.windowID))
                                log(
                                    "new: window \(w.windowID) takes the place of window \(k) of the last run, same title"
                                )
                            }
                            let ph =
                                mine
                                ? self.asking
                                : self.loaders.first {
                                    $0.expect == w.windowID || heir.flatMap(CGWindowID.init) == $0.expect
                                }  // Loader.swift: the placeholder this window fills in
                            // a saved pile: its cards lie over each other on purpose
                            let inPile = self.piles.contains { $0.contains(w.windowID) }
                            if mine, let s = self.pendingSpot {
                                centre = s
                                self.pendingSpot = nil
                                self.pollFast = 0
                                asked = nil
                            } else if let ph, ph.card != .zero {
                                centre = ph.layer.position
                            }  // where its mark is
                            // A window that comes back (File > Re-open closed) has a
                            // new number: same title, newest first. ponytail: title
                            // match, as above.
                            else if let p = self.savedPlaces[String(w.windowID)], p.count >= 2 {
                                centre = CGPoint(x: p[0], y: p[1])
                            }  // where it was when this app last ran
                            else if let i = self.graveyard.lastIndex(where: { $0.title == w.title }) {
                                centre = self.graveyard.remove(at: i).centre
                            } else {
                                centre = self.besideFocus()
                            }
                            // Its own place from the last run, however close you set
                            // it. Before, each start spread a Fill Screen layout back
                            // out to full-size gaps.
                            let kept = !mine && ph != nil && self.savedPlaces[String(w.windowID)] != nil
                            if !inPile, !kept, ph?.card ?? .zero == .zero {
                                centre = freeSpot(near: centre, among: self.occupied(not: ph), size: self.spotSize)
                            }  // no new tile lies over another or a placeholder, wherever its spot came from
                            let t = self.add(
                                id: w.windowID, window: w, size: CanvasView.workSize, centre: centre,
                                appearing: ph == nil)
                            if let ph { self.takeOver(ph, by: t) }
                            if inPile { pileChange = true }
                            t.ax = known[w.windowID]
                            t.asked = mine
                            self.watchClose(t)
                            // when it last had the keyboard, from the last run
                            if let p = self.savedPlaces[String(w.windowID)], p.count > 2 { t.used = p[2] }
                            // your scale and its size preset (Sizes.swift): the stage
                            // look gives the window that size
                            if let p = self.savedPlaces[String(w.windowID)], p.count > 5 {
                                let cap = CanvasView.workSize
                                self.setSize(
                                    t, size: CGSize(width: min(p[4], cap.width), height: min(p[5], cap.height)),
                                    zoom: p[3], centre: t.layer.position)
                            }
                            if let ph, ph.card != .zero { self.openMark(ph, t) }  // at the size it has now
                            // On the hidden display before this app started, or a
                            // last-run window macOS brought back late: leave Chrome's
                            // focus and the view alone. Not new for Chrome (older
                            // number than any seen at the last look): it joins quietly.
                            let back =
                                // the last one back: the view goes to it
                                self.comingBack.removeValue(forKey: w.windowID) != nil && self.comingBack.isEmpty
                            if !back,
                                !self.seeded
                                    || (!mine
                                        && (self.savedPlaces[String(w.windowID)] != nil || w.windowID <= self.lastMaxID))
                            {
                                t.fresh = false
                            }
                            self.launchIDs.remove(String(w.windowID))  // seen: from now on it is a tile like any other
                            t.profile = profileIn(w.title) ?? (mine ? self.pendingProfile : nil)
                            t.incognito = mine ? self.pendingIncognito : w.title?.hasSuffix("(Incognito)") == true
                            t.ownerPid = owner[w.windowID] ?? 0
                            if let p = owner[w.windowID], p != cpid,
                                let a = apps.first(where: { $0.processIdentifier == p })
                            {  // a web app or another browser: its icon and name in the strip
                                t.appName = a.localizedName
                                t.appIcon = a.icon
                                t.mono.contents = a.icon?.layerContents(forContentsScale: 2)
                                t.mono.backgroundColor = nil
                                self.layoutStrip(t)
                            }
                            #if HOOKS
                                if mine, hooks, self.hookAfter != .max {
                                    UserDefaults.standard.set(
                                        Array(
                                            ((UserDefaults.standard.array(forKey: "hookWindows") as? [Int]) ?? [])
                                                .suffix(19)) + [Int(w.windowID)], forKey: "hookWindows")
                                }  // tests: do=close <id> may close it later
                            #endif
                            t.slot = self.freeSlot(not: t)
                            self.invalidateSlotCache()
                            self.name(t)
                            log(
                                "new: window \(w.windowID) \(mine ? "asked" : "from \(t.appName ?? "Chrome")")\(hooks ? " \"\(w.title ?? "")\"" : "") -> place \(t.slot)"
                            )
                            if mine { self.stageIt(t) } else { self.dropped(t) }
                        }
                        slow("refresh, up to the new windows", t0)
                        // Review: Chrome or a web app came to the front before it had a
                        // tile, so the hot keys were given back; take them now that it has
                        // one.
                        if let d = NSApp.delegate as? AppDelegate, d.hotKeys.isEmpty, self.familyFront {
                            d.onFront?(NSWorkspace.shared.frontmostApplication)
                        }
                        // Another app's window that opened on the hidden display (macOS
                        // opens new windows where the active window is): bring it to the
                        // real screen.
                        for w in strays where self.tiles[w.windowID] == nil {
                            guard let pid = w.owningApplication?.processID else { continue }
                            let id = w.windowID
                            let who =
                                "\(w.owningApplication?.applicationName ?? "?") (process \(pid), bundle \(w.owningApplication?.bundleIdentifier ?? "?"))"
                            // that app answers when it can; this app's main thread does
                            // not wait for it
                            axQueue.async {
                                guard let e = axMap(pid)[id] else { return }
                                var pos = CGPoint(x: 80, y: 80)
                                AXUIElementSetAttributeValue(
                                    e, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &pos)!)
                                log("rescued window \(id) of \(who) from the hidden display")
                            }
                        }
                        self.lastMaxID = maxID
                        // The stage has no places for about 3 s; a look before
                        // that adopts nothing
                        if !self.places.isEmpty {
                            if !self.seeded { self.restoreView() }
                            self.seeded = true
                        }
                        // closed windows leave their piles (not before the first look with
                        // places: nothing is adopted then)
                        if self.seeded, !self.tiles.isEmpty {
                            // the last run's windows that macOS has not brought back
                            // yet keep their place in their pile (row 2 of review
                            // code-3)
                            let wait = self.launchWaiting()
                            let gone = Set(self.piles.joined()).filter {
                                self.tiles[$0] == nil && !wait.contains(String($0))
                            }
                            if !gone.isEmpty {
                                self.piles = without(self.piles, gone)
                                pileChange = true
                            }
                        }
                        if pileChange { self.settlePiles() }
                        self.zOrder = z
                        self.pausedLooks(mini: mini)
                        if let i = self.inside, mini.contains(i.id) {
                            log("in: window \(i.id) was minimized, pointer back on the canvas")
                            self.leaveTile(why: "minimized")
                            // command-M in the tile: the pointer was left over the bare
                            // stage, and the next click went to Finder's desktop
                        }
                        // the state card (zero windows, Chrome gone) follows within 1 s:
                        // report() asks checkState, 2 system calls each, once a second
                        self.savePlaces()
                        self.renumber()
                        // Command-H in a tile hides every Chrome window, also
                        // those on the stage: every tile goes blank. Only while you look at
                        // the canvas, and only an app with a tile (an Edge you hid stays
                        // hidden).
                        for c in apps
                        where NSApp.isActive && c.isHidden
                            && self.tiles.values.contains(where: { $0.pid == c.processIdentifier })
                        {
                            log("chrome: \(c.localizedName ?? "?") was hidden, the tiles would be blank: unhide")
                            c.unhide()
                        }
                        let changed =
                            !prevSeeded || alive != was || pileChange || z != prevZ
                            || self.tiles.values.contains { $0.lod.res == 0 }
                            || Set(self.tiles.values.filter(\.staged).map(\.id)) != prevStaged
                            || Set(self.tiles.values.filter { $0.paused == .minimized }.map(\.id)) != prevMini
                        if changed || !self.settled {
                            self.settled = false
                            // a full pass now when the view rests, else at the next rest; new
                            // tiles get their stream at once
                            self.updateLOD()
                            self.layoutMap()
                        }
                    }
                }
            }
        }
    }

    /// A tile goes: its window closed, or you moved it out (MoveOut.swift).
    func forget(_ t: Tile) {
        if let p = page, p.id == t.id {
            page = nil
            if p.mine, full?.id == t.id { full = nil }
        }  // the focus it brought goes with it
        t.stop()
        if let w = lids.removeValue(forKey: t.id) {
            w.alphaValue = 0
            lidPool.append(w)
            t.setLidded(false)
            armLidTrim()
        }
        tiles[t.id] = nil
        if let sp = splitPair, sp.left == t.id || sp.right == t.id { endSplitPair(animated: false) }
        dropTileSnaps(t.id)
        unpinLive(t.id)
        fitted[t.id] = nil
        closeWatched.remove(t.id)
        miniClosed.remove(t.id)
        hold = holdStep(hold, .gone(t))  // not yours any more, and its last picture (about 27.6 MB) is let go
        // the metal layer's 2 drawables (54 MB) and its hold on the tile go now, not at the next report
        if directTile === t { endDirect(keep: false) }
        if picked === t { showPick(nil) }
        if hovered === t { hover(nil) }
        if target === t { target = nil }
        if fanned(t.id) { refan() }  // the other cards close the gap
    }

    /// A floating window that does not show over the full-screen canvas goes back to the stage. Meet's small
    /// window lay on the desktop behind the canvas, and Chrome opens the next one where the last one was: on
    /// the desktop, so macOS left the canvas for it. A window that does show over the canvas stays; so does one
    /// on the desktop you are on.
    func pipsHome() {
        guard window?.occlusionState.contains(.visible) == true else { return }
        for (id, pip) in pipsOut {
            guard let i = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first else {
                pipsOut[id] = nil
                continue
            }  // closed
            guard i[kCGWindowIsOnscreen as String] as? Bool != true else { continue }
            pipsOut[id] = nil
            axQueue.async {
                var p = pip.home
                let ok =
                    AXUIElementSetAttributeValue(pip.e, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
                    == .success
                log(
                    "pip: floating window \(id) does not show over the canvas, \(ok ? "back on the stage" : "could not go back to the stage")"
                )
                DispatchQueue.main.async { self.lookDue = true }  // it is drawn on the canvas now (Pip.swift)
            }
        }
    }
    // Chrome says so the instant it makes a window: the window you asked for goes to the hidden display right
    // then, before the 0.3 s poll, so it does not sit on your screen and jump away.
    func watchChrome(_ pid: pid_t) {
        guard watchers[pid] == nil else { return }
        var o: AXObserver?
        guard
            AXObserverCreate(
                pid,
                { _, e, n, me in
                    let v = Unmanaged<CanvasView>.fromOpaque(me!).takeUnretainedValue()
                    if ![kAXTitleChangedNotification, kAXMenuOpenedNotification, kAXMenuClosedNotification].contains(
                        n as String), n as String != kAXMovedNotification || v.peeking == nil
                    {
                        v.lookDue = true
                        // these three change no window; a move while one steps out for its
                        // picture is that step (Saver.swift)
                    }
                    switch n as String {
                    case kAXUIElementDestroyedNotification: v.chromeClosedWindow(e)
                    case kAXTitleChangedNotification: v.chromeRetitled(e)
                    case kAXResizedNotification: v.chromeResized(e)
                    // a menu of Chrome's own (AppKit) is seen now, not at the next poll; the
                    // poll stays for menus that do not say so
                    case kAXMenuOpenedNotification, kAXMenuClosedNotification: v.lookMenus()
                    case kAXWindowCreatedNotification:
                        v.pollFast = max(v.pollFast, CACurrentMediaTime() + 1.5)
                        v.chromeMadeWindow(e)
                        // a look right now may find it with no title yet and pass it over
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { v.lookDue = true }
                    default: break  // moved, to the Dock, back from it: the next look
                    }
                }, &o) == .success, let o
        else {
            if watchMissed.insert(pid).inserted { log("watch: no observer for process \(pid)") }
            return
        }  // tried each refresh, logged once per process
        let me = Unmanaged.passUnretained(self).toOpaque()
        axQueue.async {
            let add = { (n: String) in
                AXObserverAddNotification(o, AXUIElementCreateApplication(pid), n as CFString, me) == .success
            }
            if add(kAXWindowCreatedNotification) {
                _ = add(kAXMenuOpenedNotification)
                _ = add(kAXMenuClosedNotification)
                return
            }  // refused: the menus are not asked for too, each can hold every raise behind it for 1 s
            // a browser that just started does not answer yet: watched again at the next look, or its
            // new windows would come up to 10 s late for the whole run
            DispatchQueue.main.async {
                guard self.watchers[pid] === o else { return }
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
                self.watchers[pid] = nil
                self.lookDue = true
                // their notices went with it: the next observer asks again, or their close, title
                // and size came up to 10 s late for life
                self.closeWatched.subtract(self.tiles.values.filter { $0.pid == pid }.map(\.id))
                log("watch: process \(pid) did not answer, watched again at the next look")
            }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
        watchers[pid] = o
        watchMissed.remove(pid)
    }
    /// The observers of processes that quit (Chrome, or a web app after its last window closed): no dead source
    /// stays. Their tiles left closeWatched as they went (window numbers are unique across processes).
    func unwatch(keep pids: Set<pid_t>) {
        watchMissed.formIntersection(pids)  // one that quit made every 2 s look a full one for the rest of the run
        for (p, o) in watchers where !pids.contains(p) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
            watchers[p] = nil
            log("watch: process \(p) quit, its observer removed")
        }
    }
    /// Chrome says the instant a window is destroyed; the 2 s list was late. Asked once per tile.
    func watchClose(_ t: Tile) {
        guard let pid = t.pid, let o = watchers[pid], let e = t.ax, closeWatched.insert(t.id).inserted else { return }
        let id = t.id
        let me = Unmanaged.passUnretained(self).toOpaque()
        // Each ask is a round trip to Chrome: at launch, with Chrome busy moving its windows, they held the
        // main thread for 787 to 931 ms.
        axQueue.async {
            let ok = [.success, .notificationAlreadyRegistered].contains(
                // already: a window you moved out and brought back
                AXObserverAddNotification(o, e, kAXUIElementDestroyedNotification as CFString, me))
            for n in [
                kAXTitleChangedNotification, kAXResizedNotification, kAXMovedNotification,
                kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
            ] { AXObserverAddNotification(o, e, n as CFString, me) }
            if !ok { DispatchQueue.main.async { self.closeWatched.remove(id) } }  // asked again at the next refresh
        }
    }
    /// A page asked for full screen (YouTube's f): Chrome resizes the window into a Space of its own. The tile
    /// holds its picture at once and the window is asked back out on this first word; the hold ends 0.4 s after
    /// it is back (reached). Every question to Chrome here waits on axQueue: on the main thread the window
    /// number alone was a round trip to a busy Chrome, with gaps of 113 to 373 ms.
    func chromeResized(_ e: AXUIElement) {
        axQueue.async {
            guard let id = axWindowID(e) else { return }
            // Chrome sized the window itself (a double-click on its tab strip zooms it, Window > Zoom).
            guard axBool(e, "AXFullScreen") else {
                // A size Chrome holds, not a step: read again after 150 ms (a zoom's motion, a full
                // screen before AXFullScreen flips, a display change).
                DispatchQueue.main.async { if self.page?.id == id, let t = self.tiles[id] { self.pageCheck(t) } }
                guard let f = axFrame(e) else { return }
                return self.settled(e, id, f.size)
            }
            // the hold before the ask: the menu look must not grow the picture for full screen's notice
            // (run.log 86 s)
            DispatchQueue.main.async {
                // yours, on your desktop: a film there stays in full screen
                guard self.movedOut[id] == nil else { return }
                let t = self.tiles[id].flatMap { $0.window != nil ? $0 : nil }
                if let t, self.keepsPage(t) || self.page?.id == id { return self.pageStart(t) }
                t?.hold(nil)
                if !keepFull {
                    axQueue.async { AXUIElementSetAttributeValue(e, "AXFullScreen" as CFString, kCFBooleanFalse) }
                }
                guard let t else { return }
                log("full screen: window \(id) asked out, its tile holds its picture")
                if t.staged, t.id != nativeTestID {
                    t.staged = false
                    self.stageIt(t)
                }
            }
        }
    }
    /// The size is taken once it held 150 ms and the mouse button is up: a drag of the edge that pauses with
    /// the button down moved the window back under the pointer (BREAK-IT 11). A newer size ends this look; its
    /// notice starts the next.
    func settled(_ e: AXUIElement, _ id: CGWindowID, _ size: CGSize) {
        axQueue.asyncAfter(deadline: .now() + 0.15) {
            guard !axBool(e, "AXFullScreen"), axFrame(e)?.size == size else { return }
            if CGEventSource.buttonState(.combinedSessionState, button: .left) { return self.settled(e, id, size) }
            DispatchQueue.main.async { self.chromeSized(id, size) }
        }
    }
    /// A window at its place got another size from Chrome (this app's own moves give it its tile's size, so
    /// their notices change nothing). The tile takes it at once (takeSize) and the window goes back at that
    /// size (a zoom fills the stage). Before, this waited for the 2 s list. Not on the way out: the size is
    /// then its own from before this app (letGo), and a canvas opened again kept it.
    func chromeSized(_ id: CGWindowID, _ size: CGSize) {
        guard !Tile.quitting, let t = tiles[id], t.window != nil, t.staged, t.id != nativeTestID, !held(t),
            page?.id != id, abs(size.width - t.size.width) > 2 || abs(size.height - t.size.height) > 2
        else { return }
        log("size: window \(id) sized by Chrome to \(Int(size.width))x\(Int(size.height))")
        if full?.id != id { takeSize(t, size) }  // in focus it goes back to the whole screen
        t.staged = false
        stageIt(t)
    }
    /// Chrome says the moment a title changes; it is read off the main thread and the strip takes it at once.
    func chromeRetitled(_ e: AXUIElement) {
        axQueue.async {
            guard let id = axWindowID(e), let s = axString(e, kAXTitleAttribute) else { return }
            let page = s.range(of: " - Google Chrome").map { String(s[..<$0.lowerBound]) } ?? s
            DispatchQueue.main.async {
                if let t = self.tiles[id], t.tabTitle != page {
                    t.tabTitle = page
                    self.name(t)
                    if t.media != .quiet || soundSaid(title: page, tabs: []) != nil || self.mediaOn && t.isWeb,
                        // A title that scrolls
                        CACurrentMediaTime() - self.mediaAt > 0.5
                    {
                        self.lookMedia()
                    }
                }
            }  // another song, or a web app that begins beside a page that plays
        }
    }
    /// Sound in the strip. Every 2 s: does any Chrome process play or record audio (Core Audio)? Only then the
    /// tab strips are read, off the main thread, for a tab whose name says it plays or records. Asking every
    /// tab of every window every 2 s (about 370 round trips) on axQueue made a jump's raise wait. So this has
    /// its own queue; all windows are asked only when sound starts and every 10 s, and the 2 s looks ask only
    /// windows showing a mark.
    func lookMedia() {
        guard !Tile.quitting else { return }
        let asked = CACurrentMediaTime()
        if soundWatch != nil, !mediaOn, !tiles.values.contains(where: { $0.media != .quiet }), !mediaAgain,
            asked - mediaAt < 15.0
        {
            return
        }
        if window?.isOnActiveSpace == false, playBar == nil, !mediaAgain, asked - mediaAt < 6.0 { return }
        layoutPlay()
        guard !mediaBusy else {
            mediaAgain = true
            return
        }  // a hung Chrome: no pile of looks on mediaQueue, one when this ends
        let all = tiles.values.filter { $0.window != nil && $0.ax != nil }.map {
            (
                $0, $0.ax!, $0.tabStrip ?? ($0.isWeb ? $0.ax : nil),
                // A web app: its whole window above the page
                $0.media != .quiet,
                // Main thread's
                $0.tabTitle ?? $0.window?.title ?? "",
                $0.isWeb ? ($0.appName ?? "", $0.profile) : nil as (String, String?)?
            )
        }
        let shown = all.contains { $0.3 }
        let canvasVisible = window?.occlusionState.contains(.visible) == true && window?.isOnActiveSpace != false
        let sweep =
            asked - sweptAt > 9.5 || !mediaOn
            // Chrome marks the page up to 4 s after its sound
            || asked - soundOnAt < 5
            // After a press of the bar's key, all windows at each look (strayKey). Otherwise all
            // windows at the first look that hears sound, then every 10 s (not every look while no mark
            // shows: Edge playing music, a silent AudioContext).
            || asked - (playAsk.values.map(\.at).max() ?? -99) < 12
        // Zero-AX fast path: when the optional MV3 ExtensionBridge is connected, check audible tabs directly.
        if ExtensionBridge.shared.isConnected {
            let audible = ExtensionBridge.shared.audibleTabs()
            if !audible.isEmpty {
                for t in tiles.values {
                    let wt = t.tabTitle ?? t.window?.title ?? ""
                    let bridgeTabs = ExtensionBridge.shared.tabs(forWindowID: t.id, title: wt)
                    if let playing = bridgeTabs.first(where: \.audible) {
                        if t.media == .quiet { t.media = .audio }
                        t.soundOf = playing.title
                    }
                }
            }
        }
        // a call in a browser with no window here is not ours; Chrome's own helper plays for its web apps
        let ids = Set(all.compactMap { $0.0.app?.bundleIdentifier }).union([chromeID])
        if sweep { sweptAt = asked }  // by the clock: a sound or a new title asks for a look too
        mediaBusy = true
        let marked = tiles.values.contains { $0.media == .recording }
        mediaQueue.async {
            let on = chromeAudio(ids)
            defer {
                DispatchQueue.main.async {  // after the marks below
                    self.mediaBusy = false
                    let known = !all.isEmpty && (!on.input || self.tiles.values.contains { $0.media == .recording })
                    let was = self.mediaKnown
                    let late = self.mediaAt < self.lastMove
                    self.mediaKnown = known
                    self.mediaAt = asked
                    // a call in a window that cannot be told: none is covered
                    if !known, was, self.window?.occlusionState.contains(.visible) == true { self.lid([]) }
                    if known, !was || late {
                        self.settled = false
                        self.wake()
                    }  // now windows may be covered (mayCover, CanvasView+LOD.swift)
                    if self.mediaAgain {
                        self.mediaAgain = false
                        self.lookMedia()
                    }
                }
            }
            DispatchQueue.main.async {
                let was = self.mediaOn
                self.mediaOn = on.output || on.input
                if self.mediaOn, !was { self.soundOnAt = asked }
                // Core Audio asks the audio service: off the main thread (review: a round trip each
                // 2 s could cost a frame)
            }
            if on.output {
                self.soundFrom = self.soundFrom ?? asked
                all.forEach { $0.0.songKnown = false }
            } else {  // no sound: the marks that stand now are old (webSounds)
                self.soundFrom = nil
                for a in all where a.5 != nil && !a.0.songKnown {
                    guard let s = axString(a.1, kAXTitleAttribute) else { continue }
                    a.0.songKnown = true
                    a.0.songOld = soundSaid(title: s, tabs: []) == nil ? nil : s
                    a.0.songNew = a.0.songOld == nil
                }
            }
            guard on.output || on.input || shown else { return }
            let call = on.input && !marked  // a call began: find its window now, not at the next sweep
            let ws = all.filter {
                // A few questions: its window has no tabs
                sweep || call || $0.3 || $0.5 != nil
                    // A player was found there
                    || $0.0.songKeysHeard[1] != nil
                    // Its title says so
                    || soundSaid(title: $0.4, tabs: []) != nil
            }.map { ($0.0, $0.1, $0.2, $0.4, $0.5) }
            var old: [Tile] = []
            let pages = ws.compactMap(\.0.songPage)
            if on.output, canvasVisible, !pages.isEmpty {
                pages.forEach(stirPage)
                usleep(25_000)
            }  // a covered page tells what changed only when asked
            var found = ws.map {
                t, ax, strip, title, web -> (Tile, Media, AXUIElement?, String?, Song?, SongSpot?, Bool?) in
                guard on.output || on.input else { return (t, .quiet, strip, nil, nil, nil, nil) }
                let title = axString(ax, kAXTitleAttribute) ?? title
                let s = strip ?? findTabStrip(ax)
                let names = s.map(tabNames) ?? []
                // The title of now: Chrome sends no notice when a sound ends, and the kept one said
                // "Audio playing" for good.
                let of = soundSaid(title: title, tabs: names)
                var m = mediaSaid(title: title, tabs: names)
                let key = m == .recording ? nil : t.songKeysHeard[1]
                let own = key.flatMap(keyPlays)  // the page's own word goes before the browser's mark
                if let key, own == nil, axString(key, kAXRoleAttribute) == nil {
                    t.songName = nil
                    t.songAt = -99
                    t.songKeysHeard = [nil, nil, nil]
                    t.songPage = nil
                    if web == nil {
                        t.songBar = nil
                        t.songSlides = false
                    }
                }  // the page made a new button: the player is read again (songOf), or went
                if own == false, t.keyWas == true { t.stoodAt = asked }
                if own == true, t.keyWas == false { t.playedAt = asked }
                if own != nil {
                    t.keyWas = own
                    t.keySaid = own
                }  // lookKeys compares with it: an older word there hid the next change for 2 s
                let beside = names.contains { n in
                    soundSaid(title: "", tabs: [n]).map { !$0.isEmpty && !title.contains($0) } == true
                }  // another tab of it sounds
                // a window with tabs: its player stands, and another tab may sound. Just stopped:
                // Chrome's mark stays 2 to 4 s, the button is right
                let says = web == nil && own == false && m == .audio && (beside || asked - t.stoodAt > 5) ? nil : own
                if let says {
                    m = says ? .audio : .quiet
                    t.songOld = !says && web != nil && t.songName == nil ? title : nil
                    t.songNew = true  // a page of posts can take the key away again: the mark it leaves is an old one
                    // Chrome's mark comes up to 2 s after the key changed. Later, muted: it
                    // plays, and nothing sounds. A page that names no song can have a Pause for
                    // something else
                    if web == nil || t.songName == nil, says == true, of == nil, asked - t.playedAt > 4 { m = .quiet }
                } else if m == .audio, web != nil {  // not read while its old mark says nothing
                    var moved = false
                    var stands = false  // its place in the song, until something proved that it plays
                    if !t.songNew, let sec = t.songBar.flatMap(sliderSpot)?.at {
                        if t.songAtSec < 0 {
                            t.songAtSec = sec
                            t.songSecAt = asked
                        } else if abs(sec - t.songAtSec) > 0.5 {
                            moved = true
                        } else {
                            stands = asked - t.songSecAt > 2
                        }
                    }
                    // a mark that stood there before this app looked, of a song that does not
                    // move on
                    if stands, t.songOld == nil { t.songOld = title }
                    if webSounds(title: title, old: t.songOld, moved: moved) {
                        if t.songOld != nil || moved {
                            t.songNew = true
                            t.songAtSec = -1
                        }
                        t.songOld = nil
                    } else {
                        m = .quiet
                        old.append(t)
                    }
                } else if web != nil {
                    t.songOld = nil
                    t.songNew = true
                }
                if web == nil, m == .audio, t.songKeysHeard[1] == nil, asked - t.songAt > 5,
                    soundSaid(title: title, tabs: []) != nil, let page = pageIn(ax)
                {  // the tab in front sounds: its key now, not at your first press
                    t.songAt = asked
                    stirPage(page)
                    usleep(25_000)
                    let keys = keysIn(page)
                    if let b = keys[1], openKey(b) {
                        t.songKeysHeard = keys
                        t.songPage = pageOf(b)
                        t.songBar = lineIn(page)
                        t.songSlides = t.songBar.map(canSlide) ?? false
                    }
                }
                let song = m == .audio ? web.map { self.songOf(t, ax, of ?? title, $0.0, $0.1) } : nil
                // the first look at a player: its mark may be an old one
                let told = says ?? (song == nil ? nil : t.songKeysHeard[1].flatMap(keyPlays))
                if told == false { m = .quiet }
                let post =
                    web == nil && m == .audio
                    // a page of posts in a window with tabs; any other: the tab's title
                    ? (soundSaid(title: title, tabs: []) == nil ? nil : self.posted(t, ax)) ?? Song() : nil
                return (
                    t, m, names.isEmpty ? nil : s, of, song ?? post,
                    song == nil && !(web == nil && own != nil) ? nil : t.songBar.flatMap(sliderSpot), told
                )  // no names: the list is gone (tabs moved to the side), found again at the next look
            }
            // A browser's tab sounds, and Chrome says that at once: a web app whose mark stood there
            // before this app looked, and that nothing proved since (a new title, a slider that moved),
            // has an old one. At the start, YouTube Music's mark took the bar from a page that was
            // playing.
            if zip(found, ws).contains(where: { $0.1 == .audio && $1.4 == nil }) {
                for (i, w) in ws.enumerated() where found[i].1 == .audio && w.4 != nil && !w.0.songNew {
                    w.0.songOld = axString(w.1, kAXTitleAttribute)
                    found[i] = (w.0, .quiet, found[i].2, nil, nil, nil, nil)
                }
            }
            // The sound goes on and nothing has had it for 12 s: one with an old mark plays again, read
            // at the next look. Counted from the last window that had it: Chrome's sound ends some
            // seconds after a pause.
            if on.output, found.contains(where: { $0.1 == .audio }) { self.soundFrom = asked }
            if let from = self.soundFrom, asked - from > 12, !found.contains(where: { $0.1 == .audio }) {
                old.forEach { $0.songOld = nil }
            }
            DispatchQueue.main.async {
                for (t, m, s, of, song, spot, says) in found where self.tiles[t.id] === t {
                    t.tabStrip = s
                    if let song, song != t.song {
                        let sameTitle = song.title == t.song?.title
                        // Never replace a known real song with a bare app name (e.g. "YouTube Music").
                        let appName = (t.appName ?? "").lowercased()
                        let isBareApp =
                            !appName.isEmpty
                            && (song.title.lowercased() == appName
                                || song.title.lowercased().hasPrefix(appName + " -")
                                || song.title.lowercased().contains("web player"))
                        let hasReal =
                            t.song.map { !$0.title.isEmpty && $0.title.lowercased() != appName } ?? false
                        if !(isBareApp && hasReal) {
                            if !sameTitle {
                                self.songSpots["\(t.id)"] = nil
                                t.songSince = asked
                                t.artTries = 0
                            }
                            var merged = song
                            if sameTitle, merged.by.isEmpty, let oldBy = t.song?.by, !oldBy.isEmpty {
                                merged.by = oldBy
                            }
                            if merged.cover == nil, sameTitle { merged.cover = t.song?.cover }
                            t.song = merged
                            if t.artOf != merged.title || t.art == nil { self.artLater(t) }
                        }
                    } else if song != nil, t.song?.cover != nil, t.artOf != t.song?.title, t.artTries < 6,
                        asked - t.artAt > 3
                    {
                        self.artLater(t)
                        // The view moved when its picture was due: the app's icon stayed for the whole song
                    }
                    if song != nil || !t.isWeb {
                        t.songKeys = t.songKeysHeard
                        if t.songKeys[1] != nil { t.deaf = false }
                        t.songSlider = t.songSlides ? t.songBar : nil
                    }
                    if let spot, self.sought[t.id].map({ asked > $0 + 1.5 }) ?? true {
                        self.songSpots["\(t.id)"] = spot.after(self.songSpots["\(t.id)"])
                    }
                    if let of, !of.isEmpty, !t.isWeb { t.soundOf = of }
                    if t.media != m, let ax = t.ax { self.chromeRetitled(ax) }
                    if m != .quiet || self.playAsk[t.id] != nil || asked > (self.sought[t.id] ?? -99) + 2 {
                        self.setMedia(t, m)
                        // A player that loads the place you sent it to says for a second that it stands
                    }
                    if let says, let a = self.playAsk[t.id], says == a.on || asked > a.at + 1 {
                        self.playAsk[t.id] = nil
                        // The page has answered
                    }
                }
                self.layoutPlay()
            }
        }
    }
    /// Twice a second while the bar is there: does a player's own button say something else than before? Then
    /// all is looked at now. One question a player, so a stop on the page, by the Mac's own controls or a
    /// headphone's key shows within half a second (it was 2 s, and 4 s in a window with tabs).
    func lookKeys() {
        guard !Tile.quitting, !mediaBusy, window?.occlusionState.contains(.visible) != false else { return }
        let ws = tiles.values.filter { $0.songKeys[1] != nil && ($0.media == .audio || playHeld.contains($0.id)) }
        guard !ws.isEmpty else { return }
        mediaQueue.async {
            let on = ws.compactMap { t in t.songKeysHeard[1].map { (t, $0) } }
            on.forEach { stirPage($0.0.songPage) }
            usleep(25_000)
            var new = false
            for (t, k) in on {
                let p = keyPlays(k)
                if p != t.keySaid {
                    t.keySaid = p
                    new = true
                }
            }
            if new { DispatchQueue.main.async { self.lookMedia() } }
        }
    }
    /// On mediaQueue. The player is read again when its words, the window's title or size changed, and once
    /// more after a new song: Chrome may say the artist a moment after the title. No player found: the title
    /// alone, and a new look for one after 30 s.
    func songOf(_ t: Tile, _ ax: AXUIElement, _ title: String, _ app: String, _ profile: String?) -> Song {
        let now = CACurrentMediaTime()
        let said = songIn(title, app: app, profile: profile)
        let size = axFrame(ax)?.size ?? .zero
        // Keep the last real song read from this player if a transient AX pass returns nothing and the window
        // title is only the bare app name (e.g. YouTube Music or Spotify Web Player).
        let kept = shouldKeepKnownSong(known: t.songHeard, fallback: said, app: app) ? t.songHeard : nil
        if let n = t.songName {
            if t.songTitle == title, t.songSize == size, t.songSure || now - t.songAt < 1.5, axWords(n) == t.songSaid {
                return t.songHeard
            }
        } else if now - t.songAt < (t.songThin ? 1.5 : t.songBar == nil && t.songBlanks > 10 ? 30 : 3) {
            return posted(t, ax) ?? (kept ?? (t.songTitle == title ? t.songHeard : said))
        }  // a slider with no name: a song is there, so soon again
        // A web app just opened shows no page yet (16 elements, no buttons, and the next look was 30 s
        // away).
        let page = pageIn(ax) ?? t.pid.flatMap { wakePage($0, ax) }
        stirPage(page)
        usleep(25_000)
        var p = playerIn(ax)
        // No song named: a button that says Play is another video's, on a page of posts, and it made the
        // one that plays quiet (seen on X).
        if p.keys[1] == nil || p.name == nil && p.keys[1].flatMap(keyPlays) == false, let page { p.keys = keysIn(page) }
        if p.slider == nil, let page { p.slider = lineIn(page) }
        // Narrow/mobile players (e.g. YouTube Music in a narrow window) place the slider above the bottom 110 pt
        // strip, so playerIn missed it and lineIn just found it: search outward around that slider now.
        if p.name == nil, let s = p.slider, let sr = axFrame(s), let wf = axFrame(ax), sr.width > 100,
            let around = playerAround(s, sr, wf)
        {
            p.song = around.song
            p.name = around.name
            p.words = around.song.title
            p.asked += around.asked
            for k in 0..<3 where p.keys[k] == nil { p.keys[k] = around.keys[k] }
        }
        // For 70 s the page was there with 24 elements in it, no words and no buttons, and it was asked
        // only every 30 s. The album art and title details were missing and the key went grey.
        t.songBlanks = p.name == nil ? t.songBlanks + 1 : 0
        t.songThin = thinPage(p.name, p.slider, p.keys, p.asked)
        if t.songThin, let pid = t.pid { askOpen(pid) }
        if let b = p.keys[1] { _ = openKey(b) }  // now, not at your first press
        t.songPage = pageOf(p.keys[1] ?? p.slider ?? p.name)
        t.songSure = p.words == t.songSaid
        t.songAt = now
        t.songTitle = title
        t.songSize = size
        t.songName = p.name
        t.songBar = p.slider
        t.songSaid = p.words
        t.songKeysHeard = p.keys
        t.songSlides = p.slider.map(canSlide) ?? false
        t.songHeard =
            p.name == nil && kept != nil
            ? kept!
            : Song(
                title: p.song.title.isEmpty ? said.title : p.song.title, by: p.song.by.isEmpty ? said.by : p.song.by,
                cover: p.song.cover)
        log(
            "song: window \(t.id), \(p.asked) elements in \(Int((CACurrentMediaTime() - now) * 1000)) ms, player \(p.name != nil), artist \(!t.songHeard.by.isEmpty), cover \(p.song.cover.map { "\(Int($0.width * size.width))x\(Int($0.height * size.height))" } ?? "none"), buttons \(p.keys.filter { $0 != nil }.count), can seek \(t.songSlides), its button says \(p.keys[1].flatMap(keyPlays).map { $0 ? "it plays" : "it stands" } ?? "nothing")"
        )
        return p.name == nil ? posted(t, ax) ?? t.songHeard : t.songHeard
    }
    /// On mediaQueue: the words of the video that moves in a page with no player of its own.
    private func posted(_ t: Tile, _ ax: AXUIElement) -> Song? {
        Tile.lock.lock()
        let v = t.video.part
        Tile.lock.unlock()
        guard v.width < 0.98, let box = boxOf(v, ax), let page = t.songPage ?? pageIn(ax) else { return nil }
        if t.isWeb, t.songKeysHeard[1] == nil, let k = keyOver(box, page) {
            t.songKeysHeard = [nil, k, nil]
            _ = openKey(k)
        }  // its own word whether it plays: Chrome leaves the mark in a web app's title
        return postsOn(page, over: box)
    }
    /// The window's picture shows the new cover a moment after its words. The tile's own picture is as small as
    /// the tile is drawn, a cover of 20 pixels, so take one picture of the window at its full size, twice a
    /// song. A window that waits behind another is not painted: the saver takes its picture next (Saver.swift).
    func artLater(_ t: Tile) {
        t.artAt = CACurrentMediaTime()
        t.artTries += 1
        if t.paused == .shared {
            t.peekAt = 0
            return
        }
        for s in [0.3, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self, weak t] in
                guard let self, let t, self.tiles[t.id] === t, t.song?.cover != nil, t.paused == nil, !Tile.held,
                    let w = t.window
                else { return }
                let cfg = SCStreamConfiguration()
                cfg.width = Int(t.size.width * 2)
                cfg.height = Int(t.size.height * 2)
                cfg.showsCursor = false
                cfg.ignoreShadowsSingleWindow = true
                SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg
                ) { [weak self, weak t] img, _ in if let self, let t, let img { self.takeCover(t, img) } }
            }
        }
    }
    /// Any thread. img: the whole window.
    func takeCover(_ t: Tile, _ img: CGImage) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tiles[t.id] === t, let song = t.song, let r = song.cover else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                guard let c = coverOf(img, r) else { return }
                DispatchQueue.main.async {
                    guard t.song == song else { return }
                    t.art = c
                    t.artOf = song.title
                    self.playBar?.newPicture(of: t.id)
                }
            }
        }
    }
    func setMedia(_ t: Tile, _ m: Media) {
        guard t.media != m else { return }
        if t.media == .audio, m == .quiet, !t.deaf, t.songKeys[1] != nil || CACurrentMediaTime() - t.soundAt > 10 {
            playHeld.insert(t.id)
        }  // stopped on its page after more than a ping: it stays in the bar, to play again, as in macOS's own controls
        if playAsk[t.id].map({ $0.on == (m == .audio) && CACurrentMediaTime() - $0.at < 5 }) != true {
            t.soundAt = CACurrentMediaTime()
        }  // what you asked for counts from your press, so the line stands where it stood
        if m == .quiet {
            t.blackLooks = 0
            t.deaf = false
        } else if m == .audio {
            strayKey(t)
        }
        t.media = m
        if m == .quiet {
            t.quietAt = CACurrentMediaTime()
            miniClosed.remove(t.id)
        }
        log("media: window \(t.id) \(m)")
        if m == .recording, lids[t.id] != nil, window?.occlusionState.contains(.visible) == true {
            lid(Set(lids.keys).subtracting([t.id]))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateStateMark(t, animate: m != .quiet)
        layoutLabel(t)
        CATransaction.commit()
    }
    /// A Chrome window was destroyed: its tile keeps its last picture and leaves at once (the reverse of its
    /// reveal); the window list confirms within 0.3 s.
    func chromeClosedWindow(_ e: AXUIElement) {
        // the local match first: no round trip to Chrome while it closes the window
        let id = tiles.values.first { $0.ax.map { CFEqual($0, e) } == true }?.id ?? axWindowID(e)
        if let id, let t = tiles[id], !t.closing {
            t.setLidded(true)
            closeLook(t)
            log("closed: window \(id), Chrome said so")
        }
        pollFast = max(pollFast, CACurrentMediaTime() + 3)
        refresh()
    }
    /// Puts a real window at `r`. Chrome does the move on its own main thread and the order waits for it, so
    /// the order is given off this app's main thread.
    func move(_ e: AXUIElement, to r: CGRect, then: @escaping () -> Void) {
        axQueue.async {
            Tile.lock.lock()
            let quitting = Tile.quitting
            Tile.lock.unlock()
            // a look at the moment of a quit asked for this: after the way back it would take the
            // window off your screen again
            guard !quitting else { return }
            var pos = r.origin
            var size = r.size
            AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &pos)!)
            AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
            // again: the size change can push it off its spot
            AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &pos)!)
            DispatchQueue.main.async(execute: then)
        }
    }
    func chromeMadeWindow(_ e: AXUIElement) {
        // Only while a window you asked for is on its way, one per ask, a normal, new, windowed one of the
        // asked profile (isAskedWindow). Every other new Chrome browser window joins by the next refresh
        // (isBrowserWindow).
        var pid: pid_t = 0  // local, no question to the app
        guard AXUIElementGetPid(e, &pid) == .success, !places.isEmpty else { return }
        // Catch a floating browser PiP born onto your real desktop Space while Chukki is visible in full-screen
        // (Google Meet switching away from its call tab), and park it on a hidden display before macOS swipes Spaces.
        if pendingSpot == nil, window?.styleMask.contains(.fullScreen) == true,
            window?.occlusionState.contains(.visible) == true
        {
            let stageNow = stageBounds
            let placesNow = places
            let busy = (inside ?? focus).map { $0.slot % placesNow.count }
            axQueue.async {
                guard let id = axWindowID(e),
                    let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
                    let layer = info[kCGWindowLayer as String] as? Int, (1...100).contains(layer),
                    let f = wsFrame(info), f.width >= 160, f.height >= 90, !stageNow.contains(f.origin),
                    let spot = pipSpot(f.size, places: placesNow, busy: busy)
                else { return }
                let isPipWin =
                    axString(e, kAXSubroleAttribute) == kAXStandardWindowSubrole as String
                    || axString(e, kAXTitleAttribute)?.localizedCaseInsensitiveContains("picture in picture") == true
                guard isPipWin else { return }
                _ = pipFirst(id)
                axSet(e, at: spot)
                log("pip: caught new floating window \(id) off-stage, parked on hidden display to prevent Space switch")
                DispatchQueue.main.async { self.lookDue = true }
            }
            return
        }
        guard pendingSpot != nil, pendingTaken == nil, pid == pendingPid
        else { return }  // a web app's launch can bring Chrome's own windows back: not the asked one
        // only then the title decides, and a window can be born with none: wait for it here, up to 0.3 s,
        // so it still leaves your screen at once
        let byTitle = pendingProfiles > 1
        // Chrome is busy making the window: these questions wait for it here, not on the main thread (49 to
        // 92 ms).
        axQueue.async {
            guard let id = axWindowID(e), axString(e, kAXSubroleAttribute) == "AXStandardWindow",
                !axBool(e, "AXFullScreen")
            else { return }
            var title = axString(e, kAXTitleAttribute)
            for _ in 0..<10 where byTitle && title?.isEmpty != false {
                usleep(30_000)
                title = axString(e, kAXTitleAttribute)
            }
            DispatchQueue.main.async {
                guard self.pendingSpot != nil, self.pendingTaken == nil, !self.places.isEmpty, id > self.pendingAfter,
                    self.tiles[id] == nil
                else { return }
                guard
                    isAskedWindow(
                        title, profile: self.pendingProfile, incognito: self.pendingIncognito,
                        profiles: self.pendingProfiles)
                else {
                    return log(
                        "new: window \(id)\(hooks ? " \"\(title ?? "")\"" : "") is not the asked one yet (profile \(self.pendingProfile ?? "-"), incognito \(self.pendingIncognito)), left where it is"
                    )
                }
                self.pendingTaken = id
                let asked = self.pollFast - 20
                self.move(e, to: CGRect(origin: self.places[self.freeSlot()].origin, size: CanvasView.workSize)) {
                    log(
                        "new: window \(id) sent to the hidden display \(String(format: "%.0f", (CACurrentMediaTime() - asked) * 1000)) ms after the ask"
                    )
                    self.refresh()
                }
            }
        }
    }

    func besideFocus() -> CGPoint {  // a free spot right of the tile you work in
        let s = CanvasView.workSize
        return (focus ?? tiles.values.max { $0.used < $1.used }).map {
            CGPoint(x: $0.layer.frame.midX + s.width + 120, y: $0.layer.frame.midY)
        } ?? cam.toWorld(CGPoint(x: bounds.midX, y: bounds.midY))
    }

}
