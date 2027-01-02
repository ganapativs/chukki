// Tile: one Chrome window on the canvas and its capture stream.
import AppKit
import ScreenCaptureKit
import os

/// Why a tile shows its last picture and no live one. One at a time; a click on it does what the strip says (wakeUp).
enum Paused: String {
    case stale, minimized, shared, concealed
    var says: String? {
        switch self {
        case .stale: Copy.Strip.paused
        case .minimized: Copy.Strip.minimized
        case .shared, .concealed: nil
        }
    }  // shared: the leaf says it (Saver.swift); concealed: the frost does (Conceal.swift)
}
/// What Chrome's tab strip says of the window's sound. says: the words for it, none when quiet.
enum Media: String {
    case quiet, audio, recording
    var says: String {
        switch self {
        case .quiet: ""
        case .audio: Copy.Strip.audio
        case .recording: Copy.Strip.recording
        }
    }
}

/// Cached crisp snapshot of a tile at a known layout size (canvas or Focus) for zero-flicker optimistic morphs.
struct TileSnap {
    let image: Any  // an IOSurface, or a CGImage: what a layer takes as its contents
    let px: (w: Int, h: Int)
    let size: CGSize
    let title: String
    let appName: String?
    let at: Double
}

/// Active optimistic morph holding a target-size snapshot until Blink commits the real reflowed frame.
struct MorphHold {
    let gen: Int
    let target: CGSize
    let snap: Any?
    let expanding: Bool
    var firstSig: [UInt8]?
    let at: Double
    var last: Any?  // the window's newest real picture, which waits: a hold you end early goes back to it
    /// What you see is a cut of the old picture, not a saved one of the new size (holdPart).
    var part = false
}

extension IOSurface {
    /// Locks it to be read and gives its pixels; the caller unlocks. nil: it is not locked. A lock that went well is not
    /// enough: 1 s after a wake macOS gave a picture with no memory behind it, address 0, and reading it ended the app.
    func lockedPixels() -> UnsafeMutablePointer<UInt8>? {
        guard lock(options: .readOnly, seed: nil) == kIOReturnSuccess else { return nil }
        // Apple's header says it is never nil, so ask the number
        if let p = UnsafeMutableRawPointer(bitPattern: UInt(bitPattern: baseAddress)) {
            return p.assumingMemoryBound(to: UInt8.self)
        }
        unlock(options: .readOnly, seed: nil)
        return nil
    }
}

final class Tile: NSObject, SCStreamOutput {
    static let queue = DispatchQueue(label: "chukki.capture", qos: .userInitiated)
    // App-level stream barrier queue (Equalizer, NativeMeter, Quit, Lid); per-tile setupQueue prevents 1 s
    // startCapture waits on background tiles from head-of-line blocking the focused tile, while startQueue
    // serializes brand-new SCStream.startCapture() creation so replayd never receives concurrent sharing-session starts.
    static let setup = DispatchQueue(label: "chukki.streams", qos: .userInitiated)
    static let startQueue = DispatchQueue(label: "chukki.streams.start", qos: .userInitiated)
    /// Timestamp of the latest Space switch (`activeSpaceDidChangeNotification`), thread-safe under `Tile.lock`.
    private static var _lastSpaceChangeAt = -99.0
    static var lastSpaceChangeAt: Double {
        get {
            Tile.lock.lock()
            defer { Tile.lock.unlock() }
            return _lastSpaceChangeAt
        }
        set {
            Tile.lock.lock()
            _lastSpaceChangeAt = newValue
            Tile.lock.unlock()
        }
    }
    private lazy var fastCaptureQueue = DispatchQueue(label: "chukki.capture.fast.\(id)", qos: .userInteractive)
    private let setupQueue: DispatchQueue
    private let captureStateLock = NSLock()
    private var streamIsPart = false  // under Tile.lock: true when current stream captures a stage display part
    private var retiringIsPart = false  // under Tile.lock: pairs with retiring stream across transitions
    private var captureResetGen: UInt64 = 0  // under Tile.lock: bumped by rest() so main never locks captureStateLock
    private var appliedResetGen: UInt64 = 0  // captureStateLock: last captureResetGen applied on capture queue
    // Hard cap well below macOS replayd's ~25-stream cliff so 100s of Chrome windows never break system capture.
    static let maxLiveStreams = 16
    static var activeStreams = 0  // under Tile.lock: streams currently running across all tiles
    /// Current screen's effective capture ceiling (e.g. 60 Hz when Chukki sits on a 60 Hz 4K external monitor beside
    /// a 120 Hz MacBook); kept in sync with `CanvasView.effectiveMaxHz` and guarded by `Tile.lock` for background reads.
    private static var _activeMaxHz = stageHz
    static var activeMaxHz: Int {
        get {
            Tile.lock.lock()
            defer { Tile.lock.unlock() }
            return _activeMaxHz
        }
        set {
            Tile.lock.lock()
            _activeMaxHz = max(newValue, 1)
            Tile.lock.unlock()
        }
    }
    /// Active display's capture pixel scale (`CanvasView.tileCaptureScale`), clamped to `currentStageScale` in
    /// `setLOD` so a 1x external monitor beside a 2x Retina MacBook never captures 4x wasted pixels.
    private static var _captureScale: CGFloat?
    static var captureScale: CGFloat {
        get {
            Tile.lock.lock()
            defer { Tile.lock.unlock() }
            return _captureScale ?? CGFloat(currentStageScale)
        }
        set {
            Tile.lock.lock()
            _captureScale = max(1, newValue)
            Tile.lock.unlock()
        }
    }
    static var onStreamSlotFreed: (() -> Void)?  // main thread: wakes deferred tiles when a live stream ends
    static var isSystemAsleep: (() -> Bool)?  // main thread: blocks stream churn while entering sleep
    static var isOutOfSight: (() -> Bool)?  // main thread: blocks deferred fresh stream starts after leaving Space
    static var onDirectStats: ((CGWindowID) -> Void)?  // main thread: flushes direct Metal fast-path telemetry
    static var onMiniCropFrame: ((CGWindowID, IOSurface) -> Void)?  // main thread: delivers off-screen MiniPlayer crop
    // Main thread: hands off direct Metal before Exposé CGImage freeze and syncs MiniPlayer after freeze.
    static var onExposeBeforeFreeze: ((Tile) -> Void)?
    static var onExposeFrozen: ((Tile, CGImage) -> Void)?
    private static let exposeQueue = DispatchQueue(
        label: "chukki.expose", qos: .userInitiated, attributes: .concurrent)
    var stripDirty = false  // viewport-culled zoom skipped this tile's strip; reconciled on pan-in or rest
    var stripIconsDirty = false  // mid-motion zoom hid left strip icons; reconciled by layoutStrip at rest
    // Consecutive quiet 1 s report ticks after overview animation before re-promoting a lowered tile to 1.0x.
    var overviewQuietTicks = 0
    var overviewMovedRecently = false
    /// Normalized video sub-rect (0...1, y down) captured via SCStream sourceRect when this tile is off-screen in MiniPlayer.
    var miniCrop: CGRect?
    private var shownMiniCrop: CGRect?  // main thread: miniCrop currently applied to stream
    var miniCropDue: Bool {
        let grown = part != nil && reach != nil && window?.owningApplication != nil
        let active = part != nil && !grown ? miniCrop : nil
        return active != shownMiniCrop
    }
    // Under Tile.lock: expected cropped MiniPlayer dimensions, trailing crop dimensions to drop during async
    // uncrop reconfig, newest pending surface, and coalesced main hop flag.
    private var miniCropTarget: (w: Int, h: Int)?
    private var staleMiniCropTarget: (w: Int, h: Int)?
    private var miniCropPending: IOSurface?
    private var miniCropHopping = false
    #if HOOKS
        var testForceActiveStream = false
        var testForceDeferWindow = false
    #endif
    var hasActiveStream: Bool {
        #if HOOKS
            if testForceActiveStream { return true }
        #endif
        Tile.lock.lock()
        defer { Tile.lock.unlock() }
        return stream != nil || retiring != nil
    }
    var closed = false  // under Tile.lock: the window is gone, no stream may start for it
    var offSpaceSlow = false  // main thread
    private var startDeferUntil = 0.0  // main thread: coalesces deferred brand-new SCStream starts
    private var startDeferGen: UInt64 = 0  // main thread: invalidates superseded or rested deferral timers
    private var deferredFresh = false  // main thread: preserves fresh: true across coalesced deferrals
    private var deferredPriority = false  // main thread: preserves priority: true across coalesced deferrals
    private var deferredLOD: LOD?  // main thread: latest LOD requested during deferral
    private var activeLodGen = 0  // under Tile.lock: mirrors lodGen for stale-start cancellation on startQueue
    private var _priority = false  // under Tile.lock
    /// Focused or full-screen tile: bypasses the 16-stream cap and keeps key-to-glass timing at 60 fps on 4K/PageFull.
    var isPriority: Bool {
        get {
            Tile.lock.lock()
            defer { Tile.lock.unlock() }
            return _priority
        }
        set {
            Tile.lock.lock()
            _priority = newValue
            Tile.lock.unlock()
        }
    }
    /// Main thread: focused, PageFull, or Split half tiles keep native Retina resolution on Exposé/Space freezes.
    var isExposeFullRes = false
    private var streamFps = 0  // under Tile.lock: target fps of the active stream for cadence-aware diffing
    var pointerActive = false  // under Tile.lock: true while pointer is inside or hovering this tile
    // Main-thread hover dwell (130 ms) and cooldown (300 ms) timestamps for warmth(_:), plus 1.2 s focus inside-loss grace.
    var hoverEnterAt = 0.0, hoverLeaveAt = 0.0, hoverWarmed = false
    var focusLeftInsideAt = 0.0, wasFocusInside = false
    /// Queued captured frame carrying its backing `CMSampleBuffer` so `SCStream` / `replayd` cannot recycle the
    /// underlying `IOSurface` in-place before the canvas replaces it.
    struct PendingFrame {
        let surface: Any
        let sampleBuffer: CMSampleBuffer?
    }
    static let lock = NSLock()  // guards pending, pixels and every tile's frames
    static var pending: [CGWindowID: PendingFrame] = [:]  // newest picture per tile, shown on the next display tick
    static var pixels = 0, reconfigs = 0  // since the last report
    // The tile you work in (a stream at the stage's rate) is paced: its pictures wait in a queue of 2 and the
    // display link shows one per frame of your screen. Shown as they arrive, two pictures of the stage's clock
    // could fall into one frame of your screen's clock: one never shown, the next frame a repeat.
    // per tile, at most 2 (review: one queue for all let two fast tiles push out each other's pictures).
    // UInt64: the stage frame's time (mach units), for the lag counter
    static var paced: [CGWindowID: [(PendingFrame, UInt64)]] = [:], pacedAt = 0.0
    // Pictures a second of a window's own stream at the stage's rate. Measured on a page that paints every
    // frame: 160 the same, 180 and 240 missed 4 to 12 frames in every second.
    static let windowGate = stageHz * 11 / 10
    /// A stream whose replacement macOS refused is asked for again, 3 times in a row at most: replayd keeps 9 pipes for
    /// each refused start, and after some 22 no app on the Mac gets pictures.
    static func mayAskAgain(refused: Int) -> Bool { (1...3).contains(refused) }
    /// How many pictures a stream may have out at once; with none free, macOS drops the frame and says nothing. At the
    /// active display's full rate: 8 surfaces (enough for Metal Presenter + paced queue + display + capture without
    /// drops on either 120 Hz ProMotion or 60 Hz external displays). At 30-60 fps below full rate: 5 surfaces. Slower:
    /// 3, or 2 at 1 fps.
    static func pool(_ fps: Int, maxHz: Int = min(stageHz, activeMaxHz)) -> Int {
        fps >= maxHz ? 8 : fps >= 30 ? 5 : fps > 1 ? 3 : 2
    }
    /// The gate of every other stream: half a display frame at the active display's full rate (`min(stageHz, activeMaxHz)`),
    /// 10% headroom for 30-60 fps video (66 Hz = 15.15 ms admits 16.67 ms frames cleanly without 3:2 judder), and the
    /// asked rate below 30 fps.
    static func gate(_ fps: Int, maxHz: Int = min(stageHz, activeMaxHz)) -> Int {
        // Never return 0: CMTime(value: 1, timescale: 0) is kCMTimeInvalid (uncapped 120+ Hz capture).
        let f = max(fps, 1)
        let cap = max(maxHz, 1)
        if f >= cap { return cap * 2 }
        if f >= 30 { return f * 11 / 10 }
        return f
    }
    /// Dedup window (mach ticks) for paced frames: two stage frames closer than half one display frame belong to the
    /// same screen refresh and coalesce in place. Uses `min(stageHz, activeMaxHz)` so 60 Hz external monitors beside
    /// a 120 Hz stage coalesce at 8.33 ms instead of 4.16 ms.
    static func pacedDedupWindow(maxHz: Int = min(stageHz, activeMaxHz)) -> UInt64 {
        Tile.second / UInt64(2 * max(maxHz, 1))
    }
    var window: SCWindow?  // nil = a placeholder (Loader.swift)
    let id: CGWindowID
    /// The real window's size in points: a size preset (Desktop, Tablet, Mobile) changes it and Chrome lays the
    /// page out again. A size change updates the stream at once so Chrome's new aspect ratio lands in the same
    /// commit as `sized(t)` instead of stretching the previous picture.
    var size: CGSize {
        didSet {
            Tile.lock.lock()
            _reflowSizes.new = size  // sizing is set before the size (takeSize)
            Tile.lock.unlock()
            if size != oldValue, lodAt > 0, lod.fps > 0, lod.res > 0 { setLOD(lod) }
        }
    }
    // the size asked of Chrome and not answered yet: the view flies to that one (tileView)
    var want: CGSize? { didSet { slow = false } }
    var slow = false  // Chrome has not answered in 0.3 s: the stream no longer waits for it (tick)
    /// Your scale of the tile, from a corner drag or Fill Screen: the picture is drawn at size x zoom, the real
    /// window keeps its size. Kept with the places.
    var zoom: CGFloat = 1  // as it is shown; a stack can show it at another one than yours (ownZoom)
    /// Exact scaled bounds in world points (unrounded so zooming back to 1 / zoom in focus mode restores exact
    /// 1:1 Retina pixel dimensions without 1-2 px aspect-ratio rounding drift).
    var shown2: CGSize { CGSize(width: size.width * zoom, height: size.height * zoom) }
    var ax: AXUIElement?  // the real window
    // main thread: the hidden displays and where they lie, for pictures of a part of one
    static var stages: [SCDisplay] = [], areas: [CGDirectDisplayID: CGRect] = [:]
    static func stage(at r: CGRect) -> (d: SCDisplay, at: CGPoint)? {
        guard let a = areas.first(where: { $0.value.contains(CGPoint(x: r.midX, y: r.midY)) }) else { return nil }
        return stages.first { $0.displayID == a.key }.map { ($0, a.value.origin) }
    }
    // set = the picture is this part of the hidden display, so Chrome's menus and the pointer show. nil = the
    // window alone.
    var region: CGRect? { didSet { if region == nil { room = nil } } }
    // a drag of a side (Sizes.swift sideBy): the size it asks and its outline; sizePin: the side that stays
    // when the next size lands (sized)
    var sideAsk: (size: CGSize, frame: CGRect)?, sizePin: (a: CGPoint, dx: CGFloat, dy: CGFloat)?
    /// Fires whenever any tile's `slot` or `staged` changes so CanvasView's slot cache can never go stale.
    static var onSlotStateChange: (() -> Void)?
    var slot = 0 { didSet { if slot != oldValue { Tile.onSlotStateChange?() } } }  // its place on the hidden display
    var staged = false {
        didSet {
            if !staged { offAt = CACurrentMediaTime() }
            if staged != oldValue { Tile.onSlotStateChange?() }
        }
    }  // whether the window has reached it
    var stageAsk = 0, stageAt = 0.0  // stageIt: the newest ask for its place, the last look
    // under Tile.lock: in a part of the stage of this size in pixels, edge probe points (normalized 0...1) and
    // whether the capture is grown past the window's own frame. `retiringEdges` stays paired with `retiring`.
    typealias EdgeCheck = (w: Int, h: Int, at: [CGPoint], grown: Bool)
    var edges: EdgeCheck?
    private var retiringEdges: EdgeCheck?
    // when it last left its place (a new size, a nudge): the running picture stays for a second, it is back
    // within that
    var offAt = 0.0
    var asked = false, fresh = true  // you opened it from the canvas; it has not been shown yet
    var deaf = false  // the media keys do not reach its page (PlayBar.swift strayKey)
    // used: when it last had the keyboard, seconds since 1970 (kept with the places, for By Last Use)
    var used = 0.0, profile: String?, incognito = false, born = CACurrentMediaTime()
    // a web app's or another browser's name and icon, for the strip and the switcher (nil: a window of Chrome
    // itself)
    var appName: String?, appIcon: NSImage?
    /// Cached per-PID running application handle so hot main-thread paths (`goIn`, `focusOn`, `refresh`, `name`)
    /// avoid repeated synchronous `NSRunningApplication(processIdentifier:)` LaunchServices IPCs.
    private var cachedApp: (pid: pid_t, app: NSRunningApplication)?
    var app: NSRunningApplication? {
        guard let p = pid else { return nil }
        if let hit = cachedApp, hit.pid == p, !hit.app.isTerminated { return hit.app }
        guard let fresh = NSRunningApplication(processIdentifier: p) else { return nil }
        cachedApp = (p, fresh)
        return fresh
    }
    func cacheApp(_ app: NSRunningApplication, pid: pid_t) {
        cachedApp = (pid, app)
    }
    /// Main thread: true while adaptive battery reading cadence holds this focused `inside` tile at 60 fps.
    var batteryReadingCapped = false
    /// The window's process. ScreenCaptureKit can list a window with no app for one look, so refresh keeps the
    /// last one Accessibility gave (ownerPid).
    var ownerPid: pid_t = 0
    var pid: pid_t? { window?.owningApplication?.processID ?? (ownerPid > 0 ? ownerPid : nil) }
    let layer = CALayer()
    var mark: PickMark?  // set while it is selected (Picks.swift)
    var stream: SCStream?
    // under Tile.lock: optional zero-overhead recording tap (nil when idle -> 0% CPU / 0 MB RAM).
    private var recordingSink: ((_ pb: CVPixelBuffer, _ pts: CMTime, _ size: CGSize) -> Void)?
    var isRecording: Bool {
        Tile.lock.lock()
        defer { Tile.lock.unlock() }
        return recordingSink != nil
    }
    func setRecordingSink(_ sink: ((_ pb: CVPixelBuffer, _ pts: CMTime, _ size: CGSize) -> Void)?) {
        Tile.lock.lock()
        recordingSink = sink
        Tile.lock.unlock()
    }
    // under Tile.lock: the stream lost its window, or could not start: no new one until the window is on a
    // screen
    var lost = false
    private var refused = 0  // under Tile.lock: starts macOS refused in a row (mayAskAgain)
    // under Tile.lock: the current stream, once it sent anything at all (a picture or a frame that says nothing
    // changed)
    var heard: ObjectIdentifier?
    var frames = 0, rate = 0  // rate: the pictures of the last second (report), for the level of detail
    // Per second, under Tile.lock (the load row, CanvasView+Camera.swift): of the stage's frames, how many the
    // stream sent with a new picture (complete), with nothing new (idle), and none (skipped, from the stage's
    // frame times). overwritten: a picture a newer one replaced before the canvas showed it. Under a lid
    // (CanvasView+LOD.swift) the stream sees the lid, not the page: none of it is shown, nor any from before
    // the lid came off (2 stage frames of lag); the tile keeps the page's last picture.
    var lidded = false, unlidAt: UInt64 = 0
    /// The picture on the tile, held while its window is covered. With no hold macOS takes it for free, draws the cover
    /// into it, and you come back to a grey box until the page paints. Main thread.
    var heldPicture: IOSurface? {
        didSet {
            heldPicture?.incrementUseCount()
            oldValue?.decrementUseCount()
            if heldPicture != nil {
                Tile.lock.lock()
                directFeed = nil
                Tile.lock.unlock()
            }
        }
    }
    func setLidded(_ on: Bool) {
        if on, heldPicture == nil { heldPicture = layer.contents as? IOSurface }
        Tile.lock.lock()
        lidded = on
        if !on { unlidAt = mach_absolute_time() + UInt64(2.0 / Double(stageHz) * Double(Tile.second)) }
        Tile.lock.unlock()
    }
    /// In native full screen Chrome's window fills the whole stage in a Space of its own: the tile's part of
    /// the stage shows a crop of it and the Space animation. The tile keeps its last picture from the start
    /// until `seconds` after the window is back.
    var holdTill: UInt64 = 0  // under Tile.lock, mach time
    func hold(_ seconds: Double?) {
        Tile.lock.lock()
        holdTill = seconds.map { mach_absolute_time() + UInt64($0 * Double(Tile.second)) } ?? .max
        Tile.lock.unlock()
    }
    // Debug Mode, under Tile.lock (Perf.swift): the time between this second's pictures, and from the stage to here
    static var recording = false
    var came: [Double] = [], cameAt = 0.0, lags = (sum: 0.0, most: 0.0, n: 0)
    var complete = 0, idle = 0, skipped = 0, overwritten = 0, stretch = 0, longest = 0, lastStageTime: UInt64 = 0,
        pictureStageTime: UInt64 = 0, fast = false  // fast: under Tile.lock, the stream is at the stage's rate
    var lod = LOD(res: 0, fps: 0), wanted = LOD(res: 0, fps: 0)  // wanted is applied a few tiles per frame
    // under Tile.lock: the width in pixels of the newest picture. The proof of how sharp the tile really is.
    var got = 0
    // when lod was last set; the width a new stream was already made for; the window size and pixel scale the stream
    // was set for
    var lodAt = 0.0, healed = 0, streamSize = CGSize.zero
    private var streamScale: CGFloat = 0
    var scaleDue: Bool {
        streamScale > 0 && max(1, min(CGFloat(currentStageScale), Tile.captureScale)) != streamScale
    }
    private var lodGen = 0  // main thread: guards async overCap deferral reset against stale overwrites
    private var offSpaceDesired = false  // under Tile.lock: tracks intended off-space 0.2 fps state across setup hops
    static var repairs = 0
    /// Main thread. px: the picture size in pixels the stream was last set to. sizing: Chrome answered a new
    /// window size at `at`; until a picture of that size comes (or 300 ms), the tile keeps its old frame and
    /// its last picture, and `last` holds the newest picture of the old size (CanvasView.show).
    var px = (w: 0, h: 0)
    var sizing: (at: Double, last: Any?, oldSize: CGSize, firstSig: [UInt8]?)? {
        didSet {
            Tile.lock.lock()
            _needsReflowProbe = sizing != nil
            if let s = sizing {
                _reflowSizes = (s.oldSize, size)
                // under a saved picture (startOptimisticMorph) the last real one waits in the hold
                _reflowOld = (morphHold?.last as? IOSurface) ?? displayedSurface
                directFeed = nil
            } else {
                _reflowProbe = nil
                _reflowOld = nil
            }
            Tile.lock.unlock()
        }
    }
    // Off-main reflow probe state (under Tile.lock): computed on the capture queue while resizing so
    // CanvasView.show() never locks an IOSurface on the main thread.
    private var _needsReflowProbe = false
    private var _reflowSizes: (old: CGSize, new: CGSize) = (.zero, .zero)
    private var _reflowProbe: (isGutter: Bool, signature: [UInt8], old: Bool?)?
    private var _reflowOld: IOSurface?  // what the tile showed when the size changed
    #if HOOKS
        var reflowSizes: (old: CGSize, new: CGSize) {
            Tile.lock.lock()
            defer { Tile.lock.unlock() }
            return _reflowSizes
        }
    #endif
    var needsReflowProbe: Bool {
        get {
            Tile.lock.lock()
            defer { Tile.lock.unlock() }
            return _needsReflowProbe
        }
        set {
            Tile.lock.lock()
            _needsReflowProbe = newValue
            if !newValue { _reflowProbe = nil }
            Tile.lock.unlock()
        }
    }
    func takeReflowProbe() -> (isGutter: Bool, signature: [UInt8], old: Bool?)? {
        Tile.lock.lock()
        let out = _reflowProbe
        _reflowProbe = nil
        Tile.lock.unlock()
        return out
    }

