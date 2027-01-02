// System hooks: cursor seed, finger watcher, menu-bar display, system keys, Stage Manager.
import AppKit
import Carbon.HIToolbox
import os

/// A number that changes when the pointer's shape changes (a private call of the window server; nil when this macOS
/// does not have it).
let cursorSeed: (@convention(c) () -> Int32)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSCurrentCursorSeed")
    .map { unsafeBitCast($0, to: (@convention(c) () -> Int32).self) }
// Gestures and system keys while the pointer is in a tile (GESTURES.md): the real pointer is on the stage, so macOS
// can act on the stage's Space. 3 or more moving fingers leave the tile first, so a swipe between desktops acts on
// your screen. Private MultitouchSupport, loaded by name: a missing symbol turns this off with one log row.
/// No click and no key since then.
func handsOff(since t: Double) -> Bool {
    [CGEventType.leftMouseDown, .keyDown].allSatisfy {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) >= CACurrentMediaTime() - t
    }
}
/// When you last pressed a modifier key or the button, from the listeners. macOS 27 tells CGEventSource's ages half a second
/// late, so a rule that asks them for less never holds.
struct LastHand {
    var flags = 0.0, click = 0.0, enter = 0.0
    mutating func note(_ type: NSEvent.EventType, _ at: Double) {
        if type == .flagsChanged { flags = max(flags, at) }
        if type == .leftMouseDown || type == .leftMouseUp { click = max(click, at) }
    }
    mutating func noteReturn(_ at: Double) { enter = max(enter, at) }
    /// Command-Tab, a Return/Enter launch (Spotlight/Raycast), or a click in the Dock/link brought the app change.
    func changedApp(_ at: Double, clickWindow: Double = 0.7, keyWindow: Double = 1.0) -> Bool {
        (-0.1..<0.4).contains(at - flags) || (-0.1..<clickWindow).contains(at - click)
            || (-0.1..<keyWindow).contains(at - enter)
    }
    /// What macOS says now: right, but nothing of the last half second.
    static func told() -> LastHand {
        let at = { (e: CGEventType) in
            CACurrentMediaTime() - CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: e)
        }
        return LastHand(
            flags: at(.flagsChanged), click: max(at(.leftMouseDown), at(.leftMouseUp)), enter: at(.keyDown))
    }
}
/// Lock-protected, off-main-refreshed cache of macOS system preferences (`NSWorkspace` accessibility flags,
/// trackpad swipe finger settings, Spotlight shortcut, Stage Manager). Main-thread callers read cached values
/// in < 100 ns and never issue synchronous `cfprefsd` XPC calls on the main thread (eliminating 10-29 s `.spin`
/// stalls when `cfprefsd` is clamped at `darwinbg`).
enum SystemPrefsCache {
    struct Snapshot: Equatable {
        var voiceOver: Bool = false
        var reduceMotion: Bool = false
        var increaseContrast: Bool = false
        var reduceTransparency: Bool = false
        var swipeFingersBuiltIn: Int32 = 3
        var swipeFingersBluetooth: Int32 = 3
        var spotlightHasSpace: Bool = true
        var stageManagerOn: Bool = false
    }

    static let lazyRefreshInterval: Double = 30.0
    private static let lock = NSLock()
    private static let queue = DispatchQueue(label: "chukki.prefs", qos: .utility)
    private static var _snapshot = Snapshot()
    private static var _lastRefreshAt: Double = -99.0
    private static var _refreshInFlight = false
    private static var _forcePending = false
    private static var _completions: [() -> Void] = []

    /// Injectable off-main reader for unit tests (`SelfCheck.swift`). Never invoked on the main thread.
    static var readerForTesting: (() -> Snapshot)?

    static var snapshot: Snapshot {
        lock.lock()
        let snap = _snapshot
        let last = _lastRefreshAt
        let inFlight = _refreshInFlight
        lock.unlock()
        if !inFlight, CACurrentMediaTime() - last >= lazyRefreshInterval {
            refreshAsync(force: false)
        }
        return snap
    }

    static var voiceOver: Bool { snapshot.voiceOver }
    static var reduceMotion: Bool { snapshot.reduceMotion }
    static var increaseContrast: Bool { snapshot.increaseContrast }
    static var reduceTransparency: Bool { snapshot.reduceTransparency }
    static var swipeFingersBuiltIn: Int32 { snapshot.swipeFingersBuiltIn }
    static var swipeFingersBluetooth: Int32 { snapshot.swipeFingersBluetooth }
    static var spotlightHasSpace: Bool { snapshot.spotlightHasSpace }
    static var stageManagerOn: Bool { snapshot.stageManagerOn }

    static func noteStageManager(_ on: Bool) {
        lock.lock()
        _snapshot.stageManagerOn = on
        lock.unlock()
    }

    static func setForTesting(_ snap: Snapshot, refreshedAt: Double = CACurrentMediaTime()) {
        lock.lock()
        _snapshot = snap
        _lastRefreshAt = refreshedAt
        _refreshInFlight = false
        lock.unlock()
        syncSwipeFingersFromCache(builtIn: snap.swipeFingersBuiltIn, bluetooth: snap.swipeFingersBluetooth)
    }

