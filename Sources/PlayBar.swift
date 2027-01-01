// The playing bar: what plays now, a widget of the shelf (Shelf.swift). Three sizes of one glass: cover and play
// key beside a window in the middle, with title and artist on the open canvas, and under the pointer a card that
// grows as the map does. Paused, the equalizer goes flat into a thin line. It knows the pages on the canvas that
// sound (lookMedia), and Music and Spotify, which tell every app what they play. macOS keeps its own list of what
// plays for Apple's programs only, so this app gets nothing from it: a page gives its title and a video's picture,
// a web app its player's song, artist and cover (Song.swift), else the app's icon. ponytail: an app that played
// before Chukki started shows at its next track or pause. While it plays, Equalizer.swift moves with the sound.
import AppKit

struct Track: Equatable {
    var title = "", by = "", app = "", tile: CGWindowID?, on = true, at = 0.0, video = false, deaf = false
    var key: String { tile.map { "\($0)" } ?? app }
    // app: a bundle id. key: its name in songSpots. at: when it began, or stopped. deaf: the media keys do not
    // reach it (strayKey)
}

/// What Music and Spotify say in their messages. Any program can send one: it is text to show, cut to a length, and
/// nothing else.
func trackSaid(_ u: [AnyHashable: Any]) -> (title: String, by: String, on: Bool)? {
    guard let state = u["Player State"] as? String, state != "Stopped", let name = u["Name"] as? String, !name.isEmpty
    else { return nil }
    return (String(name.prefix(200)), String((u["Artist"] as? String ?? "").prefix(200)), state == "Playing")
}
/// The one to show: the newest that plays, else the one that stopped last, for 5 minutes.
func trackNow(_ all: [Track], _ now: Double) -> Track? {
    all.filter(\.on).max { $0.at < $1.at } ?? all.filter { now - $0.at < 300 }.max { $0.at < $1.at }
}

/// The Mac's own media keys (16 play or pause, 17 next, 18 previous): macOS finds the app or the page they are for,
/// the one that played last.
func mediaKey(_ k: Int) {
    for down in [0xA00, 0xB00] {
        NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(down)), timestamp: 0,
            windowNumber: 0, context: nil, subtype: 8, data1: k << 16 | down, data2: -1)?.cgEvent?.post(
                tap: .cghidEventTap)
    }
}

private final class PassThroughView: NSView {
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
}

private final class ControlsOverlayView: NSView {
    override func hitTest(_ p: NSPoint) -> NSView? {
        let hit = super.hitTest(p)
        return hit === self ? nil : hit
    }
}

/// Throttles 120 Hz spring glass relayouts to <= 60 Hz mid-spring while always flushing on settle.
func shouldShapeGlassTick(accumDt: Double, settled: Bool) -> Bool {
    settled || accumDt >= (1.0 / 65.0)
}

final class PlayBar: NSView {
    private(set) var track: Track
    private weak var canvas: CanvasView?
    private let panel: NSView, content: NSView, eqOverlay = PassThroughView(frame: .zero),
        controlsOverlay = ControlsOverlayView(frame: .zero),
        art = CALayer(), name = CATextLayer(), by = CATextLayer()
    private(set) var keys: [Press] = []  // previous, play, next
    private(set) var rows: [PlayRow] = []  // what else plays
    /// Each player is an item of the card in a place that stands. e: how far this one is open, 0 a row like the
    /// others, 1 with its line, its times and all its keys. Two items that change places in size keep the
    /// card's height, so nothing under your hand moves but them.
    private(set) var e: CGFloat = 1, eWant: CGFloat = 1
    private var eSpeed: CGFloat = 0, order: [String] = []  // order: the items' keys from the foot up
    private let bars = CALayer(), back = CALayer(), line = CALayer(), song = CALayer()
    // The line, the times and the knob: one picture that dissolves
    private var zone: Zone?, over = false,
        tips: [NSString] = []
    enum Zone { case cover, body }  // the cover is the way to the window, the rest opens and closes
    // high: what the rows take. drag: your hand holds the song there. held: that song
    private var high: CGFloat = 0, highSpeed: CGFloat = 0, drag: CGFloat?, held = Track()
    private let badge = CALayer(), head = CALayer()  // the app on its cover; where the song is, to take hold of
    // how far it is open, as the map's; the width its words have at rest
    private(set) var part: CGFloat = 0, want: CGFloat = 0, words: CGFloat = 0, wordsWant: CGFloat = 0
    private var speed: CGFloat = 0, wordsSpeed: CGFloat = 0, wordsLate = false, due = false,
        hoverWork: DispatchWorkItem?
    /// up: 1 while it plays: the cover at its full size, the small bars in their place. live: 1 the equalizer,
    /// 0 the thin line.
    private var up: CGFloat = 1, upSpeed: CGFloat = 0, live: CGFloat = 0, liveWant: CGFloat = 0, liveSpeed: CGFloat = 0,
        clock: Timer?, powerObserver: NSObjectProtocol?
    private let wash = CAGradientLayer(), times = [CATextLayer(), CATextLayer()]
    static var least: CGFloat { barsIn ? 88 : 72 }  // the cover, the bars if they are there, and the key
    // the other small looks take no place of their own
    static var barsIn: Bool { Equalizer.isOn && Settings.shared.string(.eqSmall) == SmallLook.bars.rawValue }
    private(set) var eq: Equalizer!
    var small: Bool { wordsWant == 0 }
    var moving: Bool { words != wordsWant || movingButWords }
    private var movingButWords: Bool {
        part != want || up != upWant || live != liveWant || high != rowsHigh || e != eWant
            || rows.contains { $0.e != 0 }
    }
    /// What the items take at rest over the 124 points of one open player; less when all are rows.
    var rowsHigh: CGFloat { CGFloat(rows.count) * PlayRow.high - PlayRow.more * (1 - eWant) }
    /// Where this item's foot is, now.
    private var base: CGFloat {
        order.prefix { $0 != track.key }.reduce(0) { y, k in
            y + PlayRow.high + PlayRow.more * (rows.first { $0.track.key == k }?.e ?? 0)
        }
    }
    /// The song's line, on the open card.
    var songLine: CGRect { PlayBar.parts(1, 0).card.offsetBy(dx: 0, dy: base) }
    private var upWant: CGFloat { track.on ? 1 : 0 }

