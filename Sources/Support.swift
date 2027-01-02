// Support: the test-hook switch, run.log, the slow-frame log, memory.
import AppKit

/// The test hooks (shot, settings and film requests) are on only with a test flag. Without a flag a request file
/// was read once a second in every run, so any process could get pictures of your pages through this app's Screen
/// Recording grant, or set a login item.
#if HOOKS
    /// In-memory UserDefaults for `--selfcheck` and offscreen tests so test runs never touch `cfprefsd` or leave
    /// orphaned `.plist` files in `~/Library/Preferences/`.
    final class MemoryDefaults: UserDefaults {
        private let lock = NSLock()
        private var store: [String: Any] = [:]
        private var reg: [String: Any] = [:]
        init() { super.init(suiteName: nil)! }
        override func register(defaults registrationDictionary: [String: Any]) {
            lock.lock()
            defer { lock.unlock() }
            for (k, v) in registrationDictionary { reg[k] = v }
        }
        override func object(forKey defaultName: String) -> Any? {
            lock.lock()
            defer { lock.unlock() }
            return store[defaultName] ?? reg[defaultName]
        }
        override func set(_ value: Any?, forKey defaultName: String) {
            lock.lock()
            defer { lock.unlock() }
            if let value { store[defaultName] = value } else { store.removeValue(forKey: defaultName) }
        }
        override func removeObject(forKey defaultName: String) {
            lock.lock()
            defer { lock.unlock() }
            store.removeValue(forKey: defaultName)
        }
        override func dictionaryRepresentation() -> [String: Any] {
            lock.lock()
            defer { lock.unlock() }
            return reg.merging(store) { _, new in new }
        }
        override func removePersistentDomain(forName domainName: String) {
            lock.lock()
            defer { lock.unlock() }
            store.removeAll()
        }
        override func synchronize() -> Bool { true }
    }

    func hooksOn(_ a: [String]) -> Bool {
        return a.contains { ["--hooks", "--e2e", "--sweep"].contains($0) }
    }
    let hooks = hooksOn(CommandLine.arguments)

    func perfEngineSelfCheck() {
        // 1. Live 120 Hz streams never downshift to 4 Hz (avoids replayd reconfiguration stalls).
        assert(
            !Tile.mayThrottleIdle(
                fast: true, quiet: stageHz * 2 + 1, stageHz: stageHz, inputIdle: 2.0, media: .quiet,
                pointerActive: true)
                && !Tile.mayThrottleIdle(
                    fast: true, quiet: stageHz * 2 + 1, stageHz: stageHz, inputIdle: 30.0, media: .quiet,
                    pointerActive: true)
                && !Tile.mayThrottleIdle(
                    fast: true, quiet: stageHz * 2 + 1, stageHz: stageHz, inputIdle: 2.0, media: .quiet,
                    pointerActive: false),
            "live 120 Hz streams never downshift to 4 Hz")

        // 2. Zero-allocation 64-band full-point-density digest detects single-pixel & 1-pt caret changes without blind spots.
        if let surf = IOSurface(properties: [
            .width: 64, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]) {
            surf.lock(options: [], seed: nil)
            memset(surf.baseAddress, 0x22, surf.allocationSize)
            surf.unlock(options: [], seed: nil)
            let tile = Tile(id: 88_888, window: nil, size: CGSize(width: 64, height: 128), origin: .zero)
            assert(tile.testDigestChange(surf) == 0, "first frame initializes 64-band digest")
            assert(tile.testDigestChange(surf) == nil, "identical frame produces nil (zero commits)")
            assert(tile.testDigestChange(surf, phase: 27, rest: true) == nil, "rest probe agrees on identical frame")
            surf.lock(options: [], seed: nil)
            surf.baseAddress.storeBytes(of: 0xFF, toByteOffset: 64 * surf.bytesPerRow + 12, as: UInt8.self)
            surf.unlock(options: [], seed: nil)
            assert(tile.testDigestChange(surf) != nil, "single-byte row change is detected immediately")
            assert(tile.testDigestChange(surf) == nil, "subsequent identical frame settles immediately")
        }
        if let oddSurf = IOSurface(properties: [
            .width: 65, .height: 128, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]) {
            oddSurf.lock(options: [], seed: nil)
            memset(oddSurf.baseAddress, 0x11, oddSurf.allocationSize)
            oddSurf.unlock(options: [], seed: nil)
            let tile = Tile(id: 88_887, window: nil, size: CGSize(width: 65, height: 128), origin: .zero)
            assert(tile.testDigestChange(oddSurf) == 0, "odd-width surface initializes digest without alignment trap")
            assert(tile.testDigestChange(oddSurf) == nil, "odd-width identical frame returns nil")
            oddSurf.lock(options: [], seed: nil)
            oddSurf.baseAddress.storeBytes(of: 0xAA, toByteOffset: 64 * oddSurf.bytesPerRow + 64 * 4, as: UInt8.self)
            oddSurf.unlock(options: [], seed: nil)
            assert(tile.testDigestChange(oddSurf) != nil, "odd-width tail pixel change is detected")
        }
        // Sizes.swift: a window 1704 wide, shrunk to three quarters as a waiting one is.
        if let wide = IOSurface(properties: [
            .width: 3408, .height: 64, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]) {
            wide.lock(options: [], seed: nil)
            memset(wide.baseAddress, 0, wide.allocationSize)
            for y in 0..<64 {
                for x in 1700..<1708 {
                    wide.baseAddress.storeBytes(
                        of: UInt32.max, toByteOffset: y * wide.bytesPerRow + x * 4, as: UInt32.self)
                }
            }
            wide.unlock(options: [], seed: nil)
            let small = snapshotSurface(wide, maxDim: 2556)
            let bytes = small?.dataProvider?.data as Data?
            let line = { (y: Int) in (0..<2556).first { (bytes?[(y * 2556 + $0) * 4] ?? 0) > 128 } }
            assert(
                small?.width == 2556 && small?.bytesPerRow == 2556 * 4 && line(0) != nil && line(0) == line(47),
                "a shrunk picture's rows hold its pixels and no spare bytes, and a line down it stays straight")
        }
        // Full-Retina 3456x2234 Slack caret (2x12 px) zero-blind-spot regression check + scan-time budget.
        if let retina = IOSurface(properties: [
            .width: 3456, .height: 2234, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]) {
            retina.lock(options: [], seed: nil)
            memset(retina.baseAddress, 0x20, retina.allocationSize)
            retina.unlock(options: [], seed: nil)
            let tile = Tile(id: 88_886, window: nil, size: CGSize(width: 1728, height: 1117), origin: .zero)
            assert(tile.testDigestChange(retina) == 0, "retina surface initializes digest")
            let bpr = retina.bytesPerRow
            for w in 0..<2 {
                retina.lock(options: [], seed: nil)
                retina.baseAddress.storeBytes(of: UInt8(0x80 + w), toByteOffset: 40 * bpr + 40 * 4, as: UInt8.self)
                retina.unlock(options: [], seed: nil)
                _ = tile.testDigestChange(retina, phase: w * 27, rest: w == 1)
            }
            retina.lock(options: [], seed: nil)
            memset(retina.baseAddress, 0x20, retina.allocationSize)
            retina.unlock(options: [], seed: nil)
            _ = tile.testDigestChange(retina)
            var samplesMs: [Double] = []
            samplesMs.reserveCapacity(64)
            var detected = 0
            for k in 0..<64 {
                // Adversarial mid-gap coordinates (including 13, 17 that missed the old 35x54 px sparse grid).
                let x = (k == 0 ? 13 : (13 + k * 53) % (3456 - 4)) & ~1
                let y = (k == 0 ? 17 : (17 + k * 34) % (2234 - 14))
                retina.lock(options: [], seed: nil)
                for dy in 0..<12 {
                    let row = retina.baseAddress.advanced(by: (y + dy) * bpr)
                    row.storeBytes(of: 0xFF, toByteOffset: x * 4, as: UInt8.self)
                    row.storeBytes(of: 0xFF, toByteOffset: (x + 1) * 4, as: UInt8.self)
                }
                retina.unlock(options: [], seed: nil)
                let t0 = CACurrentMediaTime()
                let changed = tile.testDigestChange(retina, phase: k * 27, rest: (k & 1) == 1) != nil
                samplesMs.append((CACurrentMediaTime() - t0) * 1000.0)
                if changed {
                    detected += 1
                }
            }
            let sortedMs = samplesMs.sorted()
            let medianMs = sortedMs[sortedMs.count / 2]
            let avgMs = samplesMs.reduce(0, +) / Double(samplesMs.count)
            assert(detected == 64, "retina 2x12 px caret detection must be 64/64 (got \(detected))")
            assert(
                medianMs < 5.0,
                String(format: "retina full-point digest median %.2f ms (avg %.2f ms) exceeded 5 ms", medianMs, avgMs))
            print(
                String(
                    format: "perf: retina 3456x2234 digest 64/64 caught, median %.2f ms (avg %.2f ms)",
                    medianMs, avgMs))
        }
        // A stream of pictures: what is shown must end as what the page shows, whatever is left unread.
        if let page = IOSurface(properties: [
            .width: 1704, .height: 2082, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]) {
            let paint = { (y: Int, rows: Int, v: Int32) in
                page.lock(options: [], seed: nil)
                memset(page.baseAddress + y * page.bytesPerRow, v, rows * page.bytesPerRow)
                page.unlock(options: [], seed: nil)
            }
            paint(0, 2082, 0x20)
            let tile = Tile(id: 88_885, window: nil, size: CGSize(width: 852, height: 1041), origin: .zero)
            _ = tile.testLook(page)
            // still for 40 pictures, then a line 1 point high at each place of a band: seen within 3 pictures
            for k in 0..<36 {
                for _ in 0..<40 { _ = tile.testLook(page) }
                assert(tile.testLook(page) == nil, "a page that stands still is not shown again")
                paint(900 + k * 2, 2, 0x60)
                let shown = (0..<9).filter { _ in tile.testLook(page) != nil }
                assert(
                    shown.count == 1 && shown[0] <= 3, "a line 1 point high shows once, within 3 pictures (\(shown))")
                for _ in 0..<40 { _ = tile.testLook(page) }
                paint(900 + k * 2, 16, Int32(0x61 + k))
                assert(tile.testLook(page) != nil, "8 points show at once")
            }
            // a moving page: every picture shown, also of a thin line; at its end the last one too, and it settles
            // within 16
            paint(300, 4, 0x7F)
            for _ in 0..<4 { _ = tile.testLook(page) }
            for k in 0..<100 {
                paint(300, 4, Int32(k))
                assert(tile.testLook(page) != nil, "each picture of a moving page is shown")
            }
            var extra = 0
            while tile.testLook(page) != nil, extra < 99 { extra += 1 }
            assert(extra <= 16, "a page that stopped is quiet within 16 pictures (\(extra))")
            // a 30 Hz video at a 120 Hz stage: each new picture at once, each repeat not
            for k in 0..<60 {
                paint(300, 400, Int32(0x80 + k))
                assert(tile.testLook(page) != nil, "a new picture of a video shows at once")
                for _ in 0..<3 { assert(tile.testLook(page) == nil, "its repeats are not shown") }
            }
            // a 60 or 30 Hz video that starts out of a scroll, at each phase: its repeats are found again
            for repeats in [2, 4] {
                for phase in 0..<7 {
                    for k in 0..<(12 + phase) {
                        paint(300, 400, Int32(k + 1))
                        _ = tile.testLook(page)
                    }
                    var shown = 0
                    for k in 0..<120 {
                        if k % repeats == 0 { paint(300, 400, Int32(100 + k)) }
                        if tile.testLook(page) != nil {
                            shown += 1
                        } else {
                            assert(k % repeats != 0, "a new one shows")
                        }
                    }
                    assert(shown <= 120 / repeats + 28, "repeats of a video are not drawn again (\(shown))")
                }
            }
            // alone, after a pause: read in full
            for _ in 0..<40 { _ = tile.testLook(page) }
            paint(902, 2, 0x11)
            assert(tile.testLook(page, flowing: false) != nil, "a picture on its own is read in full")
        }
        // Browser AX isolation: a Chromium PWA must never match its host browser or trigger quiet-window AX probes.
        let reg = BrowserRegistry.shared
        assert(
            reg.marksAudioInTitle(for: "com.google.Chrome")
                && reg.marksAudioInTitle(for: "com.brave.Browser")
                && reg.marksAudioInTitle(for: "com.microsoft.edgemac")
                && !reg.marksAudioInTitle(for: "company.thebrowser.dia")
                && !reg.marksAudioInTitle(for: "com.apple.Safari")
                && !reg.marksAudioInTitle(for: "org.mozilla.firefox"),
            "marksAudioInTitle isolates Chromium title markers from Safari/Firefox/Dia")
        assert(
            !reg.matchesAudioOutput(
                tileBundleID: "com.google.Chrome",
                outputBundles: ["com.google.Chrome.app.lodlkdfmihgonocnmddehnfgiljnadcf"])
                && !reg.matchesAudioOutput(
                    tileBundleID: "com.google.Chrome.app.lodlkdfmihgonocnmddehnfgiljnadcf",
                    outputBundles: ["com.google.Chrome"])
                && reg.matchesAudioOutput(
                    tileBundleID: "com.google.Chrome",
                    outputBundles: ["com.google.Chrome.helper"])
                && reg.matchesAudioOutput(
                    tileBundleID: "com.apple.Safari",
                    outputBundles: ["com.apple.WebKit.GPU"]),
            "matchesAudioOutput isolates Chromium PWAs from host browser while keeping engine helpers matched")
        // Hot-path latency: steady-state cached checkState stays well below 2 ms (no main-thread TCC/LS XPC).
        assert(
            shouldUseCachedAppState(shownState: .ok, isFirstRunModal: false, forced: false, warm: true)
                && !shouldUseCachedAppState(shownState: .firstRun, isFirstRunModal: false, forced: false, warm: true)
                && !shouldUseCachedAppState(shownState: .ok, isFirstRunModal: true, forced: false, warm: true),
            "shouldUseCachedAppState bypasses sync TCC only after permissions and install are confirmed")
        let cv = CanvasView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
        seedAppStateCacheForTest(screen: true, access: true, installed: true)
        cv.shownState = .ok
        cv.checkState()
        // the quickest of five: one alone also counts the moments a busy build machine gave to something else
        let csMs = (0..<5).map { _ in
            let cs0 = CACurrentMediaTime()
            cv.checkState()
            return (CACurrentMediaTime() - cs0) * 1000.0
        }.min()!
        seedAppStateCacheForTest(screen: false, access: false, installed: false)
        assert(csMs < 2.0, String(format: "steady-state checkState %.2f ms exceeded 2 ms", csMs))
        print(String(format: "perf: steady-state checkState %.3f ms", csMs))

        // 3. Crisp LOD steps >= 20% and immediate .shared compaction bounds.
        assert(
            LOD.pickCrisp(zoom: 0.20, visible: 1).res >= 0.5
                && LOD.pickCrisp(zoom: 0.35, visible: 1).res >= 0.5
                && LOD.pickCrisp(zoom: 0.50, visible: 1).res >= 0.75
                && LOD.pickCrisp(zoom: 0.68, visible: 1).res == 1.0,
            "LOD.pickCrisp delivers 0.5x-1.0x Retina crispness from 20% scale up")
        assert(
            saverRes(waiting: 1, wanted: 0.125, compact: true) == 0.25
                && saverRes(waiting: 1, wanted: 1.0, compact: true) == 0.5,
            "compact saverRes immediately bounds waiting=1 tiles to 0.25..0.5x")

        // 4. Atomic .bak fallback recovery for SceneStore and SavedLayoutSnapshot on corrupt primary JSON.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("chukki-perf-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let scURL = tmp.appendingPathComponent("scenes.json")
        let store1 = SceneStore(url: scURL)
        store1.upsert(
            CanvasScene(
                id: "s1", name: "Focus", icon: "sparkles", updatedAt: 1,
                camera: SavedCamera(scale: 1, offsetX: 0, offsetY: 0), tiles: []))
        assert(FileManager.default.fileExists(atPath: store1.backupURL.path), "SceneStore writes .bak backup")
        try? Data("{corrupt".utf8).write(to: scURL, options: .atomic)
        let store2 = SceneStore(url: scURL)
        assert(
            store2.scenes.count == 1 && store2.scenes[0].name == "Focus",
            "SceneStore recovers from .bak on corrupt primary")
        assert(
            (try? JSONDecoder().decode([CanvasScene].self, from: Data(contentsOf: scURL)))?.count == 1,
            "SceneStore heals corrupt primary file from .bak")

        let layURL = tmp.appendingPathComponent("layout.json")
        let snap = SavedLayoutSnapshot(
            places: ["101": [10, 20, 30, 1, 1200, 800]], titles: ["101": "Docs"], names: [:], colours: [:],
            stacks: [[101, 102]], view: [0.5, 10, 20], splits: [[101, 102, 0.5, 1200, 800, 900, 700, 1, 0.5]],
            concealed: ["101"])
        CanvasView.saveLayoutSnapshot(snap, to: layURL)
        try? Data("[broken".utf8).write(to: layURL, options: .atomic)
        let loaded = CanvasView.loadLayoutSnapshot(from: layURL)
        assert(loaded == snap, "SavedLayoutSnapshot recovers from .bak fallback on corrupt primary")
        let old = #"{"places":{},"titles":{},"names":{},"colours":{},"stacks":[[101,102]]}"#
        assert(
            (try? JSONDecoder().decode(SavedLayoutSnapshot.self, from: Data(old.utf8)))?.stacks == [[101, 102]],
            "a layout file from before splits still reads")

        // 5. Log line coalescing ((xN)) and 2 MB cap constant.
        var coal = LogCoalescer()
        var emitted: [String] = []
        for (p, m) in [("1s ", "alpha"), ("1s ", "alpha"), ("2s ", "alpha"), ("3s ", "beta")] {
            emitted.append(contentsOf: coal.push(prefix: p, body: m))
        }
        if let tail = coal.flush() { emitted.append(tail) }
        assert(
            emitted == ["1s alpha\n", "2s alpha (x3)\n", "3s beta\n"] && maxLogBytes == 2_000_000,
            "LogCoalescer emits first line immediately, summarizes consecutive repeats as (xN), and caps at 2 MB")

        // 6. A still page is checked every 2nd picture only after 2 s without a key and without any other input,
        // and only while its pictures come one after the other.
        func rests(_ input: Double, _ key: Double, _ since: Double = 0.008) -> Bool {
            Tile.restsDeep(inputIdle: input, keyIdle: key, sinceLast: since, hz: 120)
        }
        assert(
            rests(3, 3) && !rests(1, 3) && !rests(3, 1) && !rests(2, 2) && !rests(3, 3, 0.1),
            "deep idle waits for 2 s without input and for a stream that runs, with the pointer in the window or not")

        // 7. The window on top is asked off the main thread: its answer counts only while the pointer is still
        // under the panel it was asked about.
        let shelf = [CGRect(x: 100, y: 100, width: 200, height: 50)]
        assert(
            CanvasView.sameSpot(shelf, CGPoint(x: 120, y: 120), CGPoint(x: 290, y: 140))
                && !CanvasView.sameSpot(shelf, CGPoint(x: 120, y: 120), CGPoint(x: 301, y: 140))
                && !CanvasView.sameSpot(shelf, CGPoint(x: 90, y: 120), CGPoint(x: 120, y: 120))
                && !CanvasView.sameSpot([], CGPoint(x: 120, y: 120), CGPoint(x: 120, y: 120)),
            "an answer about a spot under a panel is dropped once the pointer has left that panel")
    }