    /// Triggers an asynchronous off-main refresh on `.utility` QoS. Safe to call from any thread at any cadence;
    /// concurrent calls coalesce into a single in-flight read.
    static func refreshAsync(force: Bool = false, completion: (() -> Void)? = nil) {
        let now = CACurrentMediaTime()
        lock.lock()
        if let completion { _completions.append(completion) }
        if _refreshInFlight || (!force && now - _lastRefreshAt < 0.25) {
            if _refreshInFlight && force { _forcePending = true }
            let drainNow = !_refreshInFlight && !_completions.isEmpty
            let pending = drainNow ? _completions : []
            if drainNow { _completions.removeAll(keepingCapacity: true) }
            lock.unlock()
            if !pending.isEmpty {
                DispatchQueue.main.async { pending.forEach { $0() } }
            }
            return
        }
        _refreshInFlight = true
        let customReader = readerForTesting
        lock.unlock()

        queue.async {
            let next: Snapshot
            if let customReader {
                next = customReader()
            } else {
                let ws = NSWorkspace.shared
                let builtIn = swipeFingersNeeded(UserDefaults(suiteName: "com.apple.AppleMultitouchTrackpad"))
                let bluetooth = swipeFingersNeeded(
                    UserDefaults(suiteName: "com.apple.driver.AppleBluetoothMultitouch.trackpad"))
                let spot = readSpotlightHasSpace()
                let sm = CFPreferencesGetAppBooleanValue(
                    "GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString, nil)
                next = Snapshot(
                    voiceOver: ws.isVoiceOverEnabled,
                    reduceMotion: ws.accessibilityDisplayShouldReduceMotion,
                    increaseContrast: ws.accessibilityDisplayShouldIncreaseContrast,
                    reduceTransparency: ws.accessibilityDisplayShouldReduceTransparency,
                    swipeFingersBuiltIn: builtIn,
                    swipeFingersBluetooth: bluetooth,
                    spotlightHasSpace: spot,
                    stageManagerOn: sm)
            }
            let doneAt = CACurrentMediaTime()
            lock.lock()
            _snapshot = next
            _lastRefreshAt = doneAt
            _refreshInFlight = false
            let runFollowUp = _forcePending
            _forcePending = false
            // When a forced refresh arrived mid-flight, hold completions until the follow-up read finishes so
            // accessibility/preference observers always apply the newest snapshot rather than the stale in-flight one.
            let pending: [() -> Void]
            if runFollowUp {
                pending = []
            } else {
                pending = _completions
                _completions.removeAll(keepingCapacity: true)
            }
            lock.unlock()
            syncSwipeFingersFromCache(builtIn: next.swipeFingersBuiltIn, bluetooth: next.swipeFingersBluetooth)
            if !pending.isEmpty {
                DispatchQueue.main.async { pending.forEach { $0() } }
            }
            if runFollowUp {
                refreshAsync(force: true)
            }
        }
    }
}

/// Thread-safe cached VoiceOver state (< 100 ns read, refreshed exclusively off-main via `SystemPrefsCache`).
func isVoiceOverEnabledCached() -> Bool {
    SystemPrefsCache.voiceOver
}
func refreshVoiceOverState() {
    SystemPrefsCache.refreshAsync(force: true)
}
private let fingersAtLock = NSLock()
private var _fingersAt = 0.0
/// Last time 3 or more fingers moved on a trackpad (Space swipe). Thread-safe across main and background queues.
var fingersAt: Double {
    get {
        fingersAtLock.lock()
        defer { fingersAtLock.unlock() }
        return _fingersAt
    }
    set {
        fingersAtLock.lock()
        _fingersAt = newValue
        fingersAtLock.unlock()
    }
}
var onFingers: ((Int32) -> Void)?
var onFingersEnd: (() -> Void)?  // main thread: fingers dropped below swipe threshold after swipeSent
var onPinch: (() -> Void)?  // four or more fingers close together: macOS opens Spotlight or the apps
var fingers: Int32 = 0
var touchDevices: [AnyObject] = []  // ponytail: turn three-finger drag on and it leaves the tile too
/// A tap of four fingers = "all my windows"; works where the pointer is in a window, where a pinch is Chrome's page
/// zoom. most: most fingers down at once; moved: farthest one finger went, in parts of the trackpad's width; held:
/// seconds from first down to last up (a swipe moves more, a rest lasts longer).
var onTap4: (() -> Void)?
/// A screenshot starts at a new press of Command-Shift-3/4/5 or a new window of the screenshot tool, never while
/// either stays (a held key, a recording). The tool's window that a press opens 190 ms later is the same
/// screenshot.
func shotStarts(_ keys: Bool, _ keysWas: Bool, _ cap: Bool, _ capWas: Bool) -> Bool {
    (keys && !keysWas) || (cap && !capWas && !keysWas)
}
private let captureAppCacheLock = NSLock()
private var captureAppCache: [pid_t: (bundleID: String?, path: String?)] = [:]

/// True when `w` is one of macOS's persistent full-screen empty backdrop windows (e.g., `Screenshot` at layer 24
/// or `Notification Centre` at layer 23 with ~2.4 KB backing memory) that sit invisibly across the display.
func isEmptySystemBackdrop(_ w: [String: Any], screenAreas: [CGFloat]) -> Bool {
    guard let layer = w[kCGWindowLayer as String] as? Int, layer > 0, layer < 500 else { return false }
    guard let f = wsFrame(w), f.width > 0, f.height > 0 else { return false }
    let area = f.width * f.height
    guard screenAreas.contains(where: { $0 > 0 && area > $0 * 0.5 }) else { return false }
    if let mem = (w[kCGWindowMemoryUsage as String] as? NSNumber)?.intValue, mem <= 8192 {
        return true
    }
    let owner = (w[kCGWindowOwnerName as String] as? String)?.lowercased() ?? ""
    return owner == "screenshot" || owner.contains("screencapture")
}

/// True when `w` belongs to macOS's `screencaptureui` / `Screenshot` app (by owner name, bundle ID, or path).
private func isScreenCaptureUIOwner(
    _ w: [String: Any],
    bundleIDForPID: ((pid_t) -> String?)? = nil,
    pathForPID: ((pid_t) -> String?)? = nil,
    includeCaptureCLI: Bool = false
) -> Bool {
    let owner = (w[kCGWindowOwnerName as String] as? String)?.lowercased() ?? ""
    if includeCaptureCLI && owner == "screencapture" { return true }
    let ownerMatchesUI = owner.contains("screencapture") || owner == "screenshot"
    var bid: String?
    var path: String?
    if !ownerMatchesUI || includeCaptureCLI || bundleIDForPID != nil || pathForPID != nil {
        if let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid > 0 {
            if bundleIDForPID != nil || pathForPID != nil {
                bid = bundleIDForPID?(pid)?.lowercased()
                path = pathForPID?(pid)?.lowercased()
            } else {
                captureAppCacheLock.lock()
                let cached = captureAppCache[pid]
                captureAppCacheLock.unlock()
                if let cached {
                    bid = cached.bundleID
                    path = cached.path
                } else {
                    let app = NSRunningApplication(processIdentifier: pid)
                    let resolvedBid = app?.bundleIdentifier?.lowercased()
                    let resolvedPath =
                        processExecutablePath(pid, runningAppPath: { _ in app?.bundleURL?.path })?.lowercased()
                    captureAppCacheLock.lock()
                    if captureAppCache.count > 128 { captureAppCache.removeAll(keepingCapacity: true) }
                    captureAppCache[pid] = (resolvedBid, resolvedPath)
                    captureAppCacheLock.unlock()
                    bid = resolvedBid
                    path = resolvedPath
                }
            }
        }
    }
    if includeCaptureCLI && path?.hasSuffix("/screencapture") == true { return true }
    return ownerMatchesUI
        || bid == "com.apple.screencaptureui"
        || path?.contains("screencaptureui.app") == true
}

/// True when `w` belongs to an active interactive macOS screenshot session (`/usr/sbin/screencapture` or a
/// full-screen/high-layer `screencaptureui` overlay, which macOS 26/27 reports as owner `"Screenshot"` at layer 500),
/// ignoring the 5 s floating preview thumbnail, small recording indicator pill, and persistent empty system backdrops.
func isInteractiveScreenCaptureWindow(
    _ w: [String: Any],
    screenAreas: [CGFloat],
    bundleIDForPID: ((pid_t) -> String?)? = nil,
    pathForPID: ((pid_t) -> String?)? = nil
) -> Bool {
    // Ignore hidden/transparent overlay windows left alive by macOS while floating preview thumbnails linger.
    if let alpha = w[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { return false }
    // Ignore macOS's persistent full-screen low-layer empty backdrops (Screenshot layer 24, Notification Centre layer 23).
    if isEmptySystemBackdrop(w, screenAreas: screenAreas) { return false }
    guard
        isScreenCaptureUIOwner(
            w, bundleIDForPID: bundleIDForPID, pathForPID: pathForPID, includeCaptureCLI: true)
    else { return false }
    let owner = (w[kCGWindowOwnerName as String] as? String)?.lowercased() ?? ""
    if owner == "screencapture" { return true }
    if let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid > 0 {
        let p =
            pathForPID?(pid)?.lowercased()
            ?? {
                captureAppCacheLock.lock()
                defer { captureAppCacheLock.unlock() }
                return captureAppCache[pid]?.path
            }()
        if p?.hasSuffix("/screencapture") == true { return true }
    }
    guard let f = wsFrame(w), f.width > 0, f.height > 0 else { return false }
    let layer = (w[kCGWindowLayer as String] as? Int) ?? 0
    if layer >= 500, f.width >= 400, f.height >= 400 {
        return true
    }
    // Reject low-layer (1..<500) persistent backdrops owned by Screenshot/screencaptureui regardless of owner name.
    if layer > 0, layer < 500 { return false }
    let area = f.width * f.height
    return screenAreas.contains { $0 > 0 && area > $0 * 0.5 }
}

/// Returns the screen-space frame (top-down CG coordinates) when `w` is an active macOS floating screenshot
/// preview thumbnail in the bottom-right region of a real display, ignoring full-screen capture overlays,
/// slim recording/toolbar pills, and empty low-memory backdrops.
func screenCaptureThumbnailFrame(
    _ w: [String: Any],
    screenFrames: [CGRect],
    bundleIDForPID: ((pid_t) -> String?)? = nil,
    pathForPID: ((pid_t) -> String?)? = nil
) -> CGRect? {
    if let alpha = w[kCGWindowAlpha as String] as? Double, alpha <= 0.05 { return nil }
    let areas = screenFrames.map { $0.width * $0.height }
    if isEmptySystemBackdrop(w, screenAreas: areas) { return nil }
    if isInteractiveScreenCaptureWindow(
        w, screenAreas: areas, bundleIDForPID: bundleIDForPID, pathForPID: pathForPID)
    {
        return nil
    }
    guard isScreenCaptureUIOwner(w, bundleIDForPID: bundleIDForPID, pathForPID: pathForPID) else { return nil }
    // On macOS 27 real backed windows (including Screenshot thumbnails) report 2448 bytes; only reject 0-byte ghosts.
    if let mem = (w[kCGWindowMemoryUsage as String] as? NSNumber)?.intValue, mem == 0 { return nil }
    guard let f = wsFrame(w), f.width >= 50, f.width <= 520, f.height >= 45, f.height <= 420 else { return nil }
    // Reject wide slim recording/toolbar pills (e.g. 420x60) while keeping narrow strip thumbnails (e.g. 200x52).
    if f.width >= 340 && f.height <= 68 { return nil }
    guard screenFrames.contains(where: { $0.intersects(f) && f.midX >= $0.midX && f.midY >= $0.midY }) else {
        return nil
    }
    return f
}
func realScreenAreas() -> [CGFloat] {
    NSScreen.screens.filter { !isChukkiStage($0.displayID) }.map { $0.frame.width * $0.frame.height }
}
func isTap4(most: Int32, moved: Float, held: Double, swiped: Bool = false) -> Bool {
    !swiped && most == 4 && moved < 0.075 && held < 0.35
}
var tapFrom = 0.0
var tapMost: Int32 = 0
var tapMoved: Float = 0
var tapAt: [Int32: (x: Float, y: Float)] = [:]
var prevTouchAt: [Int32: (x: Float, y: Float)] = [:]  // under tapLock
var swipeSent = false  // under tapLock: each trackpad calls on its own thread
var gestureSwiped = false  // under tapLock: true once this gesture triggered a swipe so lifting never fires onTap4
var pinchSent = false  // under tapLock
var pinchFrom: (n: Int, wide: Float) = (0, 0)  // under tapLock: the widest hand since the finger count changed
var pinchMid: (x: Float, y: Float) = (0, 0)  // under tapLock: the middle of the hand when it was that wide
/// Four or more fingers came a tenth closer together: a pinch. In a swipe they come closer too, but the whole hand goes
/// much farther than that. Taken for a pinch, 10 of 16 swipes moved the keyboard to this app in the middle of the swipe.
func pinches(_ at: [(x: Float, y: Float)]) -> Bool {
    guard at.count >= 4 else { return false }
    let n = Float(at.count)
    let mid = (x: at.reduce(0) { $0 + $1.x } / n, y: at.reduce(0) { $0 + $1.y } / n)
    let wide = at.reduce(0) { $0 + hypot($1.x - mid.x, $1.y - mid.y) } / n
    if pinchFrom.n != at.count || wide > pinchFrom.wide * 1.001 {
        pinchFrom = (at.count, wide)
        pinchMid = mid
    }
    return wide < pinchFrom.wide * 0.9 && hypot(mid.x - pinchMid.x, mid.y - pinchMid.y) < 3 * (pinchFrom.wide - wide)
}
// a finger that went this far (parts of the trackpad's width, about 2 mm) is moving; a resting thumb is not.
// ponytail: tune if a slow swipe is missed
let swipeMove: Float = 0.015
let tapLock = NSLock()
/// Atomic gate so the 50-120 Hz MultitouchSupport callback exits immediately while Chukki is out of sight and no
/// tile holds the pointer. Resetting touch state when going inactive ensures instant, clean gesture tracking on return.
private let canvasTouchActive = OSAllocatedUnfairLock(initialState: true)
private func resetTouchGestureState() {
    tapLock.lock()
    swipeFrom.removeAll(keepingCapacity: true)
    fingers = 0
    swipeSent = false
    gestureSwiped = false
    pinchSent = false
    tapMost = 0
    tapAt.removeAll(keepingCapacity: true)
    prevTouchAt.removeAll(keepingCapacity: true)
    pinchFrom = (0, 0)
    tapLock.unlock()
}
func setCanvasTouchActive(_ on: Bool) {
    let changed = canvasTouchActive.withLock { state -> Bool in
        let diff = state != on
        state = on
        return diff
    }
    if changed, !on {
        resetTouchGestureState()
    }
}
func isCanvasTouchActive() -> Bool { canvasTouchActive.withLock { $0 } }
/// Thread-safe snapshot of the current trackpad finger count (`fingers` is mutated on the MultitouchSupport thread).
func currentFingers() -> Int32 {
    tapLock.lock()
    defer { tapLock.unlock() }
    return fingers
}
/// Per trackpad (each numbers its own touches): its touch count, and where each finger was when that count last
/// changed. A finger that lands or lifts starts every finger again: a thumb that rests through a minute of scroll
/// strokes drifts past swipeMove since it landed, but not within one stroke.
var swipeFrom: [Int: (n: Int32, at: [Int32: (x: Float, y: Float)])] = [:]  // under tapLock
/// Returns the finger's displacement from its start point on `pad` once it exceeds `swipeMove`, or nil if it
/// has not moved past `swipeMove` since the touch count last changed.
func swipeDelta(pad: Int, n: Int32, id: Int32, x: Float, y: Float) -> (dx: Float, dy: Float)? {
    var s = swipeFrom[pad] ?? (0, [:])
    if s.n != n { s = (n, [:]) }
    defer { swipeFrom[pad] = s }
    guard let a = s.at[id] else {
        s.at[id] = (x, y)
        return nil
    }
    let dx = x - a.x
    let dy = y - a.y
    return hypot(dx, dy) > swipeMove ? (dx, dy) : nil
}
/// Whether finger `id` of trackpad `pad`, with n fingers on it now, went past swipeMove since that pad's count last
/// changed.
func swipeMoved(pad: Int, n: Int32, id: Int32, x: Float, y: Float) -> Bool {
    swipeDelta(pad: pad, n: n, id: id, x: x, y: y) != nil
}
/// Counts how many moved fingers travel in a consistent shared direction (rejecting rolling taps or pinches whose
/// fingers splay or move in opposing directions).
func consistentSwipeMovingCount(_ deltas: [(dx: Float, dy: Float)]) -> Int32 {
    var units: [(ux: Float, uy: Float)] = []
    units.reserveCapacity(deltas.count)
    var sumX: Float = 0
    var sumY: Float = 0
    for d in deltas {
        let len = hypot(d.dx, d.dy)
        guard len > 0 else { continue }
        let ux = d.dx / len
        let uy = d.dy / len
        units.append((ux, uy))
        sumX += ux
        sumY += uy
    }
    let mag = hypot(sumX, sumY)
    guard !units.isEmpty, mag > 0.001 else { return 0 }
    let dirX = sumX / mag
    let dirY = sumY / mag
    var aligned: Int32 = 0
    for u in units where (u.ux * dirX + u.uy * dirY) >= 0.65 {
        aligned += 1
    }
    return aligned
}
/// True when a window's owner/path/bundle belongs to macOS's Open/Save file-picker XPC service.
func isOpenSavePanelOwner(name: String? = nil, path: String? = nil, bundleID: String? = nil) -> Bool {
    let fields = [name, path, bundleID].compactMap { $0?.lowercased() }
    return fields.contains {
        $0.contains("openandsavepanelservice") || $0.contains("savepanel") || $0.contains("openpanel")
    }
}
/// Stamps direct input on initial touch-down or when an active finger moves past trackpad micro-jitter, so a
/// stationary resting finger does not keep resetting the 2.5 s battery reading dwell.
func shouldStampDirectInput(touchCount: Int32, prevFingers: Int32, padNeed: Int32, maxDelta: Float) -> Bool {
    touchCount > 0 && touchCount < padNeed && (touchCount > prevFingers || maxDelta > 0.0015)
}
/// The finger rule: 3 or more moving fingers leave the tile (a swipe between desktops); a resting thumb with a
/// two-finger scroll is 2 moving and stays. Pure, so the self-check and do=fingers test the trackpad thread's rule.
/// With three-finger drag on, or three-finger swipes off, macOS swipes with 4 fingers, so 4 moving fingers leave.
func fingersLeave(_ moving: Int32, need: Int32 = swipeFingers) -> Bool { moving >= need }
func swipeFingersNeeded(_ p: UserDefaults?) -> Int32 {
    guard let p else { return 3 }
    let three = ["TrackpadThreeFingerHorizSwipeGesture", "TrackpadThreeFingerVertSwipeGesture"].contains {
        p.object(forKey: $0) == nil || p.integer(forKey: $0) != 0
    }
    return p.bool(forKey: "TrackpadThreeFingerDrag") || !three ? 4 : 3
}
func swipeFingersNeeded(builtIn: UserDefaults?, bluetooth: UserDefaults?) -> Int32 {
    max(swipeFingersNeeded(builtIn), swipeFingersNeeded(bluetooth))
}
/// Resolves swipe finger count for one specific trackpad type so an idle Bluetooth plist with 3-finger drag does
/// not break 3-finger Space swipes on the built-in trackpad (and vice versa).
func swipeFingersNeeded(isBuiltIn: Bool, builtIn: UserDefaults?, bluetooth: UserDefaults?) -> Int32 {
    swipeFingersNeeded(isBuiltIn ? builtIn : bluetooth)
}
private let swipeFingersLock = NSLock()
private var touchDeviceBuiltIn: [Int: Bool] = [:]
private var _swipeFingersBuiltIn: Int32 = 3
private var _swipeFingersBluetooth: Int32 = 3
private var _swipeFingers: Int32 = 3
var swipeFingers: Int32 {
    swipeFingersLock.lock()
    defer { swipeFingersLock.unlock() }
    return _swipeFingers
}
func swipeFingersForDevice(pad: Int) -> Int32 {
    swipeFingersLock.lock()
    defer { swipeFingersLock.unlock() }
    if let builtIn = touchDeviceBuiltIn[pad] {
        return builtIn ? _swipeFingersBuiltIn : _swipeFingersBluetooth
    }
    return _swipeFingers
}
fileprivate func syncSwipeFingersFromCache(builtIn: Int32, bluetooth: Int32) {
    swipeFingersLock.lock()
    _swipeFingersBuiltIn = builtIn
    _swipeFingersBluetooth = bluetooth
    if !touchDeviceBuiltIn.isEmpty {
        let hasBuiltIn = touchDeviceBuiltIn.values.contains(true)
        let hasBluetooth = touchDeviceBuiltIn.values.contains(false)
        if hasBuiltIn && !hasBluetooth {
            _swipeFingers = builtIn
        } else if hasBluetooth && !hasBuiltIn {
            _swipeFingers = bluetooth
        } else {
            _swipeFingers = min(builtIn, bluetooth)
        }
    } else {
        _swipeFingers = max(builtIn, bluetooth)
    }
    swipeFingersLock.unlock()
}
func refreshSwipeFingers() {
    SystemPrefsCache.refreshAsync(force: true)
}
private typealias MTFrameCallback =
    @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

private struct MTAPI {
    let list: @convention(c) () -> Unmanaged<CFArray>?
    let register: @convention(c) (UnsafeMutableRawPointer?, MTFrameCallback) -> Void
    let unregister: (@convention(c) (UnsafeMutableRawPointer?, MTFrameCallback) -> Void)?
    let start: @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
    let stop: (@convention(c) (UnsafeMutableRawPointer?) -> Void)?
    let isRunning: (@convention(c) (UnsafeMutableRawPointer?) -> Bool)?
    let isBuiltIn: (@convention(c) (UnsafeMutableRawPointer?) -> Bool)?
    let getDeviceID: (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt64>?) -> Int32)?

    static let shared: MTAPI? = {
        guard
            let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
            let list = dlsym(h, "MTDeviceCreateList"),
            let reg = dlsym(h, "MTRegisterContactFrameCallback"),
            let start = dlsym(h, "MTDeviceStart")
        else { return nil }
        return MTAPI(
            list: unsafeBitCast(list, to: (@convention(c) () -> Unmanaged<CFArray>?).self),
            register: unsafeBitCast(reg, to: (@convention(c) (UnsafeMutableRawPointer?, MTFrameCallback) -> Void).self),
            unregister: dlsym(h, "MTUnregisterContactFrameCallback").map {
                unsafeBitCast($0, to: (@convention(c) (UnsafeMutableRawPointer?, MTFrameCallback) -> Void).self)
            },
            start: unsafeBitCast(start, to: (@convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32).self),
            stop: dlsym(h, "MTDeviceStop").map {
                unsafeBitCast($0, to: (@convention(c) (UnsafeMutableRawPointer?) -> Void).self)
            },
            isRunning: dlsym(h, "MTDeviceIsRunning").map {
                unsafeBitCast($0, to: (@convention(c) (UnsafeMutableRawPointer?) -> Bool).self)
            },
            isBuiltIn: dlsym(h, "MTDeviceIsBuiltIn").map {
                unsafeBitCast($0, to: (@convention(c) (UnsafeMutableRawPointer?) -> Bool).self)
            },
            getDeviceID: dlsym(h, "MTDeviceGetDeviceID").map {
                unsafeBitCast(
                    $0, to: (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt64>?) -> Int32).self)
            })
    }()
}

