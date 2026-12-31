// Single owner for browser sound detection, song metadata reading, album art capture, and safe video pause dispatch.
import AppKit
import ScreenCaptureKit

/// Thread-safe caches for browser AX lookups on `mediaQueue` so missing tab strips and unchanged video pages
/// are not re-walked on every 2 s poll.
final class MediaLookupCache {
    struct SongCacheEntry {
        var title: String
        var playing: Bool
        var size: CGSize
        var at: Double
        var song: Song
        var isKept: Bool = false
    }
    private let lock = NSLock()
    private var tabStripMissAt: [CGWindowID: Double] = [:]
    private var postedByID: [CGWindowID: (title: String, part: String, at: Double, song: Song?)] = [:]
    private var songByID: [CGWindowID: SongCacheEntry] = [:]

    func shouldSkipTabStripSearch(for id: CGWindowID, now: Double, ttl: Double = 10.0) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let at = tabStripMissAt[id] else { return false }
        return now - at < ttl
    }

    func recordTabStripMiss(for id: CGWindowID, at now: Double) {
        lock.lock()
        tabStripMissAt[id] = now
        lock.unlock()
    }

    func clearTabStripMiss(for id: CGWindowID) {
        lock.lock()
        tabStripMissAt.removeValue(forKey: id)
        lock.unlock()
    }

    func cachedPosted(
        for id: CGWindowID, title: String, partKey: String, now: Double,
        positiveTTL: Double = 12.0, negativeTTL: Double = 4.0
    ) -> (hit: Bool, song: Song?) {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = postedByID[id], entry.title == title, entry.part == partKey else { return (false, nil) }
        let ttl = entry.song != nil ? positiveTTL : negativeTTL
        guard now - entry.at < ttl else { return (false, nil) }
        return (true, entry.song)
    }

    func storePosted(for id: CGWindowID, title: String, partKey: String, at now: Double, song: Song?) {
        lock.lock()
        postedByID[id] = (title, partKey, now, song)
        lock.unlock()
    }

    /// Returns a cached `songOf()` result for `(windowID, title, playing)` with a cooldown on resize-only
    /// changes so Focus/Split/fullscreen resizes never re-walk 1,000+ AX nodes when the track did not change.
    /// Fallback `kept` entries expire within 2.0 s so bare-title PWAs re-read promptly on track transitions.
    func cachedSong(
        for id: CGWindowID, title: String, playing: Bool, size: CGSize, now: Double,
        resizeCooldown: Double = 8.0, stableTTL: Double = 15.0
    ) -> Song? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = songByID[id], entry.title == title, entry.playing == playing else { return nil }
        let sameSize = abs(entry.size.width - size.width) <= 2 && abs(entry.size.height - size.height) <= 2
        let baseTTL = sameSize ? stableTTL : resizeCooldown
        let ttl = entry.isKept ? min(2.0, baseTTL) : baseTTL
        guard now - entry.at < ttl else { return nil }
        return entry.song
    }

    func storeSong(
        for id: CGWindowID, title: String, playing: Bool, size: CGSize, at now: Double, song: Song,
        isKept: Bool = false
    ) {
        lock.lock()
        songByID[id] = SongCacheEntry(
            title: title, playing: playing, size: size, at: now, song: song, isKept: isKept)
        lock.unlock()
    }

    func invalidate(for id: CGWindowID) {
        lock.lock()
        tabStripMissAt.removeValue(forKey: id)
        postedByID.removeValue(forKey: id)
        songByID.removeValue(forKey: id)
        lock.unlock()
    }

    func prune(keeping validIDs: Set<CGWindowID>) {
        lock.lock()
        tabStripMissAt = tabStripMissAt.filter { validIDs.contains($0.key) }
        postedByID = postedByID.filter { validIDs.contains($0.key) }
        songByID = songByID.filter { validIDs.contains($0.key) }
        lock.unlock()
    }
}

struct MediaState {
    var sweptAt = -99.0
    var soundOnAt = -99.0
    var songSpots: [String: SongSpot] = [:]
    var activeOutputPIDs: Set<pid_t> = []
    var burstItems: [DispatchWorkItem] = []
    var burstArmedAt = -99.0
    var forceAgain = false
    var appArt: [String: (title: String, image: CGImage)] = [:]
    var videoCutPending: Set<CGWindowID> = []
    var videoCutGen: [CGWindowID: UInt64] = [:]
    var artGen: [CGWindowID: UInt64] = [:]
    var artRank: [CGWindowID: Int] = [:]
    var lastArtHash: [CGWindowID: Int] = [:]
    var lastArtFreshGen: [CGWindowID: UInt64] = [:]
    var onsetGen: [CGWindowID: UInt64] = [:]
    var drmOut: [CGWindowID: DRMOutWatch] = [:]
    var cache = MediaLookupCache()
    var mediaDirty = false
    var artDirty: Set<CGWindowID> = []
    var lastBridgeAudioSig = ""
    var pipProbeAt = -99.0
    var pipProbeBackoff = 1.5
    var pipProbing = false
    var pipProbeGen: UInt64 = 0
    var musicHeard = false
    var terminateObserver: NSObjectProtocol?
    var lastPrunedTileCount = -1
    var again = false
    var busy = false
    var known = false
    var at = 0.0
    var on = false
}

struct PIDWindowAudioCandidate {
    let id: CGWindowID
    let pid: pid_t
    let isMinimized: Bool
    let isAudio: Bool
    let isActiveOrFocused: Bool
    let hasActivePlayerOrVideo: Bool
    var bundleID: String? = nil
    var isWeb: Bool = false
}

/// True when a web-app shim (`isWeb == true`) could be producing the active CoreAudio output/input:
/// matches either the shim's own PID/bundle or its host browser family (Chrome PWAs emit audio through their
/// host browser's Audio Service helper), and treats a nil bundle ID (synthetic test tiles) as eligible only while
/// tracked audio output or input is active.
func webAppMatchesAudio(
    pid: pid_t, bundleID: String?, outputPIDs: Set<pid_t>, inputPIDs: Set<pid_t>,
    outputBundles: Set<String>, inputBundles: Set<String>, anyOutput: Bool, anyInput: Bool
) -> Bool {
    guard anyOutput || anyInput else { return false }
    if outputPIDs.contains(pid) || inputPIDs.contains(pid) { return true }
    guard let bundleID, !bundleID.isEmpty else { return true }
    let reg = BrowserRegistry.shared
    if reg.matchesAudioOutput(tileBundleID: bundleID, outputBundles: outputBundles)
        || reg.matchesAudioOutput(tileBundleID: bundleID, outputBundles: inputBundles)
    {
        return true
    }
    if let host = reg.hostBrowser(of: bundleID) {
        return reg.matchesAudioOutput(tileBundleID: host, outputBundles: outputBundles)
            || reg.matchesAudioOutput(tileBundleID: host, outputBundles: inputBundles)
    }
    return false
}

/// True only when it is safe to walk a window's `AXWebArea` DOM.
/// By default (`readOnly == false`), eager DOM accessibility activation (`openKey`/`askOpen`) is restricted strictly
/// to isolated web-app processes (`isWeb == true`); `readOnly == true` permits passive read-only lookups (`posted`,
/// delayed `askVideos`) on non-focused active front tabs without ever writing `AXEnhancedUserInterface`.
func canInspectBrowserDOM(
    isWeb: Bool, isAudio: Bool, inFront: Bool, isFocusedWindow: Bool, isFocusedBrowserProcess: Bool,
    readOnly: Bool = false
) -> Bool {
    if isWeb { return isAudio }
    return readOnly && isAudio && inFront && !isFocusedWindow && !isFocusedBrowserProcess
}

/// True when a window transitioning from `.audio` to `.quiet` should remain in `playHeld` (5-minute PlayBar
/// resume slot). Rejects short notification chimes (< 3 s) from Gmail/Slack unless explicitly paused by the user.
func shouldHoldPausedTrack(
    playedDuration: Double, hasUserPlayAsk: Bool, hasPlayerKey: Bool, isNowPlaying: Bool, videoRounds: Int,
    frontAudio: Bool, isDeaf: Bool
) -> Bool {
    guard !isDeaf else { return false }
    if hasUserPlayAsk { return true }
    guard playedDuration >= 3.0 else { return false }
    return hasPlayerKey || isNowPlaying || videoRounds >= 2 || frontAudio
}