    /// Every part is a straight line in o (0 at rest, 1 the card), as the map's. The words do not cross the
    /// glass: they go at their place and come at the next, as the map's do. The card grows out of the small
    /// bar: cover, words and play key keep their order on the lower line, so the key is still under the pointer
    /// that went for it. Over them is the song's own line, the equalizer, between the key for the track before
    /// (at the song's start) and the one for the next (at its end). Its size never changes, so a pause moves
    /// nothing. For the words, the middle of the capitals lies 9 points over the lower edge of a 17 point line
    /// and 7.25 over that of a 14 point one (measured), so one line alone stands in the middle of the glass.
    static func parts(_ o: CGFloat, _ w: CGFloat, one: Bool = false, bars: CGFloat = 1, rows: CGFloat = 0) -> (
        glass: CGSize, art: CGRect, name: CGRect, by: CGRect, says: CGFloat, keys: [CGRect], mini: CGRect, card: CGRect,
        times: [CGRect]
    ) {
        func at(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * o }
        let open = CGSize(width: Equalizer.width + 92, height: 124 + rows)
        let least = 72 + 16 * bars
        let rest = w > 0 ? least + 10 + w : least
        let g = CGSize(width: at(rest, open.width), height: at(Shelf.rest, open.height))
        let s = at(24, 40)
        let low = o < 0.5
        let line = g.width - 110  // up to the play key
        let box = { (x: CGFloat, y: CGFloat, s: CGFloat) in CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s) }
        return (
            g, CGRect(x: at(6, 12), y: at(6, 12), width: s, height: s),
            low
                ? CGRect(x: 38, y: one ? 9 : 15.5, width: w, height: 17)
                : CGRect(x: 62, y: one ? 22 : 31, width: line, height: 19),
            low ? CGRect(x: 38, y: 3.5, width: w, height: 14) : CGRect(x: 62, y: 14.5, width: line, height: 15),
            max(0, low ? 1 - o / 0.08 : (o - 0.57) / 0.43),
            [box(24, 94, 28), box(g.width - at(18, 24), at(18, 32), at(28, 36)), box(open.width - 24, 94, 28)],
            CGRect(x: g.width - 52, y: 11, width: 18.5, height: 14),
            CGRect(x: 46, y: 76, width: Equalizer.width, height: Equalizer.height),
            [CGRect(x: 46, y: 58, width: 60, height: 14), CGRect(x: open.width - 106, y: 58, width: 60, height: 14)]
        )
    }

    /// The parts of one item from its own foot: e 0 a row, 1 the open player, between them a straight line, so
    /// cover, words and keys travel and none is drawn twice. keys: previous, play, next. The middle of a line
    /// of capitals as in parts.
    static func item(_ e: CGFloat, one: Bool, bars: Bool) -> (
        high: CGFloat, art: CGRect, badge: CGRect, name: CGRect, by: CGRect, keys: [CGRect], bars: CGRect, says: CGFloat
    ) {
        let w = Equalizer.width + 92
        let line = w - 62 - (bars ? 106 : 80)
        func at(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
        func box(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat) -> CGRect {
            CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s)
        }
        return (
            PlayRow.high + PlayRow.more * e, box(at(31, 32), at(23, 32), at(30, 40)),
            CGRect(x: at(36, 40), y: at(5, 8), width: at(14, 17), height: at(14, 17)),
            CGRect(x: 62, y: one ? at(14, 22) : at(22, 31), width: at(line, w - 110), height: at(17, 19)),
            CGRect(x: 62, y: at(8, 14.5), width: at(line, w - 110), height: at(14, 15)),
            [box(24, at(23, 94), 28), box(at(w - 58, w - 24), at(23, 32), at(28, 36)), box(w - 24, at(23, 94), 28)],
            CGRect(x: w - 98, y: 16, width: 18.5, height: 14), max(0, (e - 0.85) / 0.15)
        )
    }

    init(_ t: Track, _ c: CanvasView) {
        track = t
        canvas = c
        (panel, content) = glass(PlayBar.parts(1, 0).glass, radius: Tokens.Radius.toolbar)
        super.init(frame: .zero)
        content.layer!.masksToBounds = true  // the glass uncovers the card's words as it grows
        eqOverlay.wantsLayer = true
        eqOverlay.layer!.masksToBounds = true
        eqOverlay.layer!.cornerCurve = .continuous
        controlsOverlay.wantsLayer = true
        controlsOverlay.layer!.masksToBounds = true
        controlsOverlay.layer!.cornerCurve = .continuous
        wantsLayer = true
        addSubview(panel)
        addSubview(eqOverlay)
        addSubview(controlsOverlay)
        art.actions = Chrome.still("contents", "bounds", "position", "cornerRadius", "opacity")
        art.cornerCurve = .continuous
        art.masksToBounds = true
        art.contentsGravity = .resizeAspectFill
        art.staysSharpWhenSmaller()
        for (l, f, a) in [
            (name, Tokens.pill, Tokens.inkPrimary), (by, Tokens.caption, Tokens.inkSecondary),
            (times[0], Tokens.caption, Tokens.inkSecondary), (times[1], Tokens.caption, Tokens.inkSecondary),
        ] {
            l.font = Tokens.font(f)
            l.fontSize = f.size
            l.contentsScale = 2
            l.truncationMode = .end
            l.foregroundColor = c.ink.withAlphaComponent(a).cgColor
            l.actions = Chrome.still("bounds", "position", "opacity", "contents", "string", "fontSize")
        }
        times[1].alignmentMode = .right
        wash.type = .radial
        wash.startPoint = CGPoint(x: 0.1, y: 0.26)
        wash.endPoint = CGPoint(x: 1, y: 1.4)
        wash.actions = Chrome.still("bounds", "position", "opacity", "colors", "startPoint", "endPoint")
        eq = Equalizer(self, art, ink: c.ink)
        eq.progress = { [weak self] in self?.played }
        eq.fades = { [weak self] in self?.hear() }
        eq.onCoverColours = { [weak self] in self?.washes() }
        eq.suspend = { [weak c] in
            guard let c else { return true }
            return c.page != nil || c.isMediaAway
        }
        eq.pauseMotion = { [weak c] in
            guard let c else { return false }
            return c.fly != nil || c.steering != nil || CACurrentMediaTime() - fingersAt < 0.8
        }
        // Keep animated equalizer and spinning record layers in a sibling overlay above the glass view so
        // 30-60 Hz audio animations never trigger WindowServer glass backdrop re-blurring, while keeping title,
        // artist, and buttons ordered above SmallLook.tide waves.
        [wash, back, line].forEach(content.layer!.addSublayer)
        [eq.mini, art, eq.hole, badge, name, by, bars, song].forEach(eqOverlay.layer!.addSublayer)
        [eq.card, eq.rail, times[0], times[1], head].forEach(song.addSublayer)
        back.cornerRadius = Tokens.Radius.tile
        back.cornerCurve = .continuous
        line.backgroundColor = c.ink.withAlphaComponent(Tokens.previewEdge).cgColor
        for l in [badge, head, back, line, bars, song] {
            l.actions = Chrome.still("bounds", "position", "contents", "opacity", "hidden", "backgroundColor")
        }
        badge.contentsGravity = .resizeAspect
        badge.staysSharpWhenSmaller()
        head.cornerCurve = .continuous
        head.backgroundColor = c.ink.cgColor
        for (icon, tip, act) in [
            ("backward.fill", Copy.Play.back, { [weak self] in self?.skip(0) }),
            ("", "", { [weak self] in if let s = self { s.canvas?.playPause(s.track) } }),
            ("forward.fill", Copy.Play.next, { [weak self] in self?.skip(2) }),
        ] as [(String, String, () -> Void)] {
            let b = playKey(c.ink, 15, act)
            controlsOverlay.addSubview(b)
            keys.append(b)
            if !icon.isEmpty { b.dress(icon, tip) }
        }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        )
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        applyContrastBorder()
        setAccessibilityCustomActions(
            [
                NSAccessibilityCustomAction(name: Copy.Mini.go) { [weak self] in
                    self.map { $0.canvas?.go(to: $0.track) }
                    return true
                },
                NSAccessibilityCustomAction(name: Copy.Play.fold) { [weak self] in
                    self?.fold()
                    return true
                },
            ]
                + [(Copy.Play.ahead, 10.0), (Copy.Play.behind, -10)].map { what, by in
                    NSAccessibilityCustomAction(name: what) { [weak self] in
                        guard let s = self, s.seeks, let p = s.spot else { return false }
                        s.canvas?.seek(s.track, to: CGFloat(min(max(Double(s.played ?? 0) + by / p.of, 0), 1)))
                        return true
                    }
                })
        powerObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.hear()
        }
        show(t)
    }
    required init?(coder: NSCoder) { nil }
    deinit { stop() }

    /// Immediately cancels timers, delayed hover work, and equalizer capture when PlayBar is dismissed or detached.
    func stop() {
        hoverWork?.cancel()
        hoverWork = nil
        clock?.invalidate()
        clock = nil
        if let powerObserver {
            NotificationCenter.default.removeObserver(powerObserver)
            self.powerObserver = nil
        }
        eq?.end()
    }

    /// A new track: its words and picture dissolve over the old ones (not when only play or pause changed).
    func show(_ t: Track) {
        guard canvas != nil else { return }
        if t.title != track.title || t.tile != track.tile, !isHidden {
            for l in [art, name, by] {
                let f = CATransition()
                f.duration = Tokens.panelClose
                f.timingFunction = easeOut
                l.add(f, forKey: "new")
            }
        }
        track = t
        name.string = t.title
        by.string = t.by
        picture()
        dressKey()
        setAccessibilityLabel(Copy.Play.label(t.title, t.by))
        place()
        hear()
    }
    /// Its key, and the others, do what they say for this player alone, or are off.
    private func dressKey(can: Bool? = nil) {
        let allowed = can ?? (canvas?.reaches(track) ?? false)
        keys[1].dress(
            track.on ? "pause.fill" : "play.fill",
            !allowed ? Copy.Play.deaf : track.on ? Copy.Mini.pause : Copy.Mini.play)
        keys[1].isEnabled = allowed
        keys[1].alphaValue = allowed ? 1 : 0.35
        deaf = !allowed
        canvas?.syncFocusBarPlayState()
    }
    private var deaf = false
    private func skip(_ k: Int) { canvas?.press(track, k) }
    /// What else plays: an item for each, three at most, in an order that stands while you look: one that
    /// begins comes on top.
    func others(_ all: [Track]) {
        let now = all.filter { $0.key != track.key }.sorted { $0.key < $1.key }.prefix(3)
        let keys = [track.key] + now.map(\.key)
        let was = deaf
        dressKey(can: canvas?.reaches(track, in: all) ?? false)
        if was != deaf { shape() }
        let next = part == 0 ? keys : order.filter(keys.contains) + keys.filter { !order.contains($0) }
        if next != order || now.map(\.key) != rows.map(\.track.key) {
            let old = rows
            if let c = canvas {
                rows = now.map { t in old.first { $0.track.key == t.key } ?? PlayRow(t, c) }
            }
            order = next
            old.filter { !rows.contains($0) }.forEach {
                $0.bars.removeFromSuperlayer()
                $0.removeFromSuperview()
            }
            rows.filter { $0.superview == nil }.forEach {
                content.addSubview($0)
                $0.bars.isHidden = true
                eqOverlay.layer!.addSublayer($0.bars)
            }
            eq.rows = rows.map(\.bars) + [bars]
            if rows.isEmpty { eWant = 1 }
            if calm || part == 0 || superview == nil { settle() } else { canvas?.wake() }
            shape()
            if want == 1 { canvas?.mini?.makeRoom() }
        }
        for (r, t) in zip(rows, now) { r.show(t, can: canvas?.reaches(t, in: all) ?? false) }
    }
    private func settle() {
        high = rowsHigh
        highSpeed = 0
        e = eWant
        eSpeed = 0
        rows.forEach {
            $0.e = 0
            $0.speed = 0
        }
    }
    /// A row was clicked: it opens where it stands, and the open one becomes a row where it stands. Cover,
    /// words and key go on from where they are on the screen, also in the middle of the change before.
    func open(_ r: PlayRow) {
        guard let c = canvas, rows.contains(r) else { return }
        log("play: \(r.track.tile.map { "window \($0)" } ?? r.track.app) opens in the card")
        haptic(.change)
        let old = PlayRow(track, c)
        old.e = e
        old.speed = eSpeed
        old.up = up
        e = r.e
        eSpeed = r.speed
        eWant = 1
        track = r.track
        c.playPicked = track.key
        drag = nil
        over = false
        tint(back, c.ink, 0, 0)
        r.bars.removeFromSuperlayer()
        r.removeFromSuperview()
        content.addSubview(old)
        old.bars.isHidden = true
        eqOverlay.layer!.addSublayer(old.bars)
        rows = (rows.filter { $0 !== r } + [old]).sorted { $0.track.key < $1.track.key }
        eq.rows = rows.map(\.bars) + [bars]
        name.string = track.title
        by.string = track.by
        up = upWant
        upSpeed = 0
        live = 0
        liveSpeed = 0
        if !calm {
            let f = CATransition()
            f.duration = 0.12
            f.timingFunction = easeOut
            song.add(f, forKey: "song")
        }  // the line of the one before goes where it was, the new one comes where it will be
        picture()
        dressKey()
        setAccessibilityLabel(Copy.Play.label(track.title, track.by))
        // Another song, or switched player: refresh equalizer state immediately.
        eq.tell()
        changed()
        place()
        hear()
    }
    override func accessibilityChildren() -> [Any]? {
        let items: [Any] = keys.filter { !$0.isHidden } + rows.filter { !$0.isHidden }
        return items.isEmpty ? nil : items
    }

    private func applyContrastBorder() {
        let ink = canvas?.ink ?? .white
        let target = content.layer
        target?.borderWidth = highContrast ? 1 : 0
        target?.borderColor = highContrast ? ink.withAlphaComponent(0.50).cgColor : nil
    }

    /// The open one becomes a row too, or opens again.
    func fold() {
        guard !rows.isEmpty else { return }
        eWant = 1 - eWant
        haptic(.change)
        log("play: \(eWant == 0 ? "all are rows" : "open again")")
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [.announcement: eWant == 0 ? "Now Playing collapsed" : "Now Playing expanded"])
        tint(back, canvas?.ink ?? .white, 0, Tokens.hoverOut)
        changed()
    }
    private func changed() {
        canvas?.mini?.makeRoom()
        guard calm else {
            canvas?.wake()
            return
        }
        for layer in [content.layer!, eqOverlay.layer!] {
            let f = CATransition()
            f.duration = Tokens.panelClose
            f.timingFunction = easeOut
            layer.add(f, forKey: "fold")
        }
        settle()
        shape()
    }
    func newPicture(of id: CGWindowID) {
        if track.tile == id {
            let f = CATransition()
            f.duration = Tokens.panelClose
            f.timingFunction = easeOut
            art.add(f, forKey: "new")
            picture()
        }
        rows.first { $0.track.tile == id }?.picture()
    }
    func newAppPicture(of app: String) {
        if track.tile == nil, track.app == app {
            let f = CATransition()
            f.duration = Tokens.panelClose
            f.timingFunction = easeOut
            art.add(f, forKey: "new")
            picture()
        }
        rows.first { $0.track.tile == nil && $0.track.app == app }?.picture()
    }
    /// The bars move only where you can see them and only while it plays. Called at each look (layoutPlay) and
    /// when the bars come or go.
    func hear() {
        let away = canvas?.isMediaAway == true
        setCanvasMediaAway(away)
        canvas?.syncKeyClock()
        let sound = Equalizer.isOn && !Tile.held && !calm && !ProcessInfo.processInfo.isLowPowerModeEnabled
        // Track on-canvas presence separately from window occlusion so transient occlusion (and offscreen windows)
        // pauses timers and the equalizer without collapsing an open card mid-interaction.
        let shownOnCanvas =
            Settings.shared.bool(.playBar)
            && !isHidden && alphaValue > 0.01 && superview != nil && canvas?.playBar === self
            && canvas?.systemAsleep != true
        let visible =
            shownOnCanvas && !away && canvas?.page == nil
            && window?.occlusionState.contains(.visible) == true
            && window?.isOnActiveSpace == true
        let moves = sound && track.on
        let heard = part > 0 || want > 0 ? rows.map(\.track).filter(\.on) : []
        let on = (moves || sound && !heard.isEmpty) && visible
        if !visible {
            clock?.invalidate()
            clock = nil
        } else if want == 1, clock == nil {
            let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.tellTime()
                self?.eq.tell()
            }
            t.tolerance = 0.1
            clock = t
        }
        if !shownOnCanvas {
            hoverWork?.cancel()
            hoverWork = nil
            if want != 0 || due {
                due = false
                want = 0
                eWant = 1
                over = false
            }
        }
        liveWant = moves && !eq.quiet ? 1 : 0
        if live != liveWant || up != upWant {
            if calm || !visible {
                live = liveWant
                up = upWant
                shape()
            } else {
                canvas?.wake()
            }
        }
        tellTime()
        if !sound || !visible {
            eq.end()
            return
        }
        let apps = ((track.on ? [track] : []) + (track.on ? [] : heard)).map { t in
            t.tile == nil ? t.app : t.tile.flatMap { canvas?.tiles[$0]?.app?.bundleIdentifier } ?? chromeID
        }  // ponytail: while this one plays the rows' bars move with it, also those of another program
        // Include WebKit/Gecko audio helpers and host browsers for web apps so every browser animates the equalizer.
        eq.set(on, BrowserRegistry.shared.audioBundlePrefixes(for: Set(apps)))
    }
    /// How much of the song is played, if its player says it (SongSpot).
    private var spot: SongSpot? { canvas?.songSpots[track.key] }
    private var played: CGFloat? { drag ?? spot.map { $0.part(track.on ? CACurrentMediaTime() : track.at) } }
    /// The time played and the time left, under the ends of the line.
    private func tellTime() {
        let s = want > 0 || part > 0 ? spot.flatMap { $0.timed ? $0 : nil } : nil
        let gone = s.map { (Double(played ?? 0) * $0.of).rounded(.down) }
        for (l, t) in zip(times, [gone.map(clockText), s.map { "-" + clockText($0.of.rounded(.down) - (gone ?? 0)) }])
        where l.string as? String != t { l.string = t }
        placeHead()
    }
    /// You can take hold of the song: its player has a slider that moves.
    private var seeks: Bool { spot != nil && track.tile.flatMap { canvas?.tiles[$0]?.songSlider } != nil }
    /// The line you take hold of: as high as the equalizer, short on the thin line, wider in your hand.
    private func placeHead() {
        let o = min(max(part, 0), 1)
        let says = max(0, (o - 0.57) / 0.43) * max(0, (e - 0.85) / 0.15)
        let r = PlayBar.parts(o, max(words, 0)).card.offsetBy(dx: 0, dy: (base - PlayRow.more * (1 - e)) * o)
        let on = says > 0 && seeks
        if head.isHidden == on { head.isHidden = !on }
        guard on else { return }
        let w: CGFloat = drag == nil ? 2 : 4
        let h = 14 + (r.height - 14) * min(max(live, 0), 1)
        let x = r.minX + ((played ?? 0) * r.width * 2).rounded() / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        head.bounds.size = CGSize(width: w, height: h)
        head.cornerRadius = w / 2
        head.position = CGPoint(x: x, y: r.midY)
        head.opacity = Float(says)
        CATransaction.commit()
    }
    private func picture() {
        eq.takes(canvas?.cover(track, art, badge))
        washes()
    }
    /// The card takes a breath of the cover's colour, from behind it.
    private func washes() {
        if !calm, let was = wash.presentation()?.colors ?? wash.colors {
            let f = CABasicAnimation(keyPath: "colors")
            f.fromValue = was
            f.duration = Tokens.panelOpen.response
            f.timingFunction = easeOut
            wash.add(f, forKey: "wash")
        }
        wash.colors =
            eq.cover.count == 3
            ? [
                eq.cover[0].withAlphaComponent(0.30).cgColor, eq.cover[2].withAlphaComponent(0.10).cgColor,
                eq.cover[2].withAlphaComponent(0).cgColor,
            ] : nil
    }
    /// A music setting changed.
    func restyle() {
        applyContrastBorder()
        picture()
        eq.restyle()
        washes()
        place()
        hear()
    }
    /// A right click: every look, at hand where it plays.
    override func menu(for e: NSEvent) -> NSMenu? {
        let m = NSMenu()
        let c = Copy.Pref.self
        let y = convert(e.locationInWindow, from: nil).y
        let to = NSMenuItem(title: Copy.Mini.go, action: #selector(goTo(_:)), keyEquivalent: "")
        to.target = self
        to.image = Copy.icon("goVideo")
        to.representedObject = rows.first { $0.frame.minY <= y && y < $0.frame.maxY }?.track.key ?? track.key
        m.addItem(to)
        m.addItem(.separator())
        for (title, key, all) in [
            (c.eqLook, "eqLook", Look.allCases.map(\.rawValue)),
            (c.eqSmall, "eqSmall", SmallLook.allCases.map(\.rawValue)),
            (c.eqColours, "eqColours", Inks.allCases.map(\.rawValue)),
        ] {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for v in all {
                let i = NSMenuItem(title: v, action: #selector(pick(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = [key, v]
                i.state = Settings.shared.string(key) == v ? .on : .off
                sub.addItem(i)
            }
            top.image = Copy.icon(key == "eqColours" ? "colour" : key)
            top.submenu = sub
            top.isEnabled = Equalizer.isOn
            m.autoenablesItems = false
            m.addItem(top)
        }
        m.addItem(.separator())
        let s = NSMenuItem(title: c.musicSettings, action: #selector(musicSettings), keyEquivalent: "")
        s.target = self
        s.image = Copy.icon("settings")
        m.addItem(s)
        return m.withIcons
    }
    @objc private func goTo(_ i: NSMenuItem) {
        if let t = ([track] + rows.map(\.track)).first(where: { $0.key == i.representedObject as? String }) {
            canvas?.go(to: t)
        }
    }
    @objc private func pick(_ i: NSMenuItem) {
        if let p = i.representedObject as? [String] {
            haptic(.change)
            Settings.shared.set(p[0], p[1])
        }
    }
    @objc private func musicSettings() { SettingsWindow.show(pane: SettingsWindow.paneNames.firstIndex(of: "music")) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() }
    }
    /// With a window in the middle, or a selection's bar, only the cover and the key.
    func place() {
        guard let c = canvas else { return }
        let w =
            [(track.title, Tokens.pill), (track.by, Tokens.caption)].map {
                ($0.0 as NSString).size(withAttributes: [.font: Tokens.font($0.1)]).width
            }.max()!.rounded(.up) + 2
        let leftClear: CGFloat =
            Settings.shared.string(.toolbarPlace) == "Left"
            ? (c.toolbar?.frame.maxX ?? (Shelf.edge + 262)) : (Shelf.edge + c.leftDockClearance())
        let room = c.bounds.maxX - Shelf.edge - c.rightDockClearance() - leftClear - 2 * Shelf.gap - PlayBar.least - 10
        wordsWant = c.playSmall || room < 48 ? 0 : min(w, 168, room)
        if calm || alphaValue < 0.01 || superview == nil {
            words = wordsWant
            wordsSpeed = 0
        } else if moving {
            c.wake()
        }
        shape()
    }
    private var glyph: CGFloat = 0
    private var lastPanelSize = CGSize.zero
    private var shapeAccum: Double = 0
    private var lastGlassRadius: CGFloat = -1
    private var lastGlassSize = CGSize.zero
    private func shape() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let o = min(max(part, 0), 1)
        let one = track.by.isEmpty
        let p = PlayBar.parts(o, max(words, 0), one: one, bars: PlayBar.barsIn ? min(max(up, 0), 1) : 0, rows: high)
        let says = max(0, (o - 0.57) / 0.43)
        let r = Tokens.Radius.toolbar + (Tokens.Radius.sheet - Tokens.Radius.toolbar) * o
        let keysIn = max(0, o * 2 - 1)
        let e = min(max(e, 0), 1)
        let it = PlayBar.item(e, one: one, bars: track.on && Equalizer.isOn)
        let full = PlayBar.item(1, one: one, bars: true)
        let y = base * o
        let own = says * it.says
        func moved(_ r: CGRect, _ a: CGRect, _ b: CGRect) -> CGRect {
            CGRect(
                x: r.minX + (a.minX - b.minX) * o, y: r.minY + (a.minY - b.minY) * o + y,
                width: max(r.width + (a.width - b.width) * o, 0), height: r.height + (a.height - b.height) * o)
        }  // r: where it is on the card that is open so far; a, b: the item now, and open
        // Snap to whole points so the end of a spring doesn't churn NSGlassEffectView relayouts on sub-pixel steps.
        let snapped = CGSize(width: p.glass.width.rounded(), height: p.glass.height.rounded())
        if snapped != frame.size {
            setFrameSize(snapped)
            canvas?.layoutShelf()
        }
        let sizeChanged = bounds.size != lastGlassSize
        if sizeChanged {
            lastGlassSize = bounds.size
            panel.frame = bounds
        }
        let qR = (r * 2).rounded() / 2
        if qR != lastGlassRadius {
            lastGlassRadius = qR
            if #available(macOS 26.0, *), let g = panel as? NSGlassEffectView {
                g.cornerRadius = qR
            } else {
                panel.layer?.cornerRadius = qR
            }
        }
        content.frame = bounds
        content.layer!.cornerRadius = qR
        if sizeChanged && !moving {
            if #available(macOS 26.0, *), panel is NSGlassEffectView {
            } else {
                machine(content, Settings.shared.theme)
            }
        }
        eqOverlay.frame = bounds
        eqOverlay.layer!.cornerRadius = qR
        controlsOverlay.frame = bounds
        controlsOverlay.layer!.cornerRadius = qR
        let k = 1 - 0.12 * (1 - up) * (1 - o * (1 - e))
        let a = moved(p.art, it.art, full.art)
        art.bounds.size = CGSize(width: a.width * k, height: a.height * k)
        art.position = CGPoint(x: a.midX, y: a.midY)  // not its frame: a record turns
        art.cornerRadius = ((Equalizer.isOn && eq.smallLook == .record ? 12 : 6) * (1 - o) + (6 + 4 * e) * o) * k
        name.frame = moved(p.name, it.name, full.name)
        by.frame = moved(p.by, it.by, full.by)
        for (l, small, big) in [(name, Tokens.pill, Tokens.songTitle), (by, Tokens.caption, Tokens.nameStrip)] {
            letters(l, small, big, o < 0.5 ? 0 : e)
        }
        let down = y - PlayRow.more * (1 - e) * o  // the song's line and the times come out from under the words
        for (l, r) in zip(times, p.times) {
            l.frame = r.offsetBy(dx: 0, dy: down)
            l.opacity = Float(own)
        }
        song.frame = bounds
        wash.frame = bounds
        // while one opens and one closes the glow stays, and goes over to the new colour
        wash.opacity = Float(o * max(e, rows.map(\.e).max() ?? 0))
        wash.startPoint.y = (y + 32) / max(p.glass.height, 1)
        wash.endPoint.y = wash.startPoint.y + 1.14
        eq.mini.isHidden = !Equalizer.isOn
        eq.mini.frame = bounds
        eq.mini.opacity = Float(max(0, 1 - o / 0.08) * (PlayBar.barsIn ? up : 1))
        eq.stand(p.card.offsetBy(dx: 0, dy: down), live: min(max(live, 0), 1), own)
        eq.lay(o, p.glass, p.mini)
        badge.frame = it.badge.offsetBy(dx: p.art.maxX - full.art.maxX, dy: p.art.minY - full.art.minY + y)
        badge.opacity = Float(says)
        placeHead()
        bars.frame = it.bars.offsetBy(dx: 0, dy: y)
        bars.opacity = Float(says * (1 - e))
        bars.isHidden = !track.on || !Equalizer.isOn || e == 1
        back.frame = CGRect(x: 8, y: y + 4, width: max(p.glass.width - 16, 0), height: it.high - 8)
        line.frame = CGRect(x: 16, y: y, width: max(p.glass.width - 32, 0), height: 0.5)
        line.opacity = Float(says)
        line.isHidden = order.first == track.key
        var foot: CGFloat = 0
        for k in order {  // each item on the one under it
            guard k != track.key, let r = rows.first(where: { $0.track.key == k }) else {
                foot += k == track.key ? it.high : 0
                continue
            }
            r.alphaValue = says
            r.isHidden = says == 0
            r.lay(foot, first: foot == 0)
            let re = min(max(r.e, 0), 1)
            let rit = PlayBar.item(re, one: r.track.by.isEmpty, bars: r.track.on && Equalizer.isOn)
            r.bars.frame = rit.bars.offsetBy(dx: 0, dy: foot)
            r.bars.opacity = Float(says * (1 - re))
            r.bars.isHidden = says == 0 || !r.track.on || !Equalizer.isOn
            foot += r.frame.height
        }
        for l in [name, by] { l.opacity = Float(p.says * (o < 0.5 && moving ? min(1, words / max(wordsWant, 48)) : 1)) }
        // Quantize the play/pause symbol to two sizes (13 pt pill, 20 pt card) so 120 Hz spring frames never
        // re-rasterize 15 intermediate SF Symbols on the main thread.
        let size: CGFloat = (o * e) < 0.5 ? 13 : 20
        if size != glyph {
            glyph = size
            keys[1].symbolConfiguration = .init(pointSize: size, weight: .semibold)
        }
        for (i, b) in keys.enumerated() {
            b.frame = moved(p.keys[i], it.keys[i], full.keys[i])
            if i != 1 {
                b.alphaValue = keysIn * (i == 0 ? it.says : 1)
                b.isHidden = b.alphaValue == 0 || deaf
            }
        }  // a hidden key takes no press
        if !moving, panel.frame.size != lastPanelSize {
            lastPanelSize = panel.frame.size
            panel.layoutSubtreeIfNeeded()
        }
        if !moving {
            removeAllToolTips()
            if part == 1, e == 0 || e == 1 {
                tips = [Copy.Mini.go as NSString, track.title as NSString]
                addToolTip(a, owner: tips[0], userData: nil)
                addToolTip(name.frame, owner: tips[1], userData: nil)
            }
        }
    }
    func step(_ dt: CGFloat) {
        if moving {
            // Not while the view flies: each new width lays the glass out again, 3 to 5 ms of a frame of 8.3
            // (measured: 129 of 163 samples of a flight's pointer step). The words fold once the view has landed.
            // And in one step then: your pointer and keys go into the page in that moment.
            let flying = canvas?.fly != nil
            if flying {
                wordsLate = wordsLate || words != wordsWant
            } else if wordsLate {
                (words, wordsSpeed, wordsLate) = (wordsWant, 0, false)
            }
            if flying, !movingButWords { return }
            springStep(&part, &speed, to: want, dt)
            if !flying { springStep(&words, &wordsSpeed, to: wordsWant, dt, done: 0.5) }
            springStep(&up, &upSpeed, to: upWant, dt)
            springStep(&live, &liveSpeed, to: liveWant, dt)
            springStep(&high, &highSpeed, to: rowsHigh, dt, done: 0.5)
            springStep(&e, &eSpeed, to: eWant, dt)
            rows.forEach { springStep(&$0.e, &$0.speed, to: 0, dt) }
            shapeAccum += Double(dt)
            let settled = !moving
            if shouldShapeGlassTick(accumDt: shapeAccum, settled: settled) {
                shapeAccum = 0
                shape()
            }
        } else {
            shapeAccum = 0
        }
    }

    override func mouseEntered(with e: NSEvent) { hover(true) }
    override func mouseExited(with e: NSEvent) {
        hover(false)
        point(false)
    }
    override func mouseMoved(with e: NSEvent) {
        let y = convert(e.locationInWindow, from: nil).y - base
        point(self.e < 0.5 && part == 1 && y >= 0 && y < PlayRow.high)
    }
    /// As a row, it answers the pointer as the rows do.
    private func point(_ on: Bool) {
        guard on != over, zone == nil else { return }
        over = on
        if let i = canvas?.ink { tint(back, i, on ? 0.06 : 0, on ? Tokens.hoverIn : Tokens.hoverOut) }
    }
    /// As the map: a hand on its way past opens nothing.
    private func hover(_ on: Bool) {
        due = on
        hoverWork?.cancel()
        hoverWork = nil
        if !on, drag != nil { return }  // your hand holds the song
        let work = DispatchWorkItem { [weak self] in
            guard let s = self, s.due == on, s.superview != nil, s.canvas?.playBar === s, s.want != (on ? 1 : 0) else {
                return
            }
            s.hoverWork = nil
            if on, s.part == 0 {
                s.canvas?.layoutPlay()
                guard s.superview != nil, s.canvas?.playBar === s else { return }
            }  // the items in their order of now
            if !on { s.eWant = 1 }
            s.want = on ? 1 : 0
            log("play: \(on ? "open" : "a pill again")")
            NSAccessibility.post(
                element: s, notification: .announcementRequested,
                userInfo: [.announcement: on ? "Now Playing expanded" : "Now Playing collapsed"])
            if on {
                s.picture()
                s.rows.forEach { $0.picture() }
            } else {
                s.canvas?.layoutPlay()
            }  // a video's picture of now; closed, it shows what plays now
            s.clock?.invalidate()
            if on {
                let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak s] _ in
                    s?.tellTime()
                    s?.eq.tell()
                }
                t.tolerance = 0.1
                s.clock = t
            } else {
                s.clock = nil
            }  // only while the card is open
            s.tellTime()
            s.canvas?.mini?.makeRoom()
            if calm {
                s.part = s.want
                s.settle()
                s.shape()
            } else {
                s.canvas?.wake()
            }
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (on ? 0.18 : 0.22), execute: work)
    }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? {
        let h = super.hitTest(p)
        return h == nil || h is Press || h is PlayRow ? h : self
    }
    /// On the song's line your hand takes hold of it: it goes with the hand, and the player gets the place when
    /// you let go. A press here is not the canvas's, nor its drag: the canvas would begin a selection from its
    /// last click.
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if part > 0.9, self.e > 0.9, seeks, songLine.insetBy(dx: -6, dy: -4).contains(p) {
            held = track
            hold(e)
            return
        }
        zone = at(p)
        if zone == .cover {
            art.opacity = 0.6
        } else if zone == .body, part == 1, let i = canvas?.ink {
            tint(back, i, 0.10, Tokens.press)
        }
    }
    /// A small bar, and a card with one player, are one thing: a click goes to the window.
    private func at(_ p: CGPoint) -> Zone? {
        let y = p.y - base
        return !bounds.contains(p)
            ? nil
            : part < 0.9 || rows.isEmpty || art.frame.insetBy(dx: -4, dy: -4).contains(p)
                ? .cover : y >= 0 && y < PlayRow.high + PlayRow.more * e ? .body : nil
    }
    override func mouseDragged(with e: NSEvent) { if drag != nil { hold(e) } }
    private func hold(_ e: NSEvent) {
        let r = songLine
        drag = min(max((convert(e.locationInWindow, from: nil).x - r.minX) / r.width, 0), 1)
        tellTime()
        eq.tell()
    }
    override func mouseUp(with e: NSEvent) {
        if let f = drag {
            if (held.key, held.title) == (track.key, track.title) {
                canvas?.seek(track, to: f)
                haptic(.pass)
            }
            drag = nil
            tellTime()
            eq.tell()
            if !bounds.contains(convert(e.locationInWindow, from: nil)) { hover(false) }
            return
        }
        let was = zone
        zone = nil
        art.opacity = 1
        if let i = canvas?.ink { tint(back, i, over ? 0.06 : 0, Tokens.hoverOut) }
        guard let was, was == at(convert(e.locationInWindow, from: nil)) else { return }  // let go elsewhere: nothing
        if was == .cover { canvas?.go(to: track) } else { fold() }
    }
    func cancelDrag() {
        guard drag != nil || zone != nil else { return }
        let scrubbing = drag != nil
        drag = nil
        zone = nil
        art.opacity = 1
        if let i = canvas?.ink { tint(back, i, over ? 0.06 : 0, Tokens.hoverOut) }
        tellTime()
        eq.tell()
        // hover(false) was held back during the scrub; mouseUp makes up for it, a cancel must too
        if scrubbing, let w = window, !bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil)) {
            hover(false)
        }
    }
    override func scrollWheel(with e: NSEvent) {}
}

