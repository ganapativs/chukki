// Debug Mode (Settings > General, off by default): what was slow, measured, so that nobody has to guess. While it is on,
// a file a day (more when one is full) in ~/Library/Logs/Chukki/perf gets one JSON object a line. scripts/perf.py reads
// them. Kept 3 days and 50 MB at most, outside the app, so an update keeps them; each file starts with the app's version,
// build, the macOS and the Mac. No page titles and no addresses: windows are numbers.
//
// run    the app, macOS, the Mac, its screens and the settings that matter        at each start, file and screen change
// sec    the canvas's frames, and each window's pictures with the time between them                       every second
// late   one late frame of the canvas: how long this app worked in it, how long its commit waited              each one
// move   a flight, pan, zoom or drag, frame by frame, here and on the glass                                    each one
// swipe  a swipe between desktops, frame by frame on the glass, and what the window server used for it         each one
// sys    CPU by core, GPU, memory, heat, power, the window server and the busiest apps                  every 2 seconds
// key    from a key press to its picture here, and to your screen; never which key                       each one
// slow, stall   main-thread work over 4 ms, by name; the main thread not answering for over 50 ms              each one
// log    every row of run.log, on the same clock
import AppKit
import Darwin
import IOKit
import Metal
import QuartzCore
import os

final class Perf {
    static let shared = Perf(dir: outDir.appendingPathComponent("perf", isDirectory: true))
    // read here and not from Settings: the first rows of a start come before the canvas
    private static let flag = OSAllocatedUnfairLock(
        initialState: !CommandLine.arguments.contains("--selfcheck") && UserDefaults.standard.bool(forKey: "debugMode"))
    /// Any thread. Off: every hook is this one question.
    static var on: Bool { flag.withLock { $0 } }
    static let days = 3.0, most: UInt64 = 50_000_000
    static let defaultFileMost: UInt64 = 10_000_000
    static var verbose: Bool { UserDefaults.standard.bool(forKey: "debugVerbose") }

    /// Keeps per-tile `gaps` float arrays only on seconds with late frames or when verbose Debug Mode is on.
    static func shouldKeepGaps(late: Int, verbose: Bool = Perf.verbose) -> Bool {
        late > 0 || verbose
    }

    static func trimQuietTileGaps(_ rows: [[String: Any]], late: Int, verbose: Bool = Perf.verbose) -> [[String: Any]] {
        guard !shouldKeepGaps(late: late, verbose: verbose) else { return rows }
        return rows.map { row in
            var copy = row
            copy.removeValue(forKey: "gaps")
            return copy
        }
    }

    let dir: URL
    private let queue = DispatchQueue(label: "chukki.perf", qos: .utility)
    private let fileMost: UInt64, keep: UInt64
    // the queue's
    private var file: FileHandle?, day = "", size: UInt64 = 0, waiting = Data(), flushDue = false, triedAt = -99.0
    private var screensWere = "", system = SystemLoad(), sampler: DispatchSourceTimer?, watchdog: DispatchSourceTimer?,
        askedAt = 0.0, samplerAway = false, samplerBattery = false
    // the main thread's
    private var running = false, away = false, screensDue = false, probeRetryPending = false, probe: GlassProbe?,
        observers: [(NotificationCenter, NSObjectProtocol)] = []
    var swipeFingerCount: Int32 = 0
    static func samplerInterval(away: Bool, onBattery: Bool) -> Double {
        away ? 12 : (onBattery ? 6 : 2)
    }
    static func watchdogInterval(onBattery: Bool) -> Double {
        onBattery ? 0.5 : 0.2
    }
    /// True when GlassProbe may wake for a Space swipe; skips 4-finger Mission Control swipes to avoid adding
    /// cross-process Metal fences during Mission Control Space drags.
    static func shouldWakeGlassProbe(changed: Bool, fingerCount: Int32) -> Bool {
        changed || fingerCount < 4
    }
    private var move: (kind: String, from: Double, to: Double, gaps: [Double], work: Double, commit: Double)?
    private var swipe: (from: Double, until: Double, changed: Bool, seen: Bool, server: Double?)?
    private(set) var late = 0
    var keysWere: UInt32 = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    var canvasSeen: () -> Bool = { false }
    var layerDue = false  // a new picture is in the frame that is committed now
    private let keyLock = NSLock()
    private var typing: (key: Double, window: CGWindowID, came: Double?)?  // under keyLock
    var keysWindow: () -> CGWindowID = { 0 }  // the tile that has the keyboard
    private var keyMonitor: Any?

    init(dir: URL, fileMost: UInt64 = Perf.defaultFileMost, keep: UInt64 = Perf.most) {
        self.dir = dir
        self.fileMost = fileMost
        self.keep = keep
    }

