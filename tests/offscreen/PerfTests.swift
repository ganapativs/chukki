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
    ok("the real limits: 7 days and 1 GB", Perf.days == 7 && Perf.most == 1_000_000_000)
    ok("no row is broken", !rows().contains { $0["k"] as? String == "BROKEN" })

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
    p.typed(age: 0.012, at: 100)
    p.typed(age: 0.020, at: 100.008)
    p.shown(at: 99, via: "metal")
    p.shown(at: 100.010, via: "layer")
    p.shown(at: 100.020, via: "layer")
    p.typed(age: 3, at: 200)
    p.shown(at: 200.1, via: "layer")
    p.settle()
    let keys = rows().filter { $0["k"] as? String == "key" }
    ok(
        "a key is timed once, to its first picture",
        keys.count == 1 && keys[0]["came"] as? Double == 12 && keys[0]["shown"] as? Double == 22)
    ok("and nothing says which key", Set(keys.first?.keys.map { $0 } ?? []) == ["t", "k", "came", "shown", "via"])

    // Typing stays off the path that costs a frame more; a scroll and a film take it.
    ok("a key's two pictures do not start Metal, a scroll does", !CanvasView.runs(2) && CanvasView.runs(6))
    ok(
        "12 pictures a second are typing, 24 are a film",
        CanvasView.rests(pictures: 12) && !CanvasView.rests(pictures: 24))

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
    try? fm.copyItem(at: dir, to: URL(fileURLWithPath: out).appendingPathComponent("perf-kept"))
}