/// One more that plays, an item of the open card: its cover with its app on it, its words, its own keys. A click
/// opens it (PlayBar.open); its cover goes to its window. e: what is left of the open player it was.
final class PlayRow: NSView {
    static let high: CGFloat = 46, more: CGFloat = 78  // more: what an open one is higher, 124 in all
    private(set) var track: Track
    var e: CGFloat = 0, speed: CGFloat = 0, up: CGFloat = 1
    private weak var canvas: CanvasView?
    private let art = CALayer(), badge = CALayer(), name = CATextLayer(), by = CATextLayer(), line = CALayer(),
        back = CALayer(), ink: NSColor
    let bars = CALayer()  // Equalizer.rows
    private(set) var keys: [Press] = []  // play, next
    private var zone: PlayBar.Zone?, over = false, tips: [NSString] = [], glyph: CGFloat = 13
    init(_ t: Track, _ c: CanvasView) {
        track = t
        canvas = c
        ink = c.ink
        super.init(frame: .zero)
        wantsLayer = true
        let still = Chrome.still(
            "contents", "string", "hidden", "opacity", "bounds", "position", "cornerRadius", "fontSize",
            "backgroundColor")
        art.cornerCurve = .continuous
        art.masksToBounds = true
        art.contentsGravity = .resizeAspectFill
        badge.contentsGravity = .resizeAspect
        back.cornerRadius = Tokens.Radius.tile
        back.cornerCurve = .continuous
        line.backgroundColor = ink.withAlphaComponent(Tokens.previewEdge).cgColor
        for (l, f, a) in [(name, Tokens.pill, Tokens.inkPrimary), (by, Tokens.caption, Tokens.inkSecondary)] {
            l.font = Tokens.font(f)
            l.fontSize = f.size
            l.contentsScale = 2
            l.truncationMode = .end
            l.foregroundColor = ink.withAlphaComponent(a).cgColor
        }
        for l in [back, art, badge, name, by, line] {
            l.actions = still
            l.staysSharpWhenSmaller()
            layer!.addSublayer(l)
        }
        bars.actions = still
        bars.staysSharpWhenSmaller()
        for act in [
            { [weak self] in if let s = self { s.canvas?.playPause(s.track) } },
            { [weak self] in if let s = self { s.canvas?.press(s.track, 2) } },
        ] as [() -> Void] {
            let b = playKey(ink, 13, act)
            addSubview(b)
            keys.append(b)
        }
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        keys[1].dress("forward.fill", Copy.Play.next)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        show(t)
        picture()
        setAccessibilityCustomActions(
            [
                (Copy.Play.open, { [weak self] in self.map { $0.canvas?.playBar?.open($0) } }),
                (Copy.Mini.go, { [weak self] in self.map { $0.canvas?.go(to: $0.track) } }),
            ].map { what, act in
                NSAccessibilityCustomAction(name: what) {
                    act()
                    return true
                }
            })
    }
    required init?(coder: NSCoder) { nil }
    func show(_ t: Track, can: Bool? = nil) {
        let new = t.title != track.title || name.string == nil
        let allowed = can ?? (canvas?.reaches(t) ?? false)
        track = t
        name.string = t.title
        by.string = t.by
        setAccessibilityLabel(Copy.Play.label(t.title, t.by))
        if new { picture() }
        bars.isHidden = isHidden || !t.on || !Equalizer.isOn
        keys[0].dress(
            t.on ? "pause.fill" : "play.fill",
            !allowed ? Copy.Play.deaf : t.on ? Copy.Mini.pause : Copy.Mini.play)
        keys[0].isEnabled = allowed
        keys[0].alphaValue = allowed ? 1 : 0.35
        keys[1].isHidden = !allowed
        if frame.width > 0 { lay(frame.minY, first: line.isHidden) }
    }
    /// Its parts for e, on the foot y of the card.
    func lay(_ y: CGFloat, first: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let e = min(max(e, 0), 1)
        let it = PlayBar.item(e, one: track.by.isEmpty, bars: track.on && Equalizer.isOn)
        let k = 1 - 0.12 * (1 - up) * e
        let to = CGRect(x: 0, y: y, width: Equalizer.width + 92, height: it.high)
        if frame != to { frame = to }
        art.frame = it.art.insetBy(dx: it.art.width * (1 - k) / 2, dy: it.art.height * (1 - k) / 2)
        art.cornerRadius = (6 + 4 * e) * k
        badge.frame = it.badge
        name.frame = it.name
        by.frame = it.by
        letters(name, Tokens.pill, Tokens.songTitle, e)
        letters(by, Tokens.caption, Tokens.nameStrip, e)
        line.frame = CGRect(x: 16, y: 0, width: to.width - 32, height: 0.5)
        line.isHidden = first
        back.frame = CGRect(x: 8, y: 4, width: to.width - 16, height: it.high - 8)
        keys[0].frame = it.keys[1]
        keys[1].frame = it.keys[2]
        let size: CGFloat = e >= 0.5 ? 20 : 13
        if size != glyph {
            glyph = size
            keys[0].symbolConfiguration = .init(pointSize: size, weight: .semibold)
        }
        if e == 0, tips.last as String? != track.title {
            removeAllToolTips()
            tips = [Copy.Mini.go as NSString, track.title as NSString]
            addToolTip(it.art, owner: tips[0], userData: nil)
            addToolTip(it.name, owner: tips[1], userData: nil)
        }
    }
    func picture() { _ = canvas?.cover(track, art, badge) }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? {
        let h = super.hitTest(p)
        return h == nil || h is Press ? h : self
    }
    override func mouseEntered(with e: NSEvent) {
        over = true
        if zone == nil { tint(back, ink, 0.06, Tokens.hoverIn) }
    }
    override func mouseExited(with e: NSEvent) {
        over = false
        if zone == nil { tint(back, ink, 0, Tokens.hoverOut) }
    }
    private func at(_ e: NSEvent) -> PlayBar.Zone? {
        let p = convert(e.locationInWindow, from: nil)
        return !bounds.contains(p) ? nil : art.frame.insetBy(dx: -4, dy: -4).contains(p) ? .cover : .body
    }
    override func mouseDown(with e: NSEvent) {
        zone = at(e)
        if zone == .cover { art.opacity = 0.6 } else { tint(back, ink, 0.10, Tokens.press) }
    }
    override func mouseDragged(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) {
        let was = zone
        zone = nil
        art.opacity = 1
        tint(back, ink, over ? 0.06 : 0, Tokens.hoverOut)
        guard let was, was == at(e) else { return }  // let go elsewhere: nothing
        if was == .cover { canvas?.go(to: track) } else { canvas?.playBar?.open(self) }
    }
}
/// The words of an item between a row's (e 0) and the open player's: the size goes with it, the weight changes half
/// way.
private func letters(_ l: CATextLayer, _ small: Tokens.Face, _ big: Tokens.Face, _ e: CGFloat) {
    let f = e < 0.5 ? small : big
    let font = Tokens.font(f)
    let size = ((small.size + (big.size - small.size) * e) * 4).rounded() / 4
    if l.fontSize != size || (l.font as? NSFont) != font {
        l.font = font
        l.fontSize = size
    }
}
/// The ground of an item under the pointer, or under a press.
func tint(_ l: CALayer, _ ink: NSColor, _ a: CGFloat, _ d: Double) {
    let to = ink.withAlphaComponent(a).cgColor
    // Never pass duration 0 to CABasicAnimation: CoreAnimation treats 0 as 0.25 s.
    if d <= 0 || calm {
        l.removeAnimation(forKey: "tint")
        l.backgroundColor = to
        return
    }
    let f = CABasicAnimation(keyPath: "backgroundColor")
    f.fromValue = l.presentation()?.backgroundColor ?? l.backgroundColor
    f.toValue = to
    f.duration = d
    f.timingFunction = easeOut
    l.backgroundColor = to
    l.add(f, forKey: "tint")
}