    // MARK: on and off (main thread)
    func sync(_ want: Bool) {
        Self.flag.withLock { $0 = want }
        Tile.lock.lock()
        Tile.recording = want
        Tile.lock.unlock()
        if !want { tidy() }
        guard want != running else { return }
        running = want
        guard want else {
            endMove()
            row("off", [:])
            observers.forEach { $0.0.removeObserver($0.1) }
            observers = []
            removeKeyMonitor()
            probe?.close()
            probe = nil
            return queue.async { [self] in
                sampler?.cancel()
                watchdog?.cancel()
                sampler = nil
                watchdog = nil
                close()
            }
        }
        fitProbe()
        if !away { installKeyMonitor() }
        let ws = NSWorkspace.shared.notificationCenter
        observers = [
            (
                ws,
                ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) {
                    [weak self] _ in self?.swiping(changed: true)
                }
            ),
            (
                .default,
                NotificationCenter.default.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
                ) { [weak self] _ in self?.screensChanged() }
            ),
        ]
        let startAway = away
        let startBattery = onBattery()
        queue.async { [self] in
            samplerAway = startAway
            samplerBattery = startBattery
            let sStep = Self.samplerInterval(away: startAway, onBattery: startBattery)
            let wStep = Self.watchdogInterval(onBattery: startBattery)
            let s = DispatchSource.makeTimerSource(queue: queue)
            if startAway {
                s.schedule(deadline: .now() + sStep, repeating: sStep, leeway: .seconds(1))
            } else {
                s.schedule(
                    deadline: .now() + 0.2, repeating: sStep,
                    leeway: .milliseconds(startBattery ? 500 : 100))
            }
            s.setEventHandler { [weak self] in
                guard let self else { return }
                let pluggedBattery = onBattery()
                if !self.samplerAway && pluggedBattery != self.samplerBattery {
                    self.samplerBattery = pluggedBattery
                    let nextS = Self.samplerInterval(away: false, onBattery: pluggedBattery)
                    let nextW = Self.watchdogInterval(onBattery: pluggedBattery)
                    self.sampler?.schedule(
                        deadline: .now() + nextS, repeating: nextS,
                        leeway: .milliseconds(pluggedBattery ? 500 : 100))
                    self.watchdog?.schedule(
                        deadline: .now() + nextW, repeating: nextW,
                        leeway: .milliseconds(pluggedBattery ? 50 : 25))
                }
                self.write("sys", self.system.sample(light: self.samplerAway), at: Date().timeIntervalSince1970)
            }
            s.activate()
            sampler = s
            let w = DispatchSource.makeTimerSource(queue: queue)
            if startAway {
                w.schedule(deadline: .distantFuture)
            } else {
                w.schedule(
                    deadline: .now() + 1, repeating: wStep,
                    leeway: .milliseconds(startBattery ? 50 : 25))
            }
            w.setEventHandler { [weak self] in self?.askMain() }
            w.activate()
            watchdog = w
        }
    }
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        // The time of a key and nothing else of it: macOS gives every other way to ask half a second late.
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, !e.isARepeat else { return }
            let w = self.keysWindow()
            if w != 0 { self.pressed(at: e.timestamp, in: w) }
        }
    }
    private func removeKeyMonitor() {
        keyMonitor.map(NSEvent.removeMonitor)
        keyMonitor = nil
    }
    /// Suspends high-frequency probes (watchdog, global key monitor) and switches the system sampler to a lightweight
    /// 12 s heartbeat (zero /bin/ps forks, zero full-PID scans) while Chukki is out of sight.
    func setOutOfSight(_ isAway: Bool) {
        guard away != isAway else { return }
        away = isAway
        guard running else { return }
        if isAway {
            removeKeyMonitor()
        } else {
            installKeyMonitor()
        }
        let nowBattery = onBattery()
        queue.async { [self] in
            samplerAway = isAway
            samplerBattery = nowBattery
            let sStep = Self.samplerInterval(away: isAway, onBattery: nowBattery)
            let wStep = Self.watchdogInterval(onBattery: nowBattery)
            if isAway {
                watchdog?.schedule(deadline: .distantFuture)
                askedAt = 0
                sampler?.schedule(deadline: .now() + sStep, repeating: sStep, leeway: .seconds(1))
            } else {
                watchdog?.schedule(
                    deadline: .now() + 0.5, repeating: wStep,
                    leeway: .milliseconds(nowBattery ? 50 : 25))
                sampler?.schedule(
                    deadline: .now() + 0.5, repeating: sStep,
                    leeway: .milliseconds(nowBattery ? 500 : 100))
            }
        }
    }
    /// macOS says so 120 times a second while an XDR screen fades its brightness: one look, a second after the first, when
    /// the change is over (macOS is slow in it, and a new window waits).
    private func screensChanged() {
        guard !screensDue else { return }
        screensDue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            screensDue = false
            fitProbe()
            queue.async { [self] in
                let a = Perf.about()
                // Canonical sorted JSON avoids Swift dictionary hash-order churn from emitting bogus `run` rows on XDR notices.
                if Perf.json(a["screens"] ?? []) != screensWere { write("run", a, at: Date().timeIntervalSince1970) }
            }
        }
    }
    enum FitProbeGate: Equatable { case ready, waitDisplayGate, deferRetry }
    /// Pure retry decision for `fitProbe()` so `DisplayGate.whenQuiet` is only called when `!displayQuiet`,
    /// preventing synchronous infinite recursion when DisplayGate is quiet while asleep or `lidAway`.
    static func fitProbeGate(displayQuiet: Bool, asleep: Bool, lidAway: Bool) -> FitProbeGate {
        if !displayQuiet { return .waitDisplayGate }
        if asleep || lidAway { return .deferRetry }
        return .ready
    }
    /// The dot is on the canvas's screen and counts by its rate: another screen gets another dot.
    private func fitProbe() {
        guard running else { return }
        let gate = Self.fitProbeGate(
            displayQuiet: DisplayGate.isQuiet(),
            asleep: Tile.isSystemAsleep?() ?? false,
            lidAway: Ears.isLidAway?() ?? false)
        switch gate {
        case .ready: break
        case .waitDisplayGate:
            guard !probeRetryPending else { return }
            probeRetryPending = true
            DisplayGate.whenQuiet { [weak self] in
                guard let self else { return }
                self.probeRetryPending = false
                self.fitProbe()
            }
            return
        case .deferRetry:
            guard !probeRetryPending else { return }
            probeRetryPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self else { return }
                self.probeRetryPending = false
                self.fitProbe()
            }
            return
        }
        guard let s = canvasScreen(), !isChukkiStage(s.displayID), probe?.fits(s) != true else { return }
        probe?.close()
        probe = GlassProbe(s)
    }
    /// What the glass said in that time. Nothing at all from a move of a tenth of a second: the dot fell silent (it did after
    /// a hidden display went and came), so the next one gets a new dot.
    private func glass(from a: Double, to b: Double) -> [String: Any] {
        guard let p = probe else { return [:] }
        let f = p.seen(from: a, to: b)
        if b - a > 0.1, (f["glass"] as? [Double])?.isEmpty == true, f["glassLost"] as? Int == 0, !screenLocked() {
            p.close()
            probe = nil
            fitProbe()
            row("log", ["m": "debug: the glass said nothing, a new dot"])
        }
        return f
    }
    /// Off, no new file is opened, and only that would remove old ones: so now, and when the last of them is 7 days old.
    func tidy() {
        queue.async { [self] in
            prune()
            queue.asyncAfter(wallDeadline: .now() + Perf.days * 86_400 + 60) { [weak self] in self?.prune() }
        }
    }
    /// Is the main thread there? One question at a time, 20 a second.
    private func askMain() {
        guard askedAt == 0 else { return }
        let t0 = CACurrentMediaTime()
        askedAt = t0
        DispatchQueue.main.async { [weak self] in
            let ms = (CACurrentMediaTime() - t0) * 1000
            if ms > 50 { self?.row("stall", ["ms": ms]) }
            self?.queue.async { self?.askedAt = 0 }
        }
    }

    // MARK: rows (any thread)
    func row(_ kind: String, _ fields: [String: Any]) {
        let t = Date().timeIntervalSince1970
        queue.async { self.write(kind, fields, at: t) }
    }
    /// What is slow to ask (an app's name is another process's answer) is asked on the queue.
    func row(_ kind: String, later fields: @escaping () -> [String: Any]) {
        let t = Date().timeIntervalSince1970
        queue.async { self.write(kind, fields(), at: t) }
    }
    private func write(_ kind: String, _ fields: [String: Any], at t: Double) {
        if kind == "run" { screensWere = Perf.json(fields["screens"] ?? []) }
        let line = Perf.line(kind, fields, at: t)
        let today = Perf.dayName(Date(timeIntervalSince1970: t))
        if file == nil || today != day || size + UInt64(waiting.count + line.count) > fileMost {
            // no file (a full disk): nothing is kept for later, and the next try is 5 s away
            guard file != nil || CACurrentMediaTime() - triedAt > 5 else { return }
            open(today)
            guard file != nil else { return }
            // each file says for itself what made it
            if kind != "run" {
                let a = Perf.about()
                screensWere = Perf.json(a["screens"] ?? [])
                waiting.append(Perf.line("run", a, at: t))
            }
        }
        waiting.append(line)
        if waiting.count > 65_536 { flush() }
        guard !flushDue else { return }
        flushDue = true
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.flushDue = false
            self?.flush()
        }
    }
    private func flush() {
        guard let file, !waiting.isEmpty else { return }
        do {
            try file.write(contentsOf: waiting)
            size += UInt64(waiting.count)
        } catch {  // a full disk: this part is lost
            try? file.close()
            self.file = nil
            triedAt = CACurrentMediaTime()
        }
        waiting.removeAll(keepingCapacity: true)
    }
    private func open(_ today: String) {
        close()
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        prune()
        day = today
        // the last one of the day goes on while it has room: a start is no reason for a new file
        let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("perf-\(today)") }
        let last = names.sorted().last.map(dir.appendingPathComponent)
        let full = last.map { UInt64((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) >= fileMost / 2 }
        // one more than the last, not how many there are: the oldest of today can be gone already
        let next =
            (last?.deletingPathExtension().lastPathComponent.split(separator: "-").last).flatMap { Int($0) } ?? -1
        let url =
            full == false ? last! : dir.appendingPathComponent(String(format: "perf-%@-%03d.jsonl", today, next + 1))
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        file = try? FileHandle(forWritingTo: url)
        size = (try? file?.seekToEnd()) ?? 0
        triedAt = file == nil ? CACurrentMediaTime() : -99
    }
    private func close() {
        flush()
        try? file?.close()
        file = nil
    }
    /// What is older than 3 days goes, then the oldest until the rest and a full new file fit into 50 MB.
    private func prune() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let all =
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("perf-") }
            .compactMap { u in
                (try? u.resourceValues(forKeys: keys)).map {
                    (url: u, at: $0.contentModificationDate ?? .distantPast, size: UInt64($0.fileSize ?? 0))
                }
            }.sorted { $0.at > $1.at }
        var sum = fileMost
        for f in all {
            sum += f.size
            if -f.at.timeIntervalSinceNow > Perf.days * 86_400 || sum > keep {
                try? FileManager.default.removeItem(at: f.url)
            }
        }
    }
    var held: Int { queue.sync { waiting.count } }  // for the tests
    /// All of it is on the disk: before the app ends, and for the tests.
    func settle() { queue.sync { flush() } }

    static func dayName(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    static func line(_ kind: String, _ fields: [String: Any], at t: Double) -> Data {
        var s = "{\"t\":" + String(format: "%.3f", t) + ",\"k\":" + json(kind)
        for (k, v) in fields.sorted(by: { $0.key < $1.key }) { s += "," + json(k) + ":" + json(v) }
        return Data((s + "}\n").utf8)
    }
    /// JSONSerialization writes 8.3 as 8.300000000000001: twice the size for nothing. Two places are 0.01 ms.
    static func json(_ v: Any) -> String {
        switch v {
        case let b as Bool: return b ? "true" : "false"
        case let i as any BinaryInteger: return "\(i)"
        case let d as Double:
            guard d.isFinite else { return "null" }
            var s = String(format: "%.2f", d)
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
            return s == "-0" ? "0" : s
        case let f as CGFloat: return json(Double(f))
        case let a as [Any]: return "[" + a.map(json).joined(separator: ",") + "]"
        case let o as [String: Any]:
            return "{" + o.sorted { $0.key < $1.key }.map { json($0.key) + ":" + json($0.value) }.joined(separator: ",")
                + "}"
        default:
            let d = (try? JSONSerialization.data(withJSONObject: ["\(v)"])) ?? Data("[null]".utf8)
            return String(String(decoding: d, as: UTF8.self).dropFirst().dropLast())
        }
    }
    /// What made these rows. Any thread.
    static func about() -> [String: Any] {
        let info = Bundle.main.infoDictionary ?? [:]
        let d = UserDefaults.standard
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        return [
            "version": info["CFBundleShortVersionString"] as? String ?? "?",
            "build": info["CFBundleVersion"] as? String ?? "?", "pid": Int(getpid()),
            "up": Date().timeIntervalSince(started), "macos": ProcessInfo.processInfo.operatingSystemVersionString,
            "mac": SystemLoad.text("hw.model"), "chip": SystemLoad.text("machdep.cpu.brand_string"),
            "cores": ProcessInfo.processInfo.processorCount,
            "ramMB": Int(ProcessInfo.processInfo.physicalMemory / 1_048_576), "stageHz": stageHz,
            "screens": ids.prefix(Int(n)).map { id -> [String: Any] in
                let m = CGDisplayCopyDisplayMode(id)
                return [
                    "id": Int(id), "w": m?.width ?? 0, "h": m?.height ?? 0, "px": m?.pixelWidth ?? 0,
                    "hz": m?.refreshRate ?? 0, "builtin": CGDisplayIsBuiltin(id) != 0, "main": CGDisplayIsMain(id) != 0,
                ]
            },
            "settings": Dictionary(
                uniqueKeysWithValues: [
                    "theme", "motion", "depth", "liveWindows", "batterySaver", "fullScreen", "focusBackdrop", "ripple",
                    "finish", "seeThrough",
                    "gridStyle", "equalizer", "playBar", "miniVideo", "clock", "showMap", "saverEvery",
                ].map { key in
                    (
                        key,
                        key == "batterySaver" ? Settings.shared.string(.batterySaver) : "\(d.object(forKey: key) ?? "")"
                    )
                }),
        ]
    }

    // MARK: typing (any thread)
    /// You pressed a key in a window. One at a time: the next counts when this one has its picture, or after half a second
    /// (a key that changes nothing).
    func pressed(at t: Double, in window: CGWindowID) {
        keyLock.lock()
        if t - (typing?.key ?? 0) > 0.5 { typing = (t, window, nil) }
        keyLock.unlock()
    }
    /// The first picture of that window after the key is taken for its answer: a page that moves by itself answers too soon,
    /// so read the middle of many.
    func came(at now: Double, in window: CGWindowID) {
        keyLock.lock()
        if let k = typing, k.window == window, k.came == nil, now > k.key, now - k.key < 0.5 { typing!.came = now }
        keyLock.unlock()
    }
    /// It is on its way to your screen. metal: the time it was on the glass; layer: the end of the commit, one or two
    /// frames before the glass.
    func shown(at t: Double, via: String) {
        keyLock.lock()
        guard let k = typing, let came = k.came, t >= came else { return keyLock.unlock() }
        typing = nil
        keyLock.unlock()
        row("key", ["came": (came - k.key) * 1000, "shown": (t - k.key) * 1000, "via": via])
    }

    // MARK: the canvas's frames (main thread)
    /// One frame: the time since the one before, this app's work in it and the wait of its commit, in seconds.
    func frame(_ now: Double, gap: Double, work: Double, commit: Double, period: Double, doing: String?) {
        if layerDue {
            layerDue = false
            shown(at: CACurrentMediaTime(), via: "layer")
        }
        if gap > period * 1.5 {
            late += 1
            row(
                "late",
                ["gap": gap * 1000, "work": work * 1000, "commit": commit * 1000, "doing": doing ?? "rest"])
        }
        if move?.kind != doing { endMove() }
        guard let doing else { return }
        if move == nil { move = (doing, now, now, [], 0, 0) }
        move!.to = now
        if move!.from < now, move!.gaps.count < 4000 { move!.gaps.append(gap * 1000) }
        move!.work = max(move!.work, work * 1000)
        move!.commit = max(move!.commit, commit * 1000)
        probe?.watch(until: now + 0.4)
    }
    func takeLate() -> Int {
        defer { late = 0 }
        return late
    }
    func endMove() {
        guard let m = move else { return }
        move = nil
        guard m.gaps.count > 1 else { return }
        // the glass says it a moment later
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
            row(
                "move",
                [
                    "what": m.kind, "ms": (m.to - m.from) * 1000, "gaps": m.gaps, "work": m.work, "commit": m.commit,
                ].merging(glass(from: m.from, to: m.to)) { $1 })
        }
    }

    // MARK: swipes between desktops (main thread)
    /// Three fingers move, or another desktop is there. The window server's own work in it is counted, not only this app's.
    func swiping(changed: Bool = false) {
        guard running, !screenLocked() else { return }  // behind the lock screen nothing is on the glass
        guard Self.shouldWakeGlassProbe(changed: changed, fingerCount: max(swipeFingerCount, currentFingers())) else {
            return
        }
        let seen = canvasSeen()
        // Keep GlassProbe asleep for Space swipes that neither start on nor land on Chukki's Space.
        if swipe == nil, !seen { return }
        let now = CACurrentMediaTime()
        probe?.watch(until: now + 1.6)
        if swipe != nil {
            swipe!.until = now + 1.5
            swipe!.changed = swipe!.changed || changed
            return
        }
        swipe = (now, now + 1.5, changed, seen, nil)
        queue.async { [self] in
            // Never fork /bin/ps during a live Space swipe; read cheap rusage only if permitted.
            let used = system.serverSecondsCheap()
            DispatchQueue.main.async { self.swipe?.server = used }
        }
        swipeEnds()
    }
    private func swipeEnds() {
        guard let s = swipe else { return }
        let left = s.until - CACurrentMediaTime()
        guard left <= 0 else {
            return DispatchQueue.main.asyncAfter(deadline: .now() + left + 0.02) { [weak self] in self?.swipeEnds() }
        }
        swipe = nil
        let to = CACurrentMediaTime()
        var f: [String: Any] = [
            "ms": (to - s.from) * 1000, "changed": s.changed, "canvasBefore": s.seen, "canvasAfter": canvasSeen(),
        ]
        f.merge(glass(from: s.from, to: to)) { $1 }
        queue.async { [self] in
            if let a = s.server, let b = system.serverSecondsCheap() {
                f["serverCpu"] = (b - a) / max(to - s.from, 0.001) * 100
            } else if let recent = system.recentServerCpu(maxAge: 12) {
                f["serverCpu"] = recent
            }
            write("swipe", f, at: Date().timeIntervalSince1970)
        }
    }
}

