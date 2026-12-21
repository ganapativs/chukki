// What a web app's player says it plays: the song, the artist and where its cover lies in the window
// (PlayBar.swift). Spotify writes the song into its window's title; YouTube Music writes it only into the player at
// the foot of its page. So that strip of the page is read, and nothing above it: only of a web app that sounds,
// once per song, off the main thread. The cover is cut from the window's own picture at the place the page gives;
// nothing is fetched from the net. A browser window's pages are never read: a client that reads a page makes Chrome
// keep its page tree for every tab until it quits (chrome_browser_application_mac.mm).
import AppKit
import CoreAudio

/// Where the song is: at seconds of `of` when it was read, and on with the clock from there.
struct SongSpot: Equatable {
    var at: Double, of: Double, read: Double
    var timed: Bool { of != 100 }  // a slider of 0 to 100 says a part, no time
    // a part does not grow by 1 a second: Wikimedia's line ran 20 s ahead of its film
    func part(_ now: Double) -> CGFloat { CGFloat(min(max(at + (timed ? max(now - read, 0) : 0), 0) / of, 1)) }
    /// A player says whole seconds: one that is as expected is not taken, so the line never steps back.
    func after(_ old: SongSpot?) -> SongSpot {
        old.map { $0.of == of && abs($0.at + read - $0.read - at) < 1.5 } == true ? old! : self
    }
}
func clockText(_ s: Double) -> String {
    let t = Int(max(s, 0))
    return t < 3600
        ? String(format: "%d:%02d", t / 60, t % 60) : String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
}
/// A player's slider, in seconds or, as Spotify's, in thousandths of one.
func spotIn(_ at: Double, _ of: Double, _ now: Double) -> SongSpot? {
    guard at.isFinite, of.isFinite, of > 1, at >= 0, at <= of else { return nil }
    let k = of > 36000 ? 1000.0 : 1
    return SongSpot(at: at / k, of: of / k, read: now)
}
/// Seconds in a page's words for a time: "1:24", "1 minute 24 seconds", "84".
func secondsIn(_ s: String) -> Double? {
    if s.contains(":") {
        let p = s.split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        return p.contains(nil) ? nil : p.reduce(0) { $0 * 60 + $1! }
    }
    let w = s.split(whereSeparator: { $0.isWhitespace || $0 == "," })
    var all = 0.0
    var any = false
    for (i, x) in w.enumerated() {
        if let n = Double(x) {
            any = true
            all += n * ((i + 1 < w.count ? ["h": 3600, "m": 60][w[i + 1].lowercased().prefix(1)] : nil) ?? 1)
        }
    }
    return any ? all : nil
}
/// What a slider says of itself: numbers, or words with or without the whole ("1:24/3:45", "1 minute 24 seconds of
/// 3 minutes 45 seconds", "25%").
func spotOf(_ value: Any?, _ most: Any?, _ now: Double) -> SongSpot? {
    let max = (most as? NSNumber)?.doubleValue
    if let n = (value as? NSNumber)?.doubleValue { return max.flatMap { spotIn(n, $0, now) } }
    guard
        let p = (value as? String)?.replacingOccurrences(of: " of ", with: "/").split(separator: "/").map(String.init),
        let first = p.first, let of = p.count > 1 ? secondsIn(p[1]) : max.map({ $0 > 36000 ? $0 / 1000 : $0 })
    else { return nil }
    return first.hasSuffix("%")
        ? Double(first.dropLast().trimmingCharacters(in: .whitespaces)).flatMap { spotIn($0 / 100 * of, of, now) }
        : secondsIn(first).flatMap { spotIn($0, of, now) }
}
func sliderSpot(_ e: AXUIElement) -> SongSpot? {
    let v = axValues(e, [kAXValueAttribute, kAXMaxValueAttribute])
    return spotOf(v[0], v[1], CACurrentMediaTime())
}
/// Spotify says where it is; Music only how long the song is, so a song is followed from its start.
func spotSaid(_ u: [AnyHashable: Any], new: Bool) -> SongSpot? {
    guard let ms = ((u["Duration"] ?? u["Total Time"]) as? NSNumber)?.doubleValue, ms.isFinite, ms > 1000 else {
        return nil
    }
    guard let at = (u["Playback Position"] as? NSNumber)?.doubleValue ?? (new ? 0 : nil), at.isFinite, at >= 0 else {
        return nil
    }
    return SongSpot(at: at, of: ms / 1000, read: CACurrentMediaTime())
}

struct Song: Equatable { var title = "", by = "", cover: CGRect? }  // cover: of the window, 0 to 1, y down

/// Preserves a real song (e.g. "Shiva") when a transient AX walk returns no player name and the window title is
/// only the bare app name (e.g. "YouTube Music" or "Spotify - Web Player...").
func shouldKeepKnownSong(known: Song, fallback: Song, app: String) -> Bool {
    guard !known.title.isEmpty else { return false }
    let appLow = app.lowercased()
    let knownLow = known.title.lowercased()
    if !appLow.isEmpty, knownLow == appLow || knownLow.hasPrefix(appLow + " ") || knownLow.hasPrefix(appLow + " -") {
        return false
    }
    let fbLow = fallback.title.lowercased()
    if fbLow.isEmpty || fbLow == appLow || fbLow.hasPrefix(appLow + " -") || fbLow.hasPrefix(appLow + " \u{2013}")
        || fbLow.contains("web player")
    {
        return true
    }
    return fallback.title == known.title && known.cover != nil
}

/// Snapshot of macOS Now Playing state from MediaRemote, matched strictly by client PID / bundle identifier so
/// two music apps (e.g. Spotify + YouTube Music PWAs) never overwrite each other.
struct NowPlayingSnapshot {
    let pid: pid_t
    let bundleID: String?
    let title: String
    let artist: String
    let duration: Double
    let elapsed: Double
    let rate: Double
    let isPlaying: Bool
    let artHash: Int
    let art: CGImage?
    let receivedAt: Double
}

/// Single owner for macOS MediaRemote Now Playing notifications and queries. Degrades silently to no-op if
/// MediaRemote is unavailable or returns empty data.
final class NowPlayingBridge {
    static let shared = NowPlayingBridge()
    private let queue = DispatchQueue(label: "chukki.mediaremote", qos: .utility)
    private var started = false
    private var fetchPending = false
    private var lastArtHash = 0
    private var lastArtImage: CGImage?
    private var onUpdate: ((NowPlayingSnapshot) -> Void)?

    private typealias RegFn = @convention(c) (DispatchQueue) -> Void
    private typealias InfoFn = @convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void
    private typealias ClientFn = @convention(c) (DispatchQueue, @escaping (AnyObject?) -> Void) -> Void
    private typealias PidFn = @convention(c) (AnyObject) -> Int32
    private typealias BundleFn = @convention(c) (AnyObject) -> CFString?

    private var regFn: RegFn?
    private var infoFn: InfoFn?
    private var clientFn: ClientFn?
    private var pidFn: PidFn?
    private var bundleFn: BundleFn?