/// A page's title names this song, or the song's name holds the page's title.
func titlesMatch(_ page: String, _ song: String) -> Bool {
    let p = page.trimmingCharacters(in: .whitespacesAndNewlines)
    let s = song.trimmingCharacters(in: .whitespacesAndNewlines)
    return !p.isEmpty && !s.isEmpty && (p.localizedCaseInsensitiveContains(s) || s.localizedCaseInsensitiveContains(p))
}
/// Back-compatible overload for callers without `soundOf` / `isBareTitle` metadata.
func matchNowPlayingTileID(
    bundleID: String?, pid: pid_t, title: String,
    candidates: [(
        id: CGWindowID, bundleID: String?, pid: pid_t, title: String, isAudio: Bool, soundAt: Double, used: Double
    )]
) -> CGWindowID? {
    matchNowPlayingTileID(
        bundleID: bundleID, pid: pid, title: title,
        candidates: candidates.map {
            ($0.id, $0.bundleID, $0.pid, $0.title, $0.isAudio, $0.soundAt, $0.used, nil, false)
        })
}

/// Matches a MediaRemote Now Playing snapshot deterministically to the right browser tile (including WebKit/Gecko
/// XPC helper processes such as `com.apple.WebKit.GPU` and `org.mozilla.plugincontainer`).
/// Never binds a snapshot to a browser tile whose visible title names a different page/video.
func matchNowPlayingTileID(
    bundleID: String?, pid: pid_t, title: String,
    candidates: [(
        id: CGWindowID, bundleID: String?, pid: pid_t, title: String, isAudio: Bool, soundAt: Double, used: Double,
        soundOf: String?, isBareTitle: Bool
    )]
) -> CGWindowID? {
    let helperEngine: BrowserEngine? = bundleID.flatMap { b in
        if b.hasPrefix("com.apple.WebKit.") { return .webkit }
        if b.hasPrefix("org.mozilla.plugincontainer") { return .gecko }
        return nil
    }
    var best: (id: CGWindowID, score: Int, soundAt: Double, used: Double)?
    for c in candidates {
        let exactBid = bundleID.map { !$0.isEmpty && c.bundleID == $0 } ?? false
        let samePid = pid > 0 && c.pid == pid
        let engineMatch =
            helperEngine.map { eng in
                c.bundleID.flatMap { BrowserRegistry.shared.anyAdapter(for: $0)?.engine } == eng
            } ?? false
        let named = titlesMatch(c.title, title)
        let soundMatch = c.soundOf.map { titlesMatch($0, title) } ?? false
        let bareAudio = c.isAudio && c.isBareTitle
        // Never bind a stale MediaRemote snapshot to a window explicitly showing a different video/page.
        guard named || soundMatch || bareAudio else { continue }
        // a helper alone proves nothing: every app with a web view has the same one
        guard exactBid || samePid || (engineMatch && (named || soundMatch)) else { continue }
        var score = named ? 100 : (soundMatch ? 85 : 10)
        if exactBid { score += 40 }
        if c.isAudio { score += 20 }
        if let cur = best {
            if (score, c.soundAt, c.used) > (cur.score, cur.soundAt, cur.used) {
                best = (c.id, score, c.soundAt, c.used)
            }
        } else {
            best = (c.id, score, c.soundAt, c.used)
        }
    }
    return best?.id
}