private let touchLifecycleQueue = DispatchQueue(label: "chukki.touch.lifecycle", qos: .userInteractive)
private var watchedTouchDeviceIDs: [UInt64] = []
private var touchNeedsRestart = false
private var touchWakeWork: DispatchWorkItem?
private var touchVerifyWork: DispatchWorkItem?

/// Injectable test hook invoked synchronously when touch lifecycle recovery methods run.
var touchRecoveryHookForTesting: ((String) -> Void)?

/// Pure decision for whether MultitouchSupport trackpad watchers must be torn down and re-attached.
func shouldRestartTouchDevices(
    watchedIDs: [UInt64], currentIDs: [UInt64], allRunning: Bool, needsRestart: Bool
) -> Bool {
    if needsRestart { return !currentIDs.isEmpty || !watchedIDs.isEmpty }
    if watchedIDs.isEmpty { return !currentIDs.isEmpty }
    if !allRunning { return true }
    return !currentIDs.isEmpty && watchedIDs != currentIDs
}

private func touchDeviceID(for dev: AnyObject, api: MTAPI) -> UInt64 {
    let p = Unmanaged.passUnretained(dev).toOpaque()
    if let getID = api.getDeviceID {
        var devID: UInt64 = 0
        if getID(p, &devID) == 0, devID != 0 { return devID }
    }
    return UInt64(UInt(bitPattern: p))
}