#else
    let hooks = false
#endif
/// Where run.log and every picture go. With a test flag: beside the app, where the scripts and E2E read them.
/// Without: ~/Library/Logs/Chukki, mode 0700, so no other account can read them or plant a link there (beside an
/// app in /Applications every admin account can write).
let outDir: URL = {
    if hooks { return Bundle.main.bundleURL.deletingLastPathComponent() }
    let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Chukki")
    let fm = FileManager.default
    try? fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // a folder made by an older build keeps its mode otherwise
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path)
    return d
}()
// Capped at 2 MB per file (4 MB max across run.log + run-prev.log); orphaned files > 7 days old in outDir are pruned.
private let maxLogBytes: UInt64 = 2_000_000
private let staleLogAgeSeconds: TimeInterval = 7 * 86_400

private func capPrevLogSize(_ url: URL) {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
        let size = (attrs[.size] as? NSNumber)?.uint64Value, size > maxLogBytes,
        let h = try? FileHandle(forReadingFrom: url)
    else { return }
    defer { try? h.close() }
    do {
        // Read only the trailing window instead of mapping an unbounded log file into RAM.
        try h.seek(toOffset: size - maxLogBytes)
        guard let tail = try h.readToEnd() else { return }
        let tmp = url.appendingPathExtension("tmp")
        try? FileManager.default.removeItem(at: tmp)
        guard
            FileManager.default.createFile(
                atPath: tmp.path, contents: tail, attributes: [.posixPermissions: 0o600])
        else { return }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    } catch {
        // Full disk or I/O error: drop oversized backup so total disk footprint stays bounded.
        try? FileManager.default.removeItem(at: url)
    }
}