extension CanvasView {
    /// Called once, at the start, and whenever `playBar`, `miniVideo`, or PiP state changes.
    func watchSound() { syncMediaTracking() }

    /// Starts or tears down `SoundWatch`, `mediaTimer`, and onset bursts based on `needsMediaTracking`.
    func syncMediaTracking() {
        if needsMediaTracking {
            if soundWatch == nil {
                soundWatch = SoundWatch { [weak self] in
                    guard let self, self.needsMediaTracking else { return }
                    self.lookMedia(force: true)
                }
            }
            startMediaTimerIfNeeded()
        } else {
            soundWatch?.stop()
            soundWatch = nil
            stopMediaTimer()
            cancelMediaOnsetBursts()
            keyClock?.invalidate()
            keyClock = nil
            mediaOn = false
            mediaAgain = false
            mediaState.forceAgain = false
            mediaState.mediaDirty = false
        }
    }
    func hearMusic() {
        guard !mediaState.musicHeard else { return }
        mediaState.musicHeard = true
        for n in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(heardMusic(_:)), name: .init(n), object: nil,
                suspensionBehavior: .deliverImmediately)
        }
        mediaState.terminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] n in  // one that crashed says no "Stopped"
            guard let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            else { return }
            self?.mediaState.appArt.removeValue(forKey: id)
            if self?.appTracks.removeValue(forKey: id) != nil {
                self?.layoutPlay()
            }
        }
        ExtensionBridge.shared.onUpdate = { [weak self] in
            guard let self, !Tile.quitting, self.needsMediaTracking else { return }
            let sig = ExtensionBridge.shared.audibleSignature()
            guard sig != self.mediaState.lastBridgeAudioSig else { return }
            self.mediaState.lastBridgeAudioSig = sig
            if self.isMediaAway {
                self.mediaState.mediaDirty = true
            } else {
                self.lookMedia(force: true)
            }
        }
        if !hooks || ProcessInfo.processInfo.arguments.contains("--nowplaying") {
            NowPlayingBridge.shared.start { [weak self] snap in self?.applyNowPlaying(snap) }
            NativeMusicBridge.shared.queryInitialState(
                { [weak self] update in
                    self?.applyNativeMusicUpdate(update, resolveArt: false)
                },
                onArt: { [weak self] resolvedApp, resolvedTitle, img in
                    self?.applyResolvedNativeArt(app: resolvedApp, title: resolvedTitle, image: img)
                })
        }
    }

    func applyNativeMusicUpdate(_ update: NativeMusicUpdate, resolveArt: Bool = true) {
        guard !Tile.quitting, needsMediaTracking else { return }
        let app = update.app
        let was = appTracks[app]
        // Never clobber an already-known newer notification or real song title with a stale or bare app-name fallback.
        if let was, was.on, !update.isPlaying { return }
        let appFallback = app == "com.apple.Music" ? "Music" : "Spotify"
        if update.title == appFallback, let was, !was.title.isEmpty, was.title != appFallback { return }
        let now = CACurrentMediaTime()
        if let spot = update.spot {
            songSpots[app] = was?.title == update.title ? spot.after(songSpots[app]) : spot
        }
        appTracks[app] = Track(
            title: update.title,
            by: update.artist.isEmpty ? (app == "com.apple.Music" ? "Music" : "Spotify") : update.artist,
            app: app, on: update.isPlaying,
            at: was?.on == update.isPlaying && was != nil ? was!.at : now)
        if let art = update.art {
            mediaState.appArt[app] = (update.title, art)
            playBar?.newAppPicture(of: app)
        } else if resolveArt, mediaState.appArt[app]?.title != update.title {
            NativeMusicBridge.shared.resolveArtwork(
                app: app, title: update.title, artist: update.artist, userInfo: [:]
            ) { [weak self] resolvedApp, resolvedTitle, img in
                self?.applyResolvedNativeArt(app: resolvedApp, title: resolvedTitle, image: img)
            }
        }
        layoutPlay()
    }

    func applyResolvedNativeArt(app: String, title: String, image: CGImage) {
        guard !Tile.quitting, appTracks[app]?.title == title else { return }
        mediaState.appArt[app] = (title, image)
        playBar?.newAppPicture(of: app)
    }

    /// Instant MediaRemote Now Playing update: keeps album art, title, artist and seek spot crisp at 0 ms lag
    /// across YouTube Music, Spotify, Music, Safari, Safari TP, Firefox, Brave, Edge, Dia, and any Chromium PWA/tab.
    func applyNowPlaying(_ snap: NowPlayingSnapshot) {
        guard !Tile.quitting, needsMediaTracking else { return }
        // Cleared MediaRemote snapshot (title disappeared): drop stale browser Now Playing pin.
        if snap.title.isEmpty {
            if let oldID = nowPlayingTileID, let oldTile = tiles[oldID], oldTile.media == .audio {
                nowPlayingOn = false
                nowPlayingTileID = nil
                setMedia(oldTile, .quiet)
                layoutPlay()
            } else if nowPlayingOn || nowPlayingTileID != nil {
                nowPlayingOn = false
                nowPlayingTileID = nil
                layoutPlay()
            }
            return
        }
        // Route native macOS Music and Spotify snapshots strictly to their own appTracks slots without touching tiles.
        if let bid = snap.bundleID, NativeMusicBridge.supportedApps.contains(bid) {
            nowPlayingOn = false
            nowPlayingTileID = nil
            NativeMusicBridge.shared.noteExternalUpdate(for: bid)
            let was = appTracks[bid]
            // Ignore stale paused launch snapshots so an hours-old track isn't pinned into PlayBar for 5 minutes.
            if was == nil && !snap.isPlaying { return }
            let titleChanged = was?.title != snap.title
            if snap.duration > 1 {
                let spot = SongSpot(at: snap.elapsed, of: snap.duration, read: snap.receivedAt)
                songSpots[bid] = titleChanged ? spot : spot.after(songSpots[bid])
            }
            let by = snap.artist.isEmpty ? (bid == "com.apple.Music" ? "Music" : "Spotify") : snap.artist
            appTracks[bid] = Track(
                title: snap.title, by: by, app: bid, on: snap.isPlaying,
                at: was?.on == snap.isPlaying && was != nil ? was!.at : snap.receivedAt)
            if let art = snap.art {
                mediaState.appArt[bid] = (snap.title, art)
                playBar?.newAppPicture(of: bid)
            } else if titleChanged || mediaState.appArt[bid]?.title != snap.title {
                NativeMusicBridge.shared.resolveArtwork(
                    app: bid, title: snap.title, artist: snap.artist, userInfo: [:]
                ) { [weak self] resolvedApp, resolvedTitle, img in
                    self?.applyResolvedNativeArt(app: resolvedApp, title: resolvedTitle, image: img)
                }
            }
            layoutPlay()
            return
        }
        let candidates = tiles.values.compactMap {
            t -> (
                id: CGWindowID, bundleID: String?, pid: pid_t, title: String, isAudio: Bool, soundAt: Double,
                used: Double, soundOf: String?, isBareTitle: Bool
            )? in
            guard !t.closing, t.window != nil else { return nil }
            let pageTitle = t.tabTitle ?? t.window?.title ?? ""
            return (
                id: t.id, bundleID: t.app?.bundleIdentifier, pid: t.pid ?? 0,
                title: pageTitle, isAudio: t.media == .audio, soundAt: t.soundAt,
                used: t.used, soundOf: t.soundOf, isBareTitle: isBareAppTitle(pageTitle, app: t.appName)
            )
        }
        guard
            let tid = matchNowPlayingTileID(
                bundleID: snap.bundleID, pid: snap.pid, title: snap.title, candidates: candidates),
            let t = tiles[tid]
        else { return }
        // Ignore stale paused launch snapshots on browser tiles that aren't playing this track.
        if !snap.isPlaying && t.media != .audio && t.song?.title != snap.title { return }
        nowPlayingTileID = t.id
        nowPlayingOn = snap.isPlaying
        let newSong = Song(title: snap.title, by: snap.artist, cover: t.song?.cover)
        let titleChanged = t.song?.title != snap.title
        if titleChanged || t.song?.by != snap.artist {
            if titleChanged {
                t.songSince = snap.receivedAt
                t.artTries = 0
                songSpots["\(t.id)"] = nil
            }
            t.song = newSong
            mediaQueue.async {
                t.songHeard = newSong
            }
        }
        if let art = snap.art {
            mediaState.artGen[t.id] = (mediaState.artGen[t.id] ?? 0) &+ 1
            mediaState.artRank[t.id] = 2
            t.art = art
            t.artOf = snap.title
            playBar?.newPicture(of: t.id)
        } else if titleChanged {
            t.art = nil
            t.artOf = nil
            mediaState.artGen[t.id] = (mediaState.artGen[t.id] ?? 0) &+ 1
            mediaState.videoCutGen[t.id] = (mediaState.videoCutGen[t.id] ?? 0) &+ 1
            mediaState.lastArtFreshGen[t.id] = nil
            if t.song?.cover != nil {
                artLater(t)
            } else {
                playBar?.newPicture(of: t.id)
            }
        }
        if snap.duration > 1 {
            let spot = SongSpot(at: snap.elapsed, of: snap.duration, read: snap.receivedAt)
            if sought[t.id].map({ snap.receivedAt > $0 + 1.5 }) ?? true {
                songSpots["\(t.id)"] = titleChanged ? spot : spot.after(songSpots["\(t.id)"])
            }
        }
        if snap.isPlaying {
            setMedia(t, .audio)
        } else if t.media == .audio {
            setMedia(t, .quiet)
        }
        layoutPlay()
    }
    @objc private func heardMusic(_ n: Notification) {
        guard needsMediaTracking else { return }
        let app = n.name.rawValue.hasPrefix("com.apple") ? "com.apple.Music" : "com.spotify.client"
        NativeMusicBridge.shared.noteExternalUpdate(for: app)
        let info = n.userInfo ?? [:]
        let was = appTracks[app]
        guard let s = trackSaid(info) else {
            appTracks[app] = nil
            mediaState.appArt[app] = nil
            layoutPlay()
            return
        }
        if let spot = spotSaid(info, new: was != nil && was!.title != s.title) {
            songSpots[app] = spot
        } else if was?.title != s.title {
            songSpots[app] = nil
        } else if let was, !was.on, s.on {
            resumed(app, was.at)
        }
        let artist = s.by.isEmpty ? (app == "com.apple.Music" ? "Music" : "Spotify") : s.by
        appTracks[app] = Track(
            title: s.title, by: artist, app: app,
            on: s.on, at: was?.on == s.on && was != nil ? was!.at : CACurrentMediaTime())
        if mediaState.appArt[app]?.title != s.title {
            NativeMusicBridge.shared.resolveArtwork(
                app: app, title: s.title, artist: s.by, userInfo: info
            ) { [weak self] resolvedApp, resolvedTitle, img in
                self?.applyResolvedNativeArt(app: resolvedApp, title: resolvedTitle, image: img)
            }
        }
        layoutPlay()
    }
    private static let countInTitleRegex = try? NSRegularExpression(pattern: #"\s*\(\d+\+?\)\s*"#)
    private static var appIconCache: [String: CGImage] = [:]

    /// A page's title without the count of what is new: "Inbox (1)" and "Inbox (2)" are one page.
    func pageName(_ t: Tile) -> String {
        let cleaned = BrowserRegistry.shared.cleanTitle(
            t.tabTitle ?? t.window?.title ?? "", bundleID: t.app?.bundleIdentifier)
        guard let re = Self.countInTitleRegex else {
            return cleaned.trimmingCharacters(in: .whitespaces)
        }
        let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
        return re.stringByReplacingMatches(in: cleaned, range: range, withTemplate: " ")
            .trimmingCharacters(in: .whitespaces)
    }
    /// What stopped in t can still be shown: it has a song's name, or its page is the one in front. A video had stopped,
    /// another tab came to the front, and the player showed that tab's title: a mailbox that never made a sound.
    func standsThere(_ t: Tile) -> Bool {
        guard t.media != .audio, !t.isWeb, t.soundOf == nil, let page = t.playedOn, (t.song?.title ?? "").isEmpty
        else { return true }
        return pageName(t) == page
    }
    /// Everything that plays or stopped a moment ago, the newest first.
    var playing: [Track] {
        let now = CACurrentMediaTime()
        var all = Array(appTracks.values)
        for t in tiles.values
        where !t.closing && t.window != nil
            && (t.media == .audio && (t.counts || soundCounts(t)) || playHeld.contains(t.id) && standsThere(t))
        {
            // Chrome's sound mark follows a press 2 to 4 s later
            let asked = playAsk[t.id].flatMap { now - $0.at < 5 ? $0.on : nil }
            let page = t.tabTitle ?? t.window?.title ?? ""
            let said = t.song.flatMap { $0.title.isEmpty ? nil : $0 }
            let title =
                said?.title ?? tileNames[String(t.id)] ?? t.soundOf ?? soundSaid(title: page, tabs: [])
                // the page's own title says more than what plays: not of a window you hid
                ?? (isConcealed(t)
                    ? Copy.Strip.hiddenTitle
                    : BrowserRegistry.shared.cleanTitle(page, bundleID: t.app?.bundleIdentifier))
            let by = said.flatMap { $0.by.isEmpty ? nil : $0.by } ?? t.appName ?? t.profile ?? ""
            all.append(
                Track(
                    title: title, by: by == title ? "" : by, tile: t.id, on: asked ?? (t.media == .audio),
                    at: t.soundAt, video: t.videoAt > 0, deaf: t.deaf))
        }
        return all.filter { $0.on || now - $0.at < 300 }.sorted { ($0.on ? 1 : 0, $0.at) > ($1.on ? 1 : 0, $1.at) }
    }
    /// It plays on from where it stood.
    func resumed(_ k: String, _ stood: Double) {
        if let s = songSpots[k] {
            songSpots[k] = SongSpot(at: s.at + max(stood - s.read, 0), of: s.of, read: CACurrentMediaTime())
        }
    }
    func askPlay(_ t: Track, _ on: Bool, key: Bool) {
        if let w = t.tile.flatMap({ tiles[$0] }), w.isWeb, let ax = w.ax {
            // you asked for it: its mark counts; you stopped it: the mark that stays tells nothing till
            // the song moves on (for a page whose button has other words)
            mediaQueue.async {
                w.songOld = on ? nil : axString(ax, kAXTitleAttribute)
                if !on {
                    w.songNew = false
                    w.songAtSec = -1
                }
            }
        }
        if on, !t.on { resumed(t.tile.map { "\($0)" } ?? t.app, t.at) }
        let now = CACurrentMediaTime()  // the 5 minutes begin at the pause
        if let id = t.tile {
            playAsk[id] = (on, now, key)
            playHeld.insert(id)
            tiles[id]?.soundAt = now
        } else {
            appTracks[t.app]?.on = on
            appTracks[t.app]?.at = now
        }  // a page you paused here stays, to play again
        layoutPlay()
    }
    /// A page that makes its own sound (a game, web audio) is no player to macOS: a pause for it went to the
    /// page that played before, and started that one (a paused YouTube video). Window t began to sound right
    /// after a pause asked for another, and that one still sounds: t gets the key back, and the bar's keys go
    /// off for the other until it is quiet.
    func strayKey(_ t: Tile) {
        guard
            let (id, _) = playAsk.filter({
                $0.key != t.id && !$0.value.on && $0.value.key && CACurrentMediaTime() - $0.value.at < 12
            }).max(by: { $0.value.at < $1.value.at })
        else { return }
        // Chrome's sound mark of a page that did stop is gone by then
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak t] in
            guard let self, let t, self.tiles[t.id] === t, t.media == .audio, let w = self.tiles[id],
                w.media == .audio, !w.deaf, self.playAsk[id]?.key == true
            else { return }
            w.deaf = true
            self.playAsk[id] = nil
            mediaKey(16)
            log("play: the key was not for window \(id), window \(t.id) gets it back")
            self.layoutPlay()
        }
    }
    /// The bar shows what plays now, or goes. Called when something changes and at each look for sound (2 s);
    /// the same track costs a comparison.
    func layoutPlay() {
        for t in tiles.values where t.media == .audio && !t.counts { t.counts = soundCounts(t) }
        for t in tiles.values where t.media == .audio && t.counts && t.playedOn == nil { t.playedOn = pageName(t) }
        if tiles.count != mediaState.lastPrunedTileCount || playHeld.count > tiles.count
            || playAsk.count > tiles.count || sought.count > tiles.count
            || mediaState.artGen.count > tiles.count || mediaState.artRank.count > tiles.count
            || mediaState.lastArtHash.count > tiles.count || mediaState.lastArtFreshGen.count > tiles.count
            || mediaState.onsetGen.count > tiles.count || mediaState.videoCutGen.count > tiles.count
        {
            mediaState.lastPrunedTileCount = tiles.count
            let validIDs = Set(tiles.keys)
            playHeld.formIntersection(validIDs)
            playAsk = playAsk.filter { tiles[$0.key] != nil }
            sought = sought.filter { tiles[$0.key] != nil }
            mediaState.artGen = mediaState.artGen.filter { tiles[$0.key] != nil }
            mediaState.artRank = mediaState.artRank.filter { tiles[$0.key] != nil }
            mediaState.lastArtHash = mediaState.lastArtHash.filter { tiles[$0.key] != nil }
            mediaState.lastArtFreshGen = mediaState.lastArtFreshGen.filter { tiles[$0.key] != nil }
            mediaState.artDirty.formIntersection(validIDs)
            mediaState.onsetGen = mediaState.onsetGen.filter { tiles[$0.key] != nil }
            mediaState.videoCutGen = mediaState.videoCutGen.filter { tiles[$0.key] != nil }
            mediaState.videoCutPending.formIntersection(validIDs)
            mediaState.cache.prune(keeping: validIDs)
            for k in songSpots.keys { if let id = CGWindowID(k), tiles[id] == nil { songSpots[k] = nil } }
        }
        let all = playing
        // under your hand the card keeps its song: paused, it would change places with the next, and a
        // second press stopped that one
        let open = playBar.flatMap { b in b.want == 1 ? all.first { $0.key == b.track.key } : nil }
        if let k = playPicked, !all.contains(where: { $0.key == k }) { playPicked = nil }
        // the one you opened stays the bar's, till it stops and another plays
        let picked = all.first { $0.key == playPicked && ($0.on || !all.contains(where: \.on)) }
        let t = Settings.shared.bool(.playBar) ? open ?? picked ?? trackNow(all, CACurrentMediaTime()) : nil
        defer {
            playBar?.others(all)
            playBar?.hear()
            syncFocusBarPlayState()
            syncKeyClock()
            syncZenStatus()
            layoutCaptureOverlays()
        }
        guard t != playBar?.track || (t == nil) != (playBar == nil) else {
            if let b = playBar, !zenMode, b.isHidden || b.layer?.animation(forKey: "zenCollapse") != nil {
                b.isHidden = false
                b.layer?.removeAnimation(forKey: "zenCollapse")
                b.layer?.transform = CATransform3DIdentity
                layoutShelf()
                fadeBars()
            }
            return
        }
        guard let t else {
            let b = playBar
            playBar = nil
            keyClock?.invalidate()
            keyClock = nil
            log("play: gone")
            if let b {
                b.stop()
                sink(b, Tokens.panelClose)
            }
            if pickBar != nil { layoutPickBar() }
            if zoneActionBarView != nil { layoutZoneActionBar() }
            if workingScopeChipView != nil { layoutWorkingScopeChip() }
            return
        }
        if let b = playBar {
            if !zenMode && (b.isHidden || b.layer?.animation(forKey: "zenCollapse") != nil) {
                b.isHidden = false
                b.layer?.removeAnimation(forKey: "zenCollapse")
                b.layer?.transform = CATransform3DIdentity
                layoutShelf()
                fadeBars()
            }
            return b.show(t)
        }
        let b = PlayBar(t, self)
        playBar = b
        layoutShelf()
        log("play: \(t.tile.map { "window \($0)" } ?? t.app)")
        addSubview(b, positioned: .above, relativeTo: toolbar)
        if zenMode {
            b.alphaValue = 0
            b.isHidden = true
        } else if toolbar?.alphaValue == 1 {
            rise(b)
        } else {
            b.alphaValue = 0
        }
        fadeBars()
        if pickBar != nil { layoutPickBar() }  // its room ends at this one
        if zoneActionBarView != nil { layoutZoneActionBar() }
        if workingScopeChipView != nil { layoutWorkingScopeChip() }
    }

    /// Runs the 2 Hz `lookKeys` timer only while Chukki is visible, out of Focus Mode, and actively playing a window
    /// with a discovered page button; paused tracks rely on CoreAudio `SoundWatch` (< 15 ms) to wake.
    func syncKeyClock() {
        let anyPlaying = tiles.values.contains { $0.media == .audio }
        let hasWatchedKey =
            anyPlaying
            && tiles.values.contains { $0.songKeys[1] != nil && ($0.media == .audio || playHeld.contains($0.id)) }
        if playBar != nil, !isMediaAway, !zenMode, hasWatchedKey {
            if keyClock == nil {
                keyClock = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    self?.lookKeys()
                }
                keyClock?.tolerance = 0.1
            }
        } else {
            keyClock?.invalidate()
            keyClock = nil
        }
    }
    func go(to t: Track) {
        guard let id = t.tile else {
            if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: t.app) {
                NSWorkspace.shared.openApplication(at: u, configuration: .init())
            }
            return
        }
        if let w = tiles[id] {
            log("play: to window \(id)")
            leaveTile()
            jump(to: w)
        }
    }
    /// Whether a key here does something for t alone: a web app has its own buttons (playerIn); for the rest
    /// there is the Mac's media key, which goes to the one that began or stopped last.
    func reaches(_ t: Track) -> Bool {
        reaches(t, in: playing)
    }
    func reaches(_ t: Track, in all: [Track]) -> Bool {
        if t.deaf { return false }
        guard let w = t.tile.flatMap({ tiles[$0] }) else {
            return canSendTilelessMediaKey(trackKey: t.key, playing: all)
        }
        return w.isWeb || w.songKeys[1] != nil || soundsInFront(w)
            || all.max { $0.at < $1.at }?.key == t.key
    }
    /// With two players on, each is independent: stopping Spotify must not start YouTube Music. A player plays
    /// only on its own action.
    func playPause(_ t: Track) {
        let w = t.tile.flatMap { tiles[$0] }
        if w == nil || w?.ax == nil {
            if !canSendTilelessMediaKey(trackKey: t.key, playing: playing) {
                log("play: media key held back for \(t.tile.map { "window \($0)" } ?? t.app), another track plays")
                haptic(.limit)
                return
            }
        }
        let web = w?.isWeb == true
        log("play: \(t.on ? "pause" : "play") asked of \(t.tile.map { "window \($0)" } ?? t.app)")
        let last = playing.max { $0.at < $1.at }?.key == t.key  // before askPlay, which makes it the newest
        askPlay(t, !t.on, key: !web)
        press(t, 1, want: !t.on, last: last)
    }
    // one press after the other
    private static let playerKeys = DispatchQueue(label: "player keys", qos: .userInitiated)
    /// A tileless track (e.g. an app or window AX cannot read) may only emit the system media key when no other
    /// track is currently playing, because macOS routes the media key to whichever player played last.
    func canSendTilelessMediaKey(trackKey: String, playing: [Track]) -> Bool {
        playing.allSatisfy { $0.key == trackKey || !$0.on }
    }
    /// k: 0 the track before, 1 play or pause, 2 the next. want: what 1 is for; a page that is there already
    /// gets no press.
    func press(_ t: Track, _ k: Int, want: Bool? = nil, last: Bool = false) {
        let key = { mediaKey([18, 16, 17][k]) }
        guard let w = t.tile.flatMap({ tiles[$0] }), let ax = w.ax else {
            // No page to press (an app such as Music, or a window AX cannot read): macOS sends the media key to the
            // player that played last, so the key goes only when no other track plays.
            if canSendTilelessMediaKey(trackKey: t.key, playing: playing) {
                key()
            } else {
                log("press: media key held back, another track plays")
            }
            return
        }
        let known = w.songKeys
        let web = w.isWeb
        let pid = w.pid
        let sounds = web || soundsInFront(w)
        // the browser's own mark is on the tab in front, not a guess from the sound alone
        let sure = web || soundSaid(title: w.tabTitle ?? w.window?.title ?? "", tabs: []) != nil
        let part = w.videoPart
        CanvasView.playerKeys.async { [weak self, weak w] in
            var keys = known
            var b = keys[k]
            var done: (done: Bool, ms: Int)?
            if let x = b, !web, want == false {
                stirPage(pageOf(x))
                usleep(25_000)
                if keyPlays(keys[1] ?? x) != true { b = nil }
            }  // a window with tabs: the sound is another tab's
            if let x = b { done = push(x, pageOf(x), want: want) }
            let till = CACurrentMediaTime() + 2.5
            var thin = true
            while done == nil, thin, sounds || b != nil, let page = pageIn(ax) ?? pid.flatMap({ wakePage($0, ax) })
            // not looked for yet, or the page made new ones. A page that shows nothing yet gets 2.5 s:
            // before, its key went grey at once
            {
                stirPage(page)
                usleep(25_000)
                let p = web ? playerIn(ax) : nil
                // a page of posts: the key over this video, or the one Pause there is
                let posts = p != nil && p!.name == nil && want != nil
                keys = posts ? [nil, boxOf(part, ax).flatMap { keyOver($0, page) }, nil] : p?.keys ?? [nil, nil, nil]
                for playing in want == nil
                    ? [true, false]
                    // a player that stands is not the one you pause, unless this tab is sure to sound
                    : posts || !sure && want == false ? want == false ? [true] : [] : [want == false, want == true]
                where keys[1] == nil { keys = keysIn(page, playing: playing) }
                if let x = keys[k] { done = push(x, pageOf(x), want: want) }
                thin = p.map { thinPage($0.name, $0.slider, keys, $0.asked) } == true && CACurrentMediaTime() < till
                if thin, let pid {
                    askOpen(pid)
                    usleep(200_000)
                }
            }
            DispatchQueue.main.async {
                guard let self, let w, self.tiles[w.id] === w else { return }
                if let done {
                    w.songKeys = keys
                    mediaQueue.async {
                        w.songKeysHeard = keys
                        w.songPage = pageOf(keys[1])
                    }
                    self.syncKeyClock()
                    self.playAsk[w.id]?.key = false
                    log(
                        "play: window \(w.id) \(want == nil ? "took the press" : done.done ? want! ? "plays" : "stands" : "did not answer the press"), \(done.ms) ms"
                    )
                    for s in want == nil ? [0.3, 1.2] : [0, 1.2] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in self?.lookMedia() }
                    }  // the next song at once, not at the next look
                    return
                }
                // Any other window that sounds could get it: with ten real sites open, a stop for one stopped
                // another.
                let only = self.canSendMediaKey(for: w, trackKey: t.key, want: want, last: last)
                // A pause goes to the one that plays
                log(
                    "play: window \(w.id) has no button \(k)\(only ? ", the Mac's key goes out" : "")")
                if only {
                    self.playAsk[w.id]?.key = true
                    key()
                } else if k == 1 {
                    w.deaf = true
                    self.playAsk[w.id] = nil
                    self.layoutPlay()
                }  // the Mac's key could be another's
            }
        }
    }
    private static let seeks = DispatchQueue(label: "player seeks", qos: .userInitiated)
    /// The tab in front is the one that sounds: its page is there to be asked, a tab's behind it is not.
    func soundsInFront(_ t: Tile) -> Bool {
        soundSaid(title: t.tabTitle ?? t.window?.title ?? "", tabs: []) != nil
            || t.frontAudio
            || (t.id == nowPlayingTileID && nowPlayingOn
                && titlesMatch(t.tabTitle ?? t.window?.title ?? "", t.song?.title ?? ""))
    }
    /// The song goes to the part f of it.
    func seek(_ t: Track, to f: CGFloat) {
        guard let w = t.tile.flatMap({ tiles[$0] }), let bar = w.songSlider, let s = songSpots[t.key] else { return }
        let ax = w.ax
        let now = CACurrentMediaTime()
        let was = s
        songSpots[t.key] = SongSpot(at: Double(f) * s.of, of: s.of, read: t.on ? now : t.at)
        sought[w.id] = now + 15  // till the player is there
        Tile.lock.lock()
        w.seekNo += 1
        let mine = w.seekNo
        Tile.lock.unlock()
        let still = { () -> Bool in
            Tile.lock.lock()
            defer { Tile.lock.unlock() }
            return w.seekNo == mine && !Tile.quitting
        }  // two at once pulled the slider to two places
        // a page that is painted says at once where it is
        if lids[w.id] != nil { lid(Set(lids.keys).subtracting([w.id])) }
        CanvasView.seeks.async { [weak self, weak w] in
            var ok = moveSlider(bar, to: Double(f), while: still)
            var new: AXUIElement?
            if !ok, still(), let ax, let b = playerIn(ax).slider ?? pageIn(ax).flatMap(lineIn), !CFEqual(b, bar) {
                new = b
                ok = moveSlider(b, to: Double(f), while: still)
            }  // the page made a new slider, with a new song or a new size
            DispatchQueue.main.async {
                guard let self, let w, still() else { return }
                if let new {
                    w.songSlider = new
                    mediaQueue.async { w.songBar = new }
                }
                log(
                    "play: window \(w.id) \(ok ? "is" : "would not go") at \(Int(f * 100))% of the song, from \(Int(was.part(now) * 100))%\(new != nil ? ", with a new slider" : ""), \(Int((CACurrentMediaTime() - now) * 1000)) ms"
                )
                mediaQueue.asyncAfter(deadline: .now() + 2) { [weak w] in
                    if still(), let w, let s = w.songBar.flatMap(sliderSpot) {
                        log(
                            "play: window \(w.id) 2 s later its player says \(Int(s.at)) of \(Int(s.of)) s, asked for \(Int(Double(f) * s.of))"
                        )
                    }
                }
                self.sought[w.id] = CACurrentMediaTime()
                if !ok {
                    haptic(.limit)
                    self.songSpots[t.key] = was
                    mediaQueue.async { w.songAt = -99 }
                }
            }
        }
    }
    /// t's picture in art, its app on it in badge (not when the picture is the app's own icon, which has an
    /// empty edge to cut).
    func cover(_ t: Track, _ art: CALayer, _ badge: CALayer) -> CGImage? {
        let p = playPicture(t)
        art.contents = p.image
        art.contentsRect =
            p.icon ? CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8) : CGRect(x: 0, y: 0, width: 1, height: 1)
        badge.contents = p.icon ? nil : appPicture(t).image
        return p.image
    }
    /// The picture of the app that plays, cached by bundle identifier.
    func appPicture(_ t: Track) -> (image: CGImage?, icon: Bool) {
        let bid = t.tile.flatMap { tiles[$0]?.app?.bundleIdentifier } ?? t.app
        if !bid.isEmpty, let cached = Self.appIconCache[bid] {
            return (cached, true)
        }
        let i =
            t.tile.map { id in tiles[id].flatMap { $0.appIcon ?? $0.app?.icon } }
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: t.app).map {
                NSWorkspace.shared.icon(forFile: $0.path)
            }
        var r = CGRect(x: 0, y: 0, width: 128, height: 128)
        let cg = i?.cgImage(forProposedRect: &r, context: nil, hints: nil)
        if !bid.isEmpty, let cg { Self.appIconCache[bid] = cg }
        return (cg, true)
    }
    /// A web app's or native player's cover (160x160 2x Retina), a video's live frame mapped accurately through
    /// `contentsRect`, else the app's icon. Never serves stale artwork from a previous track or video.
    func playPicture(_ t: Track) -> (image: CGImage?, icon: Bool) {
        if t.tile == nil {
            if let entry = mediaState.appArt[t.app], entry.title == t.title {
                return (entry.image, false)
            }
            return appPicture(t)
        }
        guard let w = t.tile.flatMap({ tiles[$0] }) else { return appPicture(t) }
        if let a = w.art, w.song?.cover != nil || w.id == nowPlayingTileID, w.artOf == w.song?.title {
            return (a, false)
        }
        let v = w.videoPart
        guard w.song?.cover == nil, w.videoAt > 0, w.blackLooks == 0, !v.isNull else {
            return appPicture(t)
        }
        let cacheKey =
            "\(t.title)|\(Int((v.minX * 100).rounded())),\(Int((v.minY * 100).rounded())),\(Int((v.width * 100).rounded())),\(Int((v.height * 100).rounded()))"
        if let cached = w.art, w.artOf == cacheKey {
            return (cached, false)
        }
        let wid = w.id
        guard !isMediaAway, !mediaState.videoCutPending.contains(wid) else {
            return appPicture(t)
        }
        let (latest, contentsRect) = latestSurface(for: w)
        guard let surf = latest as? IOSurface else {
            return appPicture(t)
        }
        let outPx = CGFloat(retinaCoverPixels)
        let cutGen = (mediaState.videoCutGen[wid] ?? 0) &+ 1
        mediaState.videoCutGen[wid] = cutGen
        mediaState.videoCutPending.insert(wid)
        surf.incrementUseCount()
        Backgrounds.queue.async { [weak self, weak w] in
            defer { surf.decrementUseCount() }
            let cut: CGImage? = {
                guard let i = ciPicture(surf),
                    let square = mapVideoPartToContentsRect(v, contentsRect: contentsRect, extent: i.extent)
                else { return nil }
                let xform = videoCoverTransform(for: square, outPx: outPx)
                return Backgrounds.ci.createCGImage(
                    i.cropped(to: square).transformed(by: xform),
                    from: CGRect(x: 0, y: 0, width: outPx, height: outPx))
            }()
            DispatchQueue.main.async {
                guard let self else { return }
                self.mediaState.videoCutPending.remove(wid)
                guard !Tile.quitting, self.mediaState.videoCutGen[wid] == cutGen, let w, self.tiles[wid] === w,
                    let cut, w.song?.cover == nil
                else { return }
                w.art = cut
                w.artOf = cacheKey
                self.playBar?.newPicture(of: wid)
            }
        }
        return appPicture(t)
    }
}