    // Direct Metal fast-path state (under Tile.lock): when armed on a live, steady focused tile, the
    // .userInteractive capture queue calls Presenter.show directly without hopping through main/frameTimer.
    private struct DirectFeed {
        weak var presenter: Presenter?
        var width: Int
        var height: Int
        var crop: CGRect
        var rect: CGRect
        var lastSurface: IOSurface?
        var lastSampleBuffer: CMSampleBuffer?
        var frames = 0
        var lastAt = 0.0
        var lagSum = 0.0
        var lagN = 0
        var lagMax = 0.0
        var statsFlushedAt = 0.0
        var statsFlushPending = false
        var reportMeter = false
    }
    private var directFeed: DirectFeed? {
        didSet {
            let next = directFeed?.lastSurface
            let prev = oldValue?.lastSurface
            if next !== prev {
                next?.incrementUseCount()
                prev?.decrementUseCount()
            }
        }
    }

    /// Main thread: pins the IOSurface and backing CMSampleBuffer currently shown on `layer.contents` so `replayd`
    /// cannot recycle and overwrite it in-place while Mission Control / App Exposé frames are rejected by `Tile.gap`.
    private var displayedSurface: IOSurface?
    private var displayedSampleBuffer: CMSampleBuffer?
    // Under Tile.lock: latched on the first `Tile.gap == true` frame so main freezes `layer.contents` to an immutable
    // private CGImage once and unfreezes on the next clean non-gapped frame.
    private var exposeFrozen = false
    private var exposeFreezeGen: UInt64 = 0
    #if HOOKS
        var isExposeFrozen: Bool {
            Tile.lock.lock()
            defer { Tile.lock.unlock() }
            return exposeFrozen
        }
        var hasDisplayedSampleBuffer: Bool { displayedSampleBuffer != nil }
        var hasUnsureSampleBuffer: Bool {
            captureStateLock.lock()
            defer { captureStateLock.unlock() }
            return unsure != nil
        }
        var testHasPendingOrPaced: Bool {
            Tile.lock.lock()
            defer { Tile.lock.unlock() }
            return Tile.pending[id] != nil || Tile.paced[id] != nil
        }
        func testEnqueuePending(surface: IOSurface, sampleBuffer: CMSampleBuffer, paced: Bool = false) {
            Tile.lock.lock()
            let frame = PendingFrame(surface: surface, sampleBuffer: sampleBuffer)
            if paced {
                Tile.paced[id] = [(frame, mach_absolute_time())]
            } else {
                Tile.pending[id] = frame
            }
            Tile.lock.unlock()
        }
        func testTriggerGapFreeze() { handleGapDetected() }
        func testResetExposeFrozen() {
            Tile.lock.lock()
            exposeFrozen = false
            exposeFreezeGen &+= 1
            Tile.lock.unlock()
        }
        func testFeedSampleBuffer(
            _ sb: CMSampleBuffer, edges testEdges: EdgeCheck? = nil, fps: Int = 120,
            deepIdleQuiet: Int? = nil, idleSeconds: Double? = nil
        ) {
            Tile.lock.lock()
            edges = testEdges
            streamFps = fps
            fast = fps >= stageHz
            streamIsPart = false
            Tile.lock.unlock()
            if let q = deepIdleQuiet {
                captureStateLock.lock()
                quiet = q
                sparseIdle = q
                staticSkip = 0
                wholeAt = CACurrentMediaTime() - 0.004
                captureStateLock.unlock()
            }
            handleSampleBuffer(
                sb, of: .screen, from: nil, streamID: ObjectIdentifier(self), testCurrent: true,
                testIdle: idleSeconds.map { ($0, $0, $0) })
        }
    #endif

    /// Releases the retained pre-Metal backing `CMSampleBuffer` once `Presenter` is live and opaque on screen.
    func releaseDisplayedSampleBuffer() {
        displayedSampleBuffer = nil
    }

    func setDisplayedContents(
        _ content: Any?, sampleBuffer: CMSampleBuffer? = nil, rect: CGRect? = nil, center: CGRect = Tile.unitRect
    ) {
        let nextSurf = content as? IOSurface
        if nextSurf !== displayedSurface {
            nextSurf?.incrementUseCount()
            displayedSurface?.decrementUseCount()
            displayedSurface = nextSurf
        }
        displayedSampleBuffer = nextSurf != nil ? sampleBuffer : nil
        if (layer.contents as AnyObject?) !== (content as AnyObject?) {
            layer.contents = content
        }
        // Clear placeholder charcoal behind live non-opaque tiles so transparent macOS window corners never bleed.
        if content != nil, !layer.isOpaque, layer.backgroundColor != nil {
            layer.backgroundColor = nil
        }
        if let rect { cut(to: rect, center: center) }
    }
    static let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// The part of the picture the tile shows. center: the part of that which fills what the picture leaves open.
    func cut(to rect: CGRect, center: CGRect = Tile.unitRect) {
        if layer.contentsRect != rect { layer.contentsRect = rect }
        if layer.contentsCenter != center { layer.contentsCenter = center }
    }

