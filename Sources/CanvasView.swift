// CanvasView: the canvas view itself, its stored state, init and layers.
import AppKit
import CoreMedia

final class CanvasView: NSView, NSTextFieldDelegate {
    /// Every workbench window, in points: the whole screen, less the strip above the tile. The tile you work in
    /// fills the screen at 100% zoom with sharp text. Read once at launch from the screen the app starts on
    /// (below its camera notch). Limit: off full screen, or on a screen of another size, a tile is larger than
    /// the view and text is resampled under 100%. The root fix (size places and staged windows again at rest
    /// after a resize) is over 40 lines in CanvasView+Stage.swift and is not done, because full screen is the
    /// default.
    static let header: CGFloat = 28
    /// The whole screen, so the tile uses the maximum space: no canvas shows around it and no title above it.
    /// FocusMode.swift has the ways out. Updates cleanly when docking/moving between displays (`adaptToCurrentDisplay`).
    private static let tileSizeLock = NSLock()
    private static var _tileSize: CGSize = {
        guard let s = canvasScreen() else { return CGSize(width: 1440, height: 900) }
        return CGSize(width: s.frame.width, height: s.frame.height - s.safeAreaInsets.top)
    }()
    static var tileSize: CGSize {
        tileSizeLock.lock()
        defer { tileSizeLock.unlock() }
        return _tileSize
    }
    static func setTileSize(_ size: CGSize) {
        let clamped = CGSize(width: max(600, size.width.rounded()), height: max(400, size.height.rounded()))
        tileSizeLock.lock()
        _tileSize = clamped
        tileSizeLock.unlock()
    }
    /// The size a window has on the canvas: at 100% with its title above it and `margin` of canvas around, near
    /// full screen. Focus (FocusMode.swift) gives it the whole of tileSize.
    static let margin: CGFloat = 12, titleAir: CGFloat = 4
    static var workSize: CGSize {
        let ts = tileSize
        return CGSize(width: ts.width - 2 * margin, height: ts.height - header - titleAir - margin)
    }
    let world = CALayer(), timeClock = Clock()  // Clock.swift
    var tiles: [CGWindowID: Tile] = [:] { didSet { invalidateTileCaches() } }
    // O(1) caches invalidated automatically on tiles/piles/z-order/places mutations so 100-500 windows stay 120fps.
    var orderedCache: [Tile]?
    var zOrderCache: [Tile]?
    var tilePidsCache: Set<pid_t>?
    var stagedSlotCounts: [Int: Int]?
    var pileLookup: [CGWindowID: (pile: Int, depth: Int)] = [:]
    var streamsCheckDue = true
    var hasDirtyStrips = false

    func invalidateTileCaches() {
        orderedCache = nil
        zOrderCache = nil
        tilePidsCache = nil
        stagedSlotCounts = nil
        streamsCheckDue = true
    }
    func invalidateZOrder() { zOrderCache = nil }
    func invalidateSlotCache() { stagedSlotCounts = nil }
    func rebuildPileLookup() {
        var map: [CGWindowID: (pile: Int, depth: Int)] = Dictionary(minimumCapacity: piles.count * 3)
        for (pi, p) in piles.enumerated() {
            for (d, id) in p.enumerated() { map[id] = (pi, d) }
        }
        pileLookup = map
    }
    var cam = Camera()
    // the view you went into a window from: all windows goes back to it (glide, allWindows). nil: the view is
    // no window's now
    var lookout: Camera?
    /// Mutually exclusive pointer-press state (replaces overlapping onBar/onMap/pressOver/openerDown/markDown/dragTile/onHeader).
    var pressMode: PressMode<Tile> = .idle
    var dragged = false, downAt = CGPoint.zero, lastDrag = CGPoint.zero, lastPull = CGPoint.zero
    var dragTile: Tile? {
        get { pressMode.tile }
        set {
            if let t = newValue {
                pressMode = .tile(t, header: onHeader)
            } else if case .tile = pressMode {
                pressMode = .idle
            }
        }
    }
    var onHeader: Bool {
        get { pressMode.onHeader }
        set { if case .tile(let t, _) = pressMode { pressMode = .tile(t, header: newValue) } }
    }
    // True when mouseDown began on PlayBar/mini/toolbar so shrinking bars never fire clickOutside.
    var barPressed = false
    weak var lastActiveInside: Tile?
    weak var lastActiveHovered: Tile?
    var focusBarTileID: CGWindowID = 0
    weak var focusBarShotBtn: Press?
    weak var focusBarRecBtn: Press?
    weak var focusBarPlayBtn: Press?
    weak var recBadgeHoveredTile: Tile?
    weak var recBadgePressedTile: Tile?
    var headGenState: UInt64 = 0
    var mapFadeGenState: UInt64 = 0
    var slideGen: [ObjectIdentifier: UInt64] = [:]
    var lastZoomHidToolbar = false
    var mapHiddenForEmpty = false
    private var ownedTimers: [Timer] = []
    private var reportTimer: Timer?
    private var mediaTimer: Timer?
    private var winTimer: Timer?
    private var suspendedAway = false
    private var lastBackingScale: CGFloat = 0
    private var lastLinkHz: Float = 0
    private var ownedMonitors: [Any] = []
    private var ownedNCObservers: [NSObjectProtocol] = []
    private var ownedWSObservers: [NSObjectProtocol] = []
    private var ownedDistObservers: [NSObjectProtocol] = []
    private var frameTimerMade = false
    private var lastStrangerCheck = 0.0
    private var lastStrangerResult = false
    private var strangerChecking = false
    // Feature state structs own related fields together; forwarding properties keep extension sites concise.
    struct ZenState {
        var pill: ZenPillView?
        var active = false
        var gen = 0
    }
    struct SplitState {
        var pair: SplitPair?
        var seam: SplitSeamView?
        // Reused across split open/close so split enter avoids rebuilding 5 buttons, SF Symbols, and tracking areas.
        var cachedSeam: SplitSeamView?
        // the view you came from; the split's middle and its scale on the canvas; the newest way in
        var from = Camera(), mid = CGPoint.zero, zoom: CGFloat = 1, gen = 0
        var glide: SplitGlide?
        var draggingSeam = false, stale = false  // stale: laid out anew once your hand lets go
        var spot: CGFloat?  // the ratio the seam in your hand is drawn to now
        var lead = SeamLead(), join: SeamJoin?
        mutating func dropJoin() {
            join?.drop()
            join = nil
        }
    }
    // the window you drag by its browser's header (followFrame), and where you pressed it (grabHeader)
    var pulled = CGWindowID(0), grab: (id: CGWindowID, at: CGPoint)?
    struct EnergyState {
        var tracker = EnergyTracker()
        var logAt = 0.0
        var offSpaceReport = 0
        var deepSleepGen = -1
        var deepSleepDone = false
        var lastSteadyLightBattery: Bool?
    }
    struct SnapState {
        var order: [CGWindowID] = []
    }
    struct BackdropState {
        var nearShaded: (id: CGWindowID, mode: String)?
        var shadeGen = 0
    }
    struct LivePinState {
        var ids: [CGWindowID] = []
    }
    struct AppCardState {
        var forced: AppState?
        var shown: AppState = .ok
        var card = "ok false false"
        var view: NSView?
        var stageFailed = false
        var chromeLate = false
    }
    var mediaState = MediaState()
    var zenState = ZenState()
    var splitState = SplitState()
    var energyState = EnergyState()
    var snapState = SnapState()
    var backdropState = BackdropState()
    var livePinState = LivePinState()
    var appCardState = AppCardState()