// ponytail: the finger count (`fingers`) and the tap (`tapAt`, `tapMost`) are shared by all trackpads,
// under tapLock. Two trackpads used at once mix their counts, which can give a second no-op hop or a missed
// change to 3 fingers. The swipe test is per trackpad already (swipeFrom). Upgrade when that matters: keep
// the count and the tap per pad too.
// the trackpad's thread, about 50 times a second: only 3 moving fingers, and a tap of 4, go to the main
// thread
private func mtContactFrameCallback(
    _ dev: UnsafeMutableRawPointer?, _ touches: UnsafeMutableRawPointer?, _ n: Int32, _ at: Double, _ frame: Int32
) -> Int32 {
    guard isCanvasTouchActive() else { return 0 }
    if n > 0 { hand?.wakeFromInput() }
    let pad = Int(bitPattern: dev)
    let padNeed = swipeFingersForDevice(pad: pad)
    tapLock.lock()
    defer { tapLock.unlock() }
    if n == 0 { swipeFrom[pad] = nil }
    if n > 0 {
        let prevFingers = fingers
        if fingers == 0 {
            tapFrom = at
            tapMost = 0
            tapMoved = 0
            tapAt = [:]
            prevTouchAt.removeAll(keepingCapacity: true)
            swipeSent = false
            gestureSwiped = false
            pinchSent = false
            pinchFrom = (0, 0)
        }
        tapMost = max(tapMost, n)
        // One touch is 96 bytes: its number at byte 16, its position at 32 and 36 (0...1). The
        // layout is private, so it is checked: a value outside 0...1 means another macOS layout and
        // no touch is ever a tap (log row "moved 9"). At most 5 touches are read: a tap has 4, so a
        // short buffer of another layout is never read past its end.
        if n > 5 { tapMoved = 9 }
        let checkSwipe = n >= padNeed
        var deltas: [(dx: Float, dy: Float)] = []
        if checkSwipe { deltas.reserveCapacity(min(Int(n), 5)) }
        var spots: [(x: Float, y: Float)] = []
        var maxDelta: Float = 0
        for i in 0..<min(Int(n), 5) {
            guard let f = touches.map({ $0 + i * 96 }) else {
                tapMoved = 9
                break
            }
            let id = f.loadUnaligned(fromByteOffset: 16, as: Int32.self)
            let x = f.loadUnaligned(fromByteOffset: 32, as: Float.self)
            let y = f.loadUnaligned(fromByteOffset: 36, as: Float.self)
            guard (0...1).contains(x), (0...1).contains(y) else {
                tapMoved = 9
                break
            }
            if let prev = prevTouchAt[id] {
                maxDelta = max(maxDelta, hypot(x - prev.x, y - prev.y))
            }
            prevTouchAt[id] = (x, y)
            if let s = tapAt[id] { tapMoved = max(tapMoved, hypot(x - s.x, y - s.y)) } else { tapAt[id] = (x, y) }
            if checkSwipe, let delta = swipeDelta(pad: pad, n: n, id: id, x: x, y: y) { deltas.append(delta) }
            spots.append((x, y))
        }
        if shouldStampDirectInput(touchCount: n, prevFingers: prevFingers, padNeed: padNeed, maxDelta: maxDelta) {
            Tile.noteDirectInput(scroll: n == 2)
        }
        // A thumb or palm resting on the trackpad during a two-finger scroll counted as 3 fingers
        // and took the pointer out of the window. Now only fingers moving together in one direction leave.
        if checkSwipe {
            let moving = consistentSwipeMovingCount(deltas)
            if fingersLeave(moving, need: padNeed), !swipeSent {
                swipeSent = true
                gestureSwiped = true
                DispatchQueue.main.async {
                    onFingers?(moving)
                    if Perf.on { Perf.shared.swiping() }
                }
            }
        }
        if !pinchSent, pinches(spots) {
            pinchSent = true
            DispatchQueue.main.async { onPinch?() }
        }
        // all fingers up after 4 or more: a row in the log each time, so a tap that did nothing can
        // be explained
        if swipeSent, n < padNeed {
            swipeSent = false
            DispatchQueue.main.async { onFingersEnd?() }
        }
    } else {
        if swipeSent {
            swipeSent = false
            DispatchQueue.main.async { onFingersEnd?() }
        }
        if fingers > 0, tapMost >= 4 {
            let most = tapMost
            let moved = tapMoved
            let held = at - tapFrom
            let swiped = gestureSwiped
            let tap = isTap4(most: most, moved: moved, held: held, swiped: swiped)
            DispatchQueue.main.async {
                log(
                    "touch: \(most) fingers for \(Int(held * 1000)) ms, moved \(moved) of the trackpad: \(tap ? "a tap, all windows" : "no tap")"
                )
                if tap { onTap4?() }
            }
        }
        gestureSwiped = false
    }
    fingers = n
    return 0
}