    /// Capture queue: latches `exposeFrozen` on the first gapped frame, drops queued pre-gap frames so vsync
    /// delivery cannot overwrite the freeze, and dispatches an off-main `CGImage` freeze so main never stalls.
    private func handleGapDetected() {
        Tile.lock.lock()
        var freezeGen: UInt64 = 0
        if !exposeFrozen && !closed {
            exposeFrozen = true
            exposeFreezeGen &+= 1
            freezeGen = exposeFreezeGen
            Tile.pending[id] = nil
            Tile.paced[id] = nil
        }
        Tile.lock.unlock()
        guard freezeGen != 0 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            Tile.lock.lock()
            let stillFrozen = self.exposeFrozen && self.exposeFreezeGen == freezeGen && !self.closed
            Tile.lock.unlock()
            guard stillFrozen else { return }
            self.freezeDisplayedForExposeAsync(expectedGen: freezeGen)
        }
    }

    /// Keeps full native resolution for focused tiles and both Split halves during Mission Control/Space freezes;
    /// background tiles cap at 1280 px so they never pin 54+ MB of CG Raster + CoreAnimation copies.
    static func exposeFreezeMaxDim(isFocused: Bool) -> CGFloat {
        isFocused ? .greatestFiniteMagnitude : 1280
    }

    /// Maximum pixel dimension retained for frozen tile `CGImage` contents during off-space deep sleep so
    /// full-res focused/Split Exposé freezes (27+ MB each) do not remain pinned while idle off-Space.
    static let deepSleepFreezeMaxDim: CGFloat = 1280

    /// True when `layer.contents` holds a `CGImage` whose longest edge exceeds `maxDim` (for example a full-res
    /// focused/Split Exposé freeze snapshot).
    func hasOversizedExposeFreeze(maxDim: CGFloat = Tile.deepSleepFreezeMaxDim) -> Bool {
        guard let cg = asCGImage(layer.contents) else { return false }
        return CGFloat(max(cg.width, cg.height)) > maxDim
    }

    /// Main thread: downscales an oversized `CGImage` on `layer.contents` off-main on `Tile.exposeQueue`, replacing
    /// it only if `layer.contents` still holds that same `CGImage` and `shouldCommit()` remains true.
    @discardableResult
    func downscaleOversizedContentsForDeepSleep(
        maxDim: CGFloat = Tile.deepSleepFreezeMaxDim,
        shouldCommit: @escaping () -> Bool,
        completion: (() -> Void)? = nil
    ) -> Bool {
        guard let cg = asCGImage(layer.contents), CGFloat(max(cg.width, cg.height)) > maxDim else {
            return false
        }
        let rect = layer.contentsRect
        Tile.exposeQueue.async { [weak self] in
            let smaller: CGImage? = autoreleasepool {
                snapshotSurface(cg, contentsRect: rect, maxDim: maxDim)
            }
            DispatchQueue.main.async { [weak self] in
                defer { completion?() }
                guard let self, !self.closed, shouldCommit(), let smaller,
                    (self.layer.contents as AnyObject?) === (cg as AnyObject?)
                else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.setDisplayedContents(smaller, sampleBuffer: nil, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
                // a waiting tile's sharpness() reads peekPx: left at the old width it would skip the quick re-capture
                self.peekPx = min(self.peekPx, CGFloat(smaller.width))
                CATransaction.commit()
            }
        }
        return true
    }

    /// Silent-stream watchdog delay, doubled under memory/thermal pressure so slow replayd starts aren't churned.
    static func silentStreamTimeout(pressureActive: Bool) -> Double {
        pressureActive ? 2.0 : 1.0
    }

    /// Main thread: hands off direct Metal if active, pins the current `IOSurface` + `CMSampleBuffer`, snapshots
    /// into an immutable private `CGImage` off-main, and swaps on main only if `exposeFreezeGen` still matches.
    private func freezeDisplayedForExposeAsync(expectedGen: UInt64) {
        Tile.onExposeBeforeFreeze?(self)
        guard let surf = displayedSurface ?? (layer.contents as? IOSurface) else { return }
        let sb = displayedSampleBuffer
        let rect = layer.contentsRect
        let maxDim = Tile.exposeFreezeMaxDim(isFocused: isPriority || isExposeFullRes)
        surf.incrementUseCount()
        Tile.exposeQueue.async { [weak self, sb] in
            let frozen: CGImage? = autoreleasepool {
                defer { surf.decrementUseCount() }
                return withExtendedLifetime(sb) {
                    snapshotSurface(surf, contentsRect: rect, maxDim: maxDim)
                }
            }
            if maxDim > Tile.deepSleepFreezeMaxDim {
                // Reclaim the temporary full-res CGContext backing buffer from Malloc Large (empty) off-main.
                DispatchQueue.global(qos: .utility).async {
                    malloc_zone_pressure_relief(nil, 0)
                }
            }
            guard let frozen else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                Tile.lock.lock()
                let stillMatch = self.exposeFrozen && self.exposeFreezeGen == expectedGen && !self.closed
                Tile.lock.unlock()
                guard stillMatch,
                    self.displayedSurface === surf || (self.layer.contents as? IOSurface) === surf
                else { return }
                // Drop heldPicture when it pins the same IOSurface so we never retain both surface and CGImage copy.
                if self.heldPicture === surf { self.heldPicture = nil }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.setDisplayedContents(frozen, sampleBuffer: nil, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
                CATransaction.commit()
                Tile.onExposeFrozen?(self, frozen)
            }
        }
    }

    /// Main thread: synchronously snapshots the currently displayed live `IOSurface` into an immutable private
    /// `CGImage` and releases `displayedSampleBuffer`.
    @discardableResult
    func freezeDisplayedForExpose() -> Bool {
        Tile.onExposeBeforeFreeze?(self)
        guard let surf = displayedSurface ?? (layer.contents as? IOSurface) else { return false }
        let rect = layer.contentsRect
        let maxDim = Tile.exposeFreezeMaxDim(isFocused: isPriority || isExposeFullRes)
        let frozen: CGImage? = autoreleasepool {
            snapshotSurface(surf, contentsRect: rect, maxDim: maxDim)
        }
        if maxDim > Tile.deepSleepFreezeMaxDim {
            DispatchQueue.global(qos: .utility).async {
                malloc_zone_pressure_relief(nil, 0)
            }
        }
        guard let frozen else {
            return false
        }
        if heldPicture === surf { heldPicture = nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setDisplayedContents(frozen, sampleBuffer: nil, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
        CATransaction.commit()
        Tile.onExposeFrozen?(self, frozen)
        return true
    }

    @discardableResult
    func armDirectFeed(
        presenter: Presenter, width: Int, height: Int, crop: CGRect, rect: CGRect, surface: IOSurface,
        sampleBuffer: CMSampleBuffer? = nil, reportMeter: Bool
    ) -> Bool {
        Tile.lock.lock()
        var armed = false
        if var cur = directFeed, cur.presenter === presenter, cur.width == width, cur.height == height {
            cur.crop = crop
            cur.rect = rect
            cur.lastSurface = surface
            cur.lastSampleBuffer = sampleBuffer
            cur.reportMeter = reportMeter
            directFeed = cur
            armed = true
        } else if Tile.paced[id] == nil {
            // a picture that still waits its turn is older than the next one: that one first
            directFeed = DirectFeed(
                presenter: presenter, width: width, height: height, crop: crop, rect: rect, lastSurface: surface,
                lastSampleBuffer: sampleBuffer, statsFlushedAt: CACurrentMediaTime(), reportMeter: reportMeter)
            armed = true
        }
        Tile.lock.unlock()
        return armed
    }

    /// Clears the direct Metal fast-path, optionally handing off the latest surface and backing sample buffer while
    /// keeping useCount >= 1 across the transfer so `replayd` cannot overwrite it before `setDisplayedContents` pins it.
    @discardableResult
    func clearDirectFeed(handoff: ((IOSurface, CMSampleBuffer?, CGRect) -> Void)? = nil) -> (
        surface: IOSurface?, sampleBuffer: CMSampleBuffer?, rect: CGRect, frames: Int, lastAt: Double,
        lagSum: Double, lagN: Int, lagMax: Double
    )? {
        Tile.lock.lock()
        guard let cur = directFeed else {
            Tile.lock.unlock()
            return nil
        }
        let surf = cur.lastSurface
        let sb = cur.lastSampleBuffer
        surf?.incrementUseCount()
        directFeed = nil
        Tile.lock.unlock()
        defer { surf?.decrementUseCount() }
        if let surf, let handoff { handoff(surf, sb, cur.rect) }
        return (surf, sb, cur.rect, cur.frames, cur.lastAt, cur.lagSum, cur.lagN, cur.lagMax)
    }

    func takeDirectStats() -> (
        surface: IOSurface?, rect: CGRect, frames: Int, lastAt: Double, lagSum: Double, lagN: Int, lagMax: Double
    )? {
        Tile.lock.lock()
        guard var cur = directFeed else {
            Tile.lock.unlock()
            return nil
        }
        let out = (cur.lastSurface, cur.rect, cur.frames, cur.lastAt, cur.lagSum, cur.lagN, cur.lagMax)
        cur.frames = 0
        cur.lagSum = 0
        cur.lagN = 0
        cur.lagMax = 0
        cur.statsFlushPending = false
        cur.statsFlushedAt = CACurrentMediaTime()
        directFeed = cur
        Tile.lock.unlock()
        return out
    }

    var playGuessed = false  // main thread's copy of keyGuessed (setMedia)
    var keyOn = false  // its own button said "Pause" at the last look
    var counts = true  // its sound is no ping: the player shows it (CanvasView.soundCounts)
    var shapedAt = -99.0, halfPainted = false, reshaped = false  // Saver.swift, newShape
    var canvasSnap: TileSnap?, focusSnap: TileSnap?
    var morphHold: MorphHold? {
        didSet {
            if morphHold != nil {
                Tile.lock.lock()
                directFeed = nil
                Tile.lock.unlock()
            }
        }
    }
    var morphGen = 0

    // the probe's alive=, for the leak test: every tile made and not yet freed. Main thread makes them, the
    // last owner frees them: under Tile.lock
    static var alive = 0
    deinit {
        heldPicture?.decrementUseCount()
        displayedSurface?.decrementUseCount()
        directFeed?.lastSurface?.decrementUseCount()
        Tile.lock.lock()
        Tile.alive -= 1
        Tile.lock.unlock()
    }
    init(id: CGWindowID, window: SCWindow?, size: CGSize, origin: CGPoint) {
        self.id = id
        self.window = window
        self.ownerPid = window?.owningApplication?.processID ?? 0
        self.size = size
        self.setupQueue = DispatchQueue(label: "chukki.stream.\(id)", qos: .userInitiated)
        super.init()
        Tile.lock.lock()
        Tile.alive += 1
        Tile.lock.unlock()
        // A tile at x = 100.3 rests 0.6 device px off at 100%, and the 2x picture is resampled
        // (blur)
        layer.frame = CGRect(origin: CGPoint(x: origin.x.rounded(), y: origin.y.rounded()), size: size)
        // until the first picture comes
        layer.backgroundColor = Tokens.placeholder(light: Settings.shared.theme.light).cgColor
        layer.cornerRadius = Chrome.radius
        // Never a fade by itself: a picture that came in a frame's own commit faded in over 0.25 s, with the new cut on the
        // old picture, and a page showed stretched, with the canvas beside it.
        layer.actions = Chrome.still("contents", "contentsRect", "contentsCenter", "contentsScale")
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.staysSharpWhenSmaller()
    }

    // asleep (under lock): the display link is paused. A picture then does not wake it: one hop to the main
    // thread shows it (show), and hopping keeps that to one hop in flight however many pictures come. Before, a
    // page that redrew every frame kept the link at 120 ticks a second at rest.
    static var asleep = false, hopping = false, show: (() -> Void)?
    // TileChrome.swift: the strip above the tile (a constant 28 points on the screen: key cap, colour dot,
    // name, close mark) and the shadow under it.
    var edgeWidth: CGFloat = 1  // of its edge, in screen points: a coloured window's is Tokens.colourEdge (paintEdge)
    let strip = CALayer(), keyCap = CALayer(), keyText = CATextLayer(), dot = CALayer(), label = CATextLayer(),
        closer = CALayer(), shadow = CALayer()
    let mono = CALayer(), monoText = CATextLayer()  // The profile's letter after the key cap
    // Consolidated header layers: one priority `stateMark` (audio > Always-Live > saver) on the left, and
    // right-side hover actions (`backMark`, `hideMark`, `focusMark`, `moreMark`, `closer`, plus focus-mode `shotMark`/`recMark`)
    // inside one collapsible box. `recBadge` sits directly on `strip` so live recording status stays visible unhovered.
    let actionsBox = CALayer(), focusMark = CALayer(), moreMark = CALayer(), hideMark = CALayer(),
        backMark = CALayer(), shotMark = CALayer(), recMark = CALayer(),
        recBadge = CALayer(), recDot = CALayer(), recBadgeText = CATextLayer(),
        stateMark = CALayer(),
        browserMark = CALayer()
    var shotConfirmGen: UInt64 = 0, shotConfirmed = false
    // the strip text's own width in screen points (name): the label is never wider, so a short title is not
    // drawn again at each zoom
    var titleW = CGFloat.greatestFiniteMagnitude
    // the page's title as Chrome says it, the moment it changes (an Accessibility notification); the window
    // list's is up to 2 s late
    var tabTitle: String?
    var restreams = 0  // Stale tiles' extra streams (Loader.swift restreamStale): at most 30, 5 minutes
    // under Tile.lock: the look for a video in its pictures, only while it plays sound (VideoPart.swift)
    var video = VideoPart(), watched = false, skipVideoLook = false
    var videoGen: UInt64 = 0  // under Tile.lock: bumped whenever video is reset on main/mediaQueue
    private var videoLookBusy = false  // under Tile.lock: caps off-queue VideoPart work to 1 in-flight surface
    private let videoScratch = VideoPart.Scratch()  // VideoPart.queue only
    private var lookAt = 0.0  // capture queue
    func setSkipVideoLook(_ on: Bool) {
        Tile.lock.lock()
        skipVideoLook = on
        Tile.lock.unlock()
    }
    // MiniPlayer.swift: where in the window its video is (units, y down), when you last saw it play, when its
    // sound ended
    var videoPart = CGRect.null, videoAt = 0.0, quietAt = 0.0
    // Saver.swift: when it last stepped out for a picture, and how many pixels wide its picture is
    var peekAt = 0.0, peekPx: CGFloat = 0
    var fullWas: CGSize?  // Loader.swift closeLook: closed in focus, its size before that
    /// Fields owned by `mediaQueue`; forwarding properties keep call sites concise while grouping ownership in one type.
    struct MediaFields {
        var songHeard = Song()
        var songName: AXUIElement?
        var songBar: AXUIElement?
        var songOld: String?
        // Its mark was looked at since the sound ended
        var songKnown = false
        // Its mark came, or was proved, while this app looked
        var songNew = false
        var songAtSec = -1.0
        var songSecAt = 0.0
        // Song.swift. song: main thread; the others: mediaQueue's
        var songSaid = ""
        var songTitle = ""
        var songAt = -99.0
        var songSize = CGSize.zero
        var songSure = false
        // mediaQueue's. songThin: its page showed next to nothing, so it is read again at the next look. keyWas,
        // stoodAt: what its button said at the last look, and when that became "Play". keySaid: the same for
        // lookKeys
        var songThin = false
        var songBlanks = 0
        var keyWas: Bool?
        var keySaid: Bool?
        var keyGuessed = false  // its button said Pause, and Chrome has not marked its sound yet
        var stoodAt = -99.0
        var playedAt = -99.0
        // mediaQueue's, as songBar. songPage: the page they lie in (stir)
        var songKeysHeard: [AXUIElement?] = [nil, nil, nil]
        var songPage: AXUIElement?
        var songSlides = false
    }
    var mediaFields = MediaFields()
    var song: Song?
    var songHeard: Song {
        get { mediaFields.songHeard }
        set { mediaFields.songHeard = newValue }
    }
    var songName: AXUIElement? {
        get { mediaFields.songName }
        set { mediaFields.songName = newValue }
    }
    var songBar: AXUIElement? {
        get { mediaFields.songBar }
        set { mediaFields.songBar = newValue }
    }
    var songOld: String? {
        get { mediaFields.songOld }
        set { mediaFields.songOld = newValue }
    }
    var songKnown: Bool {
        get { mediaFields.songKnown }
        set { mediaFields.songKnown = newValue }
    }
    var songNew: Bool {
        get { mediaFields.songNew }
        set { mediaFields.songNew = newValue }
    }
    var songAtSec: Double {
        get { mediaFields.songAtSec }
        set { mediaFields.songAtSec = newValue }
    }
    var songSecAt: Double {
        get { mediaFields.songSecAt }
        set { mediaFields.songSecAt = newValue }
    }
    var songSaid: String {
        get { mediaFields.songSaid }
        set { mediaFields.songSaid = newValue }
    }
    var songTitle: String {
        get { mediaFields.songTitle }
        set { mediaFields.songTitle = newValue }
    }
    var songAt: Double {
        get { mediaFields.songAt }
        set { mediaFields.songAt = newValue }
    }
    var songSize: CGSize {
        get { mediaFields.songSize }
        set { mediaFields.songSize = newValue }
    }
    var songSure: Bool {
        get { mediaFields.songSure }
        set { mediaFields.songSure = newValue }
    }
    /// A web app: a window with no tabs, its page the app's own.
    var isWeb: Bool {
        #if HOOKS
            if hookWeb.contains(id) { return true }
        #endif
        return isWebApp(app)
    }
    var songThin: Bool {
        get { mediaFields.songThin }
        set { mediaFields.songThin = newValue }
    }
    var songBlanks: Int {
        get { mediaFields.songBlanks }
        set { mediaFields.songBlanks = newValue }
    }
    var keyWas: Bool? {
        get { mediaFields.keyWas }
        set { mediaFields.keyWas = newValue }
    }
    var keyGuessed: Bool {
        get { mediaFields.keyGuessed }
        set { mediaFields.keyGuessed = newValue }
    }
    var keySaid: Bool? {
        get { mediaFields.keySaid }
        set { mediaFields.keySaid = newValue }
    }
    var stoodAt: Double {
        get { mediaFields.stoodAt }
        set { mediaFields.stoodAt = newValue }
    }
    var playedAt: Double {
        get { mediaFields.playedAt }
        set { mediaFields.playedAt = newValue }
    }
    // main thread: when its cover was last asked for, how often for this song. seekNo, under Tile.lock: the
    // newest place you asked for
    var artAt = 0.0, artTries = 0, seekNo = 0
    var songKeysHeard: [AXUIElement?] {
        get { mediaFields.songKeysHeard }
        set { mediaFields.songKeysHeard = newValue }
    }
    var songPage: AXUIElement? {
        get { mediaFields.songPage }
        set { mediaFields.songPage = newValue }
    }
    var songSlides: Bool {
        get { mediaFields.songSlides }
        set { mediaFields.songSlides = newValue }
    }
    var songKeys: [AXUIElement?] = [nil, nil, nil], songSlider: AXUIElement?, art: CGImage?, artOf: String?,
        // main thread: the player's own buttons and slider (nil: it cannot be moved), its cover and the
        // song that is from
        songSince = 0.0
    var playedOn: String?  // the page that made the sound (CanvasView.standsThere)
    var soundOf: String?, soundAt = 0.0  // PlayBar.swift: the title of the tab that sounds, and since when
    var frontAudio = false  // main thread: true when this window's active tab outputs audio (toolbar/page/MediaRemote)
    // MoveOut.swift: the mark of a window you moved out, its size in screen points, and VoiceOver's button for
    // it
    var card = CGSize.zero, markItem: AXItem?
    // MoveOut.swift: looks in a row with a blank video in its picture while it plays sound; 10: you were told
    var blackLooks = 0, blackSince = 0.0
    // MoveOut.swift: where the page said its videos are (units, y down), and when it was asked
    var videoBoxes: [CGRect] = [], videoBoxesAt = -99.0, videoSeq = -1  // videoSeq: the last picture looked at
    var media = Media.quiet  // from the tab strip (CanvasView+Stage.swift, lookMedia)
    var tabStrip: AXUIElement?  // the window's tab list, found once
    var number = 0  // 1...9: control-option-number jumps to it
    // set while Chrome's menus reach past the window (menuReach): the picture is this grown part of the stage,
    // with Chrome's windows alone in it
    var reach: CGRect? {
        didSet {
            if reach != nil {
                Tile.lock.lock()
                directFeed = nil
                Tile.lock.unlock()
            }
        }
    }
    // main thread: the sizes in pixels of grown pictures, and their reach. Kept after a menu closes: its last
    // pictures come late
    var shapes: [(w: Int, h: Int, g: CGRect)] = [] {
        didSet {
            if !shapes.isEmpty {
                Tile.lock.lock()
                directFeed = nil
                Tile.lock.unlock()
            }
        }
    }
    /// The reach a picture of this size was grown to, or nil: a picture of the window alone. 2 pixels of give,
    /// in case the system rounds a size.
    func grown(_ w: Int, _ h: Int) -> CGRect? { shapes.last { pictureFits(w, h, ($0.w, $0.h)) }?.g }
    /// The seam of an open split moves: the picture is all of this part of the stage, so the window changes its size in
    /// it with no change of the stream (each costs 3 to 6 frames).
    var room: CGRect? {
        didSet {
            guard room != nil else { return }
            Tile.lock.lock()
            directFeed = nil
            Tile.lock.unlock()
        }
    }
    /// Under Tile.lock: how large the pictures of the newest room are. They go on for a moment after the room is gone.
    private var roomPx: (w: Int, h: Int)?
    // the canvas: the other tiles' windows, which a picture of a part of the stage leaves out
    static var others: ((Tile) -> [SCWindow])?
    // the stream before a source change. Read on the capture queue, like `stream`: both under Tile.lock there
    var retiring: SCStream?
    // Wikipedia scroll, frames a second (measured): a part of the stage 36 to 97, the window's own surface 81
    // to 119, native Chrome 107 to 117; every stage picture costs the window server a composite more. See part
    // for what holds now. wide: something lies over the page (a menu, a list, an input method's window), or a
    // right press a moment ago (CanvasView+Pointer.swift, lookMenus).
    // filterOn: the hidden display the running part stream shows. filterAlone: the running part stream shows
    // Chrome's windows alone (setLOD)
    var wide = false, filterAlone = false, filterOn: CGDirectDisplayID?
    /// True for non-focused/non-`inside` overview live tiles with no open popup/crop so they capture via
    /// `desktopIndependentWindow` instead of display-filtered stage capture, preventing sibling stage activity
    /// from waking static overview tiles.
    var preferWindowCapture = false
    /// foreign: another app's window (an input method's list, a password panel) lies over the window you are
    /// in: only then its picture shows other apps' windows. newcomer: another tile's window came to its place,
    /// and the running filter does not leave it out yet.
    var foreign = false, newcomer = false, pipOnly = false
    /// Under Tile.lock. Another window lands on this one's place: until the stream leaves that window out, its pictures
    /// show it here. The tile keeps its last one. Before, a window you brought back showed in two tiles, and the one
    /// that then paused kept the wrong picture. `till`: a window that never becomes a tile must not hold it for good.
    /// The same while you drag the real window about by its browser's header (followFrame).
    private var strange: (stream: ObjectIdentifier, till: UInt64)?
    func lookAway() {
        guard shown != nil else { return }  // a picture of its window alone never shows another one
        Tile.lock.lock()
        strange = stream.map { (ObjectIdentifier($0), mach_absolute_time() + 2 * Tile.second) }
        Tile.lock.unlock()
    }
    func lookBack() {
        Tile.lock.lock()
        strange = nil
        Tile.lock.unlock()
    }
    /// Pure filter-mode predicate for `Tile.alone`: uses the browser-only capture filter unless another app's
    /// window (`wide && foreign`, such as an Open/Save sheet, Emoji Picker, Dictation, or IME popover) lies over
    /// the tile, even when `reach != nil` grows the captured region past the tile border.
    static func shouldUseAloneFilter(hasOwner: Bool, wide: Bool, foreign: Bool) -> Bool {
        hasOwner && !(wide && foreign)
    }

    var alone: Bool {
        Self.shouldUseAloneFilter(hasOwner: window?.owningApplication != nil, wide: wide, foreign: foreign)
    }
    /// The running stream shows the right part, but not the right windows.
    var filterDue: Bool { part != nil && part == shown && (newcomer || alone != filterAlone) }
    /// What the picture must show: the window's part of its hidden display once the window is at its place,
    /// else (nil) the window alone. Before, the picture was the window alone, and the part only under a menu:
    /// on the one large display the part cost frames. With a display for each live window it loses none (scroll
    /// and find bar, 0 to 1 of 120 a second missed), is 7.8 ms behind the stage, not 13, and a menu or the find
    /// bar needs no new stream (3 frames lost at each). The window server's load is the same (57 and 62%).
    var part: CGRect? {
        guard !preferWindowCapture || wide || reach != nil || pipOnly || miniCrop != nil else { return nil }
        return staged || reach != nil
            ? region.map { reach ?? room ?? $0 }.flatMap { Tile.stage(at: $0) == nil ? nil : $0 } : nil
    }
    var shown: CGRect?  // what the running stream shows
    // note: what the strip says in place of the name (a wait, a paused look, a close Chrome refused). paused:
    // shown by the veil; forced = set by do=paused, so refresh leaves it alone. unveil: it took over a
    // placeholder, its first picture fades in. closing: faded out at a close, the window not yet gone. tilt:
    // degrees, under cards of a pile only. expect: a launch placeholder (id 0) waits for this window.
    // lastPicture: under Tile.lock, when the newest picture came. See Loader.swift and Stacks.swift.
    var note: String?
    var paused: Paused? {
        didSet {
            if paused != nil {
                Tile.lock.lock()
                directFeed = nil
                Tile.lock.unlock()
            }
        }
    }
    // Conceal.swift: the glass over hidden contents; frostSpot: you show it again, and it draws back to this point
    var frost: Frost?, frostSpot: CGPoint?
    var forced = false, veil: CALayer?, shimmer: CALayer?, sneak: CALayer?, badge: CALayer?,
        // says: a placeholder's line in its middle; its superlayer is the placeholder's face (Loader.swift)
        opener: CALayer?, says: CATextLayer?, cross: CALayer?  // cross: a moved-out window's card (MoveOut.swift)
    var unveil = false
    var closing = false {
        didSet {
            if closing {
                Tile.lock.lock()
                directFeed = nil
                Tile.lock.unlock()
            }
        }
    }
    var tilt: CGFloat = 0, expect = CGWindowID(0), lastPicture = 0.0
    static var stopped: ((Tile) -> Void)?  // the canvas watches a stopped stream for the Stale look
    /// Stop sharing in the menu bar stops Chukki until a click on a tile (Loader.swift wakeUp); before, a new
    /// stream came within 1 s.
    static let ending = DispatchGroup()  // the stops under way: a quit waits for them
    static func end(_ s: SCStream?, output: SCStreamOutput? = nil) {
        guard let s else { return }
        if let output { try? s.removeStreamOutput(output, type: .screen) }
        ending.enter()
        s.stopCapture { _ in ending.leave() }
    }
    /// Enters `group` and leaves once every setup/rest block already queued on this tile's `setupQueue` has run.
    func drainSetup(in group: DispatchGroup) {
        setupQueue.async(group: group) {}
    }
    /// Drains `Tile.setup`, `Tile.startQueue`, optionally `Ears.setupQueue`, and every given tile's `setupQueue`
    /// into `group`.
    static func drainAllSetups(tiles: [Tile], includeEars: Bool = false, in group: DispatchGroup) {
        Tile.setup.async(group: group) {}
        Tile.startQueue.async(group: group) {}
        if includeEars { Ears.drainSetup(in: group) }
        for t in tiles { t.drainSetup(in: group) }
    }

    /// Minimum delay (seconds) before starting a brand-new `SCStream` (`startCapture`) so `replayd`'s
    /// sharing-session menu-bar update never collides with WindowServer's Space or display CA fence batches.
    /// - `0 -> 1` (no active stream yet): wait for `DisplayGate` quiet AND >= 0.5 s after Space change.
    /// - `1 -> N` (anchor already live): wait >= 0.5 s after Space change AND defer past real hardware display
    ///   reconfigs (`hardwareGateRemaining`), while allowing a single `priority` (focus / PageFull) replacement
    ///   stream to proceed smoothly once an active stream already holds the sharing session.
    static func streamStartDelay(
        activeStreams: Int, displayGateRemaining: Double, sinceSpaceChange: Double,
        hardwareGateRemaining: Double = 0, priority: Bool = false
    ) -> Double {
        let spaceWait = sinceSpaceChange >= 0 && sinceSpaceChange < 0.5 ? 0.5 - sinceSpaceChange : 0
        if activeStreams == 0 {
            return max(max(0, displayGateRemaining), spaceWait)
        }
        let hwWait = priority ? 0 : max(0, hardwareGateRemaining)
        return max(hwWait, spaceWait)
    }
    static var quitting = false  // under Tile.lock: no new stream from here on (applicationWillTerminate)
    static var held = false, hold: (() -> Void)?
    // a second new stream sent nothing either: the canvas counts these (macOS capture may be down)
    static var silent: (() -> Void)?

    /// fresh = make a new stream also when the old one could be changed (its pictures stayed at the old size).
    /// Returns true once `lod` was applied, or false if skipped, capped, or deferred behind a Space/display fence.
    @discardableResult
    func setLOD(_ l: LOD, fresh: Bool = false, priority: Bool = false) -> Bool {
        guard paused != .concealed else { return false }  // nobody sees it: no stream, whoever asks
        // closing: its window may be gone already; a tile that comes back gets its level at the next frame.
        // Never start or reconfigure a stream while asleep, or with zero rate/resolution (1/0 runs uncapped).
        guard !Tile.held, !(Tile.isSystemAsleep?() ?? false), !closing, paused != .shared, l.fps > 0, l.res > 0 else {
            return false
        }
        // lod stays as it was: updateLOD at the click (or the end of Shared) gives each tile its level
        let part = part
        let on = part.flatMap(Tile.stage(at:))
        // review: no app, no grow (the whole stage would show the floor)
        let grown = part != nil && reach != nil && window?.owningApplication != nil
        let activeMiniCrop = part != nil && !grown ? miniCrop : nil
        let bypassCap = priority || isPriority || l.fps >= Tile.activeMaxHz
        // All live streams stay on fastCaptureQueue so promoting 1/10/30 fps -> 120 fps is an in-place
        // < 2 ms updateConfiguration instead of tearing down and hitting the 500 ms Space gate.
        Tile.lock.lock()
        let curHasStream = stream != nil
        let curStreamIsPart = streamIsPart
        let curActiveStreams = Tile.activeStreams
        let lastSpace = Tile._lastSpaceChangeAt
        let wasOffSpaceDesired = offSpaceDesired
        let overCap = !bypassCap && !curHasStream && curActiveStreams >= Tile.maxLiveStreams
        Tile.lock.unlock()
        let wantOffSpaceDesired = offSpaceSlow && l.fps == 1
        let pxScale = max(1, min(CGFloat(currentStageScale), Tile.captureScale))
        guard
            fresh || l != lod || part != shown || size != streamSize
                || (streamScale > 0 && pxScale != streamScale) || filterDue
                || activeMiniCrop != shownMiniCrop || wasOffSpaceDesired != wantOffSpaceDesired
        else { return false }
        // Enforce the replayd-safe live stream cap and Space/display CA-fence start gate before mutating lod/shown
        // so deferred tiles retry cleanly once a slot opens or the fence resolves. Focused / full-screen tiles bypass
        // the cap even when capped to 60 fps on 4K or PageFull.
        if overCap {
            log("stream: window \(id) deferred, \(Tile.maxLiveStreams) live streams active")
            return false
        }
        let same = !fresh && (curHasStream ? curStreamIsPart == (part != nil) : (shown == nil) == (part == nil))
        let willStartNewStream = !curHasStream || !same
        var shouldGate = window != nil
        #if HOOKS
            shouldGate = shouldGate || testForceDeferWindow
        #endif
        if shouldGate, willStartNewStream {
            let now = CACurrentMediaTime()
            let gateRemaining = DisplayGate.remainingForStreamStart(at: now)
            let delay = Tile.streamStartDelay(
                activeStreams: curActiveStreams,
                displayGateRemaining: gateRemaining,
                sinceSpaceChange: now - lastSpace,
                hardwareGateRemaining: gateRemaining,
                priority: priority || isPriority)
            if delay > 0.005 {
                deferredFresh = deferredFresh || fresh
                deferredPriority = deferredPriority || priority
                deferredLOD = l
                // Reschedule if the deadline extended OR tightened (e.g. a deferred non-priority tile gets focused
                // and upgraded to `priority: true`, dropping the 2.6 s hardware gate down to the 0.5 s Space gate).
                let targetAt = now + delay
                if startDeferUntil <= now || targetAt > startDeferUntil + 0.02 || targetAt + 0.02 < startDeferUntil {
                    startDeferUntil = targetAt
                    startDeferGen &+= 1
                    let myDeferGen = startDeferGen
                    let deferLodGen = lodGen
                    if hooks {
                        log("stream: window \(id) start deferred \(Int(delay * 1000)) ms (active=\(curActiveStreams))")
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.02) { [weak self] in
                        guard let self, self.startDeferGen == myDeferGen else { return }
                        let needFresh = self.deferredFresh
                        let needPriority = self.deferredPriority
                        let fallbackLOD = self.deferredLOD ?? l
                        self.startDeferUntil = 0
                        self.deferredFresh = false
                        self.deferredPriority = false
                        self.deferredLOD = nil
                        guard !self.closed, !Tile.quitting, !(Tile.isSystemAsleep?() ?? false),
                            !(Tile.isOutOfSight?() ?? false)
                        else { return }
                        if needFresh, self.lodGen == deferLodGen {
                            let target =
                                self.pipOnly
                                ? (self.wanted.fps > 0 && self.wanted.res > 0 ? self.wanted : fallbackLOD)
                                : self.wanted
                            if target.fps > 0, target.res > 0 {
                                self.setLOD(target, fresh: true, priority: needPriority)
                            }
                        } else if self.pipOnly {
                            if fallbackLOD.fps > 0, fallbackLOD.res > 0 {
                                self.setLOD(fallbackLOD, fresh: needFresh, priority: needPriority)
                            }
                        } else if self.wanted.fps > 0, self.wanted.res > 0 {
                            Tile.onStreamSlotFreed?()
                        }
                    }
                }
                return false
            }
        }
        let prevLOD = lod
        let prevShown = shown
        let prevShownMiniCrop = shownMiniCrop
        let prevStreamSize = streamSize
        let prevStreamScale = streamScale
        let prevPx = px
        let prevFilterAlone = filterAlone
        let prevFilterOn = filterOn
        startDeferUntil = 0
        startDeferGen &+= 1
        deferredFresh = false
        deferredPriority = false
        deferredLOD = nil
        lod = l
        lodGen += 1
        let gen = lodGen
        lodAt = CACurrentMediaTime()
        streamSize = size
        streamScale = pxScale
        // No gap is counted across a stream change. The waiting pictures go only at a new rate: a menu's
        // grow or a heal kept them, and dropping them showed 1 to 2 repeats. The newest stays: on a page
        // that went still it may be the last one sent.
        let wantFast = l.fps >= Tile.activeMaxHz
        Tile.lock.lock()
        let prevFast = fast
        let prevStreamFps = streamFps
        let prevOffSpaceDesired = offSpaceDesired
        activeLodGen = gen
        if fast != wantFast { if let p = Tile.paced.removeValue(forKey: id)?.last { Tile.pending[id] = p.0 } }
        fast = wantFast
        streamFps = l.fps
        if !fast { directFeed = nil }
        lastStageTime = 0
        stretch = 0
        offSpaceDesired = wantOffSpaceDesired
        Tile.reconfigs += 1
        Tile.lock.unlock()
        // Every change of this tile's stream (the load row's reconfigs= counts every tile, per second).
        if hooks { log("reconfig: window \(id)") }
        let w = max(64, Int(size.width * pxScale * l.res))
        let h = max(64, Int(size.height * pxScale * l.res))
        guard let window else { return true }
        let cfg = SCStreamConfiguration()
        // a grown part's two sizes are rounded apart; kept, its picture sat up to 1 pixel off the tile
        // under it
        cfg.preservesAspectRatio = part == nil
        // a window's own shadow would be a dark band around the tile while a menu is open. Menus are drawn
        // flat then
        cfg.ignoreShadowsDisplay = true
        var cropSubRect: CGRect?
        if let part, let mc = activeMiniCrop, !grown {
            let sub = CGRect(
                x: part.minX + mc.minX * part.width,
                y: part.minY + mc.minY * part.height,
                width: mc.width * part.width,
                height: mc.height * part.height
            ).integral.intersection(part)
            if sub.width >= 32, sub.height >= 32 { cropSubRect = sub }
        }
        if let sub = cropSubRect {
            cfg.width = max(64, Int((sub.width * pxScale * l.res).rounded()))
            cfg.height = max(64, Int((sub.height * pxScale * l.res).rounded()))
            shapes.removeAll { abs($0.w - cfg.width) <= 2 && abs($0.h - cfg.height) <= 2 }
        } else if grown, let g = reach, let r = region {  // the same sharpness: more pixels for the grown part
            cfg.width = Int((CGFloat(w) * g.width / r.width).rounded())
            cfg.height = Int((CGFloat(h) * g.height / r.height).rounded())
            shapes = shapes.suffix(3) + [(cfg.width, cfg.height, g)]
        } else if let room, part != nil {
            cfg.width = max(64, Int(room.width * pxScale * l.res))
            cfg.height = h
            Tile.lock.lock()
            roomPx = (cfg.width, cfg.height)
            Tile.lock.unlock()
        } else {
            cfg.width = w
            cfg.height = h
            shapes.removeAll { abs($0.w - w) <= 2 && abs($0.h - h) <= 2 }
        }  // review: a picture of the window alone never counts as grown
        if px.w != cfg.width || px.h != cfg.height {
            px = (cfg.width, cfg.height)
            if hooks { log("stream: window \(id) \(cfg.width)x\(cfg.height) px") }
        }  // tests/screen.sh H5
        // A part of the stage at the stage's rate: half a stage frame. At exactly one frame the stream
        // refused frames that came a little early (measured: gate 1/120 sent 97 to 111 of 120, 1/240 116 to
        // 120). The window's own surface: windowGate. Off-space anchor holds 1 frame / 60 s so macOS keeps
        // its sharing session alive across Space switches without rebuilding the menu-bar Live Activity.
        let capHz = max(1, min(stageHz, Tile.activeMaxHz))
        cfg.minimumFrameInterval =
            offSpaceSlow && l.fps == 1
            ? CMTime(value: 60, timescale: 1)
            : CMTime(
                value: 1,
                timescale: CMTimeScale(
                    part == nil && l.fps >= capHz ? capHz * 11 / 10 : Tile.gate(l.fps, maxHz: capHz)))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.backgroundColor = CGColor.clear
        // the canvas draws the pointer itself, one picture behind your hand: a pointer inside the capture
        // is about 3 behind
        cfg.showsCursor = false
        // Keep queueDepth >= 4 on active multi-fps streams (>= 3 on 1 fps / off-space anchor) so retained
        // displayedSampleBuffer, pending, and unsure never pin every buffer in replayd's pool simultaneously.
        cfg.queueDepth = max(Tile.pool(l.fps, maxHz: capHz), l.fps > 1 ? 4 : 3)
        cfg.ignoreShadowsSingleWindow = true
        cfg.scalesToFit = true
        if #available(macOS 14.2, *) {
            if part == nil { cfg.includeChildWindows = false }
            cfg.shouldBeOpaque = false
        }
        if let sub = cropSubRect, let o = on?.at {
            cfg.sourceRect = sub.offsetBy(dx: -o.x, dy: -o.y)
        } else if let part, let o = on?.at {
            cfg.sourceRect = part.offsetBy(dx: -o.x, dy: -o.y)
        }
        let sides: [CGPoint]? =
            pipOnly || cropSubRect != nil || room != nil  // in a room the window leaves its right side open
            ? nil
            : part.flatMap { p in
                region.map { r in Tile.edgeProbes(window: r, in: p) }
            }
                ?? (size.width > 0 && size.height > 0
                    ? Tile.edgeProbes(
                        window: CGRect(origin: .zero, size: size), in: CGRect(origin: .zero, size: size))
                    : nil)
        let newEdges: EdgeCheck? = sides.map { (cfg.width, cfg.height, $0, grown) }
        // Keep `shouldBeOpaque` false (ScreenCaptureKit default): Chrome's macOS 27 window corners are rounder than
        // `Chrome.radius`, so forcing opaque capture fills the corner gap with solid white on every tile.
        Tile.lock.lock()
        let prevEdges = edges
        // For in-place reconfigs (`same`), update `edges` now; for brand-new streams, hand off `edges -> retiringEdges`
        // atomically when `stream` swaps on `startQueue` so the old stream never loses its gap check mid-transition.
        if same { edges = newEdges }
        let prevMiniTarget = miniCropTarget
        let prevStaleMiniTarget = staleMiniCropTarget
        miniCropTarget = cropSubRect != nil ? (cfg.width, cfg.height) : nil
        if cropSubRect == nil { miniCropPending = nil }
        // Keep prior crop dimensions until a frame matching the new target arrives so trailing cropped frames
        // during async SCStream uncrop or MiniPlayer resize never overwrite t.layer.contents or double-crop.
        if let prevMiniTarget, !pictureFits(cfg.width, cfg.height, prevMiniTarget) {
            staleMiniCropTarget = prevMiniTarget
        } else if cropSubRect == nil {
            staleMiniCropTarget = nil
        }
        Tile.lock.unlock()
        shown = part
        shownMiniCrop = cropSubRect != nil ? activeMiniCrop : nil
        // In-place reconfigs run directly on this tile's serial setupQueue (<2 ms), while brand-new SCStream
        // starts serialize through Tile.startQueue so concurrent starts never race into replayd.
        let stage = on?.d
        let app = window.owningApplication
        // Chrome's windows alone, without the other tiles'. Every window over it (an input method's list,
        // the emoji palette, a passkey panel) only while one lies over the window you are in, else a
        // password manager left on the hidden display showed in its tile all the time. The rest is clear
        // (alpha 0) and the clear corners show the tile's colour (Tokens.placeholder). The other tiles are
        // read at each change; newcomer: a window that comes to this place asks for one. An exception turns
        // the rule round: a window of another app in that list is shown, not left out (Spotify's page in a
        // minimized window's tile), so only this app's go in.
        let alone = alone
        let others = Tile.others?(self) ?? []
        let refilter =
            alone != filterAlone || newcomer || stage != nil && stage?.displayID != filterOn
            || (pipOnly && filterOn != stage?.displayID)
        filterAlone = alone
        filterOn = stage?.displayID
        newcomer = false
        func onStage(_ stage: SCDisplay) -> SCContentFilter {
            let filter: SCContentFilter
            // Native floating PiP windows (notably Firefox/Gecko) omit hardware video layers under
            // desktopIndependentWindow capture, so capture the PiP window as composited on its hidden display.
            if pipOnly {
                filter = SCContentFilter(display: stage, including: [window])
            } else if alone, let app {
                filter = SCContentFilter(
                    display: stage, including: [app],
                    exceptingWindows: others.filter { $0.owningApplication?.processID == app.processID })
            } else {
                filter = SCContentFilter(display: stage, excludingWindows: others)
            }
            if #available(macOS 14.2, *) { filter.includeMenuBar = false }
            return filter
        }
        let workItem = DispatchWorkItem(qos: bypassCap ? .userInteractive : .userInitiated) { [weak self] in
            guard let self else { return }
            func rollbackLocked() {
                guard self.activeLodGen == gen else { return }
                self.fast = prevFast
                self.streamFps = prevStreamFps
                self.offSpaceDesired = prevOffSpaceDesired
                if same { self.edges = prevEdges }
                self.miniCropTarget = prevMiniTarget
                self.staleMiniCropTarget = prevStaleMiniTarget
            }
            func rollbackMain(clearToZero: Bool, retry: Bool = false) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.lodGen == gen else { return }
                    self.lod = clearToZero ? LOD(res: 0, fps: 0) : prevLOD
                    self.shown = clearToZero ? nil : prevShown
                    self.shownMiniCrop = clearToZero ? nil : prevShownMiniCrop
                    self.streamSize = prevStreamSize
                    self.streamScale = prevStreamScale
                    self.px = prevPx
                    self.filterAlone = prevFilterAlone
                    self.filterOn = prevFilterOn
                    guard retry, !self.closed, !Tile.quitting, !(Tile.isSystemAsleep?() ?? false),
                        !(Tile.isOutOfSight?() ?? false)
                    else { return }
                    let target =
                        self.pipOnly
                        ? (self.wanted.fps > 0 && self.wanted.res > 0 ? self.wanted : l)
                        : self.wanted
                    if target.fps > 0, target.res > 0 {
                        self.setLOD(target, fresh: fresh, priority: priority)
                    }
                }
            }
            Tile.lock.lock()
            let cur = self.stream
            let gone = self.closed || Tile.quitting
            let lost = self.lost
            let canReuse = cur != nil && same && self.streamIsPart == (part != nil)
            // Atomic check-and-reserve under Tile.lock eliminates TOCTOU races across concurrent per-tile setupQueues.
            let overCap = !canReuse && !bypassCap && cur == nil && Tile.activeStreams >= Tile.maxLiveStreams
            var reservedSlot = false
            if !gone && !canReuse && !overCap && cur == nil {
                Tile.activeStreams += 1
                reservedSlot = true
            }
            if !gone && overCap { rollbackLocked() }
            Tile.lock.unlock()
            guard !gone else { return }
            if overCap {
                log("stream: window \(self.id) deferred atomically, \(Tile.maxLiveStreams) live streams active")
                rollbackMain(clearToZero: true)
                return
            }
            // the filter first (same size), then the size: no picture of a part cut to the wrong place
            if let cur, canReuse {
                if (wasOffSpaceDesired && !wantOffSpaceDesired) || l.fps > prevStreamFps {
                    self.resetCaptureIdleState()
                }
                self.lastCfg = cfg
                let size = { (then: @escaping () -> Void) in
                    cur.updateConfiguration(cfg) { err in
                        if let err { log("reconfigure error \(self.id): \(err.localizedDescription)") }
                        then()
                    }
                }
                let filter = { (s: SCDisplay, then: @escaping () -> Void) in
                    cur.updateContentFilter(onStage(s)) { err in
                        if let err { log("refilter error \(self.id): \(err.localizedDescription)") }
                        self.lookBack()
                        then()
                    }
                }
                // A grow: the filter first, then the size. A shrink: the size first, then the
                // filter, so every grown frame still has Chrome's windows alone and the spill never
                // shows the stage's floor (flicker after a pick).
                if !refilter || stage == nil {
                    size {}
                } else if let stage, grown {
                    filter(stage) { size {} }
                } else if let stage {
                    size { filter(stage) {} }
                }
                return
            }
            // Closing 56 windows at once: Chrome takes a window off the screen seconds before it is
            // gone, and 22 new streams for such windows failed to start. macOS's capture service keeps
            // 9 pipes for each until it restarts; at about 25 no app can capture. Every caller comes
            // through here.
            if lost, !onScreen(self.id) {
                Tile.lock.lock()
                if reservedSlot { Tile.activeStreams = max(0, Tile.activeStreams - 1) }
                rollbackLocked()
                Tile.lock.unlock()
                rollbackMain(clearToZero: true)
                return log("stream: window \(self.id) is on no screen, no new stream")
            }
            // First stream, or the tile got or lost the keyboard (window alone <-> part of the stage):
            // a new stream. The old stream keeps the tile's picture alive until the new one has its
            // first picture, so the tile never freezes. Serialize brand-new starts through Tile.startQueue
            // so two tiles never invoke replayd's sharing-session start concurrently.
            let initialFilter =
                part != nil
                ? (stage.map(onStage) ?? SCContentFilter(desktopIndependentWindow: window))
                : SCContentFilter(desktopIndependentWindow: window)
            let sampleQueue = self.fastCaptureQueue
            var startedStream: SCStream?
            var staleToEnd: SCStream?
            Tile.startQueue.sync {
                Tile.lock.lock()
                let superseded = self.closed || Tile.quitting || self.activeLodGen != gen
                if superseded {
                    if reservedSlot { Tile.activeStreams = max(0, Tile.activeStreams - 1) }
                    Tile.lock.unlock()
                    return
                }
                // Re-check the Space/display CA-fence gate inside startQueue so a transition landing while this
                // tile waited behind another tile's startCapture never launches mid-fence.
                let activeBeforeMe = max(0, Tile.activeStreams - (reservedSlot ? 1 : 0))
                let nowInFlight = CACurrentMediaTime()
                let gateRemaining = DisplayGate.remainingForStreamStart(at: nowInFlight)
                let inFlightDelay = Tile.streamStartDelay(
                    activeStreams: activeBeforeMe,
                    displayGateRemaining: gateRemaining,
                    sinceSpaceChange: nowInFlight - Tile._lastSpaceChangeAt,
                    hardwareGateRemaining: gateRemaining,
                    priority: priority || self._priority)
                if inFlightDelay > 0.005 {
                    if reservedSlot { Tile.activeStreams = max(0, Tile.activeStreams - 1) }
                    rollbackLocked()
                    Tile.lock.unlock()
                    rollbackMain(clearToZero: false, retry: true)
                    return
                }
                self.lost = false
                let s = SCStream(filter: initialFilter, configuration: cfg, delegate: self)
                try? s.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
                staleToEnd = self.retiring
                self.retiring = self.stream
                self.retiringEdges = self.edges
                self.retiringIsPart = self.streamIsPart
                let prevStreamIsPart = self.streamIsPart
                if !reservedSlot && self.stream == nil { Tile.activeStreams += 1 }
                self.stream = s
                self.edges = newEdges
                self.streamIsPart = part != nil
                self.heard = nil  // review: an id of a freed stream could be reused by the next one
                Tile.lock.unlock()
                self.lastCfg = cfg
                startedStream = s
                let up = DispatchSemaphore(value: 0)
                s.startCapture { err in
                    if err == nil {
                        var orphan = false
                        Tile.lock.lock()
                        self.refused = 0
                        orphan = self.stream !== s && self.retiring !== s
                        Tile.lock.unlock()
                        if orphan {
                            Tile.end(s, output: self)
                        } else {
                            // Arm the silent-stream watchdog only after startCapture actually succeeds, scaled up
                            // under pressure so slow replayd startups aren't torn down before their first frame.
                            let me = ObjectIdentifier(s)
                            let wait = Tile.silentStreamTimeout(pressureActive: SystemPressure.isActive())
                            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self = self] in
                                guard let self, !Tile.quitting, !(Tile.isSystemAsleep?() ?? false),
                                    !(Tile.isOutOfSight?() ?? false), !self.offSpaceSlow
                                else { return }
                                Tile.lock.lock()
                                let silent = self.stream === s && self.heard != me && !self.closed
                                Tile.lock.unlock()
                                guard silent else { return }
                                log(
                                    "stream: window \(self.id) sent nothing \(wait) s after startCapture\(fresh ? ", and none after one more: left to the Stale watch" : ", one more")"
                                )
                                if !fresh {
                                    if self.lod.fps > 0, self.lod.res > 0 { self.setLOD(self.lod, fresh: true) }
                                } else {
                                    Tile.stopped?(self)
                                    Tile.silent?()
                                }  // the Stale look, and its new stream at 5 s
                            }
                        }
                    }
                    if let err {
                        log("capture error \(self.id): \(err.localizedDescription)")
                        var freed = false
                        var rollback = false
                        var restoredPrev = false
                        var tries = 0
                        var goneNow = false
                        Tile.lock.lock()
                        self.lost = true
                        goneNow = self.closed || Tile.quitting
                        if self.stream === s {
                            if self.activeLodGen == gen {
                                self.fast = prevFast
                                self.streamFps = prevStreamFps
                                self.offSpaceDesired = prevOffSpaceDesired
                                self.miniCropTarget = prevMiniTarget
                                self.staleMiniCropTarget = prevStaleMiniTarget
                            }
                            if let prev = self.retiring {
                                self.stream = prev
                                self.edges = self.retiringEdges
                                self.retiring = nil
                                self.retiringEdges = nil
                                self.retiringIsPart = false
                                self.streamIsPart = prevStreamIsPart
                                self.refused += 1
                                tries = self.refused
                                restoredPrev = true
                            } else {
                                self.stream = nil
                                self.edges = nil
                                self.retiringIsPart = false
                                self.streamIsPart = false
                                self.fast = false
                                self.streamFps = 0
                                self.offSpaceDesired = false
                                Tile.activeStreams = max(0, Tile.activeStreams - 1)
                                freed = true
                                rollback = true
                            }
                        }
                        Tile.lock.unlock()
                        // Detach output without stopCapture/Tile.ending since startCapture already failed.
                        try? s.removeStreamOutput(self, type: .screen)
                        // the old stream runs on, at its old rate and size: ask again, not at once
                        if Tile.mayAskAgain(refused: tries), !goneNow {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self = self] in
                                guard let self, self.lodGen == gen else { return }
                                self.lod = LOD(res: 0, fps: 0)
                                self.shown = nil
                                Tile.onStreamSlotFreed?()
                            }
                        } else if restoredPrev, !goneNow {
                            rollbackMain(clearToZero: false)
                        }
                        if rollback || freed {
                            DispatchQueue.main.async { [weak self = self] in
                                if let self, rollback, self.lodGen == gen {
                                    self.lod = LOD(res: 0, fps: 0)
                                    self.shown = nil
                                }
                                if let self, rollback, !goneNow { Tile.stopped?(self) }
                                if freed, !(Tile.isSystemAsleep?() ?? false) { Tile.onStreamSlotFreed?() }
                            }
                        }
                    }
                    up.signal()
                }
                // A rate change sent while the start was still running was lost with no error (asked 120,
                // got 20 a second for 17 s). So both this tile's queue and subsequent brand-new starts wait
                // for startCapture (28 to 64 ms, measured).
                _ = up.wait(timeout: .now() + 1)
            }
            if let stale = staleToEnd { Tile.setup.async { Tile.end(stale, output: self) } }
            guard startedStream != nil else { return }
        }
        setupQueue.async(execute: workItem)
        return true
    }

    // Cached CFString attachment keys for zero-allocation CFDictionary lookup on every 120 Hz SCStream callback.
    private static let kSCStatus = SCStreamFrameInfo.status.rawValue as CFString
    private static let kSCDirtyRects = SCStreamFrameInfo.dirtyRects.rawValue as CFString
    private static let kSCDisplayTime = SCStreamFrameInfo.displayTime.rawValue as CFString
    private static let kSCContentRect = SCStreamFrameInfo.contentRect.rawValue as CFString
    private static let kSCContentScale = SCStreamFrameInfo.contentScale.rawValue as CFString
    private static let kSCScaleFactor = SCStreamFrameInfo.scaleFactor.rawValue as CFString
    private static let kSCScreenRect = SCStreamFrameInfo.screenRect.rawValue as CFString

    @inline(__always)
    private static func sampleAttachments(_ sb: CMSampleBuffer) -> CFDictionary? {
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false),
            CFArrayGetCount(arr) > 0,
            let raw = CFArrayGetValueAtIndex(arr, 0),
            CFGetTypeID(unsafeBitCast(raw, to: CFTypeRef.self)) == CFDictionaryGetTypeID()
        else { return nil }
        return unsafeBitCast(raw, to: CFDictionary.self)
    }
    @inline(__always)
    private static func cfValue(_ d: CFDictionary, _ key: CFString) -> UnsafeRawPointer? {
        CFDictionaryGetValue(d, Unmanaged.passUnretained(key).toOpaque())
    }
    @inline(__always)
    private static func cfInt(_ d: CFDictionary, _ key: CFString) -> Int? {
        guard let raw = cfValue(d, key),
            CFGetTypeID(unsafeBitCast(raw, to: CFTypeRef.self)) == CFNumberGetTypeID()
        else { return nil }
        var v: Int = 0
        return CFNumberGetValue(unsafeBitCast(raw, to: CFNumber.self), .nsIntegerType, &v) ? v : nil
    }
    @inline(__always)
    private static func cfUInt64(_ d: CFDictionary, _ key: CFString) -> UInt64? {
        guard let raw = cfValue(d, key),
            CFGetTypeID(unsafeBitCast(raw, to: CFTypeRef.self)) == CFNumberGetTypeID()
        else { return nil }
        var v: Int64 = 0
        if CFNumberGetValue(unsafeBitCast(raw, to: CFNumber.self), .sInt64Type, &v) {
            return UInt64(bitPattern: v)
        }
        return (unsafeBitCast(raw, to: NSNumber.self)).uint64Value
    }
    @inline(__always)
    private static func cfDouble(_ d: CFDictionary, _ key: CFString) -> Double? {
        guard let raw = cfValue(d, key),
            CFGetTypeID(unsafeBitCast(raw, to: CFTypeRef.self)) == CFNumberGetTypeID()
        else { return nil }
        var v: Double = 0
        return CFNumberGetValue(unsafeBitCast(raw, to: CFNumber.self), .float64Type, &v) ? v : nil
    }
    @inline(__always)
    private static func cfArray(_ d: CFDictionary, _ key: CFString) -> CFArray? {
        guard let raw = cfValue(d, key),
            CFGetTypeID(unsafeBitCast(raw, to: CFTypeRef.self)) == CFArrayGetTypeID()
        else { return nil }
        return unsafeBitCast(raw, to: CFArray.self)
    }
    @inline(__always)
    private static func cfRectFromRaw(_ raw: UnsafeRawPointer?) -> CGRect? {
        guard let raw,
            CFGetTypeID(unsafeBitCast(raw, to: CFTypeRef.self)) == CFDictionaryGetTypeID()
        else { return nil }
        return CGRect(dictionaryRepresentation: unsafeBitCast(raw, to: CFDictionary.self))
    }
    @inline(__always)
    private static func cfRect(_ d: CFDictionary, _ key: CFString) -> CGRect? {
        cfRectFromRaw(cfValue(d, key))
    }

    /// Pure gate for the 16 KB `videoDigestChange` fast path: decoupled from static `pointerActive` (`inside === t`)
    /// so hands-off focused video/animation uses WyHash instead of full-frame `crc32_z`, while any mouse, scroll, or
    /// key event wakes full-density scanning on frame 0 via `recentDirectInput`.
    static func allowFastVideoPath(
        sure: Bool, inputIdle: Double, scrollIdle: Double, keyIdle: Double, recentDirectInput: Bool, sinceLast: Double
    ) -> Bool {
        !sure && !recentDirectInput && inputIdle > 1.5 && scrollIdle > 1.5 && keyIdle > 1.5 && sinceLast < 0.07
    }

    /// Skip bitmask for deeply idle static or low-frequency (1–2 Hz caret/clock) frames once hands have been idle > 2 s:
    /// - Pure static (`quiet > activeHz * 2`): ~15 Hz (`7` at 120 Hz) after 2 s, ~7.5 Hz (`15`) after 5 s.
    /// - Sparse 1–2 Hz caret/clock (`sparseIdle > activeHz * 2`, `recentDiffCount <= 2`): steps `3 -> 7 -> 15` at
    ///   120 Hz (`1 -> 3 -> 7` at 60 Hz), waking instantly on any direct input or > 2 diff burst.
    /// - `pointerActive`: caps conservatively only when explicitly passed `true` for active interaction.
    static func deepIdleSkipMask(
        quiet: Int, activeHz: Int, pointerActive: Bool = false, sparseIdle: Int = 0, recentDiffCount: Int = 0
    ) -> Int {
        if pointerActive {
            return activeHz >= 100 ? 1 : 0
        }
        if quiet > activeHz * 2 {
            if quiet > activeHz * 5 {
                return activeHz >= 100 ? 15 : activeHz >= 50 ? 7 : 3
            }
            return activeHz >= 100 ? 7 : activeHz >= 50 ? 3 : 1
        }
        guard sparseIdle > activeHz * 2, recentDiffCount <= 2 else { return 0 }
        if sparseIdle > activeHz * 6 {
            return activeHz >= 100 ? 15 : activeHz >= 50 ? 7 : 3
        }
        if sparseIdle > activeHz * 4 {
            return activeHz >= 100 ? 7 : activeHz >= 50 ? 3 : 1
        }
        return activeHz >= 100 ? 3 : activeHz >= 50 ? 1 : 0
    }

    /// Under Tile.lock, at the stage's rate only. The stage frame's time (mach units) gives the frames the
    /// stream never sent. That does not show a pool that is too small: macOS also skips frames of a page that stands
    /// still.
    func count(_ a: CFDictionary) {
        guard fast, let t = Tile.cfUInt64(a, Tile.kSCDisplayTime), t > lastStageTime else { return }
        let ms = { (d: UInt64) in Double(d) / Double(Tile.second) * 1000 }
        let effectiveHz = max(min(stageHz, Tile._activeMaxHz), 1)
        let period = 1000 / Double(effectiveHz)
        if lastStageTime > 0 {
            let gap = ms(t - lastStageTime)
            if gap > period * 1.5 {
                let k = Int((gap / period).rounded()) - 1
                skipped += k
                stretch += k
            }
        }
        lastStageTime = t
    }

    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        handleSampleBuffer(sb, of: type, from: s, streamID: ObjectIdentifier(s))
    }

    private func handleSampleBuffer(
        _ sb: CMSampleBuffer, of type: SCStreamOutputType, from s: SCStream?, streamID: ObjectIdentifier,
        testCurrent: Bool = false, testIdle: (input: Double, key: Double, scroll: Double)? = nil
    ) {
        let a = Tile.sampleAttachments(sb)
        let status = a.flatMap { Tile.cfInt($0, Tile.kSCStatus) }.flatMap(SCFrameStatus.init(rawValue:))
        let dirtyArr = a.flatMap { Tile.cfArray($0, Tile.kSCDirtyRects) }
        let emptyDirty = dirtyArr.map { CFArrayGetCount($0) == 0 } ?? false
        let idleOrEmpty = status != nil && status != .started && (status != .complete || emptyDirty)
        let pb = (!idleOrEmpty && type == .screen) ? CMSampleBufferGetImageBuffer(sb) : nil
        let surface = pb.flatMap { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }
        let now = CACurrentMediaTime()
        let machNow = mach_absolute_time()

        // Lock #1: coalesce stream identity, timing/idle counters, lid/retiring/probe/watch snapshots into one lock.
        Tile.lock.lock()
        let cur = testCurrent || (s != nil && s === stream)
        if cur { heard = streamID }
        if idleOrEmpty {
            if let st = status, (st == .idle || st == .complete), cur, let a {
                idle += 1
                count(a)
                stretch += 1
            }
            Tile.lock.unlock()
            // The page stopped right after a picture that was passed over on a part of it, or unread: now in full.
            if status == .idle || status == .complete, let last = takeUnsure(streamID) {
                handleSampleBuffer(
                    last, of: type, from: s, streamID: streamID, testCurrent: testCurrent, testIdle: testIdle)
            }
            return
        }
        var stageTime: UInt64 = 0
        if let a, cur, status != nil {
            count(a)
            stageTime = Tile.cfUInt64(a, Tile.kSCDisplayTime) ?? 0
            pictureStageTime = stageTime
        } else {
            stageTime = pictureStageTime
        }
        let lid = lidded || (stageTime > 0 && stageTime < unlidAt) || machNow < holdTill
        let justOpen = !lid && unlidAt > 0 && machNow < unlidAt + 3 * Tile.second
        let old = cur && surface != nil ? retiring : nil  // the old one ends when the new one has a picture
        let odd = strange.map { $0.stream == streamID && machNow < $0.till } == true
        let mine = (cur || (s != nil && s === retiring)) && !lid && !odd
        let quick = fast
        let curFps = streamFps
        let isPartStream = cur ? streamIsPart : (s != nil && s === retiring ? retiringIsPart : false)
        let rawSides = cur ? edges : (s != nil && s === retiring ? retiringEdges : nil)
        let wasExposeFrozen = exposeFrozen
        let watch = watched && !skipVideoLook
        let timed = Tile.recording && (fast || _priority)
        let needProbe = _needsReflowProbe
        let probeSizes = _reflowSizes
        let probeOld = needProbe ? _reflowOld : nil
        let wait = partWait
        let roomSize = roomPx
        let cropTarget = miniCropTarget
        let staleCropTarget = staleMiniCropTarget
        let resetGen = captureResetGen
        let recSink = recordingSink
        if old != nil {
            retiring = nil
            retiringEdges = nil
            retiringIsPart = false
        }
        Tile.lock.unlock()

        // Never block the capture callback on SCStream stopCapture XPC.
        if let old { Tile.setup.async { Tile.end(old, output: self) } }
        guard let pb, let surface else { return }
        if mine, justOpen && flat(surface) { return }

        let bw = CVPixelBufferGetWidth(pb)
        let bh = CVPixelBufferGetHeight(pb)
        let frameContentRect = a.flatMap { Tile.cfRect($0, Tile.kSCContentRect) }
        // Drop single-window frames whose source contentRect aspect ratio diverges > 15% from the capture buffer
        // (Chrome stretching across a 2-slot wide hidden display before AXFullScreen flips).
        if mine, !isPartStream, let cr = frameContentRect,
            Tile.isStretchedFrame(contentRect: cr, bufferWidth: bw, bufferHeight: bh)
        {
            return
        }
        let sides = Tile.effectiveGapEdges(
            rawSides, isPartStream: isPartStream, contentRect: frameContentRect,
            contentScale: a.flatMap { Tile.cfDouble($0, Tile.kSCContentScale) },
            scaleFactor: a.flatMap { Tile.cfDouble($0, Tile.kSCScaleFactor) },
            bufferWidth: bw, bufferHeight: bh)
        var accounted = false
        var stillFrame = false
        var showFrame = false
        var hasPartCrop = false
        var gapChecked = false
        var isGapped = false

        captureStateLock.lock()
        if resetGen != appliedResetGen {
            appliedResetGen = resetGen
            digestValid = false
            videoDigestValid = false
            scrollBandIndex = -1
            videoDigestBanUntil = 0
            videoDigestBanProbe = 0
            recentDiffs = 0
            sparseIdle = 0
            diffClock = (-99.0, -99.0, -99.0)
            unsure = nil
            sure = false
        }
        if headWatch, mine, cur, quick, let a {
            head.look(
                unsafeBitCast(surface, to: IOSurface.self), "window \(id) from macOS",
                place:
                    "\(frameContentRect ?? .zero) x\(Tile.cfDouble(a, Tile.kSCContentScale) ?? 0)"
            )
        }
        if mine, cur, status != nil {
            accounted = true
            let r = dirtyArr.flatMap { arr -> CGRect? in
                guard CFArrayGetCount(arr) == 1 else { return nil }
                return Tile.cfRectFromRaw(CFArrayGetValueAtIndex(arr, 0))
            }
            let all = r.map { Tile.whole($0.size, bw, bh) } ?? false
            // Share one process-wide 100 ms HID idle sample across all live tiles and combine with lock-free
            // direct input/scroll timestamps so macOS 27's 0.5 s CGEventSource lag never drops scroll frames.
            let idleTimes = testIdle ?? Tile.cachedInputIdle(at: now)
            let scrollIdle = idleTimes.scroll
            inputIdle = min(idleTimes.input, scrollIdle)
            keyIdle = idleTimes.key
            let directIdle2s = testIdle.map { $0.input > 2.0 } ?? !Tile.recentDirectInput(within: 2.0, now: now)
            // Never downshift live 120 Hz streams to 4 Hz (reconfiguring SCStream stalls replayd and drops frames),
            // and never skip frames during typing, scrolling, or pointer interaction. When deeply idle with no input
            // for > 2 s, progressively skip redundant static frames while capping interacted tiles conservatively.
            let sinceLast = now - wholeAt
            wholeAt = now
            let activeHz = min(stageHz, max(curFps, 1))
            let fastCadence = quick || curFps >= 20
            let handsIdle2s =
                directIdle2s && scrollIdle > 2.0
                && Tile.restsDeep(inputIdle: inputIdle, keyIdle: keyIdle, sinceLast: sinceLast, hz: activeHz)
            if !handsIdle2s {
                sparseIdle = 0
            }
            let diffsInWindow =
                (now - diffClock.t2 < 0.85 ? 1 : 0) + (now - diffClock.t1 < 0.85 ? 1 : 0)
                + (now - diffClock.t0 < 0.85 ? 1 : 0)
            let effectiveDiffCount = staticSkip == 0 ? max(recentDiffs.nonzeroBitCount, diffsInWindow) : diffsInWindow
            let effectiveSparse = max(sparseIdle, quiet)
            let canDeepIdle =
                old == nil && all && fastCadence && !sure && !wasExposeFrozen && handsIdle2s
                && (quiet > activeHz * 2 || (effectiveSparse > activeHz * 2 && effectiveDiffCount <= 2))
            let deepIdle: Bool
            if canDeepIdle {
                staticSkip &+= 1
                let skipMask = Tile.deepIdleSkipMask(
                    quiet: quiet, activeHz: activeHz, pointerActive: false,
                    sparseIdle: effectiveSparse, recentDiffCount: effectiveDiffCount)
                deepIdle = skipMask > 0
                if skipMask > 0, (staticSkip & skipMask) != 0 {
                    // Still run the O(1) 6-pixel gap check before skipping so hot-corner, trackpad, or F3 Exposé
                    // triggered after >2 s idle freezes on frame 0 without stashing a gapped frame in `unsure`.
                    if let sides {
                        gapChecked = true
                        if Tile.gap(surface, sides) {
                            isGapped = true
                            sure = false
                            captureStateLock.unlock()
                            handleGapDetected()
                            return
                        }
                    }
                    stillFrame = true
                    quiet += 1
                    sparseIdle += 1
                }
            } else {
                deepIdle = false
                staticSkip = 0
            }
            var usedFastVideo = false
            if !stillFrame {
                let row: Int?
                if old != nil || !all {
                    if let sides {
                        gapChecked = true
                        if Tile.gap(surface, sides) { isGapped = true }
                    }
                    if isGapped {
                        row = nil
                    } else {
                        digestValid = false
                        videoDigestValid = false
                        recentDiffs = (recentDiffs << 1) | 1
                        diffClock = (diffClock.t1, diffClock.t2, now)
                        sparseIdle = 0
                        row = 0
                        quiet = 0
                    }
                } else {
                    let allowFastVideo = Tile.allowFastVideoPath(
                        sure: sure, inputIdle: inputIdle, scrollIdle: scrollIdle, keyIdle: keyIdle,
                        recentDirectInput: Tile.recentDirectInput(within: 1.5, now: now), sinceLast: sinceLast)
                    row = look(
                        surface, flowing: !sure && sinceLast < 2.1 / Double(max(activeHz, 1)),
                        fastVideo: allowFastVideo, now: now,
                        sides: sides, gapChecked: &gapChecked, isGapped: &isGapped, usedFastVideo: &usedFastVideo)
                    if !isGapped {
                        if row == nil {
                            if handsIdle2s { sparseIdle += 1 }
                        } else {
                            let rapidBurst = now - diffClock.t2 < 0.25 || now - diffClock.t1 < 0.85
                            diffClock = (diffClock.t1, diffClock.t2, now)
                            if !handsIdle2s || rapidBurst {
                                sparseIdle = 0
                                staticSkip = 0
                            } else {
                                sparseIdle += 1
                            }
                        }
                    }
                }
                if isGapped {
                    sure = false
                    captureStateLock.unlock()
                    handleGapDetected()
                    return
                }
                stillFrame = row == nil
            }
            if stillFrame, wasExposeFrozen {
                if !gapChecked, let sides {
                    gapChecked = true
                    if Tile.gap(surface, sides) { isGapped = true }
                }
                if isGapped {
                    sure = false
                    captureStateLock.unlock()
                    handleGapDetected()
                    return
                }
                // First clean non-gapped frame after Exposé unfreezes even a static page back to live IOSurface.
                stillFrame = false
            }
            unsure =
                stillFrame && !sure && curFps >= 20 && (deepIdle || flow >= 16 || usedFastVideo)
                ? (sb, streamID) : nil
            sure = false
        } else {
            if mine, let sides {
                gapChecked = true
                if Tile.gap(surface, sides) {
                    captureStateLock.unlock()
                    handleGapDetected()
                    return
                }
            }
            unsure = nil
            digestValid = false
            videoDigestValid = false
        }
        if mine, !stillFrame {
            let mark = markPart(surface, a, bw, bh, wait: wait)
            showFrame = mark.show
            // held back, not shown: its repeats are asked again, or they would pass as the same picture for good
            if !showFrame {
                digestValid = false
                videoDigestValid = false
            }
            hasPartCrop = mark.bypassDirect
            if isPartStream, let roomSize, pictureFits(bw, bh, roomSize) { markRoom(surface) }
        }
        captureStateLock.unlock()

        if stillFrame {
            if accounted {
                Tile.lock.lock()
                idle += 1
                stretch += 1
                Tile.lock.unlock()
            }
            return
        }
        // gap: the window is on its way into Mission Control, the Dock, hidden or closing: its last whole picture stays.
        if mine, !gapChecked, Tile.gap(surface, sides) {
            handleGapDetected()
            return
        }
        if let recSink, mine {
            recSink(pb, CMSampleBufferGetPresentationTimeStamp(sb), CGSize(width: bw, height: bh))
        }
        if hooks, old != nil, mine { log("picture: window \(id), first of the new stream") }
        // Off-main reflow probe while resizing so CanvasView.show() never calls IOSurfaceLock on main.
        let reflowResult: (isGutter: Bool, signature: [UInt8], old: Bool?)? =
            (mine && showFrame && needProbe)
            ? (
                isGutterFrame(surface, oldSize: probeSizes.old, newSize: probeSizes.new), surfaceSignature(surface),
                probeOld.flatMap {
                    SurfaceProbe.isOldLayout(
                        unsafeBitCast(surface, to: IOSurface.self), $0, oldSize: probeSizes.old, newSize: probeSizes.new
                    )
                }
            )
            : nil

        if timed, mine, showFrame { Perf.shared.came(at: now, in: id) }  // Debug Mode: a key's picture
        // Lock #2: coalesce frame counters, reflow probe, and either direct Metal fast-path, MiniPlayer crop, or delivery.
        var directTarget: (presenter: Presenter, crop: CGRect)?
        var flushDirect = false
        var hop = false
        var deliverMiniCrop = false
        let isMiniCropped = cropTarget.map { pictureFits(bw, bh, $0) } ?? false
        let isStaleMiniCropped = !isMiniCropped && (staleCropTarget.map { pictureFits(bw, bh, $0) } ?? false)
        Tile.lock.lock()
        if accounted {
            complete += 1
            longest = max(longest, stretch)
            stretch = 0
        }
        let surf = unsafeBitCast(surface, to: IOSurface.self)
        if mine, showFrame, !closed {
            if isStaleMiniCropped {
                // Drop trailing cropped frames after exiting off-screen MiniPlayer crop so t.layer.contents stays intact.
                Tile.pixels += bw * bh
            } else if isMiniCropped {
                staleMiniCropTarget = nil
                miniCropPending = surf
                if !miniCropHopping {
                    miniCropHopping = true
                    deliverMiniCrop = true
                }
                Tile.pixels += bw * bh
                frames += 1
                got = 0
                lastPicture = now
            } else {
                staleMiniCropTarget = nil
                if exposeFrozen {
                    exposeFrozen = false
                    exposeFreezeGen &+= 1
                }
                if let reflowResult { _reflowProbe = reflowResult }
                if Tile.recording { noteCame(now, stageTime) }
                if fast, !hasPartCrop, var feed = directFeed, let p = feed.presenter, p.live,
                    bw == feed.width, bh == feed.height
                {
                    feed.lastSurface = surf
                    feed.lastSampleBuffer = sb
                    feed.frames += 1
                    feed.lastAt = now
                    if stageTime > 0 {
                        let ms = (now - Double(stageTime) / Double(Tile.second)) * 1000
                        if ms > -50, ms < 500 {
                            feed.lagSum += ms
                            feed.lagN += 1
                            feed.lagMax = max(feed.lagMax, ms)
                        }
                    }
                    let flushInterval = feed.reportMeter ? 0.05 : 0.25
                    if !feed.statsFlushPending, now - feed.statsFlushedAt >= flushInterval {
                        feed.statsFlushPending = true
                        flushDirect = true
                    }
                    directFeed = feed
                    directTarget = (p, feed.crop)
                    Tile.pixels += bw * bh
                    frames += 1
                    got = bw
                    lastPicture = now
                } else {
                    directFeed = nil  // this one waits its turn, so the next one must not go past it
                    let frame = PendingFrame(surface: surf, sampleBuffer: sb)
                    if fast {
                        var q = Tile.paced[id] ?? []
                        // The window's own surface comes up to 169 times a second at a 120 Hz stage (measured): Chrome's page
                        // and its other layers land apart in one frame. Two pictures less than half a frame apart are one
                        // frame: the newer replaces the older.
                        if let last = q.last, last.1 > 0, stageTime > last.1,
                            stageTime - last.1 < Tile.pacedDedupWindow(maxHz: min(stageHz, Tile._activeMaxHz))
                        {
                            q[q.count - 1] = (frame, stageTime)
                            overwritten += 1
                        } else {
                            if q.count >= 2 {
                                q.removeFirst()
                                overwritten += 1
                            }
                            q.append((frame, stageTime))
                        }
                        Tile.paced[id] = q
                        Tile.pacedAt = now
                    } else {
                        if Tile.pending[id] != nil { overwritten += 1 }
                        Tile.pending[id] = frame
                    }
                    Tile.pixels += bw * bh
                    frames += 1
                    got = bw
                    lastPicture = now
                    hop = Tile.asleep && !Tile.hopping
                    if hop { Tile.hopping = true }
                }
            }
        }
        Tile.lock.unlock()

        if deliverMiniCrop {
            let tid = id
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                Tile.lock.lock()
                let nextSurf = self.miniCropPending
                self.miniCropPending = nil
                self.miniCropHopping = false
                Tile.lock.unlock()
                if let nextSurf { Tile.onMiniCropFrame?(tid, nextSurf) }
            }
        } else if let directTarget {
            directTarget.presenter.show(surf, from: directTarget.crop, sampleBuffer: sb)
            if flushDirect {
                let tid = id
                DispatchQueue.main.async { Tile.onDirectStats?(tid) }
            }
        } else if hop {
            DispatchQueue.main.async { Tile.show?() }
        }
        if mine, cur, watch, !isMiniCropped { look(surface, now: now) }
    }
    private var head = HeadWatch()  // captureStateLock
    private var inputIdle = 0.0, keyIdle = 0.0, staticSkip = 0, sparseIdle = 0  // captureStateLock
    private var diffClock = (t0: -99.0, t1: -99.0, t2: -99.0)  // captureStateLock: timestamps of last 3 diffs
    private var wholeAt = 0.0  // captureStateLock: when the picture before this one came
    private var lastCfg: SCStreamConfiguration?  // setupQueue
    var videoWatchMeta: (title: String, size: CGSize, offViewRetried: Bool)?  // main thread: MiniPlayer.watchMini

    /// Live 120 Hz streams are never reconfigured down to 4 Hz (reconfiguring SCStream stalls replayd); kept as a
    /// false-returning predicate for compatibility with existing checks.
    static func mayThrottleIdle(
        fast: Bool, quiet: Int, stageHz: Int, inputIdle: Double, media: Media, pointerActive: Bool = false
    ) -> Bool {
        false
    }

    /// A still page may be checked every 2nd picture: no key and no other input for over 2 s, and the picture before
    /// this one came within 2 frames, so the next one is due. A skipped picture is never looked at again: after a
    /// pause in the stream a lone change would stay unseen until the page changed once more.
    static func restsDeep(inputIdle: Double, keyIdle: Double, sinceLast: Double, hz: Int) -> Bool {
        inputIdle > 2.0 && keyIdle > 2.0 && sinceLast < 2.0 / Double(max(hz, 1))
    }

    /// Updates whether the user's pointer is currently inside or hovering this tile and clears deep-idle skipping.
    func setPointerActive(_ on: Bool) {
        Tile.lock.lock()
        let changed = pointerActive != on
        pointerActive = on
        Tile.lock.unlock()
        // off the main thread: the capture queue holds this lock while it asks for the window list
        if changed, on {
            setupQueue.async {
                self.captureStateLock.lock()
                self.staticSkip = 0
                self.sparseIdle = 0
                self.captureStateLock.unlock()
            }
        }
    }

    /// Downshifts the off-space anchor stream in place to 1 frame / 60 s (`queueDepth = 3`, keeping resolution)
    /// so macOS keeps its ScreenCaptureKit sharing session alive across Space switches without rebuilding the
    /// menu-bar Live Activity or starving retained `displayedSampleBuffer`, or restores it to 1 fps on Space return.
    func applyOffSpaceRate(slow: Bool = true) {
        Tile.lock.lock()
        offSpaceDesired = slow
        if slow {
            fast = false
            streamFps = 1
            directFeed = nil
        }
        guard let cur = stream, !closed, !Tile.quitting else {
            Tile.lock.unlock()
            return
        }
        Tile.lock.unlock()
        setupQueue.async { [weak self] in
            guard let self else { return }
            Tile.lock.lock()
            let valid = self.stream === cur && !self.closed && !Tile.quitting && self.offSpaceDesired == slow
            Tile.lock.unlock()
            guard valid, let base = self.lastCfg else { return }
            let interval = slow ? CMTime(value: 60, timescale: 1) : CMTime(value: 1, timescale: 1)
            let depth = max(Tile.pool(1), 3)
            let updated = Tile.copyStreamCfg(base, interval: interval, queueDepth: depth)
            self.lastCfg = updated
            if slow {
                self.captureStateLock.lock()
                self.unsure = nil
                self.captureStateLock.unlock()
            } else {
                self.resetCaptureIdleState()
            }
            cur.updateConfiguration(updated) { err in
                if let err { log("off-space throttle error \(self.id): \(err.localizedDescription)") }
            }
        }
    }

    private func resetCaptureIdleState() {
        captureStateLock.lock()
        quiet = 0
        sparseIdle = 0
        staticSkip = 0
        unsure = nil
        captureStateLock.unlock()
    }

    static func copyStreamCfg(
        _ base: SCStreamConfiguration, interval: CMTime, queueDepth: Int? = nil
    ) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = base.width
        c.height = base.height
        c.preservesAspectRatio = base.preservesAspectRatio
        c.ignoreShadowsDisplay = base.ignoreShadowsDisplay
        c.ignoreShadowsSingleWindow = base.ignoreShadowsSingleWindow
        c.scalesToFit = base.scalesToFit
        c.showsCursor = base.showsCursor
        c.pixelFormat = base.pixelFormat
        c.backgroundColor = CGColor.clear
        c.queueDepth = queueDepth ?? base.queueDepth
        if #available(macOS 14.2, *) {
            c.includeChildWindows = base.includeChildWindows
            c.shouldBeOpaque = false
        }
        if base.sourceRect != .zero { c.sourceRect = base.sourceRect }
        c.minimumFrameInterval = interval
        return c
    }
    /// VideoPart.swift: 8 looks a second, offloaded onto `VideoPart.queue` (.utility) so BFS/grow never stall
    /// the capture callback, and skipped during full-screen video (`skipVideoLook`).
    private func look(_ s: IOSurface, now: Double) {
        let w = s.width
        let h = s.height
        let bpr = s.bytesPerRow
        guard w >= 600, h > 0, bpr >= w * 4,
            s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241 || s.bytesPerElement == 4
        else { return }
        captureStateLock.lock()
        guard now - lookAt > 0.12 else {
            captureStateLock.unlock()
            return
        }
        lookAt = now
        captureStateLock.unlock()
        Tile.lock.lock()
        guard watched, !skipVideoLook, !closed, !videoLookBusy else {
            Tile.lock.unlock()
            return
        }
        videoLookBusy = true
        Tile.lock.unlock()
        s.incrementUseCount()
        VideoPart.queue.async { [weak self] in
            defer {
                s.decrementUseCount()
                if let self {
                    Tile.lock.lock()
                    self.videoLookBusy = false
                    Tile.lock.unlock()
                }
            }
            guard let self else { return }
            Tile.lock.lock()
            var v = self.video
            let gen = self.videoGen
            let active = self.watched && !self.skipVideoLook && !self.closed
            Tile.lock.unlock()
            guard active else { return }
            if Tile.cachedInputIdle(at: CACurrentMediaTime()).scroll < 0.6 {
                v.skip()
            } else {
                guard let p = s.lockedPixels() else { return }
                defer { s.unlock(options: .readOnly, seed: nil) }
                v.look(p, w, h, bpr, scratch: self.videoScratch)
            }
            Tile.lock.lock()
            if self.videoGen == gen { self.video = v }
            Tile.lock.unlock()
        }
    }

    // captureStateLock: the content geometry the window's part was found for, its cached result, and retry timestamp
    private var partFor = "", part0: CGRect?, parted = false, holdFrom = 0.0, partTriedAt = 0.0
    /// How long a picture drawn smaller waits for a sharp one (markPart). Under Tile.lock. Short while the film of a page's
    /// full screen lies over it (PageFilm.swift): Chrome's own small window makes each of them wait.
    var partWait = Tile.partWaits.usual
    static let partWaits = (usual: 0.4, film: 0.1)
    static let partKey = "chukki.part" as CFString
    /// The window's part of a picture that holds its small windows too, in pixels with y down (markPart).
    static func marked(_ s: IOSurface) -> CGRect? {
        (IOSurfaceCopyValue(s, partKey) as? [CGFloat]).flatMap {
            $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil
        }
    }
    /// The same part in a layer's unit space, which has y up.
    static func unit(_ r: CGRect, _ s: IOSurface) -> CGRect {
        CGRect(
            x: r.minX / CGFloat(s.width), y: 1 - r.maxY / CGFloat(s.height), width: r.width / CGFloat(s.width),
            height: r.height / CGFloat(s.height))
    }
    static var poked: ((Tile) -> Void)?  // the canvas: look now for Chrome's windows over this tile (markPart)
    /// How wide the window is in a picture of its room, read from the picture itself: the browser draws a new size when
    /// it can, and only the picture knows which size that was. Its left edge is the picture's, the rest is clear.
    private func markRoom(_ s: IOSurface) {
        parted = true  // markPart takes the mark off every later picture that has none
        let w = Tile.drawnWidth(s)
        if w < s.width, w >= 64 {
            IOSurfaceSetValue(s, Tile.partKey, [0, 0, CGFloat(w), CGFloat(s.height)] as CFArray)
        } else {
            IOSurfaceRemoveValue(s, Tile.partKey)
        }
    }
    /// The first clear pixel of the middle row, by halves: 12 reads.
    static func drawnWidth(_ s: IOSurface) -> Int {
        guard s.width > 0, s.height > 0, let p = s.lockedPixels() else { return s.width }
        defer { s.unlock(options: .readOnly, seed: nil) }
        let row = p + s.height / 2 * s.bytesPerRow
        var (drawn, clear) = (0, s.width)
        while clear - drawn > 1 {
            let x = (drawn + clear) / 2
            if row[x * 4 + 3] > 127 { drawn = x } else { clear = x }
        }
        return clear
    }
    /// The window's own picture also holds its small windows (the address bar's list 15 pt above it, the link
    /// bubble at its bottom edge), and the system draws that whole 1.4% smaller in the picture's top left.
    /// `windowPart` runs synchronously only when the content geometry changes (or retries every 150 ms after a
    /// miss) so union frames are cropped immediately and never bypass cropping through `directFeed`.
    private func markPart(
        _ s: IOSurface, _ a: CFDictionary?, _ bw: Int, _ bh: Int, wait: Double
    ) -> (show: Bool, bypassDirect: Bool) {
        guard let a, let c = Tile.cfRect(a, Tile.kSCContentRect),
            let k = Tile.cfDouble(a, Tile.kSCContentScale),
            let f = Tile.cfDouble(a, Tile.kSCScaleFactor), k > 0, f > 0,
            c.width * f < Double(bw) * 0.99 || c.height * f < Double(bh) * 0.99,
            let w = Tile.cfRect(a, Tile.kSCScreenRect)
        else {
            holdFrom = 0
            if part0 == nil { partFor = "" }
            // every picture from the first mark on: a marked surface can stay out for longer than any
            // count, and then the window shook, cut to the old part each time it came round. A tile
            // that never had a mark makes no call
            if parted { IOSurfaceRemoveValue(s, Tile.partKey) }
            return (true, false)
        }
        parted = true
        let g = "\(c) \(k) \(w)"
        let now = CACurrentMediaTime()
        if g != partFor {
            partFor = g
            partTriedAt = now
            if abs(w.width * k - c.width) <= 4, abs(w.height * k - c.height) <= 4 {
                part0 = CGRect(x: c.minX * f, y: c.minY * f, width: c.width * f, height: c.height * f)
            } else {
                part0 = Tile.windowPart(
                    id, pid: ownerPid > 0 ? ownerPid : nil, window: w, content: c, scale: k, factor: f)
            }
            log(
                "frame: window \(id) holds its small windows, drawn at \(Int(k * 1000)) per mille: \(part0.map { "its part \($0)" } ?? "its part not found, the whole picture shows")"
            )
        } else if part0 == nil, now - partTriedAt >= 0.15 {
            partTriedAt = now
            if let found = Tile.windowPart(
                id, pid: ownerPid > 0 ? ownerPid : nil, window: w, content: c, scale: k, factor: f)
            {
                part0 = found
                log(
                    "frame: window \(id) holds its small windows, drawn at \(Int(k * 1000)) per mille: its part \(found)"
                )
            }
        }
        if let r = part0 {
            IOSurfaceSetValue(s, Tile.partKey, [r.minX, r.minY, r.width, r.height] as CFArray)
        } else {
            IOSurfaceRemoveValue(s, Tile.partKey)
            // Drop severely shrunken uncropped union frames so a tiny PiP never flashes inside a huge hidden screen.
            if k < 0.75 { return (false, true) }
        }
        guard k < 0.99 else {
            holdFrom = 0
            return (true, true)
        }
        if holdFrom == 0 {
            holdFrom = now
            DispatchQueue.main.async { Tile.poked?(self) }
        }
        if now - holdFrom < wait { return (false, true) }
        if holdFrom > 0 {
            holdFrom = -1
            log("frame: window \(id) no picture of the stage in \(wait) s, its part stretched")
        }
        return (true, true)
    }
    /// Where window w lies in a picture whose content c (points, scale k) is w and its own small windows
    /// together: those are the app's windows within 30 pt of w.
    static func windowPart(
        _ id: CGWindowID, pid: pid_t?, window w: CGRect, content c: CGRect, scale k: Double, factor f: Double
    ) -> CGRect? {
        guard let pid,
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]
        else { return nil }
        let u = list.reduce(w) { u, x in
            guard (x[kCGWindowOwnerPID as String] as? pid_t) == pid,
                (x[kCGWindowNumber as String] as? CGWindowID) != id, ((x[kCGWindowLayer as String] as? Int) ?? 0) >= 0,
                let b = wsFrame(x), b.intersects(w.insetBy(dx: -30, dy: -30))
            else { return u }
            return u.union(b)
        }
        return partIn(u, w, content: c, scale: k, factor: f)
    }
    /// The pure part of windowPart (SelfCheck.swift): w inside the union u, which the content c shows at scale
    /// k, in pixels of factor f. nil when u is not what c shows.
    static func partIn(_ u: CGRect, _ w: CGRect, content c: CGRect, scale k: Double, factor f: Double) -> CGRect? {
        guard abs(u.width * k - c.width) <= 3, abs(u.height * k - c.height) <= 3 else { return nil }
        return CGRect(
            x: (c.minX + (w.minX - u.minX) * k) * f, y: (c.minY + (w.minY - u.minY) * k) * f, width: w.width * k * f,
            height: w.height * k * f)
    }
    // Compact digest of 64 bands, each in 4 parts (2 KB/tile, zero IOSurface retention, zero per-frame heap
    // allocations). Mutated under captureStateLock.
    private var rowDigests = [UInt64](repeating: 0, count: 256)
    private var digestValid = false
    private var digestShape = (w: 0, h: 0, bpr: 0)
    private var lastChangedBand = 32
    // Compact 16-row x 16-strip inline WyHash digest for hands-off active 24/30/60 fps video (~16 KB read/frame).
    private var videoRowDigests = [UInt64](repeating: 0, count: 16)
    private var videoDigestValid = false
    private var videoDigestShape = (w: 0, h: 0, bpr: 0)
    private var lastChangedVideoRow = 0
    private var scrollBandDigest: UInt64 = 0
    private var scrollBandIndex = -1
    private var scrollBandShape = (w: 0, h: 0, bpr: 0)
    private var videoDigestBanUntil = 0.0
    private var videoDigestBanProbe = 0
    private var recentDiffs: UInt32 = 0
    // Lock-free direct input, scroll, and key timestamps stamped < 1 ms from Hand's passive tap, trackpad touches,
    // and NSEvent monitors so deepIdle, fastVideo, and Presenter bypass macOS 27's 0.5 s CGEventSource lag.
    private static let directInputState = OSAllocatedUnfairLock(
        initialState: (inputAt: -99.0, scrollAt: -99.0, keyAt: -99.0))
    static func noteDirectInput(scroll: Bool, key: Bool = false, at now: Double = CACurrentMediaTime()) {
        directInputState.withLock { state in
            if now > state.inputAt { state.inputAt = now }
            if scroll, now > state.scrollAt { state.scrollAt = now }
            if key, now > state.keyAt { state.keyAt = now }
        }
    }
    static func recentDirectInput(within seconds: Double, now: Double = CACurrentMediaTime()) -> Bool {
        let last = directInputState.withLock { $0.inputAt }
        return now - last < seconds
    }
    static func secondsSinceDirectInput(now: Double = CACurrentMediaTime()) -> Double {
        let last = directInputState.withLock { $0.inputAt }
        return max(0, now - last)
    }
    static func secondsSinceDirectKeyInput(now: Double = CACurrentMediaTime()) -> Double {
        let last = directInputState.withLock { $0.keyAt }
        return max(0, now - last)
    }
    static func recentScroll(within seconds: Double, now: Double = CACurrentMediaTime()) -> Bool {
        let last = directInputState.withLock { $0.scrollAt }
        return now - last < seconds
    }
    #if HOOKS
        private var lastLookUsedFullDigest = false
        static func resetDirectInputForTest() {
            directInputState.withLock { $0 = (-99.0, -99.0, -99.0) }
        }
        var testVideoDigestBanned: Bool {
            captureStateLock.lock()
            defer { captureStateLock.unlock() }
            return CACurrentMediaTime() < videoDigestBanUntil
        }
        var testLastLookUsedFullDigest: Bool {
            captureStateLock.lock()
            defer { captureStateLock.unlock() }
            return lastLookUsedFullDigest
        }
    #endif
    // Shared 100 ms HID idle-time cache so all capture queues and VideoPart share one CGEventSource sample.
    private static let inputIdleLock = NSLock()
    private static var inputIdleAt = -99.0
    private static var inputIdleValues = (input: 0.0, key: 0.0, scroll: 0.0)
    static func cachedInputIdle(at now: Double) -> (input: Double, key: Double, scroll: Double) {
        inputIdleLock.lock()
        if now - inputIdleAt > 0.1 {
            inputIdleAt = now
            inputIdleValues = (
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Tile.anyInput),
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown),
                CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .scrollWheel)
            )
        }
        let v = inputIdleValues
        inputIdleLock.unlock()
        return v
    }
    @inline(__always)
    private static func wyMix(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let r = a.multipliedFullWidth(by: b)
        return r.low ^ r.high
    }
    @inline(__always)
    private static func hashStrip64(_ ptr: UnsafePointer<UInt8>, count: Int) -> UInt64 {
        var h: UInt64 = 0xa076_1d64_78bd_642f
        var off = 0
        let raw = UnsafeRawPointer(ptr)
        while off + 8 <= count {
            let v = raw.loadUnaligned(fromByteOffset: off, as: UInt64.self)
            h = wyMix(h ^ v, 0xe703_7ed1_a0b4_28db)
            off += 8
        }
        while off < count {
            h = wyMix(h ^ UInt64(ptr[off]), 0x8ebc_6af0_9c88_c6e3)
            off += 1
        }
        return h
    }
    // pictures in a row: the same, different, at the stage's full rate; and whose turn it is
    private var quiet = 0, moved = 0, flow = 0, turn = 0
    /// The last picture and its stream, when it passed as the same on a part of its rows or unread. One of the pool's 8.
    private var unsure: (CMSampleBuffer, ObjectIdentifier)?
    private var sure = false  // the picture that comes now is that one: read it in full
    private func takeUnsure(_ streamID: ObjectIdentifier) -> CMSampleBuffer? {
        captureStateLock.lock()
        defer { captureStateLock.unlock() }
        guard let last = unsure else { return nil }
        unsure = nil
        sure = last.1 == streamID
        return sure ? last.0 : nil
    }
    static let anyInput = CGEventType(rawValue: ~0)!  // kCGAnyInputEventType

    /// nil: the same picture as the last one. Reading every row of every picture took a third of a core.
    /// 1. A page that moves all the time (8 in a row differed): 5 of 7 pictures are shown unread, the 6th is read and
    ///    the 7th compared with it. Showing one too many is harmless, so nothing can be missed here. 7, not 8: a
    ///    60 or 30 Hz video repeats every 2 or 4 pictures, and the pair must not land on a new one each time.
    /// 2. Active 24/30/60 fps video over a 120 Hz stage when not typing (`fastVideo` + >= 5 diffs in last 32 frames):
    ///    compares 32 strided rows (~16 KB vs 15-38 MB) to distinguish new vs repeat frames, dropping straight back
    ///    to the full 64-band caret-safe digest when video pauses (`quiet >= 6`) or on any keystroke.
    /// 3. Pictures at the stage's full rate, most of them repeats: each reads a quarter of the rows, in turn, and all
    ///    of them once those differ. A change 16 pixels high shows at once, a thinner one within 3 pictures, and at
    ///    once where the last change was. One that comes after a gap is read in full, and so is the last one before
    ///    the page stopped (`unsure`).
    private func look(
        _ s: IOSurface, flowing: Bool, fastVideo: Bool = false, now: Double = CACurrentMediaTime(),
        sides: EdgeCheck? = nil, gapChecked: inout Bool, isGapped: inout Bool,
        usedFastVideo: inout Bool
    ) -> Int? {
        turn &+= 1
        flow = flowing ? flow + 1 : 0
        #if HOOKS
            lastLookUsedFullDigest = false
        #endif
        if moved >= 8 {
            if turn % 7 < 5 {
                if let sides {
                    gapChecked = true
                    if Tile.gap(s, sides) {
                        isGapped = true
                        return nil
                    }
                }
                digestValid = false
                videoDigestValid = false
                return 0
            }
            // While continuous scroll/animation persists (`moved >= 8`), probe frames 5 and 6 with the 16 KB
            // 16-strip WyHash digest plus the single `lastChangedBand` (~1.5% of frame) instead of running two
            // 15 MB full-frame `crc32_z` scans back-to-back, preserving 100% of thin-line and sidebar scroll frames.
            if now >= videoDigestBanUntil {
                let isSeed =
                    !videoDigestValid || videoDigestShape != (s.width, s.height, s.bytesPerRow)
                    || scrollBandIndex != lastChangedBand || scrollBandShape != (s.width, s.height, s.bytesPerRow)
                let probeRow = scrollProbeChange(
                    s, seed: isSeed, sides: sides, gapChecked: &gapChecked, isGapped: &isGapped)
                if isGapped { return nil }
                digestValid = false
                if !isSeed {
                    recentDiffs = (recentDiffs << 1) | (probeRow == nil ? 0 : 1)
                }
                if probeRow == nil {
                    videoDigestValid = false
                    scrollBandIndex = -1
                    moved = 0
                    quiet += 1
                    usedFastVideo = true
                } else {
                    quiet = 0
                    moved += 1
                }
                return probeRow
            }
        }
        let useFastVideo =
            fastVideo && now >= videoDigestBanUntil && quiet < 6
            && (recentDiffs.nonzeroBitCount >= 5 || moved >= 4)
        usedFastVideo = useFastVideo
        let row: Int?
        let coldSeed: Bool
        if useFastVideo {
            videoDigestBanProbe = 0
            coldSeed = !videoDigestValid || videoDigestShape != (s.width, s.height, s.bytesPerRow)
            row = videoDigestChange(s, sides: sides, gapChecked: &gapChecked, isGapped: &isGapped)
            if isGapped { return nil }
            digestValid = false
        } else {
            let exitedAtQuietCap = videoDigestValid && quiet >= 6
            let probingFalseNegative = videoDigestBanProbe > 0 && !exitedAtQuietCap
            if videoDigestValid {
                // Clear recentDiffs when exiting fast video so seeding the full 64-band baseline does not
                // immediately flip back into fast video and oscillate on a paused frame.
                videoDigestValid = false
                recentDiffs = 0
            }
            coldSeed = !digestValid || digestShape != (s.width, s.height, s.bytesPerRow)
            // Pre-seed videoRowDigests from the already-locked surface on the final changed frame before entering
            // fastVideo (either 120 fps `moved == 3` or 24/30/60 fps `recentDiffs == 4`) so the first
            // videoDigestChange frame has known == true and never emits a cold-seed duplicate.
            let seedVideo = fastVideo && now >= videoDigestBanUntil && (moved == 3 || recentDiffs.nonzeroBitCount == 4)
            // During the 6-frame false-negative probe window, scan full 64 bands (`part: nil`) so 24/30 fps
            // off-strip animations at 120 Hz cannot slip past a 1-frame or quarter-band check.
            #if HOOKS
                lastLookUsedFullDigest = true
            #endif
            row = digestChange(
                s, part: probingFalseNegative ? nil : (flow >= 16 ? turn & 3 : nil), seedVideo: seedVideo,
                sides: sides, gapChecked: &gapChecked, isGapped: &isGapped)
            if isGapped { return nil }
            // Self-healing false-negative lockout: exiting videoDigestChange on 6 quiet frames cold-seeds the full
            // 64-band baseline, then probes up to 6 full-scan frames for off-strip motion. Genuine pauses return
            // nil across all 6 frames and are never banned; missed motion bans fastVideo for 5 s.
            if exitedAtQuietCap {
                videoDigestBanProbe = 6
            } else if probingFalseNegative {
                if !coldSeed, row != nil {
                    videoDigestBanUntil = now + 5.0
                    videoDigestBanProbe = 0
                } else {
                    videoDigestBanProbe -= 1
                }
            }
        }
        if !coldSeed {
            recentDiffs = (recentDiffs << 1) | (row == nil ? 0 : 1)
        }
        quiet = row == nil ? quiet + 1 : 0
        if !useFastVideo, quiet >= 60 { videoDigestBanUntil = 0 }
        moved = row == nil ? 0 : moved + 1
        return row
    }

    @inline(__always)
    private static func hashVideoRow(_ rowPtr: UnsafePointer<UInt8>, rowBytes: Int) -> UInt64 {
        if rowBytes <= 1024 {
            return Tile.hashStrip64(rowPtr, count: rowBytes)
        }
        let stripBytes = 64
        let maxOff = rowBytes - stripBytes
        var hAcc: UInt64 = 0x2d35_8dcc_aa6c_78a5
        for k in 0..<16 {
            let off = (maxOff * k) / 15
            hAcc = Tile.wyMix(hAcc ^ Tile.hashStrip64(rowPtr + off, count: stripBytes), 0x8bb8_4b93_962e_acc9)
        }
        return hAcc
    }

    /// Single-lock probe for `moved >= 8` frames 5 and 6: checks 16-row x 16-strip WyHash (16 KB) first so
    /// continuous scrolling exits immediately without touching full-frame `crc32_z`, and falls back to the single
    /// `lastChangedBand` (~1.5% of frame) when video rows match so thin progress bars never drop frames.
    private func scrollProbeChange(
        _ s: IOSurface, seed: Bool, sides: EdgeCheck?, gapChecked: inout Bool, isGapped: inout Bool
    ) -> Int? {
        let w = s.width
        let h = s.height
        let bpr = s.bytesPerRow
        guard w > 0, h > 0, bpr >= w * 4,
            s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241 || s.bytesPerElement == 4,
            let base = s.lockedPixels()
        else {
            videoDigestValid = false
            scrollBandIndex = -1
            return 0
        }
        defer { s.unlock(options: .readOnly, seed: nil) }
        gapChecked = true
        if Tile.hasGap(base, w: w, h: h, bpr: bpr, sides) {
            isGapped = true
            return nil
        }
        let rowBytes = w * 4
        var firstRow: Int?
        var firstSlot: Int?
        for i in 0..<16 {
            let slot = (lastChangedVideoRow &+ i) & 15
            let y = min(h - 1, (slot * 2 + 1) * h / 32)
            let hash = Tile.hashVideoRow(base + y * bpr, rowBytes: rowBytes)
            if seed || hash != videoRowDigests[slot] {
                videoRowDigests[slot] = hash
                if !seed, firstRow == nil {
                    firstRow = max(1, y)
                    firstSlot = slot
                }
            }
        }
        if let firstSlot { lastChangedVideoRow = firstSlot }
        videoDigestShape = (w, h, bpr)
        videoDigestValid = true
        if !seed, let firstRow {
            // Normal scroll hit in 16 KB: skip band CRC entirely.
            scrollBandIndex = -1
            return firstRow
        }
        let band = lastChangedBand & 63
        let every = h >= 1200 ? 2 : 1
        let y0 = band * h / 64
        let y1 = max(y0 + 1, (band + 1) * h / 64)
        var c: uLong = 0
        for y in stride(from: y0, to: y1, by: every) {
            c = crc32_z(c, base + y * bpr, rowBytes)
        }
        let digest = UInt64(c)
        let bandChanged = !seed && digest != scrollBandDigest
        scrollBandDigest = digest
        scrollBandIndex = band
        scrollBandShape = (w, h, bpr)
        if seed { return 0 }
        return bandChanged ? max(1, y0) : nil
    }

    /// Lightweight 16-row x 16-strip inline WyHash digest (~16 KB/frame, zero C FFI) for hands-off active
    /// 24/30/60 fps video playback; checks `lastChangedVideoRow` first while still updating all 16 rows so
    /// paused video settles cleanly to `nil` (`stillFrame = true`).
    private func videoDigestChange(
        _ s: IOSurface, sides: EdgeCheck?, gapChecked: inout Bool, isGapped: inout Bool
    ) -> Int? {
        let w = s.width
        let h = s.height
        let bpr = s.bytesPerRow
        guard w > 0, h > 0, bpr >= w * 4,
            s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241 || s.bytesPerElement == 4,
            let base = s.lockedPixels()
        else {
            videoDigestValid = false
            return 0
        }
        defer { s.unlock(options: .readOnly, seed: nil) }
        gapChecked = true
        if Tile.hasGap(base, w: w, h: h, bpr: bpr, sides) {
            isGapped = true
            return nil
        }
        let known = videoDigestValid && videoDigestShape == (w, h, bpr)
        let rowBytes = w * 4
        var firstRow: Int?
        var firstSlot: Int?
        for i in 0..<16 {
            let slot = (lastChangedVideoRow &+ i) & 15
            let y = min(h - 1, (slot * 2 + 1) * h / 32)
            let hash = Tile.hashVideoRow(base + y * bpr, rowBytes: rowBytes)
            if hash != videoRowDigests[slot] {
                videoRowDigests[slot] = hash
                if firstRow == nil {
                    firstRow = max(1, y)
                    firstSlot = slot
                }
            }
        }
        if let firstSlot { lastChangedVideoRow = firstSlot }
        videoDigestShape = (w, h, bpr)
        videoDigestValid = true
        return known ? firstRow : 0
    }

    /// Full-point-density digest: refreshes every band in one pass so a transient change in any
    /// band that reverts on the next frame is never dropped, while identical subsequent frames settle immediately.
    /// part: only every 4th of those rows; when they differ, the rest is read as well.
    private func digestChange(
        _ s: IOSurface, part: Int? = nil, seedVideo: Bool = false,
        sides: EdgeCheck? = nil, gapChecked: inout Bool, isGapped: inout Bool
    ) -> Int? {
        let w = s.width
        let h = s.height
        let bpr = s.bytesPerRow
        guard w > 0, h > 0, bpr >= w * 4,
            s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241 || s.bytesPerElement == 4,
            let base = s.lockedPixels()
        else {
            digestValid = false
            return 0
        }
        defer { s.unlock(options: .readOnly, seed: nil) }
        gapChecked = true
        if Tile.hasGap(base, w: w, h: h, bpr: bpr, sides) {
            isGapped = true
            return nil
        }
        // Consistent Retina point density: every 2nd row on Retina heights (>= 1200 px), every row on smaller frames.
        let every = h >= 1200 ? 2 : 1
        /// Reads one part of the rows, from the band that changed last on; the first band that differs from what was stored.
        func scan(_ part: Int, bands: Int = 64) -> Int? {
            var first: Int?
            for i in 0..<bands {
                let b = (lastChangedBand &+ i) & 63
                let y0 = b * h / 64
                let y1 = max(y0 + 1, (b + 1) * h / 64)
                var c: uLong = 0
                for y in stride(from: y0 + part * every, to: y1, by: every * 4) {
                    c = crc32_z(c, base + y * bpr, w * 4)
                }
                if UInt64(c) != rowDigests[part * 64 + b] {
                    rowDigests[part * 64 + b] = UInt64(c)
                    first = first ?? b
                }
            }
            return first
        }

        let known = digestValid && digestShape == (w, h, bpr)
        var band: Int?
        if known, let part {
            band = scan(part)
            // the band that changed last in full: a thin progress bar moves at the full rate
            for p in 0..<4 where band == nil && p != part { band = scan(p, bands: 1) }
            if band == nil { return nil }
        }
        for p in 0..<4 where !known || p != part {
            let b = scan(p)
            band = band ?? b
        }
        digestShape = (w, h, bpr)
        digestValid = true
        guard known else { return 0 }
        guard let band else { return nil }
        if seedVideo {
            let rowBytes = w * 4
            for slot in 0..<16 {
                let y = min(h - 1, (slot * 2 + 1) * h / 32)
                videoRowDigests[slot] = Tile.hashVideoRow(base + y * bpr, rowBytes: rowBytes)
            }
            videoDigestShape = (w, h, bpr)
            videoDigestValid = true
        }
        lastChangedBand = band
        return max(1, band * h / 64)
    }
    #if HOOKS
        func testDigestChange(_ s: IOSurface, phase: Int = 0, rest: Bool = false) -> Int? {
            var checked = false
            var gapped = false
            return digestChange(s, gapChecked: &checked, isGapped: &gapped)
        }
        func testLook(_ s: IOSurface, flowing: Bool = true, fastVideo: Bool = false, sides: EdgeCheck? = nil) -> Int? {
            var checked = false
            var gapped = false
            var usedFast = false
            return look(
                s, flowing: flowing, fastVideo: fastVideo, sides: sides, gapChecked: &checked, isGapped: &gapped,
                usedFastVideo: &usedFast)
        }
        func testVideoDigestChange(_ s: IOSurface) -> Int? {
            var checked = false
            var gapped = false
            return videoDigestChange(s, sides: nil, gapChecked: &checked, isGapped: &gapped)
        }
    #endif
    /// All of a w x h picture changed, says the system. By area: a picture keeps the window's shape, so at 5 of
    /// the 7 sizes (LOD.steps) that part can be half a pixel narrower than the picture. Compared exactly, a
    /// window you had left sent 120 "new" pictures a second of its still page to the overview (the app at 24%
    /// of a core, the window server at 48%).
    static func whole(_ r: CGSize, _ w: Int, _ h: Int) -> Bool { r.width * r.height >= 0.95 * CGFloat(w * h) }
    /// True when a single-window SCK frame's source `contentRect` aspect ratio diverges sharply (> 15%) from the
    /// configured capture buffer aspect ratio (e.g. Chrome mid-fullscreen animation across a 2-slot wide stage).
    static func isStretchedFrame(contentRect: CGRect, bufferWidth: Int, bufferHeight: Int) -> Bool {
        guard contentRect.width >= 64, contentRect.height >= 64, bufferWidth >= 64, bufferHeight >= 64 else {
            return false
        }
        let srcAspect = contentRect.width / contentRect.height
        let dstAspect = CGFloat(bufferWidth) / CGFloat(bufferHeight)
        let ratio = srcAspect / dstAspect
        return ratio > 1.15 || ratio < (1.0 / 1.15)
    }
    /// How many rows apart `same` looks. A small picture has small letters and costs little: every row of it.
    /// `rest` (the still page at the stage's rate): 8 times as far apart. A slow window never rests: at 5
    /// pictures a second a walk of 64 rows takes 13 s, and a small change would show that late.
    static func step(_ h: Int, rest: Bool) -> Int { (h < 600 ? 1 : h < 1200 ? 4 : 8) * (rest ? 8 : 1) }
    /// The same pixels in every `step`th row from `phase`. A page that moves differs in the first rows
    /// compared, so it costs nothing. The phase walks by 27: at every 8th row a change of 12 pixels (a letter)
    /// is seen in the same frame, at every 64th one of 36 (a text cursor) within 3 frames.
    static func same(_ a: IOSurface, _ b: IOSurface?, _ phase: Int, every step: Int) -> Bool {
        change(a, b, phase, every: step) == nil
    }
    /// The first row found different, nil for the same picture, 0 for one of another size. near: rows looked
    /// around first, every 8th row up to 64 away. A 60 fps video gives a still frame after each new one, and
    /// each cost a look at every 8th row (0.88 ms): with no input for half a second it is every 64th row and
    /// the rows where the page moved last (video, spinner), so what moves is still seen in the same frame.
    static func change(_ a: IOSurface, _ b: IOSurface?, _ phase: Int, every step: Int, near: [Int] = []) -> Int? {
        guard let b else { return 0 }
        if a === b { return nil }
        let w = a.width
        let h = a.height
        let bpr = a.bytesPerRow
        guard w > 0, h > 0, bpr >= w * 4, step > 0,
            w == b.width, h == b.height, bpr == b.bytesPerRow,
            let pa = a.lockedPixels()
        else { return 0 }
        defer { a.unlock(options: .readOnly, seed: nil) }
        guard let pb = b.lockedPixels() else { return 0 }
        defer { b.unlock(options: .readOnly, seed: nil) }
        let n = w * 4
        func first(_ from: Int, _ step: Int, to end: Int) -> Int? {
            stride(from: from, to: min(end, h), by: step).first {
                memcmp(pa + $0 * bpr, pb + $0 * bpr, n) != 0
            }
        }
        for r in near { if let d = first(max(0, r - 64) + phase % 8, 8, to: r + 64) { return d } }
        // the middle first: a page moves there
        return (step > 8 ? nil : first(h / 2, 64, to: h)) ?? first(phase % step, step, to: h)
    }

    static let second: UInt64 = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return UInt64(1e9 * Double(tb.denom) / Double(tb.numer))
    }()
    /// Normalized 6-point inset edge probes for window rect `r` inside captured region `p` (`p == r` for
    /// single-window frames). Uses `min(0.01, 4 / max(dim, 1))` (~4 pt on desktop tiles) so frame 1 of Mission
    /// Control's opening shrink is caught before touching `layer.contents`, while `cy` stays >= 28 pt clear of
    /// macOS rounded window corners (`max(0.05, min(0.25, 28 / r.height))`).
    static func edgeProbes(window r: CGRect, in p: CGRect) -> [CGPoint] {
        guard r.width > 0, r.height > 0, p.width > 0, p.height > 0 else { return [] }
        let ix = min(0.01, 4 / max(r.width, 1))
        let iy = min(0.01, 4 / max(r.height, 1))
        let cy = max(0.05, min(0.25, 28 / r.height))
        return [(ix, cy), (1 - ix, cy), (ix, 1 - cy), (1 - ix, 1 - cy), (0.50, iy), (0.50, 1 - iy)].map {
            CGPoint(
                x: (r.minX - p.minX + r.width * $0.0) / p.width,
                y: (r.minY - p.minY + r.height * $0.1) / p.height)
        }
    }

    /// Returns `edges` for stage-part streams unconditionally, and for single-window (`part == nil`) streams only
    /// when the frame is NOT a `markPart` popup/bubble union (`contentRect * scaleFactor` fills >= 99% of buffer
    /// width and height) so Exposé shrinks are rejected on single-window streams without false-positiving unions.
    static func effectiveGapEdges(
        _ edges: EdgeCheck?, isPartStream: Bool, contentRect: CGRect?, contentScale: Double?,
        scaleFactor: Double?, bufferWidth: Int, bufferHeight: Int
    ) -> EdgeCheck? {
        guard let edges else { return nil }
        if isPartStream { return edges }
        guard let c = contentRect, let k = contentScale, let f = scaleFactor, k > 0, f > 0,
            c.width * f >= Double(bufferWidth) * 0.99 && c.height * f >= Double(bufferHeight) * 0.99
        else { return nil }
        return edges
    }

    /// Checks inset corner/edge alpha bytes on an already-locked BGRA surface without acquiring a second IOSurfaceLock.
    private static func hasGap(
        _ p: UnsafePointer<UInt8>, w: Int, h: Int, bpr: Int, _ e: EdgeCheck?
    ) -> Bool {
        guard let e, w > 0, h > 0, bpr >= w * 4, e.w > 0, e.h > 0 else { return false }
        if e.grown {
            guard abs(w - e.w) <= 2, abs(h - e.h) <= 2 else { return false }
        } else {
            let frameAspect = Double(w) / Double(h)
            let edgeAspect = Double(e.w) / Double(e.h)
            guard abs(frameAspect - edgeAspect) <= 0.05 * edgeAspect else { return false }
        }
        return e.at.contains { pt in
            let rawX = Int(CGFloat(w - 1) * pt.x)
            let rawY = Int(CGFloat(h - 1) * pt.y)
            let x = w >= 3 ? min(max(1, rawX), w - 2) : min(max(0, rawX), w - 1)
            let y = h >= 3 ? min(max(1, rawY), h - 2) : min(max(0, rawY), h - 1)
            return p[y * bpr + x * 4 + 3] < 16
        }
    }
    /// The window does not fill its place in the picture: clear just inside one of its edges, where Mission Control,
    /// App Exposé, or the Dock shrinks or shifts it (a window is opaque there, also a page in full screen).
    static func gap(_ s: IOSurface, _ e: EdgeCheck?) -> Bool {
        let w = s.width
        let h = s.height
        let bpr = s.bytesPerRow
        guard let e, w > 0, h > 0, bpr >= w * 4,
            s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241 || s.bytesPerElement == 4,
            let p = s.lockedPixels()
        else { return false }
        defer { s.unlock(options: .readOnly, seed: nil) }
        return hasGap(p, w: w, h: h, bpr: bpr, e)
    }
    static func gap(_ s: IOSurface, _ e: (w: Int, h: Int, at: [CGPoint])?) -> Bool {
        gap(s, e.map { ($0.w, $0.h, $0.at, true) })
    }
    /// 16 points of the picture (4 by 4, from its top edge to its bottom) within 6 of one another in every
    /// channel: a blank window.
    func flat(_ s: IOSurface) -> Bool {
        let w = s.width
        let h = s.height
        let row = s.bytesPerRow
        guard w > 0, h > 0, row >= w * 4,
            s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241 || s.bytesPerElement == 4,
            let p = s.lockedPixels()
        else { return false }
        defer { s.unlock(options: .readOnly, seed: nil) }
        var lo: [UInt8] = [255, 255, 255]
        var hi: [UInt8] = [0, 0, 0]
        for fy in [0.02, 0.3, 0.6, 0.9] {
            for fx in [0.1, 0.4, 0.7, 0.95] {
                let x = min(max(0, Int(Double(w - 1) * fx)), w - 1)
                let y = min(max(0, Int(Double(h - 1) * fy)), h - 1)
                let o = y * row + x * 4
                for c in 0..<3 {
                    lo[c] = min(lo[c], p[o + c])
                    hi[c] = max(hi[c], p[o + c])
                }
            }
        }
        return (0..<3).allSatisfy { hi[$0] - lo[$0] <= 6 }
    }

    /// Stops the capture stream completely while preserving `keepRes` with `fps = 0` so Space-return recovery
    /// immediately wakes and restarts the stream at full live rate while background observers stay silent.
    func suspendStream(keepRes: CGFloat) {
        rest(notifySlotFreed: false)
        if keepRes > 0 { lod = LOD(res: keepRes, fps: 0) }
    }

    /// Past about 27 streams at once macOS sent a new stream no picture (windows 28 to 30 of 30). A tile paused
    /// as Shared keeps its last picture under the veil and has no stream: 30 windows on 12 places are 13
    /// streams. setPaused gives it a new one when it is live again.
    func rest(notifySlotFreed: Bool = true) {
        shown = nil
        shownMiniCrop = nil
        streamScale = 0
        lod = LOD(res: 0, fps: 0)
        lodGen += 1
        let restGen = lodGen
        offSpaceSlow = false
        focusLeftInsideAt = 0
        wasFocusInside = false
        displayedSampleBuffer = nil
        startDeferUntil = 0
        startDeferGen &+= 1
        deferredFresh = false
        deferredPriority = false
        deferredLOD = nil
        Tile.lock.lock()
        activeLodGen = restGen
        captureResetGen &+= 1
        exposeFrozen = false
        exposeFreezeGen &+= 1
        offSpaceDesired = false
        streamFps = 0
        Tile.pending[id] = nil
        Tile.paced[id] = nil
        directFeed = nil
        miniCropTarget = nil
        staleMiniCropTarget = nil
        miniCropPending = nil
        Tile.lock.unlock()
        setupQueue.async {
            // Release any stashed CMSampleBuffer off the main thread so rest() never blocks on captureStateLock.
            self.captureStateLock.lock()
            self.digestValid = false
            self.videoDigestValid = false
            self.scrollBandIndex = -1
            self.videoDigestBanUntil = 0
            self.videoDigestBanProbe = 0
            self.recentDiffs = 0
            self.sparseIdle = 0
            self.diffClock = (-99.0, -99.0, -99.0)
            self.unsure = nil
            self.captureStateLock.unlock()  // the next stream's first picture is new, also of a page that stood still
            Tile.lock.lock()
            let had = self.stream != nil
            let both = [self.stream, self.retiring]
            self.stream = nil
            self.edges = nil
            self.retiring = nil
            self.retiringEdges = nil
            self.retiringIsPart = false
            self.streamIsPart = false
            if had {
                Tile.activeStreams = max(0, Tile.activeStreams - 1)
                if notifySlotFreed {
                    DispatchQueue.main.async {
                        if !(Tile.isSystemAsleep?() ?? false) { Tile.onStreamSlotFreed?() }
                    }
                }
            }
            Tile.lock.unlock()
            for s in both {
                Tile.end(s, output: self)
            }
        }
    }
    func stop() {  // the window closed: its tile fades out in 0.15 s, it does not blink away
        Tile.lock.lock()
        closed = true
        Tile.pending[id] = nil
        Tile.paced[id] = nil
        Tile.lock.unlock()
        rest()  // its streams stop on setupQueue, after every change that was still waiting
        sizing = nil
        canvasSnap = nil
        focusSnap = nil
        morphHold = nil
        // main thread: a stray reference (a press in the middle of a close) keeps an empty husk, never the
        // newest picture of the old size
        art = nil
        CATransaction.begin()  // The strip fades with the picture, on the close token.
        CATransaction.setAnimationDuration(Tokens.tileClose)
        CATransaction.setAnimationTimingFunction(easeOut)
        CATransaction.setCompletionBlock { [weak self, layer, shadow, strip] in
            self?.setDisplayedContents(nil)
            [layer, shadow, strip].forEach {
                $0.removeFromSuperlayer()
                $0.contents = nil
            }
        }  // the last picture is about 27 MB, and the last press may still hold the tile
        layer.opacity = 0
        shadow.opacity = 0
        strip.opacity = 0
        CATransaction.commit()
    }
}
// The system can stop a stream (sleep, a display change); its tile would freeze. The current stream
// gets a new one, at most once a second, so a window that is gone does not loop.
extension Tile: SCStreamDelegate {
    func stream(_ s: SCStream, didStopWithError e: Error) {
        let code = (e as NSError).code
        let noSource = code == SCStreamError.Code.noCaptureSource.rawValue
        let user = code == SCStreamError.Code.userStopped.rawValue
        var wasCurrent = false
        var wasRetiring = false
        var gone = false
        var stopGen = 0
        var strayRetiring: SCStream?
        Tile.lock.lock()
        gone = closed
        if s === stream {
            wasCurrent = true
            stopGen = activeLodGen
            stream = nil
            edges = nil
            streamIsPart = false
            offSpaceDesired = false
            strayRetiring = retiring
            retiring = nil
            retiringEdges = nil
            retiringIsPart = false
            Tile.activeStreams = max(0, Tile.activeStreams - 1)
            if noSource { lost = true }
        } else if s === retiring {
            wasRetiring = true
            retiring = nil
            retiringEdges = nil
            retiringIsPart = false
        }
        Tile.lock.unlock()
        if let strayRetiring { Tile.setup.async { Tile.end(strayRetiring, output: self) } }
        try? s.removeStreamOutput(self, type: .screen)
        // A retiring stream stopping with noCaptureSource during a stage/filter transition is expected; do not log or
        // trigger Stale on the replacement stream.
        if wasRetiring && !wasCurrent { return }
        log("capture stopped \(id): \(e.localizedDescription) (\(code))")
        // A stop with no source was a closed window (28 of 28 seen). A new stream for it can only fail to
        // start, and replayd keeps a failed start's 3 queues (9 pipes) until it restarts: 22 failed starts
        // left 192 pipes, then err=24 and no capture for any app. Clearing `stream`, `shown`, and `lod` ensures a
        // live window (including window-alone pre-stage tiles) recovers cleanly with a fresh stream instead of
        // trying to reconfigure a dead SCStream or skipping restart because `part == shown`.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if user, !Tile.held {
                Tile.held = true
                log("capture: stopped from the menu bar, no new stream until a click on a tile")
                Tile.hold?()
            }
            let prevLOD = self.lod
            let asleep = Tile.isSystemAsleep?() ?? false
            let away = Tile.isOutOfSight?() ?? false
            let sameGen = self.lodGen == stopGen
            if wasCurrent {
                if sameGen {
                    self.offSpaceSlow = false
                    self.shown = nil
                    self.lod = LOD(res: 0, fps: 0)
                }
                if !asleep, !away { Tile.onStreamSlotFreed?() }
            }
            if wasCurrent, sameGen, !gone, !asleep, !away, !noSource, prevLOD.fps > 0, prevLOD.res > 0,
                CACurrentMediaTime() - self.lodAt > 1
            {
                self.setLOD(prevLOD, fresh: true)
            }
            // no picture 3 s after this: the Stale look (Loader.swift)
            if wasCurrent, sameGen, !gone { Tile.stopped?(self) }
        }
    }
}