    private init() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY) else {
            return
        }
        if let s = dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications") {
            regFn = unsafeBitCast(s, to: RegFn.self)
        }
        if let s = dlsym(h, "MRMediaRemoteGetNowPlayingInfo") { infoFn = unsafeBitCast(s, to: InfoFn.self) }
        if let s = dlsym(h, "MRMediaRemoteGetNowPlayingClient") { clientFn = unsafeBitCast(s, to: ClientFn.self) }
        if let s = dlsym(h, "MRNowPlayingClientGetProcessIdentifier") { pidFn = unsafeBitCast(s, to: PidFn.self) }
        if let s = dlsym(h, "MRNowPlayingClientGetBundleIdentifier") { bundleFn = unsafeBitCast(s, to: BundleFn.self) }
    }

    func start(_ handler: @escaping (NowPlayingSnapshot) -> Void) {
        onUpdate = handler
        guard !started, let regFn, infoFn != nil, clientFn != nil else { return }
        started = true
        regFn(queue)
        let nc = NotificationCenter.default
        for name in [
            "kMRMediaRemoteNowPlayingInfoDidChangeNotification",
            "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
            "kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
        ] {
            nc.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { [weak self] _ in
                self?.scheduleFetch()
            }
        }
        fetch()
    }

    /// Coalesces rapid bursts of MediaRemote notifications during track transitions into a single IPC fetch.
    private func scheduleFetch() {
        queue.async { [weak self] in
            guard let self, !self.fetchPending else { return }
            self.fetchPending = true
            self.queue.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let self else { return }
                self.fetchPending = false
                self.fetch()
            }
        }
    }

    func fetch() {
        guard let infoFn, let clientFn else { return }
        clientFn(queue) { [weak self] client in
            guard let self, let client else { return }
            let pid = self.pidFn?(client) ?? 0
            let bundle = (self.bundleFn?(client) as String?)
            infoFn(self.queue) { [weak self] info in
                guard let self else { return }
                guard let title = info["kMRMediaRemoteNowPlayingInfoTitle"] as? String, !title.isEmpty else { return }
                let artist = (info["kMRMediaRemoteNowPlayingInfoArtist"] as? String) ?? ""
                let duration = (info["kMRMediaRemoteNowPlayingInfoDuration"] as? NSNumber)?.doubleValue ?? 0
                let rawElapsed = (info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? NSNumber)?.doubleValue ?? 0
                let rate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue ?? 0
                var elapsed = rawElapsed
                if rate > 0, let ts = info["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date {
                    let dt = Date().timeIntervalSince(ts)
                    if dt > 0, dt < 3600 { elapsed += dt * rate }
                }
                if duration > 0 { elapsed = min(max(elapsed, 0), duration) }
                let artData = info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data
                let artHash = artData?.hashValue ?? 0
                let art: CGImage?
                if artHash != 0, artHash == self.lastArtHash, let cached = self.lastArtImage {
                    art = cached
                } else if let data = artData, let src = CGImageSourceCreateWithData(data as CFData, nil),
                    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
                {
                    self.lastArtHash = artHash
                    self.lastArtImage = img
                    art = img
                } else {
                    art = nil
                }
                let snap = NowPlayingSnapshot(
                    pid: pid, bundleID: bundle, title: title, artist: artist, duration: duration, elapsed: elapsed,
                    rate: rate, isPlaying: rate > 0.01, artHash: artHash, art: art,
                    receivedAt: CACurrentMediaTime())
                DispatchQueue.main.async { self.onUpdate?(snap) }
            }
        }
    }
}

/// "Song • Artist" of a web app's window title, without the app's and the profile's names that Chrome puts around it.
func songIn(_ title: String, app: String, profile: String? = nil) -> Song {
    var s = title
    if let p = profile, s.hasSuffix(" \u{2013} \(p)") { s = String(s.dropLast(p.count + 3)) }
    for sep in [" - ", " \u{2013} "] where s.hasPrefix(app + sep) { s = String(s.dropFirst(app.count + sep.count)) }
    for sep in [" | ", " - ", " \u{2013} "] where s.hasSuffix(sep + app) && s.count > app.count + sep.count {
        s = String(s.dropLast(app.count + sep.count))
    }  // Example of a title: "Song name | YouTube Music".
    let parts = s.components(separatedBy: " \u{2022} ")
    return parts.count > 1 ? Song(title: parts[0], by: parts[1]) : Song(title: s)
}
/// The artist of "Artist • Album • 2024".
func artistIn(_ s: String) -> String {
    s.components(separatedBy: "\u{2022}")[0].trimmingCharacters(in: .whitespacesAndNewlines)
}

#if HOOKS
    var hookWeb: Set<CGWindowID> = []  // do=webapp: a test window whose page is read as a web app's
    var hooksTrace = false  // do=readsong: the boxes at the foot of the page, no words