private func stopFingersLocked(markNeedsRestart: Bool) {
    if markNeedsRestart { touchNeedsRestart = true }
    if let api = MTAPI.shared {
        for d in touchDevices {
            let p = Unmanaged.passUnretained(d).toOpaque()
            api.unregister?(p, mtContactFrameCallback)
            api.stop?(p)
        }
    }
    // ARC owns the CFArray-bridged device objects returned by takeRetainedValue(); never call MTDeviceRelease manually.
    touchDevices.removeAll()
    watchedTouchDeviceIDs.removeAll()
    swipeFingersLock.lock()
    touchDeviceBuiltIn.removeAll()
    swipeFingersLock.unlock()
    resetTouchGestureState()
}

private func startFingersLocked(reason: String?) {
    guard let api = MTAPI.shared else {
        return log("touch: MultitouchSupport not found, the swipe fix is off")
    }
    touchDevices = (api.list()?.takeRetainedValue() as? [AnyObject]) ?? []
    var builtInMap: [Int: Bool] = [:]
    var ids: [UInt64] = []
    ids.reserveCapacity(touchDevices.count)
    for d in touchDevices {
        let p = Unmanaged.passUnretained(d).toOpaque()
        if let isBuiltInFn = api.isBuiltIn {
            builtInMap[Int(bitPattern: p)] = isBuiltInFn(p)
        }
        ids.append(touchDeviceID(for: d, api: api))
    }
    watchedTouchDeviceIDs = ids
    if api.isBuiltIn != nil {
        swipeFingersLock.lock()
        touchDeviceBuiltIn = builtInMap
        swipeFingersLock.unlock()
        refreshSwipeFingers()
    }
    for d in touchDevices {
        let p = Unmanaged.passUnretained(d).toOpaque()
        api.register(p, mtContactFrameCallback)
        _ = api.start(p, 0)
    }
    touchNeedsRestart = touchDevices.isEmpty
    let suffix = reason.map { " (\($0))" } ?? ""
    log(
        "touch: watching \(touchDevices.count) trackpad(s) for \(swipeFingers) or more moving fingers and a four-finger tap\(suffix)"
    )
}