/// A dot of 3 points at the left edge of your screen, on every desktop, black at 2%: Metal says of each of its pictures
/// when it was on the glass, or that it never was. It stands still but for swipes and moves of the view, so it costs
/// nothing at rest. Its clock is a thread of its own: a busy main thread is no late frame of the window server.
final class GlassProbe: NSObject, CAMetalDisplayLinkDelegate {
    private let panel: NSPanel, layer = CAMetalLayer(), queue: MTLCommandQueue, period: Double, screen: CGRect
    private let lock = NSLock()
    private var link: CAMetalDisplayLink?, loop: CFRunLoop?, until = 0.0, n = 0
    private var shown: [Double] = [], lost: [Double] = []  // under lock: host times, the last 60 s

    init?(_ screen: NSScreen) {
        guard let device = Presenter.device, let q = device.makeCommandQueue() else { return nil }
        queue = q
        period = 1.0 / Double(max(screen.maximumFramesPerSecond, 1))
        self.screen = screen.frame
        panel = NSPanel(
            contentRect: NSRect(x: screen.frame.minX, y: screen.frame.midY, width: 3, height: 3),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none
        panel.setAccessibilityElement(false)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.drawableSize = CGSize(width: 6, height: 6)
        layer.opacity = 0.02
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 3, height: 3))
        v.layer = layer
        v.wantsLayer = true
        panel.contentView = v
        // here, once, and never in a swipe: a window that comes then costs frames itself
        panel.orderFrontRegardless()
        let t = Thread { [weak self] in self?.run() }
        t.name = "chukki.glass"
        t.qualityOfService = .userInteractive
        t.start()
    }
    func fits(_ s: NSScreen) -> Bool {
        s.frame == screen && 1.0 / Double(max(s.maximumFramesPerSecond, 1)) == period
    }
    private func run() {
        let l = CAMetalDisplayLink(metalLayer: layer)
        let hz = Float(1 / period)
        l.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
        l.delegate = self
        l.isPaused = true
        l.add(to: .current, forMode: .default)
        RunLoop.current.add(Port(), forMode: .default)  // a run loop with a paused link alone could end at once
        lock.lock()
        link = l
        loop = CFRunLoopGetCurrent()
        lock.unlock()
        CFRunLoopRun()
        l.invalidate()
    }
    func watch(until t: Double) {
        lock.lock()
        let sleeps = until < CACurrentMediaTime()
        until = max(until, t)
        let (l, r) = (link, loop)
        lock.unlock()
        guard sleeps, let l, let r else { return }
        CFRunLoopPerformBlock(r, CFRunLoopMode.defaultMode.rawValue) { l.isPaused = false }
        CFRunLoopWakeUp(r)
    }
    func close() {
        panel.orderOut(nil)
        lock.lock()
        let r = loop
        loop = nil
        link = nil
        lock.unlock()
        if let r { CFRunLoopStop(r) }
    }
    func metalDisplayLink(_ l: CAMetalDisplayLink, needsUpdate u: CAMetalDisplayLink.Update) {
        lock.lock()
        let over = CACurrentMediaTime() > until
        lock.unlock()
        guard !over else { return l.isPaused = true }
        autoreleasepool { draw(u) }  // else its three drawables are never given back, and it stands still
    }
    private func draw(_ u: CAMetalDisplayLink.Update) {
        guard let b = queue.makeCommandBuffer() else { return }
        n += 1
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = u.drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: n % 2 == 0 ? 1 : 0.9)
        b.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        let due = u.targetPresentationTimestamp
        u.drawable.addPresentedHandler { [weak self] d in self?.presented(d.presentedTime, due: due) }
        b.present(u.drawable)
        b.commit()
    }
    func presented(_ t: Double, due: Double) {
        lock.lock()
        if t > 0 { shown.append(t) } else { lost.append(due) }
        if shown.count > 8000 { shown.removeFirst(1000) }
        if lost.count > 8000 { lost.removeFirst(1000) }
        lock.unlock()
    }
    /// The time between two pictures on the glass in that part, how many never came, and how many came late.
    func seen(from a: Double, to b: Double) -> [String: Any] {
        lock.lock()
        let on = shown.filter { $0 >= a && $0 <= b }.sorted()
        let gone = lost.filter { $0 >= a && $0 <= b }.count
        lock.unlock()
        return Self.count(on, lost: gone, period: period)
    }
    static func count(_ on: [Double], lost: Int, period: Double) -> [String: Any] {
        let allGaps = zip(on.dropFirst(), on).map { ($0 - $1) * 1000 }
        // Separate > 250 ms Space/Mission-Control probe pauses from real compositor frame drops.
        let realGaps = allGaps.filter { $0 <= 250 }
        let blackouts = allGaps.count - realGaps.count
        return [
            "glass": realGaps, "glassLost": lost,
            "glassLate": realGaps.filter { $0 > period * 1500 }.count,
            "glassWorst": realGaps.max() ?? 0,
            "glassBlackouts": blackouts,
            "hz": Int((1 / period).rounded()),
        ]
    }
}