/// Identifies the window to surface immediately (< 200 ms) when CoreAudio confirms `pid` started outputting audio
/// before any browser tab title has updated:
/// - Never spills audio onto a host browser's silent windows when a sibling web-app shim of the same browser family
///   is open (because Chrome PWAs share Chrome's audio helper PID), while never self-blocking a PWA on its own PID.
/// - 1 visible/unminimized window of `pid`: surface immediately across all 7 browsers & PWAs.
/// - 2+ windows of `pid`: surface only a unique window with an active player/video (never guesses a focused
///   non-media tab).
func instantPIDAudioWindow(
    for pid: pid_t, freshOnset: Bool, candidates: [PIDWindowAudioCandidate]
) -> CGWindowID? {
    _ = freshOnset
    guard pid > 1 else { return nil }
    let same = candidates.filter { $0.pid == pid && !$0.isMinimized }
    guard !same.isEmpty, !same.contains(where: \.isAudio) else { return nil }
    let targetIsHostBrowser = !same.contains(where: \.isWeb)
    let targetHosts = Set(
        same.compactMap { $0.bundleID.map { BrowserRegistry.shared.hostBrowser(of: $0) ?? $0 } })
    if targetIsHostBrowser, !targetHosts.isEmpty {
        let hasSiblingWeb = candidates.contains { c in
            guard c.isWeb, c.pid != pid, let bid = c.bundleID else { return false }
            let host = BrowserRegistry.shared.hostBrowser(of: bid) ?? bid
            return targetHosts.contains(host)
        }
        if hasSiblingWeb
            && (candidates.contains(where: { $0.isWeb && $0.isAudio })
                || !same.contains(where: \.hasActivePlayerOrVideo))
        {
            return nil
        }
    }
    if same.count == 1 { return same[0].id }
    let withPlayer = same.filter(\.hasActivePlayerOrVideo)
    if withPlayer.count == 1 { return withPlayer[0].id }
    return nil
}

/// A web app shows in the bar before its page is read (0.15 to 2.3 s): only when its own button says that it plays, or
/// its mark is new. An old mark is what Chrome leaves in the title after a pause: a paused player flashed a pill.
func earlyPill(own: Bool?, newMark: Bool) -> Bool { own == true || own == nil && newMark }

let staleWebMarkClearDelay: Double = 1.0  // under the last look of a start, at 1.10 s

/// When a host browser's CoreAudio helper PID outputs freshly while a sibling Chrome PWA is open, attributes the
/// onset to the focused, non-minimized sibling web app instead of waiting for Chrome's tab title marker.
func focusedSiblingWebAudioWindow(
    forHostPID pid: pid_t, hostBundleID: String?, freshOnset: Bool, candidates: [PIDWindowAudioCandidate]
) -> CGWindowID? {
    guard freshOnset, pid > 1, !candidates.contains(where: \.isAudio) else { return nil }
    let host = hostBundleID.map { BrowserRegistry.shared.hostBrowser(of: $0) ?? $0 }
    guard let host else { return nil }
    let matches = candidates.filter { c in
        guard c.isWeb, c.isActiveOrFocused, !c.isMinimized, let bid = c.bundleID else { return false }
        let cHost = BrowserRegistry.shared.hostBrowser(of: bid) ?? bid
        return cHost == host
    }
    return matches.count == 1 ? matches[0].id : nil
}

extension CanvasView {
    /// Pure gate for background media polling (`lookMedia`, `SoundWatch`, `Song` lookups): stays completely idle
    /// when Now Playing bar and MiniPlayer are both off and no browser PiP window is active.
    static func shouldTrackMedia(playBar: Bool, miniVideo: Bool, activePiP: Bool) -> Bool {
        playBar || miniVideo || activePiP
    }

    var needsMediaTracking: Bool {
        CanvasView.shouldTrackMedia(
            playBar: Settings.shared.bool(.playBar),
            miniVideo: Settings.shared.bool(.miniVideo),
            activePiP: pip != nil)
    }

    /// True whenever Chukki's canvas cannot be seen (another Space, occluded, hidden, or sleeping).
    /// Headless/offscreen test canvases (`window == nil`) keep `outOfSight == false` so tests run normally.
    var isMediaAway: Bool {
        outOfSight || NSApp.isHidden || systemAsleep
    }