private func ensureFingersAliveLocked(reason: String) {
    guard let api = MTAPI.shared else { return }
    let current = (api.list()?.takeRetainedValue() as? [AnyObject]) ?? []
    let currentIDs = current.map { touchDeviceID(for: $0, api: api) }
    let allRunning: Bool = {
        guard !touchDevices.isEmpty, let isRunning = api.isRunning else { return !touchDevices.isEmpty }
        return touchDevices.allSatisfy { isRunning(Unmanaged.passUnretained($0).toOpaque()) }
    }()
    guard
        shouldRestartTouchDevices(
            watchedIDs: watchedTouchDeviceIDs, currentIDs: currentIDs,
            allRunning: allRunning, needsRestart: touchNeedsRestart)
    else { return }
    stopFingersLocked(markNeedsRestart: false)
    startFingersLocked(reason: reason)
}

func watchFingers() {
    touchLifecycleQueue.async {
        guard touchDevices.isEmpty else { return }
        startFingersLocked(reason: nil)
    }
}

/// Tears down MultitouchSupport watchers before full system sleep so dead HID handles are never held across wake.
func stopFingers(reason: String, markNeedsRestart: Bool = true) {
    if let hook = touchRecoveryHookForTesting { return hook("stop:\(reason)") }
    touchLifecycleQueue.async {
        touchWakeWork?.cancel()
        touchWakeWork = nil
        touchVerifyWork?.cancel()
        touchVerifyWork = nil
        stopFingersLocked(markNeedsRestart: markNeedsRestart)
        log("touch: stopped trackpad watch (\(reason))")
    }
}

/// Re-attaches MultitouchSupport watchers after system wake, with a delayed verify pass for slow HID re-enumeration.
func restartFingersAfterWake(reason: String = "wake") {
    if let hook = touchRecoveryHookForTesting { return hook("restart:\(reason)") }
    touchLifecycleQueue.async {
        touchWakeWork?.cancel()
        touchVerifyWork?.cancel()
        let wake = DispatchWorkItem {
            touchWakeWork = nil
            stopFingersLocked(markNeedsRestart: false)
            startFingersLocked(reason: reason)
        }
        let verify = DispatchWorkItem {
            touchVerifyWork = nil
            ensureFingersAliveLocked(reason: "\(reason)-verify")
        }
        touchWakeWork = wake
        touchVerifyWork = verify
        touchLifecycleQueue.asyncAfter(deadline: .now() + 0.4, execute: wake)
        touchLifecycleQueue.asyncAfter(deadline: .now() + 2.0, execute: verify)
    }
}