/// The Mac's own load. The perf queue's.
final class SystemLoad {
    private var ticks: [[UInt32]] = [], used: [pid_t: (ns: UInt64, name: String)] = [:], at = 0.0
    private var serverPid: pid_t = 0, server: (at: Double, seconds: Double)?, lastPsAt = -99.0
    private var lastServerCpu: (at: Double, cpu: Double)?
    private let mine = EnergyTracker()
    private var pageins = 0
    private var busiestTick = 0
    private var busiestAt = 0.0
    private var lastTop: [[String: Any]] = []
    private var epermPIDs = Set<pid_t>()
    private var epermResetAt = 0.0

    static func text(_ name: String) -> String {
        var n = 0
        guard sysctlbyname(name, nil, &n, nil, 0) == 0, n > 0 else { return "" }
        var b = [CChar](repeating: 0, count: n)
        return sysctlbyname(name, &b, &n, nil, 0) == 0 ? String(cString: b) : ""
    }
    private static func number(_ name: String) -> Int {
        var v: Int32 = 0
        var n = MemoryLayout<Int32>.size
        return sysctlbyname(name, &v, &n, nil, 0) == 0 ? Int(v) : -1
    }

    func sample(light: Bool = false) -> [String: Any] {
        let now = CACurrentMediaTime()
        let dt = at > 0 ? now - at : 0
        at = now
        var f: [String: Any] = ["dt": dt]
        let cores = busy()
        if !cores.isEmpty {
            f["cores"] = cores.map { Int($0.rounded()) }
            f["cpu"] = cores.reduce(0, +) / Double(cores.count)
        }
        f.merge(memory()) { $1 }
        f.merge(gpu()) { $1 }
        let p = EnergyTracker.readSystemPower()
        f["thermal"] = p.thermal
        f["lowPower"] = p.lowPower
        f["ac"] = p.onAC
        if let w = p.macWatts { f["watts"] = w }
        if let b = p.batteryPct { f["battery"] = b }
        if let e = mine.sample() {
            f["app"] = [
                "cpu": e.cpuPct, "sys": e.sysPct, "mb": e.memMB, "wakeups": e.wakeupsPerSec, "diskKB": e.diskKBPerSec,
            ]
        }
        if light {
            // Out-of-sight heartbeat: skip /bin/ps fork+exec and 8192-PID scan while still reading our own pageins.
            if let info = Self.rusage(of: getpid()) { pageins = Int(info.ri_pageins) }
            f["pageins"] = pageins
            return f
        }
        if let s = serverUse() {
            if let old = server, s.at > old.at {
                let cpu = (s.seconds - old.seconds) / (s.at - old.at) * 100
                lastServerCpu = (s.at, cpu)
                f["server"] = ["cpu": cpu, "mb": s.mb]
            }
            server = (s.at, s.seconds)
        }
        busiestTick &+= 1
        if busiestAt == 0 || busiestTick % 3 == 0 {
            let bdt = busiestAt > 0 ? now - busiestAt : dt
            busiestAt = now
            lastTop = busiest(bdt, now: now)
        } else {
            if let info = Self.rusage(of: getpid()) { pageins = Int(info.ri_pageins) }
        }
        f["top"] = lastTop
        f["pageins"] = pageins  // of this app, since its start: a stall with these is memory that was swapped out
        return f
    }
    /// How busy each core was since the last look, in percent.
    private func busy() -> [Double] {
        var n: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n, &info, &count) == KERN_SUCCESS,
            let info
        else { return [] }
        defer {
            vm_deallocate(
                mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                vm_size_t(Int(count) * MemoryLayout<integer_t>.size))
        }
        let states = Int(CPU_STATE_MAX)
        let now = (0..<Int(n)).map { c in (0..<states).map { UInt32(bitPattern: info[c * states + $0]) } }
        defer { ticks = now }
        guard ticks.count == now.count else { return [] }
        return zip(now, ticks).map { a, b in
            let d = zip(a, b).map { Double($0 &- $1) }
            let all = d.reduce(0, +)
            return all > 0 ? (all - d[Int(CPU_STATE_IDLE)]) / all * 100 : 0
        }
    }
    private func memory() -> [String: Any] {
        var v = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &v) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n)
            }
        }
        guard ok == KERN_SUCCESS else { return [:] }
        let mb = { (pages: UInt64) in Int(pages * UInt64(vm_kernel_page_size) / 1_048_576) }
        var swap = xsw_usage()
        var s = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &s, nil, 0)
        var load = [0.0, 0.0, 0.0]
        getloadavg(&load, 3)
        return [
            "freeMB": mb(UInt64(v.free_count)), "activeMB": mb(UInt64(v.active_count)),
            "wiredMB": mb(UInt64(v.wire_count)), "packedMB": mb(UInt64(v.compressor_page_count)),
            "swapMB": Int(swap.xsu_used / 1_048_576), "pageouts": Int(v.pageouts),
            // macOS's own: percent free as it counts, and 1 normal, 2 warning, 4 critical
            "memFree": Self.number("kern.memorystatus_level"),
            "memPressure": Self.number("kern.memorystatus_vm_pressure_level"), "load": load[0],
        ]
    }
    /// Percent moves with the GPU's clock, which nobody but root may read: compare it with watts beside it.
    private func gpu() -> [String: Any] {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard s != 0 else { return [:] }
        defer { IOObjectRelease(s) }
        guard
            let d = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
        else { return [:] }
        let n = { (k: String) in (d[k] as? NSNumber)?.intValue ?? -1 }
        return [
            "gpu": n("Device Utilization %"), "gpuRender": n("Renderer Utilization %"),
            "gpuTile": n("Tiler Utilization %"),
            "gpuMB": n("In use system memory") / 1_048_576,
        ]
    }
    /// Your own processes, those of one name as one: the ten that used most of the CPU, and the five largest.
    private func busiest(_ dt: Double, now: Double) -> [[String: Any]] {
        if now - epermResetAt >= 60 {
            epermPIDs.removeAll(keepingCapacity: true)
            epermResetAt = now
        }
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var next: [pid_t: (ns: UInt64, name: String)] = [:]
        var sum: [String: (cpu: Double, mb: Int, n: Int)] = [:]
        for pid in pids.prefix(max(n, 0)) where pid > 0 {
            if epermPIDs.contains(pid) { continue }
            var i = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &i) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard ok == 0 else {
                if errno == EPERM { epermPIDs.insert(pid) }
                continue
            }  // another user's
            if pid == getpid() { pageins = Int(i.ri_pageins) }
            let ns = EnergyTracker.machToNs(i.ri_user_time &+ i.ri_system_time)
            let old = used[pid]
            let name = old?.name ?? Self.name(pid)
            next[pid] = (ns, name)
            let cpu = old.map { dt > 0 && ns >= $0.ns ? Double(ns - $0.ns) / (dt * 1e9) * 100 : 0 } ?? 0
            let was = sum[name] ?? (0, 0, 0)
            sum[name] = (was.cpu + cpu, was.mb + Int(i.ri_phys_footprint / 1_048_576), was.n + 1)
        }
        used = next
        let all = sum.map { (name: $0.key, use: $0.value) }
        let cpu = all.sorted { $0.use.cpu > $1.use.cpu }.prefix(10).filter { $0.use.cpu >= 0.5 }
        let big = all.sorted { $0.use.mb > $1.use.mb }.prefix(5)
        let names = Set(cpu.map(\.name) + big.map(\.name))
        return all.filter { names.contains($0.name) }.sorted { $0.use.cpu > $1.use.cpu }.map {
            ["name": $0.name, "cpu": $0.use.cpu, "mb": $0.use.mb, "n": $0.use.n]
        }
    }
    private static func name(_ pid: pid_t) -> String {
        var b = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &b, UInt32(b.count)) > 0 else { return "?" }
        return (String(cString: b) as NSString).lastPathComponent
    }

    private static func rusage(of pid: pid_t) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return ok == 0 ? info : nil
    }

    func recentServerCpu(maxAge: Double) -> Double? {
        guard let last = lastServerCpu, CACurrentMediaTime() - last.at <= maxAge else { return nil }
        return last.cpu
    }
    /// Zero-fork WindowServer CPU lookup via proc_pid_rusage when permissions allow; returns nil on EPERM without
    /// spawning /bin/ps.
    func serverSecondsCheap() -> Double? {
        guard serverPid != 0, let info = Self.rusage(of: serverPid) else { return nil }
        return Double(EnergyTracker.machToNs(info.ri_user_time &+ info.ri_system_time)) / 1e9
    }
    // The window server belongs to another user: try zero-fork proc_pid_rusage first, and only fall back to /bin/ps
    // at most once every 8 s while in sight so debug telemetry never adds constant fork+exec overhead.
    private func serverUse() -> (at: Double, seconds: Double, mb: Int)? {
        let now = CACurrentMediaTime()
        if serverPid != 0, let info = Self.rusage(of: serverPid) {
            let sec = Double(EnergyTracker.machToNs(info.ri_user_time &+ info.ri_system_time)) / 1e9
            return (now, sec, Int(info.ri_phys_footprint / 1_048_576))
        }
        guard server == nil || now - lastPsAt >= 8 else { return nil }
        lastPsAt = now
        if serverPid == 0 {
            serverPid =
                Self.ps(["-axo", "pid=,comm="]).split(separator: "\n").first { $0.hasSuffix("/WindowServer") }
                .flatMap { pid_t($0.split(separator: " ")[0]) } ?? 0
        }
        guard serverPid != 0 else { return nil }
        let p = Self.ps(["-o", "time=,rss=", "-p", "\(serverPid)"]).split(whereSeparator: \.isWhitespace)
        guard p.count == 2, let s = Self.seconds(String(p[0])), let kb = Int(p[1]) else {
            serverPid = 0  // it started again
            return nil
        }
        return (CACurrentMediaTime(), s, kb / 1024)
    }
    /// ps's time: "414:27.32", "1-02:03:04.05".
    static func seconds(_ s: String) -> Double? {
        let d = s.split(separator: "-")
        guard let last = d.last, d.count <= 2 else { return nil }
        let parts = last.split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1! } + (d.count == 2 ? (Double(d[0]) ?? 0) * 86_400 : 0)
    }
    private static func ps(_ args: [String]) -> String {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
}