/// Translates `square` to the origin before scaling to `outPx x outPx` so CoreImage places the cropped region at `(0, 0)`.
func videoCoverTransform(for square: CGRect, outPx: CGFloat) -> CGAffineTransform {
    let scale = outPx / max(square.width, 1)
    return CGAffineTransform(translationX: -square.minX, y: -square.minY)
        .concatenating(CGAffineTransform(scaleX: scale, y: scale))
}

/// Maps a window-normalized `videoPart` (0...1, y down) through `CALayer.contentsRect` (0...1, y up) into CoreImage
/// `extent` coordinates (y up), returning an unclipped centered square crop even when a status bubble or menu crops
/// `contentsRect`.
func mapVideoPartToContentsRect(_ videoPart: CGRect, contentsRect: CGRect, extent: CGRect) -> CGRect? {
    guard !videoPart.isNull, videoPart.width > 0.02, videoPart.height > 0.02,
        extent.width >= 16, extent.height >= 16
    else { return nil }
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    let cr = {
        let hit = contentsRect.intersection(unit)
        return hit.isNull || hit.width < 0.05 || hit.height < 0.05 ? unit : hit
    }()
    let winRect = CGRect(
        x: extent.minX + cr.minX * extent.width,
        y: extent.minY + cr.minY * extent.height,
        width: cr.width * extent.width,
        height: cr.height * extent.height
    ).intersection(extent)
    guard winRect.width >= 16, winRect.height >= 16 else { return nil }
    let mapped = CGRect(
        x: winRect.minX + videoPart.minX * winRect.width,
        y: winRect.minY + (1 - videoPart.maxY) * winRect.height,
        width: videoPart.width * winRect.width,
        height: videoPart.height * winRect.height
    ).intersection(winRect)
    guard !mapped.isNull, mapped.width >= 8, mapped.height >= 8 else { return nil }
    let side = min(mapped.width, mapped.height, winRect.width, winRect.height)
    let cx = min(max(winRect.minX, mapped.midX - side / 2), winRect.maxX - side)
    let cy = min(max(winRect.minY, mapped.midY - side / 2), winRect.maxY - side)
    return CGRect(x: cx, y: cy, width: side, height: side)
}