/// Restarts MultitouchSupport watchers if any device stopped, died across sleep, or changed on reconnect.
func ensureFingersAlive(reason: String) {
    if let hook = touchRecoveryHookForTesting { return hook("ensure:\(reason)") }
    touchLifecycleQueue.async {
        ensureFingersAliveLocked(reason: reason)
    }
}
/// For the log: which display has the active menu bar ("stage", "screen", "?"). Control-arrow probably acts on that
/// display (GESTURES.md, case b).
let menuBarDisplay: () -> String = {
    let rt = UnsafeMutableRawPointer(bitPattern: -2)
    guard let c = dlsym(rt, "CGSMainConnectionID"), let m = dlsym(rt, "CGSCopyActiveMenuBarDisplayIdentifier") else {
        return { "?" }
    }
    let cid = unsafeBitCast(c, to: (@convention(c) () -> Int32).self)
    let copy = unsafeBitCast(m, to: (@convention(c) (Int32) -> Unmanaged<CFString>?).self)
    return { copy(cid())?.takeRetainedValue() as String? ?? "?" }
}()
func barOn(_ stages: [CGDirectDisplayID]) -> String {
    let b = menuBarDisplay()
    let s = stages.compactMap { CGDisplayCreateUUIDFromDisplayID($0)?.takeRetainedValue() }.map {
        CFUUIDCreateString(nil, $0) as String
    }
    return b == "?" ? "?" : s.contains(b) ? "stage" : "screen"
}
/// A row that ends with that display. Asked on the log's thread: the question waits for the window server, up to 6
/// ms of the 8.3 ms a frame has (measured), and it was asked at every way in and out of a window.
func logBar(_ s: String, _ stages: [CGDirectDisplayID]) { logQueue.async { log("\(s) menu bar on \(barOn(stages))") } }
/// Command-Tab, Command-Space or Control-arrow is down. Polled, no event tap. If key state needs Input Monitoring,
/// this stays false and nothing changes. Command-Space: Spotlight, like the app switcher, shows on the display with
/// the active menu bar, which is the stage while you work in a tile.
/// Tracks modifier+Space chord state so releasing Control/Option/Shift slightly before Space in
/// `Ctrl+Cmd+Space` (macOS Emoji & Symbols) or `Opt+Cmd+Space` never misfires as plain `Cmd+Space`.
struct SystemKeyChordState {
    var spaceWithOtherMod = false
    var otherModWithCmdAt: Double = -99

    mutating func shouldFire(
        flags: CGEventFlags, tabDown: Bool, spaceDown: Bool, arrowDown: Bool, now: Double
    ) -> Bool {
        let mods = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        let hasOtherMod = !mods.intersection([.maskControl, .maskAlternate, .maskShift]).isEmpty
        let hasCmd = mods.contains(.maskCommand)
        if !spaceDown {
            spaceWithOtherMod = false
        } else if hasOtherMod {
            spaceWithOtherMod = true
        }
        if hasOtherMod && (hasCmd || spaceDown) {
            otherModWithCmdAt = now
        }
        if hasCmd && tabDown { return true }
        if mods == .maskCommand && spaceDown {
            if spaceWithOtherMod || now - otherModWithCmdAt < 0.35 { return false }
            return true
        }
        if mods == .maskControl && arrowDown { return true }
        return false
    }
}
func systemKeySnapshot() -> (flags: CGEventFlags, tabDown: Bool, spaceDown: Bool, arrowDown: Bool) {
    let f = CGEventSource.flagsState(.combinedSessionState)
    let down = { (k: Int) in CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(k)) }
    return (
        f,
        down(kVK_Tab),
        down(kVK_Space),
        down(kVK_LeftArrow) || down(kVK_RightArrow) || down(kVK_UpArrow) || down(kVK_DownArrow)
    )
}
func systemKeysDown() -> Bool {
    let snap = systemKeySnapshot()
    let mods = snap.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
    return (snap.flags.contains(.maskCommand) && snap.tabDown)
        // Control-Command-Space is the page's emoji picker.
        || (mods == .maskCommand && snap.spaceDown)
        // Control alone: Control-Shift-arrow is a page's.
        || (mods == .maskControl && snap.arrowDown)
}
/// Which macOS screenshot shortcut chord is currently held (`Cmd+Shift+3/4/5`).
enum ShotKeyKind: Equatable {
    case none
    case instant
    case interactive
    case toolbar
}

/// Pure classifier for `Cmd+Shift+3` (instant), `Cmd+Shift+4` (interactive crosshair), and `Cmd+Shift+5` (toolbar).
func classifyShotKeyKind(flags: CGEventFlags, key3: Bool, key4: Bool, key5: Bool) -> ShotKeyKind {
    guard flags.isSuperset(of: [.maskCommand, .maskShift]) else { return .none }
    if key5 { return .toolbar }
    if key4 { return .interactive }
    if key3 { return .instant }
    return .none
}

/// Command-Shift-3, 4 or 5 currently held. Polled only while Command is held.
func shotKeyKind() -> ShotKeyKind {
    // Fast in-process gate on main so 120 Hz mouse-move guards skip CGEventSource IPC when Cmd+Shift is up.
    if Thread.isMainThread, !NSEvent.modifierFlags.isSuperset(of: [.command, .shift]) { return .none }
    let f = CGEventSource.flagsState(.combinedSessionState)
    guard f.isSuperset(of: [.maskCommand, .maskShift]) else { return .none }
    let down = { (k: Int) in CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(k)) }
    return classifyShotKeyKind(
        flags: f, key3: down(kVK_ANSI_3), key4: down(kVK_ANSI_4), key5: down(kVK_ANSI_5))
}