    // LRU of tiles holding cached focus/canvas snapshots (capped at 4 to bound RAM).
    var snapOrder: [CGWindowID] {
        get { snapState.order }
        set { snapState.order = newValue }
    }
    // Active Near-Full soft blurred backdrop owner and mode (nil when not shown or no neighbor intersects bounds).
    var nearShaded: (id: CGWindowID, mode: String)? {
        get { backdropState.nearShaded }
        set { backdropState.nearShaded = newValue }
    }
    // Bottom-left vertical-tabs overshoot grace so bumping Chrome's `+` never flashes Chukki's toolbar over it.
    var toolbarDelay: DispatchWorkItem?, toolbarDeferred = false
    var toolbarDeferAnchorX: CGFloat = 0
    var ticks = 0, worstTick = 0.0, worstNow = 0.0, lastTick = 0.0, cursorSeen = Int32(0), cursorLost = false,
        cursorReading = false, cursorHasArtwork = false, lastCursorTransparent = false
    // per second: ms from the stage frame (its displayTime) to the screen frame that shows it
    var lagSum = 0.0, lagN = 0, lagMax = 0.0
    var fpsBox: NSView?, fpsText: [NSTextField] = [], fpsLows: [Int] = []  // Meter.swift
    // per second: frames of your screen while the paced tile was at the stage's rate, and those with no new
    // picture
    var pacedTicks = 0, pacedRepeats = 0
    var lastMove = 0.0
    /// settled: the pass at rest (updateLOD) is done. Each `settled = false` starts the 0.1 s looks that run
    /// it, and they end with it: 0 wake-ups a second at rest, 10 before.
    var settled = false { didSet { if !settled { armRest() } } }
    private var restTimer: Timer?
    private func armRest() {
        guard restTimer == nil else { return }
        restTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            self?.updateLOD()
            self?.deferUnstagedLaunchStreams()
            self?.drainLandingCallbacks()
            if self?.settled != false {
                t.invalidate()
                self?.restTimer = nil
            }
        }
        // A timer may fire late, so the system can wake the CPU once for several of them
        restTimer!.tolerance = 0.02
    }
    var denied = false, deniedAt = 0.0, refreshing = false, refreshN = 0, seeded = false,
        // Main: per-browser cached profiles from AX menus (bundleID -> profile names)
        browserProfiles: [String: [String]] = [:], browserProfilesAt = 0.0,
        wakePending = false,
        // On-screen windows front to back, from refresh off the main thread.
        zOrder: [CGWindowID] = []
    var sweptAt: Double {
        get { mediaState.sweptAt }
        set { mediaState.sweptAt = newValue }
    }
    var soundOnAt: Double {
        get { mediaState.soundOnAt }
        set { mediaState.soundOnAt = newValue }
    }
    /// mediaQueue-only timestamp so background audio probes never race `mediaState` on main.
    var soundFrom: Double? = nil
    var songSpots: [String: SongSpot] {  // Window or app: where its song is
        get { mediaState.songSpots }
        set { mediaState.songSpots = newValue }
    }
    var mediaAgain: Bool {
        get { mediaState.again }
        set { mediaState.again = newValue }
    }
    var mediaBusy: Bool {
        get { mediaState.busy }
        set { mediaState.busy = newValue }
    }
    var mediaKnown: Bool {
        get { mediaState.known }
        set { mediaState.known = newValue }
    }
    var mediaAt: Double {
        get { mediaState.at }
        set { mediaState.at = newValue }
    }
    var mediaOn: Bool {
        get { mediaState.on }
        set { mediaState.on = newValue }
    }
    var pendingSpot: CGPoint?, pendingProfile: String?, pendingIncognito = false, pendingProfiles = 0,
        // the window you just asked for; Chrome's profile count then; the process it must come from
        pendingPid: pid_t = 0
    /// Until then the window list is asked every 0.3 s (a window is on its way, or goes). The timer lives only
    /// that long.
    var pollFast = 0.0 {
        didSet {
            if fastTimer == nil, pollFast > CACurrentMediaTime() {
                fastTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] t in
                    if let s = self, CACurrentMediaTime() < s.pollFast {
                        s.refresh()
                    } else {
                        t.invalidate()
                        self?.fastTimer = nil
                    }
                }
                fastTimer!.tolerance = 0.06
            }
        }
    }
    private var fastTimer: Timer?
    /// Something happened that can change the list of windows: an Accessibility notice, an app that came, went
    /// or came to the front, or another window with the keyboard. The 2 s look asks Chrome about every window
    /// only then, and every 10 s for what no notice tells (lookWindows). Before, 100 windows meant 100
    /// questions to Chrome every 2 s, also in the middle of a scroll.
    var lookDue = true, lookedAt = 0.0
    func lookWindows() {
        guard
            window?.occlusionState.contains(.visible) != true
                || (fly == nil && steering == nil && drag == nil && resizing == nil)
        else { return }  // the next look, at most 2 s on: the list costs late frames. Out of sight no flight lands
        resumeTile()  // the screenshot case: no app comes to the front when it ends
        // behind a closed lid the hidden display lies elsewhere, so no window is at its place
        if stageIDs.contains(CGMainDisplayID()) { return }
        // another app is active on the stage: it can open a window there with no notice.
        // Ask off the main thread at most every 5 s so WindowServer IPC (up to 6 ms) never blocks the main thread.
        let now = CACurrentMediaTime()
        let stranger: Bool
        if !NSApp.isActive && !familyFront {
            if now - lastStrangerCheck > 5, !strangerChecking {
                lastStrangerCheck = now
                strangerChecking = true
                let ids = stageIDs
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let onStage = barOn(ids) == "stage"
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.strangerChecking = false
                        self.lastStrangerResult = onStage
                        if onStage, !self.outOfSight, !Tile.quitting { self.refresh() }
                    }
                }
            }
            stranger = lastStrangerResult
        } else {
            lastStrangerResult = false
            stranger = false
        }
        let staleWait = window?.isOnActiveSpace == false ? 30.0 : 9.5
        if lookDue || stranger || !seeded || hasDueWatchMissed(at: now) || CACurrentMediaTime() - lookedAt > staleWait
            || tiles.values.contains(where: { !$0.staged })
        {
            refresh()
        }
    }
    // pendingTaken: the one window this ask moved (chromeMadeWindow)
    var menuSpot = CGPoint.zero, lastMaxID = CGWindowID(0), pendingAfter = CGWindowID(0), pendingTaken: CGWindowID?
    // windows of the last run that may still come back (showSaved): alive for places, names, colours and piles
    // until seen, or 60 s
    var launchIDs: Set<String> = []
    // closed ones you had hidden, and the browser's next start after that (Conceal.swift)
    var hiddenGone: [(title: String, app: String?, pid: pid_t?, next: pid_t?)] = []
    // closed windows: a reopened one returns to its spot, size, zoom, name, and colour (bounded 50-entry ring)
    var graveyard:
        [(
            title: String, bundleID: String?, centre: CGPoint, zoom: CGFloat, size: CGSize,
            customName: String?, colour: String?
        )] = []
    // The stage: a display you cannot see. The real Chrome windows live there, each at its own place, never
    // covered, so they keep painting.
    var windClock: Timer?  // the hidden displays end behind a quit (Quit.swift)
    var systemAsleep = false
    var sessionInactive = false
    var wokeAt = -99.0
    var lastRestreamStageAt = -99.0
    var restreamStageStartedAt = -99.0
    var restreamCoalesceWork: DispatchWorkItem?
    var stageMakePending = false
    var stageMoveDeferred = false
    var stageLayoutNeeded = false, stageHomeDue = false
    var deferredSetLive = false
    var adaptRetryScheduled = false
    var fitSizesPending = false
    var savePlacesPending = false
    var screenSettleNeeded = false
    // the screen the canvas was on when the screens last settled (noteScreen); a start goes to canvasScreen
    private var onScreen = canvasScreen()?.uuid
    private var screenSettleWork: DispatchWorkItem?
    var hasPendingScreenSettle: Bool { screenSettleWork != nil }
    #if HOOKS
        func testClearPendingScreenSettle() {
            screenSettleWork?.cancel()
            screenSettleWork = nil
        }
    #endif
    private var themeDeferredUntilWindow = false
    var growing = false  // setLive waits for its moment
    var liveAsk = 0  // raised by setLiveNow: a wait from before is dropped
    // Lid.swift. lidAway: no hidden display, the lid falls or is shut; fellAt: when it last fell
    // lidPage, lidFront: as it fell, a page was in full screen, the canvas was in front; tucked: the browsers it hides;
    // picturesKept: the tiles hold their pictures for it, not for a page's full screen; lidRests: shut, and you work on
    // another screen (lidRest); lidStaySaid: when the log last said that the display stays
    var lidWatch: LidWatch?, lidWatchStarting = false, lidWatchReady = false, pendingMakeStageRetry: Bool? = nil,
        stageMotionDeferStart: Double = 0,
        lidAway = false, fellAt = -99.0, lidPage = false,
        lidFront = false, picturesKept = false,
        wasFrontBeforeLock = false, lockedAt = 0.0, unlockAt = 0.0, lastNonLoginFrontWasOurs = false,
        tuckedOnce = false, untuckGen = 0, lidRests = false, lidStaySaid = -99.0,
        tucked: Set<pid_t> = [],
        lidPageWas: (id: CGWindowID, size: CGSize)?,
        lidBackGen = 0,
        lockStageAway = false,
        lidSawClosed = false,
        lidOpenedAt = -99.0,
        lockStageWork: DispatchWorkItem?
    var axFullScreenCache: [CGWindowID: Bool] = [:]
    // Transient AX timeouts expire after 5 s and require 3 consecutive failures before suppressing retries.
    var unreachableStrays: [StrayWindowKey: (failures: Int, until: Double)] = [:]
    var externalFullScreenMenuReveal: CGFloat = 0
    var externalFullScreenMenuProbeAt = 0.0
    var externalFullScreenMenuProbing = false
    var hasPendingLockStageTeardown: Bool { lockStageWork != nil }
    // the hidden display's parts, one for each live window (stageCut); which corner and number the newest one has; when
    // the last page left its full screen
    var stageParts = 1 { didSet { if stageParts != oldValue { invalidateStageCuts() } } }
    var stageTurn = true, pageOutAt = -99.0
    var stageNarrow = false  // a page's full screen made the hidden display one window wide (narrowStage)
    var stageAt = -99.0  // when this app last changed a hidden display; a quit waits for it
    var dying: [CGVirtualDisplay] = []  // hidden displays on their way out (dropStage)
    // stages: one, or none. floors: each covers its display's desktop (layoutStage)
    // Always-Live pinned window IDs (FIFO order). Always capped at max(0, liveWanted - 1) so the last live slot
    // can never be exhausted.
    var pinnedLive: [CGWindowID] {
        get { livePinState.ids }
        set { livePinState.ids = newValue }
    }
    var stages: [CGVirtualDisplay] = [] {
        didSet {
            watchLid()
            DispatchQueue.main.async { [weak self] in self?.layGlass() }  // a falling lid does not wait for it
        }
    }
    var stageBounds = Area() { didSet { invalidateStageCuts() } }
    var floors: [NSWindow] = []
    var stageCutsCache: (room: CGFloat, cuts: [CGRect])?
    func invalidateStageCuts() { stageCutsCache = nil }
    var landingCallbacks: [() -> Void] = []
    var places: [CGRect] = [] { didSet { invalidateSlotCache() } }
    var stageIDs: [CGDirectDisplayID] { stages.map(\.displayID) }
    /// Every hidden display that is on, those on their way out too: none of them is a screen of yours.
    var hiddenIDs: [CGDirectDisplayID] { stageIDs + dying.map(\.displayID) }
    var lids: [CGWindowID: NSWindow] = [:], lidPool: [NSWindow] = [], lidTrim = false,
        // CanvasView+LOD.swift, lid: this app's covers over Chrome windows nobody sees
        pressure: DispatchSourceMemoryPressure?
    // a picture grown past its window to show Chrome's menus (show, CanvasView+Tiles.swift); over every tile
    let spill = CALayer()
    var spillOf: Tile?
    // the look for Chrome's menus (lookMenus): one at a time, its timer only while the pointer is in a tile;
    // lookSoon: fast until then; lookAgain: a look was asked during one
    var reachAt = 0.0, wideTill = 0.0, looking = false, lookAgain = false, lookSoon = 0.0, lookTimer: Timer?
    // apply(): the zoom the strips were last laid out at, and whether a label still waits for its redraw
    var stripScale: CGFloat = 0
    var exiting = false  // endInside is clearing inside (its row is written)
    var inGoIn = false  // goIn coalesces quitHeld + fadeBars once across hold and focus updates
    var lastBatteryOn: Bool?  // cached onBattery() from rest LOD pass (zero IOKit IPC per input event)
    var batteryReadingDue = 0.0
    var batteryReadingScheduled = false
    var pipDragChecking = false
    var pipDragGen: UInt64 = 0
    #if HOOKS
        var testOnBatteryOverride: Bool?
    #endif
    // The window that is still yours while the pointer is on the canvas (hold.away): set by every way out you
    // did not ask for (goOut, another app), cleared by a click outside it, the overview or a jump. A move or a
    // scroll over it goes back in (backIn). hold.spot: a moment out you did not ask for (leaveForAWhile).
    var away: Tile? { hold.away }
    #if HOOKS
        // tests: window numbers above this were made by do=open (CanvasView+Camera.swift)
        var hookAfter = CGWindowID.max
    #endif
    // when you were taken out of a window with your button down: another app came to the front, or the Space
    // changed, either can be first (dropped)
    var dragLeft = 0.0
    func noteDrag() { if NSEvent.pressedMouseButtons & 1 == 1 { dragLeft = CACurrentMediaTime() } }
    // the window that just opened and got the keyboard: a Space change in the 3 s after it brings the canvas
    // back at once
    var freshAt: (id: CGWindowID, at: Double)?
    var focus: Tile? {
        didSet {
            if oldValue !== focus {
                if let f = focus, lids[f.id] != nil { lid(Set(lids.keys).subtracting([f.id])) }
                focusChanged(oldValue)
                quitHeld()
                lookDue = true
            }
        }
    }  // has the keyboard. Its picture is the part of the stage under its window. The ring follows (TileChrome.swift).
    /// Whose the pointer is (Hold, Geometry.swift). Written only as `hold = holdStep(hold, event)`: goIn,
    /// endInside, leaveTile, leaveForAWhile, resumeTile, pointer, overview, refresh.
    var hold = Hold<Tile>.free {
        // the pointer is in a tile: the coach line goes, and the toolbar and map where the tile covers them
        // (fadeBars): fade only
        didSet {
            let old = oldValue.inside
            if old != nil, inside == nil {
                dropping = false
                keysWas = false
                capWas = false
                capSeenIDs.removeAll(keepingCapacity: true)
                capBaselinePending = false
                edgeDwellStart = 0
                panels = []
            }
            // every way out goes through endInside
            if inside == nil, let o = old, !exiting { log("out: window \(o.id) why=unknown") }
            if (inside == nil) != (old == nil) {
                if let coach {
                    NSAnimationContext.runAnimationGroup {
                        $0.duration = Tokens.hoverOut
                        $0.timingFunction = easeOut
                        coach.animator().alphaValue = inside == nil ? 1 : 0
                    }
                }
                lookTimer?.invalidate()
                lookTimer = (inside != nil || !outOfSight) ? startLooks() : nil
                syncCanvasTouchActive()
                if !inGoIn { quitHeld() }
            }
            // The tile with the keyboard captures every picture only while the pointer is in it
            // (updateLOD): a pass at rest. `wake`: only tick hides the drawn pointer, and a sleeping
            // link left a frozen arrow on the tile after a 3-finger swipe, a launcher key or a
            // screenshot.
            if old !== inside {
                topProbeAt = 0
                topProbePoint = .zero
                if inside != nil {
                    clearForeignOverlayGrace()
                    cancelToolbarDefer()
                } else if let o = old, let bar = toolbar {
                    let isTop = Settings.shared.string(.toolbarPlace) != "Left"
                    let pt = viewPoint(seenAt)
                    if Self.shouldDeferToolbarOnTileExit(
                        isTopBar: isTop, tileViewRect: (fly?.to ?? cam).toView(o.layer.frame),
                        barFrame: bar.frame, exitPoint: pt)
                    {
                        deferToolbarReveal(anchorX: pt.x)
                    }
                }
                barsNear = inside != nil && (old == nil || barsNear) && nearBars(viewPoint(seenAt))
                settled = false
                wake()
                if !inGoIn { fadeBars() }
                if inside != nil, headUp { linger() }
            }  // on a change only: each move on the canvas sets nil again
            if inside != nil { canvasScroll = false }  // a scroll from here on began in the tile (scrollWheel)
            if let o = old, o !== inside, !systemSheetOver.contains(o.id), shotPreservingWideTileID != o.id {
                if o.reach != nil { setReach(o, nil) }
                setWide(o, false)
                wideTill = 0
            }
            if old !== inside {
                popups = []  // the 0.2 s look's list is of the tile you were in
                if let a = aside, let o = old, !systemSheetOver.contains(o.id), shotPreservingWideTileID != o.id,
                    asideTileID == nil || asideTileID == o.id
                {
                    (menuOverflow, aside, asideTileID) = (.zero, nil, nil)
                    if (fly?.to ?? cam).near(a) { glide(to: tileView(o)) }
                }
            }
        }
    }
    var inside: Tile? { hold.inside }
    var frameDue = false  // a frame waits for its 4 ms (tick)
    weak var bare: Tile?  // the window the view is in at about 100%: no ring and no edge (layoutRing)
    lazy var frameTimer: DispatchSourceTimer = {  // each frame's work, 4 ms after the display link (tick)
        frameTimerMade = true
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        t.setEventHandler { [weak self] in
            guard let s = self, s.frameDue, let l = s.link else { return }
            s.frameDue = false
            s.frame(l)
        }
        t.activate()
        return t
    }()
    // the pointer in a window: frames it stood still, when it went in, where it was drawn; where followHand
    // last saw it
    var handStill = 0, inAt = 0.0, handAt = CGPoint.zero, handWas = CGPoint.zero
    // The map: every window as a small block, and a ring for what your screen shows. Click a block: the view
    // flies to that window. Click or drag elsewhere: the view goes there.
    var soundWatch: SoundWatch?  // Song.swift
    var keyClock: Timer?  // lookKeys, while the playing bar is there
    var toolbar: NSView?, playBar: PlayBar?,
        appTracks: [String: Track] = [:],
        playAsk: [CGWindowID: (on: Bool, at: Double, key: Bool)] = [:], playHeld = Set<CGWindowID>(),
        // PlayBar.swift. playAsk: what you asked of a page; key: with the Mac's media key. playHeld: pages
        // you paused. sought: when you moved its song, and an answer read before that is old
        playPicked: String?, sought: [CGWindowID: Double] = [:],
        nowPlayingTileID: CGWindowID? = nil, nowPlayingOn = false
    var zenPillView: ZenPillView? {
        get { zenState.pill }
        set { zenState.pill = newValue }
    }
    var zenActive: Bool {
        get { zenState.active }
        set { zenState.active = newValue }
    }
    // the window whose video you saw last, when its sound ended: Play or Pause Video plays it again
    // (MiniPlayer.swift)
    var videoHeld: CGWindowID?
    var map: NSView?, mapBox = NSView(), mapFit: Press!, mapBlocks: [CGWindowID: CALayer] = [:]
    let mapRing = CALayer(), mapTitle = CATextLayer(), mapZoom = CATextLayer()
    // how far the map is open (0 the pill, 1 all of it), its speed, where it goes; mapDue: what the pointer
    // asked for last.
    var mapPart: CGFloat = 0, mapSpeed: CGFloat = 0, mapWant: CGFloat = 0, mapDue = false
    #if HOOKS
        var mapOff: CGFloat = 0  // tests only, the most a part was behind the glass
    #endif
    weak var mapTile: Tile?  // the window whose block the pointer is on
    // onBar / onMap / pressOver: views into the mutually-exclusive pressMode state machine
    var mapK: CGFloat = 1, mapO = CGPoint.zero
    var onBar: Bool {
        get { pressMode.isBar }
        set { if newValue { pressMode = .bar } else if pressMode.isBar { pressMode = .idle } }
    }
    var onMap: Bool {
        get { pressMode.isMapOrBar }
        set {
            if newValue {
                if !pressMode.isBar { pressMode = .map }
            } else if pressMode.isMapOrBar {
                pressMode = .idle
            }
        }
    }
    var pressOver: Bool {
        get { pressMode.isAborted }
        set { if newValue { pressMode = .aborted } else if pressMode.isAborted { pressMode = .idle } }
    }
    var realClicks = 0
    var barsNear = false, headUp = false, barsAt = 0.0, dwellAt = 0.0, dwellAnchorX: CGFloat = 0,
        // your press in a window, and where the window was then
        pageDown: (at: CGPoint, frame: CGRect)?,
        pageDownDragCount: Int?,
        // your press inside a floating PiP window, and its parked stage frame
        pipDragDown: (at: CGPoint, frame: CGRect)?,
        pipDragCheckAt = 0.0,
        // FocusMode.swift. focusBar: also while it goes back into the edge
        edgePast: CGFloat = 0, edgeWaits = false, focusBar: NSView?,
        focusGrabber: FocusGrabberView?, focusGrabberSettleWork: DispatchWorkItem?,
        focusGrabberGen = 0
    // CanvasView+Input.swift: where another app's drag rests; it is in a window
    var dropAt: (tileID: CGWindowID, enteredAt: Double, stillAt: CGPoint, stillSince: Double)?, dropping = false
    // CanvasView+Pointer.swift: other apps' panels over the canvas, and those on the hidden display last moved
    var panels: [CGRect] = [], strayAt: [CGWindowID: Double] = [:]
    // Generic WindowServer hit-test probe + foreign-overlay exit hysteresis (CanvasView+Pointer.swift).
    var topProbeAt = 0.0
    var topProbePoint = CGPoint.zero
    var foreignOverlayHitAt = 0.0
    var foreignOverlayHitPoint = CGPoint.zero
    var foreignOverlayGraceWork: DispatchWorkItem?
    // the window that fills the screen and the size it had; the one that did when you went to the overview
    var full: (id: CGWindowID, was: CGSize)?, fullBefore: CGWindowID?
    /// What moves the view: nothing, your hand, or a flight. One value, so a flight and a hand cannot both move it.
    // afterFlight: focusOn's raise and activation of the window's app, sent when the flight lands or a hand
    // takes the view over (tick)
    var motion = Motion.rest {
        didSet {
            let wasMoving: Bool = if case .rest = oldValue { false } else { true }
            let nowMoving: Bool = if case .rest = motion { false } else { true }
            if wasMoving != nowMoving {
                playBar?.eq.syncMotionPause()
                filterLensBar?.setGlassActiveState(!nowMoving)
            }
            if case .flying = motion, afterFlightPending {
                afterFlightPending = false
                afterFlightGen &+= 1
            }
        }
    }
    var afterFlight: (() -> Void)? {
        didSet {
            afterFlightPending = false
            afterFlightGen &+= 1
        }
    }
    var afterFlightPending = false
    var afterFlightGen: UInt64 = 0
    var fly: Fly? {
        get {
            if case .flying(let f) = motion { return f }
            return nil
        }
        set { if let f = newValue { motion = .flying(f) } else if case .flying = motion { motion = .rest } }
    }
    // Scroll, pinch and drag only set where the view must go; tick() takes it there in equal steps per frame
    // over the time between events (the trackpad sends ~60 a second, the screen shows 120; moved per event,
    // every second frame stood still).
    var steering: Steering? {
        get {
            if case .steered(let s) = motion { return s }
            return nil
        }
        set { if let s = newValue { motion = .steered(s) } else if case .steered = motion { motion = .rest } }
    }
    // the flight into window id: its start and its late frames, for the "flight:" row at the landing (tick)
    var flightThere = 0.0, flightLog: (id: CGWindowID, at: Double, slow: Int, late: String)?
    var steerStamp = 0.0, shownAt = 0.0, frameDur = 1.0 / 120
    var trailRing = TrailRing(), landingLODDue = false, lastPacedWakeAt = 0.0
    // for the log: frames of a move that had no new event
    var panEvents = 0, panFrames = 0, panStarved = 0, panFresh = false
    let awake = CALayer()  // stir()
    // restAt: when the view came to rest (tick's hold)
    var link: CADisplayLink?, idle = 0, restAt = 0.0, lastCPU = clock(), hideGen = 0
    var light: SteadyLight?, lastSteadyLight: Bool?  // Presenter.swift
    var swipeFreezeUntil = 0.0  // main thread: freezes Metal/IOSurface commits during macOS Space slides
    private var returnWork: DispatchWorkItem?  // main thread: deferred Space-return work (+250 ms)
    private var quietResumeGen: UInt64 = 0  // main thread: cancels stale DisplayGate.whenQuiet resume retries
    private var activeInputMonitors: [Any] = []  // main thread: .keyDown/.scrollWheel monitors active only in sight
    var activeInputMonitorsInstalled: Bool { !activeInputMonitors.isEmpty }
    var awayAt = 0.0  // since when nobody sees the canvas; 0: you see it (updateLOD)
    var leftSpaceAt = 0.0  // when the canvas last left the active Space; guards post-leave occlusion bounces
    var awaySuspendAt = 0.0  // main thread: awayAt stamp of pending OOS suspend wakeup (updateLOD)
    var energy: EnergyTracker {
        get { energyState.tracker }
        set { energyState.tracker = newValue }
    }
    var energyLogAt: Double {
        get { energyState.logAt }
        set { energyState.logAt = newValue }
    }
    var offSpaceReport: Int {
        get { energyState.offSpaceReport }
        set { energyState.offSpaceReport = newValue }
    }
    var deepSleepGen: Int {
        get { energyState.deepSleepGen }
        set { energyState.deepSleepGen = newValue }
    }
    var deepSleepDone: Bool {
        get { energyState.deepSleepDone }
        set { energyState.deepSleepDone = newValue }
    }
    var lastSteadyLightBattery: Bool? {
        get { energyState.lastSteadyLightBattery }
        set { energyState.lastSteadyLightBattery = newValue }
    }
    static func shouldRearmOffSpaceSleep(alreadySuspendedAway: Bool, deepSleepDone: Bool) -> Bool {
        !(alreadySuspendedAway && deepSleepDone)
    }
    // RawL = the raw ln zoom your hand asked for in this pinch or Command-scroll (the rubber band
    // shows band(rawL)); held = fingers on the trackpad; bandAt = where the zoom was pinched, for its spring
    // back. filming: film.request.
    // followFrame's next move back; a screenshot tool's window, and Command-Shift-3/4/5 down, at the last look
    // (lookMenus). shotGuardUntil / shotCornerTimer seal the Cmd+Shift+3/4/5 race and corner clamp.
    var homeAt = 0.0, capWas = false, keysWas = false
    var capSeenIDs = Set<CGWindowID>(), capBaselinePending = false
    var shotGuardUntil = 0.0, shotProbeUntil = 0.0, shotKeysSent = false, systemPanelAt = 0.0
    var shotCornerTimer: DispatchSourceTimer?
    var shotCornerCheckAt = 0.0, shotCornerActive = false, shotSuppressesBars = false
    var shotPreservingWideTileID: CGWindowID?
    var shotThumbnailRects: [CGRect] = []
    var shotThumbnailGraceUntil = 0.0, shotThumbnailWatchUntil = 0.0
    var shotThumbnailTimer: DispatchSourceTimer?
    var fullScreenMenuReveal: CGFloat = 0
    var fullScreenMenuTimer: DispatchSourceTimer?
    var fullScreenMenuWatchUntil: Double = 0
    var edgeReleaseAt = 0.0, edgeReleaseX: CGFloat?, edgeReleaseY: CGFloat?, edgeDwellStart = 0.0
    var systemSheetOver = Set<CGWindowID>()
    var clampedQuickLookAt: [CGWindowID: (firstSeen: Double, lastClamped: Double)] = [:]
    var ncBannersSeen = Set<CGWindowID>()
    var rescueAppGen: [pid_t: UInt64] = [:]
    var rawL: CGFloat?, held = false, bandAt = CGPoint.zero, canvasScroll = false,
        // canvasScroll: the scroll gesture now going began on the canvas. scrollWaits: it began while the
        // view flew to your window
        scrollWaits = false,
        // forwardingPageScroll: the active trackpad scroll gesture entered a tile on .began and must forward
        // subsequent .changed / momentum events locked to Chukki's window to the browser.
        forwardingPageScroll = false,
        // globalPinchActive: true from a global .magnify .began until .ended/.cancelled so activating Chukki
        // mid-gesture never drops the rest of the pinch.
        globalPinchActive = false
    static let pageScrollEventTag: Int64 = 0x4348_5053
    #if HOOKS
        var filming = false  // film.request
    #endif
    // The zoom limit was felt in this gesture. lockPull, lockPinch: how far this scroll and this pinch went while
    // the view is locked.
    var limitFelt = false, lockPull: CGFloat = 0, lockPinch: CGFloat = 0
    // your pointer while it is in a tile: shown and hidden here, its picture (arrow) moved by Hand.swift
    let cursor = CALayer()
    var arrow: CALayer { hand?.layer ?? cursor }
    // keysSent: tick acted on this press of the system keys. watchMissed: processes whose observer failed,
    // logged once each
    // straysSeen: other apps' panels on the hidden display at the last look. launching: launcherHere is at work.
    var straysSeen = Set<CGWindowID>(), launching = false
    var strayBurstGen: UInt64 = 0, lastShortcutModHeld = false, panelRescueUntil = 0.0
    var emojiPasteSnapshot: [[NSPasteboard.PasteboardType: Data]]?
    var emojiPasteWrittenCount: Int?
    var emojiPasteRestoreWork: DispatchWorkItem?
    var lastHand = LastHand(), screenNotices = NoticeBurst()
    var focusSuppressor = SelfFocusSuppressor()
    var pendingHandoff: PendingHandoff?
    var pendingStageHandoff: PendingStageHandoff?
    var focusCoalesceWork: DispatchWorkItem?
    var lastEscapeAt = 0.0
    weak var shortcutScroll: NSScrollView?
    var overviewFocusID: CGWindowID?
    let overviewRing = CALayer()
    var cachedRealRects: [CGRect]?
    var cachedRealNSFrames: [NSRect]?
    var mapShapeAccum: CGFloat = 0
    var keysSent = false, watchMissed: Set<pid_t> = []
    var systemKeyChord = SystemKeyChordState()
    var watchMissedBackoff: [pid_t: (tries: Int, nextAt: Double)] = [:]
    var topWindowCache: (number: Int, point: CGPoint, at: Double) = (0, .zero, -99)
    var topWindowFetching = false
    // one observer per Chromium-family process; closeWatched: tiles whose window tells us when it goes
    var watchers: [pid_t: AXObserver] = [:], closeWatched: Set<CGWindowID> = []
    // Chrome's windows that are not tiles, from the 0.2 s look while the pointer is in a tile; last three: setAside.
    var popups: [(frame: CGRect, layer: Int)] = [], menuOverflow = MenuOverflow(), aside: Camera?,
        asideTileID: CGWindowID?
    var menuPast: CGFloat {
        get { menuOverflow.right }
        set { menuOverflow.right = newValue }
    }
    // you clicked a window on its way to its place, with the view as it was
    var goInSoon: (id: CGWindowID, u: CGFloat, v: CGFloat, at: Double, cam: Camera)?
    var displaysSeen: [CGDirectDisplayID: CGRect] = [:]  // at the last notice (noteDisplays)
    var displayTopologySeen: [CGDirectDisplayID: DisplayTopologyEntry] = [:]  // online displays + modes
    var pendingTopologyChange = false  // real topology/mode delta caught before throttled screenLook runs
    var stageShapeSeen: [CGRect] = []  // each hidden display's bounds and pixel size at the last restreamStage
    var stageScreensWaiting = false
    var stageMoveWaiting = false
    // PageFull.swift: the window whose page is in full screen on the hidden display
    var page: (id: CGWindowID, was: CGSize, mine: Bool)? {
        didSet {
            if page == nil {
                pageGlidePending = nil
                pageWideCrop = nil
                if pageCover?.closing != true { uncoverPage() }
            }
            Tile.lock.lock()
            if let o = oldValue { tiles[o.id]?.partWait = Tile.partWaits.usual }
            if let p = page { tiles[p.id]?.partWait = Tile.partWaits.film }
            Tile.lock.unlock()
        }
    }
    // PageFilm.swift & PageFull.swift: cinema transition cover, pre-fullscreen origin, wide-stage crop, and Space timing
    var pageCover: PageCover?, pageGlidePending: CGWindowID?
    var pageOrigin: PageOrigin?, pageSpaceChangedAt = 0.0, pageWideCrop: CGRect?, pageExiting: CGWindowID?,
        pageExitToOverview = false
    // Lightweight 30 Hz edge/bar/cursor-shape watcher while Hand draws the 120 Hz cursor off-main (CanvasView+Camera.swift)
    var handWatchTimer: DispatchSourceTimer?, handWatchStill = 0
    var isScreenLocked = false
    var isScreenSaverActive = false
    var isLockedOrSaver: Bool { isScreenLocked || isScreenSaverActive }
    // outs, outAt: who waits for every page to be out of full screen (pagesOut), and when the last wait
    // ended well
    var outs: [(quick: Bool, done: (Bool) -> Void)] = [], outAt = 0.0
    // one more at each new stage and display change (restreamStage), so an older SCDisplay is never put back
    var stageGen = 0
    var movedOut: [CGWindowID: AXUIElement] = [:] {
        didSet {
            if oldValue.isEmpty != movedOut.isEmpty {
                (NSApp.delegate as? AppDelegate)?.syncHotKeys()
                quitHeld()
            }
        }
    }
    var comingBack: [CGWindowID: AXUIElement] = [:], outHover: Tile?,
        outNames: [CGWindowID: String] = [:], outOnCross = false
    // MoveOut.swift: windows that are yours on the desktop, never tiles; those on their way back
    var markDown: Tile? {
        get { pressMode.mark }
        set {
            if let t = newValue {
                pressMode = .mark(t)
            } else if case .mark = pressMode {
                pressMode = .idle
            }
        }
    }
    var peeking: CGWindowID?  // Saver.swift: this window stands out of its place for a picture
    // Pip.swift: the small window drawn on the canvas (not in tiles), where it waits, whether a click or live
    // pointer is inside it, its fresh stage frame, and the originating source tile + tab captured when PiP opens.
    var pip: Tile?, pipAt: CGPoint?, pipBusy = false, pipInside = false, pipStageFrame: CGRect?,
        pipsHomeChecking = false
    var pipSourceID: CGWindowID?, pipSourceConfirmed = false, pipSourceTab: BrowserTab?, pipSourceTabTitle: String?
    // floating windows moved to your screen, and where they were on the stage (pipsHome)
    var pipsOut: [CGWindowID: (e: AXUIElement, home: CGPoint, at: Double)] = [:]
    // persistent AX handles for known floating PiPs across Space switches and pipsOut moves (pruned on close)
    var knownPipAX: [CGWindowID: (e: AXUIElement, at: Double)] = [:]
    #if HOOKS
        var pipsHomeWindowInfoHook: ((CGWindowID) -> (exists: Bool, isOnScreen: Bool, size: CGSize))?
        var pipsHomeMoveHook: ((CGWindowID, AXUIElement, CGPoint) -> Bool)?
    #endif
    var stageMoves = 0  // Moves of the stage to the corner since it was last there; macOS may refuse it
    // read up to 30 times a second: the list of running apps is asked only when Chrome was not running or quit
    private var chromeApp: NSRunningApplication?
    var chrome: NSRunningApplication? {
        if let c = chromeApp, !c.isTerminated { return c }
        chromeApp = NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).first
        return chromeApp
    }
    /// The app in front has a tile here: Chrome, or a web app (X). Any Chromium browser counted before, so
    /// Command-Q in Edge with no tile was held (BREAK-IT 2).
    var familyFront: Bool { ownsTile(NSWorkspace.shared.frontmostApplication) }
    /// What you do now is meant for the canvas: it or a window's app has the front, or the canvas is what lies
    /// under your pointer. A music app with no tile took the front when its song was played from the bar, and
    /// the next four-finger tap did nothing.
    var yours: Bool {
        if NSApp.isActive || familyFront { return true }
        guard let w = window, w.isOnActiveSpace else { return false }
        let pt = NSEvent.mouseLocation
        if let hit = cachedTopWindowIsCanvas(at: pt) { return hit }
        let n = NSWindow.windowNumber(at: pt, belowWindowWithWindowNumber: 0)
        topWindowCache = (number: n, point: CGPoint(x: pt.x, y: pt.y), at: CACurrentMediaTime())
        return n == w.windowNumber
    }
    var frontThen: pid_t?, frontAt = 0.0  // the app in front when focusOn was asked, and when that was (mayFront)
    // Raises on their way to Chrome: one that came in the middle of a click lost the click, so a click waits
    // for them (whenFocused).
    var raising = 0
    weak var heldFor: Tile?
    var heldKeys: [CGEvent] = []  // typed on the way to a window (holdKey)
    var depthPointer = CGPoint(x: 0.5, y: 0.5)  // where the pointer was at rest, 0...1 (layoutDepth)
    // a click in a window while the view still flew: sent at the landing (goIn)
    var flightClick: (t: Tile, u: CGFloat, v: CGFloat, at: Double)?
    func ownsTile(_ a: NSRunningApplication?) -> Bool {
        guard let pid = a?.processIdentifier else { return false }
        if pip?.pid == pid { return true }
        if let pids = tilePidsCache { return pids.contains(pid) }
        var pids: Set<pid_t> = []
        for t in tiles.values { if let p = t.pid { pids.insert(p) } }
        tilePidsCache = pids
        return pids.contains(pid)
    }
    /// Pure Command-Q hold predicate: holds `Cmd+Q` while the canvas is visible and input targets a tile, while
    /// releasing `Cmd+Q` when the user moves onto a moved-out desktop browser window on the same Space.
    static func shouldHoldQuitKey(
        shown: Bool, hasInside: Bool, appActive: Bool, familyFront: Bool,
        hasFocus: Bool, hasMovedOut: Bool, pointerOnCanvas: Bool
    ) -> Bool {
        guard shown else { return false }
        if hasInside { return appActive || familyFront }
        guard hasFocus, familyFront else { return false }
        return !hasMovedOut || pointerOnCanvas
    }

    /// Command-Q is held (SystemHooks.swift holdQuitKey) while it would quit a tile's app (the pointer in a
    /// tile, or the keys in one with the pointer parked on the canvas) or, mid-flight, this app. Only with the
    /// canvas in sight and on screen. Asked again on a change of inside, focus, visibility, movedOut, front app and Space.
    func quitHeld() {
        let shown = window?.isVisible == true && window?.isOnActiveSpace == true && !outOfSight
        let pointerOnCanvas: Bool = {
            guard shown, inside == nil, !movedOut.isEmpty, let me = window?.windowNumber else { return false }
            let pt = NSEvent.mouseLocation
            if let hit = cachedTopWindowIsCanvas(at: pt) { return hit }
            let n = NSWindow.windowNumber(at: pt, belowWindowWithWindowNumber: 0)
            topWindowCache = (number: n, point: CGPoint(x: pt.x, y: pt.y), at: CACurrentMediaTime())
            return n == me
        }()
        holdQuitKey(
            Self.shouldHoldQuitKey(
                shown: shown, hasInside: inside != nil, appActive: NSApp.isActive, familyFront: familyFront,
                hasFocus: focus != nil, hasMovedOut: !movedOut.isEmpty, pointerOnCanvas: pointerOnCanvas))
    }

    // after a refused ask: try again on a click or when the app comes back to front, at most every 3 s
    func retryAccess() {
        guard denied, CACurrentMediaTime() - deniedAt > 3 else { return }
        denied = false
        refresh()
    }

    var mini: MiniPlayer?, miniNow: CGFloat = 0, miniClosed = Set<CGWindowID>()  // MiniPlayer.swift
    var presenter: Presenter?, directTile: Tile?, directAt = 0.0, directN = 0,
        directStill = 0, directRun = 0, directFrom = 0.0  // Presenter.swift
    /// Latest direct-presented IOSurface and backing CMSampleBuffer pinned so `replayd` cannot overwrite it
    /// before `keepDirect()`.
    var directLast: (IOSurface, CGRect, CMSampleBuffer?)? {
        didSet {
            if directLast?.0 !== oldValue?.0 {
                directLast?.0.incrementUseCount()
                oldValue?.0.decrementUseCount()
            }
        }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for l in [gridRows, gridRow, gridCell] {
            l.anchorPoint = .zero
            l.actions = [
                "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "instanceTransform": NSNull(),
                "instanceCount": NSNull(), "hidden": NSNull(),
            ]
        }
        gridRows.addSublayer(gridRow)
        gridRow.addSublayer(gridCell)
        makeBackground()  // Backgrounds.swift: the theme's background and grid, under the world
        world.anchorPoint = .zero
        // raise() adds a tile's layers again; otherwise each raise is a 0.25 s crossfade of the whole
        // world, with two copies in a flight.
        world.actions = ["sublayers": NSNull()]
        // its transform keeps the implicit animation: the backdrop's timing
        lens.actions = ["position": NSNull(), "bounds": NSNull()]
        lens.bounds = bounds
        lens.position = CGPoint(x: bounds.midX, y: bounds.midY)
        layer!.addSublayer(lens)
        lens.addSublayer(world)
        // a busy Chrome must not stall this app: the default wait is 6 s per question
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
        link = displayLink(target: self, selector: #selector(tick(_:)))
        // Cap both display links to the active screen's native refresh rate (60 Hz on a 60 Hz 4K monitor, 120 Hz on
        // ProMotion). On ProMotion the minimum matches the peak so a moving canvas never drops to 48 Hz; the link
        // pauses at rest so this costs nothing while idle.
        link!.add(to: .main, forMode: .common)
        Tile.show = { [weak self] in self?.showPictures() }
        cursor.isHidden = true
        cursor.zPosition = 10
        let backing = window?.backingScaleFactor ?? 2
        cursor.contentsScale = backing
        spill.isHidden = true
        spill.zPosition = 100
        spill.actions = Chrome.still("contents", "hidden", "position", "bounds")
        world.addSublayer(spill)
        // it follows your hand, it never eases
        cursor.actions = Chrome.still("position", "contents", "bounds", "hidden", "anchorPoint")
        layer!.addSublayer(cursor)
        hand = Hand(self) { [weak self] in
            guard let self else { return }
            if currentFingers() < swipeFingers { self.clearSwipeFreeze() }
            Tile.noteDirectInput(scroll: false)
            self.snapFocusReadingRateOnInput()
            self.wake()
            self.wakeLookTimer()
        }
        if let h = hand {
            h.layer.contentsScale = backing
            h.layer.actions = cursor.actions
            cursor.addSublayer(h.host)
        } else {
            log("pointer: no layer context of its own, the main thread draws it")
        }
        syncDisplayLinkRate()
        armRest()
        startPeriodicTimers()
        pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure?.setEventHandler { [weak self] in
            self?.relieve()
            self?.releaseCachedSplitSeamIfIdle()
        }
        pressure?.resume()  // macOS asks every app for memory: relieve
        #if HOOKS
            if hooks {
                hookMenus()
                let reqTimer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.readRequests() }
                RunLoop.main.add(reqTimer, forMode: .common)
                ownedTimers.append(reqTimer)
            }  // tests only (readRequests, WebTest.swift)
        #endif
        watchSound()  // armMediaOnsetBursts owns follow-up probes after sound begins
        // The stage's rate is fixed for the run (HiddenDisplay.swift:12). If a 120 Hz screen comes later (a
        // lid opened after a 60 Hz launch), offer a restart once, and only where it can be seen (an undock
        // wakes to the lock screen). Asked at launch, on a screen change and when the canvas comes into
        // sight.
        var rateTold = false
        let offerRate = { [weak self] in
            guard let s = self, stageHz == 60, !rateTold, s.window?.occlusionState.contains(.visible) == true,
                let hz = fastestScreen()?.maximumFramesPerSecond, hz >= 100
            else { return }
            rateTold = true
            log("stage: the canvas screen does \(hz) Hz, the stage stays at 60 until a restart")
            s.showToast(Copy.Toast.stage60, action: Copy.Toast.restart) { [weak s] in s?.reopenApp() }
        }
        ownedNCObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
            ) { [weak self] n in
                // not the lids or the stage's floor
                guard let s = self, (n.object as? NSWindow) === s.window else { return }
                let visible = s.window?.occlusionState.contains(.visible) != false
                log(
                    "canvas: \(visible ? "in sight" : "out of sight, tiles at 1 picture a second")"
                )
                s.pipsHome()
                s.hideGen += 1
                if visible {
                    if !s.slidingIn, !s.outOfSight {
                        s.steadyLight(now: s.window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
                    }
                    // Debounce mid-swipe unlidding past transient 10-100 ms occlusion bounces on multi-Space swipes,
                    // and leave glass blur sampling to syncVisibilityState() at Space landing so swipes stay lean.
                    if Self.shouldUnlidForSlide(
                        slidingIn: s.slidingIn, hasLids: !s.lids.isEmpty, now: CACurrentMediaTime(),
                        leftSpaceAt: s.leftSpaceAt)
                    {
                        let gen = s.hideGen
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak s] in
                            guard let s, s.hideGen == gen,
                                Self.shouldUnlidForSlide(
                                    slidingIn: s.slidingIn, hasLids: !s.lids.isEmpty, now: CACurrentMediaTime(),
                                    leftSpaceAt: s.leftSpaceAt)
                            else { return }
                            s.unlidVisibleForSlide()
                        }
                    }
                    // Coming in on a swipe: the Space observer below does it when the swipe has ended.
                    let restored = s.syncVisibilityState()
                    if !restored, !s.systemAsleep, s.window?.isOnActiveSpace != false { s.updateLOD(force: true) }
                } else {
                    log(
                        String(
                            format: "light: %.2f times white as the canvas leaves",
                            s.window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1))
                    let leaveNow = CACurrentMediaTime()
                    s.awayAt = leaveNow  // from here again in a row of swipes
                    s.leftSpaceAt = leaveNow
                    s.drainLandingCallbacks()
                    s.updateLOD(force: true)
                    _ = s.syncVisibilityState()
                }
                offerRate()
                s.playBar?.hear()
            })
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            ownedNCObservers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    guard let s = self else { return }
                    if NSApp.isHidden {
                        s.awayAt = CACurrentMediaTime()
                        s.cancelAllOverlayDrags()
                        s.drainLandingCallbacks()
                        s.updateLOD(force: true)
                        _ = s.syncVisibilityState()
                    } else {
                        s.clearSwipeFreeze()
                        if s.shotCornerTimer != nil { s.shotCornerCheckAt = 0 }
                        s.schedulePipsHome()
                        let restored = s.syncVisibilityState()
                        if !restored, !s.outOfSight, !s.systemAsleep { s.updateLOD(force: true) }
                    }
                })
        }
        ownedNCObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.cancelAllOverlayDrags()
            })
        ownedNCObservers.append(
            NotificationCenter.default.addObserver(forName: Settings.changed, object: nil, queue: .main) {
                [weak self] n in
                self?.settingChanged(n.userInfo?["key"] as? String ?? "")
            })
        // Reduce Motion, Increase Contrast, Reduce Transparency: the vignette and the solid materials
        // follow at once.
        ownedWSObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                SystemPrefsCache.refreshAsync(force: true) { [weak self] in
                    HotSettings.shared.refresh()
                    (NSApp.delegate as? AppDelegate)?.syncHotKeys()
                    self?.applyTheme()
                    self?.playBar?.hear()
                }
            })
        SystemPrefsCache.refreshAsync(force: true)
        DisplayGate.isAppAsleepOrInactive = { [weak self] in
            (self?.systemAsleep ?? false) || (self?.sessionInactive ?? false)
        }
        // another accent colour: the lock, the key cap
        ownedNCObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.paintInk(Settings.shared.theme) })
        Tile.onSlotStateChange = { [weak self] in self?.invalidateSlotCache() }
        Tile.isSystemAsleep = { [weak self] in self?.streamsRest ?? false }
        Tile.isOutOfSight = { [weak self] in self?.outOfSight ?? false }
        Ears.isLidAway = { [weak self] in self?.lidAway ?? false }
        Tile.onStreamSlotFreed = { [weak self] in
            // Never wake the display link while sleeping, hidden, or out of sight (Tile.rest() releases slots on OOS).
            guard let self, !self.systemAsleep, !self.outOfSight, !NSApp.isHidden else { return }
            self.streamsCheckDue = true
            self.wake()
        }
        Tile.onMiniCropFrame = { [weak self] id, surf in
            guard let self, let m = self.mini, m.tile.id == id, m.tile !== self.pip else { return }
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            m.picture.contents = surf
            if m.picture.contentsRect != unit { m.picture.contentsRect = unit }
            CATransaction.commit()
        }
        Tile.onExposeBeforeFreeze = { [weak self] t in
            guard let self, self.directTile === t else { return }
            // Hand off the newest clean IOSurface to t.layer before tearing down Presenter so
            // `freezeDisplayedForExpose` snapshots the freshest frame with zero flash.
            self.endDirect(keep: true)
        }
        Tile.onExposeFrozen = { [weak self] t, frozen in
            guard let self, let m = self.mini, m.tile === t else { return }
            let r = self.miniPart(t)
            let rect = CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            m.picture.contents = frozen
            if m.picture.contentsRect != rect { m.picture.contentsRect = rect }
            CATransaction.commit()
        }
        rebuildPileLookup()
        // Defer bitmap theme baking until viewDidMoveToWindow only when bounds are still 0x0 so
        // headless/offscreen CanvasView instances with an explicit frame apply immediately.
        let initialTheme = Settings.shared.theme
        if window == nil && bounds.isEmpty && initialTheme.bitmap {
            themeDeferredUntilWindow = true
            ink = initialTheme.ink
        } else {
            applyTheme(animated: false)
        }
        makeMap()
        paintInk(Settings.shared.theme)  // the map and the toolbar exist now
        startCoach()  // Toast.swift
        Tile.stopped = { [weak self] t in self?.watchStale(t) }
        Tile.hold = { [weak self] in self?.showToast(Copy.Toast.held) }
        // macOS's capture service (replayd) can take streams and send no app a picture until it is
        // restarted, and every tile then went Stale with no word why. After 3 silent streams in 20 s, say
        // so once, with what helps. A wake starts the count again.
        var silentAt: [Double] = []
        var told = false
        // Shared suspension helper for sleep, Fast User Switch, and lock screen.
        let suspendStreams = { [weak self] in
            guard let self else { return }
            if self.inside != nil { self.leaveTile(why: "other app", yours: true) }
            if self.pipInside { self.leavePip() }
            self.endDirect(keep: true)
            self.stopHandWatch()
            self.stopShotCornerGuard()
            self.link?.isPaused = true
            self.lastTick = 0
            Tile.lock.lock()
            Tile.asleep = true
            Tile.lock.unlock()
            self.tiles.values.forEach { $0.rest() }
            self.pip?.rest()
            self.playBar?.eq.end()
            _ = self.syncVisibilityState()
        }
        // Sleep handler: stop the display link and every SCStream before macOS tears down hardware displays
        // so zero streams run against a virtual main display while the Mac sleeps.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            ownedWSObservers.append(
                NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] n in
                    guard let self else { return }
                    self.captureFrontBeforeLock()
                    self.systemAsleep = true
                    self.cancelLockStageTeardown()
                    self.stopWindowRecording()
                    if n.name == NSWorkspace.willSleepNotification {
                        stopFingers(reason: "sleep", markNeedsRestart: true)
                    }
                    DisplayGate.markChanged()
                    suspendStreams()
                    log("sleep: \(n.name.rawValue), rested \(self.tiles.count) stream(s)")
                })
        }
        // Fast User Switch: keep lid watch armed until calm teardown removes the hidden display, then pause cleanly.
        ownedWSObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.sessionInactive = true
                self.watchLid()
                self.scheduleLockStageTeardown(delay: DisplayGate.quietSeconds + 0.1)
                suspendStreams()
                log("session: resigned active, scheduled calm stage teardown and rested \(self.tiles.count) stream(s)")
            })
        // Lock screen and screensaver: track them separately so `screensaver.didstop` never clears a still-locked
        // screen when macOS requires a password after the screensaver begins.
        ownedDistObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.captureFrontBeforeLock()
                self.isScreenLocked = true
                self.stopWindowRecording()
                self.scheduleLockStageTeardown()
                suspendStreams()
                log("lock: screen locked, rested \(self.tiles.count) stream(s)")
            })
        ownedDistObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: .init("com.apple.screensaver.didstart"), object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.captureFrontBeforeLock()
                self.isScreenSaverActive = true
                self.scheduleLockStageTeardown()
                suspendStreams()
                log("lock: screensaver started, rested \(self.tiles.count) stream(s)")
            })
        // No observer of wake or unlock existed, so Stale tiles waited for a click. On plain screen unlock or
        // screensaver stop (no sleep), avoid bumping DisplayGate/wokeAt so recovery is instant; on real
        // sleep/display wake keep the 2.6 s / 12 s invariants intact. Run `updateLOD(force: true)` before starting
        // `fresh: true` streams so tiles boot directly at their live rate once instead of starting at stale 1 FPS.
        let wakeUp: (Notification) -> Void = { [weak self] n in
            self?.handleSystemWakeNotification(n) {
                told = false
                silentAt = []
            }
        }
        for name in [
            NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            ownedWSObservers.append(
                NSWorkspace.shared.notificationCenter.addObserver(
                    forName: name, object: nil, queue: .main, using: wakeUp))
        }
        for unlockName in ["com.apple.screenIsUnlocked", "com.apple.screensaver.didstop"] {
            ownedDistObservers.append(
                DistributedNotificationCenter.default().addObserver(
                    forName: .init(unlockName), object: nil, queue: .main, using: wakeUp))
        }
        Tile.silent = { [weak self] in
            // Out of sight (a lock, another app) the lids stop Chrome's paint; a toast nobody sees
            // would spend `told` for the run.
            guard self?.window?.occlusionState.contains(.visible) == true else { return }
            let now = CACurrentMediaTime()
            silentAt = silentAt.filter { now - $0 < 20 } + [now]
            guard silentAt.count >= 3, !told else { return }
            told = true
            log("capture: 3 new streams sent no picture in 20 s, macOS screen capture may be down")
            self?.showToast(Copy.Toast.captureDown, action: Copy.State.openPrivacy) {
                openPrivacy("Privacy_ScreenCapture")
            }
        }
        Tile.poked = { [weak self] t in
            guard let s = self, s.inside === t else { return }
            s.lookSoon = CACurrentMediaTime() + 0.5
            s.wakeLookTimer(urgent: true)
            s.lookMenus()
        }
        Tile.others = { [weak self] t in
            (self?.tiles.values.compactMap { $0 === t ? nil : $0.window } ?? []) + [self?.pip?.window].compactMap { $0 }
        }
        // Loader.swift: restore any backed-up layout before loading saved placeholders.
        recoverSavedLayoutIfNeeded()
        if granted {
            showSaved()
            startLidWatchAsync()
        }
        makeStage()
        for name in [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
        ] {
            ownedWSObservers.append(
                NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] _ in self?.lookDue = true
                })
        }
        // Only mark `lookDue` on app switches involving a tracked tile or supported browser while in sight, so
        // switching between Terminal/Slack/Finder on other Spaces never triggers SCShareableContent IPCs.
        // For non-browser external apps while a virtual stage exists, quickly rescue any window born on the stage.
        ownedWSObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] n in
                guard let self,
                    let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                let isBrowserOrTile =
                    self.ownsTile(app) || isChromiumApp(app)
                    || CompanionAppStore.shared.isOptedIn(app.bundleIdentifier)
                    || BrowserRegistry.shared.isSupported(
                        bundleID: app.bundleIdentifier, executable: app.executableURL?.path)
                if isBrowserOrTile {
                    if !self.outOfSight { self.lookDue = true }
                } else if !self.stages.isEmpty, self.shouldRescueExternalApp(app, isBrowserOrTile: false) {
                    self.rescueActivatedAppStrays(pid: app.processIdentifier, delays: [0.03, 0.12, 0.4])
                }
            })
        // The pointer is watched everywhere: inside a tile it is on the hidden display, where this app has
        // no window. Also drags and modifier changes, so the display link may sleep while the pointer rests
        // in a tile (each wakes it; Command or Control held keeps it awake for the system-key poll in
        // tick). Presses too, because Chrome's menus open on the press. No moves here: each one is a
        // question to the window server on the main thread, 0.7 ms and more while it draws. With a moving
        // hand every zoom had late frames (127 to 161 in 24 zooms; 6 without). followHand reads where the
        // pointer is (0.01 ms).
        lookTimer = startLooks()
        if let m = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .flagsChanged],
            handler: { [weak self] e in
                if let s = self, !s.outOfSight {
                    Tile.noteDirectInput(scroll: false)
                    s.snapFocusReadingRateOnInput()
                    if s.inside != nil { hand?.wakeFromInput() }
                    if e.type == .leftMouseDown || e.type == .rightMouseDown { s.clearSwipeFreeze() }
                }
                self?.lastHand.note(e.type, e.timestamp)
                if let s = self, e.type == .leftMouseDown,
                    s.pipInside || !s.knownPipAX.isEmpty || !s.pipsOut.isEmpty
                {
                    let sp = CGPoint(x: NSEvent.mouseLocation.x, y: mainTop() - NSEvent.mouseLocation.y)
                    if s.pipInside
                        || s.mini.map({
                            $0.tile === s.pip
                                && $0.frame.contains(
                                    s.convert(
                                        s.window?.convertPoint(fromScreen: NSEvent.mouseLocation) ?? .zero, from: nil))
                        }) == true
                    {
                        s.classifyPipClickIntent(at: sp, sourceID: s.pipSourceID)
                    }
                }
                self?.pointer(e)
            }
        ) {
            ownedMonitors.append(m)
        }
        // The same events while this app is the active one: a global monitor never gets them then (row 18
        // of review code-3: a failed focus left Command unseen).
        if let m = NSEvent.addLocalMonitorForEvents(
            matching: [
                .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseUp, .leftMouseDragged, .flagsChanged,
            ],
            handler: { [weak self] e in
                Tile.noteDirectInput(scroll: false)
                self?.snapFocusReadingRateOnInput()
                if let s = self, s.inside != nil { hand?.wakeFromInput() }
                if let s = self, s.swipeFreezeUntil > 0,
                    e.type == .leftMouseDown || e.type == .rightMouseDown || CACurrentMediaTime() - fingersAt > 0.25
                {
                    s.clearSwipeFreeze()
                }
                if hooks, e.type == .leftMouseDown {
                    log(
                        "press: to \(e.window.map { "\(type(of: $0))" } ?? "no window") view \(e.window?.contentView?.superview?.hitTest(e.locationInWindow).map { "\(type(of: $0))" } ?? "none") at y \(Int(e.locationInWindow.y))"
                    )
                }  // tests only: a press that never reached the canvas
                self?.lastHand.note(e.type, e.timestamp)
                self?.pointer(e, mine: true)
                if e.type == .leftMouseUp { DispatchQueue.main.async { self?.endPress() } }
                return e
            }
        ) {
            ownedMonitors.append(m)
        }
        syncActiveInputMonitors(active: !outOfSight && !NSApp.isHidden)
        ownedNCObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
            ) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.window?.styleMask.contains(.fullScreen) == true else { return }
                    self.refreshFullScreenMenuReveal(animated: true)
                    self.armFullScreenMenuRevealWatch(for: 0.9)
                }
            })
        ownedNCObservers.append(
            NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil)
            { [weak self] _ in
                DispatchQueue.main.async {
                    self?.endPress()
                    self?.focusBarMenuEnded()
                    if self?.window?.styleMask.contains(.fullScreen) == true {
                        self?.refreshFullScreenMenuReveal(animated: true)
                        self?.armFullScreenMenuRevealWatch(for: 1.2)
                    }
                }
            })  // after its command ran
        // A finger gesture ends the window as yours, also when the pointer is already past its edge or out
        // for a moment (away, resume): no hover goes back in. Touches of 3 or 4 fingers that were no tap
        // took the pointer out and ended the window's hold (away), so the next scroll moved the canvas. The
        // pointer still comes out (a swipe between desktops must act on your screen), but the window stays
        // yours: goOut keeps it, and the next move or scroll over it goes back in.
        onFingers = { [weak self] n in
            fingersAt = CACurrentMediaTime()
            Perf.shared.swipeFingerCount = n
            guard let s = self else { return }
            // Freeze Metal drawables and live IOSurface commits across the Space slide so Chukki does not
            // contend with WindowServer during the Space transition animation.
            if NSEvent.pressedMouseButtons == 0, s.fly == nil, s.steering == nil, s.drag == nil {
                s.endDirect(keep: true)
                s.link?.isPaused = true
                s.lastTick = 0
                s.frameDue = false
                Tile.lock.lock()
                Tile.asleep = true
                Tile.lock.unlock()
                let freezeUntil = fingersAt + 1.2
                s.swipeFreezeUntil = freezeUntil
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) { [weak s] in
                    guard let s, s.swipeFreezeUntil == freezeUntil else { return }
                    s.clearSwipeFreeze()
                }
            }
            guard let t = s.inside, let p = CGEvent(source: nil)?.location else { return }
            // A card held with one finger while two scroll the board counts as 3 moving fingers: the
            // pointer went out mid-drag and was jumped back 7 times. With a button down it is a drag,
            // not a swipe between desktops.
            if NSEvent.pressedMouseButtons != 0 {
                return log("touch: \(n) fingers in window \(t.id) with a button down: a drag, the pointer stays in")
            }
            log("touch: \(n) fingers in window \(t.id), menu bar on \(barOn(s.stageIDs))")
            s.goOut(t, p, why: "fingers")
        }
        onFingersEnd = { [weak self] in
            Perf.shared.swipeFingerCount = 0
            guard let s = self, !s.outOfSight else { return }
            s.shortenSwipeFreeze(to: 0.45)
        }
        // Spotlight by a pinch. onFingers has the pointer out by then, but the keyboard is still in the window.
        onPinch = { [weak self] in
            guard let s = self, !Tile.quitting, NSEvent.pressedMouseButtons == 0, let t = s.keysTile else { return }
            log("touch: a pinch with the keyboard in window \(t.id), Spotlight comes to your screen")
            s.systemPanelHere("pinch")
        }
        onTap4 = { [weak self] in
            if Tile.quitting { return }
            if let s = self, !isVoiceOverEnabledCached() {
                s.clearSwipeFreeze()
                guard s.yours else {
                    return log(
                        "tap: not for the canvas, front app \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")"
                    )
                }
                if s.modal != nil, let tour = s.tour { return tour.input.send(.tap4) }
                if s.modal != nil { return }
                s.closeNewWindowPopover(animated: false, restoreFocus: false)
                s.closeTabDrawer(animated: false, restoreFocus: false)
                s.toggleFocusOverview()
            }
            // as Option-Tab. In another app the tap is that app's, and under VoiceOver it is
            // VoiceOver's (Option-Tab does the same)
        }
        // Defer private MultitouchSupport loading until the next main-loop pass so launch never stalls on dlopen/MTDeviceStart.
        DispatchQueue.main.async { watchFingers() }
        // A Space change by a key that systemKeysDown does not poll (Control-1 to 9, Mission Control, a
        // Dock click): the pointer leaves the tile, only when the canvas left the screen. A video's own
        // full screen made a Space on the hidden display; the canvas stayed, yet the pointer came out and
        // the next scroll moved the whole canvas.
        ownedWSObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Tile.lastSpaceChangeAt = CACurrentMediaTime()
                if let s = self, (s.page != nil || s.pageCover?.closing == true || s.pageExiting != nil),
                    s.window?.isOnActiveSpace == true
                {
                    s.pageSpaceChangedAt = Tile.lastSpaceChangeAt
                }
                logBar(
                    "space: changed, canvas \(self?.window?.isOnActiveSpace == true ? "shown" : "away"), front app \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"),",
                    self?.stageIDs ?? [])
                if let s = self, s.window?.isOnActiveSpace == false, let t = s.inside,
                    let p = CGEvent(source: nil)?.location
                {
                    s.noteDrag()
                    s.goOut(t, p, why: "space")
                }
                if let s = self {
                    s.closeNewWindowPopover(animated: false)
                    s.hideGen += 1
                    if s.window?.isOnActiveSpace == false {
                        s.leftSpaceAt = CACurrentMediaTime()
                        if Self.shouldRearmOffSpaceSleep(
                            alreadySuspendedAway: s.suspendedAway, deepSleepDone: s.deepSleepDone)
                        {
                            s.awayAt = CACurrentMediaTime()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { s.handOver() }
                            s.updateLOD(force: true)
                            _ = s.syncVisibilityState()
                        }
                        if !Tile.quitting, !s.systemAsleep, !s.sessionInactive, granted, !hooks,
                            hasUnfoundOtherDesktopWindows()
                        {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak s] in
                                guard let s, !Tile.quitting, s.window?.isOnActiveSpace == false,
                                    !s.systemAsleep, !screenLocked(), hasUnfoundOtherDesktopWindows()
                                else { return }
                                snapshotCurrentSpaceBrowserWindows(timeout: 0.4) { _ in }
                            }
                        }
                    } else {
                        s.leftSpaceAt = 0
                        s.clearSwipeFreeze()
                        if s.shotCornerTimer != nil { s.shotCornerCheckAt = 0 }
                        s.schedulePipsHome()
                        let restored = s.syncVisibilityState()
                        s.consumePendingHandoff()
                        if !restored, !s.systemAsleep,
                            !s.lids.isEmpty
                                || s.tiles.values.contains(where: { $0.lod.fps <= 1 || ($0.lod.res == 0 && !$0.rests) })
                                || (s.pip != nil && s.pip?.lod.fps == 0)
                        {
                            s.updateLOD(force: true)
                        }
                    }
                    s.playBar?.hear()
                    if s.window?.isOnActiveSpace == true {
                        s.restoreFocusAnchorIfNeeded(reactivate: false)
                    }
                }
                self?.resumeTile()  // back on the canvas's Space: the window you were taken out of
                self?.quitHeld()
                // A new window born beside one of your own on the desktop takes the screen there. This is
                // the only path back after a new window's Space change: it comes back on the change itself.
                if let s = self, let f = s.freshAt, let t = s.tiles[f.id], CACurrentMediaTime() - f.at < 3,
                    s.window?.isOnActiveSpace == false
                {
                    log(
                        "stage: the canvas left the screen \(Int((CACurrentMediaTime() - f.at) * 1000)) ms after window \(t.id) opened, coming back at once"
                    )
                    s.freshAt = nil  // once per window: a Space change you make yourself in those 3 s is yours
                    (NSApp.delegate as? AppDelegate)?.back()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { if s.tiles[t.id] === t { s.focusOn(t) } }
                }
                self?.wallAgain()  // Desktop: that Space's wallpaper (Backgrounds.swift)
            })
        for n in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
            ownedNCObservers.append(
                NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] e in
                    guard let self, e.object as? NSWindow === self.window else { return }
                    self.layoutDesk()
                    if n == NSWindow.didChangeScreenNotification {
                        // A cross-display Space drag does not change display topology; stamp lastSpaceChangeAt,
                        // drop DirectFeed immediately, and coalesce heavy LOD/theme/chrome updates past MenuBarAgent's
                        // fence window.
                        Tile.lastSpaceChangeAt = CACurrentMediaTime()
                        self.endDirect(keep: true)
                        self.syncDisplayLinkRate()
                        self.scheduleScreenSettle()
                    }
                })
        }
        // Tests only: which app came to the front, in order.
        if hooks {
            ownedWSObservers.append(
                NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
                ) { [weak self] n in
                    let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    log(
                        "front: \(app?.localizedName ?? "?"), canvas on this Space \(self?.window?.isOnActiveSpace == true)"
                    )
                })
        }
        displaysSeen = displayShapes()
        displayTopologySeen = displayTopology()
        let markTopologyGate = {
            [weak self]
            (prev: [CGDirectDisplayID: DisplayTopologyEntry], current: [CGDirectDisplayID: DisplayTopologyEntry]) in
            guard let s = self else { return }
            if s.dying.isEmpty, isOwnStageCreationTopologyChange(from: prev, to: current, stageIDs: s.stageIDs) {
                DisplayGate.markStageCreated()
            } else {
                DisplayGate.markChanged(real: true)
            }
        }
        let screenLook = { [weak self] in
            guard let s = self else { return }
            s.screenNotices.looked(CACurrentMediaTime())
            let topology = displayTopology()
            let prevTopology = s.displayTopologySeen
            let liveTopologyChanged = displayTopologyChanged(from: prevTopology, to: topology)
            if liveTopologyChanged {
                s.displayTopologySeen = topology
                markTopologyGate(prevTopology, topology)
            }
            let topologyChanged = s.pendingTopologyChange || liveTopologyChanged
            s.pendingTopologyChange = false
            // O(1) fast path for XDR brightness-fade notices when display topology, backing scale, and stage shapes
            // did not change at all.
            let shapes = displayShapes()
            let scale = max(s.window?.backingScaleFactor ?? 2, 1)
            let stageShapes = s.stages.isEmpty ? [] : s.stageIDs.map(stageShape)
            let stagesSteady = !s.stages.isEmpty || AppDelegate.deferStageForFullScreenLaunch
            if !topologyChanged, !s.displaysSeen.isEmpty, shapes == s.displaysSeen,
                abs(scale - s.lastBackingScale) <= 0.01,
                stageShapes == s.stageShapeSeen, !s.lidAway, stagesSteady, !s.isWaitingForStageScreens,
                !s.isWaitingForStageMove
            {
                s.syncDisplayLinkRate()
                offerRate()
                return
            }
            // This comes for many changes that leave the stage as it was (25 in one group); new streams
            // only when the stage itself changed and no stage-move/creation settle probe already owns restreamStage.
            s.updateBackingScale()
            s.syncDisplayLinkRate()
            s.screenChanged()
            if s.lidAway { s.nudgeLidBack() }
            let postStageShapes = s.stages.isEmpty ? [] : s.stageIDs.map(stageShape)
            if !s.stages.isEmpty, !s.systemAsleep, !lidClosed(), !s.stageIDs.contains(CGMainDisplayID()),
                hasRealDisplay(not: s.stageIDs), !s.isWaitingForStageMove, !s.isWaitingForStageScreens,
                postStageShapes != s.stageShapeSeen
            {
                s.restreamStage()
            }
            offerRate()
        }
        ownedNCObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let s = self else { return }
                s.invalidateRealScreenCache()
                // Only bump DisplayGate when online display topology or modes actually changed so 120 Hz XDR
                // brightness fades never starve launch or reopen full-screen transitions while real plug/unplug
                // events still enforce the full 2.6 s WindowServer quiet window.
                let topology = displayTopology()
                let prevTopology = s.displayTopologySeen
                if displayTopologyChanged(from: prevTopology, to: topology) {
                    s.displayTopologySeen = topology
                    s.pendingTopologyChange = true
                    markTopologyGate(prevTopology, topology)
                }
                guard let wait = s.screenNotices.wait(CACurrentMediaTime()) else { return }
                if wait > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: screenLook)
                } else {
                    screenLook()
                }
            })
        // a drop from another app onto a tile (draggingEntered)
        registerForDraggedTypes(Self.externalDraggedTypes)
        refresh()
        offerRate()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        directLast?.0.decrementUseCount()
        handWatchTimer?.cancel()
        handWatchTimer = nil
        shotCornerTimer?.cancel()
        shotCornerTimer = nil
        shotThumbnailTimer?.cancel()
        shotThumbnailTimer = nil
        foreignOverlayGraceWork?.cancel()
        foreignOverlayGraceWork = nil
        focusGrabberSettleWork?.cancel()
        focusGrabberSettleWork = nil
        fullScreenMenuTimer?.cancel()
        fullScreenMenuTimer = nil
        ownedTimers.forEach { $0.invalidate() }
        stopPeriodicTimers()
        restTimer?.invalidate()
        fastTimer?.invalidate()
        lookTimer?.invalidate()
        keyClock?.invalidate()
        windClock?.invalidate()
        toolbarDelay?.cancel()
        returnWork?.cancel()
        screenSettleWork?.cancel()
        lockStageWork?.cancel()
        lockStageWork = nil
        restreamCoalesceWork?.cancel()
        link?.invalidate()
        if frameTimerMade { frameTimer.cancel() }
        pressure?.cancel()
        hand?.stop()
        ownedMonitors.forEach { NSEvent.removeMonitor($0) }
        activeInputMonitors.forEach { NSEvent.removeMonitor($0) }
        ownedNCObservers.forEach { NotificationCenter.default.removeObserver($0) }
        ownedWSObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        ownedDistObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        if let o = mediaState.terminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
        }
        if mediaState.musicHeard {
            DistributedNotificationCenter.default().removeObserver(self)
            NowPlayingBridge.shared.stop()
        }
        for observer in watchers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }
    override var isOpaque: Bool { !glassOn }

    private func startPeriodicTimers() {
        if reportTimer == nil {
            let t = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.report() }
            t.tolerance = 0.2
            reportTimer = t
        }
        syncMediaTracking()
        if winTimer == nil {
            let t = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                if !Tile.quitting {
                    self?.lookWindows()
                    self?.peekSaver()
                }
            }
            t.tolerance = 0.4
            winTimer = t
        }
    }

    func startMediaTimerIfNeeded() {
        guard mediaTimer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self else { return }
            guard self.needsMediaTracking else {
                self.stopMediaTimer()
                return
            }
            self.lookMedia()
            // While CoreAudio SoundWatch is active and nothing is playing, back off the safety poll to 15 s
            // instead of waking the main thread every 2 s just to skip inside shouldSkipLookMedia().
            if self.soundWatch != nil, !self.mediaOn, !self.mediaAgain,
                !self.tiles.values.contains(where: { $0.media != .quiet }),
                self.appTracks.values.allSatisfy({ !$0.on })
            {
                timer.fireDate = Date(timeIntervalSinceNow: 15.0)
            }
        }
        t.tolerance = 0.4
        mediaTimer = t
    }

    func stopMediaTimer() {
        mediaTimer?.invalidate()
        mediaTimer = nil
    }

    var isMediaTimerActive: Bool { mediaTimer != nil }

    /// Pulls `mediaTimer` back to its 2 s active cadence when CoreAudio or playback onset fires.
    func wakeMediaTimer() {
        guard let t = mediaTimer, t.fireDate.timeIntervalSinceNow > 2.2 else { return }
        t.fireDate = Date(timeIntervalSinceNow: 2.0)
    }

    private func stopPeriodicTimers() {
        reportTimer?.invalidate()
        reportTimer = nil
        mediaTimer?.invalidate()
        mediaTimer = nil
        winTimer?.invalidate()
        winTimer = nil
    }

    /// Immediately releases a Space-swipe freeze on active user input, timer expiry, or Space landing, flushing any
    /// buffered tile frame when visible. Leaves `Tile.asleep` intact when idle (preserving `Tile.asleep == link.isPaused`),
    /// while waking when explicitly requested or when stream/camera work arrived during the freeze.
    func clearSwipeFreeze(wakeLink: Bool = false) {
        guard swipeFreezeUntil > 0 else { return }
        swipeFreezeUntil = 0
        if !outOfSight {
            _ = showPictures(tick: false)
        } else {
            Tile.lock.lock()
            Tile.hopping = false
            Tile.lock.unlock()
        }
        if wakeLink || (!outOfSight && (streamsCheckDue || fly != nil || steering != nil)) { wake() }
    }

    /// Caps an active Space-swipe freeze to `seconds` from now when fingers lift so fast 3-finger Space flicks stay
    /// frozen through WindowServer's slide animation while aborted swipes recover right as rubber-band settles.
    func shortenSwipeFreeze(to seconds: Double) {
        guard swipeFreezeUntil > 0 else { return }
        let delay = max(seconds, 0)
        let cap = CACurrentMediaTime() + delay
        guard cap < swipeFreezeUntil else { return }
        swipeFreezeUntil = cap
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.02) { [weak self] in
            guard let self, self.swipeFreezeUntil == cap else { return }
            self.clearSwipeFreeze()
        }
    }

    private var lastVideoScrollResetAt = 0.0

    /// Re-arms VideoPart after scrolling inside an audio tile so `t.videoPart` stays locked to the post-scroll player
    /// rect rather than a stale pre-scroll crop when entering full screen.
    private func noteVideoTileScrolled(_ t: Tile) {
        guard t.media == .audio, page?.id != t.id else { return }
        let now = CACurrentMediaTime()
        guard now - lastVideoScrollResetAt >= 0.4 else { return }
        lastVideoScrollResetAt = now
        Tile.lock.lock()
        if t.video.stableRounds > 0 || t.video.quietRounds >= 10 || !t.video.part.isNull {
            t.video.skip()
            t.videoGen &+= 1
            t.watched = true
        }
        Tile.lock.unlock()
    }

    /// Installs lightweight `.keyDown`, `.scrollWheel`, and global `.magnify` monitors only while the canvas is in
    /// sight so typing/scrolling stamp `Tile.noteDirectInput`, Space-swipe freezes clear immediately, and Overview
    /// pinch-to-zoom works without a prior click.
    private func syncActiveInputMonitors(active: Bool) {
        if active {
            guard activeInputMonitors.isEmpty else { return }
            let onInput: (NSEvent, Bool) -> Void = { [weak self] e, isGlobal in
                let isScroll = e.type == .scrollWheel
                let isMagnify = e.type == .magnify
                if isScroll, e.cgEvent?.getIntegerValueField(.eventSourceUserData) == CanvasView.pageScrollEventTag {
                    return
                }
                if isMagnify {
                    guard let s = self else { return }
                    let mouseLoc = NSEvent.mouseLocation
                    let sp = CGPoint(x: mouseLoc.x, y: mainTop() - mouseLoc.y)
                    let pt = s.viewPoint(sp)
                    if s.globalPinchActive {
                        if e.phase == .changed || e.phase == .ended || e.phase == .cancelled {
                            Tile.noteDirectInput(scroll: false)
                            s.clearSwipeFreeze()
                            s.handleMagnify(
                                magnification: e.magnification, phase: e.phase, timestamp: e.timestamp, at: pt)
                            if e.phase == .ended || e.phase == .cancelled { s.globalPinchActive = false }
                            return
                        }
                        s.globalPinchActive = false
                    }
                    let overWindow = s.window?.frame.contains(mouseLoc) == true && s.bounds.contains(pt)
                    let hit = overWindow ? s.underPointer(pt) : (.empty, nil)
                    let overAway = s.away != nil && hit.1 === s.away
                    let topmost =
                        overWindow
                        && (s.cachedTopWindowIsCanvas(at: mouseLoc)
                            ?? (s.window.map {
                                NSWindow.windowNumber(at: mouseLoc, belowWindowWithWindowNumber: 0) == $0.windowNumber
                            } ?? false))
                    let cursorOverCanvas = overWindow && topmost && hit.0 != .own && hit.0 != .bar
                    guard
                        Self.shouldInterceptGlobalPinch(
                            outOfSight: s.outOfSight,
                            onActiveSpace: s.window?.isOnActiveSpace == true,
                            appActive: NSApp.isActive,
                            familyFront: s.familyFront,
                            inside: s.inside != nil,
                            inFocusMode: s.full != nil,
                            inPageFull: s.page != nil,
                            inSplitFocus: s.splitPair != nil,
                            modalOpen: s.modal != nil,
                            popoverOrRename: s.newWindowPopover != nil || s.renaming != nil,
                            cursorOverCanvas: cursorOverCanvas,
                            cursorOverAwayTile: overAway)
                    else { return }
                    Tile.noteDirectInput(scroll: false)
                    s.clearSwipeFreeze()
                    if e.phase == .began {
                        s.globalPinchActive = true
                        if !s.lock.contains(.zoom) { NSApp.activate(ignoringOtherApps: true) }
                    }
                    s.handleMagnify(
                        magnification: e.magnification, phase: e.phase, timestamp: e.timestamp, at: pt)
                    return
                }
                Tile.noteDirectInput(scroll: isScroll, key: !isScroll)
                self?.clearSwipeFreeze()
                guard let s = self else { return }
                s.snapFocusReadingRateOnInput()
                if !isScroll {
                    if isReturnKeyCode(e.keyCode) { s.lastHand.noteReturn(e.timestamp) }
                    if e.keyCode == 53 { s.lastEscapeAt = e.timestamp }
                    let hasModCheck = !e.modifierFlags.intersection([.command, .control, .function]).isEmpty
                    if hasModCheck {
                        s.checkSystemAndShotKeysNow()
                    }
                    if Self.shouldTriggerShortcutStrayBurst(flags: e.modifierFlags, keyCode: e.keyCode) {
                        if !s.launching { s.scheduleShortcutStrayBurst() }
                    }
                    if s.inside == nil, s.keysTile != nil,
                        Self.isEmojiPickerChord(
                            flags: e.cgEvent?.flags ?? [],
                            spaceDown: e.keyCode == 49,
                            eDown: e.keyCode == 14)
                    {
                        for delay in [0.03, 0.12, 0.25] {
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak s] in
                                guard let s, s.inside == nil, s.keysTile != nil else { return }
                                s.lookMenus()
                            }
                        }
                    }
                }
                if let t = s.inside {
                    hand?.wakeFromInput()
                    if isScroll {
                        if e.phase == .mayBegin || e.phase == .began
                            || (e.phase.isEmpty && e.momentumPhase.isEmpty)
                        {
                            s.probeTopWindow(over: t, force: true)
                        }
                        s.noteVideoTileScrolled(t)
                        if isGlobal, s.splitPair != nil, s.linkedScrollEnabled,
                            e.cgEvent?.getIntegerValueField(.eventSourceUserData) != CanvasView.linkedScrollEventTag
                        {
                            _ = s.forwardLinkedScroll(
                                deltaY: e.scrollingDeltaY, from: t, precise: e.hasPreciseScrollingDeltas)
                        }
                        if s.link?.isPaused != false || CACurrentMediaTime() - s.lastTick > 0.05 {
                            s.refreshCursorShape()
                        }
                        s.wake()
                        s.wakeLookTimer()
                    }
                }
            }
            if let g = NSEvent.addGlobalMonitorForEvents(
                matching: [.keyDown, .scrollWheel, .magnify], handler: { onInput($0, true) })
            {
                activeInputMonitors.append(g)
            }
            if let l = NSEvent.addLocalMonitorForEvents(
                matching: [.keyDown, .scrollWheel],
                handler: { e in
                    onInput(e, false)
                    return e
                })
            {
                activeInputMonitors.append(l)
            }
        } else if !activeInputMonitors.isEmpty {
            activeInputMonitors.forEach { NSEvent.removeMonitor($0) }
            activeInputMonitors.removeAll()
        }
    }

    private func noteScreen() {
        guard let now = window?.screen?.uuid else { return }
        if movedByHand(from: onScreen, to: now, attached: NSScreen.screens.compactMap(\.uuid)) {
            UserDefaults.standard.set(now, forKey: "canvasScreen")
        }
        onScreen = now
    }

    /// Coalesces screen-change, backing-scale, and frame-size reactions into one debounced 0.55 s pass well clear
    /// of WindowServer's cross-display Space-move and MenuBarAgent fence windows, skipping work while out of sight.
    func scheduleScreenSettle(delay: Double = 0.55) {
        screenSettleWork?.cancel()
        screenSettleWork = nil
        if outOfSight || systemAsleep || sessionInactive || inLiveResize || enteringFullScreen {
            screenSettleNeeded = true
            return
        }
        screenSettleNeeded = false
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.screenSettleWork = nil
            guard !Tile.quitting, !self.outOfSight, !self.systemAsleep, !self.sessionInactive, !self.inLiveResize,
                !self.enteringFullScreen
            else {
                self.screenSettleNeeded = true
                return
            }
            let activeTile = self.full.flatMap { self.tiles[$0.id] } ?? self.viewed
            self.noteScreen()
            self.updateBackingScale()
            self.layoutZones()
            self.adaptToCurrentDisplay()
            self.syncDisplayLinkRate()
            self.steadyLight(now: self.window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
            if let sp = self.splitPair {
                self.layoutSplitPair(sp, animated: false)
            } else if self.renaming == nil, let t = activeTile, self.tiles[t.id] === t {
                self.refill(t)
            } else if self.renaming == nil, self.full == nil, self.fan == nil, self.fly == nil, self.steering == nil,
                !self.tiles.isEmpty, self.cam.scale > self.nearReach
            {
                let nextCam = self.adaptCamera(self.cam)
                if !nextCam.near(self.cam) {
                    self.cam = nextCam
                    self.apply()
                }
            }
            if self.fan != nil {
                self.refan()
            } else if self.nearShaded != nil {
                self.recenterShade()
            }
            self.layoutHeadBar()
            self.layoutToolbar()
            self.shapeMap()
            self.layoutShelf()
            self.layoutClock()
            self.layoutZen()
            self.layoutTransientOverlays()
            self.settled = false
            self.updateLOD(force: true)
            if Settings.shared.theme.bitmap, !lidClosed(), !self.stageIDs.contains(CGMainDisplayID()) {
                self.applyTheme(animated: false)
            }
        }
        screenSettleWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Caps both CADisplayLinks to the current screen's native refresh rate (30-120 Hz) so 30/60 Hz 4K monitors
    /// never tick faster than the display.
    func syncDisplayLinkRate() {
        let maxHz = effectiveMaxHz
        Tile.activeMaxHz = maxHz
        let hz = Float(max(min(maxHz, 120), 30))
        guard hz != lastLinkHz else { return }
        lastLinkHz = hz
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
        hand?.setPreferredRate(hz)
    }

    /// Exact top overlap (in CanvasView points) covered by macOS's revealed full-screen titlebar / menu-bar
    /// overlay windows (`NSToolbarFullScreenWindow`). Returns 0 outside full screen or while hidden.
    static func fullScreenTopRevealInset(
        windowFrame: CGRect,
        titlebarOverlays: [(frame: CGRect, alpha: CGFloat, visible: Bool)],
        fullScreen: Bool
    ) -> CGFloat {
        guard fullScreen, windowFrame.width > 0, windowFrame.height > 0 else { return 0 }
        var inset: CGFloat = 0
        for ov in titlebarOverlays where ov.visible && ov.alpha > 0.05 {
            guard ov.frame.width > 100, ov.frame.height > 4,
                ov.frame.maxX > windowFrame.minX, ov.frame.minX < windowFrame.maxX
            else { continue }
            let overlap = windowFrame.maxY - ov.frame.minY
            // Only count strips anchored near the top edge (never modal sheets or full-height windows).
            if overlap > 0, overlap <= 140, ov.frame.maxY >= windowFrame.maxY - 60 {
                inset = max(inset, overlap)
            }
        }
        return inset.rounded(.up)
    }

    /// Pure classifier for active external full-screen menu bar / Control Center strips from `CGWindowListCopyWindowInfo`
    /// when a browser (not Chukki) is frontmost in Focus/Split Mode and AppKit's `NSToolbarFullScreenWindow` is absent.
    /// Measures overlap strictly against `windowFrameTopDown.minY` (falling back to `screenFrameTopDown.minY`) so the
    /// permanent hardware notch strip (`Y = 0..33`) above a below-notch full-screen window (`Y = 33`) reports `0`.
    static func externalFullScreenMenuBarInset(
        screenFrameTopDown: CGRect,
        windowFrameTopDown: CGRect? = nil,
        windows: [[String: Any]],
        fullScreen: Bool
    ) -> CGFloat {
        guard fullScreen, screenFrameTopDown.width > 0, screenFrameTopDown.height > 0 else { return 0 }
        let targetTop = (windowFrameTopDown ?? screenFrameTopDown).minY
        var inset: CGFloat = 0
        for w in windows {
            guard let owner = w[kCGWindowOwnerName as String] as? String,
                owner == "Window Server" || owner == "ControlCenter" || owner == "Control Centre"
                    || owner == "MenuBarAgent",
                let layer = w[kCGWindowLayer as String] as? Int, layer >= 20,
                ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.05,
                let f = wsFrame(w),
                f.width >= screenFrameTopDown.width * 0.5,
                f.height >= 18, f.height <= 120,
                f.maxX > screenFrameTopDown.minX, f.minX < screenFrameTopDown.maxX,
                f.minY <= screenFrameTopDown.minY + 4
            else { continue }
            let overlap = f.maxY - targetTop
            if overlap > 0, overlap <= 140 {
                inset = max(inset, overlap)
            }
        }
        return inset.rounded(.up)
    }

    private func probeExternalFullScreenMenuBarIfNeeded(screen: NSScreen, animated: Bool) {
        let screenTopDown = flipY(screen.frame)
        let windowTopDown = window.map { flipY($0.frame) }
        let pointer = liveCursorLocation()
        let pointerNearTop =
            pointer.map { screenTopDown.contains($0) && ($0.y - screenTopDown.minY) <= 120 } ?? false
        guard pointerNearTop || externalFullScreenMenuReveal > 0 else { return }
        let now = CACurrentMediaTime()
        guard !externalFullScreenMenuProbing, now - externalFullScreenMenuProbeAt >= 0.12 else { return }
        externalFullScreenMenuProbing = true
        externalFullScreenMenuProbeAt = now
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []
            let extInset = Self.externalFullScreenMenuBarInset(
                screenFrameTopDown: screenTopDown, windowFrameTopDown: windowTopDown, windows: list, fullScreen: true)
            DispatchQueue.main.async {
                guard let self else { return }
                self.externalFullScreenMenuProbing = false
                guard abs(extInset - self.externalFullScreenMenuReveal) >= 1 else { return }
                self.externalFullScreenMenuReveal = extInset
                self.refreshFullScreenMenuReveal(animated: animated)
            }
        }
    }

    /// Reads in-process AppKit full-screen titlebar overlays (`NSToolbarFullScreenWindow`) with zero WindowServer IPC
    /// and augments with throttled off-main `CGWindowListCopyWindowInfo` detection when the pointer enters the top
    /// 120 pt in fullscreen while a browser is frontmost.
    func refreshFullScreenMenuReveal(animated: Bool = true) {
        guard let win = window else {
            externalFullScreenMenuReveal = 0
            if fullScreenMenuReveal != 0 {
                fullScreenMenuReveal = 0
                relayoutTopChromeForMenuReveal(animated: false)
            }
            return
        }
        let isFull = win.styleMask.contains(.fullScreen)
        let next: CGFloat
        if isFull {
            let overlays = NSApp.windows.compactMap { w -> (frame: CGRect, alpha: CGFloat, visible: Bool)? in
                guard w !== win, String(describing: type(of: w)).contains("FullScreen") else { return nil }
                return (frame: w.frame, alpha: w.alphaValue, visible: w.isVisible)
            }
            let inProcess = Self.fullScreenTopRevealInset(
                windowFrame: win.frame, titlebarOverlays: overlays, fullScreen: true)
            if inProcess > 0 { syncWindowBackdrop() }
            if let screen = win.screen {
                probeExternalFullScreenMenuBarIfNeeded(screen: screen, animated: animated)
            }
            next = max(inProcess, externalFullScreenMenuReveal)
        } else {
            externalFullScreenMenuReveal = 0
            next = 0
        }
        guard abs(next - fullScreenMenuReveal) >= 1 else { return }
        fullScreenMenuReveal = next
        relayoutTopChromeForMenuReveal(animated: animated)
    }

    /// Repositions every top-anchored HUD surface when `fullScreenMenuReveal` changes.
    func relayoutTopChromeForMenuReveal(animated: Bool) {
        if fullScreenMenuReveal > 0, dwellAt > 0 {
            dwellAt = 0
            dwellAnchorX = 0
            focusGrabber?.cancelDwell()
        }
        let apply = {
            self.syncFocusGrabber()
            self.layoutHeadBar()
            self.layoutFocusGrabber()
            self.layoutToolbar()
            self.layoutZen()
            self.shapeMap(settled: true)
            self.layoutClock()
            self.layoutFilterLensBar()
            self.layoutCaptureOverlays()
            self.layoutToastAndCoach()
            self.wipeCompareOverlay?.needsLayout = true
            self.wipeCompareOverlay?.layoutSubtreeIfNeeded()
            self.cutoutCropOverlay()?.needsLayout = true
            self.cutoutCropOverlay()?.layoutSubtreeIfNeeded()
        }
        guard animated, !calm else {
            apply()
            return
        }
        let prevOrigins: [(NSView, NSPoint)] = [
            toolbar, focusBar, focusGrabber, zenPill, map, recordingPill, filterLensBar,
        ].compactMap { v in v.map { ($0, $0.frame.origin) } }
        apply()
        var shifted: [(NSView, NSPoint, NSPoint)] = []
        for (v, old) in prevOrigins where !v.isHidden && v.alphaValue > 0.01 && v.frame.origin != old {
            shifted.append((v, old, v.frame.origin))
        }
        guard !shifted.isEmpty else { return }
        for (v, old, _) in shifted { v.setFrameOrigin(old) }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = Tokens.uiEaseOut
            for (v, _, target) in shifted { v.animator().setFrameOrigin(target) }
        }
    }

    /// Watches briefly (~8 Hz) while the user approaches the top edge or macOS's full-screen menu bar is revealed,
    /// self-cancelling to 0 timers at rest once the strip retracts.
    func armFullScreenMenuRevealWatch(for seconds: Double = 1.2) {
        let now = CACurrentMediaTime()
        fullScreenMenuWatchUntil = max(fullScreenMenuWatchUntil, now + seconds)
        guard fullScreenMenuTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(80), repeating: .milliseconds(120), leeway: .milliseconds(25))
        timer.setEventHandler { [weak self] in
            guard let self, !Tile.quitting, !self.systemAsleep, !self.sessionInactive,
                self.window?.styleMask.contains(.fullScreen) == true
            else {
                self?.fullScreenMenuTimer?.cancel()
                self?.fullScreenMenuTimer = nil
                return
            }
            self.refreshFullScreenMenuReveal(animated: true)
            if self.fullScreenMenuReveal <= 0, CACurrentMediaTime() >= self.fullScreenMenuWatchUntil {
                self.fullScreenMenuTimer?.cancel()
                self.fullScreenMenuTimer = nil
            }
        }
        fullScreenMenuTimer = timer
        timer.resume()
    }

    /// True when `screensDidWakeNotification` arrives while the screen is locked/screensaver without genuine human
    /// HID input (e.g. NotificationCenter `sleeping-note` ghost wakes). Keeping `systemAsleep` latched prevents
    /// virtual-display creation/moves behind the lock screen and avoids WindowServer's 28 s sleep-ack timeout.
    static func isGhostWakeWhileLocked(
        notificationName: Notification.Name,
        isLockedOrSaver: Bool,
        screenLocked: Bool,
        idleSeconds: Double,
        lidClosed: Bool,
        mainDisplayAsleep: Bool
    ) -> Bool {
        guard notificationName == NSWorkspace.screensDidWakeNotification,
            isLockedOrSaver || screenLocked
        else { return false }
        let genuineHuman = idleSeconds < 2.0 && !lidClosed && !mainDisplayAsleep
        return !genuineHuman
    }

    /// Handles macOS system sleep/screen/session/unlock wake notifications: marks `lookDue = true` unconditionally
    /// on non-plain-unlock wakes (even while out of sight so return-to-sight runs `refresh()`), keeps `systemAsleep`
    /// latched on locked ghost `screensDidWake` cycles, and schedules immediate `refresh()` and live stream recovery
    /// once hardware displays settle.
    func handleSystemWakeNotification(_ n: Notification, resetSilent: @escaping () -> Void = {}) {
        if n.name == NSWorkspace.sessionDidBecomeActiveNotification {
            sessionInactive = false
            if !isScreenLocked && !isScreenSaverActive { cancelLockStageTeardown() }
            watchLid()
        }
        if n.name.rawValue == "com.apple.screenIsUnlocked" {
            unlockAt = CACurrentMediaTime()
            isScreenLocked = false
            isScreenSaverActive = false
            cancelLockStageTeardown()
        } else if n.name.rawValue == "com.apple.screensaver.didstop" {
            isScreenSaverActive = false
            if !isScreenLocked && !sessionInactive { cancelLockStageTeardown() }
        }
        let isUnlockEvent =
            n.name.rawValue == "com.apple.screenIsUnlocked" || n.name.rawValue == "com.apple.screensaver.didstop"
        let isScreensWake = n.name == NSWorkspace.screensDidWakeNotification
        if isScreensWake {
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Tile.anyInput)
            let shut = lidClosed()
            let mainAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
            if Self.isGhostWakeWhileLocked(
                notificationName: n.name,
                isLockedOrSaver: isLockedOrSaver,
                screenLocked: screenLocked(),
                idleSeconds: idle,
                lidClosed: shut,
                mainDisplayAsleep: mainAsleep)
            {
                DisplayGate.markChanged(real: true)
                systemAsleep = true
                _ = syncVisibilityState()
                log(
                    "wake: ghost screensDidWake while locked (idle=\(String(format: "%.1f", idle))s), keeping systemAsleep latched"
                )
                return
            }
        }
        let isPlainUnlock = isUnlockEvent && !systemAsleep
        let wasAsleep = systemAsleep
        if !isPlainUnlock {
            // Always mark screensDidWakeNotification as a real hardware display change even when didWakeNotification
            // already cleared systemAsleep moments earlier.
            DisplayGate.markChanged(real: systemAsleep || isScreensWake)
            systemAsleep = false
            wokeAt = CACurrentMediaTime()
            lookDue = true
        }
        _ = syncVisibilityState()
        // Restart dead MultitouchSupport handles even if the screen is still locked at didWakeNotification;
        // ghost screensDidWake cycles already returned above and never touch hardware.
        if n.name == NSWorkspace.didWakeNotification || (wasAsleep && !isPlainUnlock) {
            restartFingersAfterWake(reason: n.name == NSWorkspace.didWakeNotification ? "wake" : "screens-wake")
        } else if n.name == NSWorkspace.screensDidWakeNotification
            || n.name == NSWorkspace.sessionDidBecomeActiveNotification
            || n.name.rawValue == "com.apple.screenIsUnlocked"
        {
            ensureFingersAlive(reason: n.name.rawValue)
        }
        if isLockedOrSaver || screenLocked() {
            if !systemAsleep {
                if lidAway {
                    // Human wake or lid open behind the lock screen pre-warms immediately; ghost wakes stay parked.
                    nudgeLidBack()
                } else if (isScreenLocked || isScreenSaverActive || sessionInactive), !stages.isEmpty,
                    !hasPendingLockStageTeardown
                {
                    scheduleLockStageTeardown()
                }
            }
            if n.name.rawValue == "com.apple.screenIsUnlocked", !isLockedOrSaver {
                // CGSession can lag briefly behind screenIsUnlocked; retry unlocked() once it clears.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, !Tile.quitting, !self.isLockedOrSaver, !screenLocked() else { return }
                    ensureFingersAlive(reason: "unlock")
                    if self.lidAway {
                        self.nudgeLidBack()
                    } else if self.picturesKept || !self.tucked.isEmpty {
                        self.unlocked()
                    }
                }
            }
            return
        }
        if lidAway {
            nudgeLidBack()
        } else {
            if n.name == NSWorkspace.sessionDidBecomeActiveNotification, !lidClosed() {
                scheduleMakeStageWhenQuiet()
            }
            ensureStagePlaces()
        }
        if n.name.rawValue == "com.apple.screenIsUnlocked" {
            unlocked()
        } else if !lidAway, !picturesKept, tucked.isEmpty {
            wasFrontBeforeLock = false
            lockedAt = 0
        }
        guard !wakePending else { return }  // an unlock sends up to 4 of these: one pass
        wakePending = true
        let initialDelay: Double = isPlainUnlock ? 0.08 : 1.0
        let wakeStartedAt = CACurrentMediaTime()
        DispatchQueue.main.asyncAfter(deadline: .now() + initialDelay) { [weak self] in
            guard let self else { return }
            self.wakePending = false
            resetSilent()
            for d in [0.0, 3.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                    guard let self, !Tile.quitting, !self.outOfSight, !self.sessionInactive,
                        !self.isLockedOrSaver, !screenLocked()
                    else { return }
                    guard !self.systemAsleep, !lidClosed(), hasRealDisplay(not: self.stageIDs),
                        !self.stageIDs.contains(CGMainDisplayID())
                    else {
                        return log(
                            "wake: \(n.name.rawValue), deferred until a real display is back (lid=\(lidClosed()))")
                    }
                    if d == 0.0 { self.refresh() }
                    self.ensureStagePlaces()
                    if d == 0.0 { self.restoreFocusAnchorIfNeeded(reactivate: false) }
                    // Skip redundant restreaming when `restreamStage` already refreshed streams moments ago.
                    if CACurrentMediaTime() - self.lastRestreamStageAt < 1.5 {
                        self.updateLOD(force: true)
                        self.streamsCheckDue = true
                        self.wake()
                        return
                    }
                    // Compute live `wanted` LODs (e.g. 120 FPS) BEFORE starting fresh streams so tiles boot once
                    // directly at their target rate instead of starting at stale 1 FPS and reconfiguring twice.
                    self.updateLOD(force: true)
                    let toWake = self.tiles.values.filter { t in
                        guard t.window != nil, !t.rests else { return false }
                        if d > 0 {
                            Tile.lock.lock()
                            let seen = t.lastPicture
                            Tile.lock.unlock()
                            // Skip the +3 s retry for tiles already delivering fresh frames since wake.
                            if seen >= wakeStartedAt && t.shown != nil && t.lod.res > 0 && t.paused != .stale {
                                return false
                            }
                        }
                        return t.paused == .stale || t.shown == nil || t.lod.res == 0
                    }
                    if !toWake.isEmpty {
                        log("wake: \(n.name.rawValue), new streams for \(toWake.count) stale/rested windows")
                    }
                    toWake.forEach {
                        $0.restreams = 0
                        let target = $0.wanted.res > 0 && $0.wanted.fps > 0 ? $0.wanted : $0.lod
                        if target.res > 0, target.fps > 0 { $0.setLOD(target, fresh: true) }
                    }
                    if let p = self.pip, p.shown == nil || p.lod.res == 0,
                        !self.miniClosed.contains(p.id), self.mini?.tile === p
                    {
                        p.restreams = 0
                        let target =
                            p.lod.res > 0 && p.lod.fps > 0
                            ? p.lod : LOD(res: self.miniLOD(p).res, fps: min(stageHz, 60))
                        if target.res > 0, target.fps > 0 { p.setLOD(target, fresh: true) }
                    }
                    self.streamsCheckDue = true
                    self.wake()
                }
            }
        }
    }

    /// True when hardware displays are ready for immediate LOD/link resume on visibility return; false during the
    /// 1 s post-sleep settle window, clamshell DisplayGate hold, or when only a virtual stage display is online.
    static func displaysReadyForResume(
        wokeAgo: Double, lidClosed: Bool, outside: Bool, displayQuiet: Double, hasReal: Bool, stageIsMain: Bool
    ) -> Bool {
        wokeAgo >= 1.0
            && !lidHolds(closed: lidClosed, outside: outside, quiet: displayQuiet)
            && hasReal
            && !stageIsMain
    }

    /// Keeps Debug Mode's 2 s full `SystemLoad` sampler and 200 ms watchdog parked whenever the canvas is away or
    /// the hidden stage display is down behind a closed/tilted lid (`lidAway`).
    func syncPerfOutOfSight() {
        Perf.shared.setOutOfSight(
            outOfSight || NSApp.isHidden || systemAsleep || lidAway || sessionInactive || isLockedOrSaver)
    }

    /// Defers heavy Space-return IPC (`refresh`, `lookMedia`, `screenSettle`) while the user is actively
    /// scrolling, clicking, or animating, capped at `maxDefer` (2.0 s) so background reconciliation never starves.
    static func shouldDeferSpaceReturnIPC(
        recentScroll: Bool, recentDirectInput: Bool, inMotion: Bool, deferredSoFar: Double, maxDefer: Double = 2.0
    ) -> Bool {
        (recentScroll || recentDirectInput || inMotion) && deferredSoFar < maxDefer
    }

    /// Cancels any active overlay or canvas-chrome drag when the app resigns active, hides, or leaves sight.
    func cancelAllOverlayDrags() {
        mini?.cancelDrag()
        playBar?.cancelDrag()
        cancelZoneDrag()
        cancelSplitSeamDrag()
        cancelPageCutoutDrags()
        cancelWipeCompareDrag()
        cancelContextDrag()
    }

    /// Pure gate for MultitouchSupport callbacks so `inside` updates and `syncVisibilityState()` share one rule.
    static func shouldEnableCanvasTouch(
        outOfSight: Bool, appHidden: Bool, systemAsleep: Bool, sessionInactive: Bool,
        lockedOrSaver: Bool, hasInside: Bool
    ) -> Bool {
        let away = outOfSight || appHidden || systemAsleep || sessionInactive || lockedOrSaver
        return !systemAsleep && !sessionInactive && !lockedOrSaver && (!away || hasInside)
    }

    func syncCanvasTouchActive() {
        setCanvasTouchActive(
            Self.shouldEnableCanvasTouch(
                outOfSight: outOfSight, appHidden: NSApp.isHidden, systemAsleep: systemAsleep,
                sessionInactive: sessionInactive, lockedOrSaver: isLockedOrSaver, hasInside: inside != nil))
    }

    /// Suspends non-essential timers, display links, glass blur sampling, touch callbacks, and Debug Mode probes while
    /// the canvas is out of sight, and restores everything immediately upon return. Returns true when transitioning
    /// from suspended to visible so callers avoid running duplicate LOD passes.
    @discardableResult
    func syncVisibilityState() -> Bool {
        let away = outOfSight || NSApp.isHidden || systemAsleep || sessionInactive || isLockedOrSaver
        syncPerfOutOfSight()
        syncCanvasTouchActive()
        setCanvasMediaAway(away)
        NowPlayingBridge.shared.setSuspended(away)
        syncActiveInputMonitors(active: !away)
        quitHeld()
        if away {
            cancelAllOverlayDrags()
            releaseCachedSplitSeamIfIdle()
            globalPinchActive = false
            quietResumeGen &+= 1
            returnWork?.cancel()
            returnWork = nil
            if screenSettleWork != nil {
                screenSettleWork?.cancel()
                screenSettleWork = nil
                screenSettleNeeded = true
            }
            stopHandWatch()
            guard !suspendedAway else { return false }
            suspendedAway = true
            streamsCheckDue = false
            link?.isPaused = true
            lastTick = 0
            frameDue = false
            idle = 4
            Tile.lock.lock()
            Tile.asleep = true
            Tile.lock.unlock()
            _ = Backgrounds.stopParallaxSpring()
            SoundFX.suspendForAway()
            cancelMediaOnsetBursts()
            playBar?.hear()
            syncKeyClock()
            timeClock.setPaused(true)
            zenPill?.stopPulse()
            // Keep NSGlassEffectView layers visible while out-of-sight so Space swipes back into Chukki never pop in
            // missing bars; only pause NSVisualEffectView blur sampling and already-faded glass bars.
            for v in [
                toolbar, map, playBar, zenPill, focusBar, pickBar, toast, launchPill, firstRunHint, filterLensBar,
                captureCard, recordingPill,
            ] as [NSView?] {
                setGlassActive(v, false, allowHideLayer: false)
            }
            stopPeriodicTimers()
            if inside == nil || systemAsleep {
                lookTimer?.invalidate()
                lookTimer = nil
            }
            return false
        } else {
            let wasSuspended = suspendedAway
            suspendedAway = false
            clearSwipeFreeze()
            if lookTimer == nil { lookTimer = startLooks() }
            syncDisplayLinkRate()
            guard wasSuspended else {
                startPeriodicTimers()
                return false
            }
            // Immediate (+0 ms): lightweight visual resume + anchor/visible LOD so Space landing never stalls on IPC.
            fadeBars()
            if headUp { setGlassActive(focusBar, true) }
            for v in [pickBar, toast, launchPill, firstRunHint, filterLensBar, captureCard, recordingPill] as [NSView?]
            {
                if let v, !v.isHidden, v.alphaValue > 0.01 { setGlassActive(v, true, allowHideLayer: false) }
            }
            layoutClock()
            syncZenStatus()
            playBar?.hear()
            syncKeyClock()
            quietResumeGen &+= 1
            let now = CACurrentMediaTime()
            let lidIsClosed = lidClosed()
            let hasOutside = outsideScreen()
            let displaysReady = Self.displaysReadyForResume(
                wokeAgo: now - wokeAt,
                lidClosed: lidIsClosed,
                outside: hasOutside,
                displayQuiet: now - DisplayGate.lastChange,
                hasReal: hasRealDisplay(not: stageIDs),
                stageIsMain: stageIDs.contains(CGMainDisplayID()))
            if window?.isOnActiveSpace != false {
                if displaysReady {
                    ensureStagePlaces()
                    updateLOD(force: true)
                    streamsCheckDue = true
                    wake()
                } else if !lidIsClosed || hasOutside {
                    // Clamshell Space return or wake inside DisplayGate/wokeAt window: retry once displays settle so
                    // tiles never remain lidded at 0 FPS while still honoring display-freeze safety gates.
                    let myGen = quietResumeGen
                    let wakeWait = max(0, 1.0 - (now - wokeAt))
                    let resumeDisplays: () -> Void = { [weak self] in
                        guard let self, self.quietResumeGen == myGen,
                            !self.outOfSight, !NSApp.isHidden, !self.systemAsleep, !Tile.quitting,
                            self.window?.isOnActiveSpace != false,
                            hasRealDisplay(not: self.stageIDs), !self.stageIDs.contains(CGMainDisplayID()),
                            !lidClosed() || outsideScreen()
                        else { return }
                        self.ensureStagePlaces()
                        self.updateLOD(force: true)
                        self.streamsCheckDue = true
                        self.wake()
                    }
                    if wakeWait > 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + wakeWait + 0.05) {
                            DisplayGate.whenQuiet(resumeDisplays)
                        }
                    } else {
                        DisplayGate.whenQuiet(resumeDisplays)
                    }
                }
            }
            // Deferred (+250 ms): resume cheap timers/stage immediately; defer heavy IPC while actively scrolling.
            returnWork?.cancel()
            let myGen = quietResumeGen
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.outOfSight, !NSApp.isHidden, !self.systemAsleep, !Tile.quitting,
                    self.quietResumeGen == myGen
                else { return }
                self.returnWork = nil
                self.startPeriodicTimers()
                self.checkState()
                self.ensureStagePlaces()
                self.runHeavyReturnIPC(gen: myGen, deferredSoFar: 0)
            }
            returnWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            return true
        }
    }

    private func runHeavyReturnIPC(gen: UInt64, deferredSoFar: Double) {
        guard !outOfSight, !NSApp.isHidden, !systemAsleep, !Tile.quitting, quietResumeGen == gen else { return }
        let deferNow = Self.shouldDeferSpaceReturnIPC(
            recentScroll: Tile.recentScroll(within: 0.5),
            recentDirectInput: Tile.recentDirectInput(within: 0.35),
            inMotion: fly != nil || steering != nil || drag != nil,
            deferredSoFar: deferredSoFar)
        if deferNow {
            let retry = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.returnWork = nil
                self.runHeavyReturnIPC(gen: gen, deferredSoFar: deferredSoFar + 0.45)
            }
            returnWork = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: retry)
            return
        }
        NativeMusicBridge.shared.flushPendingArtwork()
        lookMedia(force: true)
        if lookDue || CACurrentMediaTime() - lookedAt > 2 { refresh() }
        if screenSettleNeeded { scheduleScreenSettle(delay: 0.3) }
        if deferredSetLive {
            deferredSetLive = false
            adaptToCurrentDisplay()
            setLive()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        if themeDeferredUntilWindow {
            themeDeferredUntilWindow = false
            applyTheme(animated: false)
        } else if Settings.shared.theme.isDesktop {
            layoutDesk()
        }
        updateBackingScale()
        syncDisplayLinkRate()
        syncVisibilityState()
    }
    /// Text and the browsers' icons follow the screen's scale. The marks keep their own (Chrome.markScale).
    func updateBackingScale(_ to: CGFloat? = nil) {
        let scale = max(to ?? window?.backingScaleFactor ?? 2, 1)
        // Skip redundant scale passes (e.g. XDR brightness notices) so cursor bitmaps stay cached.
        guard abs(scale - lastBackingScale) > 0.01 else { return }
        lastBackingScale = scale
        cursor.contentsScale = scale
        hand?.setBackingScale(scale)
        timeClock.setBackingScale(scale)
        mapTitle.contentsScale = scale
        mapZoom.contentsScale = scale
        for l in guideLabels { l.contentsScale = scale }
        for t in tiles.values {
            t.keyText.contentsScale = scale
            t.label.contentsScale = scale
            t.browserMark.contentsScale = scale
            t.monoText.contentsScale = scale
            t.recBadgeText.contentsScale = scale
            for c in [t.badge, t.opener] { c?.sublayers?.last?.contentsScale = scale }  // the text
        }
        invalidateCursorShapeCache()
    }
    override var acceptsFirstResponder: Bool { true }
    // Chrome is often the active app: a click on the canvas must still count. macOS brings this app to the
    // front about 38 ms after the press (26 ms of main thread); shouldDelayWindowOrdering with
    // preventWindowOrdering did not stop it (27 of 27 presses).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: stored state that the extensions use (grid, tile names, places)
    let texHost = CALayer()  // a texture theme's tiles (Backgrounds.putTexture)
    let glow = CAGradientLayer(), wideGlow = CAGradientLayer(), gridHost = CALayer(), gridRows = CAReplicatorLayer(),
        gridRow = CAReplicatorLayer(), gridCell = CALayer()
    var rippleHost: CALayer?, rippleCam = Camera()  // the ripple that runs, the view it started in
    var gridP: CGFloat = -1, gridStep = -1, gridPictures: [Int: CGImage] = [:]
    // The theme (Backgrounds.swift): the background group, a bitmap theme's picture and its size key,
    // the depth vignette, the ink of the app's text.
    let bg = CALayer(), backdrop = CALayer(), vignette = CAGradientLayer()
    /// The window is see-through now (layGlass); on its way into full screen or there; how dark the glass must be for its
    /// text (Backgrounds.veil).
    var glassOn = false
    var filling = false { didSet { layGlass() } }
    var enteringFullScreen = false
    var launchSneakDeferred = false
    var glassVeil: CGFloat = 0
    var refilled: (id: CGWindowID, view: Camera)?  // refill
    var picture: CGImage?, picKey: String?, picWanted: String?, wallGen = 0,
        wallSeen: (url: URL?, at: Double, look: NSAppearance.Name?) = (nil, 0, nil),
        shownLook: String?,
        ink = NSColor.white, dipped = false, pourAt: CGPoint?, tileEdge: CGFloat = 0
    // P4 (Guides, Layouts, TileChrome): the drag going on, the strip under the pointer, the focus ring, the
    // guide overlay and its pool, tile colours, the shadow's strength.
    var savedAt = started  // showSaved ran: at launch, or when the permissions came
    var hotNow = false  // a hot key is being answered (aimed)
    var drag: Drag?, hovered: Tile?, demo = false, closeMark: Any?, headMarks: [String: Any] = [:],
        ringWidth: CGFloat = 1.5  // demo: do=menu shows its menu and takes shot.request itself (WebTest.swift)
    let ring = CALayer(), guideLayer = CALayer()
    var guideLines: [CALayer] = [], guideLabels: [CATextLayer] = []
    var tileColours: [String: String] = UserDefaults.standard.dictionary(forKey: "colours") as? [String: String] ?? [:]
    var shadowRest: Float = 0.6, shadowLift: Float = 1  // 0.45 and 0.75 of the bitmap's 0.75; Paper 0.24 and 0.30
    var gridLook: (style: GridStyle, color: NSColor, minor: CGFloat, major: CGFloat) = (.dots, .white, 0.16, 0.24)
    // Your own name for a tile: double-click its name strip, type, press Return (Escape keeps the old name;
    // empty gives the page's title back). A name equal to the page's title is no name, so it is dropped as
    // read. ponytail: names are kept by window number, which restarts with the Mac; names of gone windows drop
    // at each save.
    var tileNames: [String: String] = {
        let n = UserDefaults.standard.dictionary(forKey: "names") as? [String: String] ?? [:]
        let t = UserDefaults.standard.dictionary(forKey: "titles") as? [String: String] ?? [:]
        return n.filter { k, v in t[k].map { !$0.hasPrefix(v) } ?? true }
    }()
    var thrown: (from: Camera, to: Camera, dt: Double)?  // flung, glide
    var stageAlone = false  // the stage is the main display (lid closed): a look in 3 s is on its way (layoutStage)
    var stageMain = false  // a hidden display is the main one: no stream starts (streamsRest)
    var renaming: NSTextField?, namingSoon = false, headerClicked: Tile?
    var
        resizing:
            (
                tile: Tile, anchor: CGPoint, dx: CGFloat, dy: CGFloat, before: [CGWindowID: CGPoint],
                zooms: [CGWindowID: CGFloat], grab: CGPoint
            )?,
        // Sizes.swift; resizeEdge: the edge the resize last snapped to (its tick)
        resizeEdge: CGPoint?, shrunk: CGSize?, cornerShown = false
    /// Where each window is on the canvas, and the view, kept for the next start of this app. ponytail: kept by
    /// window number. Numbers start again when the Mac restarts; a stale entry then puts one new tile at an old
    /// spot.
    var savedPlaces: [String: [Double]] =
        UserDefaults.standard.dictionary(forKey: "places") as? [String: [Double]] ?? [:]
    // State for stacks (Stacks.swift, Loader.swift). piles: window numbers, top card first, kept in "stacks" at
    // each change. fan: the pile laid out side by side. target: the tile a drag would stack onto. picked: the
    // tile pickRing marks (that target, or the fan's pick). loaders: placeholders. asking: the one for the new
    // window you asked for.
    var piles: [[CGWindowID]] = ((UserDefaults.standard.array(forKey: "stacks") as? [[Int]]) ?? []).map {
        $0.compactMap { CGWindowID(exactly: $0) }
    }.filter { $0.count > 1 }
        // A bad "stacks" value (negative, too big, a pile under 2 cards) is dropped, so it is not a crash at every
        // launch.
    {
        didSet {
            rebuildPileLookup()
            if piles != oldValue { UserDefaults.standard.set(piles.map { $0.map { Int($0) } }, forKey: "stacks") }
        }
    }
    /// The stacks whose two cards lie side by side (SplitFocus.swift), kept in "splits".
    var splits = SplitPair.kept() {
        didSet { if splits != oldValue { SplitPair.keep(splits) } }
    }
    // An open fan owns the stage (Stacks.swift)
    var fan: Fan? { didSet { if (fan == nil) != (oldValue == nil) { dimOthers(fan) } } }
    // the peek of a stack (Stacks.swift)
    let dropBar = DropBar(), swapGhost = CALayer(), ghostSeam = CALayer()
    var cells: [CGWindowID: (cell: CGRect, at: CGRect)] = [:]  // the places the last swaps gave (Swap.swift)
    var target: Tile?, picked: Tile?, stackMark: Any?, peekFor: Tile?, peeked: Tile?
    // a window a stack shows at another scale than its own: your scale, and the one it was shown at (ownZoom)
    var fitted: [CGWindowID: (own: CGFloat, fit: CGFloat)] = [:]
    let shade = CALayer(), haze = CALayer(), tint = CALayer()  // behind an open stack (Stacks.swift, showShade)
    var openerOn: Tile?
    var openerDown: Tile? {  // the stack whose handle is under the pointer; the one you press
        get { pressMode.opener }
        set {
            if let t = newValue {
                pressMode = .opener(t)
            } else if case .opener = pressMode {
                pressMode = .idle
            }
        }
    }
    // halo: around the window under your pointer (TileChrome.swift, pointed)
    let pickRing = CALayer(), halo = CALayer()
    weak var haloed: Tile?
    var chosen: Set<CGWindowID> = [], pickBar: NSView?,
        pickBarState: (sig: String, label: NSTextField, close: Press)?, pickHapticAt: Double = 0,
        // the selection (Picks.swift); box: a drag over empty canvas, from: in the world
        box: (layer: CALayer, from: CGPoint, was: Set<CGWindowID>, flips: Bool)?
    var loaders: [Tile] = [], asking: Tile?,
        lastAsk: (browserID: String, profile: String?, incognito: Bool, spot: CGPoint, app: URL?)?,
        toast: NSView?, toastActs = false  // toastActs: the toast has a button that Return presses
    // Launch restore & calm pre-live ("waking") state: keyed by ObjectIdentifier(t) to avoid mutating Tile.swift,
    // cleaned up on finishWaking / dropLayers / forget.
    var wakingTiles: Set<ObjectIdentifier> = []
    var launchPill: LaunchPill?  // LaunchPill.swift: how many of them are live
    var firstRunHint: FirstRunHintPill?  // LaunchPill.swift: dismissible first-run help pill
    var captureCard: CaptureCardOverlay?  // TileCapture.swift: floating preview/save card
    var recordingPill: CaptureRecordingPill?  // TileCapture.swift: top-center recording controls
    var activeVideoRecorder: TileVideoRecorder?  // TileCapture.swift: nil when idle (0% overhead)
    /// The windows whose contents are hidden, by window number, as the names and colours (Conceal.swift).
    var concealed = Set(UserDefaults.standard.stringArray(forKey: "concealed") ?? []) {
        didSet { if concealed != oldValue { UserDefaults.standard.set(Array(concealed), forKey: "concealed") } }
    }
    var launchMeta: [String: LaunchMeta] = CanvasView.loadLaunchMeta()
    var launchCameraLocked = false
    var userTouchedCamera = false
    var launchClickTarget: (id: CGWindowID, u: CGFloat, v: CGFloat, at: Double)?
    let launchRing = CALayer()
    weak var launchRingTile: Tile?
    var savedLoaderHidden: Set<ObjectIdentifier> = []
    var savedLoaderFitted: [ObjectIdentifier: (own: CGFloat, fit: CGFloat)] = [:]
    // each tile's display name, for the launch placeholders
    var tileTitles: [String: String] = UserDefaults.standard.dictionary(forKey: "titles") as? [String: String] ?? [:]
    // State for Switcher, ShortcutSheet, AppStates and Toast. lens: holds the world; a modal surface scales it
    // to 0.985, the camera never sets it. modal: the panel over the backdrop. history: the windows you worked
    // in; historyMove: a step through it is no new entry.
    let lens = CALayer()
    // modalAt: when it opened (updateLOD)
    var modal: (kind: ModalKind, backdrop: Backdrop, panel: NSView, top: CGFloat?)?, modalAt = 0.0, switcher: Switcher?,
        scenesPanel: ScenesPanel?, closeConfirm: CloseConfirmController?, closeProbeSeq: UInt64 = 0,
        closeProbes: [UInt64: Set<CGWindowID>] = [:], newWindowPopover: NewWindowPopoverView?
    weak var newWindowPreviousResponder: NSResponder?
    weak var tour: OnboardingModel?  // open: the four-finger tap and the hot keys are its own (Onboarding.swift)
    var issueSession: IssueReportSession?  // deleted automatically when the Report Issue sheet closes
    /// Tracks a Safari/browser tile whose Touch ID or password unlock prompt (coreautha/SecurityAgent) took focus,
    /// so Chukki stays out of the way during unlock and smoothly returns to the tile once authenticated.
    var authReturn: (tile: Tile, at: Double)?
    var splitPair: SplitPair? {
        get { splitState.pair }
        set { splitState.pair = newValue }
    }
    var splitSeam: SplitSeamView? {
        get { splitState.seam }
        set { splitState.seam = newValue }
    }
    var history = History(), historyMove = false, coach: NSView?, toolButtons: [Press] = []
    // the Arrange button's click
    var lastLayout = Layout(rawValue: Settings.shared.string(.lastLayout)) ?? .fill
    // App states: the grant at this run's start, a look forced by do=state, the card on screen, the workspace
    // that failed twice, Chrome that did not start in 10 s.
    let screenAtLaunch = CGPreflightScreenCaptureAccess()
    var stageManagerSeen = false  // you dismissed its toast: not again until it is turned on again
    // Stage Manager came on while the app runs: its toast stays, and comes back when another one goes
    // (watchStageManager)
    var stageManagerCame = false
    var forcedState: AppState? {
        get { appCardState.forced }
        set { appCardState.forced = newValue }
    }
    var shownState: AppState {
        get { appCardState.shown }
        set { appCardState.shown = newValue }
    }
    var shownCard: String {
        get { appCardState.card }
        set { appCardState.card = newValue }
    }
    var stateView: NSView? {
        get { appCardState.view }
        set { appCardState.view = newValue }
    }
    var stageFailed: Bool {
        get { appCardState.stageFailed }
        set { appCardState.stageFailed = newValue }
    }
    var chromeLate: Bool {
        get { appCardState.chromeLate }
        set { appCardState.chromeLate = newValue }
    }
    var firstRunClosed = false, firstRunAsked = false, grantViews: [(button: NSButton, check: NSImageView)] = []
    // VoiceOver's element for each window (made once per tile, CanvasView+Map.swift); the view before a
    // new-window ask, rolled back if Chrome says no (Loader.swift); the pile offset the piles were last laid
    // out with (Stacks.swift: it follows the zoom, at rest).
    var axItems: [CGWindowID: AXItem] = [:], askedFrom: (tile: Tile, from: Camera, to: Camera)?, pileStep: CGFloat = 24
}
