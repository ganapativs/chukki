// What a web app's player says it plays: the song, the artist and where its cover lies in the window
// (PlayBar.swift). Spotify writes the song into its window's title; YouTube Music writes it only into the player at
// the foot of its page. So that strip of the page is read, and nothing above it: only of a web app that sounds,
// once per song, off the main thread. The cover is cut from the window's own picture at the place the page gives;
// nothing is fetched from the net. A browser window's pages are never read: a client that reads a page makes Chrome
// keep its page tree for every tab until it quits (chrome_browser_application_mac.mm).
import AppKit
import CoreAudio
import ImageIO
import ScreenCaptureKit

/// Where the song is: at seconds of `of` when it was read, and on with the clock from there.
struct SongSpot: Equatable {
    var at: Double, of: Double, read: Double
    var timed: Bool { of != 100 }  // a slider of 0 to 100 says a part, no time
    // a part does not grow by 1 a second: Wikimedia's line ran 20 s ahead of its film
    func part(_ now: Double) -> CGFloat {
        guard of.isFinite, of > 0, at.isFinite, read.isFinite, now.isFinite else { return 0 }
        return CGFloat(min(max(at + (timed ? max(now - read, 0) : 0), 0) / of, 1))
    }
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

/// Preserves a real song title when a transient AX walk returns no player name and the window title is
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
    private var suspended = false
    private var dirtyWhileSuspended = false
    private var fetchPending = false
    private var fetchGen: UInt64 = 0
    private var lastArtHash = 0
    private var lastArtBytes = 0
    private var lastArtImage: CGImage?
    private var observers: [NSObjectProtocol] = []
    private var onUpdate: ((NowPlayingSnapshot) -> Void)?

    private typealias RegFn = @convention(c) (DispatchQueue) -> Void
    private typealias UnregFn = @convention(c) () -> Void
    private typealias InfoFn = @convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void
    private typealias ClientFn = @convention(c) (DispatchQueue, @escaping (AnyObject?) -> Void) -> Void
    private typealias PidFn = @convention(c) (AnyObject) -> Int32
    private typealias BundleFn = @convention(c) (AnyObject) -> CFString?