    /// Returns true only when no other window or playing track could steal a system media key.
    /// last: it began or stopped after every other player, so macOS gives it a play too.
    func canSendMediaKey(for w: Tile, trackKey: String?, want: Bool?, last: Bool = false) -> Bool {
        let otherSounding = tiles.values.contains {
            // Chrome sends no notice when a sound ends: the title of one that went quiet still says "Audio playing"
            $0 !== w
                && ($0.media == .audio || $0.quietAt <= 0 && soundSaid(title: $0.tabTitle ?? "", tabs: []) != nil)
        }
        guard !otherSounding else { return false }
        return playing.allSatisfy {
            $0.key == trackKey || (!$0.on && (want == false || want == nil && last || want == true && last))
        }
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
    /// identifies the sole open window of that browser (never guessing when 2+ windows exist or when an audible
    /// web-app shim of the same browser family already accounts for the sound).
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
        let targetHost = BrowserRegistry.shared.hostBrowser(of: bundleID) ?? bundleID
        let familyAlreadyAudible = candidates.contains { c in
            guard c.isAudio || c.isWeb, let bid = c.bundleID else { return false }
            let host = BrowserRegistry.shared.hostBrowser(of: bid) ?? bid
            return host == targetHost
        }
        guard !familyAlreadyAudible else { return nil }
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

    /// Schedules lightweight post-onset checks (+150 ms, +450 ms, +1100 ms) so browsers that expose AX tab audio
    /// 150-900 ms after CoreAudio starts are caught immediately, cancelling remaining bursts once locked in.
    func armMediaOnsetBursts(at now: Double) {
        guard !isMediaAway else { return }
        guard now - mediaState.burstArmedAt > 1.15 else { return }
        cancelMediaOnsetBursts()
        mediaState.burstArmedAt = now
        for delay in [0.15, 0.45, 1.10] {
            let item = DispatchWorkItem { [weak self] in
                guard let self, !Tile.quitting else { return }
                if self.isMediaAway || self.hasLockedActiveTrackAndCover() {
                    self.cancelMediaOnsetBursts()
                    return
                }
                self.lookMedia(force: true, burst: true)
            }
            mediaState.burstItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    func cancelMediaOnsetBursts() {
        for item in mediaState.burstItems { item.cancel() }
        mediaState.burstItems.removeAll(keepingCapacity: true)
    }

    /// Clears stale track metadata, cover art, and lookup caches when a tile's normalized page title moves to a
    /// different track or video. Also intended as the 1-line hook from `chromeRetitled()` in `CanvasView+Stage.swift`.
    func invalidateStaleMediaForTitleChange(_ t: Tile, newPage: String) {
        let hadStale = t.art != nil || t.artOf != nil || t.song != nil || t.soundOf != nil
        guard hadStale || t.media != .quiet else { return }
        let trimmed = newPage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isBareAppTitle(trimmed, app: t.appName) else { return }
        if let cur = t.song?.title, !cur.isEmpty, titlesMatch(trimmed, cur) { return }
        if (t.song?.title ?? "").isEmpty {
            if let so = t.soundOf, !so.isEmpty, titlesMatch(trimmed, so) { return }
            if let played = t.playedOn, !played.isEmpty, titlesMatch(trimmed, played) { return }
        }
        t.art = nil
        t.artOf = nil
        t.soundOf = nil
        t.song = nil
        mediaState.cache.invalidate(for: t.id)
        mediaState.artGen[t.id] = (mediaState.artGen[t.id] ?? 0) &+ 1
        mediaState.videoCutGen[t.id] = (mediaState.videoCutGen[t.id] ?? 0) &+ 1
        mediaState.lastArtFreshGen[t.id] = nil
        if nowPlayingTileID == t.id {
            nowPlayingTileID = nil
            nowPlayingOn = false
        }
        let tile = t
        mediaQueue.async {
            tile.songName = nil
            tile.songAt = -99
            tile.songHeard = Song()
        }
        if hadStale {
            playBar?.newPicture(of: t.id)
            if t.media == .audio && !isMediaAway {
                lookMedia(force: true)
            }
        }
    }

    /// True once at least one active track has locked in both its identity and its album art or video frame.
    func hasLockedActiveTrackAndCover() -> Bool {
        let activeTiles = tiles.values.filter { $0.window != nil && !$0.closing && $0.media == .audio }
        if !activeTiles.isEmpty {
            return activeTiles.allSatisfy { t in
                if let song = t.song, song.cover != nil {
                    return t.art != nil && t.artOf == song.title
                }
                if t.art != nil, let artOf = t.artOf {
                    let curTitle = t.song?.title ?? t.soundOf ?? ""
                    let artTitle = artOf.components(separatedBy: "|").first ?? artOf
                    if !curTitle.isEmpty, titlesMatch(artTitle, curTitle) { return true }
                }
                if t.videoAt > 0, !t.videoPart.isNull { return true }
                let named = !(t.soundOf ?? "").isEmpty || !(t.song?.title ?? "").isEmpty
                return named && t.songKeys[1] != nil
            }
        }
        let activeApps = appTracks.values.filter(\.on)
        if !activeApps.isEmpty {
            return activeApps.allSatisfy { tr in
                !tr.title.isEmpty && mediaState.appArt[tr.app]?.title == tr.title
            }
        }
        return false
    }

    func lookMedia(force: Bool = false) {
        lookMedia(force: force, burst: false)
    }

    /// Sound in the strip. CoreAudio `SoundWatch` fires `force: true` at t = 0 (< 15 ms); setting `soundOnAt`
    /// synchronously before computing `sweep` and arming +150/+450/+1100 ms bursts prevents the old 9.5 s `sweptAt`
    /// lockout while browsers populate their AX audio markers.
    func lookMedia(force: Bool, burst: Bool) {
        guard !Tile.quitting else { return }
        guard needsMediaTracking else {
            cancelMediaOnsetBursts()
            mediaOn = false
            mediaAgain = false
            mediaState.forceAgain = false
            mediaState.mediaDirty = false
            keyClock?.invalidate()
            keyClock = nil
            return
        }
        let away = isMediaAway
        setCanvasMediaAway(away)
        // Suspend all browser AX and CoreAudio polling while Chukki is out of sight; remember dirty state so
        // returning to sight runs one immediate sync.
        if away {
            if force {
                mediaState.mediaDirty = true
                cancelMediaOnsetBursts()
            }
            return
        }
        var effectiveForce = force
        if mediaState.mediaDirty {
            mediaState.mediaDirty = false
            effectiveForce = true
        }
        NowPlayingBridge.shared.fetchIfDirty()
        NativeMusicBridge.shared.flushPendingArtwork()
        if !mediaState.artDirty.isEmpty {
            let dirtyIDs = mediaState.artDirty
            mediaState.artDirty.removeAll()
            for id in dirtyIDs {
                if let t = tiles[id], t.window != nil, !t.closing, t.song != nil,
                    t.artOf != t.song?.title || t.art == nil
                {
                    artLater(t)
                }
            }
        }
        let asked = CACurrentMediaTime()
        if effectiveForce {
            // Set soundOnAt synchronously before `mediaBusy` or `sweep` so t = 0 and queued follow-ups always sweep.
            if !burst {
                soundOnAt = asked
                armMediaOnsetBursts(at: asked)
            } else if soundOnAt < 0 {
                soundOnAt = asked
            }
        }
        if CanvasView.shouldSkipLookMedia(
            force: effectiveForce, hasSoundWatch: soundWatch != nil, mediaOn: mediaOn,
            anyActive: tiles.values.contains(where: { $0.media != .quiet }), mediaAgain: mediaAgain,
            elapsed: asked - mediaAt)
        {
            return
        }
        layoutPlay()
        guard !mediaBusy else {
            mediaAgain = true
            if effectiveForce { mediaState.forceAgain = true }
            return
        }  // a hung Chrome: no pile of looks on mediaQueue, one when this ends
        let focusID = (inside ?? focus)?.id
        let focusedBrowserPIDs = focusedMultiTabBrowserPIDs()
        let all = tiles.values.filter { $0.window != nil && $0.ax != nil }.map {
            (
                $0, $0.ax!, $0.isWeb ? nil : $0.tabStrip,
                // Web apps have no tab strip; only inspect their window title.
                $0.media != .quiet,
                // Main thread's
                $0.tabTitle ?? $0.window?.title ?? "",
                $0.isWeb ? ($0.appName ?? "", $0.profile) : nil as (String, String?)?,
                $0.app?.bundleIdentifier,
                $0.pid ?? 0,
                $0.paused == .minimized,
                $0.id == focusID,
                $0.incognito,
                $0.videoAt > 0
            )
        }
        let usedByID = Dictionary(uniqueKeysWithValues: all.map { ($0.0.id, $0.0.used) })
        let wasAudioIDs = Set(all.filter { $0.3 }.map { $0.0.id })
        let shown = all.contains { $0.3 }
        let canvasVisible = window?.occlusionState.contains(.visible) != false && window?.isOnActiveSpace != false
        let sweep =
            effectiveForce
            || asked - sweptAt > 9.5 || !mediaOn
            // Chrome marks the page up to 4 s after its sound
            || asked - soundOnAt < 5
            // After a press of the bar's key, all windows at each look (strayKey). Otherwise all
            // windows at the first look that hears sound, then every 10 s (not every look while no mark
            // shows: Edge playing music, a silent AudioContext).
            || asked - (playAsk.values.map(\.at).max() ?? -99) < 12
        // Zero-AX fast path: when the optional MV3 ExtensionBridge is connected, map live audible tabs per window so
        // mediaQueue skips AX tab-strip walks for covered Chromium windows.
        var bridgeAudioByID: [CGWindowID: (audible: Bool, inFront: Bool, title: String?)] = [:]
        if BrowserRegistry.shared.isBridgeConnected {
            for t in tiles.values where !t.isWeb {
                let wt = t.tabTitle ?? t.window?.title ?? ""
                let bridgeTabs = BrowserRegistry.shared.bridgeTabs(
                    forWindowID: t.id, title: wt, bundleID: t.app?.bundleIdentifier)
                guard !bridgeTabs.isEmpty else { continue }
                if let playing = bridgeTabs.first(where: { $0.audible && !$0.muted }) {
                    let inFront = playing.active || titlesMatch(wt, playing.title)
                    bridgeAudioByID[t.id] = (true, inFront, playing.title)
                    if t.media == .quiet { setMedia(t, .audio) }
                    t.soundOf = playing.title
                } else {
                    bridgeAudioByID[t.id] = (false, false, nil)
                }
            }
        }
        // Expand with WebKit/Gecko audio helper prefixes plus Music & Spotify so CoreAudio tracks all players.
        let baseIDs =
            Set(all.compactMap { $0.0.app?.bundleIdentifier })
            .union(BrowserRegistry.shared.enabledBundleIDs)
            .union(NativeMusicBridge.supportedApps)
        let ids = BrowserRegistry.shared.audioBundlePrefixes(for: baseIDs)
        let checkDesktopShare = hasAutoHideZone
        let npID = nowPlayingTileID
        let npOn = nowPlayingOn
        let npSongObj = npID.flatMap { tiles[$0]?.song }
        let npSong = npSongObj?.title ?? ""
        let soundOnAtSnapshot = soundOnAt
        let prevOutputPIDs = mediaState.activeOutputPIDs
        let activeTrackedMusicApps = Set(appTracks.values.filter(\.on).map(\.app))
        mediaBusy = true
        mediaQueue.async { [weak self] in
            guard let self else { return }
            let on = chromeAudioState(ids)
            let desktopCallActive: Bool = {
                guard checkDesktopShare else { return false }
                if #available(macOS 14.2, *) {
                    return hasExternalCallInput(entries: SoundWatch.currentEntries(), browserPrefixes: ids)
                }
                return false
            }()
            let newlyStartedPIDs = on.outputPIDs.subtracting(prevOutputPIDs)
            defer {
                DispatchQueue.main.async {  // after the marks below
                    self.mediaBusy = false
                    if checkDesktopShare {
                        _ = self.syncZonesWithScreenShare(desktopSharing: desktopCallActive)
                    }
                    if sweep, on.output || on.input || !effectiveForce {
                        self.sweptAt = asked
                    }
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
                    if self.hasLockedActiveTrackAndCover() {
                        self.cancelMediaOnsetBursts()
                    } else if burst, !on.output, !on.input,
                        !self.tiles.values.contains(where: { $0.media != .quiet })
                    {
                        self.cancelMediaOnsetBursts()
                    }
                    if self.mediaAgain {
                        let rerunForce = self.mediaState.forceAgain
                        self.mediaAgain = false
                        self.mediaState.forceAgain = false
                        self.lookMedia(force: rerunForce)
                    }
                }
            }
            if on.output {
                NativeMusicBridge.shared.probeIfOutputting(
                    outputBundles: on.outputBundles, activeTrackedApps: activeTrackedMusicApps,
                    { [weak owner = self] update in
                        owner?.applyNativeMusicUpdate(update, resolveArt: false)
                    },
                    onArt: { [weak owner = self] resolvedApp, resolvedTitle, img in
                        owner?.applyResolvedNativeArt(app: resolvedApp, title: resolvedTitle, image: img)
                    })
            }
            // Reconcile Dia/Arc pre-existing Private windows once per window via cached AX markers off-main.
            var diaPrivateFound: [CGWindowID] = []
            for a in all where a.6.map(DiaAdapter.ownsBundle) == true && !a.10 {
                if let cached = DiaAdapter.cachedPrivate(windowID: a.0.id) {
                    if cached { diaPrivateFound.append(a.0.id) }
                } else {
                    DiaAdapter.recordWindowAX(id: a.0.id, element: a.1)
                    if DiaAdapter.cachedPrivate(windowID: a.0.id) == true {
                        diaPrivateFound.append(a.0.id)
                    }
                }
            }
            DispatchQueue.main.async {
                let was = self.mediaOn
                self.mediaOn = on.output || on.input
                self.mediaState.activeOutputPIDs = on.outputPIDs
                if (self.mediaOn && !was) || !newlyStartedPIDs.isEmpty {
                    self.soundOnAt = asked
                    self.wakeMediaTimer()
                    self.armMediaOnsetBursts(at: asked)
                }
                if !on.output, self.nowPlayingOn, npID == self.nowPlayingTileID { self.nowPlayingOn = false }
                for id in diaPrivateFound {
                    if let t = self.tiles[id], !t.incognito {
                        t.incognito = true
                        self.name(t)
                    }
                }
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
            let ws = all.filter {
                // Always inspect active media tiles, web apps whose own PID or host browser family is outputting,
                // players with known keys, bridge-audible windows, titles carrying audio text, or browser windows
                // whose own PID/bundle is actively outputting audio (quiet browser processes remain 0-IPC).
                let audioMatch =
                    on.outputPIDs.contains($0.7) || on.inputPIDs.contains($0.7)
                    || BrowserRegistry.shared.matchesAudioOutput(tileBundleID: $0.6, outputBundles: on.outputBundles)
                    || BrowserRegistry.shared.matchesAudioOutput(tileBundleID: $0.6, outputBundles: on.inputBundles)
                let webAudioMatch =
                    $0.5 != nil
                    && webAppMatchesAudio(
                        pid: $0.7, bundleID: $0.6, outputPIDs: on.outputPIDs, inputPIDs: on.inputPIDs,
                        outputBundles: on.outputBundles, inputBundles: on.inputBundles,
                        anyOutput: on.output, anyInput: on.input)
                return $0.3 || webAudioMatch || $0.0.songKeysHeard[1] != nil
                    || soundSaid(title: $0.4, tabs: []) != nil
                    || bridgeAudioByID[$0.0.id]?.audible == true
                    || audioMatch
            }.map { ($0.0, $0.1, $0.2, $0.4, $0.5, $0.6, $0.7, $0.9) }
            var old: [Tile] = []
            let recentInputForMark =
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Tile.anyInput) < 3.0
            let pages = ws.compactMap { w -> AXUIElement? in
                guard w.4 != nil || (!w.7 && !focusedBrowserPIDs.contains(w.6)) else { return nil }
                return w.0.songPage
            }
            if on.output, canvasVisible, !pages.isEmpty {
                pages.forEach(stirPage)
                usleep(25_000)
            }  // a covered page tells what changed only when asked
            var found = ws.map {
                t, ax, strip, title, web, bundleID, pid, isFocused
                    -> (
                        Tile, Media, AXUIElement?, String?, Song?, SongSpot?, Bool?, Bool, [AXUIElement?], Bool,
                        AXUIElement?, Bool
                    ) in
                guard on.output || on.input else {
                    return (t, .quiet, strip, nil, nil, nil, nil, false, [nil, nil, nil], false, nil, false)
                }
                let title = axString(ax, kAXTitleAttribute) ?? title
                let titleAudio = soundSaid(title: title, tabs: [])
                var keepStrip = web != nil ? nil : strip
                var names: [String] = []
                var resolvedOf: String?
                var inFront = false
                var m: Media = .quiet
                if let bridge = bridgeAudioByID[t.id], !on.input {
                    // ExtensionBridge already supplies live audible/muted/active state without AX tab walks when
                    // no microphone input is active; active calls still fall through so Meet/Zoom keeps `.recording`.
                    resolvedOf =
                        bridge.audible
                        ? (bridge.title ?? BrowserRegistry.shared.cleanTitle(title, bundleID: bundleID)) : nil
                    inFront = bridge.audible && bridge.inFront
                    m = bridge.audible ? .audio : .quiet
                } else if web != nil {
                    // Chrome PWAs expose their audio indicator in window chrome above AXWebArea (not always in
                    // kAXTitleAttribute). Skip the chrome walk if the title already carries the audio marker
                    // (and no microphone input is active); otherwise walk chrome above AXWebArea only.
                    if titleAudio != nil, !on.input {
                        resolvedOf = titleAudio
                        inFront = true
                        m = mediaSaid(title: title, tabs: [])
                    } else {
                        names = tabNames(ax)
                        resolvedOf = soundSaid(title: title, tabs: names)
                        inFront = resolvedOf != nil
                        m = mediaSaid(title: title, tabs: names)
                    }
                } else if titleAudio != nil, !on.input, t.songKeysHeard[1] == nil || t.keyWas != false {
                    // Front tab already declares audio in the window title: skip walking sibling tabs.
                    resolvedOf = titleAudio
                    inFront = true
                    m = mediaSaid(title: title, tabs: [])
                } else {
                    var s = strip
                    if s == nil,
                        !self.mediaState.cache.shouldSkipTabStripSearch(for: t.id, now: asked)
                            || (effectiveForce && !burst)
                    {
                        if let foundStrip = findTabStrip(ax) {
                            s = foundStrip
                            self.mediaState.cache.clearTabStripMiss(for: t.id)
                        } else {
                            self.mediaState.cache.recordTabStripMiss(for: t.id, at: asked)
                        }
                    }
                    if let s {
                        names = tabNames(s)
                        if names.isEmpty {
                            self.mediaState.cache.recordTabStripMiss(for: t.id, at: asked)
                            keepStrip = nil
                        } else {
                            keepStrip = s
                        }
                    }
                    // The title of now: Chrome sends no notice when a sound ends, and the kept one said
                    // "Audio playing" for good.
                    resolvedOf = soundSaid(title: title, tabs: names)
                    inFront =
                        titleAudio != nil
                        || (resolvedOf.map { !$0.isEmpty && titlesMatch(title, $0) } ?? false)
                    m = mediaSaid(title: title, tabs: names)
                }
                // Attribute active call/microphone recording (e.g. Google Meet) across all 7 browsers & locales.
                if m == .quiet, on.input, on.inputPIDs.contains(pid) {
                    let samePIDCount = all.filter { $0.7 == pid && !$0.8 }.count
                    let callMarked =
                        ([title] + names).contains(where: axChromeCallTextIndicatesRecording)
                        || title.localizedCaseInsensitiveContains("meet - ")
                        || title.localizedCaseInsensitiveContains("google meet")
                    if callMarked || samePIDCount == 1 {
                        m = .recording
                    }
                }
                // Browsers like Safari, Safari TP, Dia, and Firefox omit "Audio playing" from window titles and expose
                // a toolbar/tab mute button instead; inspect non-web chrome ONLY for those browsers when Core Audio
                // hears that browser, and NEVER walk AXWebArea or write AXEnhancedUserInterface/AXManualAccessibility
                // on a quiet or focused multi-tab browser window.
                if m == .quiet, on.output, web == nil, bridgeAudioByID[t.id] == nil,
                    !BrowserRegistry.shared.marksAudioInTitle(for: bundleID),
                    on.outputPIDs.contains(pid)
                        || BrowserRegistry.shared.matchesAudioOutput(
                            tileBundleID: bundleID, outputBundles: on.outputBundles)
                {
                    let ca = chromeWindowAudio(ax, title: title)
                    if ca.audible {
                        m = .audio
                        inFront = ca.inFront
                        resolvedOf = ca.tabTitle ?? BrowserRegistry.shared.cleanTitle(title, bundleID: bundleID)
                    }
                }
                // Keep MediaRemote-reported audio alive on browsers (Safari, Safari TP, Firefox, Dia) whose AX tab
                // trees don't always carry Chrome's "Audio playing" suffix, only when CoreAudio confirms output.
                if on.output && npOn && t.id == npID && m == .quiet
                    && (on.outputPIDs.contains(pid)
                        || BrowserRegistry.shared.matchesAudioOutput(
                            tileBundleID: bundleID, outputBundles: on.outputBundles))
                {
                    m = .audio
                    inFront = titlesMatch(title, npSong)  // macOS says which app plays, not which tab
                    resolvedOf = resolvedOf ?? BrowserRegistry.shared.cleanTitle(title, bundleID: bundleID)
                }
                // A web app whose button is not known yet: one that says Pause proves that it plays, 1 to 4 s before
                // Chrome marks the title, and whatever an old mark says. Only near a start of sound.
                if on.output, web != nil, m != .recording, t.songKeysHeard[1] == nil,
                    m == .audio || asked - soundOnAtSnapshot < 5,
                    !isFocused  // never the page you type in
                        || CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) > 1,
                    let page = t.songPage ?? pageIn(ax)
                {
                    stirPage(page)
                    usleep(25_000)
                    let keys = keysIn(page)
                    if keys[1] != nil {
                        t.songKeysHeard = keys
                        t.songPage = page
                        t.keyGuessed = true
                    }
                }
                if resolvedOf != nil { t.keyGuessed = false }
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
                if own == true, t.keyWas != true { t.playedAt = asked }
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
                    // keyGuessed: a player muted here, or that plays on your phone, says Pause too. Chrome marks one
                    // that sounds in 2 to 4 s; without the mark it was not this one.
                    if web == nil || t.songName == nil || t.keyGuessed, says == true, resolvedOf == nil,
                        asked - t.playedAt > (t.keyGuessed ? 6 : 4)
                    {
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
                    let activeUserPlay =
                        t.songOld != nil && on.output && recentInputForMark
                        && (isFocused || asked - (usedByID[t.id] ?? -99) < 3.0)
                    if activeUserPlay || webSounds(title: title, old: t.songOld, moved: moved) {
                        if t.songOld != nil || moved || activeUserPlay {
                            t.songNew = true
                            t.songAtSec = -1
                        }
                        t.songOld = nil
                    } else {
                        m = .quiet
                        if !stands { old.append(t) }  // its slider stood for 2 s: it does not play
                    }
                } else if web != nil {
                    t.songOld = nil
                    t.songNew = true
                }
                // Never eagerly call openKey()/askOpen() on multi-tab browsers in background lookMedia(): page buttons
                // are discovered lazily on explicit PlayBar clicks when needed, while read-only posted() text stays
                // allowed for non-focused active front tabs without writing AXEnhancedUserInterface.
                let readOnlyDOM = canInspectBrowserDOM(
                    isWeb: web != nil, isAudio: m == .audio, inFront: inFront, isFocusedWindow: isFocused,
                    isFocusedBrowserProcess: focusedBrowserPIDs.contains(pid), readOnly: true)
                // Surface PlayBar immediately on a fresh web-app onset before a cold AX songOf() walk blocks ~2 s.
                if m == .audio, earlyPill(own: own, newMark: t.songNew), let web, !wasAudioIDs.contains(t.id),
                    t.songName == nil || t.songKeysHeard[1] == nil
                {
                    self.surfaceEarlyWebAudio(t, title: resolvedOf ?? title, appName: web.0)
                }
                let song =
                    m == .audio ? web.map { self.songOf(t, ax, pid: pid, resolvedOf ?? title, $0.0, $0.1) } : nil
                // the first look at a player: its mark may be an old one
                let told = says ?? (song == nil ? nil : t.songKeysHeard[1].flatMap(keyPlays))
                if told == false { m = .quiet }
                if says == nil, let told { t.keySaid = told }  // a player found again: lookKeys compares with this one
                let post: Song?
                if web == nil && m == .audio {
                    if let p = readOnlyDOM ? self.posted(t, ax, title: title, isWeb: false) : nil {
                        post = p
                    } else if t.id == npID, npOn, let npSongObj, !npSongObj.title.isEmpty,
                        titlesMatch(title, npSongObj.title) || isBareAppTitle(title, app: t.appName)
                    {
                        post = npSongObj
                    } else {
                        post = Song()
                    }
                } else {
                    post = nil
                }
                return (
                    t, m, keepStrip, resolvedOf, song ?? post,
                    song == nil && !(web == nil && own != nil) ? nil : t.songBar.flatMap(sliderSpot), told, inFront,
                    t.songKeysHeard, t.songSlides, t.songBar, false
                )
            }
            // Instant per-PID CoreAudio surfacing (< 200 ms): when CoreAudio confirms a specific browser PID is
            // outputting audio (including Safari via responsible WebKit.GPU PID and Firefox via plugin-container PID)
            // before any tab title updates, surface its sole visible window or active video/player window at once.
            if on.output {
                let pidCandidates = all.map { a -> PIDWindowAudioCandidate in
                    let live = found.first(where: { $0.0 === a.0 })
                    Tile.lock.lock()
                    let movingVideo = a.0.video.rounds > 0
                    Tile.lock.unlock()
                    let activePlayer = movingVideo || a.11 || (live?.6 == true)
                    return PIDWindowAudioCandidate(
                        id: a.0.id, pid: a.7, isMinimized: a.8,
                        isAudio: live.map { $0.1 == .audio || $0.1 == .recording } ?? false,
                        isActiveOrFocused: a.9, hasActivePlayerOrVideo: activePlayer,
                        bundleID: a.6, isWeb: a.5 != nil)
                }
                let recentUserInput =
                    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Tile.anyInput) < 1.2
                for pid in on.outputPIDs where pid > 1 {
                    let freshOnset =
                        (newlyStartedPIDs.contains(pid) || asked - soundOnAtSnapshot < 1.2) && recentUserInput
                    let hostBid =
                        all.first(where: { $0.7 == pid })?.6
                        ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                    let directHit = instantPIDAudioWindow(
                        for: pid, freshOnset: freshOnset, candidates: pidCandidates)
                    let siblingHit = focusedSiblingWebAudioWindow(
                        forHostPID: pid, hostBundleID: hostBid, freshOnset: freshOnset, candidates: pidCandidates)
                    guard let hitID = directHit ?? siblingHit,
                        let idx = found.firstIndex(where: { $0.0.id == hitID }),
                        found[idx].6 != false,
                        // a guess, only while its page cannot be asked: a page that shows no Pause does not play
                        directHit != nil || pageIn(ws[idx].1) == nil
                    else { continue }
                    let rawTitle = axString(ws[idx].1, kAXTitleAttribute) ?? ws[idx].3
                    let bid = ws[idx].5
                    let clean = BrowserRegistry.shared.cleanTitle(rawTitle, bundleID: bid)
                    let webInfo = ws[idx].4
                    if let webInfo, !wasAudioIDs.contains(hitID),
                        found[idx].0.songName == nil || found[idx].0.songKeysHeard[1] == nil
                    {
                        self.surfaceEarlyWebAudio(found[idx].0, title: clean, appName: webInfo.0)
                    }
                    let resolvedSong =
                        found[idx].4
                        ?? (webInfo.map { self.songOf(found[idx].0, ws[idx].1, pid: ws[idx].6, clean, $0.0, $0.1) }
                            ?? Song())
                    // CoreAudio output does not prove the front tab has an audio marker: keep inFront false and mark
                    // fallback-only so a transient blip never pins a silent window or suppresses a sibling PWA.
                    found[idx] = (
                        found[idx].0, .audio, found[idx].2, clean, resolvedSong,
                        found[idx].5 ?? found[idx].0.songBar.flatMap(sliderSpot), found[idx].6, false,
                        found[idx].0.songKeysHeard, found[idx].0.songSlides, found[idx].0.songBar, true
                    )
                }
                // Bundle-level fallback when CoreAudio reports bundle ID without PID match.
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
                        false, found[idx].0.songKeysHeard, found[idx].0.songSlides, found[idx].0.songBar, true
                    )
                }
            }
            // A browser's tab sounds, and Chrome says that at once: a web app whose mark stood there
            // before this app looked, and that nothing proved since (a new title, a slider that moved),
            // has an old one. At the start, YouTube Music's mark took the bar from a page that was
            // playing. Never let a fallback-only attribution suppress a sibling web app's audio.
            if zip(found, ws).contains(where: { $0.1 == .audio && !$0.11 && $1.4 == nil }) {
                for (i, w) in ws.enumerated() where found[i].1 == .audio && w.4 != nil && !w.0.songNew {
                    w.0.songOld = axString(w.1, kAXTitleAttribute)
                    found[i] = (
                        w.0, .quiet, found[i].2, nil, nil, nil, nil, false, found[i].8, found[i].9, found[i].10, false
                    )
                }
            }
            // The sound goes on and nothing has had it for `staleWebMarkClearDelay`: clear stale pre-launch marks
            // and re-look immediately instead of pinning PlayBar hidden for 12 s.
            if on.output, found.contains(where: { $0.1 == .audio }) { self.soundFrom = asked }
            if let from = self.soundFrom, asked - from > staleWebMarkClearDelay,
                !found.contains(where: { $0.1 == .audio }), !old.isEmpty
            {
                old.forEach { $0.songOld = nil }
                DispatchQueue.main.async { [weak self] in self?.lookMedia(force: true) }
            }
            let guessed = Set(found.filter { $0.0.keyGuessed }.map(\.0.id))
            DispatchQueue.main.async {
                for (t, m, s, of, song, spot, says, inFront, keysHeard, slidesHeard, barHeard, _) in found
                where self.tiles[t.id] === t {
                    t.tabStrip = s
                    t.playGuessed = guessed.contains(t.id)
                    t.keyOn = says == true && !t.playGuessed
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
                                t.art = nil
                                t.artOf = nil
                                self.mediaState.artGen[t.id] = (self.mediaState.artGen[t.id] ?? 0) &+ 1
                                self.mediaState.videoCutGen[t.id] = (self.mediaState.videoCutGen[t.id] ?? 0) &+ 1
                                self.mediaState.lastArtFreshGen[t.id] = nil
                            }
                            var merged = song
                            if sameTitle, merged.by.isEmpty, let oldBy = t.song?.by, !oldBy.isEmpty {
                                merged.by = oldBy
                            }
                            if merged.cover == nil, sameTitle { merged.cover = t.song?.cover }
                            let coverShifted = sameTitle && merged.cover != nil && merged.cover != t.song?.cover
                            t.song = merged
                            if merged.cover != nil {
                                if !sameTitle || t.artOf != merged.title || t.art == nil
                                    || (coverShifted && asked - t.artAt > 1.0)
                                {
                                    self.artLater(t)
                                }
                            } else if !sameTitle {
                                self.playBar?.newPicture(of: t.id)
                            }
                        }
                    } else if song != nil, t.song?.cover != nil, t.artOf != t.song?.title, t.artTries < 6,
                        asked - t.artAt > 3
                    {
                        self.artLater(t)
                        // The view moved when its picture was due: the app's icon stayed for the whole song
                    }
                    if song != nil || !t.isWeb {
                        t.songKeys = keysHeard
                        if t.songKeys[1] != nil { t.deaf = false }
                        t.songSlider = slidesHeard ? barHeard : nil
                    }
                    if let spot, self.sought[t.id].map({ asked > $0 + 1.5 }) ?? true {
                        self.songSpots["\(t.id)"] = spot.after(self.songSpots["\(t.id)"])
                    }
                    if t.media != m, let ax = t.ax { self.chromeRetitled(ax) }
                    if m != .quiet || self.playAsk[t.id] != nil || asked > (self.sought[t.id] ?? -99) + 2 {
                        self.setMedia(t, m)
                        // A player that loads the place you sent it to says for a second that it stands
                    }
                    // Assign soundOf after setMedia so .quiet -> .audio transitions do not wipe the tab title.
                    if let of, !of.isEmpty, !t.isWeb { t.soundOf = of }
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

    /// Multi-tab browser PIDs that must never have `AXWebArea` walked while the user is focused or actively typing.
    func focusedMultiTabBrowserPIDs() -> Set<pid_t> {
        var pids = Set<pid_t>()
        for active in [inside, focus].compactMap({ $0 }) where !active.isWeb {
            if let p = active.pid, p > 1 { pids.insert(p) }
        }
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
            frontPID > 1,
            frontPID != ProcessInfo.processInfo.processIdentifier,
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 3.0
        {
            pids.insert(frontPID)
        }
        return pids
    }

    /// Surfaces PlayBar immediately on a fresh web-app onset before a cold AX `songOf()` walk blocks ~2 s.
    private func surfaceEarlyWebAudio(_ t: Tile, title: String, appName: String) {
        let earlySong = songIn(title, app: appName)
        DispatchQueue.main.async { [weak self, weak t] in
            guard let self, let t, !Tile.quitting, self.tiles[t.id] === t, t.media == .quiet else { return }
            if t.song == nil, !earlySong.title.isEmpty { t.song = earlySong }
            self.setMedia(t, .audio)
            self.layoutPlay()
        }
    }

    /// Twice a second while the bar is there: does a player's own button say something else than before? Then
    /// all is looked at now. One question a player, so a stop on the page, by the Mac's own controls or a
    /// headphone's key shows within half a second (it was 2 s, and 4 s in a window with tabs).
    func lookKeys() {
        guard !Tile.quitting, !mediaBusy, fly == nil, drag == nil, !zenMode, !isMediaAway
        else { return }
        let focusedPIDs = focusedMultiTabBrowserPIDs()
        let ws = tiles.values.filter {
            $0.songKeys[1] != nil && ($0.media == .audio || playHeld.contains($0.id))
                && ($0.isWeb || !focusedPIDs.contains($0.pid ?? 0))
        }
        guard !ws.isEmpty else { return }
        mediaQueue.async { [weak self] in
            let on = ws.compactMap { t in t.songKeysHeard[1].map { (t, $0) } }
            guard !on.isEmpty else { return }
            let pages = on.compactMap(\.0.songPage)
            if !pages.isEmpty {
                pages.forEach(stirPage)
                usleep(25_000)
            }
            var new = false
            for (t, k) in on {
                let p = keyPlays(k)
                if p != t.keySaid {
                    t.keySaid = p
                    new = true
                }
            }
            if new { DispatchQueue.main.async { self?.lookMedia() } }
        }
    }

    /// On mediaQueue. The player is read again when its words, the window's title or size changed, and once
    /// more after a new song: Chrome may say the artist a moment after the title. No player found: the title
    /// alone, and a new look for one after 30 s.
    func songOf(_ t: Tile, _ ax: AXUIElement, pid: pid_t, _ title: String, _ app: String, _ profile: String?) -> Song {
        let now = CACurrentMediaTime()
        let said = songIn(title, app: app, profile: profile)
        let size = axFrame(ax)?.size ?? .zero
        let playing = t.keySaid ?? (t.media == .audio)
        // Keep the last real song read from this player if a transient AX pass returns nothing and the window
        // title is only the bare app name (e.g. YouTube Music or Spotify Web Player).
        let kept = shouldKeepKnownSong(known: t.songHeard, fallback: said, app: app) ? t.songHeard : nil
        if let n = t.songName {
            let sameTitle = t.songTitle == title && (t.songSure || now - t.songAt < 1.5) && axWords(n) == t.songSaid
            if sameTitle {
                if t.songSize == size { return t.songHeard }
                // Resize-only change (e.g. Split/Focus/fullscreen): keep cached song within cooldown instead of
                // re-walking 1,000+ AX nodes when neither title nor playback state changed.
                if t.songAt > 0,
                    let hit = mediaState.cache.cachedSong(
                        for: t.id, title: title, playing: playing, size: size, now: now)
                {
                    t.songSize = size
                    return hit
                }
            }
        } else if t.songAt > 0, !t.songThin,
            let hit = mediaState.cache.cachedSong(for: t.id, title: title, playing: playing, size: size, now: now)
        {
            return posted(t, ax, title: title, isWeb: true) ?? (kept ?? hit)
        } else if now - t.songAt < (t.songThin ? 1.5 : t.songBar == nil && t.songBlanks > 10 ? 30 : 3) {
            return posted(t, ax, title: title, isWeb: true) ?? (kept ?? (t.songTitle == title ? t.songHeard : said))
        }  // a slider with no name: a song is there, so soon again
        // A web app just opened shows no page yet (16 elements, no buttons, and the next look was 30 s
        // away).
        let page = pageIn(ax) ?? (pid > 1 ? wakePage(pid, ax) : nil)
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
            let around = playerAround(s, sr, wf, aboveSliderOnly: true)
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
        if t.songThin, pid > 1 { askOpen(pid) }
        if let b = p.keys[1] { DispatchQueue.global(qos: .utility).async { _ = openKey(b) } }  // up to 4 s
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
        let playingNow = p.keys[1].flatMap(keyPlays) ?? playing
        mediaState.cache.storeSong(
            for: t.id, title: title, playing: playingNow, size: size, at: now, song: t.songHeard,
            isKept: p.name == nil && kept != nil)
        log(
            "song: window \(t.id), \(p.asked) elements in \(Int((CACurrentMediaTime() - now) * 1000)) ms, player \(p.name != nil), artist \(!t.songHeard.by.isEmpty), cover \(p.song.cover.map { "\(Int($0.width * size.width))x\(Int($0.height * size.height))" } ?? "none"), buttons \(p.keys.filter { $0 != nil }.count), can seek \(t.songSlides), its button says \(p.keys[1].flatMap(keyPlays).map { $0 ? "it plays" : "it stands" } ?? "nothing")"
        )
        return p.name == nil ? posted(t, ax, title: title, isWeb: true) ?? t.songHeard : t.songHeard
    }

    /// On mediaQueue: the words of the video that moves in a page with no player of its own.
    /// Cached per (window, title, videoPart) so static video pages do not run 150-element AX searches every 2 s.
    private func posted(_ t: Tile, _ ax: AXUIElement, title: String, isWeb: Bool) -> Song? {
        Tile.lock.lock()
        let v = t.video.part
        Tile.lock.unlock()
        guard !v.isNull, v.width < 0.98 else { return nil }
        let partKey =
            "\(Int((v.minX * 50).rounded())),\(Int((v.minY * 50).rounded())),\(Int((v.width * 50).rounded())),\(Int((v.height * 50).rounded()))"
        let now = CACurrentMediaTime()
        if !isWeb || t.songKeysHeard[1] != nil {
            let cached = mediaState.cache.cachedPosted(for: t.id, title: title, partKey: partKey, now: now)
            if cached.hit { return cached.song }
        }
        guard let box = boxOf(v, ax), let page = t.songPage ?? pageIn(ax) else { return nil }
        if isWeb, t.songKeysHeard[1] == nil, let k = keyOver(box, page) {
            t.songKeysHeard = [nil, k, nil]
            _ = openKey(k)
        }
        let found = postsOn(page, over: box)
        mediaState.cache.storePosted(for: t.id, title: title, partKey: partKey, at: now, song: found)
        return found
    }

    /// The window's picture shows the new cover a moment after its words. The tile's own picture is as small as
    /// the tile is drawn, a cover of 20 pixels, so take one picture of the window at its full size, twice a
    /// song. A window that waits behind another is not painted: the saver takes its picture next (Saver.swift).
    func artLater(_ t: Tile) {
        if isMediaAway {
            mediaState.artDirty.insert(t.id)
            return
        }
        t.artAt = CACurrentMediaTime()
        t.artTries += 1
        let gen = (mediaState.artGen[t.id] ?? 0) &+ 1
        mediaState.artGen[t.id] = gen
        mediaState.artRank[t.id] = 0
        mediaState.lastArtFreshGen[t.id] = nil
        if t.paused == .shared {
            t.peekAt = 0
            DispatchQueue.main.async { [weak self] in self?.peekSaver() }
            return
        }
        // Immediate frame-0 cover cut off-main on Backgrounds.queue ONLY when the live surface is already full
        // 2x Retina (>= 1.9x tile width), never from a blurry overview preview. Crop CIImage to the padded cover
        // sub-rect BEFORE createCGImage so we never materialize a full Retina window bitmap just to crop 160 px.
        if t.art == nil, let song = t.song, let coverRel = song.cover,
            case let (latest, contentsRect) = self.latestSurface(for: t), let contents = latest
        {
            let minW = t.size.width * 1.9
            let tileSize = t.size
            let region = t.region ?? self.place(t)
            let placedRect = self.place(t)
            let fromStageRegion = t.part != nil
            let winOrigin: CGPoint = {
                guard fromStageRegion, let reg = region, let pl = placedRect else { return .zero }
                return CGPoint(x: max(0, pl.minX - reg.minX), y: max(0, pl.minY - reg.minY))
            }()
            let snapShapes = t.shapes
            let surf = contents as? IOSurface
            surf?.incrementUseCount()
            Backgrounds.queue.async { [weak self, weak t] in
                defer { surf?.decrementUseCount() }
                guard let self, let t, let ci = ciPicture(contents), ci.extent.width >= minW else { return }
                let ext = ci.extent
                let isGrown = snapShapes.last { pictureFits(Int(ext.width), Int(ext.height), ($0.w, $0.h)) } != nil
                let winSub = windowSubRectInImage(
                    imageWidth: Int(ext.width), imageHeight: Int(ext.height), tileSize: tileSize,
                    contentsRect: contentsRect, region: region,
                    grown: isGrown, fromStageRegion: fromStageRegion, windowOriginInRegion: winOrigin)
                let said = CGRect(
                    x: winSub.minX + coverRel.minX * winSub.width,
                    y: winSub.minY + coverRel.minY * winSub.height,
                    width: coverRel.width * winSub.width,
                    height: coverRel.height * winSub.height)
                let padX = max(said.width * 0.375, 6)
                let padY = max(said.height * 0.375, 6)
                // Convert top-down `said` area into CIImage y-up coordinates before cropping.
                let areaTopDown = said.insetBy(dx: -padX, dy: -padY).integral.intersection(winSub)
                guard !areaTopDown.isNull, areaTopDown.width >= 8, areaTopDown.height >= 8 else { return }
                let areaCI = CGRect(
                    x: ext.minX + areaTopDown.minX,
                    y: ext.minY + (ext.height - areaTopDown.maxY),
                    width: areaTopDown.width,
                    height: areaTopDown.height
                ).intersection(ext)
                guard !areaCI.isNull, areaCI.width >= 8, areaCI.height >= 8,
                    let snap = Backgrounds.ci.createCGImage(ci.cropped(to: areaCI), from: areaCI)
                else { return }
                let relInCrop = CGRect(
                    x: (said.minX - areaTopDown.minX) / areaTopDown.width,
                    y: (said.minY - areaTopDown.minY) / areaTopDown.height,
                    width: said.width / areaTopDown.width,
                    height: said.height / areaTopDown.height)
                self.finishCoverCrop(t, snap, song: song, coverRect: relInCrop, winSub: nil, gen: gen, rank: 0)
            }
        }
        for (idx, s) in [0.22, 1.2].enumerated() {
            let rank = idx + 1
            scheduleTileArtCapture(t, gen: gen, rank: rank, delay: s, retriesLeft: 12)
        }
    }

    private func scheduleTileArtCapture(_ t: Tile, gen: UInt64, rank: Int, delay: Double, retriesLeft: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak t] in
            guard let self, let t, !Tile.quitting, self.mediaState.artGen[t.id] == gen,
                self.tiles[t.id] === t, let song = t.song, let coverRect = song.cover, t.paused == nil,
                !Tile.held, let w = t.window
            else { return }
            if self.isMediaAway {
                self.mediaState.artDirty.insert(t.id)
                return
            }
            // Skip the +1.2 s retry screenshot when the +0.22 s capture already painted fresh artwork.
            if rank > 1, self.mediaState.lastArtFreshGen[t.id] == gen { return }
            if self.fly != nil || self.drag != nil {
                if retriesLeft > 0 {
                    self.scheduleTileArtCapture(t, gen: gen, rank: rank, delay: 0.35, retriesLeft: retriesLeft - 1)
                }
                return
            }
            let scale = max(self.window?.backingScaleFactor ?? 2, 2)
            let cfg = SCStreamConfiguration()
            cfg.preservesAspectRatio = false
            cfg.scalesToFit = true
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = true
            cfg.ignoreShadowsDisplay = true
            let filter: SCContentFilter
            let usedStageRegion: Bool
            let tileSize = t.size
            let (_, contentsRect) = self.latestSurface(for: t)
            let region = t.region ?? self.place(t)
            let placedRect = self.place(t)
            let snapShapes = t.shapes
            if #available(macOS 14.2, *) {
                // On macOS 14.2+, prefer exact 1:1 desktopIndependentWindow captures without child windows so
                // hover status bubbles, stage padding, and live-stream contentsRect never skew cover crops.
                cfg.includeChildWindows = false
                let sz = tileSize.width > 80 && tileSize.height > 80 ? tileSize : w.frame.size
                cfg.width = max(64, Int((sz.width * scale).rounded()))
                cfg.height = max(64, Int((sz.height * scale).rounded()))
                filter = SCContentFilter(desktopIndependentWindow: w)
                usedStageRegion = false
            } else if t.staged, t.reach == nil, !self.sharesPlace(t), let reg = region,
                let st = Tile.stage(at: reg)
            {
                cfg.width = max(64, Int((reg.width * scale).rounded()))
                cfg.height = max(64, Int((reg.height * scale).rounded()))
                cfg.sourceRect = reg.offsetBy(dx: -st.at.x, dy: -st.at.y)
                filter = SCContentFilter(display: st.d, including: [w])
                usedStageRegion = true
            } else {
                let sz = tileSize.width > 80 && tileSize.height > 80 ? tileSize : w.frame.size
                cfg.width = max(64, Int((sz.width * scale).rounded()))
                cfg.height = max(64, Int((sz.height * scale).rounded()))
                filter = SCContentFilter(desktopIndependentWindow: w)
                usedStageRegion = false
            }
            let winOrigin: CGPoint = {
                guard usedStageRegion, let reg = region, let pl = placedRect else { return .zero }
                return CGPoint(x: max(0, pl.minX - reg.minX), y: max(0, pl.minY - reg.minY))
            }()
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                [weak self, weak t] img, _ in
                guard let self, let t, let img else { return }
                let winSub: CGRect?
                if usedStageRegion {
                    let isGrown = snapShapes.last { pictureFits(img.width, img.height, ($0.w, $0.h)) } != nil
                    winSub = windowSubRectInImage(
                        imageWidth: img.width, imageHeight: img.height, tileSize: tileSize,
                        contentsRect: contentsRect, region: region,
                        grown: isGrown, fromStageRegion: true, windowOriginInRegion: winOrigin)
                } else {
                    winSub = nil
                }
                self.finishCoverCrop(t, img, song: song, coverRect: coverRect, winSub: winSub, gen: gen, rank: rank)
            }
        }
    }

    private func finishCoverCrop(
        _ t: Tile, _ img: CGImage, song: Song, coverRect: CGRect, winSub: CGRect?, gen: UInt64?, rank: Int
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let c = coverOf(img, coverRect, in: winSub) else { return }
            let hash = NativeMusicBridge.coverSampleHash(c)
            let uniform = isMostlyUniformImage(c)
            DispatchQueue.main.async {
                guard let self, !Tile.quitting, self.tiles[t.id] === t, t.song == song else { return }
                if let gen, self.mediaState.artGen[t.id] != gen { return }
                if rank < (self.mediaState.artRank[t.id] ?? 0) { return }
                self.mediaState.artRank[t.id] = rank
                if let gen, rank >= 1, !uniform,
                    self.mediaState.lastArtHash[t.id] == nil || self.mediaState.lastArtHash[t.id] != hash
                {
                    self.mediaState.lastArtFreshGen[t.id] = gen
                }
                if !uniform { self.mediaState.lastArtHash[t.id] = hash }
                t.art = c
                t.artOf = song.title
                self.playBar?.newPicture(of: t.id)
                if self.hasLockedActiveTrackAndCover() { self.cancelMediaOnsetBursts() }
            }
        }
    }

    /// Any thread. img: the whole window (or a stage/contentsRect-cropped frame).
    func takeCover(
        _ t: Tile, _ img: CGImage, fromStageRegion: Bool = false, gen: UInt64? = nil, rank: Int = 2
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !Tile.quitting, self.tiles[t.id] === t, let song = t.song, let r = song.cover else {
                return
            }
            if let gen, self.mediaState.artGen[t.id] != gen { return }
            if rank < (self.mediaState.artRank[t.id] ?? 0) { return }
            let region = t.region ?? self.place(t)
            let winOrigin: CGPoint = {
                guard fromStageRegion, let reg = region, let pl = self.place(t) else { return .zero }
                return CGPoint(x: max(0, pl.minX - reg.minX), y: max(0, pl.minY - reg.minY))
            }()
            let winSub =
                fromStageRegion
                ? windowSubRectInImage(
                    imageWidth: img.width, imageHeight: img.height, tileSize: t.size,
                    contentsRect: t.layer.contentsRect, region: region,
                    grown: t.grown(img.width, img.height) != nil, fromStageRegion: true,
                    windowOriginInRegion: winOrigin)
                : nil
            self.finishCoverCrop(t, img, song: song, coverRect: r, winSub: winSub, gen: gen, rank: rank)
        }
    }

    private static let onsetQueue = DispatchQueue(label: "chukki.onset", qos: .utility)

    /// Fast post-onset VideoPart + DRM black-box burst so video covers, MiniPlayer crops, and protected-video rescue
    /// lock in within ~0.35-1.2 s instead of waiting for 1 Hz report cycles.
    private func startOnsetVideoAndDRMScan(_ t: Tile, gen: UInt64) {
        guard !isMediaAway, t.isWeb || t.frontAudio else { return }
        for delay in [0.06, 0.13, 0.21, 0.30, 0.40, 0.52, 0.65, 0.80, 1.00] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak t] in
                let now = CACurrentMediaTime()
                guard let self, let t, !Tile.quitting, !self.isMediaAway, self.mediaState.onsetGen[t.id] == gen,
                    self.tiles[t.id] === t, t.media == .audio, t.isWeb || t.frontAudio, t.paused == nil,
                    t.song?.cover == nil,
                    self.fly == nil, self.drag == nil,
                    now - t.shapedAt >= 0.5, Tile.cachedInputIdle(at: now).scroll >= 0.6
                else { return }
                if t.videoAt > 0, !t.videoPart.isNull { return }
                guard let s = self.latestSurface(for: t).0 as? IOSurface,
                    s.width >= 320, s.height >= 120, s.pixelFormat == kCVPixelFormatType_32BGRA,
                    s.bytesPerRow >= s.width * 4
                else { return }
                s.incrementUseCount()
                CanvasView.onsetQueue.async { [weak self, weak t] in
                    defer { s.decrementUseCount() }
                    guard let t else { return }
                    Tile.lock.lock()
                    var v = t.video
                    let baseSeq = v.sampleSeq
                    let watch = t.watched
                    Tile.lock.unlock()
                    guard watch else { return }
                    if CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .scrollWheel) >= 0.6 {
                        guard let p = s.lockedPixels() else { return }
                        defer { s.unlock(options: .readOnly, seed: nil) }
                        v.look(p, s.width, s.height, s.bytesPerRow)
                        // Merge back only if `Tile.look` did not advance past our snapshot on its capture queue.
                        Tile.lock.lock()
                        if t.video.sampleSeq == baseSeq || (t.video.part.isNull && !v.part.isNull) {
                            t.video = v
                            t.videoGen &+= 1
                        } else {
                            v = t.video
                        }
                        Tile.lock.unlock()
                    }
                    guard v.rounds >= 1, !v.part.isNull else { return }
                    DispatchQueue.main.async { [weak self, weak t] in
                        guard let self, let t, !Tile.quitting, self.mediaState.onsetGen[t.id] == gen,
                            self.tiles[t.id] === t, t.media == .audio, t.isWeb || t.frontAudio
                        else { return }
                        if t.videoAt == 0 { log("mini: window \(t.id) plays a video") }
                        t.videoAt = CACurrentMediaTime()
                        if t.videoPart != v.part {
                            t.videoPart = v.part
                            self.playBar?.newPicture(of: t.id)
                            self.settled = false
                            self.wake()
                        }
                        if self.hasLockedActiveTrackAndCover() { self.cancelMediaOnsetBursts() }
                    }
                }
            }
        }
        // The first looks for protected video right after audio onset; watchMini goes on once a second.
        for delay in [0.35, 0.75, 1.15] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak t] in
                guard let self, let t, !Tile.quitting, !self.isMediaAway, self.mediaState.onsetGen[t.id] == gen,
                    self.tiles[t.id] === t, t.media == .audio
                else { return }
                let vr = self.cam.toView(t.layer.frame)
                let area = max(vr.width * vr.height, 1)
                let vis = vr.intersection(self.bounds)
                let inView = vis.isNull ? 0 : (vis.width * vis.height) / area
                guard inView >= 0.35 else { return }
                self.lookProtected(t)
            }
        }
    }

    /// A message's ping is a sound too, and Chrome marks its tab for 2 to 4 s: a chat stood in the player as a song.
    /// So a page counts once something says that it plays (its own Pause button, a song with an artist or a place in it,
    /// a video that moves, macOS, a press of yours in a web app), and any other after 5 s of sound.
    func soundCounts(_ t: Tile) -> Bool {
        t.keyOn || t.songSlider != nil || !(t.song?.by ?? "").isEmpty || t.videoAt > 0 || nowPlayingTileID == t.id
            || playAsk[t.id]?.on == true || CACurrentMediaTime() - t.soundAt >= 5
            || t.isWeb && (t === inside || t === focus)
                && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseUp) < 3
    }

    func setMedia(_ t: Tile, _ m: Media) {
        guard t.media != m else { return }
        let now = CACurrentMediaTime()
        Tile.lock.lock()
        let videoRounds = t.video.rounds
        Tile.lock.unlock()
        let heldEligible = shouldHoldPausedTrack(
            playedDuration: t.soundAt > 0 ? now - t.soundAt : 0,
            hasUserPlayAsk: playAsk[t.id] != nil,
            hasPlayerKey: t.songKeys[1] != nil && !t.playGuessed,
            isNowPlaying: nowPlayingTileID == t.id,
            videoRounds: videoRounds,
            frontAudio: t.frontAudio,
            isDeaf: t.deaf)
        if t.media == .audio, m == .quiet, heldEligible, t.counts || soundCounts(t) {
            playHeld.insert(t.id)
        } else if m == .quiet && !playHeld.contains(t.id) {
            t.soundOf = nil
        }
        if t.media == .quiet, m == .audio {
            t.soundOf = nil
            t.playedOn = nil
            t.counts = playHeld.contains(t.id)
        }
        if playAsk[t.id].map({ $0.on == (m == .audio) && now - $0.at < 5 }) != true {
            t.soundAt = now
        }
        let nextOnsetGen = (mediaState.onsetGen[t.id] ?? 0) &+ 1
        mediaState.onsetGen[t.id] = nextOnsetGen
        if m == .quiet {
            t.blackLooks = 0
            t.deaf = false
            Tile.lock.lock()
            t.watched = false
            Tile.lock.unlock()
        } else if m == .audio {
            Tile.lock.lock()
            t.watched = true
            Tile.lock.unlock()
            strayKey(t)
        }
        let wasRecording = t.media == .recording
        t.media = m
        if wasRecording != (m == .recording) { syncZonesWithScreenShare() }
        if m == .audio {
            startOnsetVideoAndDRMScan(t, gen: nextOnsetGen)
        }
        if m == .quiet {
            t.quietAt = now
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