/// A key of the card or of a row in it.
private func playKey(_ ink: NSColor, _ size: CGFloat, _ act: @escaping () -> Void) -> Press {
    let b = Press(title: "", act)
    b.isBordered = false
    b.imagePosition = .imageOnly
    b.press = true
    b.wantsLayer = true
    b.hoverInk = ink
    b.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
    b.symbolConfiguration = .init(pointSize: size, weight: .semibold)
    return b
}
/// What a window's layer shows: a live window's picture, or the still one of a window that waits.
func ciPicture(_ at: Any) -> CIImage? {
    if let s = at as? IOSurface { return CIImage(ioSurface: s as IOSurfaceRef) }
    return asCGImage(at).map { CIImage(cgImage: $0) }
}
/// A frame of a critically damped spring (Tokens.panelOpen) from where x is, with the speed it has. done: how near
/// is there.
func springStep(_ x: inout CGFloat, _ speed: inout CGFloat, to want: CGFloat, _ dt: CGFloat, done: CGFloat = 0.002) {
    let w = 2 * .pi / CGFloat(Tokens.panelOpen.response)
    let d = x - want
    let b = speed + w * d
    let e = exp(-w * dt)
    x = want + (d + b * dt) * e
    speed = (b - w * (d + b * dt)) * e
    if abs(x - want) < done, abs(speed) < done * 50 {
        x = want
        speed = 0
    }
}