#endif
/// The words of an element, its own or those of what is in it.
func axWords(_ e: AXUIElement, _ depth: Int = 0) -> String {
    let v = axValues(e, [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXChildrenAttribute])
    if let s = v.prefix(3).compactMap({ $0 as? String }).first(where: { !$0.isEmpty }) { return s }
    return depth > 3
        ? ""
        : (v[3] as? [AXUIElement] ?? []).prefix(12).map { axWords($0, depth + 1) }.filter { !$0.isEmpty }.joined(
            separator: " ")
}
/// The song in a player's words alone, where the page names nothing. For a next song in YouTube Music the slider
/// was found but the names of its parts were not. Two lines of text, one under the other from the same left edge:
/// the one most to the left, and of the lower line all words up to its first dot. nil: no such pair.
func songLines(_ l: [(r: CGRect, s: String)], gap: CGFloat = 16) -> (at: Int, by: String)? {
    let word = { (s: String) in s.contains(where: \.isLetter) }
    let pairs = l.indices.filter { word(l[$0].s) }.compactMap { a in
        l.indices.first { b in
            a != b && word(l[b].s) && abs(l[b].r.minX - l[a].r.minX) < 6 && l[b].r.midY > l[a].r.maxY - 2
                && l[b].r.minY < l[a].r.maxY + gap
        }.map { (a, $0) }
    }
    guard let (a, b) = pairs.min(by: { (l[$0.0].r.minX, l[$0.0].r.minY) < (l[$1.0].r.minX, l[$1.0].r.minY) }) else {
        return nil
    }
    return (
        a,
        artistIn(
            l.filter { abs($0.r.midY - l[b].r.midY) < 4 && $0.r.minX >= l[b].r.minX && $0.r.minX < l[b].r.minX + 400 }
                .sorted { $0.r.minX < $1.r.minX }.map(\.s).joined(separator: " "))
    )
}
/// A player's own button, by the page's name for it or by its words: 0 the track before, 1 play or pause, 2 the
/// next. ponytail: YouTube Music's names, and English words; another page in another language keeps the Mac's media
/// key.
func keyOf(_ words: String, _ names: [String]) -> Int? {
    if let i = ["previous-button", "play-pause-button", "next-button"].firstIndex(where: names.contains) { return i }
    let s = words.lowercased().components(separatedBy: " (")[0]
    return [["previous", "previous track", "previous song"], ["play", "pause"], ["next", "next track", "next song"]]
        .firstIndex { $0.contains(s) }
}
/// What a player's middle button says of the player: "Pause" while it plays, "Play" while it stands. nil: other
/// words, they tell nothing. Chrome leaves its speaker in a web app's title after the sound ended, so the mark
/// alone said "plays" for good, and a pause then met a page that stood already.
func plays(_ says: String) -> Bool? {
    ["pause": true, "play": false][says.lowercased().split(separator: " ").first.map(String.init) ?? ""]
}
func keyPlays(_ b: AXUIElement) -> Bool? {
    axValues(b, [kAXDescriptionAttribute, kAXTitleAttribute]).compactMap { $0 as? String }.first { !$0.isEmpty }
        .flatMap(plays)
}
/// The page an element lies in.
func pageOf(_ e: AXUIElement?) -> AXUIElement? {
    var e = e
    var n = 0
    while let x = e, n < 60 {
        if axString(x, kAXRoleAttribute) == "AXWebArea" { return x }
        e = asAXElement(axValues(x, [kAXParentAttribute])[0])
        n += 1
    }
    return nil
}
/// The page a window shows: found from the window down, and never into the page.
func pageIn(_ w: AXUIElement) -> AXUIElement? {
    var q = [w]
    var n = 0
    while !q.isEmpty, n < 300 {
        let e = q.removeFirst()
        n += 1
        if axString(e, kAXRoleAttribute) == "AXWebArea" { return e }
        q += axKids(e)
    }
    return nil
}
/// A browser shows its pages to Accessibility only after a client asked for it. Returns the page of window w once
/// it is there, 2 s at most.
func wakePage(_ pid: pid_t, _ w: AXUIElement) -> AXUIElement? {
    _ = axString(AXUIElementCreateApplication(pid), kAXRoleAttribute)
    for i in 0..<60 {
        if let p = pageIn(w) { return p }
        if i == 10 { askOpen(pid) }
        usleep(50_000)
    }
    return nil  // some Chromiums (Chrome for Testing 151) show no page before the ask
}
/// A page that another window covers keeps its changes to itself until something is asked of it (measured on Chrome
/// 159: the press on Pause stopped the song at once, and the button said "Pause" until the next press; so each word
/// was one press old, and a pause started the song again). Asked to bring the whole page into view, which moves
/// nothing, it tells all it has within 20 ms. Other questions (its values, what lies at a point) did not do that.
func stirPage(_ page: AXUIElement?) { if let page { AXUIElementPerformAction(page, "AXScrollToVisible" as CFString) } }
/// The buttons of a page whose words hold `word`: one question, which Chromium and WebKit both answer.
func buttons(_ page: AXUIElement, saying word: String) -> [AXUIElement] {
    var v: CFTypeRef?
    let ask: [String: Any] = [
        "AXSearchKey": "AXButtonSearchKey", "AXSearchText": word, "AXDirection": "AXDirectionNext",
        "AXResultsLimit": 12, "AXVisibleOnly": false, "AXImmediateDescendantsOnly": false,
    ]
    AXUIElementCopyParameterizedAttributeValue(
        page, "AXUIElementsForSearchPredicate" as CFString, ask as CFDictionary, &v)
    return v as? [AXUIElement] ?? []
}
/// The keys of whatever player a page has, without knowing the page: while it plays one button says "Pause"
/// (several: the widest page player's, not a list's row, is the one with a key beside it), and the keys beside it
/// are in its row.
func keysIn(_ page: AXUIElement, playing: Bool = true) -> [AXUIElement?] {
    let word = { (e: AXUIElement) in
        axValues(e, [kAXDescriptionAttribute, kAXTitleAttribute]).compactMap { $0 as? String }.first { !$0.isEmpty }?
            .lowercased() ?? ""
    }
    let mains = buttons(page, saying: playing ? "Pause" : "Play").filter { keyPlays($0) == playing }
    let sides = ["Previous", "Next"].map { w in
        buttons(page, saying: w).filter { word($0).hasPrefix(w.lowercased()) }.compactMap { e in
            axFrame(e).map { (e, $0) }
        }
    }
    var best: ([AXUIElement?], Int) = ([nil, nil, nil], -1)
    for m in mains {
        guard let r = axFrame(m), r.width > 1, r.height > 1 else { continue }
        let near = sides.map {
            $0.filter { abs($0.1.midY - r.midY) < 30 && abs($0.1.midX - r.midX) < 260 }.min {
                abs($0.1.midX - r.midX) < abs($1.1.midX - r.midX)
            }?.0
        }
        let n = near.compactMap { $0 }.count
        if n > best.1 { best = ([near[0], m, near[1]], n) }
    }
    return best.0
}
/// The key that lies over a video v: in a page of posts every video has one, and only this is the one that moved.
/// Many pages show it only while the video stands or the pointer is on it.
func keyOver(_ v: CGRect, _ page: AXUIElement) -> AXUIElement? {
    ["Pause", "Play"].lazy.flatMap { buttons(page, saying: $0) }.first { b in
        keyPlays(b) != nil && axFrame(b).map { $0.width > 1 && v.contains(CGPoint(x: $0.midX, y: $0.midY)) } == true
    }
}
/// Where the part p of a window's picture is on the screen.
func boxOf(_ p: CGRect, _ window: AXUIElement) -> CGRect? {
    p.isNull
        ? nil
        : axFrame(window).map { f in
            CGRect(
                x: f.minX + p.minX * f.width, y: f.minY + p.minY * f.height, width: p.width * f.width,
                height: p.height * f.height)
        }
}
/// Chromium tells what a key of a page does, and so lets it be pressed, only while its enhanced interface is asked
/// for (chrome_browser_application_mac.mm, ax_object.cc, Chrome 159): on 2 s after the ask, gone as soon as the ask
/// ends. Without it a press says "success" and does nothing. With it a page that is covered also stays readable;
/// else Chrome lets go of it after 5 minutes. So it is asked for when a player is found, and ended when this app
/// quits. Not asked where the keys work already.
let openLock = NSLock()
var opened: [pid_t: Double] = [:]
func openKey(_ b: AXUIElement) -> Bool {
    let can = { () -> Bool in
        var n: CFArray?
        AXUIElementCopyActionNames(b, &n)
        return (n as? [String] ?? []).contains(kAXPressAction)
    }
    if can() { return true }
    openLock.lock()
    defer { openLock.unlock() }
    let t = CACurrentMediaTime()
    var pid: pid_t = 0
    guard !can(), AXUIElementGetPid(b, &pid) == .success, askOpenLocked(pid) else { return can() }
    while !can(), CACurrentMediaTime() - t < 4 { usleep(20_000) }
    log(
        "play: the keys of process \(pid) \(can() ? "can be pressed" : "cannot be pressed"), \(Int((CACurrentMediaTime() - t) * 1000)) ms"
    )
    return can()
}
/// true: asked now. One that does not answer is asked once a minute.
@discardableResult func askOpen(_ pid: pid_t) -> Bool {
    openLock.lock()
    defer { openLock.unlock() }
    return askOpenLocked(pid)
}
private func askOpenLocked(_ pid: pid_t) -> Bool {
    let t = CACurrentMediaTime()
    guard !Tile.quitting, t - (opened[pid] ?? -99) > 60 else { return false }
    // On, on, off: Chromium counts the asks of 2 s and opens, as one is left over. macOS keeps the last, off:
    // while it stands on, macOS animates each move of a window and a new size straight after cancels it
    // (tests/players.sh moves).
    opened[pid] = t
    for on in [kCFBooleanTrue, kCFBooleanTrue, kCFBooleanFalse] {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, on!)
    }
    return true
}
func closeKeys() {
    openLock.lock()
    defer { openLock.unlock() }
    for p in opened.keys {
        AXUIElementSetAttributeValue(
            AXUIElementCreateApplication(p), "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
    }
    opened = [:]
}
/// One press on a player's key. want: what play or pause is for; a page that is there already gets no press. Waits
/// until the page says so: two quick presses read the same old word, and the second did nothing. nil: the key is
/// gone.
func push(_ b: AXUIElement, _ page: AXUIElement?, want: Bool?) -> (done: Bool, ms: Int)? {
    let t0 = CACurrentMediaTime()
    let ms = { Int((CACurrentMediaTime() - t0) * 1000) }
    guard openKey(b) else { return nil }
    stirPage(page)
    if want != nil { usleep(25_000) }
    let was = keyPlays(b)
    if want != nil, was == want { return (true, ms()) }
    guard AXUIElementPerformAction(b, kAXPressAction as CFString) == .success else { return nil }
    guard let want, was != nil else { return (true, ms()) }
    for _ in 0..<40 {
        usleep(20_000)
        stirPage(page)
        if keyPlays(b) == want { return (true, ms()) }
    }
    return (false, ms())
}
private var songless = ""  // mediaQueue's: the last strip with no song in it, told once
/// The player in the last 110 points of a web app's window. name: the element that names the song, and its words,
/// to ask again with one question. asked: how many elements it took. keys: its own buttons (keyOf).
func playerIn(_ w: AXUIElement) -> (
    song: Song, name: AXUIElement?, words: String, asked: Int, slider: AXUIElement?, keys: [AXUIElement?]
) {
    var keys: [AXUIElement?] = [nil, nil, nil]
    guard let f = axFrame(w), f.width > 100, f.height > 200 else { return (Song(), nil, "", 0, nil, keys) }
    let t0 = CACurrentMediaTime()
    let strip = CGRect(x: f.minX, y: f.maxY - 110, width: f.width, height: 110)
    var q = axKids(w).map { ($0, CGFloat(0)) }
    var at = 0
    var near: [(AXUIElement, CGFloat)] = []
    var title = CGRect.null
    var squares: [CGRect] = []
    var lines: [(CGRect, AXUIElement)] = []
    var i = 0
    var song = Song()
    var name: AXUIElement?
    var words = ""
    var covers: [(CGRect, Bool)] = []
    var slider: AXUIElement?
    // the song's slider is the widest, the loudness's is short. Spotify's are 1 point wide: the box around one
    // counts (the second of each pair)
    var wide: CGFloat = 120
    // what stands in the strip: roles, boxes and the page's names for them, no words
    var trace: [(String, CGRect, [String])] = []
    // what lies in the strip first: a list of songs above it is long. ponytail: 1500 elements or half a second,
    // a page with more keeps its window title
    while !near.isEmpty || at < q.count, i < 1500, CACurrentMediaTime() - t0 < 0.5 {
        if near.isEmpty, name != nil, slider != nil, !covers.isEmpty, keys[1] != nil { break }
        let e: AXUIElement
        let around: CGFloat
        if let n = near.popLast() {
            (e, around) = n
        } else {
            (e, around) = q[at]
            at += 1
        }
        let v = axValues(
            e,
            [
                kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, "AXDOMClassList",
                kAXDescriptionAttribute, kAXTitleAttribute,
            ])
        i += 1
        let r = axRect(v[1], v[2]) ?? .zero
        let broad = r.width < 8 ? around : r.width
        let foot = r.minY >= strip.minY
        let role = v[0] as? String
        if foot, r.height <= 112, trace.count < 90 { trace.append((role ?? "-", r, v[4] as? [String] ?? [])) }
        // a box as wide as the page may hold what hangs out of it: YouTube Music's is 112 points high
        guard r.isEmpty || r.intersects(strip) || r.width > f.width * 0.8 else { continue }
        let c = v[4] as? [String] ?? []
        let mine = c.contains("ytmusic-player-bar")
        if mine, c.contains("title"), name == nil {
            let s = axWords(e)
            if !s.isEmpty {
                song.title = s
                name = e
                words = s
                title = r
                continue
            }
        }  // no words of its own: they may stand deeper in it
        if mine, c.contains("byline"), song.by.isEmpty {
            song.by = artistIn(axWords(e))
            continue
        }
        if let d = v[5] as? String, d.hasPrefix("Now playing: "), song.title.isEmpty,
            let by = d.range(of: " by ", options: .backwards)
        {
            song.title = String(d[d.index(d.startIndex, offsetBy: 13)..<by.lowerBound])
            song.by = String(d[by.upperBound...])
            name = e
            words = axWords(e)
            title = r
        }
        if foot, role == kAXButtonRole,
            let k = keyOf([v[5], v[6]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? "", c), keys[k] == nil
        {
            keys[k] = e
        }
        if role == kAXSliderRole || role == kAXProgressIndicatorRole && foot, broad > wide {
            wide = broad
            slider = e
        }
        if foot, (30...100).contains(r.height) {
            if role == kAXImageRole, (0.9...1.9).contains(r.width / r.height) {
                covers.append((r, mine))
            } else if abs(r.width - r.height) < 2 {
                squares.append(r)
            }
        }
        if foot, role == "AXLink" || role == kAXStaticTextRole, r.width > 1 { lines.append((r, e)) }
        let kids = v[3] as? [AXUIElement] ?? []
        if !r.isEmpty, foot { near += kids.reversed().map { ($0, broad) } } else { q += kids.map { ($0, broad) } }
    }
    if name == nil, slider != nil {
        let said = lines.filter { axString($0.1, kAXRoleAttribute) == kAXStaticTextRole }.prefix(40).map {
            ($0.0, $0.1, axWords($0.1))
        }
        if let p = songLines(said.map { ($0.0, $0.2) }) {
            song.title = said[p.at].2
            song.by = p.by
            name = said[p.at].1
            words = said[p.at].2
            title = said[p.at].0
        }
    }
    if name == nil, let s = slider, let r = axFrame(s), r.width > 120, r.minY < strip.minY,
        let p = playerAround(s, r, f)
    {
        return (p.song, p.name, p.song.title, i + p.asked, s, p.keys)
    }
    var tell = name == nil && slider != nil
    #if HOOKS
        tell = tell || hooksTrace
    #endif
    if tell {
        let s = trace.map {
            "\($0.0.dropFirst(2))[\(Int($0.1.minX - f.minX)),\(Int(f.maxY - $0.1.minY)),\(Int($0.1.width))x\(Int($0.1.height))]\($0.2.prefix(2).joined(separator: "."))"
        }.joined(separator: " ")
        let n = name != nil
        mediaQueue.async {
            if s != songless {
                songless = s
                log("song: \(i) elements, name \(n), in the strip of \(Int(f.width)) x \(Int(f.height)): \(s)")
            }
        }  // asked from three queues
    }
    if name != nil, song.by.isEmpty,
        let l = lines.first(where: {
            abs($0.0.minX - title.minX) < 6 && $0.0.midY > title.maxY && $0.0.minY < title.maxY + 16
        })
    {
        song.by = artistIn(axWords(l.1))
    }  // the line under the title
    // A page may hide its cover from readers (alt=""): then it is the box at the title's left, or where YouTube
    // Music draws it. ponytail: that place is a guess from its page of 2026-12; a new look of the page shows
    // the app's icon or a wrong cut
    let beside = squares.filter {
        $0.minX < title.minX + 20 && $0.maxX > title.minX - 40
            // Spotify names the whole box, its cover in it
            && $0.minY < title.maxY && $0.maxY > title.minY
    }.max { $0.height < $1.height }
    // A page of posts has pictures at its foot too, and no song
    if name != nil,
        let r = covers.filter(\.1).first?.0 ?? beside ?? covers.min(by: { $0.0.minX < $1.0.minX })?.0
            ?? (title.isNull || title.minX - f.minX < 60
                ? nil : CGRect(x: title.minX - 56, y: title.maxY - 18, width: 40, height: 40))
    {
        song.cover = CGRect(
            x: (r.minX - f.minX) / f.width, y: (r.minY - f.minY) / f.height, width: r.width / f.width,
            height: r.height / f.height)
    }
    return (song, name, words, i, slider, keys)
}
/// A page that tells next to nothing, no player and few parts: Chrome has not built its tree for readers yet, or
/// let go of it. No answer, so it is asked again soon.
func thinPage(_ name: AXUIElement?, _ slider: AXUIElement?, _ keys: [AXUIElement?], _ asked: Int) -> Bool {
    name == nil && slider == nil && keys[1] == nil && asked < 100
}
/// A video among others on a page that names no song: the words right over its picture v are its title, the first
/// words over those who posted it.
func postWords(_ l: [(r: CGRect, s: String)], over v: CGRect) -> Song? {
    guard let at = postTitle(l, over: v) else { return nil }
    let t = l[at]
    let l = l.filter {
        $0.s.contains(where: \.isLetter) && $0.r.maxX > v.minX && $0.r.minX < v.midX && $0.r.maxY < v.minY + 8
    }
    let line = l.filter { abs($0.r.minY - t.r.minY) < 4 }.sorted { $0.r.minX < $1.r.minX }
    let over = l.filter { $0.r.maxY < t.r.minY + 4 && $0.r.maxY > t.r.minY - 40 }.min {
        ($0.r.minX, $0.r.minY) < ($1.r.minX, $1.r.minY)
    }
    return Song(
        title: String(line.map(\.s).joined(separator: " ").replacingOccurrences(of: "\n", with: " ").prefix(200)),
        by: String((over?.s ?? "").prefix(200)))
}
func postTitle(_ l: [(r: CGRect, s: String)], over v: CGRect) -> Int? {
    l.indices.filter {
        l[$0].s.contains(where: \.isLetter) && l[$0].r.maxX > v.minX && l[$0].r.minX < v.midX
            && l[$0].r.maxY < v.minY + 8 && l[$0].r.maxY > v.minY - 60
    }.max { l[$0].r.maxY < l[$1].r.maxY }
}
/// The words you can see on a page, with their places: one question, then one for each. Only of a page that has
/// posts (the page itself marks them as articles): elsewhere its title names the video.
func postsOn(_ page: AXUIElement, over v: CGRect) -> Song? {
    var found: CFTypeRef?
    let ask: [String: Any] = [
        "AXSearchKey": "AXStaticTextSearchKey", "AXDirection": "AXDirectionNext", "AXResultsLimit": 150,
        "AXVisibleOnly": true, "AXImmediateDescendantsOnly": false,
    ]
    AXUIElementCopyParameterizedAttributeValue(
        page, "AXUIElementsForSearchPredicate" as CFString, ask as CFDictionary, &found)
    let all = (found as? [AXUIElement] ?? []).compactMap { e in
        let v = axValues(e, [kAXPositionAttribute, kAXSizeAttribute, kAXValueAttribute])
        return axRect(v[0], v[1]).flatMap { r in (v[2] as? String).map { (e: e, r: r, s: $0) } }
    }
    let inPost = { (e: AXUIElement) -> Bool in
        var e = e
        for _ in 0..<40 {
            let v = axValues(e, [kAXSubroleAttribute, kAXParentAttribute])
            if v[0] as? String == "AXDocumentArticle" { return true }
            guard let up = asAXElement(v[1]) else { return false }
            e = up
        }
        return false
    }
    guard let t = postTitle(all.map { ($0.r, $0.s) }, over: v), inPost(all[t].e) else { return nil }
    return postWords(all.map { ($0.r, $0.s) }, over: v)
}
/// A player that fills its page: YouTube Music in a narrow window has a large cover, the words, the line r and the
/// keys in the middle, and only tabs at its foot. Search from the line outward, box by box, up to the page; what
/// lies under the player is not read. nil: no song there.
func playerAround(_ slider: AXUIElement, _ r: CGRect, _ f: CGRect) -> (
    song: Song, name: AXUIElement, asked: Int, keys: [AXUIElement?]
)? {
    let near = r.insetBy(dx: -36, dy: -180)
    let t0 = CACurrentMediaTime()
    var e = slider
    var i = 0
    var lines: [(r: CGRect, e: AXUIElement, s: String)] = []
    var boxes: [(r: CGRect, picture: Bool)] = []
    var buttons: [(r: CGRect, e: AXUIElement)] = []
    var keys: [AXUIElement?] = [nil, nil, nil]
    var said: (at: Int, by: String)?
    var cover: CGRect?
    var last = false  // the page itself is the last box: some players lie straight in it
    for _ in 0..<14 where !last && (said == nil || cover == nil || keys[1] == nil) {
        guard let box = asAXElement(axValues(e, [kAXParentAttribute])[0]) else { break }
        let role = axString(box, kAXRoleAttribute)
        if role == kAXWindowRole { break }
        last = role == "AXWebArea"
        var q = axKids(box).filter { !CFEqual($0, e) }
        e = box
        while i < 1000, CACurrentMediaTime() - t0 < 0.5, let n = q.popLast() {
            let v = axValues(
                n,
                [
                    kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, "AXDOMClassList",
                    kAXDescriptionAttribute, kAXTitleAttribute,
                ])
            let b = axRect(v[1], v[2]) ?? .zero
            let role = v[0] as? String
            i += 1
            // Skip playlist/queue lists ("Up Next") so their hundreds of rows never exhaust the element budget.
            if role == kAXListRole || role == kAXTableRole, !b.isEmpty, !b.intersects(near) { continue }
            if role == kAXStaticTextRole, b.width > 1, near.contains(b) { lines.append((b, n, axWords(n))) }
            if role == kAXButtonRole, near.contains(b) {
                buttons.append((b, n))
                if let k = keyOf(
                    [v[5], v[6]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? "", v[4] as? [String] ?? []),
                    keys[k] == nil
                {
                    keys[k] = n
                }
            }
            if role == kAXImageRole || abs(b.width - b.height) < 2 { boxes.append((b, role == kAXImageRole)) }
            q += v[3] as? [AXUIElement] ?? []
        }
        said = said ?? songLines(lines.map { ($0.r, $0.s) }, gap: 40)
        if let s = said { cover = coverOver(lines[s.at].r, r, f, boxes) }
        if keys[1] == nil {
            for (k, b) in keysUnder(r, buttons.map(\.r)).enumerated() where keys[k] == nil {
                keys[k] = b.map { buttons[$0].e }
            }
        }
    }
    guard let s = said else { return nil }
    let w = lines[s.at]
    let c =
        cover
        ?? {
            let a = r.width * 0.9
            let g = CGRect(x: r.midX - a / 2, y: w.r.minY - 26 - a, width: a, height: a)
            return g.minY > f.minY + 40 ? g : nil
        }()  // ponytail: its place in the page of 2026-12 where the page does not tell it; coverBox finds the edges
    log(
        "song: a player that fills its page, \(i) elements, \(lines.count) lines, cover \(cover != nil ? "told by the page" : c != nil ? "by its usual place" : "not found"), keys \(keys.map { $0 == nil ? "-" : "+" }.joined())"
    )
    return (
        Song(
            title: w.s, by: s.by,
            cover: c.map {
                CGRect(
                    x: ($0.minX - f.minX) / f.width, y: ($0.minY - f.minY) / f.height, width: $0.width / f.width,
                    height: $0.height / f.height)
            }), w.e, i, keys
    )
}
/// The cover over the words t of a player whose line is r: the squarest picture, or box, that stands there and is
/// about as wide as the line.
func coverOver(_ t: CGRect, _ r: CGRect, _ f: CGRect, _ all: [(r: CGRect, picture: Bool)]) -> CGRect? {
    let can = all.filter {
        $0.r.width > max(100, r.width * 0.4) && $0.r.width < r.width * 1.15
            && (0.9...1.9).contains($0.r.width / max($0.r.height, 1)) && $0.r.maxY <= t.minY + 8 && $0.r.minY >= f.minY
            && abs($0.r.midX - r.midX) < r.width / 4
    }
    let square = { (a: (r: CGRect, picture: Bool), b: (r: CGRect, picture: Bool)) in
        abs(a.r.width / a.r.height - 1) < abs(b.r.width / b.r.height - 1)
    }  // the box around a cover is as wide and a little higher
    return (can.filter(\.picture).min(by: square) ?? can.min(by: square))?.r
}
/// The player's three keys by where they stand, for a page whose words for them are not known: play in the middle
/// under its line r, the others next to it.
func keysUnder(_ r: CGRect, _ all: [CGRect]) -> [Int?] {
    let row = all.indices.filter { all[$0].minY > r.midY }
    guard let m = row.filter({ abs(all[$0].midX - r.midX) < 16 }).max(by: { all[$0].width < all[$1].width }) else {
        return [nil, nil, nil]
    }
    let beside = row.filter { abs(all[$0].midY - all[m].midY) < 8 }
    return [
        beside.filter { all[$0].maxX <= all[m].minX }.max { all[$0].maxX < all[$1].maxX }, m,
        beside.filter { all[$0].minX >= all[m].maxX }.min { all[$0].minX < all[$1].minX },
    ]
}
/// A slider that can be moved: one that takes a value, or one that takes steps.
func canSlide(_ e: AXUIElement) -> Bool {
    var yes = DarwinBoolean(false)
    var names: CFArray?
    if AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &yes) == .success, yes.boolValue { return true }
    return AXUIElementCopyActionNames(e, &names) == .success
        && (names as? [String])?.contains(kAXIncrementAction) == true
}
/// The line of whatever player a page has: the widest slider that tells a time or a part, not the loudness. One
/// question for the page's controls (YouTube, Wikimedia and others: none of them has it at the foot of the window).
func lineIn(_ page: AXUIElement) -> AXUIElement? {
    var v: CFTypeRef?
    let ask: [String: Any] = [
        "AXSearchKey": "AXControlSearchKey", "AXDirection": "AXDirectionNext", "AXResultsLimit": 400,
        "AXVisibleOnly": false, "AXImmediateDescendantsOnly": false,
    ]
    AXUIElementCopyParameterizedAttributeValue(
        page, "AXUIElementsForSearchPredicate" as CFString, ask as CFDictionary, &v)
    return (v as? [AXUIElement] ?? []).compactMap { e -> (AXUIElement, CGFloat)? in
        let a = axValues(
            e, [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXDescriptionAttribute, kAXTitleAttribute])
        let says = a[3...4].compactMap { $0 as? String }.joined(separator: " ").lowercased()
        guard a[0] as? String == kAXSliderRole, let r = axRect(a[1], a[2]), r.width > 120,
            !["volume", "speed", "loud"].contains(where: says.contains), sliderSpot(e) != nil
        else { return nil }
        return (e, r.width)
    }.max { $0.1 < $1.1 }?.0
}
/// How far one step moves a player's slider, in its own numbers: learned at the first seek, kept for the next (by
/// the slider itself and its whole: a step can be a part of it).
private var stepsKnown: [String: Double] = [:]
private var stepsLock = NSLock()
/// The place a slider was last sent to, and when: a page tells it up to a second later, and a seek that comes in
/// that second counts from there (two quick ones landed 54 s too far on Wikimedia). Under stepsLock.
private var sentTo: [String: (Double, Double)] = [:]
/// Moves a player's slider to the part f of the song. Not on the main thread: it waits for the page. First the
/// value itself (a range input); then its own steps, as the arrow keys make them, all at once: a step is known from
/// the last time, or two small moves tell it. A page says where it is some time after it went there: corrected only
/// when it has come to rest, else the steps were given twice and a film ran to its end (Wikimedia). false: it did
/// not go there. still: no newer place was asked for.
func moveSlider(_ e: AXUIElement, to f: Double, while still: @escaping () -> Bool = { true }) -> Bool {
    let page = pageOf(e)
    stirPage(page)
    usleep(15_000)
    guard let most = (axValues(e, [kAXMaxValueAttribute])[0] as? NSNumber)?.doubleValue, most > 0 else { return false }
    let t0 = CACurrentMediaTime()
    let ms = { Int((CACurrentMediaTime() - t0) * 1000) }
    var steps = 0
    var told = ""
    defer { log("seek: \(told)\(steps) steps, \(ms()) ms in all") }
    let want = f * most
    let now = { () -> Double? in
        stirPage(page)
        let v = axValues(e, [kAXValueAttribute])[0]
        return (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init)
            ?? spotOf(v, most, 0).map { $0.at / $0.of * most }
    }
    let wait = { (s: Double, done: (Double) -> Bool) -> Bool in
        let t = CACurrentMediaTime()
        while still(), CACurrentMediaTime() - t < s {
            if let v = now(), done(v) { return true }
            usleep(8_000)
        }
        return false
    }
    var near = max(most * 0.02, 2)
    let there = { (v: Double) in abs(v - want) <= near }
    /// Where it is when it has stopped jumping: two answers 120 ms apart that are no step apart.
    let rest = { () -> Double? in
        var last = now()
        for _ in 0..<8 where still() {
            usleep(120_000)
            let v = now()
            if let a = last, let b = v, abs(a - b) < max(most * 0.004, 1) { return b }
            last = v
        }
        return last
    }
    let go = { (n: Int, up: Bool) in  // four at a time: each waits for an answer of 6 ms
        let act = (up ? kAXIncrementAction : kAXDecrementAction) as CFString
        steps += n
        DispatchQueue.concurrentPerform(iterations: min(n, 4)) { k in
            for _ in stride(from: k, to: n, by: 4) { AXUIElementPerformAction(e, act) }
        }
    }
    var yes = DarwinBoolean(false)
    // Chrome 159 says success and does nothing
    if AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &yes) == .success, yes.boolValue {
        for v in [String(Int(want.rounded())) as CFTypeRef, NSNumber(value: want)]
        where AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, v) == .success && wait(0.04, there)
            && rest().map(there) == true
        { return true }
    }
    let name = "\(CFHash(e)) \(Int(most))"
    let second = sliderSpot(e).map { $0.timed ? most / $0.of : 0 } ?? 0  // what one second of playing adds by itself
    stepsLock.lock()
    var step = stepsKnown[name] ?? 0
    stepsLock.unlock()
    guard var from = now() else { return false }
    // what the slider says can be as old as its last step (a range input; measured: 4 s told, 7 s true): the
    // first step brings the true place, three more tell how long one is
    if step == 0 {
        var up = want > from
        let a = from
        let moved = { (v: Double) in abs(v - a) >= most * 0.0005 }
        go(1, up)
        if !wait(0.3, moved) {
            up.toggle()
            go(1, up)
            _ = wait(0.3, moved)
        }  // a new song: it still told the old one's place, and a step back from 0 is none
        guard let b = now() else { return false }
        let t2 = CACurrentMediaTime()
        go(3, up)
        guard wait(1.5, { abs($0 - b) >= most * 0.0005 }), still(), let c = rest() else {
            told = "no step heard, "
            return now().map(there) == true
        }
        guard abs(c - b) > (CACurrentMediaTime() - t2 + 1) * second || second == 0 else {
            told = "no step heard, it only plays, "
            return false
        }  // a page that takes no keys (TED)
        step = abs(c - b) / 3
        from = c
        stepsLock.lock()
        if stepsKnown.count > 50 {
            stepsKnown = [:]
            sentTo = [:]
        }
        stepsKnown[name] = step
        sentTo[name] = nil
        stepsLock.unlock()
        told = "a step is \(step) of \(most), known after \(ms()) ms, "
    }
    near = max(step * 0.75, most * 0.005, second * 2)  // 2 in 100 was 5 s of a song; it plays on while this looks
    stepsLock.lock()
    if let (at, t) = sentTo[name], CACurrentMediaTime() - t < 1.5 { from = at }
    stepsLock.unlock()
    let walk = {
        stepsLock.lock()
        sentTo[name] = nil
        stepsLock.unlock()
        let t = CACurrentMediaTime()
        while still(), CACurrentMediaTime() - t < 5, let v = now(), !there(v) {
            AXUIElementPerformAction(e, (want > v ? kAXIncrementAction : kAXDecrementAction) as CFString)
            steps += 1
            usleep(35_000)
        }
    }  // for a page that hears one step a frame
    for k in 0..<3 where still() && !there(from) {
        if k > 0, abs(want - from) <= step * 8 {
            walk()
            from = rest() ?? from
            break
        }  // the last few, one by one: a page that drops quick steps dropped these too
        stepsLock.lock()
        sentTo[name] = (want, CACurrentMediaTime())
        stepsLock.unlock()
        // ponytail: 600 steps a time, hours with steps of a second need more and land short
        go(min(max(Int((abs(want - from) / step).rounded()), 1), 600), want > from)
        let half = abs(want - from) / 2
        let was = from
        let t3 = CACurrentMediaTime()
        // plays: it goes on as if nothing was asked, so it dropped the steps. One that loads stands still
        var plays = false
        let far = { (v: Double) in abs(v - was) >= half && (v > was) == (want > was) }
        // its place 0.4 s after the steps: from there it moves at the speed of playing, and no far way
        var v0: (v: Double, s: Double)?
        if wait(
            2,
            { v in
                let s = CACurrentMediaTime() - t3
                if s > 0.4, v0 == nil { v0 = (v, s) }
                plays =
                    second > 0 && s > 1.4 && !far(v) && v0.map { abs((v - $0.v) / second - (s - $0.s)) < 0.8 } == true
                return there(v) || plays
            }), !plays
        {
            told += "there after \(ms()) ms, "
            from = want
            break
        }
        // a page that loads or is covered tells its place late: never the same steps again before it did
        if plays || !wait(1.5, far) {
            guard still(), let at = now() else { return false }
            from = at
            guard plays || abs(at - was) - 4 * second >= step * 0.5 else {
                told += "its page says nothing of it, "
                return true
            }  // the steps were given
            told += "one step at a time, "
            walk()
        }
        guard let at = rest() else { return false }
        let part = abs(at - was) / max(abs(want - was), 0.001)
        from = at
        if k < 2, !there(at), part > 0.5, part < 2 { step *= part }  // a step was shorter or longer than thought
    }
    // A page can show the place and put its line back a moment later, as it took only some of the steps. One
    // that loads comes back by itself: 1 s for that.
    if there(from), wait(0.35, { !there($0) }), !wait(1, there), still() {
        told += "put back, one step at a time, "
        walk()
        from = rest() ?? from
    }
    near += second
    let ok = still() && there(from)
    stepsLock.lock()
    if still() {
        stepsKnown[name] = ok ? step : nil
        if !ok { sentTo[name] = nil }
    }
    stepsLock.unlock()
    return ok
}

