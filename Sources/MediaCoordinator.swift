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
    /// last: it began or stopped after every other player, so macOS gives it a play too.
    func canSendMediaKey(for w: Tile, trackKey: String?, want: Bool?, last: Bool = false) -> Bool {
        let otherSounding = tiles.values.contains {
            // Chrome sends no notice when a sound ends: the title of one that went quiet still says "Audio playing"
            $0 !== w
                && ($0.media == .audio || $0.quietAt <= 0 && soundSaid(title: $0.tabTitle ?? "", tabs: []) != nil)
        }
        guard !otherSounding else { return false }
        return playing.allSatisfy { $0.key == trackKey || (!$0.on && (want == false || want == true && last)) }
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

    /// When Core Audio confirms a browser is outputting sound and AX exposes no audio label on any of its windows,
    /// identifies the sole open window of that browser (never guessing when 2+ windows exist).
    static func singleWindowAudioFallback(
        for bundleID: String,
        candidates: [(id: CGWindowID, bundleID: String?, isWeb: Bool, isAudio: Bool)]
    ) -> CGWindowID? {
        // Safari's sound comes from a WebKit helper that every app with a web view has (Mail): it proves nothing.
        // Safari says itself which window sounds. Firefox and Zen share one helper too: with both here it is a guess.
        let engine = { (b: String?) in b.flatMap { BrowserRegistry.shared.anyAdapter(for: $0)?.engine } }
        guard engine(bundleID) != .webkit,
            engine(bundleID) != .gecko
                || !candidates.contains(where: { $0.bundleID != bundleID && engine($0.bundleID) == .gecko })
        else { return nil }
        let same = candidates.filter { !$0.isWeb && $0.bundleID == bundleID }
        guard same.count == 1, !same[0].isAudio else { return nil }
        return same[0].id
    }

    /// Pure throttle rule for `lookMedia`: Core Audio `SoundWatch` events pass `force: true` so playback starts
    /// surface immediately instead of waiting out the 15 s idle backoff.
    static func shouldSkipLookMedia(
        force: Bool, hasSoundWatch: Bool, mediaOn: Bool, anyActive: Bool, mediaAgain: Bool, elapsed: Double
    ) -> Bool {
        !force && hasSoundWatch && !mediaOn && !anyActive && !mediaAgain && elapsed < 15.0
    }

    /// Sound in the strip. Every 2 s: does any Chrome process play or record audio (Core Audio)? Only then the
    /// tab strips are read, off the main thread, for a tab whose name says it plays or records. Asking every
    /// tab of every window every 2 s (about 370 round trips) on axQueue made a jump's raise wait. So this has
    /// its own queue; all windows are asked only when sound starts and every 10 s, and the 2 s looks ask only
    /// windows showing a mark.
    func lookMedia(force: Bool = false) {
        guard !Tile.quitting else { return }
        let asked = CACurrentMediaTime()
        if CanvasView.shouldSkipLookMedia(
            force: force, hasSoundWatch: soundWatch != nil, mediaOn: mediaOn,
            anyActive: tiles.values.contains(where: { $0.media != .quiet }), mediaAgain: mediaAgain,
            elapsed: asked - mediaAt)
        {
            return
        }
        if !force, window?.isOnActiveSpace == false, playBar == nil, !mediaAgain, asked - mediaAt < 6.0 { return }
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
                $0.isWeb ? ($0.appName ?? "", $0.profile) : nil as (String, String?)?,
                $0.app?.bundleIdentifier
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
        // Expand with WebKit/Gecko audio helper prefixes so Core Audio detects Safari, Safari TP, and Firefox sound.
        let baseIDs = Set(all.compactMap { $0.0.app?.bundleIdentifier }).union(BrowserRegistry.shared.enabledBundleIDs)
        let ids = BrowserRegistry.shared.audioBundlePrefixes(for: baseIDs)
        let npID = nowPlayingTileID
        let npOn = nowPlayingOn
        let npSong = npID.flatMap { tiles[$0]?.song?.title } ?? ""
        let soundOnAtSnapshot = soundOnAt
        if sweep { sweptAt = asked }  // by the clock: a sound or a new title asks for a look too
        mediaBusy = true
        let marked = tiles.values.contains { $0.media == .recording }
        mediaQueue.async {
            let on = chromeAudioState(ids)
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
                if !on.output, self.nowPlayingOn, npID == self.nowPlayingTileID { self.nowPlayingOn = false }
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
            }.map { ($0.0, $0.1, $0.2, $0.4, $0.5, $0.6) }
            var old: [Tile] = []
            let pages = ws.compactMap(\.0.songPage)
            if on.output, canvasVisible, !pages.isEmpty {
                pages.forEach(stirPage)
                usleep(25_000)
            }  // a covered page tells what changed only when asked
            var found = ws.map {
                t, ax, strip, title, web, bundleID
                    -> (Tile, Media, AXUIElement?, String?, Song?, SongSpot?, Bool?, Bool) in
                guard on.output || on.input else { return (t, .quiet, strip, nil, nil, nil, nil, false) }
                let title = axString(ax, kAXTitleAttribute) ?? title
                let s = strip ?? findTabStrip(ax)
                let names = s.map(tabNames) ?? []
                // The title of now: Chrome sends no notice when a sound ends, and the kept one said
                // "Audio playing" for good.
                var resolvedOf = soundSaid(title: title, tabs: names)
                var inFront = soundSaid(title: title, tabs: []) != nil
                var m = mediaSaid(title: title, tabs: names)
                // Browsers like Safari, Safari TP, and Firefox omit "Audio playing" from window titles and expose
                // a toolbar/tab mute button instead; inspect non-web chrome only when Core Audio hears that browser.
                if m == .quiet, on.output, web == nil,
                    BrowserRegistry.shared.matchesAudioOutput(tileBundleID: bundleID, outputBundles: on.outputBundles)
                {
                    var ca = chromeWindowAudio(ax, title: title)
                    if !ca.audible, sweep || asked - soundOnAtSnapshot < 6 {
                        var page = pageIn(ax)
                        if page == nil, let pid = t.pid {
                            BrowserRegistry.shared.wakeBrowserAX(bundleID: bundleID, pid: pid)
                            usleep(60_000)
                            ca = chromeWindowAudio(ax, title: title)
                            page = pageIn(ax)
                        }
                        if !ca.audible, let page, keysIn(page)[1].flatMap(keyPlays) == true { ca = (true, true, nil) }
                    }
                    if ca.audible {
                        m = .audio
                        inFront = ca.inFront
                        resolvedOf = ca.tabTitle ?? BrowserRegistry.shared.cleanTitle(title, bundleID: bundleID)
                    }
                }
                // Keep MediaRemote-reported audio alive on browsers (Safari, Safari TP, Firefox, Dia) whose AX tab
                // trees don't always carry Chrome's "Audio playing" suffix.
                if on.output && npOn && t.id == npID && m == .quiet {
                    m = .audio
                    inFront = titlesMatch(title, npSong)  // macOS says which app plays, not which tab
                    resolvedOf = resolvedOf ?? BrowserRegistry.shared.cleanTitle(title, bundleID: bundleID)
                }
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
                    if web == nil || t.songName == nil, says == true, resolvedOf == nil, asked - t.playedAt > 4 {
                        m = .quiet
                    }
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
                    // a mark that stood there before this app looked, of a song that does not move on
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
                    inFront, let page = pageIn(ax)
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
                let song = m == .audio ? web.map { self.songOf(t, ax, resolvedOf ?? title, $0.0, $0.1) } : nil
                // the first look at a player: its mark may be an old one
                let told = says ?? (song == nil ? nil : t.songKeysHeard[1].flatMap(keyPlays))
                if told == false { m = .quiet }
                if says == nil, let told { t.keySaid = told }  // a player found again: lookKeys compares with this one
                let post =
                    web == nil && m == .audio
                    // a page of posts in a window with tabs; any other: the tab's title
                    ? (inFront ? self.posted(t, ax) : nil) ?? Song() : nil
                return (
                    t, m, names.isEmpty ? nil : s, resolvedOf, song ?? post,
                    song == nil && !(web == nil && own != nil) ? nil : t.songBar.flatMap(sliderSpot), told, inFront
                )  // no names: the list is gone (tabs moved to the side), found again at the next look
            }
            // Single-window Core Audio fallback for custom-chrome browsers (e.g. Edge, Dia, Firefox) when Core Audio
            // confirms output and AX exposes no audio label: never guesses when 2+ windows of that browser are open.
            if on.output {
                let allCandidates = all.map { a -> (id: CGWindowID, bundleID: String?, isWeb: Bool, isAudio: Bool) in
                    let live = found.first(where: { $0.0 === a.0 })
                    return (
                        id: a.0.id, bundleID: a.6, isWeb: a.5 != nil,
                        isAudio: live.map { $0.1 == .audio } ?? false
                    )
                }
                let uniqueBundles = Set(all.compactMap(\.6))
                for bid in uniqueBundles
                where BrowserRegistry.shared.matchesAudioOutput(tileBundleID: bid, outputBundles: on.outputBundles) {
                    guard let soleID = CanvasView.singleWindowAudioFallback(for: bid, candidates: allCandidates),
                        let idx = found.firstIndex(where: { $0.0.id == soleID })
                    else { continue }
                    let rawTitle = axString(ws[idx].1, kAXTitleAttribute) ?? ws[idx].3
                    let clean = BrowserRegistry.shared.cleanTitle(rawTitle, bundleID: bid)
                    found[idx] = (
                        found[idx].0, .audio, found[idx].2, clean, found[idx].4 ?? Song(), found[idx].5, found[idx].6,
                        true
                    )
                }
            }
            // A browser's tab sounds, and Chrome says that at once: a web app whose mark stood there
            // before this app looked, and that nothing proved since (a new title, a slider that moved),
            // has an old one. At the start, YouTube Music's mark took the bar from a page that was
            // playing.
            if zip(found, ws).contains(where: { $0.1 == .audio && $1.4 == nil }) {
                for (i, w) in ws.enumerated() where found[i].1 == .audio && w.4 != nil && !w.0.songNew {
                    w.0.songOld = axString(w.1, kAXTitleAttribute)
                    found[i] = (w.0, .quiet, found[i].2, nil, nil, nil, nil, false)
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
                for (t, m, s, of, song, spot, says, inFront) in found where self.tiles[t.id] === t {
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
                    t.frontAudio = m == .audio && inFront  // after setMedia: it asks what was true until now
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

    /// On mediaQueue: the words of the video that moves in a page with no player of its own.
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
        if t.media == .audio, m == .quiet, !t.deaf,
            t.songKeys[1] != nil || t.frontAudio || playAsk[t.id] != nil || CACurrentMediaTime() - t.soundAt > 10
        {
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