private func pruneStaleLogs(in dir: URL) {
    guard !hooks else { return }
    let fm = FileManager.default
    let keep: Set<String> = ["run.log", "run-prev.log"]
    let cutoff = Date().addingTimeInterval(-staleLogAgeSeconds)
    guard
        let items = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles])
    else { return }
    for item in items where !keep.contains(item.lastPathComponent) {
        guard let vals = try? item.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
            vals.isRegularFile == true,
            let mod = vals.contentModificationDate, mod < cutoff
        else { continue }
        try? fm.removeItem(at: item)
    }
}

// the last run's log stays as run-prev.log: a restart (or a crash dialog's Reopen) no longer wipes what happened
// before it
let logURL: URL = {
    // --selfcheck and --sweep log to their own file so builds never rotate the running app's log.
    let kind = ["selfcheck", "sweep"].first { CommandLine.arguments.contains("--" + $0) }
    let fm = FileManager.default
    let u = outDir.appendingPathComponent((kind ?? "run") + ".log")
    let prev = outDir.appendingPathComponent("run-prev.log")
    if kind == nil {
        try? fm.removeItem(at: prev)
        try? fm.moveItem(at: u, to: prev)
        capPrevLogSize(prev)
        logQueue.async { pruneStaleLogs(in: outDir) }
    } else {
        try? fm.removeItem(at: u)
    }
    return u
}()

