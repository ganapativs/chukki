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

/// Privacy-safe per-window chrome metadata persisted for Frame-0 launch restore and reboot layout matching
/// (no URLs or raw titles; omits profile, domain, and title tokens on incognito windows).
struct LaunchMeta: Codable, Equatable {
    var bundleID: String?
    var profile: String?
    var incognito: Bool
    var number: Int
    var domain: String? = nil
    var titleTokens: [String]? = nil
    var appName: String? = nil
}

struct SavedLayoutSnapshot: Codable, Equatable {
    var places: [String: [Double]]
    var titles: [String: String]
    var names: [String: String]
    var colours: [String: String]
    var stacks: [[UInt32]]
    var view: [Double]?
    var splits: [[Double]]?  // SplitPair.saved; a file from before has none
    var splitShares: [String: Double]?
    var launchMeta: [String: LaunchMeta]?
    var concealed: [String]?
}

private let layoutSnapshotQueue = DispatchQueue(label: "chukki.layout.snapshot", qos: .utility)

private struct PendingTearOff {
    let sourceTileID: CGWindowID?
    let pid: pid_t
    let ax: AXUIElement
    let startedAt: Double
    let bundleID: String?
    let isWebApp: Bool
    var startWorldPoint: CGPoint?
    var lastWorldPoint: CGPoint?
    var settling = false
}

struct CachedAppIcon {
    let image: NSImage
    let layerContents: Any?
}