extension Tile {
    /// This second's pictures, for the sec row. Under Tile.lock; the counts go with it.
    func takeSecond() -> [String: Any] {
        defer {
            came = []
            lags = (0, 0, 0)
        }
        return [
            "id": Int(id), "pid": Int(pid ?? 0), "pics": frames, "new": complete, "idle": idle, "notSent": skipped,
            "replaced": overwritten, "still": longest, "gaps": came, "px": got,
            "lag": lags.n > 0 ? lags.sum / Double(lags.n) : -1, "lagMost": lags.most, "covered": lidded, "fast": fast,
        ]
    }
    /// One picture came, `now` in seconds, its stage frame in mach units. Under Tile.lock.
    func noteCame(_ now: Double, _ stage: UInt64) {
        if cameAt > 0, came.count < 300 { came.append((now - cameAt) * 1000) }
        cameAt = now
        guard stage > 0 else { return }
        let ms = (now - Double(stage) / Double(Tile.second)) * 1000
        guard ms > -50, ms < 1000 else { return }
        lags = (lags.sum + ms, max(lags.most, ms), lags.n + 1)
    }
}

extension CanvasView {
    /// What moves the view or a window now, for the rows of Debug Mode.
    var doing: String? {
        fly != nil
            ? "flight"
            : resizing != nil
                ? "resize"
                : drag != nil
                    ? "drag"
                    : steering != nil ? "pan" : splitState.draggingSeam || splitState.glide != nil ? "seam" : nil
    }
    /// The sec row. tiles: takeSecond's, by window number.
    func perfSecond(_ taken: [CGWindowID: [String: Any]], shown: Int, repeats: Int, mpx: Double, streams: Int) {
        // at rest one row in ten: nothing moved and no picture came
        let still = ticks == 0 && !taken.values.contains { ($0["pics"] as? Int ?? 0) > 0 }
        guard !still || Int(Date().timeIntervalSince(started)) % 10 == 0 else { return }
        let rows = tiles.values.compactMap { t -> (NSRunningApplication?, [String: Any])? in
            guard var f = taken[t.id] else { return nil }
            let v = cam.toView(t.layer.frame).intersection(bounds)
            f["w"] = t.size.width
            f["h"] = t.size.height
            f["view"] = v.isNull ? 0 : v.width * v.height / max(bounds.width * bounds.height, 1)
            f["askFps"] = t.lod.fps
            f["askRes"] = t.lod.res
            f["wantFps"] = t.wanted.fps
            f["paused"] = t.paused?.rawValue ?? ""
            f["media"] = t.media.rawValue
            f["place"] = t.staged ? t.slot : -1
            f["direct"] = directTile === t
            return (t.app, f)
        }
        let screen = window?.screen
        let keys = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        let lateCount = Perf.shared.takeLate()
        let f: [String: Any] = [
            "ticks": ticks, "late": lateCount, "worst": worstTick * 1000,
            "link": link?.isPaused == false,
            "hz": Int((1 / frameDur).rounded()), "zoom": cam.scale, "doing": doing ?? "rest",
            "focus": Int(focus?.id ?? 0), "inside": Int(inside?.id ?? 0), "full": Int(full?.id ?? 0),
            "page": Int(page?.id ?? 0), "outOfSight": outOfSight, "paced": shown, "pacedRepeats": repeats,
            "mpx": mpx,
            "streams": streams, "changes": Tile.reconfigs, "pressure": SystemPressure.isActive(),
            // the brightness fades of an XDR screen cost the window server frames
            "edr": screen?.maximumExtendedDynamicRangeColorComponentValue ?? 0, "modal": modal != nil,
            "stages": stages.count, "places": places.count,
            // how many, never which: typing with no key rows beside it is a fault of the clock, not a quick page
            "keys": Int(keys &- Perf.shared.keysWere),
        ]
        Perf.shared.keysWere = keys
        Perf.shared.row("sec") {
            f.merging([
                "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
                "tiles": Perf.trimQuietTileGaps(
                    rows.map { a, f in f.merging(["app": a?.bundleIdentifier ?? ""]) { $1 } }, late: lateCount),
            ]) { $1 }
        }
    }
}