/// Command-Shift-3, 4 or 5 is down (interactive macOS screenshot / recording). Polled only while Command is held.
func shotKeysDown() -> Bool { shotKeyKind() != .none }
func isReturnKeyCode(_ code: UInt16) -> Bool {
    code == UInt16(kVK_Return) || code == UInt16(kVK_ANSI_KeypadEnter)
}
func isReturnKeyDown() -> Bool {
    CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Return))
        || CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_ANSI_KeypadEnter))
}
func spaceDown() -> Bool { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Space)) }
func escapeKeyDown() -> Bool { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Escape)) }
/// Tag applied to synthetic Command-Space events so shortcut listeners never re-trigger on our own re-toggle.
let syntheticCommandSpaceTag: Int64 = 0x4348_4353
private let spotlightCacheLock = NSLock()
private var syntheticCommandSpaceUntil: Double = 0
func isSyntheticCommandSpaceActive(now: Double = CACurrentMediaTime()) -> Bool {
    spotlightCacheLock.lock()
    defer { spotlightCacheLock.unlock() }
    return now < syntheticCommandSpaceUntil
}
func invalidateSpotlightHasSpaceCache() {
    SystemPrefsCache.refreshAsync(force: true)
}
/// Is Command-Space macOS's Spotlight? No: you gave the key to another launcher and turned Spotlight's off (Keyboard
/// settings, number 64 of the system's shortcuts).
func spotlightHasSpace(_ keys: [String: Any]?) -> Bool {
    guard let k = keys?["64"] as? [String: Any] else { return true }  // never changed: Command-Space
    guard (k["enabled"] as? NSNumber)?.boolValue != false else { return false }
    guard let p = (k["value"] as? [String: Any])?["parameters"] as? [Int], p.count == 3 else { return true }
    return p[1] == kVK_Space && p[2] == 0x100000
}
private func readSpotlightHasSpace() -> Bool {
    spotlightHasSpace(UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"))
}
func spotlightHasSpace() -> Bool {
    SystemPrefsCache.spotlightHasSpace
}
func pressCommandSpace() {
    spotlightCacheLock.lock()
    syntheticCommandSpaceUntil = CACurrentMediaTime() + 0.15
    spotlightCacheLock.unlock()
    let src = CGEventSource(stateID: .privateState)
    for down in [true, false] {
        guard let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Space), keyDown: down) else {
            continue
        }
        e.flags = .maskCommand
        e.setIntegerValueField(.eventSourceUserData, value: syntheticCommandSpaceTag)
        e.post(tap: .cghidEventTap)
    }
}
/// Command-Q with the pointer in a tile went to Chrome, the active app, and quit every Chrome window. A sent key
/// cannot be taken back by a poll (systemKeysDown sees it after Chrome has it), so while it would go to a tile's
/// app (CanvasView.quitHeld) a Carbon hot key takes Command-Q first, as the jump keys do (AppDelegate); no event
/// tap. CanvasView.hotKey 55 quits on purpose.
private var quitKey: EventHotKeyRef?
#if HOOKS
    var quitKeyHeld: Bool { quitKey != nil }  // tests: Command-Q is this app's now, whatever app is in front
#endif
func holdQuitKey(_ on: Bool) {
    guard on != (quitKey != nil) else { return }
    if let r = quitKey {
        UnregisterEventHotKey(r)
        quitKey = nil
        return
    }
    var r: EventHotKeyRef?
    if RegisterEventHotKey(
        UInt32(kVK_ANSI_Q), UInt32(cmdKey), EventHotKeyID(signature: 0x5443_4B59, id: 55), GetEventDispatcherTarget(),
        0, &r) == noErr
    {
        quitKey = r
    } else {
        log("hot key: Command-Q could not be held while the pointer is in a window")
    }
}
/// The workbench needs Stage Manager off: with it on, only the focused tile stays live (measured: the other windows
/// go to its strip at 143x97, one at 0 pictures per second). This app turns it off at launch and back on at quit.
/// The note in this app's own settings survives a crash, so the next launch still puts it back.
func stageManager(on: Bool, asyncSync: Bool = false) {
    SystemPrefsCache.noteStageManager(on)
    CFPreferencesSetAppValue(
        "GloballyEnabled" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse, "com.apple.WindowManager" as CFString)
    if asyncSync {
        DispatchQueue.global(qos: .utility).async {
            CFPreferencesAppSynchronize("com.apple.WindowManager" as CFString)
        }
    } else {
        CFPreferencesAppSynchronize("com.apple.WindowManager" as CFString)
    }
}
func stageManagerIsOn() -> Bool {
    CFPreferencesGetAppBooleanValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString, nil)
}  // Launch/quit synchronous readback; steady-state watchStageManager reads SystemPrefsCache off-main.
extension CanvasView {
    /// Once a second. If Stage Manager is turned on while the app runs, it takes the windows off the hidden
    /// display: they send no pictures (a small one stays, stretched) and do not take the keyboard (9 clicks
    /// thrown out in one run). The app used to look only at launch and said nothing. It is not turned off
    /// without asking, because you turned it on.
    func watchStageManager() {
        // Trigger a coalesced off-main refresh so Stage Manager toggles surface within 1-2 ticks rather than 30 s.
        SystemPrefsCache.refreshAsync()
        let on = SystemPrefsCache.stageManagerOn
        if on != stageManagerCame {
            log("Stage Manager: turned \(on ? "on" : "off") while the app runs")
        } else if !on || toast != nil || stageManagerSeen {
            return
        }  // on, and another toast took its place and went: shown again
        stageManagerCame = on
        stageManagerSeen = false
        if on {
            showToast(Copy.Toast.stageManager, action: Copy.Toast.turnOff) {
                (NSApp.delegate as? AppDelegate)?.takeStageManager()
            }
        } else if toast?.accessibilityIdentifier() == "stageManager" {
            hideToast()
        }
    }
}
/// The app can also end with no quit: a crash, Force Quit, kill -9. A shell waits on a pipe that only this app
/// holds, at no cost; the pipe ends with the app, however it ends. If the note is still there then and no new
/// Chukki runs (it would have the note), the shell puts Stage Manager back. After a power cut nothing runs: the
/// next launch and quit do it.
func guardStageManager() -> Pipe? {
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = [
        "-c",
        """
        trap '' TERM INT HUP; read -r _
        [ "$(defaults read "$0" stageManagerWasOn 2>/dev/null)" = 1 ] && ! pgrep -xq Chukki || exit 0
        defaults write com.apple.WindowManager GloballyEnabled -bool true
        pgrep -xq Chukki && exit 0
        defaults delete "$0" stageManagerWasOn; defaults write "$0" stageManagerBack -float "$(date +%s)"
        """, Bundle.main.bundleIdentifier ?? "",
    ]
    p.standardInput = pipe
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do {
        try p.run()
        return pipe
    } catch {
        log("Stage Manager: no guard, \(error.localizedDescription)")
        return nil
    }
}
/// Was Stage Manager yours to get back? Two launches after a Mac restart found it off and took that as your choice.
/// A restart ends this app and the Dock's window manager together, and that one can write its own old "off" over
/// the "on" this app had just put back. So: off now, put back by this app's last quit, and the Mac started since:
/// it counts as on. putBack: when the last quit put it back, 0 for never; boot: when the Mac started (seconds since
/// 1970).
func stageManagerWas(on: Bool, putBack: Double, boot: Double) -> Bool { on || putBack > 0 && putBack < boot }