/// An app's icon as finished pixels, drawn off the main thread. `layerContents(forContentsScale:)` only promises
/// them: the first commit drew them, 17 to 33 ms of a frame for each new app. 64: twice what the 16 point mark needs.
private func iconPicture(_ img: NSImage, px: Int = 64) -> CGImage? {
    guard
        let c = CGContext(
            data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    img.draw(in: CGRect(x: 0, y: 0, width: px, height: px))
    return c.makeImage()
}

extension CanvasView {
    private static var watchedAXWindows = Set<CGWindowID>()
    private static var lastPlacesDigest: [ObjectIdentifier: UInt64] = [:]
    private static var recoveredLayouts = Set<ObjectIdentifier>()
    private static var pendingTearOffs: [CGWindowID: PendingTearOff] = [:] {
        didSet { CanvasView.ignoredOverlapIDs = Set(pendingTearOffs.keys) }
    }
    private static var pendingTearOffInspecting: [pid_t: Int] = [:]
    private static var tearOffSpots: [CGWindowID: (point: CGPoint, at: Double)] = [:]
    private static var autoStagingIDs: [CGWindowID: (slot: Int, dest: CGRect, at: CFTimeInterval)] = [:]
    static var hasPendingTearOffs: Bool { !pendingTearOffs.isEmpty }
    static func isAutoStaging(_ id: CGWindowID) -> Bool { autoStagingIDs[id] != nil }
    private static var excludedPopups: [CGWindowID: Double] = [:]
    private static var dropPageRetries: [ObjectIdentifier: Int] = [:]
    private static var adaptDisplayGens: [ObjectIdentifier: UInt64] = [:]
    private static var watchRetryGen: [pid_t: Int] = [:]
    static var watchRetryAttempts: [pid_t: Int] = [:]
    private static var landingFallbackArmed = Set<ObjectIdentifier>()
    private static let lastAXSizeLock = NSLock()
    private static var lastAXSize: [CGWindowID: CGSize] = [:]
    private static let pidQueueLock = NSLock()
    private static var pidAXQueues: [pid_t: DispatchQueue] = [:]
    private static var axCleanCheckedPIDs = Set<pid_t>()
    private static let iconCacheLock = NSLock()
    private static var appIconCache: [String: CachedAppIcon] = [:]

    static func loadLaunchMeta() -> [String: LaunchMeta] {
        guard let data = UserDefaults.standard.data(forKey: "launchMeta"),
            let map = try? JSONDecoder().decode([String: LaunchMeta].self, from: data)
        else { return [:] }
        return map
    }

    func saveLaunchMeta(_ map: [String: LaunchMeta]) {
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: "launchMeta")
        }
    }

    /// Per-PID serial AX queue so multi-browser launch staging and window moves run concurrently across browsers
    /// while preserving strict per-browser operation ordering.
    static func pidAXQueue(for pid: pid_t) -> DispatchQueue {
        guard pid > 0 else { return axQueue }
        pidQueueLock.lock()
        defer { pidQueueLock.unlock() }
        if let q = pidAXQueues[pid] { return q }
        if pidAXQueues.count > 16 {
            for k in Array(pidAXQueues.keys) where kill(k, 0) != 0 && errno == ESRCH {
                pidAXQueues.removeValue(forKey: k)
            }
        }
        let q = DispatchQueue(label: "chukki.ax.pid.\(pid)", qos: .userInitiated)
        pidAXQueues[pid] = q
        return q
    }

    /// Drains every active per-PID serial AX queue up to `timeout` seconds so quit's `takeHome()` cannot race
    /// an in-flight staging move on any browser process.
    @discardableResult
    static func drainPIDAXQueues(timeout: Double) -> Bool {
        pidQueueLock.lock()
        let queues = Array(pidAXQueues.values)
        pidQueueLock.unlock()
        guard !queues.isEmpty else { return true }
        let group = DispatchGroup()
        for q in queues { q.async(group: group) {} }
        return group.wait(timeout: .now() + timeout) == .success
    }

    static func cachedAppIcon(bundleID: String) -> CachedAppIcon? {
        iconCacheLock.lock()
        let hit = appIconCache[bundleID]
        iconCacheLock.unlock()
        return hit
    }

    static func loadAppIconAsync(bundleID: String, then: @escaping (CachedAppIcon?) -> Void) {
        if let hit = cachedAppIcon(bundleID: bundleID) {
            then(hit)
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            let img = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
            let entry = img.map { CachedAppIcon(image: $0, layerContents: iconPicture($0)) }
            if let entry {
                iconCacheLock.lock()
                appIconCache[bundleID] = entry
                iconCacheLock.unlock()
            }
            DispatchQueue.main.async { then(entry) }
        }
    }

    private static func cachedAppIcon(for app: NSRunningApplication) -> CachedAppIcon? {
        let key = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
        iconCacheLock.lock()
        if let hit = appIconCache[key] {
            iconCacheLock.unlock()
            return hit
        }
        iconCacheLock.unlock()
        guard let img = app.icon else { return nil }
        let entry = CachedAppIcon(image: img, layerContents: iconPicture(img))
        iconCacheLock.lock()
        appIconCache[key] = entry
        iconCacheLock.unlock()
        return entry
    }

    static let defaultLayoutSnapshotURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Chukki/layout.json")
    }()

    static func saveLayoutSnapshot(_ snap: SavedLayoutSnapshot, to url: URL) {
        let bak = url.appendingPathExtension("bak")
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let existing = try? Data(contentsOf: url),
                (try? JSONDecoder().decode(SavedLayoutSnapshot.self, from: existing)) != nil
            {
                try? existing.write(to: bak, options: .atomic)
            }
            let encoded = try JSONEncoder().encode(snap)
            try encoded.write(to: url, options: .atomic)
            if !fm.fileExists(atPath: bak.path) {
                try? encoded.write(to: bak, options: .atomic)
            }
        } catch {
            log("layout: failed to write snapshot (\(error.localizedDescription))")
        }
    }

    static func loadLayoutSnapshot(from url: URL) -> SavedLayoutSnapshot? {
        if let data = try? Data(contentsOf: url),
            let snap = try? JSONDecoder().decode(SavedLayoutSnapshot.self, from: data)
        {
            return snap
        }
        let bak = url.appendingPathExtension("bak")
        guard let bakData = try? Data(contentsOf: bak),
            let recovered = try? JSONDecoder().decode(SavedLayoutSnapshot.self, from: bakData)
        else { return nil }
        log("layout: recovered saved layout snapshot from .bak fallback")
        try? bakData.write(to: url, options: .atomic)
        return recovered
    }

    func recoverSavedLayoutIfNeeded() {
        let key = ObjectIdentifier(self)
        guard Self.recoveredLayouts.insert(key).inserted else { return }
        guard !hooks, !CommandLine.arguments.contains("--selfcheck"),
            ProcessInfo.processInfo.environment["STACK_OUT"] == nil
        else { return }
        guard savedPlaces.isEmpty, let snap = Self.loadLayoutSnapshot(from: Self.defaultLayoutSnapshotURL),
            !snap.places.isEmpty
        else { return }
        savedPlaces = snap.places
        UserDefaults.standard.set(snap.places, forKey: "places")
        if tileTitles.isEmpty, !snap.titles.isEmpty {
            tileTitles = snap.titles
            UserDefaults.standard.set(snap.titles, forKey: "titles")
        }
        if tileNames.isEmpty, !snap.names.isEmpty {
            tileNames = snap.names
            UserDefaults.standard.set(snap.names, forKey: "names")
        }
        if tileColours.isEmpty, !snap.colours.isEmpty {
            tileColours = snap.colours
            UserDefaults.standard.set(snap.colours, forKey: "colours")
        }
        if piles.isEmpty, !snap.stacks.isEmpty {
            piles = snap.stacks.map { $0.map { CGWindowID($0) } }.filter { $0.count > 1 }
            UserDefaults.standard.set(snap.stacks, forKey: "stacks")
            splits = SplitPair.read(snap.splits, snap.splitShares).filter { piles.contains($0.pile) }
        }
        if UserDefaults.standard.array(forKey: "view") == nil, let v = snap.view, v.count == 3 {
            UserDefaults.standard.set(v, forKey: "view")
        }
        if launchMeta.isEmpty, let m = snap.launchMeta, !m.isEmpty {
            launchMeta = m
            saveLaunchMeta(m)
        }
        concealed.formUnion(snap.concealed ?? [])
        log("layout: restored \(snap.places.count) window place(s) from snapshot")
    }

    private func placesLayoutDigest() -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ v: UInt64) {
            h ^= v
            h &*= 0x0000_0100_0000_01b3
        }
        let at = centres()
        for t in ordered {
            mix(UInt64(t.id) << 1 | (isConcealed(t) ? 1 : 0))
            let c = at[t.id] ?? .zero
            mix(UInt64(bitPattern: Int64((c.x * 2).rounded())))
            mix(UInt64(bitPattern: Int64((c.y * 2).rounded())))
            mix(UInt64(bitPattern: Int64(t.used)))
            mix(UInt64(bitPattern: Int64((ownZoom(t) * 1000).rounded())))
            let sk = sizeKept(t)
            mix(UInt64(bitPattern: Int64(sk.width.rounded())))
            mix(UInt64(bitPattern: Int64(sk.height.rounded())))
            mix(UInt64(bitPattern: Int64(t.number)))
            mix(t.incognito ? 1 : 0)
            if !t.incognito {
                if let pr = t.profile { for b in pr.utf8 { mix(UInt64(b)) } }
                for b in (t.tabTitle ?? t.window?.title ?? "").utf8 { mix(UInt64(b)) }
            }
        }
        for k in launchWaiting().sorted() {
            for b in k.utf8 { mix(UInt64(b)) }
        }
        for id in movedOut.keys.sorted() { mix(UInt64(id) &+ 0x9e37) }
        for id in comingBack.keys.sorted() { mix(UInt64(id) &+ 0x7f4a) }
        for k in tileNames.keys.sorted() {
            mix(0xf101)
            for b in k.utf8 { mix(UInt64(b)) }
            mix(0)
            for b in (tileNames[k] ?? "").utf8 { mix(UInt64(b)) }
        }
        for k in tileColours.keys.sorted() {
            mix(0xf202)
            for b in k.utf8 { mix(UInt64(b)) }
            mix(0)
            for b in (tileColours[k] ?? "").utf8 { mix(UInt64(b)) }
        }
        for p in piles {
            mix(0xff01)
            for id in p { mix(UInt64(id)) }
        }
        for p in splits { for v in p.saved + [p.ratio.rawValue] { mix(v.bitPattern) } }
        return h
    }

    /// Hashes layout state before calling `savePlaces()` so background refreshes skip Dictionary allocations and
    /// `UserDefaults` plist writes when nothing changed, and mirrors updates atomically to `layout.json` (+ `.bak`).
    func savePlacesIfChanged(force: Bool = false) {
        guard seeded, !Tile.quitting || force else { return }
        let key = ObjectIdentifier(self)
        let digest = placesLayoutDigest()
        if !force, Self.lastPlacesDigest[key] == digest { return }
        Self.lastPlacesDigest[key] = digest
        if !Tile.quitting { savePlaces() }
        guard !hooks, !CommandLine.arguments.contains("--selfcheck"),
            ProcessInfo.processInfo.environment["STACK_OUT"] == nil
        else { return }
        let savedCam = viewToSave
        let snap = SavedLayoutSnapshot(
            places: savedPlaces,
            titles: tileTitles,
            names: tileNames,
            colours: tileColours,
            stacks: piles.map { $0.map { UInt32($0) } },
            view: !tiles.isEmpty
                ? [Double(savedCam.scale), Double(savedCam.offset.x), Double(savedCam.offset.y)] : nil,
            splits: splits.map(\.saved), splitShares: SplitPair.shares(splits),
            launchMeta: launchMeta, concealed: Array(concealed))
        let url = Self.defaultLayoutSnapshotURL
        if force {
            layoutSnapshotQueue.sync {
                Self.saveLayoutSnapshot(snap, to: url)
            }
        } else {
            layoutSnapshotQueue.async {
                Self.saveLayoutSnapshot(snap, to: url)
            }
        }
    }

    /// Coalesces `savePlacesIfChanged()` outside `refresh()`'s `CATransaction` so plist writes never stall frame commits.
    func scheduleSavePlacesIfChanged() {
        guard !savePlacesPending else { return }
        savePlacesPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.savePlacesPending = false
            self.savePlacesIfChanged()
        }
    }

    /// Top-left-origin bounds of the canvas window's real screen (falling back to `canvasScreen()` or the first
    /// active non-stage hardware display, never a 0x7AB virtual stage).
    func realScreenFrame(visible: Bool = false) -> CGRect {
        let screen = (window?.screen.flatMap { isChukkiStage($0.displayID) ? nil : $0 }) ?? canvasScreen()
        if let screen { return flipY(visible ? screen.visibleFrame : screen.frame) }
        return realDisplays(not: hiddenIDs).first ?? CGDisplayBounds(CGMainDisplayID())
    }

    // MARK: the stage

    /// True only after the lid-angle sensor check has finished (`lidWatchReady`), `lidAway` is false, and either
    /// the Mac has no lid sensor (`angle == nil`) or the lid stands open (`>= 50` degrees).
    static func lidAngleSafeForStage(lidWatchReady: Bool, angle: Int?, lidAway: Bool = false) -> Bool {
        lidWatchReady && !lidAway && (angle == nil || angle! >= 50)
    }

    /// Opens the MacBook lid-angle HID sensor off the main thread so launch never stalls on synchronous IOKit IPC.
    func startLidWatchAsync() {
        guard lidWatch == nil, !lidWatchReady, !lidWatchStarting else { return }
        if ProcessInfo.processInfo.environment["STACK_OUT"] != nil || CommandLine.arguments.contains("--selfcheck") {
            lidWatchReady = true
            return
        }
        lidWatchStarting = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let watcher = LidWatch { [weak self] angle, at in
                self?.lidFalls(seen: angle, at: at)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.lidWatchStarting = false
                self.lidWatchReady = true
                guard !Tile.quitting, self.lidWatch == nil else { return }
                self.lidWatch = watcher
                log("lid: \(watcher == nil ? "no angle sensor in this Mac" : "watching its angle")")
                self.watchLid()
                if let pendingRetry = self.pendingMakeStageRetry {
                    self.pendingMakeStageRetry = nil
                    self.makeStage(retry: pendingRetry)
                } else if let angle = watcher?.angle, angle < 50, !self.stages.isEmpty {
                    self.lidFalls(seen: angle, at: CACurrentMediaTime())
                }
            }
        }
    }

    /// Defers virtual-display creation briefly (up to 1.5 s) while the user is actively panning, flying, or dragging
    /// so WindowServer's ~300 ms display-reconfig hitch does not fire right under active fingers.
    static func shouldDeferStageForMotion(
        activelyMoving: Bool, now: Double, deferStartedAt: Double, maxDefer: Double = 1.5
    ) -> Bool {
        guard activelyMoving else { return false }
        if deferStartedAt <= 0 { return true }
        return now - deferStartedAt < maxDefer
    }

    /// Hidden display failed (DESIGN.md section 9): one more try after 2 s, then the card that says so
    /// (AppStates.swift).
    func makeStage(retry: Bool = false) {
        recoverSavedLayoutIfNeeded()
        guard granted else { return log("stage: none before the two permissions") }
        if AppDelegate.deferStageForFullScreenLaunch {
            return log("stage: deferred until full-screen launch completes and DisplayGate is quiet")
        }
        guard stages.isEmpty else { return }
        guard dying.isEmpty else { return log("stage: waiting for retiring hidden display") }
        guard !systemAsleep, !sessionInactive else { return log("stage: none while asleep or session inactive") }
        guard !lidAway else { return log("stage: none while the lid closes") }  // lidBack makes it
        // With another screen on too: its cable can be pulled, and this display is then alone behind the lid, where
        // the window server hung (Lid.swift). The screen that comes back as the lid opens makes it (screenChanged).
        guard !lidClosed() else { return log("stage: none behind a shut lid") }
        startLidWatchAsync()
        // Wait for the initial lid-angle read on windowed launches before creating a hidden display so a tilted
        // or closing lid never gets a virtual display created underneath it.
        if !lidWatchReady {
            pendingMakeStageRetry = (pendingMakeStageRetry ?? false) || retry
            return log("stage: waiting for lid angle sensor before creating hidden display")
        }
        // The lid is on its way up or down: shut a moment later, this display would be behind it. lidBack makes it
        // once the lid stands open.
        if let angle = lidWatch?.angle, angle < 50 {
            log("stage: none with the lid at \(angle) degrees")
            (lidAway, lidFront) = (true, false)
            watchLid()
            return nudgeLidBack()
        }
        let nowMotion = CACurrentMediaTime()
        let movingNow = steering != nil || fly != nil || drag != nil || (lastMove > 0 && nowMotion - lastMove < 0.35)
        if Self.shouldDeferStageForMotion(
            activelyMoving: movingNow, now: nowMotion, deferStartedAt: stageMotionDeferStart)
        {
            if stageMotionDeferStart <= 0 {
                stageMotionDeferStart = nowMotion
                log("stage: deferred 0.35 s while panning or flying")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, !Tile.quitting else { return }
                self.makeStage(retry: retry)
            }
            return
        }
        stageMotionDeferStart = 0
        // One hidden display for all live windows, side by side (stageCut). Each display more costs frames in every
        // swipe between desktops, whatever is on it: 1.4% late with one, 5.4% with two, 1.5% with one that is wide
        // enough for two (measured). A page's full screen (YouTube's f) needs your screen's shape, so the display gets
        // narrow under it (narrowStage). Full size from the start: a stage that grew gave no pictures in its grown
        // part. WindowServer must stay small: it keeps about 24 bytes per hidden pixel, about 0.2 GB for each live
        // window. Live windows in Settings: 1, 2 (default) or 4; a window past them shares a place and pauses
        // (Loader.swift). A change while the app runs: setLive.
        newStage()
        if !stages.isEmpty {
            stageGen += 1
            stageShapeSeen = stageIDs.map(stageShape)  // the streams start on these shapes
        }
        guard !stages.isEmpty else {
            log("stage: could not be made\(retry ? " again, the card says so" : ", one more try in 2 s")")
            if retry {
                stageFailed = true
                checkState()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    // another display can have come or gone meanwhile
                    DisplayGate.enqueue(
                        kind: .stageCreate,
                        coalesceKey: "makeStage",
                        shouldRun: { [weak self] in
                            guard let self else { return false }
                            return self.stages.isEmpty && self.dying.isEmpty && !Tile.quitting
                                && !self.systemAsleep && !self.sessionInactive && !self.lidAway && !lidClosed()
                        }
                    ) { [weak self] in
                        self?.makeStage(retry: true)
                    }
                }
            }
            return
        }
        stageFailed = false
        watchLid()
        // Pointer() puts a pointer that wanders onto the stage back, also before layoutStage
        // runs
        whereStages()
        let ids = stageIDs
        let gen = stageGen
        stageScreensWaiting = true
        waitForStageScreens(ids: ids, gen: gen, attempt: 0)
    }

    /// A new hidden display for the live windows, in `stages`. Another number than the one before it has: both are on
    /// for some seconds in setLive, and macOS keeps a display's place by its number. Updates dynamic `stageHz` from
    /// active real displays before creating the fresh `CGVirtualDisplay`.
    private func newStage() {
        let want = stageLiveWanted
        let candidates = Set([want, 2, 1]).filter { $0 <= want }.sorted(by: >)
        let screenRates =
            realScreens().values.map(\.mode.hz)
            + NSScreen.screens.filter { !isChukkiStage($0.displayID) }.map(\.maximumFramesPerSecond)
        let nextStageHz = resolvedStageHz(realScreenHz: screenRates)
        if nextStageHz != stageHz {
            log("stage: updating stageHz from \(stageHz) Hz to \(nextStageHz) Hz for fresh virtual display")
            stageHz = nextStageHz
        }
        for n in candidates {  // too wide for this Mac: fall back cleanly
            let s = stageWhole(n)
            let before = realScreens()
            guard let d = makeHiddenDisplay(Int(s.width), Int(s.height), n * 2 + (stageTurn ? 0 : 1)) else { continue }
            keepScreenModes(before, with: d.displayID)
            stages = [d]
            stageAt = CACurrentMediaTime()  // a quit in full screen waits for this change too
            stageTurn.toggle()
            stageParts = n
            stageNarrow = false
            return log(
                "stage: \(Int(s.width))x\(Int(s.height)) points, \(n) places, \(stageHz) Hz\(n < want ? ", NOT the \(want) asked" : "")"
            )
        }
    }

    /// Your screens keep the mode they had before this hidden display came (strayed). What macOS switched is read once,
    /// a second after the display came (its own switch comes with the display): a mode you choose after that is yours.
    /// Not while another hidden display ends beside this one (setLive): that is one more set of displays, and the set
    /// that is left a moment later can differ. It is set back when the displays have been quiet, since a mode change
    /// is a display change of its own, and only while nothing else is under way: no wake in the last 12 s, no lock
    /// screen, no page in full screen, and last of all, after the looks that can take time, no lid that moves. Until
    /// then it asks again. The display is known by its number, never held: an object kept here would keep the display
    /// on after a falling lid had let go of it.
    private func keepScreenModes(
        _ before: [CGDirectDisplayID: ScreenState], with id: CGDirectDisplayID,
        switched known: [CGDirectDisplayID: ScreenMode]? = nil
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (known == nil ? 1 : 5)) { [weak self] in
            guard let self, !Tile.quitting, self.stageIDs.first == id else { return }
            guard known != nil || self.dying.isEmpty else { return self.keepScreenModes(before, with: id) }
            let switched = known ?? strayed(before: before, now: realScreens())
            guard !switched.isEmpty else { return }
            var wantCached: [(CGDirectDisplayID, ScreenState)] = []
            var screensCached: [CGDirectDisplayID: ScreenState] = [:]
            DisplayGate.enqueue(
                kind: .keepModes,
                coalesceKey: "keepModes",
                shouldRun: { [weak self] in
                    guard let self, !Tile.quitting, self.stageIDs.first == id else { return false }
                    let now = CACurrentMediaTime()
                    let ready =
                        self.dying.isEmpty && !self.lidAway && !self.systemAsleep && !self.sessionInactive
                        && now - self.wokeAt >= 12 && !screenLocked()
                        && now - Tile.lastSpaceChangeAt >= 1.0 && now - fingersAt >= 1.5
                        && !self.stageIDs.contains(CGMainDisplayID()) && !self.pageUp
                        && (self.lidWatch.map {
                            mayComeBack(
                                angle: $0.angle, shut: lidClosed(), sinceFall: CACurrentMediaTime() - self.fellAt)
                        } ?? !lidClosed())
                    guard ready else { return false }
                    let screens = realScreens()
                    let want = screensBack(before: before, now: screens, switched: switched)
                    guard !want.isEmpty else { return false }
                    screensCached = screens
                    wantCached = want
                    return true
                },
                onDrop: { [weak self] in
                    guard let self, !Tile.quitting, self.stageIDs.first == id else { return }
                    let want = screensBack(before: before, now: realScreens(), switched: switched)
                    guard !want.isEmpty else { return }
                    self.keepScreenModes(before, with: id, switched: switched)
                }
            ) { [weak self] in
                guard let self, !Tile.quitting, self.stageIDs.first == id, !wantCached.isEmpty else { return }
                let restoredRealFrames = wantCached.map { _, state in
                    CGRect(x: state.x, y: state.y, width: state.mode.width, height: state.mode.height)
                }
                let stageOrigins = Array(
                    zip(
                        self.stageIDs,
                        Self.safeStageSpots(
                            restoredRealFrames, self.stageWhole(self.stageParts), self.stages.count,
                            preferRight: self.stageTurn)
                    ))
                let ok = setScreens(wantCached, stageOrigins: stageOrigins)
                // also when it failed: the window server may have begun. A quit's way out of full screen waits on stageAt
                DisplayGate.markChanged()
                self.stageAt = CACurrentMediaTime()
                for (i, state) in wantCached {
                    guard let was = switched[i], screensCached[i]?.mode == was else { continue }
                    let to = state.mode
                    log(
                        "screens: display \(i) went to \(was.pixelWidth)x\(was.pixelHeight) at \(was.hz) Hz as the hidden "
                            + "display came, \(ok ? "back at" : "NOT set back to") \(to.pixelWidth)x\(to.pixelHeight) at \(to.hz) Hz"
                    )
                }
            }
        }
    }

    /// Fast 50 ms `NSScreen` readiness probe (also woken immediately by `didChangeScreenParametersNotification`),
    /// replacing the old blind 1.5 s launch sleep while capping retries at 1.5 s if macOS is slow.
    private func waitForStageScreens(ids: [CGDirectDisplayID], gen: Int, attempt: Int) {
        guard !Tile.quitting, stageGen == gen, stageIDs == ids, stageScreensWaiting else {
            stageScreensWaiting = false
            return
        }
        let available = Set(
            NSScreen.screens.compactMap {
                $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            })
        if ids.allSatisfy(available.contains) || attempt >= 30 {
            stageScreensWaiting = false
            layoutStage(move: true, initialPlacement: places.isEmpty && dying.isEmpty)
            // It took over from another stage (setLive); waitForStageMove handles restream when moved.
            if !dying.isEmpty, !isWaitingForStageMove { restreamStage(force: true) }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.waitForStageScreens(ids: ids, gen: gen, attempt: attempt + 1)
        }
    }

    /// Fast 50 ms display-move settle probe used only when `placeDisplays` actually moved a virtual display.
    private func waitForStageMove(ids: [CGDirectDisplayID], target: [CGPoint], gen: Int, attempt: Int) {
        guard !Tile.quitting, stageGen == gen, stageIDs == ids, stageMoveWaiting else {
            stageMoveWaiting = false
            return
        }
        let atTarget = ids.map { CGDisplayBounds($0).origin } == target
        let available = Set(
            NSScreen.screens.compactMap {
                $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            })
        if (atTarget && ids.allSatisfy(available.contains)) || attempt >= 20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self else { return }
                self.stageMoveWaiting = false
                guard !Tile.quitting, self.stageGen == gen, self.stageIDs == ids else { return }
                let hadPlaces = !self.places.isEmpty
                self.layoutStage()
                if hadPlaces || Tile.stages.count != ids.count { self.restreamStage(force: true) }
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.waitForStageMove(ids: ids, target: target, gen: gen, attempt: attempt + 1)
        }
    }

    var liveWanted: Int { Int(Settings.shared.string(.liveWindows)) ?? 2 }

    /// Effective stage live slot count: temporarily lifts `liveWanted == 1` to 2 (and `<= 2` to 4 when 2+ unique
    /// cutout sources exist) so pinned Live Cutouts keep painting in Focus Mode, shrinking back once closed.
    static func effectiveStageLiveWanted(baseLiveWanted: Int, activeCutoutSourceCount: Int) -> Int {
        let base = max(1, baseLiveWanted)
        guard activeCutoutSourceCount > 0 else { return base }
        let needed = min(4, max(base, 1 + activeCutoutSourceCount))
        return needed == 3 ? 4 : needed
    }

    var stageLiveWanted: Int {
        Self.effectiveStageLiveWanted(
            baseLiveWanted: liveWanted, activeCutoutSourceCount: activeCutoutSourceIDs().count)
    }

    /// Rebalances live slots and expands/shrinks the hidden display when pinned Live Cutouts change.
    func syncCutoutLiveSlots() {
        rebalancePinnedSlots()
        for id in protectedLiveTileIDs() {
            if let t = tiles[id], t.paused == .shared, t.staged {
                setPaused(t, nil)
                t.region = place(t)
            }
        }
        pausedLooks()
        updateLOD(force: true)
        syncPageCutouts()
        if !stages.isEmpty, stageParts != stageLiveWanted {
            setLiveNow()
        }
    }
    /// Pure gate for `setLive()`: defers stage swaps during sleep, inactive GUI sessions, lock screen, recent Space
    /// switches or trackpad swipes, or automatic `stageNarrow` widening while Chukki is out of sight.
    static func shouldDeferSetLive(
        outOfSight: Bool, stageNarrow: Bool, systemAsleep: Bool, sessionInactive: Bool = false,
        screenLocked: Bool, sinceSpaceChange: Double, sinceFingers: Double = 2.0
    ) -> Bool {
        if systemAsleep || sessionInactive || screenLocked || sinceSpaceChange < 0.5 || sinceFingers < 1.5 {
            return true
        }
        return stageNarrow && outOfSight
    }
    /// The hidden display in the shape it should have: Live windows changed in Settings, or a page's full screen made
    /// it narrow (narrowStage). It cannot grow (stageMode), so a new one comes at the other corner of your screens, the
    /// windows go over, and the old one ends after that: two changes, at least 2.6 s apart. Never under a page's full
    /// screen, behind a closed lid or with the pointer in a window. After a page's full screen it also waits for a Mac
    /// that nobody uses (maySwapStage); a change of Live windows in Settings and a split you ask for (setLiveNow) wait
    /// for neither that nor the minute, since you asked for it.
    /// Adapts canvas `tileSize` and effective 60/120 Hz stage rate when moving or docking between laptop Retina
    /// and external 4K monitors, obeying `DisplayGate` 2.6 s quiet intervals and preventing concurrent display swaps.
    func adaptToCurrentDisplay(screen explicit: NSScreen? = nil, bypassGateCheck: Bool = false) {
        // Never race a launch/revive full-screen entry with a display-adapt stage swap.
        guard !AppDelegate.deferStageForFullScreenLaunch else {
            deferredSetLive = true
            return
        }
        let candidate = explicit ?? window?.screen
        guard let screen = (candidate.flatMap { isChukkiStage($0.displayID) ? nil : $0 }) ?? canvasScreen() else {
            return
        }
        let real = NSScreen.screens.filter { !isChukkiStage($0.displayID) }.map {
            (width: $0.frame.width, backing: $0.backingScaleFactor)
        }
        let plan = planDisplayAdaptation(
            screenSize: screen.frame.size,
            safeAreaTop: screen.safeAreaInsets.top,
            screenMaxHz: screen.maximumFramesPerSecond,
            allRealScreens: real,
            currentTileSize: CanvasView.tileSize,
            currentStageScale: currentStageScale,
            currentActiveHz: Tile.activeMaxHz)
        if plan.needsRateUpdate {
            Tile.activeMaxHz = plan.maxHz
            syncDisplayLinkRate()
        }
        guard plan.needsStageSwap else {
            deferredSetLive = false
            adaptRetryScheduled = false
            relayoutForDisplay()
            return
        }
        let displayQuiet = bypassGateCheck || DisplayGate.isQuiet()
        let hasStage = !stages.isEmpty
        if !hasStage {
            // No live virtual stage yet: update tileSize immediately so the next makeStage() builds at the right size.
            deferredSetLive = false
            adaptRetryScheduled = false
            CanvasView.setTileSize(plan.tileSize)
            stageCutsCache = nil
            relayoutForDisplay()
            return
        }
        if canAdaptDisplayStage(
            displayQuiet: displayQuiet,
            dyingEmpty: dying.isEmpty,
            growing: growing,
            hasStage: hasStage,
            lidClosed: lidClosed(),
            systemAsleep: systemAsleep,
            sessionInactive: sessionInactive,
            pageUp: pageUp,
            inInteraction: inside != nil || fly != nil || steering != nil || drag != nil)
        {
            deferredSetLive = false
            adaptRetryScheduled = false
            // Commit tileSize atomically inside setLive's swap so layoutStage never positions new-size windows on the old stage.
            setLive(bypassGateCheck: bypassGateCheck, targetTileSize: plan.tileSize)
        } else {
            guard !adaptRetryScheduled else { return }
            adaptRetryScheduled = true
            deferredSetLive = true
            let genKey = ObjectIdentifier(self)
            let gen = (Self.adaptDisplayGens[genKey] ?? 0) &+ 1
            Self.adaptDisplayGens[genKey] = gen
            if !displayQuiet {
                DisplayGate.enqueue(
                    kind: .adaptDisplay,
                    coalesceKey: "adaptDisplay",
                    shouldRun: { [weak self] in
                        guard let self, Self.adaptDisplayGens[genKey] == gen, self.deferredSetLive, !Tile.quitting
                        else { return false }
                        return !self.systemAsleep && !self.sessionInactive && !lidClosed() && !self.lidAway
                            && !AppDelegate.deferStageForFullScreenLaunch
                    },
                    onDrop: { [weak self] in
                        guard let self, Self.adaptDisplayGens[genKey] == gen else { return }
                        self.adaptRetryScheduled = false
                        self.deferredSetLive = true
                    }
                ) { [weak self] in
                    guard let self, Self.adaptDisplayGens[genKey] == gen else { return }
                    self.adaptRetryScheduled = false
                    guard self.deferredSetLive, !Tile.quitting else { return }
                    self.deferredSetLive = false
                    self.adaptToCurrentDisplay(bypassGateCheck: true)
                }
            } else {
                // Retry asynchronously when another condition (e.g. `growing` or an active interaction) blocked now.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self, Self.adaptDisplayGens[genKey] == gen else { return }
                    self.adaptRetryScheduled = false
                    guard self.deferredSetLive, !Tile.quitting else { return }
                    self.deferredSetLive = false
                    self.adaptToCurrentDisplay()
                }
            }
        }
    }

    func setLive(bypassGateCheck: Bool = false, targetTileSize: CGSize? = nil) {
        guard !stages.isEmpty, !growing, !Tile.quitting else { return }  // no stage: makeStage reads the setting
        if AppDelegate.deferStageForFullScreenLaunch {
            deferredSetLive = true
            return
        }
        trimPinnedLive()
        let nextTileSize = targetTileSize ?? CanvasView.tileSize
        let scaleChanged = currentStagePixelScale(slotWidth: nextTileSize.width) != currentStageScale
        let hzUpgradeNeeded =
            !CommandLine.arguments.contains("--stage60") && stageHz < 100
            && (fastestScreen()?.maximumFramesPerSecond ?? 0) >= 100
        let want = stageLiveWanted
        let nextPart = CGSize(width: stageSize(nextTileSize).width + testRoom, height: stageSize(nextTileSize).height)
        let nextGrid = stageGrid(want, nextPart.width)
        let wantWhole = CGSize(
            width: nextPart.width * CGFloat(nextGrid.across), height: nextPart.height * CGFloat(nextGrid.down))
        let sizeChanged =
            stageBounds.each.first.map {
                abs($0.width - wantWhole.width) >= 2 || abs($0.height - wantWhole.height) >= 2
            } ?? false
        guard stageParts != want || scaleChanged || sizeChanged || hzUpgradeNeeded else { return }
        let later = { [weak self] (s: Double) in
            guard let self else { return }
            self.growing = true
            let ask = self.liveAsk
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                guard let self, ask == self.liveAsk else { return }
                self.growing = false
                self.setLive(targetTileSize: targetTileSize)
            }
        }
        if stageNarrow, outOfSight {
            deferredSetLive = true
            return
        }
        let now = CACurrentMediaTime()
        if lidClosed() || lidAway
            || !Self.lidAngleSafeForStage(
                lidWatchReady: lidWatchReady, angle: lidWatch?.angle, lidAway: lidAway)
            || Self.shouldDeferSetLive(
                outOfSight: outOfSight, stageNarrow: stageNarrow, systemAsleep: systemAsleep,
                sessionInactive: sessionInactive, screenLocked: isLockedOrSaver || screenLocked(),
                sinceSpaceChange: now - Tile.lastSpaceChangeAt, sinceFingers: now - fingersAt)
        {
            return later(
                systemAsleep || sessionInactive || lidClosed() || lidAway || isLockedOrSaver || screenLocked()
                    ? 5 : 0.6)
        }
        // you often go back into a video's full screen: a minute with none
        let rest = 60 - (now - pageOutAt)
        if rest > 0 { return later(rest) }
        if stageNarrow {
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Tile.anyInput)
            let video =
                window?.occlusionState.contains(.visible) != false
                && tiles.values.contains {
                    // with sound: a video you paused in the small player keeps its videoAt
                    $0.videoAt > 0 && $0.media == .audio
                }
            guard maySwapStage(idle: idle, videoInSight: video) else { return later(2) }
        }
        guard inside == nil, page == nil, fly == nil, steering == nil, drag == nil else { return later(1) }
        guard dying.isEmpty, bypassGateCheck || DisplayGate.isQuiet(), !stageIDs.contains(CGMainDisplayID()), !pageUp,
            mayDropMainStage(
                lidClosed: false, hasReal: hasRealDisplay(not: hiddenIDs), sinceWake: CACurrentMediaTime() - wokeAt)
        else { return later(0.5) }
        let performSwap = { [weak self] in
            guard let self else { return }
            let old = self.stages
            let was = self.stageParts
            let oldTileSize = CanvasView.tileSize
            if let target = targetTileSize {
                CanvasView.setTileSize(target)
                self.stageCutsCache = nil
            }
            self.newStage()
            // no new one: roll back tileSize so geometry stays matched to the surviving stage
            guard self.stages.first !== old.first else {
                if targetTileSize != nil {
                    CanvasView.setTileSize(oldTileSize)
                    self.stageCutsCache = nil
                }
                return log("stage: no new hidden display, \(was) of \(want) live")
            }
            if targetTileSize != nil {
                self.fitSizesPending = true
                self.relayoutForDisplay()
            }
            self.dying = old
            self.stageAt = CACurrentMediaTime()
            self.stageGen += 1
            log("stage: a new hidden display takes over, \(was) to \(self.stageParts) live windows")
            self.whereStages()
            self.stageScreensWaiting = true
            // Wait for NSScreen publication before checking whether corner placement is needed (zero 0 ms
            // back-to-back CGDisplayConfiguration races).
            self.waitForStageScreens(ids: self.stageIDs, gen: self.stageGen, attempt: 0)
            self.retire()
        }
        if bypassGateCheck {
            performSwap()
            return
        }
        DisplayGate.enqueue(
            kind: .stageSwap,
            coalesceKey: "setLive",
            shouldRun: { [weak self] in
                guard let self, !Tile.quitting, !self.stages.isEmpty, self.dying.isEmpty,
                    !self.systemAsleep, !self.sessionInactive, !self.lidAway, !lidClosed(),
                    !self.isLockedOrSaver, !screenLocked(), !self.pageUp,
                    !AppDelegate.deferStageForFullScreenLaunch,
                    self.inside == nil, self.page == nil, self.fly == nil, self.steering == nil, self.drag == nil,
                    !self.stageIDs.contains(CGMainDisplayID())
                else { return false }
                return true
            },
            onDrop: { [weak self] in
                self?.deferredSetLive = true
            },
            work: performSwap)
    }
    /// You asked for the wide hidden display (a split, Live windows in Settings): the minute after a page's full
    /// screen and the wait for a Mac that nobody uses are for a swap nobody asked for. A wait that runs is dropped.
    func setLiveNow() {
        liveAsk += 1
        growing = false
        deferredSetLive = false
        stageNarrow = false
        pageOutAt = -99
        setLive()
    }
    /// The old hidden display ends when no window is on its way any more: macOS puts a window that is still on it on
    /// your screen. One that does not come (a browser that hangs) is waited for 9 s, the places on the new one for ever.
    private func retire(_ n: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !Tile.quitting, !self.dying.isEmpty else { return }
            let coming = self.tiles.values.contains { !$0.staged && $0.window != nil && $0.paused != .minimized }
            guard mayRetire(places: self.places, on: self.stageBounds, coming: coming, looks: n) else {
                return self.retire(n + 1)
            }
            self.parkPip()  // it needs a moment to go over
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, !Tile.quitting, !self.dying.isEmpty else { return }
                let gone = Set(self.dying.map(\.displayID))
                let affected = (Array(self.tiles.values) + (self.pip.map { [$0] } ?? []))
                    .filter { $0.filterOn.map(gone.contains) == true }
                for t in affected { t.rest() }
                self.settled = false
                if !self.outOfSight { self.wake() }
                // Drain in-flight stream setups and async SCStream stops (bounded 0.5 s) BEFORE destroying the virtual display.
                let setupGroup = DispatchGroup()
                Tile.drainAllSetups(tiles: affected, in: setupGroup)
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let deadline = DispatchTime.now() + 0.5
                    _ = setupGroup.wait(timeout: deadline)
                    _ = Tile.ending.wait(timeout: deadline)
                    DispatchQueue.main.async {
                        guard let self, !Tile.quitting, !self.dying.isEmpty else { return }
                        self.dropStage()
                    }
                }
            }
        }
    }
    /// Pure safety gate for `narrowStage()` before calling `CGVirtualDisplay.apply`: requires DisplayGate quiet,
    /// visibility, unlocked/active session, open lid with a real display, and Space/trackpad-swipe quiet windows.
    static func mayNarrowStage(
        displayQuiet: Bool, outsEmpty: Bool, dyingEmpty: Bool, systemAsleep: Bool, sessionInactive: Bool,
        outOfSight: Bool, lidClosed: Bool, screenLocked: Bool, hasRealDisplay: Bool,
        sinceSpaceChange: Double, sinceFingers: Double, lidAway: Bool = false, lidAngleSafe: Bool = true
    ) -> Bool {
        displayQuiet && outsEmpty && dyingEmpty && !systemAsleep && !sessionInactive && !outOfSight
            && !lidClosed && !lidAway && lidAngleSafe && !screenLocked && hasRealDisplay
            && sinceSpaceChange >= 0.5 && sinceFingers >= 1.5
    }

    /// A page's full screen takes the shape of its display, and the one the windows share is 3 to 1 or wider. So it
    /// becomes one window wide under the page: a single display change, 2.6 s after the page's own. The page follows
    /// it, and nothing has to press f again. The other windows share that one place until setLive has a wide one.
    func narrowStage(_ t: Tile) {
        let again = { [weak self, weak t] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if let t { self?.narrowStage(t) } }
        }
        DisplayGate.enqueue(
            kind: .stageSwap,
            coalesceKey: "narrowStage",
            shouldRun: { [weak self, weak t] in
                guard let self, let t, !Tile.quitting, self.page?.id == t.id, t.ax != nil, self.stageParts > 1 else {
                    return false
                }
                return true
            }
        ) { [weak self, weak t] in
            guard let self, let t, self.page?.id == t.id, let ax = t.ax else { return }
            let tid = t.id
            let lastRealBeforeAX = DisplayGate.lastReal
            // Chrome says so now: an Escape a moment ago is a change of its own
            axQueue.async { [weak self, weak t] in
                let on = axFull(ax)
                DispatchQueue.main.async {
                    guard let self, let t, !Tile.quitting, self.page?.id == t.id, self.tiles[t.id] === t,
                        self.stageParts > 1
                    else { return }
                    if let on { self.axFullScreenCache[tid] = on }
                    if on == false { return self.pageCheck(t) }
                    // nothing is removed, so not mayDropMainStage: its 12 s after a wake were a frozen video
                    let now = CACurrentMediaTime()
                    let noRealChangeDuringAX = DisplayGate.lastReal == lastRealBeforeAX
                    guard on == true,
                        Self.mayNarrowStage(
                            displayQuiet: noRealChangeDuringAX, outsEmpty: self.outs.isEmpty,
                            dyingEmpty: self.dying.isEmpty, systemAsleep: self.systemAsleep,
                            sessionInactive: self.sessionInactive, outOfSight: self.outOfSight,
                            lidClosed: lidClosed(), screenLocked: self.isLockedOrSaver || screenLocked(),
                            hasRealDisplay: hasRealDisplay(not: self.hiddenIDs),
                            sinceSpaceChange: now - Tile.lastSpaceChangeAt, sinceFingers: now - fingersAt,
                            lidAway: self.lidAway,
                            lidAngleSafe: Self.lidAngleSafeForStage(
                                lidWatchReady: self.lidWatchReady, angle: self.lidWatch?.angle,
                                lidAway: self.lidAway)),
                        let d = self.stages.first, d.displayID != CGMainDisplayID(),
                        let b = self.stageBounds.each.first
                    else { return again() }
                    let s = self.stagePart
                    // Suspend non-page streams first while keeping `t` alive so activeStreams stays >= 1 (never 0 -> 1)
                    // and only one stream refreshes across the display-mode narrow.
                    for u in self.tiles.values where u !== t {
                        let keepRes = u.lod.res > 0 ? u.lod.res : u.wanted.res
                        if u.lod.fps > 0 || u.shown != nil || u.hasActiveStream {
                            u.suspendStream(keepRes: keepRes)
                        }
                    }
                    let keepSeen = self.currentScreenPointerForReanchor(t)
                    let prevCrop = self.pageWideCrop
                    // Freeze live frame silently during the mode switch (no black curtain or loader).
                    t.hold(nil)
                    self.pageWideCrop = nil
                    self.lid([])  // as before any change of the display
                    let narrowedRect = CGRect(origin: b.origin, size: s)
                    // Pre-warp inside the narrowed display bounds before shrinking so macOS never clamps an
                    // out-of-range wide-stage pointer onto the far edge or kicks the pointer off-stage.
                    if let keepSeen, self.inside === t {
                        let f = self.screenRect(t)
                        let u = f.width > 0 ? min(max((keepSeen.x - f.minX) / f.width, 0.01), 0.99) : 0.5
                        let v = f.height > 0 ? min(max((keepSeen.y - f.minY) / f.height, 0.01), 0.99) : 0.5
                        let preTarget = CGPoint(
                            x: min(
                                max(narrowedRect.minX + u * narrowedRect.width, narrowedRect.minX + 2),
                                narrowedRect.maxX - 2),
                            y: min(
                                max(narrowedRect.minY + v * narrowedRect.height, narrowedRect.minY + 2),
                                narrowedRect.maxY - 2))
                        warp(preTarget)
                        seenAt = keepSeen
                    }
                    guard d.apply(stageMode(Int(s.width), Int(s.height))) else {
                        t.hold(0)
                        self.pageWideCrop = prevCrop
                        if let keepSeen, self.inside === t {
                            self.reanchorPointerPreservingSeenAt(t, keep: keepSeen)
                        }
                        log("stage: it stays wide under the page's full screen")
                        return self.askPageOut(t)
                    }
                    DisplayGate.markChanged()
                    self.stageAt = CACurrentMediaTime()
                    log("stage: \(Int(b.width)) to \(Int(s.width)) points wide for a page's full screen")
                    self.stageParts = 1
                    self.stageNarrow = true
                    // Leave `self.places` untouched until `layoutStage()` sees `new != places` and migrates `slot >= 1`
                    // siblings cleanly onto `places[0]` instead of stranding them on off-stage rects.
                    self.stageBounds = Area(each: [narrowedRect])
                    t.region = self.stageRect(t)
                    if let keepSeen, self.inside === t {
                        self.reanchorPointerPreservingSeenAt(t, keep: keepSeen)
                    }
                    self.pageLook(t, startAt: CACurrentMediaTime(), afterNarrow: true)
                }
            }
        }
    }

    /// Where the hidden displays are now: without it a pointer on one that macOS moved counts as off the stage,
    /// and stays there unseen.
    func whereStages() {
        stageBounds = Area(each: stageIDs.map { CGDisplayBounds($0) })
        Tile.areas = Dictionary(uniqueKeysWithValues: zip(stageIDs, stageBounds.each))
        invalidateRealScreenCache()
    }
    static func shouldRecoverStagePlaces(
        hasStages: Bool, placesEmpty: Bool, stageLayoutNeeded: Bool,
        lidAway: Bool, systemAsleep: Bool, sessionInactive: Bool,
        locked: Bool, waitingScreens: Bool, waitingMove: Bool, quitting: Bool
    ) -> Bool {
        !quitting && hasStages && (placesEmpty || stageLayoutNeeded)
            && !lidAway && !systemAsleep && !sessionInactive && !locked
            && !waitingScreens && !waitingMove
    }

    func ensureStagePlaces() {
        guard
            Self.shouldRecoverStagePlaces(
                hasStages: !stages.isEmpty,
                placesEmpty: places.isEmpty,
                stageLayoutNeeded: stageLayoutNeeded,
                lidAway: lidAway,
                systemAsleep: systemAsleep,
                sessionInactive: sessionInactive,
                locked: isLockedOrSaver || screenLocked(),
                waitingScreens: stageScreensWaiting,
                waitingMove: stageMoveWaiting,
                quitting: Tile.quitting)
        else { return }
        DisplayGate.enqueue(
            kind: .stageMove,
            coalesceKey: "layoutStage",
            shouldRun: { [weak self] in
                guard let self else { return false }
                return Self.shouldRecoverStagePlaces(
                    hasStages: !self.stages.isEmpty,
                    placesEmpty: self.places.isEmpty,
                    stageLayoutNeeded: self.stageLayoutNeeded,
                    lidAway: self.lidAway,
                    systemAsleep: self.systemAsleep,
                    sessionInactive: self.sessionInactive,
                    locked: self.isLockedOrSaver || screenLocked(),
                    waitingScreens: self.stageScreensWaiting,
                    waitingMove: self.stageMoveWaiting,
                    quitting: Tile.quitting)
            }
        ) { [weak self] in
            guard let self else { return }
            log("stage: resuming deferred stage layout after unlock/wake")
            self.layoutStage(move: true, bypassGateCheck: true)
        }
    }

    /// Your pointer is in a window on the hidden display: back to its corner once you have left it.
    private func homeLater() {
        guard !stageHomeDue else { return }
        stageHomeDue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.stageHomeDue = false
            guard !Tile.quitting, !self.stages.isEmpty, self.dying.isEmpty,
                self.stageIDs.map({ CGDisplayBounds($0).origin }) != self.stageHomes
            else { return }
            self.layoutStage(move: true, fromScreenChange: true)
        }
    }

    func layoutStage(
        move: Bool = false, settled: Bool = false, fromScreenChange: Bool = false, initialPlacement: Bool = false,
        bypassGateCheck: Bool = false
    ) {
        let id = CGMainDisplayID()
        let ids = stageIDs
        stageMain = ids.contains(id)
        guard !stages.isEmpty, !Tile.quitting else { return }
        var along = false  // the windows go where the display is now: it goes back to its corner later
        // the real screen went away (lid closed or waking): do not leave the Mac with only a display nobody can see
        if ids.contains(id) {
            // Stop every active capture stream immediately so zero SCStreams target a headless virtual main display.
            tiles.values.forEach { $0.rest() }
            pip?.rest()
            // Not at once: a stage removed 0.1 s after the lid closed, inside macOS's own display
            // change, left the window server waiting for itself for ever (hard restart). Wait 3 s, at
            // rest; with the lid open again by then it stays.
            guard settled else {
                if !stageAlone {
                    stageAlone = true
                    let shut = lidClosed()
                    log("stage: it became the main display, looking again in 3 s")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                        guard let self, !Tile.quitting else { return }
                        self.stageAlone = false
                        if self.stageIDs == ids {
                            self.layoutStage(move: CGMainDisplayID() != id, settled: !shut || lidClosed())
                        }
                    }
                }  // a lid that opens right now: your screen is on its way, one more look
                return
            }
            // Never destroy the hidden displays behind a closed lid, while no real hardware display is online,
            // or during the 12 s wake window while macOS re-attaches the built-in panel (doing so left zero
            // displays and hung WindowServer on lid open).
            let hasReal = hasRealDisplay(not: hiddenIDs)
            let sinceWake = CACurrentMediaTime() - wokeAt
            guard mayDropMainStage(lidClosed: lidClosed(), hasReal: hasReal, sinceWake: sinceWake) else {
                return log(
                    "stage: keeping hidden display until real display returns (lid=\(lidClosed()), real=\(hasReal), sinceWake=\(String(format: "%.1f", sinceWake))s)"
                )
            }
            // a page in full screen on it: out first, however long that takes
            guard !pageUp else {
                return pagesOut { [weak self] _ in DisplayGate.whenQuiet { self?.layoutStage(settled: true) } }
            }
            // Re-check after any async pagesOut wait so a lid-close or wake overlap cannot remove the last display.
            guard
                mayDropMainStage(
                    lidClosed: lidClosed(), hasReal: hasRealDisplay(not: hiddenIDs),
                    sinceWake: CACurrentMediaTime() - wokeAt),
                DisplayGate.isQuiet()
            else {
                return log("stage: display state changed during pagesOut wait, keeping hidden display")
            }
            log("stage: still the main display, removing it")
            dying = endOrder(dying, then: stages) { $0.displayID == id }
            stages = []
            stageMain = false  // none is left to be the main one, and with no stage no look here says so again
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
                return pagesOut { [weak self] ok in DisplayGate.whenQuiet { self?.layoutStage(move: ok) } }
                // no display moves under a page's full screen: out first. Chrome keeps it there:
                // they stay where they are, and the app takes that as their place
            }
            if moved {
                let now = CACurrentMediaTime()
                let isInitial = initialPlacement && places.isEmpty && dying.isEmpty
                let gateReady =
                    bypassGateCheck
                    || (isInitial ? DisplayGate.isHardwareQuiet(at: now) : DisplayGate.isQuiet(at: now))
                let nobody =
                    systemAsleep || sessionInactive || lidClosed() || lidAway || isLockedOrSaver || screenLocked()
                // macOS moved a display that holds your windows. Left at their old places, where no screen was any more,
                // they came up on the next real one for the 3 s until it was back, and a tap threw you out again.
                let theirs = !places.isEmpty && dying.isEmpty && !nobody
                let stays =
                    theirs && inside != nil
                    && ids.allSatisfy { touchesCornersOnly(CGDisplayBounds($0), realDisplays(not: hiddenIDs)) }
                let blocked =
                    nobody || stays || !gateReady || now - Tile.lastSpaceChangeAt < 0.5 || now - fingersAt < 1.5
                if blocked {
                    stageLayoutNeeded = true
                    along = theirs
                    whereStages()
                    if stays {
                        homeLater()
                    } else if !stageMoveDeferred {
                        stageMoveDeferred = true
                        let enqueued = DisplayGate.enqueue(
                            kind: .stageMove,
                            coalesceKey: "layoutStage",
                            launchWindow: isInitial,
                            shouldRun: { [weak self] in
                                guard let self else { return false }
                                return !Tile.quitting && !self.stages.isEmpty && !self.systemAsleep
                                    && !self.sessionInactive && !lidClosed() && !self.lidAway
                                    && !self.isLockedOrSaver && !screenLocked()
                            },
                            onDrop: { [weak self] in
                                guard let self else { return }
                                self.stageMoveDeferred = false
                                self.stageLayoutNeeded = true
                            }
                        ) { [weak self] in
                            guard let self else { return }
                            self.stageMoveDeferred = false
                            let t = CACurrentMediaTime()
                            let initPlace = self.places.isEmpty && self.dying.isEmpty
                            let extra = max(0, 0.5 - (t - Tile.lastSpaceChangeAt), 1.5 - (t - fingersAt))
                            if extra > 0.01 {
                                DispatchQueue.main.asyncAfter(deadline: .now() + extra + 0.05) { [weak self] in
                                    guard let self else { return }
                                    self.layoutStage(
                                        move: true, fromScreenChange: true,
                                        initialPlacement: self.places.isEmpty && self.dying.isEmpty,
                                        bypassGateCheck: false)
                                }
                                return
                            }
                            self.layoutStage(
                                move: true, fromScreenChange: true, initialPlacement: initPlace,
                                bypassGateCheck: true)
                        }
                        if !enqueued { stageMoveDeferred = false }
                    }
                    guard along else { return }
                } else {
                    if inside != nil { releaseInsidePreservingSeenAt(why: "off the stage") }
                    lid([])  // clear lids before moving displays so macOS never clamps one onto the main screen
                    // theirs: macOS keeps a place for this set of displays, and it is not this one. Kept, or it moves the
                    // display there again each time the set comes back.
                    placeDisplays(
                        Array(zip(ids, at)), size: stageWhole(stageParts), markAsStageCreate: isInitial, keep: theirs)
                }
            }
            for i in ids where !along {
                if let m = CGDisplayCopyDisplayMode(i) {
                    log(
                        "stage: \(m.pixelWidth)x\(m.pixelHeight) pixels\(m.pixelWidth == 2 * m.width ? ", Retina" : ", NOT Retina")\(moved ? ", moved to its corner" : ", in its corner")"
                    )
                }
            }
            if moved, !along {
                stageMoveWaiting = true
                return waitForStageMove(ids: ids, target: at, gen: stageGen, attempt: 0)
            }
            // Displays are already positioned in their corners: fall straight through with zero extra sleep.
        }
        whereStages()
        let screens = ids.compactMap { i in
            NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == i
            }
        }
        let s = CanvasView.tileSize
        guard screens.count == ids.count else {
            if places.isEmpty { stageLayoutNeeded = true }
            return
        }
        // A plain layer-backed solid window lies over each stage's desktop under normal windows so moves, resizes,
        // and clear corners show the placeholder colour with zero Retina CPU backing store in WindowServer.
        let floorColor = Tokens.placeholder(light: Settings.shared.theme.light)
        let floorLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        while floors.count < ids.count {
            floors.append(SolidStageWindow(level: floorLevel, color: floorColor))
        }
        for (w, f) in zip(floors, screens) {
            w.backgroundColor = floorColor
            // each of these is the window server's work: only for a floor that is not there
            if w.frame != f.frame { w.setFrame(f.frame, display: false) }
            if !w.isVisible { w.orderFront(nil) }
        }
        // Each place is the bottom right corner of its part, 8 points free: the way out and the push for the
        // bars are seen past the window's edge. Never under the menu bar: Chrome's window would not go
        // there.
        let bar = screens.first.map { flipY($0.visibleFrame).minY } ?? 0
        let new = stageCuts.map { b -> CGRect in
            // Clamp every place to the actual stage cut so a macOS virtual-display fallback can never trap
            // windows in an endless "did not reach its place" loop.
            let pw = min(s.width, max(320, b.width - 16 - testRoom))
            let ph = min(s.height, max(320, b.height - 16))
            return CGRect(
                x: b.maxX - pw - 8 - testRoom, y: max(b.maxY - ph - 8, bar), width: pw, height: ph)
        }
        if let p = page, let t = tiles[p.id] { t.region = place(t) }
        guard new != places else {
            if !places.isEmpty { stageLayoutNeeded = false }
            return
        }
        if let t = inside, page?.id != t.id { releaseInsidePreservingSeenAt(why: "off the stage") }
        let was = Dictionary(uniqueKeysWithValues: tiles.values.map { ($0.id, place($0)?.origin) })
        let wasEmpty = places.isEmpty
        if wasEmpty {  // the first places of this run: your windows now, not at the next 2 s look
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }
        places = new
        stageLayoutNeeded = along
        if along {
            log("stage: macOS moved it, the windows go along")
            DispatchQueue.main.async { [weak self] in self?.restreamStage(force: true) }
        }
        lid([])  // drop lids placed against old stage coordinates; the next rest pass re-places them safely
        // Windows that got slots before the places were known can share one: each window
        // that shares one moves to a free one.
        var held = Set<Int>()
        for t in tiles.values.sorted(by: {
            ($0 === focus ? 0 : inSplit($0) ? 1 : 2, $0.id) < ($1 === focus ? 0 : inSplit($1) ? 1 : 2, $1.id)
        })
        where !held.insert(t.slot % new.count).inserted {
            t.slot = freeSlot(not: t)
            held.insert(t.slot % new.count)
        }
        // Keep open Split Focus halves on distinct slots before moving windows when 2+ places exist.
        if let sp = splitPair, let l = tiles[sp.left], let r = tiles[sp.right] {
            separateSplitSlots(l, r)
        }
        if places.count >= 2, !activeCutoutSourceIDs().isEmpty || !pinnedLive.isEmpty {
            rebalancePinnedSlots()
        }
        log(
            "stage: \(stageBounds.each.map { "\(Int($0.width))x\(Int($0.height))@\(Int($0.minX)),\(Int($0.minY))" }.joined(separator: " ")) | \(places.count) places of \(Int(s.width))x\(Int(s.height))"
        )
        for t in tiles.values where mustMove(t, from: was[t.id] ?? nil) {
            t.staged = false
            stageIt(t)
        }  // a window whose place did not change stays put
        if fitSizesPending {
            fitSizesPending = false
            fitSizesToScreen()
        }
        if wasEmpty && Tile.stages.count != ids.count {
            restreamStage(force: true)
        }
        for t in tiles.values where t.staged && page?.id != t.id {
            t.region = focus !== t && !inSplit(t) && sharesPlace(t) ? nil : place(t)
        }  // alone at its place now: its picture is that part of the display again
        if let sp = splitPair, let l = tiles[sp.left], let r = tiles[sp.right] {
            liveHalves(l, r)
        }
        if pip != nil {
            if pipStageFrame.map({ !isPipOnStage($0, stage: stageBounds) }) ?? true {
                pipAt = nil
            }
            parkPip()
        }
        if window?.occlusionState.contains(.visible) == true, window?.isOnActiveSpace == true {
            pipsHome()
        }
    }

    /// Unified UI/camera relayout after `CanvasView.tileSize` commits for a display change.
    func relayoutForDisplay() {
        let nextMaxScale = max(nearReach, (full == nil && splitPair == nil ? nearReach : reach) / (focus?.zoom ?? 1))
        if Camera.maxScale != nextMaxScale, !held || nextMaxScale > Camera.maxScale {
            Camera.maxScale = nextMaxScale
        }
        if let sp = splitPair {
            layoutSplitPair(sp, animated: false)
        } else if let t = full.flatMap({ tiles[$0.id] }) {
            refill(t)
        }
        layoutZones()
        layoutZoneActionBar()
        layoutWorkingScopeChip()
    }

    /// The canvas is on a screen of another size and the new places are there. A window keeps its size: one that grew in
    /// place lay over its neighbours. Only one that is larger than the new screen gets smaller.
    func fitSizesToScreen() {
        let newWork = CanvasView.workSize
        let clampWork = { (sz: CGSize) -> CGSize in
            CGSize(width: min(sz.width, newWork.width).rounded(), height: min(sz.height, newWork.height).rounded())
        }
        for i in splits.indices {
            splits[i].leftWas = clampWork(splits[i].leftWas)
            splits[i].rightWas = clampWork(splits[i].rightWas)
        }
        if let p = splitPair { askHalves(p) }  // an open one fills your screen
        fitHalves()
        if var f = full {
            f.was = clampWork(f.was)
            full = f
        }
        if var p = page {
            p.was = clampWork(p.was)
            page = p
        }
        for t in tiles.values
        where t.window != nil && !t.closing && split(of: t) == nil && full?.id != t.id && page?.id != t.id {
            let cur = t.want ?? t.size
            if cur.width > newWork.width + 2 || cur.height > newWork.height + 2 {
                sizeLanded(t, clampWork(cur), immediate: false)
            }
        }
    }

    /// It goes to its place: it is not there yet, or its place is another one than `was`. Not a minimized window that was
    /// there: stageIt opens it, and it goes to its place when you bring it back (refresh).
    func mustMove(_ t: Tile, from was: CGPoint?) -> Bool {
        guard page?.id != t.id else { return false }
        return t.staged ? t.paused != .minimized && was != place(t)?.origin : t.window != nil
    }
    /// The hidden displays end one at a time, 3 s apart: each end is a display change, and one inside another
    /// stopped the window server. Strictly requires `DisplayGate.isQuiet()` and `mayDropMainStage`.
    func dropStage() {
        let key = ObjectIdentifier(self)
        guard !Tile.quitting, !dying.isEmpty else {
            Self.dropPageRetries[key] = nil
            return
        }  // a quit ends them itself
        // Exit full screen for any focused/tracked page without blocking main on AX; retry at most once.
        if needsPageOutCheck, (Self.dropPageRetries[key] ?? 0) < 1 {
            Self.dropPageRetries[key] = (Self.dropPageRetries[key] ?? 0) + 1
            return pagesOut { [weak self] _ in self?.dropStage() }
        }
        Self.dropPageRetries[key] = nil
        let hardwareAllowed = mayDropMainStage(
            lidClosed: lidClosed(), hasReal: hasRealDisplay(not: hiddenIDs),
            sinceWake: CACurrentMediaTime() - wokeAt)
        let allowed =
            hardwareAllowed && !systemAsleep && !sessionInactive && !screenLocked() && !lidAway
            && Self.lidAngleSafeForStage(lidWatchReady: lidWatchReady, angle: lidWatch?.angle, lidAway: lidAway)
            && CACurrentMediaTime() - Tile.lastSpaceChangeAt >= 0.5
        if !hardwareAllowed {
            DisplayGate.markChanged()
        } else if allowed {
            DisplayGate.enqueue(
                kind: .stageDrop,
                coalesceKey: "dropStage",
                shouldRun: { [weak self] in
                    guard let self, !Tile.quitting, !self.dying.isEmpty else { return false }
                    return mayDropMainStage(
                        lidClosed: lidClosed(), hasReal: hasRealDisplay(not: self.hiddenIDs),
                        sinceWake: CACurrentMediaTime() - self.wokeAt)
                        && !self.systemAsleep && !self.sessionInactive && !screenLocked() && !self.lidAway
                        && !self.pageUp
                        && Self.lidAngleSafeForStage(
                            lidWatchReady: self.lidWatchReady, angle: self.lidWatch?.angle, lidAway: self.lidAway)
                        && CACurrentMediaTime() - Tile.lastSpaceChangeAt >= 0.5
                },
                onDrop: { [weak self] in
                    guard let self, !Tile.quitting, !self.dying.isEmpty else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.dropStage() }
                }
            ) { [weak self] in
                guard let self, !self.dying.isEmpty else { return }
                autoreleasepool { _ = self.dying.removeFirst() }
                self.stageAt = CACurrentMediaTime()
                log("stage: one hidden display removed, \(self.dying.count) to go")
                if !self.dying.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.dropStage() }
                }
            }
            return
        }
        if !dying.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.dropStage() } }
    }

    /// Whether this canvas is still waiting for macOS to publish NSScreens for newly created virtual displays.
    var isWaitingForStageScreens: Bool { stageScreensWaiting }
    /// Whether `layoutStage(move: true)` has an in-flight display-move settle probe that will call `restreamStage()`.
    var isWaitingForStageMove: Bool { stageMoveWaiting }

    enum RestreamAction: Equatable {
        case runNow
        case skipDuplicate
        case coalesce(delay: Double)
    }

    /// Coalesces back-to-back `restreamStage()` calls within `window` (0.35 s): identical shapes are dropped as
    /// duplicates, while genuinely changed shapes collapse into one trailing rebuild after the window.
    static func restreamDecision(
        sinceLast: Double, shapesChanged: Bool, window: Double = 0.35
    ) -> RestreamAction {
        if sinceLast >= window { return .runNow }
        return shapesChanged ? .coalesce(delay: max(0.02, window - sinceLast)) : .skipDuplicate
    }

    /// Schedules at most one pending `makeStage()` through `StageTransactionCoordinator`, skipping bursts while `lidAway`.
    func scheduleMakeStageWhenQuiet() {
        guard !Tile.quitting, !systemAsleep, !sessionInactive, !lidAway, !stageMakePending,
            stages.isEmpty, dying.isEmpty, !AppDelegate.deferStageForFullScreenLaunch,
            !NSScreen.screens.isEmpty, !isChukkiStage(CGMainDisplayID())
        else { return }
        stageMakePending = true
        let enqueued = DisplayGate.enqueue(
            kind: .stageCreate,
            coalesceKey: "makeStage",
            shouldRun: { [weak self] in
                guard let self else { return false }
                return !Tile.quitting && !self.systemAsleep && !self.sessionInactive && !self.lidAway
                    && !lidClosed() && !self.isLockedOrSaver && !screenLocked()
                    && !AppDelegate.deferStageForFullScreenLaunch && self.stages.isEmpty
                    && self.dying.isEmpty && !isChukkiStage(CGMainDisplayID())
            },
            onDrop: { [weak self] in
                self?.stageMakePending = false
            }
        ) { [weak self] in
            guard let self else { return }
            self.stageMakePending = false
            self.makeStage()
        }
        if !enqueued { stageMakePending = false }
    }

    /// A notice of macOS that the screens changed: did a display come, go, move or change its size?
    func noteDisplays() {
        let now = displayShapes()
        DisplayGate.markChanged(real: now != displaysSeen)
        displaysSeen = now
    }
    /// A display change (wake, a display added): the stage back in its corner, its places laid out again.
    func screenChanged() {
        lookDue = true
        let prevShapes = displaysSeen
        let now = displayShapes()
        let shapesChanged = now != prevShapes
        displaysSeen = now
        if shapesChanged {
            let ownStageCreateOnly =
                dying.isEmpty && (places.isEmpty || stageScreensWaiting || stageMoveWaiting)
                && isOwnStageCreateOrMoveShapes(from: prevShapes, to: now, stageIDs: stageIDs)
            if ownStageCreateOnly {
                DisplayGate.markStageCreated()
            } else {
                DisplayGate.markChanged(real: true)
            }
        }
        guard !Tile.quitting, !systemAsleep, !sessionInactive else { return }
        // The stage was dropped (lid closed). Make it again only while a real display is the
        // main one (the stage's vendor is 0x7AB), else the new stage becomes main, is dropped, and the loop
        // repeats. Coalesced via `stageMakePending` and gated on `!lidAway` to prevent 18x wake bursts.
        guard !stages.isEmpty else {
            scheduleMakeStageWhenQuiet()
            return
        }
        // Wake launch screen-readiness wait immediately as soon as macOS publishes NSScreens for our virtual displays.
        if stageScreensWaiting {
            let available = Set(NSScreen.screens.map(\.displayID))
            if stageIDs.allSatisfy(available.contains) {
                stageScreensWaiting = false
                layoutStage(move: true, initialPlacement: places.isEmpty && dying.isEmpty)
                if !dying.isEmpty, !isWaitingForStageMove { restreamStage(force: true) }
                return
            }
        }
        // Adapt canvas tileSize, 60/120 Hz refresh ceiling, and virtual stage pixel scale cleanly when docking or moving.
        if !lidClosed(), shapesChanged {
            adaptToCurrentDisplay()
        }
        // After wake or a display change macOS can put the stage elsewhere, where the pointer
        // can wander in. At most 3 moves back to the corner in a row. Never overlap with a queued adaptDisplay swap.
        let home = stageIDs.map { CGDisplayBounds($0).origin } == stageHomes
        // alone behind a closed lid it is moved nowhere: no move to count
        stageMoves = home || stageIDs.contains(CGMainDisplayID()) ? 0 : stageMoves + 1
        layoutStage(move: !deferredSetLive && !home && stageMoves <= 3, fromScreenChange: true)
        if !systemAsleep, !sessionInactive, !lidClosed(), hasRealDisplay(not: stageIDs),
            !stageIDs.contains(CGMainDisplayID()),
            tiles.values.contains(where: { $0.shown == nil && $0.paused == nil && $0.window != nil })
        {  // not lod.res: rest() set it to 0
            settled = false
            streamsCheckDue = true
            wake()
        }
    }

    /// After any change of the stage display every stream gave 0 pictures with no error, because the old
    /// SCDisplay is stale. Take the new one, then give every tile a new stream (the old keeps its picture until
    /// the new one's first). stageGen goes up: an older refresh or restream never puts its older SCDisplay
    /// back, and a second call replaces the first.
    func restreamStage(again: Bool = true, force: Bool = false) {
        guard !Tile.quitting, !systemAsleep, !sessionInactive, !lidClosed() else { return }
        let ids = stageIDs
        guard !ids.contains(CGMainDisplayID()), hasRealDisplay(not: ids) else { return }
        let now = CACurrentMediaTime()
        let currentShapes = ids.map(stageShape)
        if force {
            restreamCoalesceWork?.cancel()
            restreamCoalesceWork = nil
            restreamStageStartedAt = now
        } else {
            let sinceLast = now - max(lastRestreamStageAt, restreamStageStartedAt)
            switch Self.restreamDecision(sinceLast: sinceLast, shapesChanged: currentShapes != stageShapeSeen) {
            case .skipDuplicate:
                return
            case .coalesce(let delay):
                restreamCoalesceWork?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.restreamCoalesceWork = nil
                    self.restreamStage(again: again)
                }
                restreamCoalesceWork = item
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
                return
            case .runNow:
                restreamCoalesceWork?.cancel()
                restreamCoalesceWork = nil
                restreamStageStartedAt = now
            }
        }
        stageGen += 1
        stageShapeSeen = currentShapes
        let gen0 = stageGen
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] c, _ in
            DispatchQueue.main.async {
                guard let self, !Tile.quitting, self.stageIDs == ids, self.stageGen == gen0 else { return }
                let d = c?.displays.filter { ids.contains($0.displayID) } ?? []
                guard d.count == ids.count else {
                    log(
                        "stage: \(d.count) of \(ids.count) hidden displays in the content after a display change\(again ? ", asking again in 0.5 s" : ", tiles may stay still")"
                    )
                    if again {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                            self?.restreamStage(again: false)
                        }
                    }
                    return
                }
                Tile.stages = d
                self.lastRestreamStageAt = CACurrentMediaTime()
                // While a page owns full screen, refresh only that tile's single stream; hidden siblings resume at pageEnd.
                if let pageID = self.page?.id {
                    if let t = self.tiles[pageID], t.window != nil, t.lod.res > 0, t.lod.fps > 0, t.paused == nil {
                        t.setLOD(t.lod, fresh: true, priority: true)
                    }
                    log("stage: new stream for full-screen window \(pageID) after a display change")
                    return
                }
                // Not a tile whose level is not applied yet (rate 0), nor a paused one: Stale,
                // minimized and shared wake only by their own path. While out of sight, refresh ONLY the
                // offSpaceSlow anchor stream so background display changes never wake every Chrome window.
                let targets: [Tile]
                if self.outOfSight {
                    let anchor = self.tiles.values.first {
                        $0.window != nil && $0.offSpaceSlow && $0.lod.res > 0 && $0.lod.fps > 0 && $0.paused == nil
                    }
                    targets = anchor.map { [$0] } ?? []
                } else {
                    targets = self.tiles.values.filter {
                        $0.window != nil && $0.lod.res > 0 && $0.lod.fps > 0 && $0.paused == nil
                    }
                }
                for t in targets { t.setLOD(t.lod, fresh: true) }
                if !self.outOfSight {
                    self.pip.map { if $0.lod.res > 0, $0.lod.fps > 0 { $0.setLOD($0.lod, fresh: true) } }
                }
                if !targets.isEmpty || (!self.outOfSight && self.pip != nil) {
                    log(
                        "stage: new streams for \(targets.count) window(s) after a display change\(self.outOfSight ? " (out-of-sight anchor)" : "")"
                    )
                }
            }
        }
    }

    /// The tile's part of the stage: its place's top-left corner and the window's own size (a size preset makes
    /// it smaller than the place). In page full screen this returns the centered wide-stage crop while wide, or the
    /// narrowed stage rect; in 1-place Split Focus it returns side-by-side non-overlapping rects inside `places[0]`.
    func place(_ t: Tile) -> CGRect? {
        guard !places.isEmpty else { return nil }
        if page?.id == t.id { return pageWideCrop ?? stageRect(t) }
        if places.count == 1, let sp = splitPair, sp.has(t.id) {
            return splitSinglePlaceRect(for: t, in: sp, place: places[0])
        }
        return CGRect(origin: places[t.slot % places.count].origin, size: t.size)
    }
    /// Tests only (group p0menus): room to the right of the window, for the rows about menus that go past its
    /// edge. 0 in the app you use.
    var testRoom: CGFloat { hooks && UserDefaults.standard.bool(forKey: "noCorner") ? 400 : 0 }
    /// The hidden display's parts, one for each place. Cached until `stageBounds`/`stageParts` changes so
    /// `stageRect(t)` allocates zero `[CGRect]` arrays per frame.
    var stageCuts: [CGRect] {
        let room = testRoom
        if let cached = stageCutsCache, cached.room == room { return cached.cuts }
        let cuts = stageBounds.each.flatMap { stageCut($0, stageParts, stageGrid(stageParts, stagePart.width)) }
        stageCutsCache = (room, cuts)
        return cuts
    }
    /// The part of the hidden display the tile's window is on: the whole of it with one live window.
    func stageRect(_ t: Tile) -> CGRect? {
        let all = stageCuts
        return places.isEmpty || all.isEmpty ? nil : all[t.slot % places.count % all.count]
    }
    /// Anchors virtual stages away from every real display's bottom-right screenshot thumbnail & Dock corner
    /// (`(maxX, maxY)`), alternating between top-left and top-right (`up: true`) when `stageTurn` toggles.
    static func safeStageSpots(
        _ real: [CGRect], _ s: CGSize, _ n: Int, preferRight: Bool = true
    ) -> [CGPoint] {
        guard !real.isEmpty, n > 0 else { return [] }
        let topRight = stageSpots(real, s, n, up: true)
        guard !preferRight else { return topRight }
        guard let anchor = real.min(by: { $0.minX + $0.minY < $1.minX + $1.minY }) else { return topRight }
        var p = CGPoint(x: anchor.minX - s.width, y: anchor.minY - s.height)
        let overlapsAny: (CGPoint) -> Bool = { origin in
            let rect = CGRect(origin: origin, size: s)
            return real.contains { $0.intersects(rect) }
        }
        guard !overlapsAny(p) else { return topRight }
        var out = [p]
        while out.count < n {
            let next = CGPoint(x: p.x - s.width, y: p.y - s.height)
            p = !overlapsAny(next) ? next : CGPoint(x: p.x - s.width, y: p.y + s.height)
            out.append(p)
        }
        return out
    }

    /// The corner of the hidden display: always anchored at top-left or top-right (`safeStageSpots`), never sharing
    /// the bottom-right screenshot thumbnail / Dock corner. Alternates cleanly on `stageTurn` during `setLive()`.
    var stageHomes: [CGPoint] {
        Self.safeStageSpots(
            realDisplays(not: hiddenIDs),
            stageWhole(stageParts), stages.count, preferRight: stageTurn)
    }
    /// The hidden display for n live windows.
    private func stageWhole(_ n: Int) -> CGSize {
        let g = stageGrid(n, stagePart.width)
        return CGSize(width: stagePart.width * CGFloat(g.across), height: stagePart.height * CGFloat(g.down))
    }
    /// One window's part of the hidden display.
    private var stagePart: CGSize {
        let s = stageSize(CanvasView.tileSize)
        return CGSize(width: s.width + testRoom, height: s.height)
    }
    func samePlace(_ a: Tile, _ b: Tile) -> Bool { !places.isEmpty && a.slot % places.count == b.slot % places.count }

    /// Where the tile is on the screen now, in the top-left coordinates that Accessibility and window bounds use.
    func screenRect(_ t: Tile) -> CGRect {
        guard let window else { return .zero }
        return flipY(window.convertToScreen(convert(cam.toView(t.layer.frame), to: nil)))
    }

    /// A window is on its way to this place on the hidden display: the others there keep their last picture (lookAway).
    func landing(at p: CGPoint, not t: Tile? = nil) {
        for u in tiles.values where u !== t && place(u)?.origin == p { u.lookAway() }
    }
    // Brings a window to its place. A new window can still be opening, full screen, or mid-move: look again
    // every 0.4 s until its frame is right. of: the ask that a later look belongs to. The newest ask goes on alone, so
    // anyone may ask at any time.
    func stageIt(_ t: Tile, tries: Int = 0, of ask: Int? = nil) {
        let t0 = CACurrentMediaTime()
        defer { slow("stage look", t0) }
        // quitting: the windows are on their way back to you (Quit.swift). page: it is where it belongs,
        // pageEnd looks again
        guard tiles[t.id] === t, !Tile.quitting, page?.id != t.id, ask == nil || ask == t.stageAsk else { return }
        if ask == nil { t.stageAsk += 1 }
        let ask = t.stageAsk
        t.stageAt = t0
        // no hidden display (the lid): layoutStage asks for every window as soon as there is one. A wait of its own for
        // each window got lost once, and the tile said "still opening" for the rest of the run
        guard let r = place(t) else {
            ensureStagePlaces()
            return
        }
        // Chrome hung or the Mac slept through the looks. No other path re-stages an unstaged tile, so retry here.
        guard tries < 50 else {
            log("stage: window \(t.id) did not reach its place, again in 5 s")
            return DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak t] in
                guard let self, let t, !Tile.quitting else { return }
                if !t.staged { self.stageIt(t, tries: 30, of: ask) }
            }
        }
        if tries == 0 {
            landing(at: r.origin, not: t)
            for u in tiles.values where u !== t && samePlace(u, t) { u.newcomer = true }
            streamsCheckDue = true
            wake()
        }  // its window comes to their place: their pictures leave it out
        // The first looks 40 ms apart, then every 0.1 s to the end of the first second, so a window that
        // opened on your screen is gone from it fast. After that every 0.4 s.
        let again = { [weak self, weak t] in
            DispatchQueue.main.asyncAfter(deadline: .now() + (tries < 3 ? 0.04 : tries < 10 ? 0.1 : 0.4)) {
                guard let self, let t, !Tile.quitting else { return }
                self.stageIt(t, tries: tries + 1, of: ask)
            }
        }  // any thread: it only books the next look
        guard let pid = t.pid else { return again() }
        // Every question and order to Chrome of one look goes to axQueue, in order. Each can wait up to the
        // 1 s Accessibility timeout, and 10 looks a second per opening window on the main thread froze the
        // canvas. Only the result comes back here.
        let known = t.ax
        let id = t.id
        let isWeb = t.isWeb
        let isChromiumBrowser =
            !isWeb
            && (t.app?.bundleIdentifier).flatMap { BrowserRegistry.shared.anyAdapter(for: $0)?.engine } == .chromium
        Self.pidAXQueue(for: pid).async { [weak self, weak t] in
            // Cache the AXEnhancedUserInterface clean check once per browser PID per launch so cold multi-window
            // staging avoids redundant cross-process AX reads on every window.
            if isChromiumBrowser {
                let firstCheck: Bool = {
                    Self.pidQueueLock.lock()
                    defer { Self.pidQueueLock.unlock() }
                    return Self.axCleanCheckedPIDs.insert(pid).inserted
                }()
                if firstCheck, axBool(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface") {
                    ensureBrowserAXClean(pid, isWeb: false)
                }
            }
            guard let ax = axWindow(id, pid: pid, known: known) else { return again() }
            if let liveLayer = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?
                .first?[kCGWindowLayer as String] as? Int, liveLayer != 0
            {
                DispatchQueue.main.async {
                    guard let self, let t, self.tiles[id] === t else { return }
                    log("stage: window \(id) promoted to layer \(liveLayer), aborting tile stage")
                    if self.focus === t { self.focus = nil }
                    self.forget(t)
                    self.lookDue = true
                    self.refresh()
                }
                return
            }
            // before reached() below: focusOn needs it
            DispatchQueue.main.async {
                guard let self, let t, self.tiles[id] === t else { return }
                t.ax = ax
            }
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
                        if let self, let t, self.tiles[id] === t {
                            log("stage: window \(id) is still in full screen after 15 looks, the strip says so")
                            self.note(t, Copy.Strip.fullScreen)
                        }
                    }
                }
                return again()
            }
            if let f = frame {
                DispatchQueue.main.async {
                    if let self, let t, self.tiles[id] === t { self.keepHome(t, f, minimized: mini) }
                }
            }
            // A minimized window keeps its frame, so its place alone does not say it is
            // there; it goes on to the un-minimize below.
            if let f = frame, near(f, r), !mini {
                return DispatchQueue.main.async {
                    guard let self, let t else { return }
                    self.reached(t, r, tries)
                }
            }
            // At its spot but at another size after >= 5 looks with stable consecutive f.size: Chrome keeps its
            // own smallest window size (a Mobile preset is narrower). Require 2 consecutive matching polls so an
            // in-flight serial AX resize at launch never shrinks the tile prematurely.
            if tries >= 4, let f = frame, abs(f.minX - r.minX) < 3, abs(f.minY - r.minY) < 3, f.width <= r.width + 3,
                !mini
            {
                let stable: Bool = {
                    Self.lastAXSizeLock.lock()
                    defer { Self.lastAXSizeLock.unlock() }
                    let prev = Self.lastAXSize[id]
                    Self.lastAXSize[id] = f.size
                    guard tries >= 5, let prev else { return false }
                    return abs(prev.width - f.size.width) < 1 && abs(prev.height - f.size.height) < 1
                }()
                if stable {
                    return DispatchQueue.main.async {
                        guard let self, let t, self.tiles[id] === t else { return }
                        Self.lastAXSizeLock.lock()
                        Self.lastAXSize.removeValue(forKey: id)
                        Self.lastAXSizeLock.unlock()
                        log("stage: window \(id) keeps \(Int(f.width))x\(Int(f.height)), Chrome's own size")
                        self.takeSize(t, f.size)
                        self.stageIt(t, tries: tries + 1, of: ask)
                    }
                }
            }
            // it keeps its frame, so the frame above still holds
            if mini { AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            // Apply move inline on pidAXQueue (skipping redundant size + 2nd origin writes when size already matches
            // within 2 pt) and read axFrame immediately so converged windows reach() in 1 queue turn with zero 40 ms sleep.
            let sizeMatches = frame.map { abs($0.width - r.width) <= 2 && abs($0.height - r.height) <= 2 } ?? false
            guard Self.applyMoveSync(ax, to: r, sizeMatches: sizeMatches) else { return }
            if !mini, let post = axFrame(ax), near(post, r) {
                return DispatchQueue.main.async {
                    guard let self, let t else { return }
                    self.reached(t, r, tries)
                }
            }
            again()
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
    /// You clicked this window while it was on its way (goIn): in now, if you did nothing else since and the pointer
    /// is still over the window.
    func goInNow(_ t: Tile) {
        guard let w = goInSoon, w.id == t.id else { return }
        goInSoon = nil
        guard CACurrentMediaTime() - w.at < 6, cam.near(w.cam), inside == nil, modal == nil,
            window?.isOnActiveSpace == true
        else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tiles[t.id] === t, self.inside == nil, self.modal == nil,
                self.window?.isOnActiveSpace == true,
                let p = CGEvent(source: nil)?.location
            else { return }
            self.enterIfPointerOver(t, at: p)
        }
    }
    /// Enters `t` at the current screen pointer `p` only when `p` still falls on `t` with nothing in front of it.
    @discardableResult
    func enterIfPointerOver(_ t: Tile, at p: CGPoint) -> Bool {
        let f = screenRect(t)
        guard f.width > 0, f.height > 0, f.contains(p), underPointer(viewPoint(p)).1 === t else { return false }
        goIn(t, u: (p.x - f.minX) / f.width, v: (p.y - f.minY) / f.height, click: false, fly: false)
        return inside === t
    }
    /// The window is at its place: the end of a stage look, on the main thread.
    func reached(_ t: Tile, _ r: CGRect, _ tries: Int) {
        guard tiles[t.id] === t else { return }
        guard place(t) == r else { return stageIt(t, tries: tries + 1) }  // the places changed while Chrome answered
        Self.lastAXSizeLock.lock()
        Self.lastAXSize.removeValue(forKey: t.id)
        Self.lastAXSizeLock.unlock()
        let wasStaged = t.staged
        t.staged = true
        untuckWhenPlaced()  // Lid.swift
        if !wasStaged, focus === t { restoreFocusAnchorIfNeeded(reactivate: false) }
        goInNow(t)
        consumePendingStageHandoff(for: t)
        newShape(t)
        streamsCheckDue = true
        if t.paused == .shared, isWaking(t) { finishWaking(t, animated: true) }
        note(t, nil, from: Copy.Strip.fullScreen)
        if held(t) {
            if pageExiting == t.id {
                // Exit hold lifts on Space-ready without imposing a blind 400 ms delay that races frame readiness.
                if pageSpaceChangedAt > pageOutAt || CACurrentMediaTime() - pageOutAt >= 0.45 { t.hold(0) }
            } else {
                t.hold(0.4)
            }
        }
        // From here its picture is a part of the hidden display, for every tile. Window-alone streams sent
        // 55 to 58 pictures a second for unchanged pages; the part-of-display stream 1 to 78. A change of
        // focus needs no new stream.
        for u in tiles.values where u.staged && samePlace(u, t) {
            u.region = focus !== u && !inSplit(u) && sharesPlace(u) ? nil : place(u)
        }
        // Mark covered same-place tiles `.shared` before updateLOD() so launch and tear-off never start > places streams.
        if !places.isEmpty, tiles.count > places.count { pausedLooks() }
        // tick gives the streams their new part of the stage; a sleeping link kept the old one until the
        // next refresh (row 11 of review code-3)
        if t.lod.res == 0 && t.wanted.fps == 0 {
            settled = false
            updateLOD()
            deferUnstagedLaunchStreams()
        }
        wake()
        log("stage: window \(t.id) is at place \(t.slot % places.count) after \(tries) looks")
        // a new window is Chrome's front window: it gets the keyboard, and the view goes to it when you
        // asked for it
        if t.fresh {
            t.fresh = false
            if anySmartRuleEnabled { applySmartRules() }
            let front = NSWorkspace.shared.frontmostApplication
            // You went to another app while it opened: it joins, the keys stay there
            if front?.processIdentifier != getpid(), !isChromiumApp(front) {
                return log(
                    "stage: window \(t.id) joined while \(front?.localizedName ?? "another app") is in front: no flight, no keyboard"
                )
            }
            handleFreshTile(t)
        }
    }

    /// Routes a newly staged tile into focus/camera without corrupting active PageFull or Fanned Stack state.
    func handleFreshTile(_ t: Tile) {
        if let p = page, p.id != t.id {
            if !t.asked {
                if bg.isHidden {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    t.layer.isHidden = true
                    t.shadow.isHidden = true
                    t.strip.isHidden = true
                    CATransaction.commit()
                }
                return log("stage: window \(t.id) joined quietly while page full screen is active")
            }
            return pagesOut(quick: true) { [weak self, weak t] ok in
                guard let self, let t, !Tile.quitting, self.tiles[t.id] === t else { return }
                if ok {
                    if let pt = self.tiles[p.id] {
                        self.pageEnd(pt) { [weak self, weak t] in
                            guard let self, let t, !Tile.quitting, self.tiles[t.id] === t else { return }
                            self.focusFreshTile(t)
                        }
                    } else {
                        self.cleanupInterruptedPageFull(nil, clearFocusFull: true)
                        self.focusFreshTile(t)
                    }
                } else {
                    self.showToast(Copy.Toast.pageStays)
                }
            }
        }
        focusFreshTile(t)
    }

    private func focusFreshTile(_ t: Tile) {
        freshAt = (t.id, CACurrentMediaTime())
        // A page opened several windows at once: only the newest gets the keyboard and the flight.
        guard !tiles.values.contains(where: { $0.id > t.id && $0.fresh }) else { return }
        // The view flies away from the tile the pointer is in; the pointer goes to the middle of the screen.
        leaveTile()
        let fanBefore = fan
        if fan != nil { gather(follow: false) }
        // The flight first, as jump does: focusOn's pass then only raises what the landing needs.
        if full != nil { enterFull(t) }
        glide(to: tileView(t))
        if let fb = fanBefore { lookout = fb.from }
        // Chrome showed one of your own windows on the way (it does that for the first window of a profile): come back
        if window?.isOnActiveSpace == false {
            log("stage: the canvas left the screen while window \(t.id) opened, coming back")
            (NSApp.delegate as? AppDelegate)?.back()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, weak t] in
                guard let self, let t, !Tile.quitting, self.tiles[t.id] === t else { return }
                self.focusOn(t)
                self.whenFocused(t) { _ in }
            }
        } else {
            focusOn(t)
            whenFocused(t) { _ in }
        }
        // A change of Space after this look comes back at once through freshAt, in the Space observer.
    }

    /// A window of Chrome's own goes to its place when your button is up. A tab you drag out of a window is a
    /// new window that still follows your hand; macOS shows the desktop for it and gives another app the front,
    /// so you are out of the canvas. That happens in the same press, so it is not by your ask: the canvas comes
    /// back, and the window stages immediately on drop without a 0.5 s delay.
    func dropped(_ t: Tile) {
        guard !Tile.quitting, tiles[t.id] === t, !t.staged else { return }
        guard NSEvent.pressedMouseButtons & 1 == 0,
            !CGEventSource.buttonState(.combinedSessionState, button: .left)
        else {
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self, weak t] in
                guard let self, let t else { return }
                self.dropped(t)
            }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self, weak t] in
            guard let self, let t, !Tile.quitting else { return }
            self.stageIt(t)
        }
    }
    /// Drains all callbacks registered via `landed(_:)` once flight and steering reach rest.
    func drainLandingCallbacks() {
        guard !landingCallbacks.isEmpty else { return }
        guard (fly == nil && steering == nil) || window?.occlusionState.contains(.visible) != true else { return }
        let callbacks = landingCallbacks
        landingCallbacks.removeAll(keepingCapacity: true)
        let t0 = CACurrentMediaTime()
        for go in callbacks { go() }
        slow("landing", t0)
    }

    func scheduleLandingDrainFallback() {
        let key = ObjectIdentifier(self)
        guard !Self.landingFallbackArmed.contains(key), !landingCallbacks.isEmpty else { return }
        Self.landingFallbackArmed.insert(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            Self.landingFallbackArmed.remove(key)
            guard let self, !Tile.quitting else { return }
            self.drainLandingCallbacks()
            if !self.landingCallbacks.isEmpty { self.scheduleLandingDrainFallback() }
        }
    }

    /// On the main thread, when no flight runs. Out of sight no tick lands one: at once.
    func landed(_ go: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if (self.fly == nil && self.steering == nil) || self.window?.occlusionState.contains(.visible) != true {
                go()
            } else {
                let wasEmpty = self.landingCallbacks.isEmpty
                self.landingCallbacks.append(go)
                if wasEmpty { self.scheduleLandingDrainFallback() }
            }
        }
    }

    /// Defers throwaway `desktopIndependentWindow` stream starts up to `3.5 s` on launch/waking tiles that still
    /// show a placeholder or sneak screenshot while moving serially on `pidAXQueue`, so windows #5+ boot directly
    /// into their final stage-part stream once `reached()` runs instead of stretching a desktop-shaped frame.
    func deferUnstagedLaunchStreams() {
        guard !places.isEmpty else { return }
        let now = CACurrentMediaTime()
        var earliestExpiry = Double.greatestFiniteMagnitude
        for t in tiles.values
        where !t.staged && t.lod.res == 0 && (t.sneak != nil || t.unveil || isWaking(t)) && now - t.born < 3.5 {
            if t.wanted.fps > 0 {
                t.wanted = LOD(res: 0, fps: 0)
            }
            earliestExpiry = min(earliestExpiry, t.born + 3.52)
        }
        if earliestExpiry < Double.greatestFiniteMagnitude {
            let delay = max(0.1, min(0.5, earliestExpiry - now))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !Tile.quitting else { return }
                if self.tiles.values.contains(where: { $0.lod.res == 0 && $0.window != nil && !$0.rests }) {
                    self.settled = false
                    self.streamsCheckDue = true
                    self.wake()
                }
            }
        }
    }
    /// Returns true when `focusOn` should preserve Chrome's current focus without sending `kAXRaiseAction` or
    /// `kAXMainAttribute = true` to `t.ax`, avoiding auto-closing open Chrome popovers (Extensions, Profile
    /// switcher, Downloads, Bookmark/Password bubbles, Address bar dropdowns).
    static func shouldPreserveActiveBrowserPopover(
        sameFocus: Bool, frontMatchesTilePID: Bool, hasActivePopups: Bool, reuseActiveFront: Bool,
        focusedWindowID: CGWindowID?, mainWindowID: CGWindowID?, tileID: CGWindowID,
        trackedTileIDs: Set<CGWindowID>
    ) -> Bool {
        guard sameFocus, frontMatchesTilePID else { return false }
        if focusedWindowID == tileID {
            return hasActivePopups || reuseActiveFront
        }
        // Another window of the same browser is main: the untracked focused window is its popover, not this tile's,
        // so the raise must happen or typing goes to that other window.
        guard mainWindowID == nil || mainWindowID == tileID else { return false }
        if let focusedWindowID, !trackedTileIDs.contains(focusedWindowID),
            hasActivePopups || mainWindowID == tileID
        {
            return true
        }
        return hasActivePopups && focusedWindowID == nil
    }

    /// Returns true when the browser is frontmost and focuses either `tileID` directly or a non-tile native
    /// child popover/bubble/sheet of `tileID`, so `whenFocused` never hammers `kAXMainAttribute` + `kAXRaiseAction`
    /// onto the parent window and auto-closes Chrome popovers.
    static func isFocusedOrHoldingTilePopover(
        focusedWindowID: CGWindowID?, focusedSubrole: String?, mainWindowID: CGWindowID?, tileID: CGWindowID,
        frontMatchesTilePID: Bool, hasActivePopups: Bool, trackedTileIDs: Set<CGWindowID>
    ) -> Bool {
        guard frontMatchesTilePID else { return false }
        if focusedWindowID == tileID { return true }
        // A dialog of another main window (say a confirm sheet) is not this tile's: held keys must not reach it.
        guard mainWindowID == nil || mainWindowID == tileID else { return false }
        if let focusedWindowID, !trackedTileIDs.contains(focusedWindowID),
            hasActivePopups || mainWindowID == tileID
                || (focusedSubrole != nil && focusedSubrole != kAXStandardWindowSubrole)
        {
            return true
        }
        return false
    }

    // The tile gets the keyboard: its window becomes Chrome's front window and Chrome the active app. The
    // canvas stays on screen (measured).
    func focusOn(
        _ t: Tile, deferLOD: Bool = false, knownYours: Bool = false, verifyFocus: Bool = true, deferBars: Bool = false,
        reuseActiveFront: Bool = false
    ) {
        let t0 = CACurrentMediaTime()
        defer { slow("focus", t0) }
        // a tile that refresh removed is still staged: the switcher's rows and late hops can hold one (row
        // 10 of review code-3)
        guard tiles[t.id] === t else { return }
        // a staged tile has its ax (reached() runs after t.ax is set), so no AX look-up here on the
        // main thread
        if !t.staged {
            if place(t) == nil {
                ensureStagePlaces()
            } else if t.window != nil, t.paused != .minimized, CACurrentMediaTime() - t.stageAt > 1 {
                stageIt(t)
            }
            return
        }
        guard let ax = t.ax, let app = t.app else { return }
        // If focusing an unpinned tile that shares a stage slot with an Always-Live pinned tile, move this tile
        // to an unpinned slot so focusing it never pauses the pinned window.
        if !isPinnedLive(t), !inSplit(t), !places.isEmpty,
            pinnedLive.contains(where: { id in tiles[id].map { samePlace($0, t) } ?? false })
        {
            let nextSlot = freeSlot(not: t)
            if nextSlot != t.slot % places.count {
                t.slot = nextSlot
                if let dest = place(t) { move(ax, to: dest) {} }
            }
        }
        guard let r = place(t) else {
            ensureStagePlaces()
            return
        }
        // a shared place has no region
        if let old = focus, old !== t { old.region = sharesPlace(old) && !inSplit(old) ? nil : place(old) }
        if peeking == t.id { peekEnd(t, ax) }  // Saver.swift
        if let f = fan {
            if let i = f.pile.firstIndex(of: t.id) {
                fan?.pick = i
                showPick(nil)
            } else {
                gather(follow: false)
            }
        }  // you went to a window outside the open stack (Stacks.swift)
        let sameFocus = focus === t
        focus = t  // the ring and the key cap follow (TileChrome.swift)
        if !t.isWeb, let bid = app.bundleIdentifier {
            NewWindowPopoverView.rememberBrowser(bundleID: bid, profile: t.incognito ? nil : t.profile)
        }
        if !chosen.isEmpty { choose([]) }  // you work in a window now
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
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        frontThen = (knownYours || yours) ? frontPID : nil
        let still = { [weak self] in self?.mayFront(t) == true }
        let give = { [weak self] in
            guard let self else { return }
            // a page you cannot see gets no keys: they are the canvas's (Conceal.swift)
            if t.paused == .concealed {
                if self.focus === t { self.keysHome(t) }
                return
            }
            guard still() else { return }
            self.raising += 1
            self.focusSuppressor.mark(pid: t.pid, tileID: t.id, duration: 0.85)
            let activateNow = {
                bringFront(app, window: ax, if: still) { self.raising -= 1 }
                if verifyFocus { self.whenFocused(t) { _ in } }
            }
            let pidNow =
                CACurrentMediaTime() - t0 < 0.02
                ? frontPID : NSWorkspace.shared.frontmostApplication?.processIdentifier
            if pidNow == t.pid {
                let hasActivePopups = !self.popups.isEmpty || !self.activeOverlayPopupFrames(for: t.id).isEmpty
                let trackedIDs = Set(self.tiles.keys)
                let tileID = t.id
                let pid = t.pid
                focusQueue.async {
                    let focusedID = pid.flatMap(chromeFocused)
                    let mainID = pid.flatMap(chromeMainWindowID)
                    if Self.shouldPreserveActiveBrowserPopover(
                        sameFocus: sameFocus, frontMatchesTilePID: true, hasActivePopups: hasActivePopups,
                        reuseActiveFront: reuseActiveFront, focusedWindowID: focusedID, mainWindowID: mainID,
                        tileID: tileID, trackedTileIDs: trackedIDs)
                    {
                        DispatchQueue.main.async { self.raising -= 1 }
                        return
                    }
                    AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                    DispatchQueue.main.async {
                        guard still() else {
                            self.raising -= 1
                            return
                        }
                        activateNow()
                    }
                }
            } else {
                // Skip redundant pre-raise when Chrome is not frontmost; bringFront activates and raises in one turn.
                activateNow()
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
        // the pointer already on the stage (goIn) is t's. Also when its app has the keyboard already: what you type in
        // the flight is then t's, and no activation is needed. Skip while a popover is open on the same focused tile.
        if fly != nil, t.paused != .concealed, sharesPlace(t) || frontThen != nil && frontThen == t.pid,
            !(sameFocus && (!popups.isEmpty || !activeOverlayPopupFrames(for: t.id).isEmpty))
        {
            focusQueue.async { AXUIElementPerformAction(ax, kAXRaiseAction as CFString) }
        }
        t.region = r
        // T's window is raised over theirs at this place (keep Split Focus halves' side-by-side regions intact).
        let shared = sharesPlace(t)
        if shared {
            for u in tiles.values where u !== t && !inSplit(u) && samePlace(u, t) { u.region = nil }
        }
        if !sameFocus || !isTopTile(t) { raise(t) }  // the tile you work in lies on top of the others
        inGoIn = false
        if !deferBars { fadeBars() }
        // Clear `.shared` on the newly raised tile BEFORE LOD evaluates stream work.
        if !sameFocus || t.paused != nil || shared { pausedLooks() }
        if !deferLOD {
            if fly != nil {
                DispatchQueue.main.async { [weak self, weak t] in
                    guard let self, let t, !Tile.quitting, self.tiles[t.id] === t else { return }
                    self.updateLOD(force: true)
                    self.deferUnstagedLaunchStreams()
                }
            } else {
                updateLOD(force: true)
                deferUnstagedLaunchStreams()
            }
        }
    }

    /// The keyboard may still go to t: you have not gone to another window, app or Space since, and no panel or
    /// name field is open.
    func mayFront(_ t: Tile) -> Bool {
        !Tile.quitting && focus === t && t.paused != .concealed && SettingsWindow.shownAt < frontAt && modal == nil
            && renaming == nil
            && !namingSoon && window?.isOnActiveSpace == true
            && frontAllowed(
                own: NSApp.isActive || familyFront, now: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                then: frontThen)
    }

    static func shouldAbortWhenFocused(
        sameFocus: Bool, onActiveSpace: Bool, settingsShownAfter: Bool, modalOpen: Bool, renaming: Bool,
        lockedOrAsleep: Bool = false
    ) -> Bool {
        !sameFocus || !onActiveSpace || settingsShownAfter || modalOpen || renaming || lockedOrAsleep
    }

    /// Runs `then` when the tile's window is Chrome's focused window and Chrome is active (asked every 10 ms,
    /// raised again each 4 looks). A click sent earlier only focuses the window, and a menu command goes to the
    /// window focused before, maybe one of your own.
    /// `keys`: for what you typed meanwhile, which waits only for the window; a click waits for all of the raise too.
    func whenFocused(_ t: Tile, keys: Bool = false, _ then: @escaping (Bool) -> Void) {
        guard let pid = t.pid else { return then(false) }
        let id = t.id
        let t0 = CACurrentMediaTime()
        // After a jump to another tile, a raise of this one would take the keys back off screen
        let f0 = focus
        func look(_ n: Int) {
            focusQueue.async { [weak self, weak t] in
                // Chrome answers on its own main thread: the wait is here, not on this app's main
                // thread
                let focusedElem = chromeFocusedElement(pid)
                let focusedID = focusedElem.flatMap(axWindowID)
                let focusedSubrole = focusedElem.flatMap { axString($0, kAXSubroleAttribute) }
                let mainID = chromeMainWindowID(pid)
                DispatchQueue.main.async {
                    guard let self, let t, !Tile.quitting, self.tiles[id] === t, t.paused != .concealed,
                        !Self.shouldAbortWhenFocused(
                            sameFocus: self.focus === f0, onActiveSpace: self.window?.isOnActiveSpace == true,
                            settingsShownAfter: SettingsWindow.shownAt >= t0, modalOpen: self.modal != nil,
                            renaming: self.renaming != nil,
                            lockedOrAsleep: self.isLockedOrSaver || self.systemAsleep)
                    else {
                        return then(false)  // hidden, left Space, or switched focus: stop polling immediately
                    }
                    let frontMatches = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                    let hasActivePopups = !self.popups.isEmpty || !self.activeOverlayPopupFrames(for: id).isEmpty
                    let focused = Self.isFocusedOrHoldingTilePopover(
                        focusedWindowID: focusedID, focusedSubrole: focusedSubrole, mainWindowID: mainID, tileID: id,
                        frontMatchesTilePID: frontMatches, hasActivePopups: hasActivePopups,
                        trackedTileIDs: Set(self.tiles.keys))
                    let ready = focused && (keys || self.raising == 0) && frontMatches
                    if ready || CACurrentMediaTime() - t0 > 2 {  // time, not looks: a slow Chrome makes each look long
                        if n > 0 {
                            log(
                                "focus: window \(id) \(ready ? "focused" : "NOT focused") after \(n) looks, \(Int((CACurrentMediaTime() - t0) * 1000)) ms"
                            )
                        }
                        // a click that waited longer is not what you want now
                        return then(ready && CACurrentMediaTime() - t0 < 3)
                    }
                    if (n % 4 == 3 || n % 6 == 5), self.focus === f0, self.fly == nil, SettingsWindow.shownAt < t0,
                        self.modal == nil, self.renaming == nil, !self.namingSoon,
                        (NSApp.isActive || self.familyFront || self.mayFront(t)),
                        self.window?.isOnActiveSpace == true, let ax = t.ax, let app = t.app
                    {  // As give(): not after you went to another app or Space.
                        // Its app has the front but gave the keys to the window it had
                        // before: a raise is enough (skip while Chrome holds an active popover). Otherwise retry
                        // bringFront at n % 6 == 5 (~60 ms) only when no earlier raise is already in flight.
                        if frontMatches {
                            if n % 4 == 3, !hasActivePopups {
                                focusQueue.async {
                                    AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
                                    AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                                }
                            }
                        } else if n % 6 == 5, self.raising == 0 {
                            bringFront(app, window: ax, if: { [weak self] in self?.mayFront(t) == true })
                        }
                    }
                    // Poll at 4 ms for the first 100 ms so tile-entry clicks land as soon as the browser activates,
                    // then fall back to 10 ms to stay light if the browser is slow.
                    let nextPoll = CACurrentMediaTime() - t0 < 0.1 ? 0.004 : 0.01
                    DispatchQueue.main.asyncAfter(deadline: .now() + nextPoll) { look(n + 1) }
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
        guard seeded || granted, !denied, !refreshing, !systemAsleep, !lidAway else { return }
        // Skip wasted SCK/AX scans while initial launch waits on DisplayGate or NSScreen stage readiness:
        // every window would be discarded until `layoutStage()` sets `places` and triggers `refresh()`.
        if places.isEmpty && (AppDelegate.deferStageForFullScreenLaunch || !stages.isEmpty) { return }
        if stages.isEmpty, !hasRealDisplay(not: []) { return }
        refreshing = true
        refreshN += 1
        lookDue = false
        let nowRefresh = CACurrentMediaTime()
        lookedAt = nowRefresh
        let refreshQoS: DispatchQoS.QoSClass = nowRefresh < pollFast ? .userInitiated : .utility
        // BREAK-IT 3: a look whose answer never comes left `refreshing` set for the whole run, and no
        // window became a tile again
        let n = refreshN
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, !Tile.quitting else { return }
            if self.refreshing, self.refreshN == n {
                self.refreshing = false
                log("window list: no answer in 10 s, asked again")
                self.refresh()
            }
        }
        let many = !places.isEmpty && (tiles.count > places.count || !seeded || !loaders.isEmpty)
        let closing = Set(tiles.values.filter(\.closing).map(\.id))
        let stagedAX = Set(tiles.values.filter { $0.staged && $0.ax != nil }.map(\.id))
        let stageNow = stageBounds
        let gen0 = stageGen
        // Use the canvas window's current real screen or cached real rects instead of scanning NSScreen.screens on main.
        let yourScreen: CGRect? =
            window?.screen.flatMap { isChukkiStage($0.displayID) ? nil : flipY($0.visibleFrame) }
            ?? cachedRealScreenRects().first
        let seen = window?.occlusionState.contains(.visible) == true
        let inFullScreen = window?.styleMask.contains(.fullScreen) == true
        let returning = comingBack  // read here: main thread
        let savedPipAX = pipsOut.mapValues(\.e).merging(knownPipAX.mapValues(\.e)) { a, _ in a }
        let adoptedPipID = pip?.id
        let mouseHeld = (NSEvent.pressedMouseButtons & 1) != 0
        let sheetChecks: [(id: CGWindowID, rect: CGRect)] = systemSheetOver.compactMap { id in
            guard id != inside?.id, let t = tiles[id], let r = place(t) else { return nil }
            return (id, r)
        }
        let optedInSnapshot = CompanionAppStore.shared.optedInBundleIDs
        let pulledSnapshot = CompanionAppStore.shared.pulledWindowIDs
        let existingTileIDs = Set(self.tiles.keys)
        let refreshStart = nowRefresh
        // Off the main thread: it stalled it 15 to 70 ms (measured). Runs at `.utility` when not `pollFast`
        // so background discovery never competes with 120 FPS capture/setup threads.
        DispatchQueue.global(qos: refreshQoS).async { [weak self] in
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, err in
                // Off the thread that brings the list: it brings every stream's start and stop too,
                // and they waited behind the questions to Chrome below (7 answers held for 0.4 s at
                // a quit).
                DispatchQueue.global(qos: refreshQoS).async {
                    guard let self else { return }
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
                    let runningApps = NSWorkspace.shared.runningApplications
                    let browserApps = runningApps.filter(isChromiumApp)
                    let browserPIDs = Set(browserApps.map(\.processIdentifier))
                    let pulledPIDs: Set<pid_t> =
                        pulledSnapshot.isEmpty
                        ? []
                        : Set(
                            (content?.windows ?? []).compactMap { w in
                                pulledSnapshot.contains(w.windowID) ? w.owningApplication?.processID : nil
                            })
                    let companionApps = runningApps.filter { a in
                        !browserPIDs.contains(a.processIdentifier)
                            && CompanionAppStore.shared.shouldDiscover(
                                app: a, optedIn: optedInSnapshot, pulledPIDs: pulledPIDs)
                    }
                    let companionPIDs = Set(companionApps.map(\.processIdentifier))
                    let apps = browserApps + companionApps
                    var appByPID: [pid_t: NSRunningApplication] = Dictionary(minimumCapacity: apps.count)
                    var bidByPID: [pid_t: String] = Dictionary(minimumCapacity: apps.count)
                    var iconByPID: [pid_t: CachedAppIcon] = Dictionary(minimumCapacity: apps.count)
                    for a in apps {
                        let p = a.processIdentifier
                        appByPID[p] = a
                        if let b = a.bundleIdentifier { bidByPID[p] = b }
                        if let icon = Self.cachedAppIcon(for: a) { iconByPID[p] = icon }
                    }
                    let pids = Set(appByPID.keys)  // 0.5 ms for 100 apps (measured)
                    let cpid = apps.first { $0.bundleIdentifier == chromeID }?.processIdentifier ?? -1
                    let shims = Set(
                        apps.filter { isWebApp($0.bundleIdentifier, exe: $0.executableURL?.lastPathComponent) }.map(
                            // web apps: every window is a tile. Another browser's join
                            // only when asked (DevTools, pop-ups stay yours)
                            \.processIdentifier))
                    var ax: [CGWindowID: AXUIElement] = [:]
                    var owner: [CGWindowID: pid_t] = [:]
                    let orderedPIDs = pids.sorted(by: { $0 == cpid && $1 != cpid })
                    if orderedPIDs.count <= 1 {
                        for p in orderedPIDs {
                            for (id, e) in axMap(p) {
                                ax[id] = e
                                owner[id] = p
                            }
                        }
                    } else {
                        // Run per-PID `axMap` concurrently so a slow browser never stalls discovery of other browsers.
                        let mapLock = NSLock()
                        var perPID = [[CGWindowID: AXUIElement]](repeating: [:], count: orderedPIDs.count)
                        DispatchQueue.concurrentPerform(iterations: orderedPIDs.count) { idx in
                            let m = axMap(orderedPIDs[idx])
                            mapLock.lock()
                            perPID[idx] = m
                            mapLock.unlock()
                        }
                        for (idx, p) in orderedPIDs.enumerated() {
                            for (id, e) in perPID[idx] {
                                ax[id] = e
                                owner[id] = p
                            }
                        }
                    }  // Chrome first: a web app's own process wins a window both list
                    // Kept for web apps: every open window of one comes onto the canvas. Not
                    // another browser's: your own Edge or Brave stays put. A window with no
                    // title, or on its way out, becomes no tile (the rule for `wins` below), so
                    // Chrome is not asked thousands of questions for it.
                    // Reuse cached AX handles for known floating PiPs before scanning off-Space tokens so known PiPs
                    // never trigger 5,000-token scans or fall into `otherFailed`.
                    for (id, e) in savedPipAX where ax[id] == nil {
                        var p: pid_t = 0
                        AXUIElementGetPid(e, &p)
                        ax[id] = e
                        owner[id] = p
                    }
                    let small = { (w: SCWindow) in
                        isFloatingPipLayer(w.windowLayer, title: w.title)
                            && pids.contains(w.owningApplication?.processID ?? -1)
                            && isFloatingPipFrame(w.frame)
                    }
                    let onStageMid = { (w: SCWindow) in
                        isPipOnStage(w.frame, stage: stageNow)
                    }
                    let behind = { (w: SCWindow) in
                        seen && !stageNow.isEmpty && small(w) && !w.isOnScreen && !onStageMid(w)
                    }  // a page's small window on your desktop, behind the canvas (Pip.swift)
                    let aliveNow = Set((content?.windows ?? []).map(\.windowID))
                    pruneOtherDesktopWindows(keeping: aliveNow)
                    let away = (content?.windows ?? []).filter {
                        ($0.owningApplication?.processID).map(pids.contains) == true
                            && ($0.windowLayer == 0 && $0.frame.height > 300
                                && ($0.title?.isEmpty == false || ax[$0.windowID] != nil)
                                && !closing.contains($0.windowID) || behind($0))
                            && ax[$0.windowID] == nil && !stagedAX.contains($0.windowID)
                    }
                    let awayIDs = Set(away.map(\.windowID))
                    let preSeeded = cachedOtherDesktopWindows(for: awayIDs)
                    if !preSeeded.isEmpty {
                        for w in away where ax[w.windowID] == nil {
                            if let e = preSeeded[w.windowID] {
                                ax[w.windowID] = e
                                owner[w.windowID] = w.owningApplication?.processID
                            }
                        }
                    }
                    var elsewhere: [pid_t: Set<CGWindowID>] = [:]
                    for w in away where ax[w.windowID] == nil {
                        guard let pid = w.owningApplication?.processID else { continue }
                        elsewhere[pid, default: []].insert(w.windowID)
                    }
                    if !elsewhere.isEmpty {
                        // Read cached off-Space hits non-blockingly while any 5,000-token scan runs independently
                        // on `otherDesktopQueue` and marks `lookDue = true` on hits.
                        let cachedOther = otherDesktopWindowsAsync(elsewhere) { [weak self] in
                            DispatchQueue.main.async {
                                guard let self, !Tile.quitting else { return }
                                self.lookDue = true
                                if !self.places.isEmpty, !self.refreshing { self.refresh() }
                            }
                        }
                        for (id, e) in cachedOther where ax[id] == nil {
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
                    let normalByPID: [pid_t: [CGRect]] = Dictionary(
                        grouping: (content?.windows ?? []).filter {
                            $0.windowLayer == 0 && pids.contains($0.owningApplication?.processID ?? -1)
                        },
                        by: { $0.owningApplication?.processID ?? -1 }
                    ).mapValues { $0.map(\.frame) }
                    var pips: [(w: SCWindow, e: AXUIElement)] = []
                    let resolvedPipTitle = { (e: AXUIElement, w: SCWindow) -> String in
                        let axTitle = axString(e, kAXTitleAttribute) ?? ""
                        return axTitle.isEmpty ? (w.title ?? "") : axTitle
                    }
                    let isPip = { (e: AXUIElement, w: SCWindow) -> Bool in
                        let sub = axString(e, kAXSubroleAttribute)
                        let title = resolvedPipTitle(e, w)
                        let pid = w.owningApplication?.processID ?? -1
                        let sameNormal = normalByPID[pid] ?? []
                        // Exempt the currently adopted PiP so parking it beside staged windows cannot tear it down.
                        let overlapsNormal =
                            w.windowID == adoptedPipID ? false : sameNormal.contains { $0.intersects(w.frame) }
                        return isFloatingPipCandidate(
                            layer: w.windowLayer, frame: w.frame, subrole: sub, title: title,
                            intersectsNormalWindow: overlapsNormal)
                    }
                    for w in content?.windows ?? [] where behind(w) {
                        _ = pipFirst(w.windowID)
                        if shouldAdoptPipWindow(
                            onStage: false, isOnScreen: w.isOnScreen, seen: seen, inFullScreen: inFullScreen,
                            title: w.title, alreadyTriedDesktop: true),
                            let e = ax[w.windowID], isPip(e, w)
                        {
                            pips.append((w, e))
                        }
                    }
                    for w in content?.windows ?? [] where small(w) && onStageMid(w) {
                        let axEl =
                            ax[w.windowID]
                            ?? (w.owningApplication?.processID).flatMap { axMap($0)[w.windowID] }
                        let pipTitle = axEl.map { resolvedPipTitle($0, w) } ?? (w.title ?? "")
                        // Keep untitled/Document PiP (e.g. Google Meet) on the hidden stage so moving it
                        // onto the desktop Space cannot trigger a Space switch. Native video PiP windows
                        // ("Picture-in-Picture" / "Picture in Picture") float natively above full-screen
                        // Chukki with live hardware video, hover, seek, and resize. Don't consume pipFirst
                        // while kept on stage so once an untitled window acquires its PiP title it moves out.
                        if shouldKeepPipOnStage(seen: seen, inFullScreen: inFullScreen, title: pipTitle) {
                            if shouldAdoptPipWindow(
                                onStage: true, isOnScreen: w.isOnScreen, seen: seen, inFullScreen: inFullScreen,
                                title: pipTitle, alreadyTriedDesktop: false),
                                let e = axEl, isPip(e, w)
                            {
                                pips.append((w, e))
                            }
                            continue
                        }
                        guard !mouseHeld, pipFirst(w.windowID) || !seen else {
                            if shouldAdoptPipWindow(
                                onStage: true, isOnScreen: w.isOnScreen, seen: seen, inFullScreen: inFullScreen,
                                title: pipTitle, alreadyTriedDesktop: true),
                                let e = axEl, isPip(e, w)
                            {
                                pips.append((w, e))
                            }
                            continue
                        }  // once while you look at the canvas; on your desktop it comes to you each time
                        guard let vf = yourScreen, let e = axEl else {
                            log(
                                "pip: floating window \(w.windowID) \(Int(w.frame.width))x\(Int(w.frame.height)) level \(w.windowLayer): no Accessibility element or no screen, not moved"
                            )
                            continue
                        }
                        // Chrome's PiP came as level 3, AXStandardWindow, with no PiP
                        // title, over its page's window. A bubble is borderless, so a
                        // floating standard window is a PiP.
                        guard isPip(e, w) else {
                            log(
                                "pip: floating window \(w.windowID) (\(Int(w.frame.width))x\(Int(w.frame.height)), level \(w.windowLayer), \(axString(e, kAXSubroleAttribute) ?? "-")) over a window, left on the stage"
                            )
                            continue
                        }
                        let home = w.frame.origin
                        let p = CGPoint(x: vf.maxX - w.frame.width - 20, y: vf.maxY - w.frame.height - 20)
                        let moved = axSet(e, at: p)
                        log(
                            "pip: floating window \(w.windowID) (\(Int(w.frame.width))x\(Int(w.frame.height)), level \(w.windowLayer)) \(moved ? "moved from the stage to your screen" : "could not be moved off the stage")"
                        )
                        if moved {
                            DispatchQueue.main.async { [weak self] in
                                guard let self, !Tile.quitting else { return }
                                let now = CACurrentMediaTime()
                                self.knownPipAX[w.windowID] = (e, now)
                                self.pipsOut[w.windowID] = (e, home, now)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                                    self?.pipsHome()
                                }
                            }
                        }
                    }
                    // Keep the live adopted PiP across a single-frame drift or in-flight re-pin unless it is
                    // genuinely floating on-screen on the real desktop.
                    if let adoptedPipID, !pips.contains(where: { $0.w.windowID == adoptedPipID }),
                        let w = (content?.windows ?? []).first(where: { $0.windowID == adoptedPipID }),
                        !(w.isOnScreen && !onStageMid(w)),
                        let e = ax[adoptedPipID] ?? savedPipAX[adoptedPipID]
                    {
                        pips.append((w, e))
                    }
                    // One round trip per window for its 6 answers, parallelized per browser PID so one busy browser
                    // never stalls reading other browsers' windows.
                    let readAt = CACurrentMediaTime()
                    let axAttrs = [
                        kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute, "AXFullScreen",
                        kAXMinimizedAttribute, kAXTitleAttribute,
                    ]
                    var byPID: [pid_t: [(CGWindowID, AXUIElement)]] = [:]
                    for (id, e) in ax {
                        byPID[owner[id] ?? -1, default: []].append((id, e))
                    }
                    let pidBuckets = Array(byPID.values)
                    let info: [CGWindowID: [Any?]]
                    if pidBuckets.count <= 1 {
                        var out: [CGWindowID: [Any?]] = Dictionary(minimumCapacity: ax.count)
                        for (id, e) in ax {
                            let v = axValues(e, axAttrs)
                            if v[0] as? String == "AXStandardWindow" { out[id] = v }
                        }
                        info = out
                    } else {
                        let infoLock = NSLock()
                        var out: [CGWindowID: [Any?]] = Dictionary(minimumCapacity: ax.count)
                        DispatchQueue.concurrentPerform(iterations: pidBuckets.count) { idx in
                            var local: [(CGWindowID, [Any?])] = []
                            local.reserveCapacity(pidBuckets[idx].count)
                            for (id, e) in pidBuckets[idx] {
                                let v = axValues(e, axAttrs)
                                if v[0] as? String == "AXStandardWindow" { local.append((id, v)) }
                            }
                            if !local.isEmpty {
                                infoLock.lock()
                                for (id, v) in local { out[id] = v }
                                infoLock.unlock()
                            }
                        }
                        info = out
                    }
                    let known = ax.filter { info[$0.key] != nil }
                    var modalIDs = Set<CGWindowID>()
                    var sheetIDs = Set<CGWindowID>()
                    if !companionPIDs.isEmpty {
                        for (id, el) in known {
                            guard let pid = owner[id], companionPIDs.contains(pid) else { continue }
                            if axBool(el, kAXModalAttribute) { modalIDs.insert(id) }
                            if axString(el, kAXRoleAttribute) == kAXSheetRole { sheetIDs.insert(id) }
                        }
                    }
                    let frames = info.compactMapValues { axRect($0[1], $0[2]) }
                    let full = Set(info.filter { $0.value[3] as? Bool == true }.keys)
                    // A minimized window keeps its frame, so the place check passes
                    let mini = Set(info.filter { $0.value[4] as? Bool == true }.keys)
                    // asked here, not on the main thread: one question per tile cost a late
                    // frame
                    let titles = info.compactMapValues { $0[5] as? String }
                    // Precompute browser classification, profile, and privacy flags off-main to keep main < 2 ms.
                    var isBrowserByID: [CGWindowID: Bool] = Dictionary(minimumCapacity: known.count)
                    var profileByID: [CGWindowID: String] = [:]
                    var isPrivateByID: [CGWindowID: Bool] = Dictionary(minimumCapacity: known.count)
                    var marksPrivByPID: [pid_t: Bool] = Dictionary(minimumCapacity: pids.count)
                    for p in pids where !companionPIDs.contains(p) {
                        marksPrivByPID[p] = BrowserRegistry.shared.marksPrivateInTitle(for: bidByPID[p])
                    }
                    for id in known.keys {
                        let pid = owner[id] ?? -1
                        if companionPIDs.contains(pid) {
                            isBrowserByID[id] = false
                            continue
                        }
                        let bid = bidByPID[pid]
                        let t = titles[id]
                        isBrowserByID[id] = isBrowserWindow(t, bundleID: bid)
                        if let pr = profileIn(t, bundleID: bid) { profileByID[id] = pr }
                        if let t, !t.isEmpty {
                            isPrivateByID[id] = BrowserRegistry.shared.isPrivateWindow(title: t, bundleID: bid)
                        }
                    }
                    // The system lists every window of every app (thousands). Only these few go
                    // to the main thread; the walk itself cost 8 to 81 ms there.
                    let every = content?.windows ?? []
                    let me = getpid()
                    let chromeWins = every.filter { w in
                        guard w.windowLayer == 0 && ofChrome(w) else { return false }
                        if existingTileIDs.contains(w.windowID) { return true }
                        return Self.isLiveNormalWindowLayer(w.windowID) { id in
                            (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?
                                .first?[kCGWindowLayer as String] as? Int
                        }
                    }
                    let maxID = every.map(\.windowID).max() ?? 0
                    let there = Set(every.map(\.windowID))
                    DiaAdapter.prune(keeping: there)
                    let frontApp = NSWorkspace.shared.frontmostApplication
                    let fpid = frontApp?.processIdentifier ?? -1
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
                    let closedSheetIDs: [CGWindowID] = sheetChecks.compactMap { check in
                        let inset = check.rect.insetBy(dx: 1, dy: 1)
                        let qlArea = check.rect.insetBy(dx: -300, dy: -300)
                        let stillUp = every.contains { w in
                            guard w.windowLayer >= 0 else { return false }
                            if w.windowLayer == 9, w.frame.width >= 250, w.frame.height >= 250,
                                w.frame.intersects(qlArea)
                            {
                                return true
                            }
                            guard w.frame.intersects(inset) else { return false }
                            return isOpenSavePanelOwner(
                                name: w.owningApplication?.applicationName,
                                bundleID: w.owningApplication?.bundleIdentifier)
                        }
                        return stillUp ? nil : check.id
                    }
                    let displays = content?.displays  // only these go on: the whole content holds thousands of windows
                    self.landed { [weak self] in  // Not in a flight: its commit cost 11 ms there.
                        // review: an answer that came after the 10 s watchdog asked again
                        // is old; the new look applies
                        guard let self, !Tile.quitting, n == self.refreshN else { return }
                        let t0 = CACurrentMediaTime()
                        var refreshCommitted = true
                        let commitRefresh = {
                            guard !refreshCommitted else { return }
                            refreshCommitted = true
                            let c0 = CACurrentMediaTime()
                            CATransaction.commit()
                            slow("refresh commit", c0)
                        }
                        defer {
                            commitRefresh()
                            slow("refresh", t0)
                        }
                        self.refreshing = false
                        // Dispatch profile discovery and AX observer registration outside CATransaction so
                        // cross-process IPC never holds a WindowServer CA commit lock open.
                        if self.browserProfiles.isEmpty { self.askAllBrowserProfiles() }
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
                        self.unwatch(keep: pids)
                        for p in pids { self.watchChrome(p, app: appByPID[p]) }
                        // review: read before closed tiles go, or Chrome's last tile
                        // closing no longer jumps
                        let wasFamily = self.familyFront
                        // One commit: updateLOD and layoutMap committed up to 3 times, each
                        // a wait while the window server is behind (refresh 89.9 ms at a
                        // YouTube start, frame F2)
                        CATransaction.begin()
                        refreshCommitted = false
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
                            let want =
                                self.lastAsk?.browserID
                                ?? self.lastAsk?.app.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? chromeID
                            self.pendingPid = apps.first { $0.bundleIdentifier == want }?.processIdentifier ?? 0
                        }
                        // One window per ask: the one Chrome's notice moved, else the first
                        // new one of the asked profile (row 1 of review code-3).
                        let askedBid =
                            self.lastAsk?.browserID ?? self.lastAsk?.app.flatMap { Bundle(url: $0)?.bundleIdentifier }
                            ?? chromeID
                        var asked =
                            self.pendingSpot == nil
                            ? nil
                            : self.pendingTaken
                                ?? chromeWins.filter {
                                    $0.windowID > self.pendingAfter && known[$0.windowID] != nil
                                        && ($0.title?.isEmpty == false || titles[$0.windowID]?.isEmpty == false)
                                        && owner[$0.windowID] == self.pendingPid
                                        && isAskedWindow(
                                            titles[$0.windowID] ?? $0.title, profile: self.pendingProfile,
                                            incognito: self.pendingIncognito, profiles: self.pendingProfiles,
                                            bundleID: askedBid)
                                }.map(\.windowID).min()
                        self.pipLook(pips)
                        pipKeep(there)
                        Self.autoStagingIDs = Self.autoStagingIDs.filter {
                            there.contains($0.key) || $0.value.at >= refreshStart || (t0 - $0.value.at) < 2.0
                        }
                        Self.tearOffSpots = Self.tearOffSpots.filter {
                            there.contains($0.key) || $0.value.at >= refreshStart || (t0 - $0.value.at) < 2.0
                        }
                        Self.pendingTearOffs = Self.pendingTearOffs.filter {
                            Self.shouldKeepPendingTearOff(
                                inWindowList: there.contains($0.key), settling: $0.value.settling,
                                startedAt: $0.value.startedAt, refreshStart: refreshStart, now: t0)
                        }
                        Self.excludedPopups = Self.excludedPopups.filter {
                            there.contains($0.key) || $0.value >= refreshStart
                        }
                        self.pipsOut = self.pipsOut.filter { there.contains($0.key) || $0.value.at >= refreshStart }
                        self.knownPipAX = self.knownPipAX.filter {
                            there.contains($0.key) || $0.value.at >= refreshStart
                        }
                        if !self.loaders.isEmpty {
                            self.outMarks.filter { !there.contains($0.expect) }.forEach(self.unmarkOut)
                        }
                        self.movedOut = self.movedOut.filter { there.contains($0.key) }
                        // one you closed on the desktop
                        self.comingBack = self.comingBack.filter { there.contains($0.key) }
                        CompanionAppStore.shared.prunePulled(keeping: there)
                        let activeTilePID = (self.inside ?? self.focus)?.pid
                        let leftMouseDown = (NSEvent.pressedMouseButtons & 1) != 0
                        let wins = chromeWins.filter { w in
                            if self.movedOut[w.windowID] != nil { return false }
                            if self.tiles[w.windowID] != nil { return true }
                            // Do not adopt a mid-drag detached tab window until mouse-up confirms it wasn't merged back.
                            if Self.pendingTearOffs[w.windowID] != nil { return false }
                            if Self.excludedPopups[w.windowID] != nil { return false }
                            if self.knownPipAX[w.windowID] != nil || self.pip?.id == w.windowID { return false }
                            // Gate `chromeMadeWindow` vs `refresh()` race: never adopt a newly created transient
                            // window while the left button is down (or tear-off inspection is in flight) for the
                            // active tile's PID.
                            if w.windowID != asked, Self.tearOffSpots[w.windowID] == nil,
                                Self.autoStagingIDs[w.windowID] == nil, w.windowID > self.lastMaxID,
                                let pid = owner[w.windowID],
                                (Self.pendingTearOffInspecting[pid] ?? 0) > 0
                                    || (leftMouseDown && activeTilePID == pid)
                            {
                                return false
                            }
                            // Wait until the hidden stage exists so tiles never open unstaged, stretch desktop frames,
                            // and rebuild streams when the stage arrives.
                            guard !self.places.isEmpty,
                                (w.title?.isEmpty == false || titles[w.windowID]?.isEmpty == false
                                    || w.windowID == asked),
                                known[w.windowID] != nil
                            else {
                                return false
                            }
                            if let pid = owner[w.windowID], companionPIDs.contains(pid) {
                                let bid = w.owningApplication?.bundleIdentifier ?? bidByPID[pid]
                                let sub = info[w.windowID]?[0] as? String
                                let frame = frames[w.windowID] ?? w.frame
                                return CompanionAppStore.isEligibleCompanionWindow(
                                    bundleID: bid, subrole: sub, layer: w.windowLayer, frame: frame,
                                    isSheet: sheetIDs.contains(w.windowID), isModal: modalIDs.contains(w.windowID),
                                    windowID: w.windowID, optedIn: optedInSnapshot, pulled: pulledSnapshot)
                            }
                            let isWeb = owner[w.windowID].map(shims.contains) == true
                            if w.windowID != asked, self.comingBack[w.windowID] == nil, !onStage(w.windowID),
                                isExcludedPopupWindow(
                                    title: titles[w.windowID] ?? w.title, documentURL: nil,
                                    size: frames[w.windowID]?.size ?? w.frame.size, isWebApp: isWeb)
                            {
                                return false
                            }
                            return w.windowID == asked || self.comingBack[w.windowID] != nil || onStage(w.windowID)
                                || (isBrowserByID[w.windowID] == true)
                                || isWeb
                        }.sorted { $0.windowID < $1.windowID }
                        let alive = Set(wins.map(\.windowID))
                        if !self.chosen.isEmpty, !self.chosen.isSubset(of: alive) {
                            self.choose(self.chosen.intersection(alive))
                        }
                        let was = Set(self.tiles.keys)
                        let lostFocus = self.reconcileClosedTiles(alive: alive, was: was)
                        var pileChange = false
                        let prevSeeded = self.seeded
                        let prevZ = self.zOrder
                        let prevStaged = Set(self.tiles.values.filter(\.staged).map(\.id))
                        let prevMini = Set(self.tiles.values.filter { $0.paused == .minimized }.map(\.id))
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
                        } else if lostFocus, self.pendingSpot == nil, self.viewHome == nil, self.drag == nil,
                            self.window?.isOnActiveSpace == true
                        {
                            // A focused window closed externally while Chukki or another app was frontmost:
                            // glide to all remaining windows instead of stranding the camera on empty canvas.
                            let v = self.fly?.to ?? self.steering?.to ?? self.cam
                            let remaining = self.tiles.values.filter { !$0.closing }.map { v.toView($0.layer.frame) }
                            if !remaining.isEmpty, !hasVisibleTile(frames: remaining, view: self.bounds),
                                let all = self.fanView() ?? self.allWindows()
                            {
                                log("close: focused window vanished off-family, fitting all windows")
                                if let f = self.full, !alive.contains(f.id) {
                                    self.full = nil
                                    self.dwellAt = 0
                                    self.hideHead()
                                }
                                self.glide(to: all)
                            }
                        }
                        var titleOrMetaChanged = false
                        // Prioritize any waking tile the user clicked during launch so it stages into slot 0 first.
                        let prioritizedID = self.launchClickTarget?.id
                        let orderedWins: [SCWindow]
                        if let prioritizedID, wins.contains(where: { $0.windowID == prioritizedID }) {
                            orderedWins =
                                wins.filter { $0.windowID == prioritizedID }
                                + wins.filter { $0.windowID != prioritizedID }
                        } else {
                            orderedWins = wins
                        }
                        // Pre-match returning windows whose CGWindowIDs changed across a reboot deterministically
                        // 1-to-1 using `(bundleID, profile, normalized domain/title)` fingerprints from Scenes.
                        let rebootCandidates:
                            [(
                                id: CGWindowID, bundleID: String?, appName: String?, profile: String?,
                                incognito: Bool, title: String
                            )] = orderedWins.compactMap { w in
                                guard self.tiles[w.windowID] == nil, w.windowID != asked,
                                    Self.tearOffSpots[w.windowID] == nil
                                else { return nil }
                                let pid = owner[w.windowID] ?? -1
                                let bid = w.owningApplication?.bundleIdentifier ?? bidByPID[pid]
                                let isPriv =
                                    isPrivateByID[w.windowID]
                                    ?? BrowserRegistry.shared.isPrivateWindow(
                                        title: titles[w.windowID] ?? w.title, bundleID: bid)
                                let directOK = self.savedPlaceCompatible(
                                    key: String(w.windowID), bundleID: bid, incognito: isPriv,
                                    title: titles[w.windowID] ?? w.title)
                                if directOK { return nil }
                                let appN = pid != cpid ? appByPID[pid]?.localizedName : nil
                                return (
                                    id: w.windowID, bundleID: bid, appName: appN,
                                    profile: profileByID[w.windowID] ?? profileIn(w.title, bundleID: bid),
                                    incognito: isPriv, title: titles[w.windowID] ?? w.title ?? ""
                                )
                            }
                        let rebootHeirs =
                            rebootCandidates.isEmpty
                            ? [:] : self.rebootHeirMap(candidates: rebootCandidates, excludingLiveIDs: alive)
                        var deferredColdStage: [(tile: Tile, immediate: Bool, priority: Bool)] = []
                        for w in orderedWins {
                            if let t = self.tiles[w.windowID] {
                                let oldTitle = t.window?.title
                                t.window = w
                                if let p = owner[w.windowID] {
                                    t.ownerPid = p
                                    if let a = appByPID[p] { t.cacheApp(a, pid: p) }
                                }
                                var tileMetaChanged = oldTitle != w.title || t.label.string == nil
                                if let e = known[w.windowID] {
                                    t.ax = e
                                    self.watchClose(t)
                                    if let pr = profileByID[w.windowID], pr != t.profile {
                                        t.profile = pr
                                        tileMetaChanged = true
                                    }
                                    let pid = owner[w.windowID] ?? -1
                                    if marksPrivByPID[pid] == true, let isPriv = isPrivateByID[w.windowID],
                                        isPriv != t.incognito
                                    {
                                        t.incognito = isPriv
                                        tileMetaChanged = true
                                    }
                                }
                                if tileMetaChanged {
                                    self.name(t)
                                    titleOrMetaChanged = true
                                }
                                if !t.asked, self.inside !== t, CACurrentMediaTime() - t.born < 2,
                                    // A reopened window whose title came late. Within 2 s only, and not under your pointer:
                                    // a new tab that loads "Google" would slide away while you type.
                                    let grave = self.takeGraveyardMatch(
                                        title: w.title,
                                        bundleID: w.owningApplication?.bundleIdentifier ?? t.app?.bundleIdentifier)
                                {
                                    let old = grave.centre
                                    self.applyGraveyardRestore(grave, to: t)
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
                                // in a room the seam decides its size (Tile.room)
                                if t.staged, t.room == nil, t0 - readAt >= 0.1, let r = self.place(t),
                                    !(frames[w.windowID].map { near($0, r) } ?? true)
                                {
                                    self.lookDue = true
                                }  // an old answer moves nothing, but it asks again
                                // Its looks come 5 s apart at most (stageIt). None for longer: they got lost.
                                if !t.staged, !t.closing, t0 - t.stageAt > 8, self.place(t) != nil,
                                    !mini.contains(w.windowID)
                                {
                                    log("stage: nobody looked for window \(t.id) any more, again")
                                    self.stageIt(t)
                                }
                                if t.staged, t.room == nil, t0 - readAt < 0.1, w.windowID != nativeTestID,
                                    w.windowID != self.peeking,
                                    NSEvent.pressedMouseButtons == 0, let r = self.place(t), !mini.contains(w.windowID),
                                    full.contains(w.windowID) || !(frames[w.windowID].map { near($0, r) } ?? true)
                                {
                                    if full.contains(w.windowID) { t.hold(nil) }
                                    t.staged = false
                                    self.stageIt(t)
                                }
                                continue
                            }
                            let preStaged = Self.autoStagingIDs.removeValue(forKey: w.windowID)
                            titleOrMetaChanged = true
                            var centre = CGPoint.zero
                            let mine = w.windowID == asked
                            let tearSpot = Self.tearOffSpots.removeValue(forKey: w.windowID)?.point
                            // After a Mac restart window numbers change: match deterministically via Scenes fingerprints.
                            let heir = mine || tearSpot != nil ? nil : rebootHeirs[w.windowID]
                            let savedKey = String(w.windowID)
                            let newWinBid =
                                w.owningApplication?.bundleIdentifier ?? bidByPID[owner[w.windowID] ?? -1]
                            let newWinPriv =
                                isPrivateByID[w.windowID]
                                ?? BrowserRegistry.shared.isPrivateWindow(
                                    title: titles[w.windowID] ?? w.title, bundleID: newWinBid)
                            let hasCompatibleSavedPlace = self.savedPlaceCompatible(
                                key: savedKey, bundleID: newWinBid, incognito: newWinPriv,
                                title: titles[w.windowID] ?? w.title)
                            if heir == nil, !mine, tearSpot == nil, !hasCompatibleSavedPlace,
                                self.mayBeConcealed(app: w.owningApplication?.bundleIdentifier, alive: alive.contains)
                            {
                                self.concealed.insert(savedKey)
                                log("conceal: window \(w.windowID) may be one you hid in the last run: hidden")
                            }
                            if !mine, tearSpot == nil, let pid = owner[w.windowID],
                                self.hiddenBefore(
                                    title: w.title ?? "", app: w.owningApplication?.bundleIdentifier, pid: pid,
                                    started: self.hiddenGone.isEmpty
                                        ? nil
                                        : (appByPID[pid] ?? NSRunningApplication(processIdentifier: pid))?.launchDate)
                            {
                                self.concealed.insert(savedKey)
                                log("conceal: window \(w.windowID) is or may be one you hid before it closed: hidden")
                            }
                            if let k = heir {
                                self.rekey(k, to: savedKey)
                                log(
                                    "new: window \(w.windowID) takes the place of window \(k) of the last run, fingerprint match"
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
                            let graveMatch:
                                (
                                    title: String, bundleID: String?, centre: CGPoint, zoom: CGFloat, size: CGSize,
                                    customName: String?, colour: String?
                                )?
                            if mine, let s = self.pendingSpot {
                                graveMatch = nil
                                centre = s
                                self.pendingSpot = nil
                                self.pollFast = 0
                                asked = nil
                            } else if let tearSpot {
                                graveMatch = nil
                                centre = tearSpot
                            } else if let ph {
                                graveMatch = nil
                                // Exact Frame-0 placeholder position (including laid-out stacks/splits and moved-out marks).
                                centre = ph.layer.position
                            }
                            // A window that comes back (File > Re-open closed) has a
                            // new number: same title, newest first.
                            else if let p = self.savedPlaces[String(w.windowID)], p.count >= 2 {
                                graveMatch = nil
                                centre = CGPoint(x: p[0], y: p[1])
                            }  // where it was when this app last ran
                            else if let g = self.takeGraveyardMatch(
                                title: w.title,
                                bundleID: w.owningApplication?.bundleIdentifier ?? bidByPID[owner[w.windowID] ?? -1])
                            {
                                graveMatch = g
                                centre = g.centre
                            } else {
                                graveMatch = nil
                                centre = self.besideFocus()
                            }
                            // Its own place from the last run, however close you set
                            // it. Before, each start spread a Fill Screen layout back
                            // out to full-size gaps.
                            let kept = !mine && ph != nil && self.savedPlaces[String(w.windowID)] != nil
                            if !inPile, !kept, ph?.card ?? .zero == .zero {
                                centre = freeSpot(near: centre, among: self.occupied(not: ph), size: self.spotSize)
                            }  // no new tile lies over another or a placeholder, wherever its spot came from
                            let savedEntry = self.savedPlaces[String(w.windowID)]
                            let initSize: CGSize
                            let initZoom: CGFloat
                            if let ph, ph.card == .zero {
                                initSize = ph.size
                                initZoom = ph.zoom
                            } else if let p = savedEntry, p.count > 5 {
                                initSize = self.savedSize(p, of: w.windowID)
                                initZoom = CGFloat(p[3])
                            } else if let ph {
                                initSize = ph.size
                                initZoom = ph.zoom
                            } else if let g = graveMatch {
                                initSize = CGSize(
                                    width: min(max(g.size.width, 200), CanvasView.workSize.width),
                                    height: min(max(g.size.height, 200), CanvasView.workSize.height))
                                initZoom = max(0.1, min(2.0, g.zoom))
                            } else {
                                initSize = CanvasView.workSize
                                initZoom = 1
                            }
                            let t = self.addTile(
                                id: w.windowID, window: w, size: initSize, zoom: initZoom, centre: centre,
                                appearing: ph == nil)
                            if let ph { self.takeOver(ph, by: t) }
                            if inPile { pileChange = true }
                            t.ax = known[w.windowID]
                            t.asked = mine
                            self.watchClose(t)
                            if let g = graveMatch { self.applyGraveyardRestore(g, to: t) }
                            // when it last had the keyboard, from the last run
                            if let p = savedEntry, p.count > 2 { t.used = p[2] }
                            if let ph, ph.card != .zero {
                                if let p = savedEntry, p.count > 5 {
                                    self.setSize(
                                        t, size: self.savedSize(p, of: w.windowID), zoom: p[3],
                                        centre: t.layer.position)
                                }
                                self.openMark(ph, t)
                            }  // at the size it has now
                            // On the hidden display before this app started, or a
                            // last-run window macOS brought back late: leave Chrome's
                            // focus and the view alone. Not new for Chrome (older
                            // number than any seen at the last look): it joins quietly.
                            let back =
                                // the last one back: the view goes to it
                                self.comingBack.removeValue(forKey: w.windowID) != nil && self.comingBack.isEmpty
                            if !back, tearSpot == nil,
                                !self.seeded
                                    || (!mine
                                        && (self.savedPlaces[String(w.windowID)] != nil || w.windowID <= self.lastMaxID))
                            {
                                t.fresh = false
                            }
                            self.launchIDs.remove(String(w.windowID))  // seen: from now on it is a tile like any other
                            let pid = owner[w.windowID] ?? -1
                            let newBid = bidByPID[pid]
                            let isCompanionWin = companionPIDs.contains(pid)
                            t.profile =
                                isCompanionWin
                                ? nil
                                : (profileByID[w.windowID] ?? profileIn(w.title, bundleID: newBid)
                                    ?? (mine ? self.pendingProfile : nil))
                            t.incognito =
                                isCompanionWin
                                ? false
                                : (mine
                                    ? self.pendingIncognito
                                    : (isPrivateByID[w.windowID]
                                        ?? BrowserRegistry.shared.isPrivateWindow(
                                            title: titles[w.windowID] ?? w.title, bundleID: newBid)))
                            t.ownerPid = pid > 0 ? pid : 0
                            if let a = appByPID[pid] {
                                t.cacheApp(a, pid: pid)
                                if pid != cpid { t.appName = a.localizedName }
                                if let cached = iconByPID[pid] {
                                    t.appIcon = cached.image
                                    t.browserMark.contents = cached.layerContents
                                }
                            }
                            #if HOOKS
                                if mine, hooks, self.hookAfter != .max {
                                    UserDefaults.standard.set(
                                        Array(
                                            ((UserDefaults.standard.array(forKey: "hookWindows") as? [Int]) ?? [])
                                                .suffix(19)) + [Int(w.windowID)], forKey: "hookWindows")
                                }  // tests: do=close <id> may close it later
                            #endif
                            let alreadyAtPreStaged: (slot: Int, dest: CGRect)? = {
                                guard let pre = preStaged, !self.places.isEmpty, pre.slot < self.places.count,
                                    self.places[pre.slot].origin == pre.dest.origin, t.size == pre.dest.size,
                                    !mini.contains(w.windowID), !full.contains(w.windowID),
                                    let frame = frames[w.windowID], near(frame, pre.dest)
                                else { return nil }
                                return (pre.slot, pre.dest)
                            }()
                            let isLaunchPriority =
                                self.launchClickTarget.map { $0.id == w.windowID || $0.id == ph?.expect } == true
                            if isLaunchPriority, let target = self.launchClickTarget {
                                t.slot = 0
                                if CACurrentMediaTime() - target.at < 6 {
                                    self.goInSoon = (t.id, target.u, target.v, target.at, self.cam)
                                }
                                self.launchClickTarget = nil
                            } else if let pre = preStaged, !self.places.isEmpty, pre.slot < self.places.count {
                                t.slot = pre.slot
                            } else if tearSpot != nil {
                                t.slot = self.freeSlot(
                                    avoiding: [self.inside, self.focus].compactMap { $0 }, not: t)
                            } else {
                                t.slot = self.freeSlot(not: t)
                            }
                            self.name(t)
                            if t.appIcon != nil { self.layoutStrip(t) }
                            if !self.adoptPendingBrowserSwapIfMatching(t) && !self.applyPendingWakeIfNeeded(for: t) {
                                _ = self.applyPendingLinkIfNeeded(for: t)
                            }
                            log(
                                "new: window \(w.windowID) \(mine ? "asked" : tearSpot != nil ? "torn-off tab" : "from \(t.appName ?? "Chrome")")\(hooks ? " \"\(w.title ?? "")\"" : "") -> place \(t.slot)\(alreadyAtPreStaged != nil ? " (pre-staged)" : "")\(isLaunchPriority ? " (prioritized)" : "")"
                            )
                            if let settled = alreadyAtPreStaged {
                                // Window already settled at its pre-staged destination: notify same-place siblings
                                // so their SCContentFilter excludes the newcomer before adopting directly as staged.
                                self.landing(at: settled.dest.origin, not: t)
                                for u in self.tiles.values where u !== t && self.samePlace(u, t) {
                                    u.newcomer = true
                                }
                                self.streamsCheckDue = true
                                t.staged = true
                                t.region = settled.dest
                                self.reached(t, settled.dest, 0)
                            } else {
                                deferredColdStage.append(
                                    (
                                        tile: t, immediate: mine || tearSpot != nil || isLaunchPriority,
                                        priority: isLaunchPriority
                                    ))
                            }
                        }
                        if !deferredColdStage.isEmpty {
                            // Stage 1 live-slot winner per slot ahead of `.shared` siblings on pidAXQueue so cold
                            // launches bring the visible front tiles online first.
                            let zRank = Dictionary(
                                uniqueKeysWithValues: z.enumerated().map { ($0.element, $0.offset) })
                            let pinnedSet = Set(self.pinnedLive)
                            let ranked = deferredColdStage.sorted { a, b in
                                let ap = a.priority ? 0 : (pinnedSet.contains(a.tile.id) ? 1 : 2)
                                let bp = b.priority ? 0 : (pinnedSet.contains(b.tile.id) ? 1 : 2)
                                if ap != bp { return ap < bp }
                                let az = zRank[a.tile.id] ?? Int.max
                                let bz = zRank[b.tile.id] ?? Int.max
                                if az != bz { return az < bz }
                                if a.tile.used != b.tile.used { return a.tile.used > b.tile.used }
                                return a.tile.id > b.tile.id
                            }
                            let placeCount = max(self.places.count, 1)
                            var claimedSlots = Set<Int>()
                            var primary: [(tile: Tile, immediate: Bool, priority: Bool)] = []
                            var secondary: [(tile: Tile, immediate: Bool, priority: Bool)] = []
                            for item in ranked {
                                if claimedSlots.insert(item.tile.slot % placeCount).inserted {
                                    primary.append(item)
                                } else {
                                    secondary.append(item)
                                }
                            }
                            for item in primary + secondary {
                                if item.immediate {
                                    self.stageIt(item.tile)
                                } else {
                                    self.dropped(item.tile)
                                }
                            }
                        }
                        slow("refresh, up to the new windows", t0)
                        // Review: Chrome or a web app came to the front before it had a
                        // tile, so the hot keys were given back; take them now that it has
                        // one.
                        if let d = NSApp.delegate as? AppDelegate, d.hotKeys.isEmpty, self.familyFront {
                            d.onFront?(frontApp ?? NSWorkspace.shared.frontmostApplication)
                        }
                        for tid in closedSheetIDs where self.inside?.id != tid {
                            self.systemSheetOver.remove(tid)
                            if let t = self.tiles[tid] {
                                if t.reach != nil { self.setReach(t, nil) }
                                self.setWide(t, false)
                                if let a = self.aside, self.asideTileID == tid {
                                    (self.menuOverflow, self.aside, self.asideTileID) = (.zero, nil, nil)
                                    if (self.fly?.to ?? self.cam).near(a) { self.glide(to: self.tileView(t)) }
                                }
                            }
                        }
                        self.finalizeRefresh(
                            maxID: maxID, alive: alive, was: was, pileChange: &pileChange, prevSeeded: prevSeeded,
                            prevZ: prevZ, prevStaged: prevStaged, prevMini: prevMini, z: z, mini: mini, apps: apps,
                            metaChanged: titleOrMetaChanged)
                        commitRefresh()
                        self.rescueStrays(strays)
                    }
                }
            }
        }
    }

    /// Records a closed tile's layout and metadata in the bounded graveyard ring so relaunching a browser or
    /// reopening a closed window restores its spot, size, zoom, custom name, and colour even after launchIDs expire.
    func recordGraveyard(_ t: Tile) {
        let rawTitle = t.window?.title
        let title = (rawTitle?.isEmpty == false ? rawTitle : t.tabTitle) ?? ""
        let pos = centres()[t.id] ?? CGPoint(x: t.layer.frame.midX, y: t.layer.frame.midY)
        let (size, zoom) = unsplit(t)
        graveyard.append(
            (
                title: title, bundleID: t.app?.bundleIdentifier, centre: pos, zoom: zoom, size: size,
                customName: tileNames[String(t.id)], colour: tileColours[String(t.id)]
            ))
        graveyard.removeFirst(max(0, graveyard.count - 50))
    }

    func takeGraveyardMatch(title: String?, bundleID: String?) -> (
        title: String, bundleID: String?, centre: CGPoint, zoom: CGFloat, size: CGSize,
        customName: String?, colour: String?
    )? {
        guard let title, !title.isEmpty else { return nil }
        if let i = graveyard.lastIndex(where: {
            $0.title == title && ($0.bundleID == bundleID || $0.bundleID == nil || bundleID == nil)
        }) {
            return graveyard.remove(at: i)
        }
        return nil
    }

    func applyGraveyardRestore(
        _ grave: (
            title: String, bundleID: String?, centre: CGPoint, zoom: CGFloat, size: CGSize,
            customName: String?, colour: String?
        ),
        to t: Tile
    ) {
        let cappedSize = CGSize(
            width: min(max(grave.size.width, 200), CanvasView.workSize.width),
            height: min(max(grave.size.height, 200), CanvasView.workSize.height))
        let restoredZoom = max(0.1, min(2.0, grave.zoom))
        if t.size != cappedSize || abs(t.zoom - restoredZoom) > 0.001 {
            if t.ax != nil {
                sizeLanded(t, cappedSize, immediate: true)
                let sizeNeedsAX = abs(t.size.width - cappedSize.width) > 2 || abs(t.size.height - cappedSize.height) > 2
                setSize(t, size: sizeNeedsAX ? nil : cappedSize, zoom: restoredZoom, centre: t.layer.position)
            } else {
                setSize(t, size: cappedSize, zoom: restoredZoom, centre: t.layer.position)
            }
        }
        if let customName = grave.customName, !customName.isEmpty, tileNames[String(t.id)] == nil {
            tileNames[String(t.id)] = customName
            UserDefaults.standard.set(tileNames, forKey: "names")
        }
        if let colour = grave.colour, !colour.isEmpty, tileColours[String(t.id)] == nil {
            tileColours[String(t.id)] = colour
            UserDefaults.standard.set(tileColours, forKey: "colours")
            paintColour(t)
        }
        name(t)
    }

    private func reconcileClosedTiles(alive: Set<CGWindowID>, was: Set<CGWindowID>) -> Bool {
        var lostFocus = false
        for (id, t) in tiles where !alive.contains(id) {
            recordGraveyard(t)
            if isConcealed(t) { hiddenGone.append((t.window?.title ?? "", t.app?.bundleIdentifier, t.pid, nil)) }
            if focus === t {
                focus = nil
                lostFocus = true
            }
            forget(t)
            // page titles (mail subjects) go to the log only in test runs
            log("closed: window \(id)\(hooks ? " \"\(t.window?.title ?? "")\"" : "")")
        }
        if pendingSpot == nil, !alive.isSuperset(of: was), !tiles.values.contains(where: \.closing) {
            pollFast = 0
        }
        hiddenGone.removeFirst(max(0, hiddenGone.count - 50))
        return lostFocus
    }

    /// Pure filter for event-driven external app stray rescue: includes regular user apps, system auth prompts,
    /// and non-`/System/` third-party launchers/utilities while never yanking system helpers (Emoji Picker,
    /// Dictation, Open/Save XPC, `screencaptureui`, `ScreenSaverEngine`).
    static func shouldRescueExternalApp(
        pid: pid_t, myPid: pid_t, activationPolicy: NSApplication.ActivationPolicy,
        bundlePath: String?, bundleID: String?, ownerName: String?, isBrowserOrTile: Bool
    ) -> Bool {
        guard pid > 1, pid != myPid, !isBrowserOrTile else { return false }
        if isSystemAuthOwner(name: ownerName, bundleID: bundleID) { return true }
        if activationPolicy == .regular { return true }
        guard activationPolicy != .prohibited, let path = bundlePath, !path.isEmpty else { return false }
        return !path.hasPrefix("/System/") && !path.contains("/Input Methods/")
    }

    func shouldRescueExternalApp(_ app: NSRunningApplication, isBrowserOrTile: Bool) -> Bool {
        Self.shouldRescueExternalApp(
            pid: app.processIdentifier, myPid: getpid(), activationPolicy: app.activationPolicy,
            bundlePath: app.bundleURL?.path, bundleID: app.bundleIdentifier, ownerName: app.localizedName,
            isBrowserOrTile: isBrowserOrTile)
    }

    /// Moves a stray AX window from the hidden stage onto `home` using `homeFrame`, respecting quit checks.
    @discardableResult
    private static func rescueWindowToHome(
        _ e: AXUIElement, frame: CGRect, stageBounds: Area, home: CGRect
    ) -> CGRect? {
        guard !isQuittingAX() else { return nil }
        let fromStage = stageBounds.at(CGPoint(x: frame.midX, y: frame.midY)) ?? frame
        let to = homeFrame(frame, from: fromStage, to: home)
        let sizeMatches = abs(to.width - frame.width) <= 2 && abs(to.height - frame.height) <= 2
        guard applyMoveSync(e, to: to, sizeMatches: sizeMatches) else { return nil }
        return to
    }

    private func rescueStrays(_ strays: [SCWindow]) {
        guard !strays.isEmpty else { return }
        // Another app's window that opened on the hidden display (macOS opens new windows where the active window
        // is): bring it onto the canvas window's real screen using homeFrame so proportions stay inside visibleFrame.
        // Isolated onto `strayAXQueue` (.utility, 0.25 s AX timeout) so third-party apps never HoL-block Chrome's `axQueue`.
        let home = realScreenFrame(visible: true)
        let stageNow = stageBounds
        for w in strays where tiles[w.windowID] == nil {
            guard let pid = w.owningApplication?.processID else { continue }
            let id = w.windowID
            let frame = w.frame
            if let stage = stageNow.at(CGPoint(x: frame.midX, y: frame.midY)),
                isMenuBarHostStrip(frame, on: stage)
            {
                continue
            }
            let who =
                "\(w.owningApplication?.applicationName ?? "?") (process \(pid), bundle \(w.owningApplication?.bundleIdentifier ?? "?"))"
            strayAXQueue.async {
                guard let e = axWindowWithTimeout(id, pid: pid, timeout: strayAXTimeout),
                    let to = Self.rescueWindowToHome(e, frame: frame, stageBounds: stageNow, home: home)
                else { return }
                log("rescued window \(id) of \(who) from the hidden display to \(Int(to.minX)),\(Int(to.minY))")
            }
        }
    }

    /// Event-driven stray rescue for external apps activated or launched while a virtual stage exists (runs even
    /// when Chukki is out of sight, coalesced per PID with zero periodic polling, isolated onto `strayAXQueue`).
    func rescueActivatedAppStrays(pid: pid_t, delays: [Double]) {
        guard !Tile.quitting, !stages.isEmpty, !systemAsleep, !sessionInactive, !isLockedOrSaver,
            pid > 1, pid != getpid()
        else { return }
        let gen = (rescueAppGen[pid] ?? 0) &+ 1
        rescueAppGen[pid] = gen
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.rescueAppGen[pid] == gen, !Tile.quitting, !self.stages.isEmpty,
                    !self.systemAsleep, !self.sessionInactive, !self.isLockedOrSaver
                else { return }
                let stageNow = self.stageBounds
                guard !stageNow.isEmpty else { return }
                let home = self.realScreenFrame(visible: true)
                let trackedIDs = Set(self.tiles.keys).union(self.pip.map { [$0.id] } ?? [])
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let list =
                        (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []
                    let hits: [(id: CGWindowID, frame: CGRect, name: String)] = list.compactMap { w in
                        guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                            let id = w[kCGWindowNumber as String] as? CGWindowID, !trackedIDs.contains(id),
                            ((w[kCGWindowLayer as String] as? Int) ?? -1) >= 0,
                            ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0,
                            let b = wsFrame(w), b.width > 80, b.height > 28,
                            let stage = stageNow.at(CGPoint(x: b.midX, y: b.midY)),
                            !isMenuBarHostStrip(b, on: stage)
                        else { return nil }
                        return (id, b, (w[kCGWindowOwnerName as String] as? String) ?? "?")
                    }
                    guard !hits.isEmpty else { return }
                    strayAXQueue.async {
                        var movedAny = false
                        for h in hits {
                            guard !Self.isQuittingAX(),
                                let e = axWindowWithTimeout(h.id, pid: pid, timeout: strayAXTimeout),
                                let to = Self.rescueWindowToHome(e, frame: h.frame, stageBounds: stageNow, home: home)
                            else { continue }
                            movedAny = true
                            log(
                                "rescued activated window \(h.id) of \(h.name) (pid \(pid)) from hidden display to \(Int(to.minX)),\(Int(to.minY))"
                            )
                        }
                        if movedAny {
                            DispatchQueue.main.async { self?.leaveTile(why: "other window", yours: true) }
                        }
                    }
                }
            }
        }
    }

    private func finalizeRefresh(
        maxID: CGWindowID, alive: Set<CGWindowID>, was: Set<CGWindowID>, pileChange: inout Bool, prevSeeded: Bool,
        prevZ: [CGWindowID], prevStaged: Set<CGWindowID>, prevMini: Set<CGWindowID>, z: [CGWindowID],
        mini: Set<CGWindowID>, apps: [NSRunningApplication], metaChanged: Bool
    ) {
        lastMaxID = maxID
        // Seed as soon as we adopt live windows (even before places exist) or once places are ready.
        if !places.isEmpty || !tiles.isEmpty {
            if !seeded {
                if launchCameraLocked {
                    // Frame-0 launchView already framed the workspace; never clobber it unless user hasn't
                    // touched the camera and zero live tiles intersect the viewport.
                    if !userTouchedCamera, !tiles.isEmpty {
                        let visibleFrames = tiles.values.filter { !$0.closing }.map { cam.toView($0.layer.frame) }
                        if !hasVisibleTile(frames: visibleFrames, view: bounds), let all = allView() {
                            glide(to: all)
                        }
                    }
                } else {
                    restoreView()
                }
            }
            seeded = true
        }
        // closed windows leave their piles (not before the first seeded look)
        if seeded, !tiles.isEmpty {
            // the last run's windows that macOS has not brought back yet keep their place in their pile
            // (row 2 of review code-3)
            let wait = launchWaiting()
            let gone = Set(piles.joined()).filter { tiles[$0] == nil && !wait.contains(String($0)) }
            if !gone.isEmpty {
                piles = without(piles, gone)
                setSplits(splits)
                pileChange = true
            }
        }
        if pileChange { settlePiles() }
        zOrder = z
        let listChanged = alive != was
        if listChanged { fitHalves() }
        let stagedChanged = Set(tiles.values.filter(\.staged).map(\.id)) != prevStaged
        let miniChanged = Set(tiles.values.filter { $0.paused == .minimized }.map(\.id)) != prevMini
        if !prevSeeded || listChanged || stagedChanged || miniChanged || z != prevZ || !mini.isEmpty {
            pausedLooks(mini: mini)
        }
        if let i = inside, mini.contains(i.id) {
            log("in: window \(i.id) was minimized, pointer back on the canvas")
            leaveTile(why: "minimized")
            // command-M in the tile: the pointer was left over the bare stage, and the next click went to
            // Finder's desktop
        }
        // Defer UserDefaults + layout.json persistence outside refresh()'s CATransaction.
        if !prevSeeded || listChanged || pileChange || metaChanged {
            scheduleSavePlacesIfChanged()
        }
        if !prevSeeded || listChanged {
            renumber()
        }
        // Command-H in a tile hides every Chrome window, also those on the stage: every tile goes blank. Only
        // while you look at the canvas, and only an app with a tile (an Edge you hid stays hidden).
        if NSApp.isActive {
            for c in apps
            where c.isHidden && !tucked.contains(c.processIdentifier)
                && tiles.values.contains(where: { $0.pid == c.processIdentifier })
            {
                log("chrome: \(c.localizedName ?? "?") was hidden, the tiles would be blank: unhide")
                c.unhide()
            }
        }
        let changed =
            !prevSeeded || listChanged || pileChange || z != prevZ
            || hasUnstartedLiveTile
            || stagedChanged || miniChanged
        if changed || !settled {
            settled = false
            // Defer LOD/lid/map work past refresh()'s CATransaction.commit() so WindowServer never stalls
            // lid setFrame IPC inside the refresh transaction.
            DispatchQueue.main.async { [weak self] in
                guard let self, !Tile.quitting else { return }
                self.updateLOD()
                self.deferUnstagedLaunchStreams()
                if !self.settled || self.fly != nil || self.steering != nil { self.layoutMap() }
            }
        }
    }

    /// Restores canvas backdrop, chrome, and PageFull state cleanly when an active PageFull tile closes or
    /// the lid falls mid-PageFull so the canvas is never stranded in `solid(true)` with stale state.
    func cleanupInterruptedPageFull(_ t: Tile?, clearFocusFull: Bool, removingTile: Bool = false) {
        let p = page
        let origin = pageOrigin
        page = nil
        pageOrigin = nil
        pageExiting = nil
        pageWideCrop = nil
        pageGlidePending = nil
        pageOutAt = CACurrentMediaTime()
        uncoverPage()
        t?.setSkipVideoLook(false)
        if clearFocusFull, let id = p?.id ?? t?.id, full?.id == id { full = nil }
        if splitPair == nil, splitSeam != nil {
            detachSplitSeam()
        }
        switch origin {
        case .split(let pair, _, let from, let mid, let zoom):
            let lt = tiles[pair.left]
            let rt = tiles[pair.right]
            let surviving = [lt, rt].compactMap { $0 }.filter { !(removingTile && $0 === t) }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for h in [lt, rt].compactMap({ $0 }) {
                dropHold(h)
                fitted[h.id] = nil
            }
            if surviving.count == 2, let lt, let rt, splits.contains(where: pair.same) {
                let lPos = leftSpot(pair, mid: mid, zoom: zoom)
                setSize(lt, zoom: zoom, centre: lPos)
                if let b = besideLeft(pair) { setSize(rt, zoom: b.zoom, centre: b.at) }
                if full == nil, splitPair == nil {
                    for h in [lt, rt] {
                        h.layer.isHidden = false
                        h.shadow.isHidden = false
                        h.strip.isHidden = false
                    }
                } else if bg.isHidden {
                    for h in [lt, rt] where full?.id != h.id && splitPair?.has(h.id) != true {
                        h.layer.isHidden = true
                        h.shadow.isHidden = true
                        h.strip.isHidden = true
                    }
                }
            } else {
                for h in surviving {
                    setSize(h, zoom: zoom, centre: mid)
                    if full == nil, splitPair == nil {
                        h.layer.isHidden = false
                        h.shadow.isHidden = false
                        h.strip.isHidden = isHiddenCard(h)
                    } else if bg.isHidden, full?.id != h.id, splitPair?.has(h.id) != true {
                        h.layer.isHidden = true
                        h.shadow.isHidden = true
                        h.strip.isHidden = true
                    }
                }
            }
            CATransaction.commit()
            if splitPair == nil, full == nil {
                cam = adaptCamera(from)
                fly = nil
                steering = nil
                apply()
            }
        case .overview(_, let savedCam, let nearFull):
            if let t, !removingTile {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                dropHold(t)
                setSize(t, zoom: t.zoom, centre: t.layer.position)
                if full == nil, splitPair == nil {
                    t.layer.isHidden = false
                    t.shadow.isHidden = false
                    t.strip.isHidden = isHiddenCard(t)
                }
                CATransaction.commit()
                if full == nil, splitPair == nil {
                    cam = nearFull ? tileView(t) : adaptCamera(savedCam)
                    fly = nil
                    steering = nil
                    apply()
                }
            } else if full == nil, splitPair == nil {
                cam = adaptCamera(savedCam)
                fly = nil
                steering = nil
                apply()
            }
        case .stack(_, let savedCam, let wasFan, let fittedZoom):
            if let t, !removingTile {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                dropHold(t)
                if splitPair?.has(t.id) != true { fitted[t.id] = fittedZoom }
                if let f = wasFan, fan != nil {
                    setSize(t, zoom: fittedZoom?.fit ?? t.zoom, centre: t.layer.position)
                    if full == nil, splitPair == nil {
                        shade.isHidden = false
                        for id in f.pile {
                            if let c = tiles[id] {
                                c.layer.isHidden = false
                                c.shadow.isHidden = false
                                c.strip.isHidden = false
                            }
                        }
                        dimOthers(fan)
                    }
                } else {
                    setSize(t, zoom: fittedZoom?.fit ?? ownZoom(t), centre: t.layer.position)
                }
                CATransaction.commit()
            }
            if full == nil, splitPair == nil {
                cam = adaptCamera(savedCam)
                fly = nil
                steering = nil
                apply()
            }
        case .focus(_):
            if !clearFocusFull, let t, !removingTile, full?.id == t.id {
                if !lidAway, !places.isEmpty {
                    sizeLanded(t, focusSize, immediate: true)
                }
                cam = tileView(t)
                fly = nil
                steering = nil
                apply()
            }
        case nil:
            break
        }
        if full == nil, splitPair == nil {
            solid(false)
            if fan != nil {
                shade.isHidden = false
                if !removingTile {
                    refan()
                    recenterShade()
                }
            } else {
                if !removingTile {
                    layPiles()
                    dressStrips()
                }
                updateNearShade()
            }
        } else if fan != nil {
            shade.isHidden = false
        }
        settled = false
        wake()
    }

    /// A tile goes: its window closed, or you moved it out (MoveOut.swift).
    func forget(_ t: Tile) {
        // before it goes: the other half of a split you aim at is shown at 0.98 too
        if let g = target, g === t || split(of: t)?.has(g.id) == true { aim(nil, skip: []) }
        if let p = page, p.id == t.id {
            cleanupInterruptedPageFull(t, clearFocusFull: true, removingTile: true)
            setLive()
        }  // the focus it brought goes with it
        if lidPageWas?.id == t.id { lidPageWas = nil }
        systemSheetOver.remove(t.id)
        clearAutoHiddenZoneTile(t.id)
        if let rec = activeVideoRecorder, rec.tileID == t.id { stopWindowRecording() }
        t.stop()
        if let w = lids.removeValue(forKey: t.id) {
            t.setLidded(false)
            if !lids.values.contains(where: { $0 === w }) {
                recycleLidWindow(w)
            }
        }
        tiles[t.id] = nil
        cleanupWakingState(t)
        Self.lastAXSizeLock.lock()
        Self.lastAXSize.removeValue(forKey: t.id)
        Self.lastAXSizeLock.unlock()
        if nearShaded?.id == t.id { hideNearShade() }
        if let sp = splitPair, sp.left == t.id || sp.right == t.id { endSplitPair(animated: false) }
        dropTileSnaps(t.id)
        unpinLive(t.id)
        fitted[t.id] = nil
        closeWatched.remove(t.id)
        Self.watchedAXWindows.remove(t.id)
        Self.pendingTearOffs.removeValue(forKey: t.id)
        Self.tearOffSpots.removeValue(forKey: t.id)
        Self.autoStagingIDs.removeValue(forKey: t.id)
        Self.excludedPopups.removeValue(forKey: t.id)
        miniClosed.remove(t.id)
        clearSwitchBrowserState(for: t.id)
        clearPageWatch(for: t.id)
        syncPageCutouts()
        syncWipeCompare()
        syncQuickPeek()
        pruneWorkingScope()
        layoutZones()
        if selectedZoneID != nil { layoutZoneActionBar() }
        hold = holdStep(hold, .gone(t))  // not yours any more, and its last picture (about 27.6 MB) is let go
        // the metal layer's 2 drawables (54 MB) and its hold on the tile go now, not at the next report
        if directTile === t { endDirect(keep: false) }
        if picked === t { showPick(nil) }
        if hovered === t { hover(nil) }
        if fanned(t.id) { refan() }  // the other cards close the gap
    }

    enum PipsHomeAction: Equatable {
        case dropClosed
        case keepFloatingOnScreen
        case moveToStage(CGPoint)
        case deferNoSpot
    }

    /// Pure decision helper for `pipsHome()`: drops closed windows, leaves genuinely on-screen floating PiPs alone,
    /// and computes a fresh `pipSpot` (rather than stale `savedHome` from old `places`) when hidden behind Chukki.
    static func pipsHomeAction(
        windowExists: Bool, isOnScreen: Bool, curSize: CGSize,
        places: [CGRect], stage: Area, busySlot: Int?, savedHome: CGPoint
    ) -> PipsHomeAction {
        guard windowExists else { return .dropClosed }
        guard !isOnScreen else { return .keepFloatingOnScreen }
        if let spot = pipSpot(curSize, places: places, busy: busySlot) {
            return .moveToStage(spot)
        }
        if stage.contains(savedHome) {
            return .moveToStage(savedHome)
        }
        return .deferNoSpot
    }

    /// Runs `pipsHome()` immediately plus one trailing 250 ms check after Space returns or full-screen entry,
    /// clearing off-Space AX failures so stranded floating PiPs always recover.
    func schedulePipsHome() {
        clearOtherDesktopFailures()
        pipsHome()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.pipsHome() }
    }

    /// A floating window that does not show over the full-screen canvas goes back to the stage. Meet's small
    /// window lay on the desktop behind the canvas, and Chrome opens the next one where the last one was: on
    /// the desktop, so macOS left the canvas for it. A window that does show over the canvas stays; so does one
    /// on the desktop you are on. Queries WindowServer off the main thread.
    func pipsHome() {
        #if HOOKS
            let infoHook = pipsHomeWindowInfoHook
            let moveHook = pipsHomeMoveHook
            let visible =
                (infoHook != nil || moveHook != nil)
                || (window?.occlusionState.contains(.visible) == true && window?.isOnActiveSpace == true)
        #else
            let visible = window?.occlusionState.contains(.visible) == true && window?.isOnActiveSpace == true
        #endif
        guard !pipsHomeChecking, visible, !pipsOut.isEmpty, !places.isEmpty else { return }
        pipsHomeChecking = true
        let snapshot = pipsOut
        let placesNow = places
        let stageNow = stageBounds
        let busySlot = (inside ?? focus).map { $0.slot % placesNow.count }
        axQueue.async { [weak self] in
            var closedIDs: [CGWindowID] = []
            var movedAX: [CGWindowID: AXUIElement] = [:]
            for (id, pip) in snapshot {
                let exists: Bool
                let isOnScreen: Bool
                let curSize: CGSize
                #if HOOKS
                    if let infoHook {
                        let hooked = infoHook(id)
                        exists = hooked.exists
                        isOnScreen = hooked.isOnScreen
                        curSize = hooked.size
                    } else {
                        let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
                        exists = info != nil
                        isOnScreen = info?[kCGWindowIsOnscreen as String] as? Bool == true
                        curSize =
                            info.flatMap(wsFrame)?.size ?? axFrame(pip.e)?.size ?? CGSize(width: 400, height: 225)
                    }
                #else
                    let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
                    exists = info != nil
                    isOnScreen = info?[kCGWindowIsOnscreen as String] as? Bool == true
                    curSize = info.flatMap(wsFrame)?.size ?? axFrame(pip.e)?.size ?? CGSize(width: 400, height: 225)
                #endif
                switch Self.pipsHomeAction(
                    windowExists: exists, isOnScreen: isOnScreen, curSize: curSize,
                    places: placesNow, stage: stageNow, busySlot: busySlot, savedHome: pip.home)
                {
                case .dropClosed:
                    closedIDs.append(id)
                case .keepFloatingOnScreen, .deferNoSpot:
                    continue
                case .moveToStage(let spot):
                    #if HOOKS
                        let ok = moveHook?(id, pip.e, spot) ?? axSet(pip.e, at: spot)
                    #else
                        let ok = axSet(pip.e, at: spot)
                    #endif
                    if ok {
                        _ = pipFirst(id)
                        movedAX[id] = pip.e
                    }
                    log(
                        "pip: floating window \(id) does not show over the canvas, \(ok ? "back on the stage" : "could not go back to the stage")"
                    )
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.pipsHomeChecking = false
                guard !Tile.quitting, !closedIDs.isEmpty || !movedAX.isEmpty else { return }
                let now = CACurrentMediaTime()
                for id in closedIDs {
                    self.pipsOut[id] = nil
                    self.knownPipAX[id] = nil
                    self.miniClosed.remove(id)
                }
                for (id, e) in movedAX {
                    self.pipsOut[id] = nil
                    self.knownPipAX[id] = (e, now)
                }
                if !movedAX.isEmpty {
                    self.lookDue = true
                    self.pollFast = max(self.pollFast, now + 2)
                    #if HOOKS
                        if infoHook == nil && moveHook == nil { self.refresh() }
                    #else
                        self.refresh()
                    #endif
                }  // it is drawn on the canvas now (Pip.swift)
            }
        }
    }

    /// Invoked from `NSWorkspace.didLaunchApplicationNotification` so cold-started browsers attach `AXObserver`
    /// with stepped backoff as soon as their Accessibility server comes online (instead of waiting up to 2-10 s).
    func onBrowserLaunched(_ app: NSRunningApplication) {
        guard granted, !Tile.quitting, isChromiumApp(app) else { return }
        let pid = app.processIdentifier
        guard pid > 1 else { return }
        lookDue = true
        pollFast = max(pollFast, CACurrentMediaTime() + 4)
        watchChromeWithRetry(pid, attempt: 0)
    }

    /// Exponential retry delays for unresponsive AXObserver targets, capped so helper PIDs stop retrying.
    static func watchRetryDelay(attempt: Int) -> Double? {
        let delays = [0.5, 1.0, 2.0, 4.0, 8.0]
        return attempt >= 0 && attempt < delays.count ? delays[attempt] : nil
    }

    /// External `refresh()` callers skip PIDs that already have a retry backoff in flight or exhausted retries,
    /// while scheduled retry callbacks and fresh launches (`fromRetry: true`) proceed.
    static func shouldAttemptWatch(attempts: Int, fromRetry: Bool) -> Bool {
        fromRetry || attempts == 0
    }

    private func watchChromeWithRetry(_ pid: pid_t, attempt: Int) {
        guard !Tile.quitting, watchers[pid] == nil, kill(pid, 0) == 0 else { return }
        let nextGen = (Self.watchRetryGen[pid] ?? 0) + 1
        Self.watchRetryGen[pid] = nextGen
        if attempt == 0 {
            Self.watchRetryAttempts[pid] = 0
            watchChrome(pid, fromRetry: true)
            if watchers[pid] != nil { return }
        }
        guard let delay = Self.watchRetryDelay(attempt: attempt) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !Tile.quitting, Self.watchRetryGen[pid] == nextGen,
                self.watchers[pid] == nil, kill(pid, 0) == 0
            else { return }
            self.watchChrome(pid, fromRetry: true)
            if self.watchers[pid] == nil {
                let nextAttempt = max(attempt + 1, (Self.watchRetryAttempts[pid] ?? attempt) + 1)
                Self.watchRetryAttempts[pid] = nextAttempt
                self.watchChromeWithRetry(pid, attempt: nextAttempt)
            }
        }
    }
    /// Exponential backoff for PIDs where `AXObserverCreate` failed so dead/non-UI helpers never force 2 s refreshes.
    static func watchMissedDelay(tries: Int) -> Double? {
        let delays = [2.0, 4.0, 8.0, 16.0, 32.0]
        return tries >= 1 && tries <= delays.count ? delays[tries - 1] : nil
    }

    /// Prunes dead or non-UI helper PIDs from `watchMissed` and returns true only when a live PID's backoff is due.
    func hasDueWatchMissed(at now: Double = CACurrentMediaTime()) -> Bool {
        guard !watchMissed.isEmpty else { return false }
        var anyDue = false
        for pid in Array(watchMissed) {
            let app = NSRunningApplication(processIdentifier: pid)
            let alive = kill(pid, 0) == 0
            let isNonUI = app == nil || app?.activationPolicy == .prohibited
            if !alive || isNonUI {
                watchMissed.remove(pid)
                watchMissedBackoff.removeValue(forKey: pid)
                continue
            }
            if now >= (watchMissedBackoff[pid]?.nextAt ?? 0) {
                anyDue = true
            }
        }
        return anyDue
    }

    // Chrome says so the instant it makes a window: the window you asked for goes to the hidden display right
    // then, before the 0.3 s poll, so it does not sit on your screen and jump away.
    func watchChrome(_ pid: pid_t, fromRetry: Bool = false, app preReadApp: NSRunningApplication? = nil) {
        guard watchers[pid] == nil else { return }
        guard Self.shouldAttemptWatch(attempts: Self.watchRetryAttempts[pid] ?? 0, fromRetry: fromRetry) else {
            return
        }
        if let backoff = watchMissedBackoff[pid], CACurrentMediaTime() < backoff.nextAt {
            return
        }
        var o: AXObserver?
        guard
            AXObserverCreate(
                pid,
                { _, e, n, me in
                    let v = Unmanaged<CanvasView>.fromOpaque(me!).takeUnretainedValue()
                    let nameStr = n as String
                    if ![
                        kAXTitleChangedNotification, kAXMenuOpenedNotification, kAXMenuClosedNotification,
                        kAXUIElementDestroyedNotification, kAXWindowCreatedNotification,
                        kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                    ].contains(nameStr), nameStr != kAXMovedNotification || v.peeking == nil {
                        v.lookDue = true
                        // these change no window (or handle lookDue selectively in their handlers)
                    }
                    switch nameStr {
                    case kAXUIElementDestroyedNotification: v.chromeClosedWindow(e)
                    case kAXTitleChangedNotification: v.chromeRetitled(e)
                    case kAXResizedNotification: v.chromeResized(e)
                    // a menu of Chrome's own (AppKit) is seen now, not at the next poll; the
                    // poll stays for menus that do not say so
                    case kAXMenuOpenedNotification, kAXMenuClosedNotification: v.lookMenus()
                    case kAXWindowCreatedNotification:
                        v.chromeMadeWindow(e)
                    case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
                        v.browserWindowFocused(e, notification: nameStr)
                    default: break  // moved, to the Dock, back from it: the next look
                    }
                }, &o) == .success, let o
        else {
            let app = preReadApp ?? NSRunningApplication(processIdentifier: pid)
            guard kill(pid, 0) == 0, let app, app.activationPolicy != .prohibited else {
                watchMissed.remove(pid)
                watchMissedBackoff.removeValue(forKey: pid)
                return
            }
            let tries = (watchMissedBackoff[pid]?.tries ?? 0) + 1
            if let delay = Self.watchMissedDelay(tries: tries) {
                watchMissedBackoff[pid] = (tries: tries, nextAt: CACurrentMediaTime() + delay)
                if watchMissed.insert(pid).inserted { log("watch: no observer for process \(pid)") }
            } else {
                watchMissed.remove(pid)
                watchMissedBackoff[pid] = (tries: tries, nextAt: .infinity)
            }
            return
        }
        let me = Unmanaged.passUnretained(self).toOpaque()
        axQueue.async { [weak self] in
            let add = { (n: String) in
                AXObserverAddNotification(o, AXUIElementCreateApplication(pid), n as CFString, me) == .success
            }
            if add(kAXWindowCreatedNotification) {
                _ = add(kAXMenuOpenedNotification)
                _ = add(kAXMenuClosedNotification)
                _ = add(kAXFocusedWindowChangedNotification)
                _ = add(kAXMainWindowChangedNotification)
                DispatchQueue.main.async {
                    Self.watchRetryAttempts[pid] = nil
                    Self.watchRetryGen[pid] = nil
                }
                return
            }  // refused: the menus are not asked for too, each can hold every raise behind it for 1 s
            // a browser that just started does not answer yet: retry with stepped backoff so its first windows
            // are intercepted right away instead of waiting up to 10 s
            DispatchQueue.main.async {
                guard let self, self.watchers[pid] === o else { return }
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
                self.watchers[pid] = nil
                self.lookDue = true
                // their notices went with it: the next observer asks again, or their close, title
                // and size came up to 10 s late for life
                let affected = self.tiles.values.filter { $0.pid == pid }.map(\.id)
                self.closeWatched.subtract(affected)
                Self.watchedAXWindows.subtract(affected)
                let nextAttempt = (Self.watchRetryAttempts[pid] ?? 0) + 1
                Self.watchRetryAttempts[pid] = nextAttempt
                if let nextDelay = Self.watchRetryDelay(attempt: nextAttempt) {
                    log("watch: process \(pid) did not answer, retrying observer in \(nextDelay) s")
                    self.watchChromeWithRetry(pid, attempt: nextAttempt)
                } else {
                    log("watch: process \(pid) did not answer after retries, pausing observer retries")
                }
            }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
        watchers[pid] = o
        watchMissed.remove(pid)
        watchMissedBackoff.removeValue(forKey: pid)
    }
    /// The observers of processes that quit (Chrome, or a web app after its last window closed): no dead source
    /// stays. Their tiles left closeWatched as they went (window numbers are unique across processes).
    func unwatch(keep pids: Set<pid_t>) {
        watchMissed.formIntersection(pids)  // one that quit made every 2 s look a full one for the rest of the run
        watchMissedBackoff = watchMissedBackoff.filter { pids.contains($0.key) && kill($0.key, 0) == 0 }
        for (p, o) in watchers where !pids.contains(p) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
            watchers[p] = nil
            Self.watchRetryGen[p] = nil
            Self.watchRetryAttempts[p] = nil
            Self.pendingTearOffInspecting[p] = nil
            Self.pidQueueLock.lock()
            Self.pidAXQueues[p] = nil
            Self.axCleanCheckedPIDs.remove(p)
            Self.pidQueueLock.unlock()
            let goneIDs = tiles.values.filter { $0.pid == p }.map(\.id)
            closeWatched.subtract(goneIDs)
            Self.watchedAXWindows.subtract(goneIDs)
            log("watch: process \(p) quit, its observer removed")
        }
        // Also prune dead retry state and idle per-PID AX queues for processes that never had an active AXObserver.
        for p in Array(Self.watchRetryAttempts.keys) where !pids.contains(p) && kill(p, 0) != 0 {
            Self.watchRetryAttempts[p] = nil
            Self.watchRetryGen[p] = nil
        }
        for p in Array(Self.watchRetryGen.keys) where !pids.contains(p) && kill(p, 0) != 0 {
            Self.watchRetryGen[p] = nil
        }
        Self.pidQueueLock.lock()
        for p in Array(Self.pidAXQueues.keys) where !pids.contains(p) && kill(p, 0) != 0 {
            Self.pidAXQueues[p] = nil
        }
        Self.axCleanCheckedPIDs = Self.axCleanCheckedPIDs.filter { pids.contains($0) || kill($0, 0) == 0 }
        Self.pidQueueLock.unlock()
    }
    /// Chrome says the instant a window is destroyed; the 2 s list was late. Tracked in `watchedAXWindows` so
    /// `AXObserverAddNotification` runs at most once per tile ID instead of repeating on every refresh.
    func watchClose(_ t: Tile) {
        guard let pid = t.pid, let o = watchers[pid], let e = t.ax,
            !Self.watchedAXWindows.contains(t.id), closeWatched.insert(t.id).inserted
        else { return }
        Self.watchedAXWindows.insert(t.id)
        let id = t.id
        let me = Unmanaged.passUnretained(self).toOpaque()
        // Each ask is a round trip to Chrome: at launch, with Chrome busy moving its windows, they held the
        // main thread for 787 to 931 ms.
        axQueue.async { [weak self] in
            let res = AXObserverAddNotification(o, e, kAXUIElementDestroyedNotification as CFString, me)
            let transientFailure = [.cannotComplete, .apiDisabled, .invalidUIElement].contains(res)
            for n in [
                kAXTitleChangedNotification, kAXResizedNotification, kAXMovedNotification,
                kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
            ] { AXObserverAddNotification(o, e, n as CFString, me) }
            if transientFailure {
                DispatchQueue.main.async { [weak self] in
                    self?.closeWatched.remove(id)
                    Self.watchedAXWindows.remove(id)
                }
            }
        }
    }
    /// A page asked for full screen (YouTube's f): Chrome resizes the window into a Space of its own. The tile
    /// holds its picture at once and the window is asked back out on this first word; the hold ends 0.4 s after
    /// it is back (reached). Every question to Chrome here waits on axQueue: on the main thread the window
    /// number alone was a round trip to a busy Chrome, with gaps of 113 to 373 ms.
    func chromeResized(_ e: AXUIElement) {
        // The seam of a split moves: each size is this app's own. Asked five things for each of hundreds, a browser had
        // less time to draw, and a half that grew by 80 points looked like full screen and held its picture for a second.
        guard !SeamRun.moving else { return }
        axQueue.async { [weak self] in
            guard let self, let id = axWindowID(e) else { return }
            // Use `axFull` so an AX timeout (`nil`) is never stored as `false` in `axFullScreenCache`.
            let isFull = axFull(e)
            let f = axFrame(e)
            if let isFull {
                DispatchQueue.main.async { [weak self] in self?.axFullScreenCache[id] = isFull }
            }
            // Chrome sized the window itself (a double-click on its tab strip zooms it, Window > Zoom).
            guard isFull == true else {
                // Freeze immediately on sudden full-screen enter/exit size jumps before AXFullScreen flips so SCStream
                // never overwrites the tile with stretched 2-slot or Space-transition frames.
                DispatchQueue.main.async { [weak self] in
                    guard let self, !Tile.quitting, let t = self.tiles[id] else { return }
                    if self.page?.id == id {
                        let expected = self.pageWideCrop != nil ? self.stageBounds.each.first : self.stageRect(t)
                        if self.pageCover?.closing != false, let f, let stage = expected,
                            abs(f.width - stage.width) > 40 || abs(f.height - stage.height) > 40
                        {
                            if self.pageCover == nil, self.focus === t { self.closeFilm(t) }
                            t.hold(1.5)
                        }
                        self.pageCheck(t)
                    } else if self.page == nil, let f, self.keepsPage(t), t.want == nil, t.sizing == nil,
                        t.room == nil, !self.isResizeInFlight(id), !self.held(t),
                        f.width > t.size.width + 80 || f.height > t.size.height + 80
                    {
                        t.hold(1.0)
                        // Re-check AXFullScreen quickly: if Chrome entered full screen, pageStart takes over cleanly
                        // using the frozen pre-transition frame; otherwise release the hold so normal Window > Zoom
                        // completes at 150 ms via settled -> chromeSized.
                        axQueue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                            guard let self, !Tile.quitting else { return }
                            let nowFull = axBool(e, "AXFullScreen")
                            DispatchQueue.main.async { [weak self] in
                                guard let self, !Tile.quitting else { return }
                                self.axFullScreenCache[id] = nowFull
                                guard self.page == nil, let t = self.tiles[id] else { return }
                                if nowFull, self.keepsPage(t) {
                                    self.pageStart(t)
                                } else if !nowFull, !self.picturesKept {
                                    t.hold(0)
                                }
                            }
                        }
                    }
                }
                guard let f else { return }
                return self.settled(e, id, f.size)
            }
            // the hold before the ask: the menu look must not grow the picture for full screen's notice
            // (run.log 86 s)
            DispatchQueue.main.async { [weak self] in
                guard let self, !Tile.quitting else { return }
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
        axQueue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !Tile.quitting, !axBool(e, "AXFullScreen"), axFrame(e)?.size == size else { return }
            if CGEventSource.buttonState(.combinedSessionState, button: .left) { return self.settled(e, id, size) }
            DispatchQueue.main.async { [weak self] in self?.chromeSized(id, size) }
        }
    }
    /// A window at its place got another size from Chrome (this app's own moves give it its tile's size, so
    /// their notices change nothing). The tile takes it at once (takeSize) and the window goes back at that
    /// size (a zoom fills the stage). Before, this waited for the 2 s list. Not on the way out: the size is
    /// then its own from before this app (letGo), and a canvas opened again kept it.
    func chromeSized(_ id: CGWindowID, _ size: CGSize) {
        // no places: macOS threw it onto your screen as the hidden display went
        guard !Tile.quitting, !places.isEmpty, let t = tiles[id], t.window != nil, t.staged, t.id != nativeTestID,
            !held(t), t.room == nil,
            page?.id != id, abs(size.width - t.size.width) > 2 || abs(size.height - t.size.height) > 2
        else { return }
        log("size: window \(id) sized by Chrome to \(Int(size.width))x\(Int(size.height))")
        if full?.id != id { takeSize(t, size) }  // in focus it goes back to the whole screen
        t.staged = false
        stageIt(t)
    }
    /// Chrome says the moment a title changes; it is read off the main thread and the strip takes it at once.
    func chromeRetitled(_ e: AXUIElement) {
        if outOfSight {
            lookDue = true
            return
        }
        axQueue.async { [weak self] in
            var pid: pid_t = 0
            AXUIElementGetPid(e, &pid)
            let bid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            guard let id = axWindowID(e), let s = axString(e, kAXTitleAttribute) else { return }
            let page = BrowserRegistry.shared.cleanTitle(s, bundleID: bid)
            DispatchQueue.main.async {
                guard let self, !Tile.quitting else { return }
                if let t = self.tiles[id], t.tabTitle != page {
                    t.tabTitle = page
                    if BrowserRegistry.shared.marksPrivateInTitle(for: bid) {
                        let priv = BrowserRegistry.shared.isPrivateWindow(title: s, bundleID: bid)
                        if priv != t.incognito { t.incognito = priv }
                    }
                    self.name(t)
                    if let played = t.playedOn, titlesMatch(played, page) {
                        t.playedOn = self.pageName(t)
                    }
                    self.invalidateStaleMediaForTitleChange(t, newPage: page)
                    if t.media == .quiet, soundSaid(title: s, tabs: []) != nil {
                        self.lookMedia(force: true)  // a new mark: never lost to the look of 0.5 s ago
                    } else if t.media != .quiet || self.mediaOn && t.isWeb,
                        // A title that scrolls
                        CACurrentMediaTime() - self.mediaAt > 0.5
                    {
                        self.lookMedia()
                    }
                }
            }  // another song, or a web app that begins beside a page that plays
        }
    }
    /// A Chrome window was destroyed (Cmd-W, close button, last-tab close, or tab merge-back): its tile keeps
    /// its last picture and leaves immediately, releasing any live pointer/direct presenter without stranding.
    /// Unknown elements (popups, tooltips, bubbles) resolve `axWindowID` off the main thread and never trigger
    /// wasted `pollFast`/`refresh()` passes when they were not a tracked tile or PiP.
    func chromeClosedWindow(_ e: AXUIElement) {
        // Check local references first with zero cross-process AX IPC on the main thread.
        if let t = tiles.values.first(where: { $0.ax.map { CFEqual($0, e) } == true }) {
            handleKnownClosedWindow(id: t.id, element: e)
            return
        }
        if let p = pip, p.ax.map({ CFEqual($0, e) }) == true {
            handleKnownClosedWindow(id: p.id, element: e)
            return
        }
        if let tearID = Self.pendingTearOffs.first(where: { CFEqual($0.value.ax, e) })?.key {
            dropPendingTearOffState(id: tearID)
            return
        }
        // Read `_AXUIElementGetWindow` synchronously before element teardown so destroyed tracked windows
        // clean up immediately instead of failing with kAXErrorInvalidUIElement on axQueue (unknown popups
        // miss all tracked tables and return immediately with zero refresh churn).
        guard let id = axWindowID(e) else { return }
        if tiles[id] != nil || pip?.id == id || movedOut[id] != nil || comingBack[id] != nil {
            handleKnownClosedWindow(id: id, element: e)
        } else if Self.pendingTearOffs[id] != nil || Self.tearOffSpots[id] != nil
            || Self.autoStagingIDs[id] != nil || Self.excludedPopups[id] != nil
        {
            dropPendingTearOffState(id: id)
        }
    }

    private func dropPendingTearOffState(id: CGWindowID) {
        Self.pendingTearOffs.removeValue(forKey: id)
        Self.tearOffSpots.removeValue(forKey: id)
        Self.autoStagingIDs.removeValue(forKey: id)
        Self.excludedPopups.removeValue(forKey: id)
        if let ph = loaders.first(where: { $0.expect == id }) {
            loaders.removeAll { $0 === ph }
            dropLayers(ph)
        }
    }

    private func handleKnownClosedWindow(id: CGWindowID, element e: AXUIElement) {
        let wasExcludedPopup = Self.excludedPopups[id] != nil
        Self.pendingTearOffs.removeValue(forKey: id)
        Self.tearOffSpots.removeValue(forKey: id)
        Self.autoStagingIDs.removeValue(forKey: id)
        Self.excludedPopups.removeValue(forKey: id)
        if wasExcludedPopup {
            focusSuppressor.markOAuthPopupClosed()
        }
        var tracked = movedOut[id] != nil || comingBack[id] != nil || knownPipAX[id] != nil || pipsOut[id] != nil
        knownPipAX[id] = nil
        pipsOut[id] = nil
        miniClosed.remove(id)
        if let p = pip, p.ax.map({ CFEqual($0, e) }) == true || p.id == id {
            let savedSourceID = pipSourceID
            let savedPid = p.pid
            tracked = true
            if let pid = p.pid, let o = watchers[pid], let ax = p.ax {
                axQueue.async {
                    AXObserverRemoveNotification(o, ax, kAXUIElementDestroyedNotification as CFString)
                }
            }
            leavePip()
            p.stop()
            miniClosed.remove(p.id)
            pip = nil
            pipAt = nil
            pipStageFrame = nil
            clearPipSource()
            mediaState.pipProbeGen &+= 1
            settled = false
            wake()
            log("pip: window \(p.id) closed, browser said so")
            onPipDestroyed(sourceID: savedSourceID, pid: savedPid)
        }
        if let t = tiles[id] {
            tracked = true
            if !t.closing {
                focusSuppressor.markTileClose(duration: 0.35)
                t.setLidded(true)
                closeLook(t)
                log("closed: window \(id), Chrome said so")
            }
        }
        guard tracked else { return }
        lookDue = true
        pollFast = max(pollFast, CACurrentMediaTime() + 3)
        refresh()
    }
    private static func isQuittingAX() -> Bool {
        Tile.lock.lock()
        defer { Tile.lock.unlock() }
        return Tile.quitting
    }

    @discardableResult
    static func applyMoveSync(
        _ e: AXUIElement, to r: CGRect, sizeMatches: Bool, sizeFirst: Bool = false
    ) -> Bool {
        // Re-check before each ~65 ms AX call so a quit mid-move cannot race takeHome().
        guard !isQuittingAX() else { return false }
        if sizeFirst && !sizeMatches {
            _ = axSet(e, size: r.size)
            guard !isQuittingAX() else { return false }
            let moved = axSet(e, at: r.origin)
            return moved && !isQuittingAX()
        }
        var moved = axSet(e, at: r.origin)
        if !sizeMatches {
            guard !isQuittingAX() else { return false }
            _ = axSet(e, size: r.size)
            // again: the size change can push it off its spot
            guard !isQuittingAX() else { return false }
            moved = axSet(e, at: r.origin)
        }
        return moved && !isQuittingAX()
    }

    /// Puts a real window at `r`. Chrome does the move on its own main thread and the order waits for it, so
    /// the order is given off this app's main thread on the target browser's per-PID serial queue.
    func move(
        _ e: AXUIElement, to r: CGRect, sizeMatches: Bool = false, sizeFirst: Bool = false,
        then: @escaping () -> Void
    ) {
        var pid: pid_t = 0
        AXUIElementGetPid(e, &pid)
        Self.pidAXQueue(for: pid).async {
            guard Self.applyMoveSync(e, to: r, sizeMatches: sizeMatches, sizeFirst: sizeFirst) else { return }
            DispatchQueue.main.async(execute: then)
        }
    }

    /// Samples the user's current pointer position in canvas world coordinates during a tab tear-off drag
    /// (mapping from the hidden stage back to canvas view coordinates while `inside` is held).
    private func currentTearOffWorldPoint(sourceTileID: CGWindowID?) -> CGPoint? {
        if let t = inside, tiles[t.id] === t, let r = place(t) {
            let at = drawnPointer(t, r)
            return cam.toWorld(at)
        }
        if let p = CGEvent(source: nil)?.location, !stageBounds.contains(p) {
            let vp = viewPoint(p)
            if bounds.contains(vp) { return cam.toWorld(vp) }
        }
        if inside == nil, window?.isOnActiveSpace == true {
            let vp = viewPoint(seenAt)
            if bounds.contains(vp) { return cam.toWorld(vp) }
        }
        if let sid = sourceTileID, let src = tiles[sid] {
            return src.layer.position
        }
        return nil
    }

    /// Computes where a torn-off tab tile should spawn: at the canvas drop point if dragged onto canvas, or
    /// cleanly in the user's drag direction / visible side beside the source tile instead of dumping off-screen.
    private func tearOffDropSpot(pending: PendingTearOff) -> CGPoint {
        let s = CanvasView.workSize
        if inside == nil, window?.isOnActiveSpace == true {
            let vp = viewPoint(seenAt)
            if bounds.contains(vp) {
                return cam.toWorld(vp)
            }
        }
        let endPt = currentTearOffWorldPoint(sourceTileID: pending.sourceTileID) ?? pending.lastWorldPoint
        if let sid = pending.sourceTileID, let src = tiles[sid] {
            let srcFrame = src.layer.frame
            if let endPt, !srcFrame.insetBy(dx: -24, dy: -24).contains(endPt) {
                return endPt
            }
            let gap: CGFloat = 48
            let stepX = (srcFrame.width + s.width) / 2 + gap
            let stepY = (srcFrame.height + s.height) / 2 + gap
            let rightSpot = CGPoint(x: srcFrame.midX + stepX, y: srcFrame.midY)
            let leftSpot = CGPoint(x: srcFrame.midX - stepX, y: srcFrame.midY)
            if let startPt = pending.startWorldPoint, let endPt {
                let dx = endPt.x - startPt.x
                let dy = endPt.y - startPt.y
                if hypot(dx, dy) > 28 {
                    if abs(dx) >= abs(dy) {
                        return dx < 0 ? leftSpot : rightSpot
                    } else {
                        return CGPoint(x: srcFrame.midX, y: srcFrame.midY + (dy < 0 ? -stepY : stepY))
                    }
                }
            }
            // No clear drag direction: prefer the side of the source tile that has more room in the current view.
            let viewWorldRect = viewWorld
            let rightRoom = viewWorldRect.maxX - srcFrame.maxX
            let leftRoom = srcFrame.minX - viewWorldRect.minX
            return leftRoom > rightRoom + 80 ? leftSpot : rightSpot
        }
        return endPt ?? besideFocus()
    }

    /// Polls at 25 ms while the user drags a detached browser tab so Chromium/WebKit/Gecko `TabDragController`
    /// stays coherent mid-drag (allowing merge-back) while tracking the drag vector for accurate drop placement.
    private func watchTearOffDrop(id: CGWindowID) {
        guard !Tile.quitting, var pending = Self.pendingTearOffs[id], !pending.settling else { return }
        if let pt = currentTearOffWorldPoint(sourceTileID: pending.sourceTileID) {
            if pending.startWorldPoint == nil { pending.startWorldPoint = pt }
            pending.lastWorldPoint = pt
            Self.pendingTearOffs[id] = pending
        }
        let held =
            (NSEvent.pressedMouseButtons & 1 != 0)
            || CGEventSource.buttonState(.combinedSessionState, button: .left)
        if held, CACurrentMediaTime() - pending.startedAt < 15 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                self?.watchTearOffDrop(id: id)
            }
            return
        }
        pending.settling = true
        Self.pendingTearOffs[id] = pending
        let dropSpot = tearOffDropSpot(pending: pending)
        let stageNow = stageBounds
        settleTearOffWindow(id: id, pending: pending, dropSpot: dropSpot, stageNow: stageNow, attempt: 0)
    }

    static let tearOffMaxAttempts = 16

    enum TearOffSettlement: Equatable {
        case mergedBack
        case retry
        case adopt(title: String)
        case adoptFloatingPip
        case deferToRefresh(reason: String)
        case rescueToScreen(reason: String)
        case leaveOnScreen(reason: String, excluded: Bool)
    }

    /// True unless WindowServer currently reports a non-zero layer for `id`, guarding against stale
    /// `SCShareableContent` snapshots where a window was promoted from layer 0 to a floating layer.
    static func isLiveNormalWindowLayer(_ id: CGWindowID, liveLayerLookup: (CGWindowID) -> Int?) -> Bool {
        guard let layer = liveLayerLookup(id) else { return true }
        return layer == 0
    }

    /// Keeps a pending tear-off alive across `refresh()` while settling or within a 2 s grace window so a
    /// brief `SCShareableContent` omission mid-drag cannot wipe tracking and trigger duplicate tracking or races.
    static func shouldKeepPendingTearOff(
        inWindowList: Bool, settling: Bool, startedAt: Double, refreshStart: Double, now: Double
    ) -> Bool {
        inWindowList || settling || startedAt >= refreshStart || (now - startedAt) < 2.0
    }

    /// Resolves the best available window title during tear-off settlement, falling back to WindowServer's
    /// `kCGWindowName` when `kAXTitleAttribute` is empty or lacks the browser title suffix.
    static func resolvedTearOffTitle(axTitle: String?, cgTitle: String?, bundleID: String?) -> String {
        let ax = (axTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cg = (cgTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !ax.isEmpty {
            if isBrowserWindow(ax, bundleID: bundleID) || cg.isEmpty { return ax }
            if isBrowserWindow(cg, bundleID: bundleID) { return cg }
            return ax
        }
        return cg
    }

    /// Pure classifier for anchored browser toolbar popovers/dropdowns (Profile Switcher, Extensions dropdown,
    /// extension popups, Bookmarks/Downloads/Site Info bubbles, tab hover cards). Matches `AXUnknown` non-modal
    /// layer-0 windows that are either excluded popups or compact empty-title bubbles, while keeping titled
    /// standard-sized detached tab windows (`1200x800`) and `AXStandardWindow` OAuth popups on their existing paths.
    static func isAnchoredBrowserBubble(
        subrole: String?, isModal: Bool, isFullScreen: Bool, layer: Int,
        frame: CGRect, title: String?, documentURL: String?, isWebApp: Bool
    ) -> Bool {
        guard subrole == kAXUnknownSubrole as String, !isModal, !isFullScreen, layer == 0, !isPipTitle(title)
        else { return false }
        let trimmed = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let emptyTitle = trimmed.isEmpty
        let excluded = isExcludedPopupWindow(
            title: emptyTitle ? nil : trimmed, documentURL: documentURL, size: frame.size, isWebApp: isWebApp)
        return excluded || (emptyTitle && frame.size.width < 920 && frame.size.height < 820)
    }

    /// Pure settlement classifier for a detached browser tab window after mouse-up.
    /// Ensures every detached window is either merged back, retried while settling, adopted to the stage,
    /// deferred to `refresh()` when its title is still pending, or rescued off the hidden display to the real screen.
    static func classifyTearOffSettlement(
        windowAlive: Bool, role: String?, subrole: String?, isModal: Bool, isFullScreen: Bool,
        layer: Int, frame: CGRect, axTitle: String?, cgTitle: String?, documentURL: String?,
        bundleID: String?, isWebApp: Bool, onHiddenStage: Bool, attempt: Int,
        maxAttempts: Int = tearOffMaxAttempts
    ) -> TearOffSettlement {
        guard windowAlive else { return .mergedBack }
        let title = resolvedTearOffTitle(axTitle: axTitle, cgTitle: cgTitle, bundleID: bundleID)
        let emptyTitle = title.isEmpty
        let evalTitle: String? = emptyTitle ? nil : title
        let excluded = isExcludedPopupWindow(
            title: evalTitle, documentURL: documentURL, size: frame.size, isWebApp: isWebApp)
        let reason =
            "role=\(role ?? "nil") subrole=\(subrole ?? "nil") layer=\(layer) size=\(Int(frame.width))x\(Int(frame.height)) emptyTitle=\(emptyTitle) excluded=\(excluded)"
        if onHiddenStage,
            Self.isAnchoredBrowserBubble(
                subrole: subrole, isModal: isModal, isFullScreen: isFullScreen, layer: layer,
                frame: frame, title: evalTitle, documentURL: documentURL, isWebApp: isWebApp)
        {
            return .leaveOnScreen(reason: reason, excluded: true)
        }
        let tinyFrame = frame.size.width < 300 || frame.size.height < 200
        let nonStandardSubrole =
            subrole != kAXStandardWindowSubrole as String && (subrole?.isEmpty != false || !excluded)
        let maybeWindow =
            !isModal && !isFullScreen && layer == 0 && (role == nil || role == kAXWindowRole as String)
        if maybeWindow, attempt < maxAttempts, emptyTitle || tinyFrame || nonStandardSubrole {
            return .retry
        }
        if shouldAutoAdoptNewBrowserWindow(
            role: role, subrole: subrole, isModal: isModal, isFullScreen: isFullScreen, layer: layer,
            size: frame.size, title: evalTitle, documentURL: documentURL, bundleID: bundleID, isWebApp: isWebApp)
        {
            return .adopt(title: title)
        }
        if Self.classifyDirectNewWindowFallback(
            liveLayer: layer, frame: frame, subrole: subrole, title: title) == .adoptFloatingPip
        {
            return .adoptFloatingPip
        }
        let isStandardCandidate =
            role == kAXWindowRole as String && subrole == kAXStandardWindowSubrole as String
            && !isModal && !isFullScreen && layer == 0 && !isPipTitle(title)
        if isStandardCandidate, !excluded {
            return .deferToRefresh(reason: reason)
        }
        if onHiddenStage, layer == 0, !isFullScreen, !isPipTitle(title) {
            // Browser tab hover preview cards and compact bubbles (e.g. 270x100, 448x144) are AXUnknown windows;
            // leaving them on stage keeps the user inside the tile instead of kicking them out onto the desktop.
            if excluded && subrole == kAXUnknownSubrole as String
                && (tinyFrame || (frame.size.width < 600 && frame.size.height < 200))
            {
                return .leaveOnScreen(reason: reason, excluded: true)
            }
            return .rescueToScreen(reason: reason)
        }
        return .leaveOnScreen(reason: reason, excluded: (excluded || layer != 0) && !isPipTitle(title))
    }

    /// Pure slot picker for newly detached or created windows: chooses the least crowded non-reserved slot while
    /// avoiding `preferredAvoid` (such as the source or active tile) whenever another unreserved slot exists.
    static func pickSlot(
        placeCount: Int, occupiedSlots: [Int], reservedSlots: Set<Int> = [], preferredAvoid: [Int] = []
    ) -> Int {
        guard placeCount > 0 else { return 0 }
        var counts = Array(repeating: 0, count: placeCount)
        for s in occupiedSlots {
            counts[((s % placeCount) + placeCount) % placeCount] += 1
        }
        let normReserved = Set(reservedSlots.map { (($0 % placeCount) + placeCount) % placeCount })
        let baseCandidates: [Int] =
            (!normReserved.isEmpty && normReserved.count < placeCount)
            ? (0..<placeCount).filter { !normReserved.contains($0) }
            : Array(0..<placeCount)
        let normAvoid = preferredAvoid.map { (($0 % placeCount) + placeCount) % placeCount }
        let avoidAll = Set(normAvoid)
        let withoutAll = baseCandidates.filter { !avoidAll.contains($0) }
        if let best = withoutAll.min(by: { counts[$0] < counts[$1] }) {
            return best
        }
        if let primary = normAvoid.first {
            let withoutPrimary = baseCandidates.filter { $0 != primary }
            if let best = withoutPrimary.min(by: { counts[$0] < counts[$1] }) {
                return best
            }
        }
        return baseCandidates.min(by: { counts[$0] < counts[$1] }) ?? 0
    }

    /// Chooses a staging slot that avoids covering `avoidTiles` (in priority order) and accounts for in-flight
    /// `autoStagingIDs` so torn-off or newly created windows do not collide on `place 0`.
    func freeSlot(avoiding avoidTiles: [Tile], not t: Tile? = nil) -> Int {
        guard !places.isEmpty else { return 0 }
        let count = places.count
        let reserved: Set<Int> =
            t.map { isPinnedLive($0) } == true
            ? []
            : Set(
                pinnedLive.compactMap { id -> Int? in
                    guard let pt = tiles[id], pt !== t else { return nil }
                    return pt.slot % count
                })
        var occupied = tiles.values.filter { $0 !== t }.map(\.slot)
        for (id, entry) in Self.autoStagingIDs where tiles[id] == nil && id != t?.id {
            occupied.append(entry.slot)
        }
        let avoidSlots = avoidTiles.filter { $0 !== t }.map(\.slot)
        return Self.pickSlot(
            placeCount: count, occupiedSlots: occupied, reservedSlots: reserved, preferredAvoid: avoidSlots)
    }

    private func settleTearOffWindow(
        id: CGWindowID, pending: PendingTearOff, dropSpot: CGPoint, stageNow: Area, attempt: Int
    ) {
        let delay: Double = attempt == 0 ? 0 : 0.025
        Self.pidAXQueue(for: pending.pid).asyncAfter(deadline: .now() + delay) { [weak self] in
            let releasePending = {
                DispatchQueue.main.async { Self.pendingTearOffs.removeValue(forKey: id) }
            }
            let liveInfo: [String: Any]? = {
                guard let liveID = axWindowID(pending.ax), liveID == id else { return nil }
                return (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
            }()
            let layer: Int
            let role: String?
            let subrole: String?
            let full: Bool
            let modal: Bool
            let axTitle: String?
            let cgTitle: String?
            let docURL: String?
            let frame: CGRect
            if let info = liveInfo {
                layer = (info[kCGWindowLayer as String] as? Int) ?? 0
                cgTitle = info[kCGWindowName as String] as? String
                let vals = axValues(
                    pending.ax,
                    [
                        kAXRoleAttribute, kAXSubroleAttribute, "AXFullScreen", "AXModal", kAXTitleAttribute,
                        kAXDocumentAttribute, kAXPositionAttribute, kAXSizeAttribute,
                    ])
                role = vals[0] as? String
                subrole = vals[1] as? String
                full = (vals[2] as? Bool) == true
                modal = (vals[3] as? Bool) == true
                axTitle = vals[4] as? String
                docURL = vals[5] as? String
                let axF = axRect(vals[6], vals[7])
                let wsF = wsFrame(info)
                frame = (axF.map { $0.width > 0 && $0.height > 0 } == true ? axF : nil) ?? wsF ?? axF ?? .zero
            } else {
                layer = 0
                role = nil
                subrole = nil
                full = false
                modal = false
                axTitle = nil
                cgTitle = nil
                docURL = nil
                frame = .zero
            }
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let onHiddenStage = stageNow.contains(center)
            let decision = Self.classifyTearOffSettlement(
                windowAlive: liveInfo != nil, role: role, subrole: subrole, isModal: modal, isFullScreen: full,
                layer: layer, frame: frame, axTitle: axTitle, cgTitle: cgTitle, documentURL: docURL,
                bundleID: pending.bundleID, isWebApp: pending.isWebApp, onHiddenStage: onHiddenStage,
                attempt: attempt)
            switch decision {
            case .mergedBack:
                log("tear-off: detached window \(id) merged back into tab strip")
                releasePending()
            case .retry:
                guard let self else {
                    releasePending()
                    return
                }
                self.settleTearOffWindow(
                    id: id, pending: pending, dropSpot: dropSpot, stageNow: stageNow, attempt: attempt + 1)
            case .adopt(let resolvedTitle):
                let cleanTitle = BrowserRegistry.shared.cleanTitle(resolvedTitle, bundleID: pending.bundleID)
                recordDesktopHome(id: id, pid: pending.pid, frame: frame, minimized: false, stageBounds: stageNow)
                DispatchQueue.main.async {
                    guard Self.pendingTearOffs.removeValue(forKey: id) != nil else { return }
                    guard let self, !Tile.quitting, !self.places.isEmpty, self.tiles[id] == nil,
                        self.movedOut[id] == nil
                    else { return }
                    if self.window?.isOnActiveSpace == false {
                        self.dragLeft = 0
                        (NSApp.delegate as? AppDelegate)?.back()
                    }
                    let now = CACurrentMediaTime()
                    let settledSpot = freeSpot(near: dropSpot, among: self.occupied(), size: self.spotSize)
                    Self.tearOffSpots[id] = (settledSpot, now)
                    let avoidTiles = [
                        pending.sourceTileID.flatMap { self.tiles[$0] }, self.inside, self.focus,
                    ].compactMap { $0 }
                    let slot = self.freeSlot(avoiding: avoidTiles)
                    let dest = CGRect(origin: self.places[slot].origin, size: CanvasView.workSize)
                    Self.autoStagingIDs[id] = (slot: slot, dest: dest, at: now)
                    // Spawn an instant lightweight placeholder on mouse-up while `move()` + `refresh()` complete so
                    // there is zero 400-800 ms visual dead gap after dropping the tab.
                    if !self.loaders.contains(where: { $0.expect == id }) {
                        let label = cleanTitle.isEmpty ? Copy.Strip.newWindow(nil) : cleanTitle
                        let ph = self.placeholder(at: settledSpot, label, title: label)
                        ph.expect = id
                        self.whileWaiting(4, ph) { [weak self, weak ph] in
                            guard let self, let ph else { return }
                            self.loaders.removeAll { $0 === ph }
                            self.vanish(ph) { [weak self] in self?.dropLayers(ph) }
                        }
                    }
                    self.landing(at: dest.origin)
                    self.pollFast = max(self.pollFast, now + 2)
                    self.move(pending.ax, to: dest) { [weak self] in
                        guard let self, !Tile.quitting else { return }
                        log("tear-off: staged detached tab window \(id) directly to place \(slot)")
                        self.lookDue = true
                        self.refresh()
                    }
                }
            case .adoptFloatingPip:
                let liveTitle = Self.resolvedTearOffTitle(
                    axTitle: axTitle, cgTitle: cgTitle, bundleID: pending.bundleID)
                let isOnScreen = (liveInfo?[kCGWindowIsOnscreen as String] as? Bool) == true
                log(
                    "tear-off: window \(id) promoted to floating PiP (layer=\(layer) size=\(Int(frame.width))x\(Int(frame.height))), handing off to PiP"
                )
                DispatchQueue.main.async {
                    guard Self.pendingTearOffs[id] != nil else { return }
                    guard let self, !Tile.quitting else {
                        Self.pendingTearOffs.removeValue(forKey: id)
                        return
                    }
                    // Record knownPipAX BEFORE clearing pendingTearOffs so an overlapping refresh() can never adopt it.
                    self.knownPipAX[id] = (pending.ax, CACurrentMediaTime())
                    Self.pendingTearOffs.removeValue(forKey: id)
                    let inFullScreen = self.window?.styleMask.contains(.fullScreen) == true
                    let isVisible = self.window?.occlusionState.contains(.visible) == true
                    let placesNow = self.places
                    let busySlot = (self.inside ?? self.focus).flatMap {
                        placesNow.isEmpty ? nil : $0.slot % placesNow.count
                    }
                    Self.pidAXQueue(for: pending.pid).async { [weak self] in
                        self?.handleNewFloatingPip(
                            id: id, element: pending.ax, frame: frame, winTitle: liveTitle, isOnScreen: isOnScreen,
                            inFullScreen: inFullScreen, isVisible: isVisible, stageNow: stageNow,
                            placesNow: placesNow, busySlot: busySlot)
                    }
                }
            case .deferToRefresh(let reason):
                log("tear-off: declined direct adoption for window \(id) (\(reason)), deferring to refresh")
                DispatchQueue.main.async {
                    guard Self.pendingTearOffs.removeValue(forKey: id) != nil else { return }
                    guard let self, !Tile.quitting else { return }
                    let now = CACurrentMediaTime()
                    if !self.places.isEmpty, self.tiles[id] == nil, self.movedOut[id] == nil {
                        let settledSpot = freeSpot(near: dropSpot, among: self.occupied(), size: self.spotSize)
                        Self.tearOffSpots[id] = (settledSpot, now)
                    }
                    self.lookDue = true
                    self.pollFast = max(self.pollFast, now + 4)
                    self.refresh()
                }
            case .rescueToScreen(let reason):
                log("tear-off: declined window \(id) (\(reason)), rescuing from hidden display")
                DispatchQueue.main.async {
                    guard Self.pendingTearOffs.removeValue(forKey: id) != nil else { return }
                    Self.excludedPopups[id] = CACurrentMediaTime()
                    guard let self, !Tile.quitting, self.tiles[id] == nil, self.pip?.id != id,
                        self.pendingTaken != id, Self.autoStagingIDs[id] == nil
                    else { return }
                    let fromStage = stageNow.at(center) ?? self.stageBounds.at(center) ?? frame
                    let home = self.realScreenFrame(visible: true)
                    let dest = homeFrame(frame, from: fromStage, to: home)
                    self.leaveTile(why: "other window", yours: true)
                    let sizeMatches =
                        abs(dest.width - frame.width) <= 2 && abs(dest.height - frame.height) <= 2
                    self.move(pending.ax, to: dest, sizeMatches: sizeMatches) {
                        log(
                            "tear-off: rescued declined window \(id) (\(Int(frame.width))x\(Int(frame.height))) from hidden display to \(Int(dest.minX)),\(Int(dest.minY))"
                        )
                    }
                }
            case .leaveOnScreen(let reason, let excluded):
                log("tear-off: declined window \(id) (\(reason)), left on screen")
                DispatchQueue.main.async {
                    guard Self.pendingTearOffs.removeValue(forKey: id) != nil else { return }
                    if excluded { Self.excludedPopups[id] = CACurrentMediaTime() }
                }
            }
        }
    }

    enum DirectNewWindowFallback: Equatable {
        case adoptFloatingPip
        case excludePopup
    }

    /// Re-classifies a rejected new window using live WindowServer layer/title so a PiP born at layer 0 and
    /// promoted to layer 3 before settling is adopted instead of permanently dropped into `excludedPopups`.
    static func classifyDirectNewWindowFallback(
        liveLayer: Int, frame: CGRect, subrole: String?, title: String?
    ) -> DirectNewWindowFallback {
        isFloatingPipCandidate(
            layer: liveLayer, frame: frame, subrole: subrole, title: title, intersectsNormalWindow: false)
            ? .adoptFloatingPip : .excludePopup
    }

    /// Shared adoption/parking path for newly created or promoted floating PiPs (both Document PiP and native
    /// video PiP), preserving `knownPipAX`, clearing stale `miniClosed`/`excludedPopups`, and parking off-screen
    /// full-screen PiPs onto the hidden stage immediately.
    private func handleNewFloatingPip(
        id: CGWindowID, element e: AXUIElement, frame: CGRect, winTitle: String, isOnScreen: Bool,
        inFullScreen: Bool, isVisible: Bool, stageNow: Area, placesNow: [CGRect], busySlot: Int?
    ) {
        let offStage = !isPipOnStage(frame, stage: stageNow)
        let spot = pipSpot(frame.size, places: placesNow, busy: busySlot)
        var parked = false
        var registerOutSpot: CGPoint?
        if inFullScreen, isVisible, offStage, let spot {
            if !isPipTitle(winTitle) {
                _ = pipFirst(id)
                parked = axSet(e, at: spot)
                log(
                    "pip: caught new floating window \(id) off-stage, parked on hidden display to prevent Space switch"
                )
            } else if !isOnScreen {
                _ = pipFirst(id)
                parked = axSet(e, at: spot)
                log("pip: caught off-screen video PiP \(id), parked on hidden display for immediate canvas display")
            } else {
                registerOutSpot = spot
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, !Tile.quitting else { return }
            let now = CACurrentMediaTime()
            self.knownPipAX[id] = (e, now)
            self.miniClosed.remove(id)
            Self.excludedPopups.removeValue(forKey: id)
            if let outSpot = registerOutSpot {
                self.pipsOut[id] = (e, outSpot, now)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.pipsHome() }
            }
            if parked || inFullScreen || !offStage {
                self.lookDue = true
                self.pollFast = max(self.pollFast, CACurrentMediaTime() + 2)
                self.refresh()
            } else {
                self.lookDue = true
            }
        }
    }

    /// Non-blocking bounded retry (`<= 125 ms`) for newly created standard browser windows whose title, URL, or
    /// bounds settle a few frames after `kAXWindowCreatedNotification`, keeping serial `axQueue` unblocked.
    private func settleDirectNewWindow(
        id: CGWindowID, element e: AXUIElement, pid: pid_t, bundleID bid: String?, isWebApp isWeb: Bool,
        stageNow: Area, placesNow: [CGRect], busySlot: Int?, inFullScreen: Bool, isVisible: Bool,
        role: String?, subrole: String?, isModal: Bool, isFull: Bool, layer: Int,
        title initialTitle: String?, docURL initialDocURL: String?, frame initialFrame: CGRect, attempt: Int
    ) {
        let evaluate = { [weak self] (title: String?, docURL: String?, frame: CGRect) in
            // Re-read live WindowServer layer, frame, and visibility before auto-adoption so Document PiPs promoted
            // from layer 0 -> 3 while settling route to PiP adoption instead of normal canvas tile adoption.
            let liveInfo = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
            let curLayer = (liveInfo?[kCGWindowLayer as String] as? Int) ?? layer
            let curOnScreen = (liveInfo?[kCGWindowIsOnscreen as String] as? Bool) == true
            let liveTitle =
                (title?.isEmpty == false ? title : liveInfo?[kCGWindowName as String] as? String) ?? ""
            let curFrame = liveInfo.flatMap(wsFrame) ?? frame
            let evalTitle = liveTitle.isEmpty ? title : liveTitle
            guard
                shouldAutoAdoptNewBrowserWindow(
                    role: role, subrole: subrole, isModal: isModal, isFullScreen: isFull, layer: curLayer,
                    size: curFrame.size, title: evalTitle, documentURL: docURL, bundleID: bid, isWebApp: isWeb)
            else {
                if Self.classifyDirectNewWindowFallback(
                    liveLayer: curLayer, frame: curFrame, subrole: subrole, title: liveTitle) == .adoptFloatingPip
                {
                    self?.handleNewFloatingPip(
                        id: id, element: e, frame: curFrame, winTitle: liveTitle, isOnScreen: curOnScreen,
                        inFullScreen: inFullScreen, isVisible: isVisible, stageNow: stageNow,
                        placesNow: placesNow, busySlot: busySlot)
                    return
                }
                let isExcludedPopup = isExcludedPopupWindow(
                    title: evalTitle, documentURL: docURL, size: curFrame.size, isWebApp: isWeb)
                let isPendingStandardTitle =
                    !isExcludedPopup && liveTitle.isEmpty && role == kAXWindowRole as String
                    && subrole == kAXStandardWindowSubrole as String && !isModal && !isFull && curLayer == 0
                DispatchQueue.main.async {
                    if isPendingStandardTitle {
                        guard let self, !Tile.quitting else { return }
                        let now = CACurrentMediaTime()
                        log(
                            "new: window \(id) (\(Int(curFrame.width))x\(Int(curFrame.height))) title still empty after retries, deferring to refresh"
                        )
                        self.lookDue = true
                        self.pollFast = max(self.pollFast, now + 4)
                        self.refresh()
                        return
                    }
                    Self.excludedPopups[id] = CACurrentMediaTime()
                    guard let self, !Tile.quitting else { return }
                    if isExcludedPopup, stageNow.contains(CGPoint(x: curFrame.midX, y: curFrame.midY)),
                        self.tiles[id] == nil, self.pip?.id != id, self.pendingTaken != id,
                        Self.pendingTearOffs[id] == nil, Self.autoStagingIDs[id] == nil
                    {
                        let fromStage = stageNow.at(CGPoint(x: curFrame.midX, y: curFrame.midY)) ?? curFrame
                        let home = self.realScreenFrame(visible: true)
                        let dest = homeFrame(curFrame, from: fromStage, to: home)
                        self.leaveTile(why: "other window", yours: true)
                        let sizeMatches =
                            abs(dest.width - curFrame.width) <= 2 && abs(dest.height - curFrame.height) <= 2
                        self.move(e, to: dest, sizeMatches: sizeMatches) {
                            log(
                                "new: rescued excluded popup window \(id) (\(Int(curFrame.width))x\(Int(curFrame.height))) from hidden display to \(Int(dest.minX)),\(Int(dest.minY))"
                            )
                        }
                        return
                    }
                    log(
                        "new: left popup/dialog window \(id) (\(Int(curFrame.width))x\(Int(curFrame.height))) on your screen"
                    )
                }
                return
            }
            recordDesktopHome(id: id, pid: pid, frame: curFrame, minimized: false, stageBounds: stageNow)
            DispatchQueue.main.async {
                guard let self, !Tile.quitting, !self.places.isEmpty, self.tiles[id] == nil,
                    self.movedOut[id] == nil, self.pendingTaken != id,
                    Self.pendingTearOffs[id] == nil, Self.autoStagingIDs[id] == nil
                else { return }
                let slot = self.freeSlot(avoiding: [self.inside, self.focus].compactMap { $0 })
                let dest = CGRect(origin: self.places[slot].origin, size: CanvasView.workSize)
                Self.autoStagingIDs[id] = (slot: slot, dest: dest, at: CACurrentMediaTime())
                self.landing(at: dest.origin)
                self.move(e, to: dest) { [weak self] in
                    guard let self, !Tile.quitting else { return }
                    log("new: intercepted window \(id) directly to hidden display place \(slot)")
                    self.lookDue = true
                    self.refresh()
                }
            }
        }
        let settledEnough = !(initialTitle ?? "").isEmpty && initialFrame.width >= 520 && initialFrame.height >= 420
        if settledEnough || attempt >= 5 {
            evaluate(initialTitle, initialDocURL, initialFrame)
            return
        }
        Self.pidAXQueue(for: pid).asyncAfter(deadline: .now() + 0.025) { [weak self] in
            guard let self, !Tile.quitting, axWindowID(e) == id else { return }
            let retry = axValues(
                e, [kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXDocumentAttribute])
            let nextTitle = (retry[0] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? initialTitle
            let nextFrame = axRect(retry[1], retry[2]) ?? initialFrame
            let nextDocURL = (retry[3] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? initialDocURL
            self.settleDirectNewWindow(
                id: id, element: e, pid: pid, bundleID: bid, isWebApp: isWeb, stageNow: stageNow,
                placesNow: placesNow, busySlot: busySlot, inFullScreen: inFullScreen, isVisible: isVisible,
                role: role, subrole: subrole, isModal: isModal, isFull: isFull, layer: layer,
                title: nextTitle, docURL: nextDocURL, frame: nextFrame, attempt: attempt + 1)
        }
    }

    /// Non-blocking retry on `axQueue` for explicitly requested windows whose title settles shortly after creation.
    private func settleAskedNewWindow(_ e: AXUIElement, id: CGWindowID, byTitle: Bool, attempt: Int) {
        let title = axString(e, kAXTitleAttribute)
        if byTitle, title?.isEmpty != false, attempt < 10 {
            axQueue.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let self, !Tile.quitting, axWindowID(e) == id else { return }
                self.settleAskedNewWindow(e, id: id, byTitle: byTitle, attempt: attempt + 1)
            }
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, !Tile.quitting, self.pendingSpot != nil, self.pendingTaken == nil,
                !self.places.isEmpty, id > self.pendingAfter, self.tiles[id] == nil
            else { return }
            if self.pendingProfiles < 0, attempt < 10 {
                axQueue.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                    guard let self, !Tile.quitting, axWindowID(e) == id else { return }
                    self.settleAskedNewWindow(e, id: id, byTitle: true, attempt: attempt + 1)
                }
                return
            }
            guard
                isAskedWindow(
                    title, profile: self.pendingProfile, incognito: self.pendingIncognito,
                    profiles: self.pendingProfiles,
                    bundleID: self.lastAsk?.browserID ?? chromeID)
            else {
                return log(
                    "new: window \(id)\(hooks ? " \"\(title ?? "")\"" : "") is not the asked one yet (profile \(self.pendingProfile == nil ? "any" : "asked"), incognito \(self.pendingIncognito)), left where it is"
                )
            }
            self.pendingTaken = id
            let asked = self.pollFast - 20
            let slot = self.freeSlot(avoiding: [self.inside, self.focus].compactMap { $0 })
            let dest = CGRect(origin: self.places[slot].origin, size: CanvasView.workSize)
            Self.autoStagingIDs[id] = (slot: slot, dest: dest, at: CACurrentMediaTime())
            self.landing(at: dest.origin)
            self.move(e, to: dest) { [weak self] in
                guard let self, !Tile.quitting else { return }
                log(
                    "new: window \(id) sent to the hidden display \(String(format: "%.0f", (CACurrentMediaTime() - asked) * 1000)) ms after the ask"
                )
                self.lookDue = true
                self.refresh()
            }
        }
    }

    func chromeMadeWindow(_ e: AXUIElement) {
        var pid: pid_t = 0  // local, no question to the app
        guard AXUIElementGetPid(e, &pid) == .success, !Tile.quitting else { return }

        // Case A: Explicit new window requested from Chukki (`openWindow` / `pendingSpot != nil`).
        if pendingSpot != nil, pendingTaken == nil, pid == pendingPid, !places.isEmpty {
            lookDue = true
            pollFast = max(pollFast, CACurrentMediaTime() + 1.5)
            let byTitle = pendingProfiles < 0 || pendingProfiles > 1
            Self.pidAXQueue(for: pid).async { [weak self] in
                guard let self, let id = axWindowID(e), axString(e, kAXSubroleAttribute) == "AXStandardWindow",
                    !axBool(e, "AXFullScreen")
                else { return }
                self.settleAskedNewWindow(e, id: id, byTitle: byTitle, attempt: 0)
            }
            return
        }

        // Cases B, C, D: Unsolicited browser window created (`pendingSpot == nil` or another browser PID):
        // floating Document PiP, tab tear-off, or direct-in-Chukki Cmd-N / target=_blank / external link.
        guard !places.isEmpty else {
            lookDue = true
            return
        }
        let app = NSRunningApplication(processIdentifier: pid)
        guard isChromiumApp(app) else { return }
        let bid = app?.bundleIdentifier
        let isWeb = isWebApp(bid, exe: app?.executableURL?.lastPathComponent)
        let inFullScreen = window?.styleMask.contains(.fullScreen) == true
        let isVisible = window?.occlusionState.contains(.visible) == true
        let stageNow = stageBounds
        let placesNow = places
        let activeTile = inside ?? focus
        let busySlot = activeTile.map { $0.slot % placesNow.count }
        let leftDown =
            (NSEvent.pressedMouseButtons & 1 != 0)
            || CGEventSource.buttonState(.combinedSessionState, button: .left)
        let dragAgo = dragLeft > 0 ? CACurrentMediaTime() - dragLeft : -1.0
        let maybeTearOff = isLikelyTabTearOff(
            createdPID: pid, activeTilePID: activeTile?.pid, leftMouseDown: leftDown, dragLeftAgo: dragAgo)
        let sourceTileID = activeTile?.id
        let startWorldPoint = maybeTearOff ? currentTearOffWorldPoint(sourceTileID: sourceTileID) : nil

        // Track mid-drag tear-off inspection synchronously BEFORE hopping off main so `refresh()` cannot
        // prematurely adopt the transient window while `axQueue` inspects it.
        if maybeTearOff {
            Self.pendingTearOffInspecting[pid, default: 0] += 1
        } else {
            lookDue = true
            pollFast = max(pollFast, CACurrentMediaTime() + 1.5)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.lookDue = true }
        }

        Self.pidAXQueue(for: pid).async { [weak self] in
            let finishInspect = {
                guard maybeTearOff else { return }
                DispatchQueue.main.async {
                    let rem = (Self.pendingTearOffInspecting[pid] ?? 1) - 1
                    Self.pendingTearOffInspecting[pid] = rem > 0 ? rem : nil
                }
            }
            guard let id = axWindowID(e) else {
                finishInspect()
                return
            }
            let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
            let layer = (info?[kCGWindowLayer as String] as? Int) ?? 0
            let vals = axValues(
                e,
                [
                    kAXRoleAttribute, kAXSubroleAttribute, "AXFullScreen", "AXModal", kAXTitleAttribute,
                    kAXDocumentAttribute, kAXPositionAttribute, kAXSizeAttribute,
                ])
            let role = vals[0] as? String
            let subrole = vals[1] as? String
            let isFull = (vals[2] as? Bool) == true
            let isModal = (vals[3] as? Bool) == true
            let title = vals[4] as? String
            let docURL = vals[5] as? String
            let wsRect = info.flatMap(wsFrame)
            let frame = axRect(vals[6], vals[7]) ?? wsRect ?? .zero

            // Case B: Floating PiP (both Document PiP and native video PiP) -> cache AX, clear miniClosed, and
            // park off-stage/off-screen PiPs onto the hidden stage immediately while in full screen.
            let winTitle = (title?.isEmpty == false ? title : info?[kCGWindowName as String] as? String) ?? ""
            let isOnScreen = info?[kCGWindowIsOnscreen as String] as? Bool == true
            if isFloatingPipFrame(frame), isFloatingPipLayer(layer, title: winTitle) || isPipTitle(winTitle),
                isFloatingPipSubrole(subrole) || isPipTitle(winTitle)
            {
                let overlapsNormal: Bool =
                    (subrole == kAXStandardWindowSubrole as String || isPipTitle(winTitle))
                    ? false
                    : ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [])
                        .contains {
                            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid
                                && ($0[kCGWindowLayer as String] as? Int) == 0
                                && ($0[kCGWindowNumber as String] as? CGWindowID) != id
                                && wsFrame($0)?.intersects(frame) == true
                        }
                if !overlapsNormal {
                    self?.handleNewFloatingPip(
                        id: id, element: e, frame: frame, winTitle: winTitle, isOnScreen: isOnScreen,
                        inFullScreen: inFullScreen, isVisible: isVisible, stageNow: stageNow,
                        placesNow: placesNow, busySlot: busySlot)
                    finishInspect()
                    return
                }
            }

            // Anchored browser toolbar popovers/dropdowns (Profile Switcher, Extensions dropdown, extension popups,
            // Bookmarks/Downloads/Site Info bubbles, tab hover cards) are AXUnknown layer-0 windows anchored to the
            // tile; leave them on stage and capture them in-place instead of tracking them as tab tear-offs.
            if Self.isAnchoredBrowserBubble(
                subrole: subrole, isModal: isModal, isFullScreen: isFull, layer: layer,
                frame: frame, title: winTitle, documentURL: docURL, isWebApp: isWeb)
            {
                finishInspect()
                DispatchQueue.main.async {
                    Self.excludedPopups[id] = CACurrentMediaTime()
                    guard let self, self.inside != nil else { return }
                    self.lookSoon = max(self.lookSoon, CACurrentMediaTime() + 0.6)
                    self.wakeLookTimer(urgent: true)
                    self.lookMenus()
                }
                return
            }

            // Case C: Tab tear-off detected while dragging out of an active tile — keep drag coherent until mouse-up.
            if maybeTearOff, layer == 0, role == kAXWindowRole as String, !isModal, !isFull {
                DispatchQueue.main.async {
                    let rem = (Self.pendingTearOffInspecting[pid] ?? 1) - 1
                    Self.pendingTearOffInspecting[pid] = rem > 0 ? rem : nil
                    guard let self, !Tile.quitting, self.tiles[id] == nil, self.movedOut[id] == nil,
                        Self.pendingTearOffs[id] == nil, Self.autoStagingIDs[id] == nil
                    else { return }
                    Self.pendingTearOffs[id] = PendingTearOff(
                        sourceTileID: sourceTileID, pid: pid, ax: e, startedAt: CACurrentMediaTime(),
                        bundleID: bid, isWebApp: isWeb, startWorldPoint: startWorldPoint,
                        lastWorldPoint: startWorldPoint)
                    log("tear-off: tracking detached tab window \(id) until drop")
                    self.watchTearOffDrop(id: id)
                }
                return
            }

            finishInspect()
            // Case D: Direct-in-Chukki new standard browser window (Cmd-N, Cmd-Shift-N, target=_blank, external link).
            guard role == kAXWindowRole as String, subrole == kAXStandardWindowSubrole as String,
                !isModal, !isFull, layer == 0
            else { return }
            self?.settleDirectNewWindow(
                id: id, element: e, pid: pid, bundleID: bid, isWebApp: isWeb, stageNow: stageNow,
                placesNow: placesNow, busySlot: busySlot, inFullScreen: inFullScreen, isVisible: isVisible,
                role: role, subrole: subrole, isModal: isModal, isFull: isFull, layer: layer,
                title: title, docURL: docURL, frame: frame, attempt: 0)
        }
    }

    func besideFocus() -> CGPoint {  // a free spot right of the tile you work in
        let s = CanvasView.workSize
        return (focus ?? tiles.values.max { $0.used < $1.used }).map {
            CGPoint(x: $0.layer.frame.midX + s.width + 120, y: $0.layer.frame.midY)
        } ?? cam.toWorld(CGPoint(x: bounds.midX, y: bounds.midY))
    }

}
