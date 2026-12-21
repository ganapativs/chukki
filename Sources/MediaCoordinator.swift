// Single owner for browser sound detection, song metadata reading, album art capture, and safe video pause dispatch.
import AppKit
import ScreenCaptureKit

struct MediaState {
    var sweptAt = -99.0
    var soundOnAt = -99.0
    var soundFrom: Double? = nil
    var songSpots: [String: SongSpot] = [:]
    var again = false
    var busy = false
    var known = false
    var at = 0.0
    var on = false
}

extension CanvasView {
    /// Returns true only when no other window or playing track could steal a system media key.
    func canSendMediaKey(for w: Tile, trackKey: String?, want: Bool?) -> Bool {
        let otherSounding = tiles.values.contains {
            $0 !== w && ($0.media == .audio || soundSaid(title: $0.tabTitle ?? "", tabs: []) != nil)
        }
        guard !otherSounding else { return false }
        return playing.allSatisfy { $0.key == trackKey || (want == false && !$0.on) }
    }

    /// Unified play/pause path for MiniPlayer so pausing a video never sends an unchecked media key to another app.
    func toggleVideoPlayback(for tile: Tile) {
        if let tr = playing.first(where: { $0.tile == tile.id }) {
            playPause(tr)
        } else if canSendMediaKey(for: tile, trackKey: nil, want: false) {
            mediaKey(16)
        } else {
            log("mini: skipped unchecked media key for window \(tile.id) (another player is active)")
        }
    }