/// Main-thread work over 4 ms is half a frame at 120 per second: the log names it, so a late frame has a cause.
func slow(_ what: String, _ t0: Double, cpu c0: UInt64 = 0) {
    let ms = (CACurrentMediaTime() - t0) * 1000
    guard ms > 4, logsAll || Perf.on else { return }
    // the rest of it was a wait for another process
    let used =
        c0 > 0
        ? String(format: ", %.1f of it on the CPU", Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - c0) / 1e6)
        : ""
    log(String(format: "slow: %@ %.1f ms on the main thread", what, ms) + used)
    if Perf.on { Perf.shared.row("slow", ["what": what, "ms": ms]) }
}
/// Questions and orders to Chrome that need no answer on the main thread. Chrome answers on its own main thread:
/// while it is busy (a window opens), a question waits there.
let axQueue = DispatchQueue(label: "chukki.ax", qos: .userInteractive)
/// Who gets the keyboard: the raise, the front, and "is it focused". On axQueue they waited behind every move and
/// size of a window that opens, up to 1 s each.
let focusQueue = DispatchQueue(label: "chukki.focus", qos: .userInteractive)
#if HOOKS
    /// Every pass of the main run loop longer than 6 ms, also outside the tick (a late frame with no slow: row
    /// had no name).
    func watchPasses() {
        var t0 = 0.0
        let o = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0
        ) { _, a in
            if a == .afterWaiting {
                t0 = CACurrentMediaTime()
            } else if t0 > 0 {
                let ms = (CACurrentMediaTime() - t0) * 1000
                t0 = 0
                if ms > 6 { log(String(format: "pass: %.1f ms on the main thread", ms)) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
    }
#endif
struct LogCoalescer {
    private(set) var lastBody: String?
    private(set) var lastPrefix = ""
    private(set) var count = 0

    var hasPendingRepeats: Bool { count > 1 }

    mutating func push(prefix: String, body: String) -> [String] {
        if lastBody == body {
            count += 1
            lastPrefix = prefix
            return []
        }
        var out: [String] = []
        if let flushed = flush() { out.append(flushed) }
        lastBody = body
        lastPrefix = prefix
        count = 1
        out.append("\(prefix)\(body)\n")
        return out
    }

    mutating func flush() -> String? {
        guard count > 1, let body = lastBody else { return nil }
        let line = "\(lastPrefix)\(body) (x\(count))\n"
        lastBody = nil
        lastPrefix = ""
        count = 0
        return line
    }
}

let logQueue = DispatchQueue(label: "chukki.log")  // file writes stay off the main thread: one cost a late frame
private var logHandle: FileHandle?
private var logBytes: UInt64 = 0
private var logCoalescer = LogCoalescer()
private var coalesceTimerArmed = false

private var logWriteBackoffUntil: TimeInterval = 0

private func writeRawLog(_ line: String) {
    let now = ProcessInfo.processInfo.systemUptime
    guard now >= logWriteBackoffUntil else { return }
    var data = Data(line.utf8)
    if UInt64(data.count) > maxLogBytes {
        data = data.prefix(Int(maxLogBytes) - 1)
        data.append(0x0A)
    }
    if let h = logHandle, logBytes + UInt64(data.count) <= maxLogBytes {
        do {
            try h.write(contentsOf: data)
            logBytes += UInt64(data.count)
            return
        } catch {
            // Broken pipe, deleted file, or full disk: close handle and retry cleanly after brief backoff.
            try? h.close()
            logHandle = nil
            logWriteBackoffUntil = now + 5.0
            return
        }
    }
    try? logHandle?.close()
    logHandle = nil
    if logBytes + UInt64(data.count) > maxLogBytes, logBytes > 0 {
        let prev = outDir.appendingPathComponent("run-prev.log")
        let fm = FileManager.default
        try? fm.removeItem(at: prev)
        do {
            try fm.moveItem(at: logURL, to: prev)
            capPrevLogSize(prev)
            logBytes = 0
        } catch {
            // If rotation fails, truncate or remove logURL so run.log never grows past maxLogBytes.
            if let th = try? FileHandle(forWritingTo: logURL) {
                try? th.truncate(atOffset: 0)
                try? th.close()
                logBytes = 0
            } else {
                try? fm.removeItem(at: logURL)
                logBytes = 0
            }
            let remainingSize =
                (try? fm.attributesOfItem(atPath: logURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
            if remainingSize >= maxLogBytes || remainingSize > 0 {
                logWriteBackoffUntil = now + 5.0
                return
            }
        }
    }
    if !FileManager.default.fileExists(atPath: logURL.path) {
        guard
            FileManager.default.createFile(
                atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else {
            logWriteBackoffUntil = now + 5.0
            return
        }
    }
    if let h = try? FileHandle(forWritingTo: logURL) {
        do {
            logBytes = try h.seekToEnd()
            try h.write(contentsOf: data)
            logBytes += UInt64(data.count)
            logHandle = h
        } catch {
            try? h.close()
            logWriteBackoffUntil = now + 5.0
        }
    } else {
        logWriteBackoffUntil = now + 5.0
    }
}

private func flushRepeatedLogOnQueue() {
    if let summary = logCoalescer.flush() {
        writeRawLog(summary)
    }
}

func flushLog() {
    logQueue.sync {
        flushRepeatedLogOnQueue()
    }
}

/// Test copies write every row. So does Debug Mode (Settings > General). Else only what a problem cannot be told without.
private let logsAll = hooks || CommandLine.arguments.contains { ["--selfcheck", "--sweep"].contains($0) }
func necessary(_ s: String) -> Bool {
    [
        "start:", "quit:", "lid:", "stage:", "Stage Manager:", "update:", "state:", "capture", "wake:", "full screen:",
        "diagnostics:", "debug:",
    ].contains { s.hasPrefix($0) } || s.contains("fail") || s.contains("error") || s.contains("refused")
        || s.contains("not found:")
}
func log(_ s: String) {
    let all = logsAll || Perf.on
    guard all || necessary(s) else { return }
    if Perf.on { Perf.shared.row("log", ["m": s]) }
    // Tests read times in ms (tests/screen.sh H1); a normal run keeps whole seconds.
    let prefix =
        hooks
        ? String(format: "%.3fs ", Date().timeIntervalSince(started))
        : "\(Int(Date().timeIntervalSince(started)))s "
    logQueue.async {
        let lines = logCoalescer.push(prefix: prefix, body: s)
        if lines.isEmpty {
            if !coalesceTimerArmed {
                coalesceTimerArmed = true
                logQueue.asyncAfter(deadline: .now() + (hooks ? 0.15 : 1.0)) {
                    coalesceTimerArmed = false
                    flushRepeatedLogOnQueue()
                }
            }
            return
        }
        for line in lines { writeRawLog(line) }
    }
}

/// The memory this app is charged for, as Activity Monitor shows it.
func footprintMB() -> Int {
    var info = task_vm_info_data_t()
    var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let ok = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n)
        }
    }
    return ok == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
}

/// The height of the menu-bar display, for flipping between AppKit and window-server points. NSScreen.screens[0]
/// traps when no display is up (a lid closing).
func mainTop() -> CGFloat { CGDisplayBounds(CGMainDisplayID()).height }
// AppKit's bottom-left screen rect to the top-left one of the window server
func flipY(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: mainTop() - r.maxY, width: r.width, height: r.height) }
// the sound looks: never in front of a jump's raise on axQueue
let mediaQueue = DispatchQueue(label: "media", qos: .utility)