extension CanvasView {
    /// The window the view lies on, near full or in focus, also while the pointer is out at the bars.
    var centred: Tile? {
        focus.flatMap { t in t.window != nil && !t.closing && (fly?.to ?? cam).near(tileView(t)) ? t : nil }
    }
    /// Collision-aware compact PlayBar: collapses to the compact 72-88 pt pill when centred on a window,
    /// when a bottom selection/zone bar is shown, or when ANY visible overview tile intersects the bottom-right
    /// expanded PlayBar footprint (zero tile overlap!).
    var playSmall: Bool {
        guard centred == nil, chosen.isEmpty, selectedZoneID == nil, workingScopeChipView == nil else { return true }
        let c = fly?.to ?? cam
        let right = bounds.maxX - Shelf.edge - rightDockClearance()
        let expandedW: CGFloat = 266
        let footprint = CGRect(x: right - expandedW, y: Shelf.edge, width: expandedW, height: Shelf.rest)
        return tiles.values.contains { t in
            guard !t.closing, !t.layer.isHidden, t.layer.opacity > 0.05, !isHiddenCard(t) else { return false }
            return c.toView(t.layer.frame).intersects(footprint)
        }
    }
    /// Any page can lie under a bar, a white one under white ink too: there it stands on its own colour, as the
    /// title does over a page in focus.
    func backBar(_ v: NSView, over: Bool) {
        guard !solidMaterials else { return }
        var c = (v as? PlayBar)?.subviews.first ?? (v as? ZenPillView)?.subviews.first ?? v
        if #available(macOS 26.0, *), let g = c as? NSGlassEffectView {
            c = g.contentView ?? c
        } else {
            c = c.subviews.first ?? c
        }
        let to = over ? Tokens.solid(light: Settings.shared.theme.light).withAlphaComponent(0.72).cgColor : nil
        if c.layer?.backgroundColor != to { c.layer?.backgroundColor = to }
    }
}