    /// Reads browser audio state and audible tab strips off the main thread on `mediaQueue`.
    /// All windows are swept when sound starts and every 10 s; 2 s looks ask only windows showing a mark.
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
        }
        let all = tiles.values.filter { $0.window != nil && $0.ax != nil }.map {
            (
                $0, $0.ax!, $0.tabStrip ?? ($0.isWeb ? $0.ax : nil),
                $0.media != .quiet,
                $0.tabTitle ?? $0.window?.title ?? "",
                $0.isWeb ? ($0.appName ?? "", $0.profile) : nil as (String, String?)?
            )
        }
        let shown = all.contains { $0.3 }
        let canvasVisible = window?.occlusionState.contains(.visible) == true && window?.isOnActiveSpace != false
        let sweep =
            asked - sweptAt > 9.5 || !mediaOn
            || asked - soundOnAt < 5
            || asked - (playAsk.values.map(\.at).max() ?? -99) < 12
        // Zero-AX fast path via BrowserRegistry when the optional MV3 ExtensionBridge is connected.
        if BrowserRegistry.shared.isBridgeConnected {
            let audible = BrowserRegistry.shared.audibleBridgeTabs()
            if !audible.isEmpty {
                for t in tiles.values {
                    let wt = t.tabTitle ?? t.window?.title ?? ""
                    let bridgeTabs = BrowserRegistry.shared.bridgeTabs(forWindowID: t.id, title: wt)
                    if let playing = bridgeTabs.first(where: \.audible) {
                        if t.media == .quiet { t.media = .audio }
                        t.soundOf = playing.title
                    }
                }
            }
        }
        let ids = Set(all.compactMap { $0.0.app?.bundleIdentifier }).union(BrowserRegistry.shared.enabledBundleIDs)
        if sweep { sweptAt = asked }
        mediaBusy = true
        let marked = tiles.values.contains { $0.media == .recording }
        mediaQueue.async {
            let on = chromeAudio(ids)
            defer {
                DispatchQueue.main.async {
                    self.mediaBusy = false
                    let known = !all.isEmpty && (!on.input || self.tiles.values.contains { $0.media == .recording })
                    let was = self.mediaKnown
                    let late = self.mediaAt < self.lastMove
                    self.mediaKnown = known
                    self.mediaAt = asked
                    if !known, was, self.window?.occlusionState.contains(.visible) == true { self.lid([]) }
                    if known, !was || late {
                        self.settled = false
                        self.wake()
                    }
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
            }
            if on.output {
                self.soundFrom = self.soundFrom ?? asked
                all.forEach { $0.0.songKnown = false }
            } else {
                self.soundFrom = nil
                for a in all where a.5 != nil && !a.0.songKnown {
                    guard let s = axString(a.1, kAXTitleAttribute) else { continue }
                    a.0.songKnown = true
                    a.0.songOld = soundSaid(title: s, tabs: []) == nil ? nil : s
                    a.0.songNew = a.0.songOld == nil
                }
            }
            guard on.output || on.input || shown else { return }
            let call = on.input && !marked
            let ws = all.filter {
                sweep || call || $0.3 || $0.5 != nil
                    || $0.0.songKeysHeard[1] != nil
                    || soundSaid(title: $0.4, tabs: []) != nil
            }.map { ($0.0, $0.1, $0.2, $0.4, $0.5) }
            var old: [Tile] = []
            let pages = ws.compactMap(\.0.songPage)
            if on.output, canvasVisible, !pages.isEmpty {
                pages.forEach(stirPage)
                usleep(25_000)
            }
            var found = ws.map {
                t, ax, strip, title, web -> (Tile, Media, AXUIElement?, String?, Song?, SongSpot?, Bool?) in
                guard on.output || on.input else { return (t, .quiet, strip, nil, nil, nil, nil) }
                let title = axString(ax, kAXTitleAttribute) ?? title
                let s = strip ?? findTabStrip(ax)
                let names = s.map(tabNames) ?? []
                let of = soundSaid(title: title, tabs: names)
                var m = mediaSaid(title: title, tabs: names)
                let key = m == .recording ? nil : t.songKeysHeard[1]
                let own = key.flatMap(keyPlays)
                if let key, own == nil, axString(key, kAXRoleAttribute) == nil {
                    t.songName = nil
                    t.songAt = -99
                    t.songKeysHeard = [nil, nil, nil]
                    t.songPage = nil
                    if web == nil {
                        t.songBar = nil
                        t.songSlides = false
                    }
                }
                if own == false, t.keyWas == true { t.stoodAt = asked }
                if own == true, t.keyWas == false { t.playedAt = asked }
                if own != nil {
                    t.keyWas = own
                    t.keySaid = own
                }
                let beside = names.contains { n in
                    soundSaid(title: "", tabs: [n]).map { !$0.isEmpty && !title.contains($0) } == true
                }
                let says = web == nil && own == false && m == .audio && (beside || asked - t.stoodAt > 5) ? nil : own
                if let says {
                    m = says ? .audio : .quiet
                    t.songOld = !says && web != nil && t.songName == nil ? title : nil
                    t.songNew = true
                    if web == nil || t.songName == nil, says == true, of == nil, asked - t.playedAt > 4 { m = .quiet }
                } else if m == .audio, web != nil {
                    var moved = false
                    var stands = false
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
                {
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
                let told = says ?? (song == nil ? nil : t.songKeysHeard[1].flatMap(keyPlays))
                if told == false { m = .quiet }
                let post =
                    web == nil && m == .audio
                    ? (soundSaid(title: title, tabs: []) == nil ? nil : self.posted(t, ax)) ?? Song() : nil
                return (
                    t, m, names.isEmpty ? nil : s, of, song ?? post,
                    song == nil && !(web == nil && own != nil) ? nil : t.songBar.flatMap(sliderSpot), told
                )
            }
            if zip(found, ws).contains(where: { $0.1 == .audio && $1.4 == nil }) {
                for (i, w) in ws.enumerated() where found[i].1 == .audio && w.4 != nil && !w.0.songNew {
                    w.0.songOld = axString(w.1, kAXTitleAttribute)
                    found[i] = (w.0, .quiet, found[i].2, nil, nil, nil, nil)
                }
            }
            if on.output, found.contains(where: { $0.1 == .audio }) { self.soundFrom = asked }
            if let from = self.soundFrom, asked - from > 12, !found.contains(where: { $0.1 == .audio }) {
                old.forEach { $0.songOld = nil }
            }
            DispatchQueue.main.async {
                for (t, m, s, of, song, spot, says) in found where self.tiles[t.id] === t {
                    t.tabStrip = s
                    if let song, song != t.song {
                        let sameTitle = song.title == t.song?.title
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
                    }
                    if let says, let a = self.playAsk[t.id], says == a.on || asked > a.at + 1 {
                        self.playAsk[t.id] = nil
                    }
                }
                self.layoutPlay()
            }
        }
    }

    /// Twice a second while the bar is there: does a player's own button say something else than before?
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

    /// On `mediaQueue`. Reads the player DOM/AX for a web app window, keeping the last real song on transient misses.
    func songOf(_ t: Tile, _ ax: AXUIElement, _ title: String, _ app: String, _ profile: String?) -> Song {
        let now = CACurrentMediaTime()
        let said = songIn(title, app: app, profile: profile)
        let size = axFrame(ax)?.size ?? .zero
        let kept = shouldKeepKnownSong(known: t.songHeard, fallback: said, app: app) ? t.songHeard : nil
        if let n = t.songName {
            if t.songTitle == title, t.songSize == size, t.songSure || now - t.songAt < 1.5, axWords(n) == t.songSaid {
                return t.songHeard
            }
        } else if now - t.songAt < (t.songThin ? 1.5 : t.songBar == nil && t.songBlanks > 10 ? 30 : 3) {
            return posted(t, ax) ?? (kept ?? (t.songTitle == title ? t.songHeard : said))
        }
        let page = pageIn(ax) ?? t.pid.flatMap { wakePage($0, ax) }
        stirPage(page)
        usleep(25_000)
        var p = playerIn(ax)
        if p.keys[1] == nil || p.name == nil && p.keys[1].flatMap(keyPlays) == false, let page { p.keys = keysIn(page) }
        if p.slider == nil, let page { p.slider = lineIn(page) }
        if p.name == nil, let s = p.slider, let sr = axFrame(s), let wf = axFrame(ax), sr.width > 100,
            let around = playerAround(s, sr, wf)
        {
            p.song = around.song
            p.name = around.name
            p.words = around.song.title
            p.asked += around.asked
            for k in 0..<3 where p.keys[k] == nil { p.keys[k] = around.keys[k] }
        }
        t.songBlanks = p.name == nil ? t.songBlanks + 1 : 0
        t.songThin = thinPage(p.name, p.slider, p.keys, p.asked)
        if t.songThin, let pid = t.pid { askOpen(pid) }
        if let b = p.keys[1] { _ = openKey(b) }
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

    private func posted(_ t: Tile, _ ax: AXUIElement) -> Song? {
        Tile.lock.lock()
        let v = t.video.part
        Tile.lock.unlock()
        guard v.width < 0.98, let box = boxOf(v, ax), let page = t.songPage ?? pageIn(ax) else { return nil }
        if t.isWeb, t.songKeysHeard[1] == nil, let k = keyOver(box, page) {
            t.songKeysHeard = [nil, k, nil]
            _ = openKey(k)
        }
        return postsOn(page, over: box)
    }

    /// Captures a high-resolution snapshot of the window for crisp album artwork.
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

    /// Any thread. `img` is the whole window.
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
        }
        if playAsk[t.id].map({ $0.on == (m == .audio) && CACurrentMediaTime() - $0.at < 5 }) != true {
            t.soundAt = CACurrentMediaTime()
        }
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
}