    private var regFn: RegFn?
    private var unregFn: UnregFn?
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
        if let s = dlsym(h, "MRMediaRemoteUnregisterForNowPlayingNotifications") {
            unregFn = unsafeBitCast(s, to: UnregFn.self)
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
            let token = nc.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { [weak self] _ in
                self?.scheduleFetch()
            }
            observers.append(token)
        }
        fetch()
    }

    func stop() {
        let nc = NotificationCenter.default
        for token in observers { nc.removeObserver(token) }
        observers.removeAll()
        if started { unregFn?() }
        onUpdate = nil
        started = false
        queue.async { [weak self] in
            guard let self else { return }
            self.suspended = false
            self.dirtyWhileSuspended = false
            self.fetchPending = false
            self.fetchGen &+= 1
            self.lastArtHash = 0
            self.lastArtBytes = 0
            self.lastArtImage = nil
        }
    }

    /// Suspends MediaRemote IPC and artwork decoding while Chukki is out of sight, marking state dirty so returning
    /// to sight triggers one immediate fetch.
    func setSuspended(_ away: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            let was = self.suspended
            self.suspended = away
            if was, !away, self.dirtyWhileSuspended {
                self.dirtyWhileSuspended = false
                self.fetchOnQueue()
            }
        }
    }

    func fetchIfDirty() {
        queue.async { [weak self] in
            guard let self, !self.suspended, self.dirtyWhileSuspended else { return }
            self.dirtyWhileSuspended = false
            self.fetchOnQueue()
        }
    }

    /// Coalesces rapid bursts of MediaRemote notifications during track transitions into a single IPC fetch.
    private func scheduleFetch() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.suspended || isCanvasMediaAway() {
                self.dirtyWhileSuspended = true
                return
            }
            guard !self.fetchPending else { return }
            self.fetchPending = true
            self.queue.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let self else { return }
                self.fetchPending = false
                if self.suspended || isCanvasMediaAway() {
                    self.dirtyWhileSuspended = true
                    return
                }
                self.fetchOnQueue()
            }
        }
    }

    func fetch() {
        queue.async { [weak self] in self?.fetchOnQueue() }
    }

    private func fetchOnQueue() {
        if self.suspended || isCanvasMediaAway() {
            self.dirtyWhileSuspended = true
            return
        }
        guard let infoFn, let clientFn else { return }
        fetchGen &+= 1
        let gen = fetchGen
        clientFn(queue) { [weak self] client in
            guard let self, self.fetchGen == gen, let client else { return }
            let pid = self.pidFn?(client) ?? 0
            let bundle = (self.bundleFn?(client) as String?)
            infoFn(self.queue) { [weak self] info in
                guard let self, self.fetchGen == gen else { return }
                guard let title = info["kMRMediaRemoteNowPlayingInfoTitle"] as? String, !title.isEmpty else {
                    let cleared = NowPlayingSnapshot(
                        pid: pid, bundleID: bundle, title: "", artist: "", duration: 0, elapsed: 0, rate: 0,
                        isPlaying: false, artHash: 0, art: nil, receivedAt: CACurrentMediaTime())
                    DispatchQueue.main.async { [weak self] in self?.onUpdate?(cleared) }
                    return
                }
                let artist = (info["kMRMediaRemoteNowPlayingInfoArtist"] as? String) ?? ""
                let rawDuration = (info["kMRMediaRemoteNowPlayingInfoDuration"] as? NSNumber)?.doubleValue ?? 0
                let rawElapsed = (info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? NSNumber)?.doubleValue ?? 0
                let rawRate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue ?? 0
                let duration = rawDuration.isFinite && rawDuration > 0 ? rawDuration : 0
                var elapsed = rawElapsed.isFinite && rawElapsed >= 0 ? rawElapsed : 0
                let rate = rawRate.isFinite && rawRate >= 0 ? rawRate : 0
                if rate > 0, let ts = info["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date {
                    let dt = Date().timeIntervalSince(ts)
                    if dt.isFinite, dt > 0, dt < 3600 { elapsed += dt * rate }
                }
                if duration > 0 { elapsed = min(max(elapsed, 0), duration) }
                let artData = info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data
                let artHash = artData?.hashValue ?? 0
                let artBytes = artData?.count ?? 0
                let art: CGImage?
                if artHash != 0, artHash == self.lastArtHash, artBytes == self.lastArtBytes,
                    let cached = self.lastArtImage
                {
                    art = cached
                } else if let data = artData, let src = CGImageSourceCreateWithData(data as CFData, nil),
                    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
                {
                    let sq = NativeMusicBridge.squareCover(from: img) ?? img
                    self.lastArtHash = artHash
                    self.lastArtBytes = artBytes
                    self.lastArtImage = sq
                    art = sq
                } else {
                    art = nil
                }
                let snap = NowPlayingSnapshot(
                    pid: pid, bundleID: bundle, title: title, artist: artist, duration: duration, elapsed: elapsed,
                    rate: rate, isPlaying: rate > 0.01, artHash: artHash, art: art,
                    receivedAt: CACurrentMediaTime())
                DispatchQueue.main.async {
                    guard !Tile.quitting else { return }
                    self.onUpdate?(snap)
                }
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
/// True for channel/video stats and UI metadata labels (e.g. "55.3K subscribers", "1.2M views", "3.4K watching",
/// "2 years ago", "Subscribe") or bare metric numbers that must never be accepted as a song title or artist.
func isMetadataStatLine(_ s: String) -> Bool {
    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return true }
    let lower = trimmed.lowercased()
    let tokens = lower.split { !$0.isLetter && !$0.isNumber }
    let statWords: Set<String> = [
        "subscriber", "subscribers", "view", "views", "watching", "like", "likes",
        "comment", "comments", "follower", "followers", "ago", "subscribe", "subscribed",
        "follow", "following", "share", "download", "save", "clip", "join", "remix",
    ]
    // Short action labels exact-matched or combined with metric numbers.
    if tokens.count == 1, let only = tokens.first, statWords.contains(String(only)) { return true }
    if tokens.count <= 4,
        tokens.contains(where: { statWords.contains(String($0)) }),
        tokens.contains(where: { tok in tok.contains(where: \.isNumber) })
            || ["ago", "subscribe", "subscribed", "follow", "following"].contains(where: {
                tokens.contains($0[...])
            })
    {
        return true
    }
    // Reject bare numeric / abbreviated metric / timestamp strings (e.g. "55.3K", "1,234", "3:45").
    let hasWordLetter = tokens.contains { tok in
        let letters = tok.filter(\.isLetter)
        if letters.isEmpty { return false }
        if letters.count == 1, "kmb".contains(letters), tok.contains(where: \.isNumber) { return false }
        return true
    }
    return !hasWordLetter
}

/// Extracts the channel name from already-walked footer text lines when a stacked pair has a `"subscriber"` stat
/// line below a real name (0 extra AX IPC). Ignores unrelated pairs like `"55K views • 2 years ago"`.
func channelNameFromStats(_ lines: [(r: CGRect, s: String)], gap: CGFloat = 20) -> String? {
    for b in lines.indices {
        let lower = lines[b].s.lowercased()
        guard lower.contains("subscriber") else { continue }
        let upper = lines.indices.filter { a in
            a != b && !isMetadataStatLine(lines[a].s) && abs(lines[b].r.minX - lines[a].r.minX) < 12
                && lines[b].r.midY > lines[a].r.maxY - 2 && lines[b].r.minY < lines[a].r.maxY + gap
        }.min { abs(lines[$0].r.maxY - lines[b].r.minY) < abs(lines[$1].r.maxY - lines[b].r.minY) }
        if let u = upper {
            return lines[u].s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    return nil
}

/// True when `title` only names the bare app (e.g. `"YouTube Music"`, `"Spotify - Web Player"`).
func isBareAppTitle(_ title: String, app: String?) -> Bool {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !t.isEmpty else { return true }
    guard let app = app?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !app.isEmpty else {
        return false
    }
    return t == app || t.hasPrefix(app + " -") || t.hasPrefix(app + " \u{2013}") || t.contains("web player")
}

/// The song in a player's words alone, where the page names nothing. For a next song in YouTube Music the slider
/// was found but the names of its parts were not. Two lines of text, one under the other from the same left edge:
/// the one most to the left, and of the lower line all words up to its first dot. nil: no such pair.
func songLines(_ l: [(r: CGRect, s: String)], gap: CGFloat = 16) -> (at: Int, by: String)? {
    let word = { (s: String) in s.contains(where: \.isLetter) }
    let pairs = l.indices.filter { word(l[$0].s) && !isMetadataStatLine(l[$0].s) }.compactMap { a in
        l.indices.first { b in
            a != b && word(l[b].s) && !isMetadataStatLine(l[b].s) && abs(l[b].r.minX - l[a].r.minX) < 6
                && l[b].r.midY > l[a].r.maxY - 2 && l[b].r.minY < l[a].r.maxY + gap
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
    // (tests/players.sh moves). Never write `false` while VoiceOver is enabled so browser AX stays intact.
    opened[pid] = t
    let seq: [CFBoolean] =
        isVoiceOverEnabledCached()
        ? [kCFBooleanTrue, kCFBooleanTrue]
        : [kCFBooleanTrue, kCFBooleanTrue, kCFBooleanFalse]
    for on in seq {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, on)
    }
    return true
}
private var cleanedBrowserPIDs: Set<pid_t> = []
/// Clears any stale AXEnhancedUserInterface flag once per non-web Chromium browser PID only when it is
/// actually set to `true` (never while VoiceOver is active), guaranteeing zero writes on clean browsers.
func ensureBrowserAXClean(_ pid: pid_t, isWeb: Bool) {
    guard !isWeb, pid > 1, !isVoiceOverEnabledCached() else { return }
    openLock.lock()
    let shouldCheck = opened[pid] == nil && cleanedBrowserPIDs.insert(pid).inserted
    openLock.unlock()
    guard shouldCheck else { return }
    let app = AXUIElementCreateApplication(pid)
    guard axBool(app, "AXEnhancedUserInterface") else { return }
    AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
}
func closeKeys() {
    openLock.lock()
    defer { openLock.unlock() }
    if !isVoiceOverEnabledCached() {
        for p in opened.keys {
            AXUIElementSetAttributeValue(
                AXUIElementCreateApplication(p), "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }
    }
    opened = [:]
    cleanedBrowserPIDs = []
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
let playerWalkMaxElements = 400
let playerWalkMaxSeconds = 0.12
private typealias PlayerWalkResult = (
    song: Song, name: AXUIElement?, words: String, asked: Int, slider: AXUIElement?, keys: [AXUIElement?]
)
private let playerWalkCacheLock = NSLock()
private var playerWalkCache: [String: (at: Double, result: PlayerWalkResult)] = [:]

/// The player in the last 110 points of a web app's window. name: the element that names the song, and its words,
/// to ask again with one question. asked: how many elements it took. keys: its own buttons (keyOf).
func playerIn(
    _ w: AXUIElement, maxElements: Int = playerWalkMaxElements, maxSeconds: Double = playerWalkMaxSeconds,
    mediaQuiet: Bool = false
) -> (
    song: Song, name: AXUIElement?, words: String, asked: Int, slider: AXUIElement?, keys: [AXUIElement?]
) {
    var keys: [AXUIElement?] = [nil, nil, nil]
    guard !mediaQuiet else { return (Song(), nil, "", 0, nil, keys) }
    var pid: pid_t = 0
    AXUIElementGetPid(w, &pid)
    let winTitle = axString(w, kAXTitleAttribute) ?? ""
    let cacheKey = pid > 0 && !winTitle.isEmpty ? "\(pid)|\(winTitle)" : nil
    let t0 = CACurrentMediaTime()
    if let cacheKey {
        playerWalkCacheLock.lock()
        let hit = playerWalkCache[cacheKey]
        playerWalkCacheLock.unlock()
        if let hit, t0 - hit.at < 1.5 { return hit.result }
    }
    guard let f = axFrame(w), f.width > 100, f.height > 200 else { return (Song(), nil, "", 0, nil, keys) }
    // Scope horizontally to the web content area so vertical-tab sidebars (Brave, Edge, Dia, Firefox, Safari)
    // never bleed into player cover or title detection.
    let webFrame: CGRect = {
        if let pf = pageIn(w).flatMap(axFrame) {
            let hit = pf.intersection(f)
            if !hit.isNull, hit.width >= 160, hit.height >= 120 { return hit }
        }
        return f
    }()
    let strip = CGRect(x: webFrame.minX, y: webFrame.maxY - 112, width: webFrame.width, height: 112)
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
    var sliderInStrip = false
    // the song's slider is the widest, the loudness's is short. Spotify's are 1 point wide: the box around one
    // counts (the second of each pair)
    var wide: CGFloat = 120
    // what stands in the strip: roles, boxes and the page's names for them, no words
    var trace: [(String, CGRect, [String])] = []
    // Bounded walk (400 elements / 120 ms) with landmark early-stop so heavy streaming DOMs never stall AX.
    while !near.isEmpty || at < q.count, i < maxElements, CACurrentMediaTime() - t0 < maxSeconds {
        if name != nil, keys[1] != nil, slider != nil || !song.by.isEmpty, near.isEmpty || !covers.isEmpty { break }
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
            sliderInStrip = foot || (!r.isEmpty && r.minY >= strip.minY - 8)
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
    var footerSaid: [(CGRect, AXUIElement, String)]?
    if name == nil, slider != nil {
        let said = lines.filter { axString($0.1, kAXRoleAttribute) == kAXStaticTextRole }.prefix(40).map {
            ($0.0, $0.1, axWords($0.1))
        }
        footerSaid = said
        // Only match stacked footer `(title, artist)` lines when the slider itself sits inside the bottom strip;
        // on YouTube watch pages the video scrubber sits above `strip` while the channel row sits inside it.
        if sliderInStrip, let p = songLines(said.map { ($0.0, $0.2) }) {
            song.title = said[p.at].2
            song.by = p.by
            name = said[p.at].1
            words = said[p.at].2
            title = said[p.at].0
        }
    }
    if name == nil, let s = slider, let r = axFrame(s), r.width > 120, r.minY < strip.minY,
        let p = playerAround(s, r, f, aboveSliderOnly: true)
    {
        return (p.song, p.name, p.song.title, i + p.asked, s, p.keys)
    }
    if name == nil, song.by.isEmpty {
        let saidPairs =
            footerSaid.map { $0.map { ($0.0, $0.2) } }
            ?? lines.filter { axString($0.1, kAXRoleAttribute) == kAXStaticTextRole }.prefix(40).map {
                ($0.0, axWords($0.1))
            }
        if let ch = channelNameFromStats(saidPairs) {
            song.by = ch
        }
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
                log(
                    "song: \(i) elements, name \(n), in the strip of \(Int(f.width)) x \(Int(f.height)): \(hooks ? s : "")"
                )
            }
        }  // asked from three queues
    }
    var byRect = CGRect.null
    if name != nil, song.by.isEmpty,
        let l = lines.first(where: {
            abs($0.0.minX - title.minX) < 6 && $0.0.midY > title.maxY && $0.0.minY < title.maxY + 16
        })
    {
        let candidate = artistIn(axWords(l.1))
        if !isMetadataStatLine(candidate) {
            song.by = candidate
            byRect = l.0
        }
    }  // the line under the title
    // A page may hide its cover from readers (alt=""): then it is the box at the title's left inside the web area,
    // never inside a vertical-tab sidebar.
    let beside = squares.filter {
        $0.minX >= webFrame.minX - 4 && $0.minX < title.minX + 20 && $0.maxX > title.minX - 40
            // Spotify names the whole box, its cover in it
            && $0.minY < title.maxY && $0.maxY > title.minY
    }.max { $0.height < $1.height }
    let webCovers = covers.filter { $0.0.minX >= webFrame.minX - 4 }
    let fallbackCover: CGRect? =
        title.isNull || title.minX - webFrame.minX < 60
        ? nil
        : {
            let coverY =
                byRect.isNull
                ? max(webFrame.minY, title.minY - 2)
                : max(webFrame.minY, (title.minY + byRect.maxY) / 2 - 20)
            return CGRect(x: title.minX - 56, y: coverY, width: 40, height: 40)
        }()
    // A page of posts has pictures at its foot too, and no song
    if name != nil,
        let r = webCovers.filter(\.1).first?.0 ?? beside ?? webCovers.min(by: { $0.0.minX < $1.0.minX })?.0
            ?? fallbackCover
    {
        song.cover = CGRect(
            x: (r.minX - f.minX) / f.width, y: (r.minY - f.minY) / f.height, width: r.width / f.width,
            height: r.height / f.height)
    }
    let out: PlayerWalkResult = (song, name, words, i, slider, keys)
    if let cacheKey, name != nil {
        playerWalkCacheLock.lock()
        if playerWalkCache.count >= 8 { playerWalkCache.removeAll(keepingCapacity: true) }
        playerWalkCache[cacheKey] = (CACurrentMediaTime(), out)
        playerWalkCacheLock.unlock()
    }
    return out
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
func playerAround(_ slider: AXUIElement, _ r: CGRect, _ f: CGRect, aboveSliderOnly: Bool = false) -> (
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
            if role == kAXStaticTextRole, b.width > 1, near.contains(b),
                !aboveSliderOnly || b.maxY <= r.minY + 12
            {
                lines.append((b, n, axWords(n)))
            }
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
        }()  // ponytail: its place in the page where the page does not tell it; coverBox finds the edges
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
    let readMax = { () -> Double? in
        let v = axValues(e, [kAXMaxValueAttribute])[0]
        return (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init)
    }
    stirPage(page)
    usleep(15_000)
    var maxValue = readMax()
    if (maxValue ?? 0) <= 0 {
        for _ in 0..<4 where still() {
            usleep(40_000)
            stirPage(page)
            maxValue = readMax()
            if (maxValue ?? 0) > 0 { break }
        }
    }
    guard let most = maxValue, most > 0 else { return false }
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

/// 2x Retina pixel dimension for PlayBar covers (80 pt max display * 2x = 160 px).
let retinaCoverPixels = 160

/// Computes the uncropped browser window sub-rectangle inside a captured `CGImage` (top-down pixel coordinates),
/// accounting for stage-region padding (`region` larger than `tileSize`) and `CALayer.contentsRect` crops caused by
/// transient status bubbles or popup menus (`grown`).
func windowSubRectInImage(
    imageWidth: Int, imageHeight: Int, tileSize: CGSize, contentsRect: CGRect, region: CGRect?, grown: Bool,
    fromStageRegion: Bool = false, desktopIndependent: Bool = false, windowOriginInRegion: CGPoint = .zero
) -> CGRect {
    let W = CGFloat(imageWidth)
    let H = CGFloat(imageHeight)
    let full = CGRect(x: 0, y: 0, width: W, height: H)
    guard W >= 16, H >= 16, !desktopIndependent else { return full }
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    // 1. If `contentsRect` actively crops a grown frame (CALayer uses bottom-up y; CGImage uses top-down y),
    // map the window sub-rect directly when `img` matches the grown aspect or `grown` is true.
    let crHit = contentsRect.intersection(unit)
    let hasCrop =
        !crHit.isNull && crHit.width >= 0.05 && crHit.height >= 0.05
        && (abs(crHit.minX) > 0.002 || abs(crHit.minY) > 0.002 || abs(crHit.width - 1) > 0.002
            || abs(crHit.height - 1) > 0.002)
    if hasCrop, grown || (region == nil && !fromStageRegion) {
        let sub = CGRect(
            x: crHit.minX * W,
            y: (1 - crHit.maxY) * H,
            width: crHit.width * W,
            height: crHit.height * H
        ).intersection(full)
        if sub.width >= 16, sub.height >= 16 { return sub }
    }

    // 2. If `img` was captured from the tile's stage region (`region.size` > `tileSize`), map the window using its
    // origin inside the stage region (zero for top-left slots, offset for Split right-half or padded slots).
    if let reg = region, reg.width >= tileSize.width + 2 || reg.height >= tileSize.height + 2,
        tileSize.width >= 60, tileSize.height >= 60
    {
        let imgAspect = W / H
        let regAspect = reg.width / max(reg.height, 1)
        let tileAspect = tileSize.width / max(tileSize.height, 1)
        if fromStageRegion || abs(imgAspect - regAspect) + 0.01 < abs(imgAspect - tileAspect) {
            let sub = CGRect(
                x: max(0, (windowOriginInRegion.x / max(reg.width, 1)) * W),
                y: max(0, (windowOriginInRegion.y / max(reg.height, 1)) * H),
                width: min(W, (tileSize.width / reg.width) * W),
                height: min(H, (tileSize.height / reg.height) * H)
            ).intersection(full)
            if sub.width >= 16, sub.height >= 16 { return sub }
        }
    }
    return full
}

/// True when a wide/tall container's outer 15% strips both contain real image detail (a full-bleed 16:9 thumbnail)
/// rather than a uniform pillarboxed background around a centered square cover.
private func outerStripsHaveDetail(_ px: [UInt8], _ w: Int, _ h: Int, _ r: CGRect) -> Bool {
    let clamped = r.intersection(CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
    guard !clamped.isNull, clamped.width >= 16, clamped.height >= 16 else { return false }
    func stripHasDetail(x0: Int, x1: Int, y0: Int, y1: Int) -> Bool {
        let sx0 = max(0, min(x0, w - 1))
        let sx1 = max(sx0 + 1, min(x1, w))
        let sy0 = max(0, min(y0, h - 1))
        let sy1 = max(sy0 + 1, min(y1, h))
        var diffs = 0
        var total = 0
        var minLuma = 255
        var maxLuma = 0
        for y in sy0..<sy1 {
            for x in sx0..<sx1 {
                let i = (y * w + x) * 4
                let luma = (Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 3
                if luma < minLuma { minLuma = luma }
                if luma > maxLuma { maxLuma = luma }
                if x + 1 < sx1 {
                    let j = i + 4
                    total += 1
                    if abs(Int(px[i]) - Int(px[j])) > 10 || abs(Int(px[i + 1]) - Int(px[j + 1])) > 10
                        || abs(Int(px[i + 2]) - Int(px[j + 2])) > 10
                    {
                        diffs += 1
                    }
                }
            }
        }
        return (total > 0 && Float(diffs) / Float(total) > 0.04) || (maxLuma - minLuma > 32)
    }
    if clamped.width > clamped.height {
        let stripW = max(2, Int((clamped.width * 0.15).rounded()))
        let left = stripHasDetail(
            x0: Int(clamped.minX), x1: Int(clamped.minX) + stripW, y0: Int(clamped.minY), y1: Int(clamped.maxY))
        let right = stripHasDetail(
            x0: Int(clamped.maxX) - stripW, x1: Int(clamped.maxX), y0: Int(clamped.minY), y1: Int(clamped.maxY))
        return left && right
    } else {
        let stripH = max(2, Int((clamped.height * 0.15).rounded()))
        let top = stripHasDetail(
            x0: Int(clamped.minX), x1: Int(clamped.maxX), y0: Int(clamped.minY), y1: Int(clamped.minY) + stripH)
        let bot = stripHasDetail(
            x0: Int(clamped.minX), x1: Int(clamped.maxX), y0: Int(clamped.maxY) - stripH, y1: Int(clamped.maxY))
        return top && bot
    }
}

/// True when `img` is nearly uniform/blank (e.g. mid-crossfade skeleton or solid placeholder frame).
func isMostlyUniformImage(_ img: CGImage) -> Bool {
    let grid = 16
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    var px = [UInt8](repeating: 0, count: grid * grid * 4)
    guard
        let ctx = px.withUnsafeMutableBytes({
            CGContext(
                data: $0.baseAddress, width: grid, height: grid, bitsPerComponent: 8, bytesPerRow: grid * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        })
    else { return false }
    ctx.interpolationQuality = .low
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: grid, height: grid))
    let r0 = Int(px[0])
    let g0 = Int(px[1])
    let b0 = Int(px[2])
    var matching = 0
    let total = grid * grid
    for i in 0..<total {
        let o = i * 4
        if abs(Int(px[o]) - r0) <= 10 && abs(Int(px[o + 1]) - g0) <= 10 && abs(Int(px[o + 2]) - b0) <= 10 {
            matching += 1
        }
    }
    return Float(matching) / Float(total) > 0.95
}

/// Where the cover really lies in a picture of its surroundings (w by h, 4 bytes a pixel, y down), r being where
/// the page says: often the box around it (including 16:9 thumbnail containers around a square cover), some points off.
/// A cover is a square, so it is looked for as one: of all squares about as large as r's shorter side, the one whose
/// four sides stand out most from what is beside them. Three sides are enough (a cover with a black foot on a black bar
/// has no more), and the ground may be a gradient. Nothing stands out: the page's centered square.
func coverBox(_ px: [UInt8], _ w: Int, _ h: Int, _ r: CGRect) -> CGRect {
    let side = Int(min(r.width, r.height))
    let wideContainer = max(r.width, r.height) >= CGFloat(side) * 1.4
    let fallbackSquare =
        wideContainer
        ? CGRect(
            x: r.midX - CGFloat(side) / 2, y: r.midY - CGFloat(side) / 2, width: CGFloat(side), height: CGFloat(side))
        : r
    guard w > 8, h > 8, side > 8, px.count >= w * h * 4, max(r.width, r.height) < CGFloat(side) * 2.15 else {
        return fallbackSquare
    }
    // Full-bleed 16:9 thumbnails fill both outer 15% strips with image detail: center-crop instead of drifting onto
    // internal image texture edges.
    if wideContainer, outerStripsHaveDetail(px, w, h, r) {
        return fallbackSquare
    }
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
    var best: (Float, CGRect) = (wideContainer ? 2.2 : 0, fallbackSquare)
    let sizeStep = (max(w, h) > 96 && side > 64) ? 2 : 1
    let posStep = (max(w, h) > 120 && side > 80) ? 2 : 1
    let maxShift = CGFloat(side) * 0.35
    for s in stride(from: max(side * 6 / 10, 8), through: min(side * 11 / 10, w - 2, h - 2), by: sizeStep) {
        let c = s / 8
        let long = Float(s - 2 * c)  // round corners tell nothing
        let sizeBonus = 1.2 * min(Float(s) / Float(side), 1.0)
        for x in stride(from: 1, to: w - s, by: posStep) {
            let l = x * (h + 1)
            let m = (x + s) * (h + 1)
            for y in stride(from: 1, to: h - s, by: posStep) {
                let shift = hypot(CGFloat(x) + CGFloat(s) / 2 - r.midX, CGFloat(y) + CGFloat(s) / 2 - r.midY)
                guard shift <= maxShift else { continue }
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
                let all = left + right + top + foot + sizeBonus - 0.8 * Float(shift) / Float(side)
                // a frame inside the cover is a square too: the larger one
                if all > best.0 { best = (all, CGRect(x: x, y: y, width: s, height: s)) }
            }
        }
    }
    return best.1
}

/// Cuts a centered, unclipped 160x160 (2x Retina) cover out of `img`, mapping `r` (`Song.cover` in normalized window
/// coordinates) inside `winSub` so stage-region padding, status bubbles, and sidebars never half-clip the cover.
func coverOf(_ img: CGImage, _ r: CGRect, in winSub: CGRect? = nil) -> CGImage? {
    let full = CGRect(x: 0, y: 0, width: CGFloat(img.width), height: CGFloat(img.height))
    let win =
        (winSub?.intersection(full)).flatMap { !$0.isNull && $0.width >= 16 && $0.height >= 16 ? $0 : nil } ?? full
    let said = CGRect(
        x: win.minX + r.minX * win.width,
        y: win.minY + r.minY * win.height,
        width: r.width * win.width,
        height: r.height * win.height
    )
    let padX = max(said.width * 0.375, 6)
    let padY = max(said.height * 0.375, 6)
    let area = said.insetBy(dx: -padX, dy: -padY).integral.intersection(win)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let k = min(160 / max(min(said.width, said.height), 1), 1)
    let w = Int((area.width * k).rounded())
    let h = Int((area.height * k).rounded())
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
    let partBounds = CGRect(x: 0, y: 0, width: CGFloat(part.width), height: CGFloat(part.height))
    let side = min(b.width, b.height, partBounds.width, partBounds.height)
    guard side > 4 else { return nil }
    // Clamp the square crop inside `partBounds` so covers flush against a window edge or sidebar are never half-cut.
    let cx = min(max(0, (b.midX - side / 2).rounded()), max(0, partBounds.width - side))
    let cy = min(max(0, (b.midY - side / 2).rounded()), max(0, partBounds.height - side))
    let cropRect = CGRect(x: cx, y: cy, width: side.rounded(), height: side.rounded()).intersection(partBounds)
    guard cropRect.width > 4, cropRect.height > 4,
        let cut = part.cropping(to: cropRect),
        let g = CGContext(
            data: nil, width: retinaCoverPixels, height: retinaCoverPixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    g.interpolationQuality = .high
    g.draw(cut, in: CGRect(x: 0, y: 0, width: retinaCoverPixels, height: retinaCoverPixels))
    return g.makeImage()
}

/// Live CoreAudio per-process snapshot entry (macOS 14.2+), mapping helper PIDs directly to their owning browser PID.
struct AudioProcessEntry {
    let objectID: AudioObjectID
    let pid: pid_t
    let hostPID: pid_t
    let bundleID: String?
    let hostBundleID: String?
    var output: Bool
    var input: Bool
}

/// Watches CoreAudio `kAudioHardwarePropertyProcessObjectList` and per-process output/input listeners so Chukki knows
/// the exact browser or native-player PID outputting or recording audio within < 15 ms, before any tab title updates.
final class SoundWatch {
    private var listeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var seenObjects: Set<AudioObjectID> = []
    /// macOS sends no notice when kAudioProcessPropertyIsRunningOutput changes: it can only be read. These change with
    /// it within 5 ms: IsRunning, and the devices, for a start of sound in a process that already hears the microphone.
    static let told: [AudioObjectPropertyAddress] = {
        guard #available(macOS 14.2, *) else { return [] }
        return [
            (kAudioProcessPropertyIsRunning, kAudioObjectPropertyScopeGlobal),
            (kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput),
            (kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput),
        ].map { AudioObjectPropertyAddress(mSelector: $0.0, mScope: $0.1, mElement: kAudioObjectPropertyElementMain) }
    }()
    private var sysBlock: AudioObjectPropertyListenerBlock?
    private var stopped = false
    private let queue = DispatchQueue(label: "chukki.sound", qos: .utility)
    private static let pidCacheLock = NSLock()
    fileprivate static var pidCache: [pid_t: (hostPID: pid_t, bundleID: String?, hostBundleID: String?, at: Double)] =
        [:]
    private let tell: () -> Void
    private var sayPending = false
    private var list = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    init?(_ tell: @escaping () -> Void) {
        guard #available(macOS 14.2, *) else { return nil }
        self.tell = tell
        // Register the CoreAudio HAL listener on SoundWatch's own utility queue so launch never stalls on main.
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                // Only wake media inspection when a tracked browser or native music player enters/leaves CoreAudio.
                if self?.look() == true { self?.say() }
            }
            if AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &self.list, self.queue, block) == noErr
            {
                self.sysBlock = block
            }
            _ = self.look()
        }
    }

    /// Another browser was turned on: its audio process may be there already.
    func lookAgain() {
        guard #available(macOS 14.2, *) else { return }
        queue.async { [weak self] in
            self?.seenObjects.removeAll()
            _ = self?.look()
        }
    }
    func stop() {
        guard #available(macOS 14.2, *) else { return }
        queue.async { [weak self] in
            self?.removeAllListenersOnQueue()
        }
    }

    @available(macOS 14.2, *) private func removeAllListenersOnQueue() {
        guard !stopped else { return }
        stopped = true
        sayPending = false
        if let sysBlock {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &list, queue, sysBlock)
            self.sysBlock = nil
        }
        for (id, block) in listeners { unhear(id, block) }
        listeners.removeAll()
        seenObjects.removeAll()
    }

    deinit {
        if #available(macOS 14.2, *) {
            // Safe in deinit: no other strong references exist; remove any listeners not already torn down by stop().
            removeAllListenersOnQueue()
        }
    }

    @available(macOS 14.2, *) static func currentEntries() -> [AudioProcessEntry] {
        // Always query live Core Audio state on mediaQueue instead of serving a cached listener table,
        // which can go stale across process restarts or missed output transitions.
        return audioProcesses().compactMap(readAudioProcessEntry)
    }

    @available(macOS 14.2, *) @discardableResult private func look() -> Bool {
        guard !stopped else { return false }
        let now = Set(audioProcesses())
        let stale = Set(listeners.keys).subtracting(now)
        var changed = !stale.isEmpty
        for id in stale {
            if let block = listeners.removeValue(forKey: id) { unhear(id, block) }
        }
        seenObjects.formIntersection(now)
        let fresh = now.subtracting(seenObjects)
        guard !fresh.isEmpty else { return changed }
        let runningApps = NSWorkspace.shared.runningApplications
        let alivePIDs = Set(runningApps.map(\.processIdentifier))
        Self.pidCacheLock.lock()
        Self.pidCache = Self.pidCache.filter { alivePIDs.contains($0.key) }
        Self.pidCacheLock.unlock()
        let tracked = Set(NativeMusicBridge.supportedApps).union(BrowserRegistry.shared.enabledBundleIDs)
        let trackedPrefixes = BrowserRegistry.shared.audioBundlePrefixes(for: tracked)
        let relevantPIDs = Set(
            runningApps.compactMap { app -> pid_t? in
                guard let bid = app.bundleIdentifier,
                    tracked.contains(where: { bid == $0 || bid.hasPrefix($0 + ".") })
                else { return nil }
                return app.processIdentifier
            })
        for id in fresh {
            guard let entry = readAudioProcessEntry(id), entry.pid > 0 else { continue }
            seenObjects.insert(id)
            // Never attach CoreAudio listeners to unrelated system apps even when no tracked browser is running yet.
            let relevant =
                relevantPIDs.contains(entry.pid)
                || relevantPIDs.contains(entry.hostPID)
                || audioEntryMatchesOurs(entry, ours: trackedPrefixes).matches
            guard relevant else { continue }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.say() }
            for var a in Self.told { AudioObjectAddPropertyListenerBlock(id, &a, queue, block) }
            listeners[id] = block
            changed = true
        }
        return changed
    }
    fileprivate static func cachedHostInfo(for pid: pid_t, fallbackBid: String?) -> (
        hostPID: pid_t, bundleID: String?, hostBundleID: String?
    ) {
        guard pid > 1 else { return (0, fallbackBid, fallbackBid) }
        let now = CACurrentMediaTime()
        pidCacheLock.lock()
        if let hit = pidCache[pid], now - hit.at < 5.0 {
            pidCacheLock.unlock()
            return (hit.hostPID, fallbackBid ?? hit.bundleID, hit.hostBundleID ?? fallbackBid)
        }
        pidCacheLock.unlock()
        let bid = fallbackBid ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        let hostPID = responsibleHostPID(of: pid)
        let resolvedHostPID = hostPID > 1 ? hostPID : pid
        let hostBid =
            hostPID > 1 && hostPID != pid
            ? (NSRunningApplication(processIdentifier: hostPID)?.bundleIdentifier ?? bid)
            : bid
        pidCacheLock.lock()
        pidCache[pid] = (resolvedHostPID, bid, hostBid, now)
        pidCacheLock.unlock()
        return (resolvedHostPID, bid, hostBid)
    }

    private func unhear(_ id: AudioObjectID, _ block: @escaping AudioObjectPropertyListenerBlock) {
        for var a in Self.told { AudioObjectRemovePropertyListenerBlock(id, &a, queue, block) }
    }

    private func say() {
        guard !stopped, !sayPending else { return }
        sayPending = true
        queue.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self, !self.stopped else { return }
            self.sayPending = false
            DispatchQueue.main.async(execute: self.tell)
        }
    }
}

@available(macOS 14.2, *) private func readAudioProcessEntry(_ id: AudioObjectID) -> AudioProcessEntry? {
    var pid: pid_t = 0
    var pidSize = UInt32(MemoryLayout<pid_t>.size)
    var pidAddr = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    _ = AudioObjectGetPropertyData(id, &pidAddr, 0, nil, &pidSize, &pid)

    func readBool(_ sel: AudioObjectPropertySelector) -> Bool {
        var val: UInt32 = 0
        var sz = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &sz, &val) == noErr && val != 0
    }
    let out = readBool(kAudioProcessPropertyIsRunningOutput)
    let inp = readBool(kAudioProcessPropertyIsRunningInput)

    var rawBid: String?
    var cfStr: Unmanaged<CFString>?
    var cfSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var bidAddr = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    if AudioObjectGetPropertyData(id, &bidAddr, 0, nil, &cfSize, &cfStr) == noErr,
        let s = cfStr?.takeRetainedValue() as String?, !s.isEmpty
    {
        rawBid = s
    }
    let info = SoundWatch.cachedHostInfo(for: pid, fallbackBid: rawBid)
    return AudioProcessEntry(
        objectID: id, pid: pid, hostPID: info.hostPID,
        bundleID: info.bundleID, hostBundleID: info.hostBundleID, output: out, input: inp)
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

/// Off-main-thread initial state & crisp 160x160 album artwork snapshot for native macOS Music and Spotify on macOS 15.4+,
/// where direct `MRMediaRemoteGetNowPlayingInfo` is entitlement-gated and AppleEvents would trigger TCC prompts.
struct NativeMusicUpdate {
    let app: String
    let title: String
    let artist: String
    let isPlaying: Bool
    let spot: SongSpot?
    let art: CGImage?
}

final class NativeMusicBridge {
    static let shared = NativeMusicBridge()
    static let supportedApps: Set<String> = ["com.apple.Music", "com.spotify.client"]

    private let queue = DispatchQueue(label: "chukki.nativemusic", qos: .userInitiated)
    private let cacheLock = NSLock()
    private var artCache: [String: CGImage] = [:]
    private var latestTitleByApp: [String: String] = [:]
    private var lastDeliveredHash: [String: Int] = [:]
    private var freshArtGen: [String: UInt64] = [:]
    private var pendingArtwork:
        [String: (
            title: String, artist: String, coverHint: CGRect?, pidHint: pid_t?,
            deliver: (String, String, CGImage) -> Void
        )] = [:]
    private var externalGen: [String: UInt64] = [:]
    private var artGen: [String: UInt64] = [:]
    private var probingApps: Set<String> = []

    /// Compact 8x8 pixel fingerprint so a fast +0.35 s screenshot that already shows a new cover cancels the +1.2 s retry.
    static func coverSampleHash(_ img: CGImage) -> Int {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return 0 }
        var px = [UInt8](repeating: 0, count: 8 * 8 * 4)
        px.withUnsafeMutableBytes {
            CGContext(
                data: $0.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(img, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        var h = Hasher()
        for b in px { h.combine(b >> 2) }
        return h.finalize()
    }

    /// Advances both metadata and artwork generations whenever a faster source (DistributedNotification or MediaRemote)
    /// delivers a track update, so slower in-flight AX or screenshot probes drop stale results.
    func noteExternalUpdate(for app: String) {
        cacheLock.lock()
        externalGen[app] = (externalGen[app] ?? 0) &+ 1
        artGen[app] = (artGen[app] ?? 0) &+ 1
        pendingArtwork.removeValue(forKey: app)
        cacheLock.unlock()
    }

    private func currentExternalGen(for app: String) -> UInt64 {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return externalGen[app] ?? 0
    }

    private func bumpArtGen(for app: String, title: String) -> UInt64 {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let next = (artGen[app] ?? 0) &+ 1
        artGen[app] = next
        latestTitleByApp[app] = title
        return next
    }

    static func squareCover(from img: CGImage) -> CGImage? {
        let side = min(img.width, img.height)
        guard side >= 16 else { return nil }
        let crop = CGRect(
            x: (img.width - side) / 2, y: (img.height - side) / 2, width: side, height: side)
        guard let cut = img.cropping(to: crop),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let g = CGContext(
                data: nil, width: retinaCoverPixels, height: retinaCoverPixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        g.interpolationQuality = .high
        g.draw(cut, in: CGRect(x: 0, y: 0, width: retinaCoverPixels, height: retinaCoverPixels))
        return g.makeImage()
    }

    private static func decodeImage(from data: Data) -> CGImage? {
        guard !data.isEmpty, let src = CGImageSourceCreateWithData(data as CFData, nil),
            let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { return nil }
        return squareCover(from: cg)
    }

    /// Probes Music or Spotify when CoreAudio reports output from either app and no live track is tracked yet.
    func probeIfOutputting(
        outputBundles: Set<String>, activeTrackedApps: Set<String>,
        _ deliver: @escaping (NativeMusicUpdate) -> Void,
        onArt: @escaping (String, String, CGImage) -> Void
    ) {
        guard !hooks, !isCanvasMediaAway() else { return }
        let missing = NativeMusicBridge.supportedApps.filter { app in
            !activeTrackedApps.contains(app) && outputBundles.contains { b in b == app || b.hasPrefix(app + ".") }
        }
        guard !missing.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, !isCanvasMediaAway() else { return }
            Tile.lock.lock()
            let blocked = Tile.held || Tile.quitting
            Tile.lock.unlock()
            guard !blocked else { return }
            let running = NSWorkspace.shared.runningApplications.filter {
                guard let id = $0.bundleIdentifier else { return false }
                return missing.contains(id) && !$0.isTerminated
            }
            for app in running {
                guard let bid = app.bundleIdentifier else { continue }
                self.cacheLock.lock()
                let alreadyProbing = !self.probingApps.insert(bid).inserted
                self.cacheLock.unlock()
                if alreadyProbing { continue }
                defer {
                    self.cacheLock.lock()
                    self.probingApps.remove(bid)
                    self.cacheLock.unlock()
                }
                let pid = app.processIdentifier
                let startGen = self.currentExternalGen(for: bid)
                guard let parsed = self.inspectNativePlayerAX(pid: pid, bundleID: bid, audioOutputting: true) else {
                    continue
                }
                guard self.currentExternalGen(for: bid) == startGen else { continue }
                DispatchQueue.main.async {
                    guard self.currentExternalGen(for: bid) == startGen else { return }
                    deliver(
                        NativeMusicUpdate(
                            app: bid, title: parsed.title, artist: parsed.artist, isPlaying: parsed.isPlaying,
                            spot: parsed.spot, art: nil))
                }
                self.resolveArtwork(
                    app: bid, title: parsed.title, artist: parsed.artist, userInfo: [:],
                    coverHint: parsed.cover, pidHint: pid
                ) { resolvedApp, resolvedTitle, img in
                    onArt(resolvedApp, resolvedTitle, img)
                }
            }
        }
    }

    /// Queries already-playing Music and Spotify on launch without AppleEvents using CoreAudio output state + Accessibility.
    func queryInitialState(
        _ deliver: @escaping (NativeMusicUpdate) -> Void,
        onArt: @escaping (String, String, CGImage) -> Void
    ) {
        queue.async {
            let running = NSWorkspace.shared.runningApplications.filter {
                guard let id = $0.bundleIdentifier else { return false }
                return NativeMusicBridge.supportedApps.contains(id) && !$0.isTerminated
            }
            guard !running.isEmpty else { return }
            let entries: [AudioProcessEntry] = {
                if #available(macOS 14.2, *) { return SoundWatch.currentEntries() }
                return []
            }()
            for app in running {
                guard let bid = app.bundleIdentifier else { continue }
                let pid = app.processIdentifier
                let startGen = self.currentExternalGen(for: bid)
                let outputting = entries.contains {
                    $0.output && ($0.pid == pid || $0.hostPID == pid || $0.bundleID == bid || $0.hostBundleID == bid)
                }
                guard let parsed = self.inspectNativePlayerAX(pid: pid, bundleID: bid, audioOutputting: outputting)
                else { continue }
                guard self.currentExternalGen(for: bid) == startGen else { continue }
                // Surface immediately with track metadata, then deliver crisp local artwork separately.
                DispatchQueue.main.async {
                    guard self.currentExternalGen(for: bid) == startGen else { return }
                    deliver(
                        NativeMusicUpdate(
                            app: bid, title: parsed.title, artist: parsed.artist, isPlaying: parsed.isPlaying,
                            spot: parsed.spot, art: nil))
                }
                self.resolveArtwork(
                    app: bid, title: parsed.title, artist: parsed.artist, userInfo: [:],
                    coverHint: parsed.cover, pidHint: pid
                ) { resolvedApp, resolvedTitle, img in
                    onArt(resolvedApp, resolvedTitle, img)
                }
            }
        }
    }

    /// Resolves crisp 160x160 album art off-main-thread strictly from local sources (notification image data,
    /// `file://` URL, or local window cover capture). Nothing leaves this Mac.
    func resolveArtwork(
        app: String, title: String, artist: String, userInfo: [AnyHashable: Any],
        coverHint: CGRect? = nil, pidHint: pid_t? = nil,
        _ deliver: @escaping (String, String, CGImage) -> Void
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, NativeMusicBridge.supportedApps.contains(app) else { return }
        let cacheKey = "\(app)|\(cleanTitle)|\(artist)"
        cacheLock.lock()
        let cached = artCache[cacheKey]
        if cached != nil { pendingArtwork.removeValue(forKey: app) }
        cacheLock.unlock()
        if let cached {
            DispatchQueue.main.async { deliver(app, title, cached) }
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            if let img = self.extractUserInfoArtwork(userInfo) {
                self.storeAndDeliver(
                    img, hash: Self.coverSampleHash(img), key: cacheKey, app: app, title: title, deliver)
                return
            }
            // Defer window screenshots while Chukki is out of sight; flushPendingArtwork() resolves once on return.
            if isCanvasMediaAway() {
                self.cacheLock.lock()
                self.latestTitleByApp[app] = cleanTitle
                self.pendingArtwork[app] = (cleanTitle, artist, coverHint, pidHint, deliver)
                self.cacheLock.unlock()
                return
            }
            // Retry capture briefly so rapid track skips don't permanently cache the previous song's artwork,
            // skipping the +1.2 s capture once +0.35 s already delivered fresh art distinct from the prior track.
            let myArtGen = self.bumpArtGen(for: app, title: cleanTitle)
            self.cacheLock.lock()
            let prevHash = self.lastDeliveredHash[app]
            self.cacheLock.unlock()
            for delay in [0.35, 1.2] {
                self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else { return }
                    if isCanvasMediaAway() {
                        self.cacheLock.lock()
                        if self.artGen[app] == myArtGen && self.latestTitleByApp[app] == cleanTitle {
                            self.pendingArtwork[app] = (cleanTitle, artist, coverHint, pidHint, deliver)
                        }
                        self.cacheLock.unlock()
                        return
                    }
                    self.cacheLock.lock()
                    let stillCurrent = self.artGen[app] == myArtGen && self.latestTitleByApp[app] == cleanTitle
                    let alreadyFresh = delay > 0.5 && self.freshArtGen[app] == myArtGen
                    self.cacheLock.unlock()
                    guard stillCurrent, !alreadyFresh else { return }
                    self.captureNativeWindowCover(app: app, pidHint: pidHint, coverHint: coverHint) {
                        [weak self] winArt in
                        guard let self, let winArt else { return }
                        let h = Self.coverSampleHash(winArt)
                        let uniform = isMostlyUniformImage(winArt)
                        self.cacheLock.lock()
                        let stillCurrentAfter = self.artGen[app] == myArtGen && self.latestTitleByApp[app] == cleanTitle
                        let isFresh = Self.shouldMarkArtFresh(prevHash: prevHash, newHash: h, isUniform: uniform)
                        if stillCurrentAfter, isFresh {
                            self.freshArtGen[app] = myArtGen
                        }
                        self.cacheLock.unlock()
                        guard stillCurrentAfter else { return }
                        if Self.shouldCacheCapturedArtwork(
                            delay: delay, prevHash: prevHash, newHash: h, isUniform: uniform)
                        {
                            self.storeAndDeliver(winArt, hash: h, key: cacheKey, app: app, title: title, deliver)
                        }
                    }
                }
            }
        }
    }

    func flushPendingArtwork() {
        guard !isCanvasMediaAway() else { return }
        cacheLock.lock()
        let items = pendingArtwork
        let latest = latestTitleByApp
        pendingArtwork.removeAll()
        cacheLock.unlock()
        for (app, p) in items where latest[app] == p.title {
            resolveArtwork(
                app: app, title: p.title, artist: p.artist, userInfo: [:],
                coverHint: p.coverHint, pidHint: p.pidHint, p.deliver)
        }
    }

    /// Never cache an early retry that still shows the previous track's cover, nor a uniform/blank frame.
    static func shouldCacheCapturedArtwork(delay: Double, prevHash: Int?, newHash: Int, isUniform: Bool) -> Bool {
        if isUniform { return false }
        if delay < 0.5, let prevHash, newHash == prevHash { return false }
        return true
    }

    /// Only mark artwork as fresh (skipping the +1.2 s retry) when it is non-uniform and distinct from the prior track.
    static func shouldMarkArtFresh(prevHash: Int?, newHash: Int, isUniform: Bool) -> Bool {
        !isUniform && (prevHash == nil || newHash != prevHash)
    }

    private func storeAndDeliver(
        _ img: CGImage, hash: Int, key: String, app: String, title: String,
        _ deliver: @escaping (String, String, CGImage) -> Void
    ) {
        cacheLock.lock()
        if artCache.count > 48 { artCache.removeAll(keepingCapacity: true) }
        artCache[key] = img
        lastDeliveredHash[app] = hash
        pendingArtwork.removeValue(forKey: app)
        cacheLock.unlock()
        DispatchQueue.main.async { deliver(app, title, img) }
    }

    private func extractUserInfoArtwork(_ info: [AnyHashable: Any]) -> CGImage? {
        for key in ["Artwork Data", "ArtworkData", "Artwork", "artworkData"] {
            if let data = info[key] as? Data, let img = NativeMusicBridge.decodeImage(from: data) {
                return img
            }
        }
        for key in ["Artwork URL", "ArtworkURL", "artworkURL", "Location"] {
            guard let raw = info[key] as? String, !raw.isEmpty else { continue }
            if let url = URL(string: raw), url.isFileURL,
                let data = try? Data(contentsOf: url),
                let img = NativeMusicBridge.decodeImage(from: data)
            {
                return img
            }
        }
        return nil
    }

    private func inspectNativePlayerAX(
        pid: pid_t, bundleID: String, audioOutputting: Bool
    ) -> (title: String, artist: String, isPlaying: Bool, spot: SongSpot?, cover: CGRect?)? {
        let wins = axWindows(pid)
        for w in wins {
            let winTitle = (axString(w, kAXTitleAttribute) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if bundleID == "com.spotify.client" {
                let p = playerIn(w)
                var trackTitle = p.song.title
                var trackArtist = p.song.by
                if trackTitle.isEmpty, !winTitle.isEmpty,
                    winTitle != "Spotify", winTitle != "Spotify Free", winTitle != "Spotify Premium"
                {
                    let parsed = songIn(winTitle, app: "Spotify")
                    if !parsed.title.isEmpty, parsed.title != "Spotify" {
                        trackTitle = parsed.title
                        if trackArtist.isEmpty { trackArtist = parsed.by }
                    }
                }
                let buttonPlays = p.keys[1].flatMap(keyPlays)
                let isPlaying = audioOutputting || buttonPlays == true
                if !trackTitle.isEmpty, isPlaying || buttonPlays != nil {
                    return (trackTitle, trackArtist, isPlaying, p.slider.flatMap(sliderSpot), p.song.cover)
                }
            } else if bundleID == "com.apple.Music" {
                let scanned = scanMusicAXWindow(w)
                let isPlaying = audioOutputting || scanned.playing == true
                if !scanned.title.isEmpty, isPlaying || scanned.playing != nil {
                    return (scanned.title, scanned.artist, isPlaying, scanned.spot, scanned.cover)
                }
            }
        }
        if audioOutputting {
            let fallback = bundleID == "com.apple.Music" ? "Music" : "Spotify"
            return (fallback, "", true, nil, nil)
        }
        return nil
    }

    private func scanMusicAXWindow(_ w: AXUIElement) -> (
        title: String, artist: String, playing: Bool?, spot: SongSpot?, cover: CGRect?
    ) {
        guard let wf = axFrame(w), wf.width > 120, wf.height > 60 else { return ("", "", nil, nil, nil) }
        var q = axKids(w)
        var seen = 0
        var playing: Bool?
        var slider: AXUIElement?
        var texts: [(CGRect, String)] = []
        var images: [CGRect] = []
        // Music's LCD header sits near the top of the main window or fills the MiniPlayer window.
        let lcdBand =
            wf.height < 200 ? wf : CGRect(x: wf.minX, y: wf.minY, width: wf.width, height: min(140, wf.height))
        while !q.isEmpty, seen < 500 {
            let el = q.removeFirst()
            seen += 1
            let v = axValues(
                el,
                [
                    kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXDescriptionAttribute,
                    kAXTitleAttribute, kAXValueAttribute, kAXChildrenAttribute,
                ])
            let role = v[0] as? String ?? ""
            let r = axRect(v[1], v[2]) ?? .zero
            if role == kAXButtonRole, playing == nil {
                let label = (v[3] as? String) ?? (v[4] as? String) ?? ""
                if let pl = plays(label) { playing = pl }
            }
            if (role == kAXSliderRole || role == kAXProgressIndicatorRole), r.intersects(lcdBand), r.width > 80 {
                slider = el
            }
            if role == kAXImageRole, r.intersects(lcdBand), (28...140).contains(r.height),
                abs(r.width - r.height) <= 10
            {
                images.append(r)
            }
            if role == kAXStaticTextRole, r.intersects(lcdBand), r.width > 8, r.height <= 36 {
                let s =
                    ((v[5] as? String) ?? (v[4] as? String) ?? (v[3] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { texts.append((r, s)) }
            }
            if role != "AXTable", role != "AXOutline", role != "AXBrowser",
                let kids = v[6] as? [AXUIElement]
            {
                q += kids
            }
        }
        var title = ""
        var artist = ""
        if let picked = songLines(texts, gap: 28) {
            title = texts[picked.at].1
            artist = artistIn(picked.by)
        } else if let first = texts.first(where: { $0.1.contains(where: \.isLetter) }) {
            title = first.1
        }
        let coverRect = images.max(by: { $0.height < $1.height }).map { r in
            CGRect(
                x: (r.minX - wf.minX) / wf.width, y: (r.minY - wf.minY) / wf.height,
                width: r.width / wf.width, height: r.height / wf.height)
        }
        return (title, artist, playing, slider.flatMap(sliderSpot), coverRect)
    }

    private func captureNativeWindowCover(
        app: String, pidHint: pid_t?, coverHint: CGRect?, retriesLeft: Int = 12, _ done: @escaping (CGImage?) -> Void
    ) {
        guard !hooks, !isCanvasMediaAway() else {
            done(nil)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                done(nil)
                return
            }
            let now = CACurrentMediaTime()
            let gateWait = max(
                DisplayGate.remaining(at: now),
                max(0, 1.0 - (now - Tile.lastSpaceChangeAt)),
                max(0, 2.0 - (now - fingersAt)))
            let canvasBusy =
                (NSApp.delegate as? AppDelegate)?.canvas.map { $0.fly != nil || $0.drag != nil } ?? false
            let unsafe =
                Tile.quitting || (Tile.isSystemAsleep?() ?? false) || (Tile.isOutOfSight?() ?? false)
                || (Ears.isLidAway?() ?? false) || screenLocked()
            if unsafe {
                done(nil)
                return
            }
            if canvasBusy || gateWait > 0.01 {
                if retriesLeft > 0 {
                    let wait = min(max(0.35, gateWait + 0.05), DisplayGate.quietSeconds + 0.1)
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                        guard let self else {
                            done(nil)
                            return
                        }
                        self.captureNativeWindowCover(
                            app: app, pidHint: pidHint, coverHint: coverHint, retriesLeft: retriesLeft - 1, done)
                    }
                    return
                }
                done(nil)
                return
            }
            self.queue.async { [weak self] in
                guard let self else {
                    done(nil)
                    return
                }
                let pid =
                    pidHint
                    ?? NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == app }?.processIdentifier
                    ?? 0
                guard pid > 1 else {
                    done(nil)
                    return
                }
                var rect = coverHint
                var targetWinID: CGWindowID?
                let wins = axWindows(pid)
                if let first = wins.first { targetWinID = axWindowID(first) }
                if rect == nil {
                    rect = inspectNativePlayerAX(pid: pid, bundleID: app, audioOutputting: false)?.cover
                }
                guard let coverRect = rect, coverRect.width > 0.01, coverRect.height > 0.01 else {
                    done(nil)
                    return
                }
                SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) {
                    [weak self] content, _ in
                    guard let self,
                        let win = content?.windows.first(where: {
                            $0.owningApplication?.processID == pid && $0.windowLayer == 0
                                && (targetWinID == nil || $0.windowID == targetWinID)
                                && $0.frame.width > 120 && $0.frame.height > 60
                        })
                            ?? (targetWinID == nil
                                ? content?.windows.first(where: {
                                    $0.owningApplication?.processID == pid && $0.windowLayer == 0
                                        && $0.frame.width > 120 && $0.frame.height > 60
                                }) : nil)
                    else {
                        done(nil)
                        return
                    }
                    let cfg = SCStreamConfiguration()
                    cfg.width = max(128, Int((win.frame.width * 2).rounded()))
                    cfg.height = max(128, Int((win.frame.height * 2).rounded()))
                    cfg.preservesAspectRatio = false
                    cfg.scalesToFit = true
                    cfg.showsCursor = false
                    cfg.ignoreShadowsSingleWindow = true
                    if #available(macOS 14.2, *) { cfg.includeChildWindows = false }
                    SCScreenshotManager.captureImage(
                        contentFilter: SCContentFilter(desktopIndependentWindow: win), configuration: cfg
                    ) { [weak self] img, _ in
                        guard let self, let img else {
                            done(nil)
                            return
                        }
                        // Run CPU pixel analysis off ScreenCaptureKit's shared callback queue.
                        self.queue.async {
                            done(coverOf(img, coverRect))
                        }
                    }
                }
            }
        }
    }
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
            songIn("YouTube Music - Sample Track | YouTube Music", app: "YouTube Music") == Song(title: "Sample Track")
                && songIn("Sample Track | YouTube Music", app: "YouTube Music") == Song(title: "Sample Track"),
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
            (r: title, s: "Night Drive"), (r: CGRect(x: 32, y: 573, width: 120, height: 22), s: "Alex Rivera"),
            (r: CGRect(x: 152, y: 573, width: 60, height: 22), s: "& Studio Band"),
            (r: CGRect(x: 32, y: 634, width: 24, height: 16), s: "0:07"),
        ]
        assert(
            songLines(large, gap: 40).map { $0.at == 0 && $0.by == "Alex Rivera & Studio Band" } == true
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

        // 16:9 thumbnail container around a square cover + 160x160 Retina unclipped output + stage/contentsRect sub-rect.
        var widePx = [UInt8](repeating: 15, count: 120 * 80 * 4)
        for y in 16..<64 {
            for x in 36..<84 {
                let idx = (y * 120 + x) * 4
                widePx[idx] = 220
                widePx[idx + 1] = 80
                widePx[idx + 2] = 40
            }
        }
        let wideBox = coverBox(widePx, 120, 80, CGRect(x: 18, y: 16, width: 84, height: 48))
        assert(
            abs(wideBox.minX - 36) <= 1 && abs(wideBox.minY - 16) <= 1 && abs(wideBox.width - 48) <= 1,
            "16:9 container resolves centered square cover: \(wideBox)")

        let subCropped = windowSubRectInImage(
            imageWidth: 2400, imageHeight: 1600, tileSize: CGSize(width: 1200, height: 760),
            contentsRect: CGRect(x: 0, y: 0.05, width: 1, height: 0.95), region: nil, grown: true)
        assert(
            abs(subCropped.minY - 0) < 0.1 && abs(subCropped.height - 1520) < 1,
            "contentsRect bottom status-bubble crop maps cleanly to top-down CGImage sub-rect: \(subCropped)")
        let subStage = windowSubRectInImage(
            imageWidth: 3200, imageHeight: 2000, tileSize: CGSize(width: 1280, height: 800),
            contentsRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            region: CGRect(x: 0, y: 0, width: 1600, height: 1000), grown: false, fromStageRegion: true)
        assert(
            abs(subStage.width - 2560) < 1 && abs(subStage.height - 1600) < 1,
            "stage-region capture isolates exact window sub-rect: \(subStage)")

        if let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            ctx.setFillColor(CGColor(red: 0.9, green: 0.25, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 2, y: 220, width: 56, height: 56))
            if let winImg = ctx.makeImage(),
                let cut = coverOf(winImg, CGRect(x: 0.005, y: 220.0 / 300.0, width: 56.0 / 400.0, height: 56.0 / 300.0))
            {
                assert(
                    cut.width == retinaCoverPixels && cut.height == retinaCoverPixels,
                    "coverOf outputs crisp 160x160 2x Retina square")
            }
        }

        // Video frame mapping across full and status-bubble-cropped `contentsRect` (PlayBar.swift).
        let ext = CGRect(x: 0, y: 0, width: 2000, height: 1200)
        let vp = CGRect(x: 0.1, y: 0.15, width: 0.6, height: 0.5)
        let fullMap = mapVideoPartToContentsRect(vp, contentsRect: CGRect(x: 0, y: 0, width: 1, height: 1), extent: ext)
        let cropMap = mapVideoPartToContentsRect(
            vp, contentsRect: CGRect(x: 0, y: 0.05, width: 0.95, height: 0.95), extent: ext)
        assert(
            fullMap != nil && cropMap != nil && abs(fullMap!.width - fullMap!.height) < 0.01
                && abs(cropMap!.width - cropMap!.height) < 0.01,
            "videoPart maps into centered square even when contentsRect is cropped by a status bubble")
        let testSquare = CGRect(x: 200, y: 150, width: 600, height: 600)
        let mappedSquare = testSquare.applying(
            videoCoverTransform(for: testSquare, outPx: CGFloat(retinaCoverPixels)))
        assert(
            abs(mappedSquare.minX) < 0.01 && abs(mappedSquare.minY) < 0.01
                && abs(mappedSquare.width - CGFloat(retinaCoverPixels)) < 0.01
                && abs(mappedSquare.height - CGFloat(retinaCoverPixels)) < 0.01,
            "videoCoverTransform translates before scaling to origin: \(mappedSquare)")

        // Instant per-PID CoreAudio window surfacing (< 200 ms) without multi-window false positives.
        let pidCands = [
            PIDWindowAudioCandidate(
                id: 101, pid: 550, isMinimized: false, isAudio: false, isActiveOrFocused: true,
                hasActivePlayerOrVideo: false)
        ]
        assert(
            instantPIDAudioWindow(for: 550, freshOnset: true, candidates: pidCands) == 101,
            "sole visible window for outputting PID surfaces immediately")
        let multiIdle = [
            PIDWindowAudioCandidate(
                id: 201, pid: 660, isMinimized: false, isAudio: false, isActiveOrFocused: false,
                hasActivePlayerOrVideo: false),
            PIDWindowAudioCandidate(
                id: 202, pid: 660, isMinimized: false, isAudio: false, isActiveOrFocused: false,
                hasActivePlayerOrVideo: false),
        ]
        assert(
            instantPIDAudioWindow(for: 660, freshOnset: false, candidates: multiIdle) == nil,
            "multi-window idle PID never guesses")
        let multiPlayer = [
            multiIdle[0],
            PIDWindowAudioCandidate(
                id: 202, pid: 660, isMinimized: false, isAudio: false, isActiveOrFocused: false,
                hasActivePlayerOrVideo: true),
        ]
        assert(
            instantPIDAudioWindow(for: 660, freshOnset: false, candidates: multiPlayer) == 202,
            "multi-window PID surfaces window with active player/video")
        // Regression: a focused silent Chrome tab is never guessed on fresh onset, and an audible web-app shim
        // blocks its host browser from stealing audio attribution.
        let multiFocusedSilent = [
            PIDWindowAudioCandidate(
                id: 301, pid: 770, isMinimized: false, isAudio: false, isActiveOrFocused: true,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome", isWeb: false),
            PIDWindowAudioCandidate(
                id: 302, pid: 770, isMinimized: false, isAudio: false, isActiveOrFocused: false,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome", isWeb: false),
        ]
        assert(
            instantPIDAudioWindow(for: 770, freshOnset: true, candidates: multiFocusedSilent) == nil,
            "multi-window PID never guesses a focused silent tab on fresh onset")
        let soleHostWithAudibleWebApp = [
            PIDWindowAudioCandidate(
                id: 401, pid: 880, isMinimized: false, isAudio: false, isActiveOrFocused: true,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome", isWeb: false),
            PIDWindowAudioCandidate(
                id: 402, pid: 881, isMinimized: false, isAudio: true, isActiveOrFocused: false,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome.app.music", isWeb: true),
        ]
        assert(
            instantPIDAudioWindow(for: 880, freshOnset: true, candidates: soleHostWithAudibleWebApp) == nil,
            "audible web-app shim blocks instantPIDAudioWindow from attributing sound to its host browser")

        // Locale-independent menu matching across all 7 browsers (shortcut + AXIdentifier + title fallback).
        let localizedFileMenu = [
            MenuItemDescriptor(title: "Neuer Tab", identifier: nil, cmdChar: "T", cmdModifiers: 0),
            MenuItemDescriptor(title: "Neues Fenster", identifier: nil, cmdChar: "N", cmdModifiers: 0),
            MenuItemDescriptor(title: "Neues privates Fenster mit Tor", identifier: nil, cmdChar: "N", cmdModifiers: 3),
            MenuItemDescriptor(title: "Neues Inkognito-Fenster", identifier: nil, cmdChar: "N", cmdModifiers: 1),
            MenuItemDescriptor(title: "Papierformat…", identifier: "runPageLayout:", cmdChar: "P", cmdModifiers: 1),
            MenuItemDescriptor(
                title: "Geschlossenes Tab wieder öffnen", identifier: nil, cmdChar: "T", cmdModifiers: 1),
        ]
        assert(
            matchSemanticFileItemIndex(.newTab, in: localizedFileMenu) == 0
                && matchSemanticFileItemIndex(.newWindow, in: localizedFileMenu) == 1
                && matchSemanticFileItemIndex(.newIncognito, in: localizedFileMenu, engine: .chromium) == 3
                && matchSemanticFileItemIndex(.reopenClosed, in: localizedFileMenu) == 5,
            "non-English menu items match by Cmd/Shift+Cmd shortcut while skipping Tor and Page Setup")
        let geckoLocalizedMenu = [
            MenuItemDescriptor(title: "Nouvel onglet", cmdChar: "T", cmdModifiers: 0),
            MenuItemDescriptor(title: "Nouvelle fenêtre", cmdChar: "N", cmdModifiers: 0),
            MenuItemDescriptor(
                title: "Format d’impression…", identifier: "runPageLayout:", cmdChar: "P", cmdModifiers: 1),
            MenuItemDescriptor(
                title: "Nouvelle fenêtre privée", identifier: "menu_newPrivateWindow", cmdChar: "P", cmdModifiers: 1),
        ]
        assert(
            matchSemanticFileItemIndex(.newIncognito, in: geckoLocalizedMenu, engine: .gecko) == 3,
            "Firefox Shift+Cmd+P private window skips runPageLayout:")
        let geckoHistory = [
            MenuItemDescriptor(
                title: "Fenêtre récemment fermée", identifier: "History:UndoCloseWindow", cmdChar: "N", cmdModifiers: 1)
        ]
        assert(
            matchSemanticFileItemIndex(.reopenClosed, in: geckoHistory, isHistoryMenu: true, engine: .gecko) == 0,
            "History menu Shift+Cmd+N / identifier matches reopenClosed")

        // All-7-browser tab classifiers & Dia pre-existing Private window detection.
        assert(
            DiaAdapter.hasPrivateAXMarker(
                windowSubrole: nil, windowDescription: "Incognito Window", windowRoleDescription: nil,
                windowIdentifier: nil, windowHelp: nil, chromeBadges: [])
                && DiaAdapter.hasPrivateAXMarker(
                    windowSubrole: nil, windowDescription: nil, windowRoleDescription: nil, windowIdentifier: nil,
                    windowHelp: nil,
                    chromeBadges: [
                        (role: "AXStaticText", identifier: "incognitoBadge", description: "Private", title: nil)
                    ])
                && !DiaAdapter.hasPrivateAXMarker(
                    windowSubrole: nil, windowDescription: nil, windowRoleDescription: nil, windowIdentifier: nil,
                    windowHelp: nil,
                    chromeBadges: [
                        (
                            role: "AXButton", identifier: "newPrivateWindow", description: "New Private Window",
                            title: nil
                        )
                    ]),
            "Dia pre-existing private window AX markers distinguish badges from New Private Window buttons")
        assert(
            DiaAdapter.isSidebarOrToolbarTabNode(
                role: "AXOutlineRow", subrole: nil, roleDescription: nil, identifier: "sidebarTabItem", label: "Docs")
                && !DiaAdapter.isSidebarOrToolbarTabNode(
                    role: "AXButton", subrole: nil, roleDescription: nil, identifier: "newTabButton", label: "New Tab")
                && SafariAdapter.isSafariTabNode(
                    role: kAXRadioButtonRole, subrole: "AXTabButton", inSidebarOutline: false)
                && SafariAdapter.isSafariTabNode(role: "AXOutlineRow", subrole: nil, inSidebarOutline: true)
                && FirefoxAdapter.isFirefoxTabNode(role: kAXRadioButtonRole, subrole: "AXTabButton"),
            "Universal Switcher tab node classifiers cover Dia, Safari, Safari TP, and Firefox")

        // Floating PiP & Google Meet subroles/layers + fast DRM black-video rescue count.
        assert(
            isFloatingPipSubrole(kAXStandardWindowSubrole as String)
                && isFloatingPipSubrole(kAXFloatingWindowSubrole as String)
                && isFloatingPipSubrole(kAXDialogSubrole as String)
                && isFloatingPipLayer(3, title: "Meet - abc-defg-hij")
                && !isFloatingPipLayer(101, title: "")
                && isFloatingPipLayer(101, title: "Picture-in-Picture")
                && !isPipTitle("Meet - abc-defg-hij")
                && isPipTitle("Bild-in-Bild")
                && CanvasView.protectedBlackChecks == 3,
            "PiP subrole/layer hardening and ~1.2 s (3-check) DRM rescue")

        // Class 6 browser isolation, zero-ghost chimes, PWA PID attribution, symmetric PiP, and MiniPlayer crop.
        assert(
            !canInspectBrowserDOM(
                isWeb: false, isAudio: false, inFront: true, isFocusedWindow: false, isFocusedBrowserProcess: false)
                && !canInspectBrowserDOM(
                    isWeb: false, isAudio: true, inFront: true, isFocusedWindow: false, isFocusedBrowserProcess: false)
                && !canInspectBrowserDOM(
                    isWeb: false, isAudio: true, inFront: true, isFocusedWindow: true, isFocusedBrowserProcess: false,
                    readOnly: true)
                && !canInspectBrowserDOM(
                    isWeb: false, isAudio: true, inFront: true, isFocusedWindow: false, isFocusedBrowserProcess: true,
                    readOnly: true)
                && canInspectBrowserDOM(
                    isWeb: false, isAudio: true, inFront: true, isFocusedWindow: false, isFocusedBrowserProcess: false,
                    readOnly: true)
                && canInspectBrowserDOM(
                    isWeb: true, isAudio: true, inFront: false, isFocusedWindow: true, isFocusedBrowserProcess: true),
            "canInspectBrowserDOM restricts eager DOM activation to PWAs and read-only walks to non-focused active tabs"
        )
        assert(
            !shouldHoldPausedTrack(
                playedDuration: 0.8, hasUserPlayAsk: false, hasPlayerKey: true, isNowPlaying: true, videoRounds: 2,
                frontAudio: true, isDeaf: false)
                && shouldHoldPausedTrack(
                    playedDuration: 0.5, hasUserPlayAsk: true, hasPlayerKey: false, isNowPlaying: false, videoRounds: 0,
                    frontAudio: false, isDeaf: false)
                && shouldHoldPausedTrack(
                    playedDuration: 3.5, hasUserPlayAsk: false, hasPlayerKey: false, isNowPlaying: false,
                    videoRounds: 0, frontAudio: true, isDeaf: false)
                && !shouldHoldPausedTrack(
                    playedDuration: 10.0, hasUserPlayAsk: true, hasPlayerKey: true, isNowPlaying: true, videoRounds: 2,
                    frontAudio: true, isDeaf: true),
            "shouldHoldPausedTrack rejects < 3 s notification chimes while preserving real paused players")
        let solePWA = [
            PIDWindowAudioCandidate(
                id: 501, pid: 901, isMinimized: false, isAudio: false, isActiveOrFocused: false,
                hasActivePlayerOrVideo: false, bundleID: "com.google.Chrome.app.music", isWeb: true)
        ]
        assert(
            instantPIDAudioWindow(for: 901, freshOnset: true, candidates: solePWA) == 501,
            "standalone PWA outputting on its own PID is not self-blocked by sibling-web guard")
        assert(
            isFloatingPipCandidate(
                layer: 3, frame: CGRect(x: 0, y: 0, width: 420, height: 260),
                subrole: kAXFloatingWindowSubrole as String, title: "Meet - xyz", intersectsNormalWindow: false)
                && !isFloatingPipCandidate(
                    layer: 3, frame: CGRect(x: 0, y: 0, width: 420, height: 260),
                    subrole: kAXFloatingWindowSubrole as String, title: "Meet - xyz", intersectsNormalWindow: true)
                && !isFloatingPipCandidate(
                    layer: 3, frame: CGRect(x: 0, y: 0, width: 1280, height: 960),
                    subrole: kAXStandardWindowSubrole as String, title: "Meet - xyz", intersectsNormalWindow: false)
                && !shouldAdoptPipWindow(
                    onStage: true, isOnScreen: true, seen: true, inFullScreen: true, title: "Picture-in-Picture",
                    alreadyTriedDesktop: false)
                && shouldAdoptPipWindow(
                    onStage: true, isOnScreen: true, seen: true, inFullScreen: true, title: "Picture-in-Picture",
                    alreadyTriedDesktop: true)
                && shouldAdoptPipWindow(
                    onStage: false, isOnScreen: false, seen: true, inFullScreen: true, title: "Meet - xyz",
                    alreadyTriedDesktop: false),
            "symmetric PiP candidate and adoption predicates prevent create/destroy loops")
        let composedCrop = miniContentsRect(
            videoPart: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4),
            tileContentsRect: CGRect(x: 0, y: 0.1, width: 1, height: 0.9))
        assert(
            abs(composedCrop.minX - 0.1) < 0.001 && abs(composedCrop.minY - 0.46) < 0.001
                && abs(composedCrop.width - 0.5) < 0.001 && abs(composedCrop.height - 0.36) < 0.001,
            "miniContentsRect composes window-normalized video crop with tile contentsRect: \(composedCrop)")
        assert(
            SongSpot(at: 5, of: 0, read: 0).part(10) == 0
                && !VideoPart.blackBox([UInt8](repeating: 0, count: 64), 4, 4, 16),
            "SongSpot and VideoPart guard zero/undersized inputs safely")

        // YouTube channel-row stat rejection & channel extraction (no extra AX IPC).
        assert(
            isMetadataStatLine("55.3K subscribers") && isMetadataStatLine("1.2M views")
                && isMetadataStatLine("3.4K watching") && isMetadataStatLine("120 likes")
                && isMetadataStatLine("2 years ago") && isMetadataStatLine("Subscribe")
                && isMetadataStatLine("3:45") && !isMetadataStatLine("Sample Channel")
                && !isMetadataStatLine("Sample Video Title"),
            "isMetadataStatLine rejects channel/video stats and keeps real names")
        let ytChannelRow = [
            (r: CGRect(x: 90, y: 690, width: 140, height: 22), s: "Channel Name"),
            (r: CGRect(x: 90, y: 714, width: 140, height: 18), s: "55.3K subscribers"),
        ]
        let ytViewsRow = [
            (r: CGRect(x: 90, y: 690, width: 140, height: 22), s: "Video Title"),
            (r: CGRect(x: 90, y: 714, width: 140, height: 18), s: "1.2M views"),
        ]
        let ytWatchingRow = [
            (r: CGRect(x: 90, y: 690, width: 140, height: 22), s: "Host Name"),
            (r: CGRect(x: 90, y: 714, width: 140, height: 18), s: "3.4K watching"),
        ]
        let ytStatsOnly = [
            (r: CGRect(x: 90, y: 690, width: 200, height: 20), s: "55K views \u{2022} 2 years ago"),
            (r: CGRect(x: 90, y: 714, width: 160, height: 18), s: "1.2K comments"),
        ]
        assert(
            songLines(ytChannelRow, gap: 24) == nil && songLines(ytViewsRow, gap: 24) == nil
                && songLines(ytWatchingRow, gap: 24) == nil
                && channelNameFromStats(ytChannelRow) == "Channel Name"
                && channelNameFromStats(ytStatsOnly) == nil,
            "songLines rejects channel/stat rows while channelNameFromStats extracts channel name")

        // coverBox circular avatar & full-bleed 16:9 thumbnail invariants.
        let avW = 240
        let avH = 140
        var avPx = [UInt8](repeating: 15, count: avW * avH * 4)
        for y in 0..<avH {
            for x in 0..<avW {
                let i = (y * avW + x) * 4
                let dx = CGFloat(x) - 70
                let dy = CGFloat(y) - 70
                if dx * dx + dy * dy <= 40 * 40 {
                    avPx[i] = 200
                    avPx[i + 1] = 120
                    avPx[i + 2] = 60
                } else if (x >= 120 && x <= 220 && y >= 50 && y <= 66 && (x + y) % 5 < 3)
                    || (x >= 60 && x <= 200 && y >= 4 && y <= 20 && x % 4 < 2)
                {
                    avPx[i] = 230
                    avPx[i + 1] = 230
                    avPx[i + 2] = 230
                }
            }
        }
        let avTold = CGRect(x: 30, y: 30, width: 80, height: 80)
        let avBox = coverBox(avPx, avW, avH, avTold)
        let avShift = hypot(avBox.midX - avTold.midX, avBox.midY - avTold.midY)
        assert(
            avBox.width <= 80 * 1.10 && avShift <= 80 * 0.35 && abs(avBox.midX - avTold.midX) <= 4
                && abs(avBox.midY - avTold.midY) <= 4,
            "circular avatar coverBox stays centered without expanding onto neighbor text: \(avBox)")

        var full16x9 = [UInt8](repeating: 20, count: 240 * 140 * 4)
        for y in 30..<110 {
            for x in 53..<195 {
                let i = (y * 240 + x) * 4
                full16x9[i] = UInt8((x * 13 + y * 7) % 220 + 20)
                full16x9[i + 1] = UInt8((x * 5 + y * 19) % 200 + 30)
                full16x9[i + 2] = UInt8((x * 11 + y * 3) % 210 + 25)
            }
        }
        let fullBox = coverBox(full16x9, 240, 140, CGRect(x: 53, y: 30, width: 142, height: 80))
        assert(
            abs(fullBox.minX - 84) <= 1 && abs(fullBox.minY - 30) <= 1 && abs(fullBox.width - 80) <= 1,
            "full-bleed 16:9 thumbnail returns exact centered square: \(fullBox)")

        // Dark-bottom cover with bright neighbor text never expands > 1.10*side or shifts > 0.35*side.
        var darkFoot = [UInt8](repeating: 10, count: 160 * 120 * 4)
        for y in 20..<60 {
            for x in 20..<80 {
                let i = (y * 160 + x) * 4
                darkFoot[i] = 210
                darkFoot[i + 1] = 80
                darkFoot[i + 2] = 60
            }
        }
        for y in 10..<110 where y % 8 < 4 {
            for x in 90..<150 {
                let i = (y * 160 + x) * 4
                darkFoot[i] = 240
                darkFoot[i + 1] = 240
                darkFoot[i + 2] = 240
            }
        }
        let darkTold = CGRect(x: 20, y: 20, width: 60, height: 60)
        let darkBox = coverBox(darkFoot, 160, 120, darkTold)
        assert(
            darkBox.width <= 60 * 1.10 + 0.1
                && hypot(darkBox.midX - darkTold.midX, darkBox.midY - darkTold.midY) <= 60 * 0.35 + 0.1,
            "dark-bottom cover with neighbor text bounds size and shift: \(darkBox)")

        // windowSubRectInImage: desktopIndependent ignores stale contentsRect/region; offset origin shifts Split right.
        let indep = windowSubRectInImage(
            imageWidth: 2400, imageHeight: 1600, tileSize: CGSize(width: 1200, height: 800),
            contentsRect: CGRect(x: 0, y: 0.1, width: 0.9, height: 0.9),
            region: CGRect(x: 0, y: 0, width: 1600, height: 1000), grown: true,
            fromStageRegion: false, desktopIndependent: true)
        assert(
            indep == CGRect(x: 0, y: 0, width: 2400, height: 1600),
            "desktopIndependent capture ignores stale contentsRect and stage region: \(indep)")
        let offsetSub = windowSubRectInImage(
            imageWidth: 3200, imageHeight: 2000, tileSize: CGSize(width: 800, height: 1000),
            contentsRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            region: CGRect(x: 0, y: 0, width: 1600, height: 1000), grown: false,
            fromStageRegion: true, windowOriginInRegion: CGPoint(x: 800, y: 0))
        assert(
            abs(offsetSub.minX - 1600) < 1 && abs(offsetSub.width - 1600) < 1 && abs(offsetSub.height - 2000) < 1,
            "offset windowOriginInRegion shifts Split right-half crop accurately: \(offsetSub)")

        // NativeMusicBridge cache/freshness guards.
        assert(
            !NativeMusicBridge.shouldCacheCapturedArtwork(delay: 0.35, prevHash: 42, newHash: 42, isUniform: false)
                && NativeMusicBridge.shouldCacheCapturedArtwork(
                    delay: 1.2, prevHash: 42, newHash: 42, isUniform: false)
                && NativeMusicBridge.shouldCacheCapturedArtwork(
                    delay: 0.35, prevHash: 42, newHash: 99, isUniform: false)
                && !NativeMusicBridge.shouldCacheCapturedArtwork(
                    delay: 1.2, prevHash: 42, newHash: 99, isUniform: true)
                && !NativeMusicBridge.shouldMarkArtFresh(prevHash: 42, newHash: 42, isUniform: false)
                && !NativeMusicBridge.shouldMarkArtFresh(prevHash: nil, newHash: 99, isUniform: true)
                && NativeMusicBridge.shouldMarkArtFresh(prevHash: 42, newHash: 99, isUniform: false),
            "NativeMusicBridge refuses to poison artCache with prevHash on early retry or uniform frames")
    }
#endif