/// Where the cover really lies in a picture of its surroundings (w by h, 4 bytes a pixel, y down), r being where
/// the page says: often the box around it, some points off. A cover is a square, so it is looked for as one: of all
/// squares about as large as r, the one whose four sides stand out most from what is beside them. Three sides are
/// enough (a cover with a black foot on a black bar has no more), and the ground may be a gradient. Nothing stands
/// out: the page's word.
func coverBox(_ px: [UInt8], _ w: Int, _ h: Int, _ r: CGRect) -> CGRect {
    let side = Int(min(r.width, r.height))
    // a wide picture: its middle
    guard w > 8, h > 8, side > 8, px.count >= w * h * 4, max(r.width, r.height) < CGFloat(side) * 1.4 else { return r }
    func far(_ x: Int, _ y: Int, _ u: Int, _ v: Int) -> Bool {  // past the picture's end it is calm
        guard min(x, u) >= 0, min(y, v) >= 0, max(x, u) < w, max(y, v) < h else { return false }
        let a = (y * w + x) * 4
        let b = (v * w + u) * 4
        for k in 0..<3 where abs(Int(px[a + k]) - Int(px[b + k])) > 12 { return true }
        return false
    }
    /// For each line between two pixels: along it, summed, where the two differ and the ground on its outer
    /// side is calm (in a picture both sides are busy). Two pixels out: an edge can lie across one.
    func edges(_ n: Int, _ m: Int, _ differ: (Int, Int, Int) -> Bool) -> [Int32] {
        var sum = [Int32](repeating: 0, count: (n + 1) * (m + 1))
        for x in 1..<n {
            for y in 0..<m { sum[x * (m + 1) + y + 1] = sum[x * (m + 1) + y] + (differ(x, x - 1, y) ? 1 : 0) }
        }
        return sum
    }
    let lefts = edges(w, h) { x, o, y in far(x, y, o, y) && !far(x - 2, y, x - 3, y) }
    let rights = edges(w, h) { x, o, y in far(x, y, o, y) && !far(x + 1, y, x + 2, y) }
    let tops = edges(h, w) { y, o, x in far(x, y, x, o) && !far(x, y - 2, x, y - 3) }
    let feet = edges(h, w) { y, o, x in far(x, y, x, o) && !far(x, y + 1, x, y + 2) }
    var best: (Float, CGRect) = (0, r)
    for s in stride(from: max(side * 6 / 10, 8), through: min(side * 14 / 10, w - 2, h - 2), by: 1) {
        let c = s / 8
        let long = Float(s - 2 * c)  // round corners tell nothing
        for x in 1..<(w - s) {
            let l = x * (h + 1)
            let m = (x + s) * (h + 1)
            for y in 1..<(h - s) {
                let a = y + c
                let b = y + s - c
                let left = Float(lefts[l + b] - lefts[l + a]) / long
                let right = Float(rights[m + b] - rights[m + a]) / long
                guard left > 0.25 || right > 0.25 else { continue }
                let t = y * (w + 1)
                let u = (y + s) * (w + 1)
                let top = Float(tops[t + x + s - c] - tops[t + x + c]) / long
                let foot = Float(feet[u + x + s - c] - feet[u + x + c]) / long
                let sides = [left, right, top, foot].filter { $0 > 0.25 }
                guard sides.count > 2 else { continue }
                let all =
                    left + right + top + foot + 1.2 * Float(s) / Float(side) - 0.5
                    * Float(hypot(CGFloat(x) + CGFloat(s) / 2 - r.midX, CGFloat(y) + CGFloat(s) / 2 - r.midY))
                    / Float(side)
                // a frame inside the cover is a square too: the larger one
                if all > best.0 { best = (all, CGRect(x: x, y: y, width: s, height: s)) }
            }
        }
    }
    return best.1
}
/// The cover out of a picture of its window, r as Song.cover. A copy of 136 pixels: the window's picture is let go.
func coverOf(_ img: CGImage, _ r: CGRect) -> CGImage? {
    let W = CGFloat(img.width)
    let H = CGFloat(img.height)
    let said = CGRect(x: r.minX * W, y: r.minY * H, width: r.width * W, height: r.height * H)
    let area = said.insetBy(dx: -said.width * 0.375, dy: -said.height * 0.375).integral.intersection(
        CGRect(x: 0, y: 0, width: W, height: H))
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let k = min(112 / max(min(said.width, said.height), 1), 1)
    let w = Int(area.width * k)
    let h = Int(area.height * k)  // 112 pixels of a large player's cover are enough to find it
    guard w > 8, h > 8, let part = img.cropping(to: area) else { return nil }
    var px = [UInt8](repeating: 0, count: w * h * 4)
    px.withUnsafeMutableBytes {
        CGContext(
            data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(
                part, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    let near = CGRect(
        x: (said.minX - area.minX) * k, y: (said.minY - area.minY) * k, width: said.width * k, height: said.height * k)
    let f = coverBox(px, w, h, near)
    let b = CGRect(x: f.minX / k, y: f.minY / k, width: f.width / k, height: f.height / k).insetBy(
        dx: k < 1 ? 1 / k : 0, dy: k < 1 ? 1 / k : 0)
    let side = min(b.width, b.height)
    guard side > 4,
        let cut = part.cropping(to: CGRect(x: b.midX - side / 2, y: b.midY - side / 2, width: side, height: side)),
        let g = CGContext(
            data: nil, width: 136, height: 136, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    g.interpolationQuality = .high
    g.draw(cut, in: CGRect(x: 0, y: 0, width: 136, height: 136))
    return g.makeImage()
}

/// Tells when a process of the browser begins or ends to play: macOS says it the moment it happens, the look every
/// 2 s stays for what it does not say (a second page in a browser that plays already).
final class SoundWatch {
    private var heard: Set<AudioObjectID> = []
    private let queue = DispatchQueue(label: "chukki.sound"), tell: () -> Void
    private var list = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    init?(_ tell: @escaping () -> Void) {
        guard #available(macOS 14.2, *) else { return nil }
        self.tell = tell
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &list, queue) { [weak self] _, _ in
            self?.look()
            self?.say()
        }
        queue.async { self.look() }
    }
    /// A process that went takes its listener with it.
    @available(macOS 14.2, *) private func look() {
        let now = Set(audioProcesses())
        for id in now.subtracting(heard) {
            for sel in [kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyIsRunningInput] {
                var a = AudioObjectPropertyAddress(
                    mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain)
                AudioObjectAddPropertyListenerBlock(id, &a, queue) { [weak self] _, _ in self?.say() }
            }
        }
        heard = now
    }
    private func say() { DispatchQueue.main.async(execute: tell) }
}
@available(macOS 14.2, *) func audioProcesses() -> [AudioObjectID] {
    var a = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr, size > 0
    else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr
        ? ids : []
}

/// Chrome leaves the speaker in a web app's title after its sound ended (Spotify shows a speaker with no sound
/// sent). So a mark that outlived its sound tells nothing until the title changes, the song's slider moves, or the
/// sound goes on and no other window has it (lookMedia). old: the title at the moment the sound ended.
func webSounds(title: String, old: String?, moved: Bool) -> Bool { title != old || moved }

#if HOOKS
    func songCheck() {
        assert(
            !webSounds(title: "S \u{1F50A}", old: "S \u{1F50A}", moved: false)
                && webSounds(title: "Song \u{1F50A}", old: "S \u{1F50A}", moved: false)
                && webSounds(title: "S \u{1F50A}", old: nil, moved: false)
                && webSounds(title: "S \u{1F50A}", old: "S \u{1F50A}", moved: true), "an old speaker mark is no sound")
        assert(
            songIn("Spotify - Song \u{2022} Band \u{2013} Ana (Personal)", app: "Spotify", profile: "Ana (Personal)")
                == Song(title: "Song", by: "Band")
                && songIn("YouTube Music", app: "YouTube Music") == Song(title: "YouTube Music"),
            "a web app's window title"
        )
        assert(
            songIn("YouTube Music - Atma Rama | YouTube Music", app: "YouTube Music") == Song(title: "Atma Rama")
                && songIn("Atma Rama | YouTube Music", app: "YouTube Music") == Song(title: "Atma Rama"),
            "the app's name at the end too")
        assert(
            spotOf("1:24/3:45", 225_000, 0) == SongSpot(at: 84, of: 225, read: 0)
                && spotOf("1 Minutes 24 Seconds of 3 Minutes 45 Seconds", 225, 0)?.at == 84
                && spotOf("50", 200, 0)?.at == 50 && spotOf("25%", 200, 0)?.at == 50
                && spotOf("1:24", 225_000, 0)?.of == 225 && spotOf("soon", 200, 0) == nil && spotOf("", 200, 0) == nil
                && spotOf(5, 200, 0)?.at == 5, "a slider's words")
        assert(
            artistIn("Band \u{2022} Album \u{2022} 2024") == "Band" && artistIn("Band") == "Band", "the artist alone")
        let row = { (x: CGFloat, y: CGFloat, s: String) in (r: CGRect(x: x, y: y, width: 80, height: 16), s: s) }
        let bar = [
            row(90, 30, "0:29 / 3:26"), row(256, 14, "Song"), row(256, 36, "Ana"), row(300, 36, "& Ben"),
            row(350, 36, "\u{2022}"), row(366, 36, "Album"), row(900, 24, "Up next"),
        ]
        assert(
            songLines(bar).map { bar[$0.at].s == "Song" && $0.by == "Ana & Ben" } == true
                && songLines([bar[0], bar[6]]) == nil && songLines([]) == nil, "a song where the page names nothing")
        let page = CGRect(x: 0, y: 0, width: 500, height: 844)
        let rail = CGRect(x: 32, y: 619, width: 436, height: 4)
        let title = CGRect(x: 32, y: 535, width: 118, height: 30)
        let art = CGRect(x: 50, y: 110, width: 398, height: 398)
        let large = [
            (r: title, s: "Gulabi Sadi"), (r: CGRect(x: 32, y: 573, width: 120, height: 22), s: "Sanju Rathod"),
            (r: CGRect(x: 152, y: 573, width: 60, height: 22), s: "& G - SPXRK"),
            (r: CGRect(x: 32, y: 634, width: 24, height: 16), s: "0:07"),
        ]
        assert(
            songLines(large, gap: 40).map { $0.at == 0 && $0.by == "Sanju Rathod & G - SPXRK" } == true
                && coverOver(
                    title, rail, page,
                    [(page, false), (art, false), (CGRect(x: 60, y: 120, width: 30, height: 30), true)])
                    == art
                && coverOver(title, rail, page, []) == nil, "a player that fills its page")
        let post = [
            (r: CGRect(x: 170, y: 20, width: 90, height: 18), s: "Someone Else"),
            (r: CGRect(x: 234, y: 66, width: 144, height: 20), s: "Aaron"),
            (r: CGRect(x: 416, y: 66, width: 100, height: 20), s: "@a"),
            (r: CGRect(x: 190, y: 108, width: 890, height: 50), s: "Every\ntime"),
            (r: CGRect(x: 208, y: 762, width: 38, height: 20), s: "246 likes"),
        ]
        let shown = CGRect(x: 170, y: 184, width: 983, height: 553)
        assert(
            postWords(post, over: shown) == Song(title: "Every time", by: "Aaron")
                && postWords(post, over: shown.offsetBy(dx: 0, dy: 900)) == nil && postWords([], over: shown) == nil,
            "a video in a page of posts: the words over it")
        let five = [43, 133, 213, 350, 440].enumerated().map { i, x in
            CGRect(x: CGFloat(x), y: i == 2 ? 670 : 690, width: i == 2 ? 72 : 32, height: i == 2 ? 72 : 32)
        }
        assert(
            keysUnder(rail, five) == [1, 2, 3] && keysUnder(rail, []) == [nil, nil, nil],
            "its keys where the page names none")
        assert(
            plays("Pause") == true && plays("Play (k)") == false && plays("Play/Pause") == nil && plays("") == nil
                && plays("Wiedergabe") == nil, "the button tells whether it plays")
        assert(
            keyOf("Pause", []) == 1 && keyOf("Next (SHIFT+n)", []) == 2 && keyOf("Vorheriger", ["previous-button"]) == 0
                && keyOf("Play Song by Band", []) == nil && keyOf("", []) == nil, "a player's own buttons")
        // a red cover of 56 on a black bar, 7 lines over the place the page says
        var px = [UInt8](repeating: 0, count: 84 * 84 * 4)
        for y in 7..<63 { for x in 14..<70 { px[(y * 84 + x) * 4] = 200 } }
        let told = CGRect(x: 14, y: 14, width: 56, height: 56)
        assert(
            coverBox(px, 84, 84, told) == CGRect(x: 14, y: 7, width: 56, height: 56)
                && coverBox([UInt8](repeating: 0, count: 84 * 84 * 4), 84, 84, told) == told
                && coverBox([UInt8](repeating: 90, count: 84 * 84 * 4), 84, 84, told) == told,
            "the whole cover, and the page's word where it cannot be seen")
        /// The user's two covers, drawn: in a box of 62 at 14, 14, a cover whose lower part is as black as the bar,
        /// 12 points too high; and one that fills its page, on a gradient, in a box that is higher than it. And the
        /// words beside it.
        for (ground, foot, cover) in [
            (false, 34, CGRect(x: 17, y: 6, width: 56, height: 56)),
            (true, 60, CGRect(x: 14, y: 20, width: 60, height: 60)),
            (true, 56, CGRect(x: 20, y: 14, width: 48, height: 48)),
        ] {
            var px = [UInt8](repeating: 0, count: 96 * 96 * 4)
            for y in 0..<96 {
                for x in 0..<96 {
                    let i = (y * 96 + x) * 4
                    if ground {
                        px[i] = UInt8(40 + y / 3)
                        px[i + 1] = UInt8(30 + x / 4)
                    }
                    if cover.contains(CGPoint(x: x, y: y)), y - Int(cover.minY) < foot {
                        px[i + 2] = UInt8(150 + (x * 7 + y * 13) % 60)
                        if (x / 9 + y / 7) % 3 == 0 { px[i] = 200 }
                    } else if x > 82, y % 9 < 5 {
                        px[i] = 230
                        px[i + 1] = 230
                        px[i + 2] = 230
                    }
                }
            }
            let b = coverBox(px, 96, 96, CGRect(x: 14, y: 14, width: 62, height: ground ? 66 : 62))
            assert(
                abs(b.minX - cover.minX) <= 1 && abs(b.minY - cover.minY) <= 1 && abs(b.width - cover.width) <= 1,
                "the whole cover: \(b), not \(cover)")
        }
        let s = SongSpot(at: 10, of: 200, read: 100)
        assert(
            s.part(110) == 0.1 && s.part(999) == 1 && s.part(50) == 0.05
                && SongSpot(at: 14, of: 200, read: 105).after(s) == s
                && SongSpot(at: 90, of: 200, read: 105).after(s).at == 90
                && SongSpot(at: 15, of: 90, read: 105).after(s).of == 90,
            "the place in the song goes with the clock, and jumps only when the player did")
        assert(
            spotIn(5000, 200_000, 0) == SongSpot(at: 5, of: 200, read: 0) && spotIn(5, 200, 0)?.at == 5
                && spotIn(9, 0, 0) == nil && spotIn(.nan, 9, 0) == nil
                && spotSaid(["Duration": 200_000, "Playback Position": 12.5], new: false)?.at == 12.5
                && spotSaid(["Total Time": 200_000], new: false) == nil
                && spotSaid(["Total Time": 200_000], new: true)?.at == 0, "what players say of it")
    }
#endif
