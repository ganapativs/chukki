// Hidden display: the stage where the real Chrome windows live.
import AppKit

// MARK: hidden display (the stage where the real Chrome windows live)
/// The stage's refresh rate, updated only when a brand-new `CGVirtualDisplay` is created (`newStage()`):
/// calling `apply(stageMode)` on an existing stage to switch 60 -> 120 gave 87 to 94 fps, whereas creating a
/// fresh 120 Hz stage on dock/undock or lid open gives 119 to 121 fps. Lock-guarded for off-main stream readers.
private let stageHzLock = NSLock()
private var _stageHz: Int =
    CommandLine.arguments.contains("--stage60") || (fastestScreen()?.maximumFramesPerSecond ?? 120) < 100 ? 60 : 120
var stageHz: Int {
    get {
        stageHzLock.lock()
        defer { stageHzLock.unlock() }
        return _stageHz
    }
    set {
        stageHzLock.lock()
        _stageHz = newValue
        stageHzLock.unlock()
    }
}
/// Pure refresh-rate decision for a fresh virtual stage given all active real display refresh rates.
func resolvedStageHz(realScreenHz: [Int], force60: Bool = CommandLine.arguments.contains("--stage60")) -> Int {
    guard !force60 else { return 60 }
    guard let fastest = realScreenHz.max() else { return 120 }
    return fastest >= 100 ? 120 : 60
}

/// True when `id` is one of Chukki's own virtual stage displays (vendor 0x7AB).
func isChukkiStage(_ id: CGDirectDisplayID) -> Bool {
    CGDisplayVendorNumber(id) == 0x7AB
}
/// True when `id` is a mirrored slave display rather than a primary/independent display.
func isMirroredSlave(_ id: CGDirectDisplayID) -> Bool {
    CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay
}
/// Pure hardware-display filter used by display enumeration and self-checks: excludes Chukki's virtual stages
/// (`0x7AB`), any explicitly excluded stage IDs, and mirrored slave displays.
func isPrimaryRealDisplay(
    id: CGDirectDisplayID, vendor: UInt32, mirrors: CGDirectDisplayID, excluded: [CGDirectDisplayID] = []
) -> Bool {
    vendor != 0x7AB && mirrors == kCGNullDirectDisplay && !excluded.contains(id)
}
extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? 0
    }
    /// The same after a restart and another port, where displayID is a new number. nil: one of this app's own.
    var uuid: String? {
        guard !isChukkiStage(displayID), let u = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, u) as String
    }
}

/// Your fastest real screen (a 120 Hz built-in beats a 60 Hz external), the menu-bar screen on a tie: what the hidden
/// display's rate is made for. Never falls back to a 0x7AB stage display.
func fastestScreen() -> NSScreen? {
    let real = NSScreen.screens.filter { !isChukkiStage($0.displayID) }
    // max keeps the first of equals: screens[0] has the menu bar
    return real.max { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond }
}
/// The screen the canvas lives on: the one you put it on last, while that is attached, else the fastest.
func canvasScreen() -> NSScreen? {
    let last = UserDefaults.standard.string(forKey: "canvasScreen")
    return last.flatMap { id in NSScreen.screens.first { $0.uuid == id } } ?? fastestScreen()
}
/// You moved the canvas from one screen to the other. With the first one gone macOS moved it: back at your desk a start
/// goes to the screen there again.
func movedByHand(from: String?, to: String, attached: [String]) -> Bool {
    from.map { $0 != to && attached.contains($0) } ?? false
}
/// Pure pixel-scale rule for a hidden display given all real displays `(width, backing)` and the canvas's per-slot
/// point width (`slotWidth`). Keeps 1x when a single logical slot is already >= 3400 pt (native 1x 4K+) and no
/// >= 3400 pt HiDPI display is attached (preventing 8K/15K framebuffers even if a Retina lid opens later); uses 2x
/// whenever any real display is HiDPI (>= 2x) or physically wider than a single slot so 4K `reach` and mixed
/// 1x+Retina monitor setups stay razor sharp.
func stagePixelScale(screens: [(width: CGFloat, backing: CGFloat)], slotWidth: CGFloat) -> Int {
    guard !screens.isEmpty else { return 2 }
    if slotWidth >= 3400, !screens.contains(where: { $0.width >= 3400 && $0.backing >= 2 }) { return 1 }
    if screens.contains(where: { $0.backing >= 2 || $0.width * max($0.backing, 1) > slotWidth * 1.05 }) {
        return 2
    }
    return 1
}

struct DisplayAdaptationPlan: Equatable {
    let tileSize: CGSize
    let pixelScale: Int
    let maxHz: Int
    let needsStageSwap: Bool
    let needsRateUpdate: Bool
}

/// Computes live canvas tile sizing, virtual-stage pixel density, and effective refresh ceiling when moving
/// or docking between laptop Retina and external 4K displays. Pure and testable off-screen.
func planDisplayAdaptation(
    screenSize: CGSize,
    safeAreaTop: CGFloat,
    screenMaxHz: Int,
    stageHzCap: Int = stageHz,
    allRealScreens: [(width: CGFloat, backing: CGFloat)],
    currentTileSize: CGSize,
    currentStageScale: Int,
    currentActiveHz: Int,
    forceStage60: Bool = CommandLine.arguments.contains("--stage60")
) -> DisplayAdaptationPlan {
    let clampedSize = CGSize(
        width: max(600, screenSize.width.rounded()),
        height: max(400, (screenSize.height - max(0, safeAreaTop)).rounded()))
    let scale = stagePixelScale(screens: allRealScreens, slotWidth: clampedSize.width)
    let hzUpgradeNeedsSwap = !forceStage60 && screenMaxHz >= 100 && stageHzCap < 100
    let effectiveCap = hzUpgradeNeedsSwap ? 120 : stageHzCap
    let nextHz = screenMaxHz >= 30 ? min(effectiveCap, screenMaxHz) : effectiveCap
    let sizeChanged =
        abs(clampedSize.width - currentTileSize.width) >= 2
        || abs(clampedSize.height - currentTileSize.height) >= 2
    return DisplayAdaptationPlan(
        tileSize: clampedSize,
        pixelScale: scale,
        maxHz: nextHz,
        needsStageSwap: sizeChanged || scale != currentStageScale || hzUpgradeNeedsSwap,
        needsRateUpdate: nextHz != currentActiveHz)
}

/// Pure guard ensuring live display stage swaps strictly obey `DisplayGate` 2.6 s quiet intervals
/// and never run concurrently.
func canAdaptDisplayStage(
    displayQuiet: Bool,
    dyingEmpty: Bool,
    growing: Bool,
    hasStage: Bool,
    lidClosed: Bool,
    systemAsleep: Bool,
    sessionInactive: Bool,
    pageUp: Bool,
    inInteraction: Bool
) -> Bool {
    displayQuiet && dyingEmpty && !growing && hasStage && !lidClosed && !systemAsleep
        && !sessionInactive && !pageUp && !inInteraction
}
func currentStagePixelScale(slotWidth: CGFloat = CanvasView.tileSize.width) -> Int {
    let real = NSScreen.screens.filter { !isChukkiStage($0.displayID) }.map {
        (width: $0.frame.width, backing: $0.backingScaleFactor)
    }
    return stagePixelScale(screens: real, slotWidth: slotWidth)
}
let stageScale: Int = currentStagePixelScale(slotWidth: canvasScreen()?.frame.width ?? 1728)
private let stageScaleLock = NSLock()
private var _currentStageScale: Int = stageScale
var currentStageScale: Int {
    get {
        stageScaleLock.lock()
        defer { stageScaleLock.unlock() }
        return _currentStageScale
    }
    set {
        stageScaleLock.lock()
        _currentStageScale = newValue
        stageScaleLock.unlock()
    }
}
/// A display with no hardware, w x h points, matched to the real displays' pixel density, one mode at stageHz.
/// It exists while the returned object is alive.
let stageName = "Chukki stage"  // the hidden display's name
func makeHiddenDisplay(_ w: Int, _ h: Int, _ i: Int) -> CGVirtualDisplay? {  // i: which one, a few numbers from 0
    guard w > 0, h > 0, i >= 0 else { return nil }
    let scale = currentStagePixelScale(slotWidth: CanvasView.tileSize.width)
    let desc = CGVirtualDisplayDescriptor()
    desc.queue = DispatchQueue.main
    desc.name = stageName
    desc.maxPixelsWide = UInt32(w * scale)
    desc.maxPixelsHigh = UInt32(h * scale)
    desc.sizeInMillimeters = CGSize(width: Double(w) * 0.31, height: Double(h) * 0.31)
    desc.vendorID = 0x7AB
    desc.productID = 0x7AB
    // one identity for each always: every new one is a ColorSync profile for good (frkcn/terminal-app)
    desc.serialNum = UInt32(i + 1)
    guard let d = CGVirtualDisplay(descriptor: desc) else { return nil }
    let ok = d.apply(stageMode(w, h, scale: scale))
    if ok {
        currentStageScale = scale
        DisplayGate.markStageCreated()
    }
    return ok ? d : nil
}
/// One mode, w x h points at stageHz. One only: given several, macOS started the stage at the biggest
/// (13840x6550 pixels for 3480x1145) and the shrink moved every Chrome window. It only ever gets smaller while the app
/// runs (narrowStage): a grow left the grown part with no pictures.
func stageMode(_ w: Int, _ h: Int, scale: Int = currentStageScale) -> CGVirtualDisplaySettings {
    let s = CGVirtualDisplaySettings()
    s.hiDPI = scale > 1 ? 1 : 0
    s.modes = [CGVirtualDisplayMode(width: UInt(w), height: UInt(h), refreshRate: CGFloat(stageHz))]
    return s
}
/// True when the Mac exposes a built-in clamshell lid property (laptops vs desktops).
func hasBuiltInLid() -> Bool {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return false }
    defer { IOObjectRelease(root) }
    return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0) != nil
}
/// The Mac's lid, as the power manager sees it. A Mac with no lid: false.
func lidClosed() -> Bool {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return false }
    defer { IOObjectRelease(root) }
    return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)?.takeRetainedValue()
        as? Bool ?? false
}
/// The lock screen is up. A var: the tests lock no screen.
var screenLocked: () -> Bool = {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
}
/// macOS says "the screens changed" 120 times a second while an XDR screen fades its brightness, 2 to 3 s at each way into
/// the canvas from a desktop at plain white. A look at the displays for each took the main thread and the window server
/// just then: 3 frames in 100 were late, 0.9 without a fade. So the first of a burst is looked at at once, then one every
/// 0.1 s, and one after the last.
struct NoticeBurst {
    private let interval: Double
    private var at = -99.0, due = false
    init(interval: Double = 0.13) {
        self.interval = interval
    }
    /// How long this notice's look waits; nil: one is on its way already.
    mutating func wait(_ now: Double) -> Double? {
        guard !due else { return nil }
        due = true
        return max(0, at + interval - now)
    }
    mutating func looked(_ now: Double) {
        at = now
        due = false
    }
}
/// Single owner of WindowServer quiet windows: keeps hardware display/lid/wake/teardown transitions at least
/// 2.6 s apart while allowing measured narrower launch windows (1.5 s after full-screen entry for stage creation,
/// 2.0 s after stage creation for 0->1 stream start) whenever no hardware display reconfiguration is in flight.
enum DisplayGate {
    static let quietSeconds: Double = 2.6
    static let fullScreenQuietSeconds: Double = 1.5
    static let stageCreateQuietSeconds: Double = 2.0
    private static let lock = NSLock()
    private static var _lastChange: Double = 0
    private static var _lastHardware: Double = -99
    private static var _prevHardware: Double = -99
    private static var _lastFullScreen: Double = -99
    private static var _lastStageCreated: Double = -99
    static var lastChange: Double {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _lastChange
        }
        set {
            lock.lock()
            _lastChange = newValue
            _lastHardware = newValue
            _prevHardware = newValue
            _lastFullScreen = newValue
            _lastStageCreated = newValue
            lock.unlock()
        }
    }
    /// The last change of a display or of full screen that was one: macOS sends the same notice at each step of a
    /// brightness fade (screenChanged), and with those counted the hidden display stayed as the lid closed.
    private static var _lastReal: Double = -99
    static var lastReal: Double {
        lock.lock()
        defer { lock.unlock() }
        return _lastReal
    }
    static func markChanged(at now: Double = CACurrentMediaTime(), real: Bool = true) {
        lock.lock()
        _lastChange = max(_lastChange, now)
        if real {
            _lastReal = max(_lastReal, now)
            if now > _lastHardware {
                _prevHardware = _lastHardware
                _lastHardware = now
            }
        }
        lock.unlock()
    }
    /// Marks a full-screen Space enter transition (1.5 s launch stage quiet window, still honoring 2.6 s hardware).
    /// When `replacing` matches the exact timestamp stamped by `CanvasWindow.toggleNow`, downgrades that toggle
    /// stamp out of `_lastHardware` without erasing any earlier or newer real hardware display transition.
    static func markFullScreenChanged(at now: Double = CACurrentMediaTime(), replacing toggleAt: Double? = nil) {
        lock.lock()
        _lastChange = max(_lastChange, now)
        _lastReal = max(_lastReal, now)
        if let toggleAt, _lastHardware == toggleAt {
            _lastHardware = _prevHardware
        }
        _lastFullScreen = max(_lastFullScreen, now)
        lock.unlock()
    }
    /// Marks initial virtual-stage creation (2.0 s quiet window for 0->1 SCStream start, still honoring 2.6 s
    /// hardware transitions and keeping full 2.6 s `remaining()` for display teardowns and full-screen exits).
    static func markStageCreated(at now: Double = CACurrentMediaTime()) {
        lock.lock()
        _lastChange = max(_lastChange, now)
        _lastReal = max(_lastReal, now)
        _lastStageCreated = max(_lastStageCreated, now)
        lock.unlock()
    }
    static func elapsed(at now: Double = CACurrentMediaTime()) -> Double { now - lastChange }
    static func remaining(at now: Double = CACurrentMediaTime()) -> Double { max(0, quietSeconds - elapsed(at: now)) }
    static func isQuiet(at now: Double = CACurrentMediaTime()) -> Bool { elapsed(at: now) > quietSeconds }
    /// True when no hardware display reconfiguration (2.6 s) or full-screen transition (1.5 s) is within its
    /// quiet window, ignoring our own brand-new virtual stage's `_lastStageCreated` stamp so initial corner
    /// placement right after `makeStage()` does not self-block for 2.6 s.
    static func isHardwareQuiet(at now: Double = CACurrentMediaTime()) -> Bool {
        lock.lock()
        let hw = _lastHardware
        let fs = _lastFullScreen
        lock.unlock()
        return now >= hw + quietSeconds && now >= fs + fullScreenQuietSeconds
    }
    /// Remaining wait before creating the launch virtual stage: 1.5 s past full-screen entry, 2.0 s past stage
    /// creation, and full 2.6 s past any real hardware display, lid, wake, or teardown change.
    static func remainingForStageLaunch(at now: Double = CACurrentMediaTime()) -> Double {
        remainingForStreamStart(at: now)
    }
    static func isQuietForStageLaunch(at now: Double = CACurrentMediaTime()) -> Bool {
        remainingForStageLaunch(at: now) <= 0
    }
    /// Remaining wait before a 0->1 `SCStream` start (or launch stage creation): 2.0 s past virtual-stage creation
    /// (past MenuBarAgent's virtual-display update source settle), 1.5 s past full-screen entry, and 2.6 s past
    /// real hardware display changes.
    static func remainingForStreamStart(at now: Double = CACurrentMediaTime()) -> Double {
        lock.lock()
        let hw = _lastHardware
        let fs = _lastFullScreen
        let sc = _lastStageCreated
        lock.unlock()
        return max(
            0, hw + quietSeconds - now, fs + fullScreenQuietSeconds - now, sc + stageCreateQuietSeconds - now)
    }
    /// Makes one display or full-screen change: now if it is quiet, else as soon as it is. Looked at again after
    /// each wait, because another change can come during it.
    static func whenQuiet(_ change: @escaping () -> Void) {
        if isQuiet() { return change() }
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining() + 0.05) { whenQuiet(change) }
    }
    /// Runs launch stage creation once full-screen entry (1.5 s) and any hardware change (2.6 s) are quiet.
    static func whenQuietForStageLaunch(_ change: @escaping () -> Void) {
        if isQuietForStageLaunch() { return change() }
        DispatchQueue.main.asyncAfter(deadline: .now() + remainingForStageLaunch() + 0.05) {
            whenQuietForStageLaunch(change)
        }
    }

    enum TransactionKind: Equatable {
        case stageCreate
        case stageMove
        case stageSwap
        case stageDrop
        case keepModes
        case fullScreen
        case adaptDisplay
    }

    /// App-level sleep/session predicate wired by `CanvasView` so `StageTransactionCoordinator` rejects display
    /// transactions during sleep, Fast User Switching, closed lid, or asleep main display.
    static var isAppAsleepOrInactive: () -> Bool = { false }

    static func isHardwareEnvironmentBlocked(
        kind: TransactionKind = .stageCreate,
        lidShut: Bool = lidClosed(),
        hasOutsideScreen: Bool = outsideScreen(),
        systemAsleepOrInactive: Bool = isAppAsleepOrInactive(),
        mainDisplayAsleep: Bool = CGDisplayIsAsleep(CGMainDisplayID()) != 0
    ) -> Bool {
        if systemAsleepOrInactive || mainDisplayAsleep { return true }
        switch kind {
        case .stageCreate, .stageMove, .stageSwap, .stageDrop:
            return lidShut
        case .fullScreen, .keepModes, .adaptDisplay:
            return lidShut && !hasOutsideScreen
        }
    }

    /// Serializes virtual-display, stage-layout, mode-restore, and full-screen transactions through the global
    /// FIFO `StageTransactionCoordinator` (at most one transaction per `2.6 s` `DisplayGate` window, atomic
    /// pre-invocation stamp, duplicate `coalesceKey` coalescing, and sleep/lid rejection).
    /// `onDrop` is always invoked if an entry is rejected, replaced by a duplicate key, cancelled, skipped by
    /// `shouldRun == false`, or purged when hardware becomes blocked.
    @discardableResult
    static func enqueue(
        kind: TransactionKind,
        coalesceKey: String? = nil,
        launchWindow: Bool = false,
        shouldRun: (() -> Bool)? = nil,
        onDrop: (() -> Void)? = nil,
        work: @escaping () -> Void
    ) -> Bool {
        StageTransactionCoordinator.shared.enqueue(
            kind: kind, coalesceKey: coalesceKey, launchWindow: launchWindow, shouldRun: shouldRun, onDrop: onDrop,
            work: work)
    }
}

/// Serial FIFO coordinator guaranteeing at most one virtual-display / full-screen / stage transaction executes per
/// `DisplayGate` quiet window (2.6 s hardware, or 1.5 s full-screen launch), stamping `DisplayGate` atomically
/// before invoking `work`, coalescing duplicate keys, and rejecting execution when the lid is closed or the
/// system/session/main display is asleep. Injectable clock/scheduler for deterministic off-screen self-checks.
final class StageTransactionCoordinator {
    static let shared = StageTransactionCoordinator()

    private struct Entry {
        let kind: DisplayGate.TransactionKind
        let coalesceKey: String?
        let launchWindow: Bool
        let shouldRun: (() -> Bool)?
        let onDrop: (() -> Void)?
        let work: () -> Void
    }

    private let now: () -> Double
    private let remainingFor: (Bool, Double) -> Double
    private let stamp: (DisplayGate.TransactionKind, Double) -> Void
    private let isBlockedFor: (DisplayGate.TransactionKind) -> Bool
    private let schedule: (Double, @escaping () -> Void) -> Void

    private var queue: [Entry] = []
    private var pumpScheduled = false
    private var running = false
    private var pumpGen: UInt64 = 0

    init(
        now: @escaping () -> Double = { CACurrentMediaTime() },
        remainingFor: @escaping (Bool, Double) -> Double = { launchWindow, t in
            launchWindow ? DisplayGate.remainingForStageLaunch(at: t) : DisplayGate.remaining(at: t)
        },
        stamp: @escaping (DisplayGate.TransactionKind, Double) -> Void = { kind, t in
            switch kind {
            case .stageCreate:
                DisplayGate.markStageCreated(at: t)
            case .stageMove, .stageSwap, .stageDrop, .keepModes, .fullScreen, .adaptDisplay:
                DisplayGate.markChanged(at: t, real: true)
            }
        },
        isBlocked: (() -> Bool)? = nil,
        isBlockedFor: ((DisplayGate.TransactionKind) -> Bool)? = nil,
        schedule: @escaping (Double, @escaping () -> Void) -> Void = { delay, block in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
        }
    ) {
        self.now = now
        self.remainingFor = remainingFor
        self.stamp = stamp
        if let isBlockedFor {
            self.isBlockedFor = isBlockedFor
        } else if let isBlocked {
            self.isBlockedFor = { _ in isBlocked() }
        } else {
            self.isBlockedFor = { DisplayGate.isHardwareEnvironmentBlocked(kind: $0) }
        }
        self.schedule = schedule
    }

    var pendingCount: Int { queue.count }

    func cancelAll() {
        let dropped = queue
        queue.removeAll(keepingCapacity: true)
        pumpGen &+= 1
        pumpScheduled = false
        for entry in dropped { entry.onDrop?() }
    }

    @discardableResult
    func enqueue(
        kind: DisplayGate.TransactionKind,
        coalesceKey: String? = nil,
        launchWindow: Bool = false,
        shouldRun: (() -> Bool)? = nil,
        onDrop: (() -> Void)? = nil,
        work: @escaping () -> Void
    ) -> Bool {
        guard !isBlockedFor(kind) else {
            onDrop?()
            return false
        }
        let entry = Entry(
            kind: kind, coalesceKey: coalesceKey, launchWindow: launchWindow, shouldRun: shouldRun, onDrop: onDrop,
            work: work)
        var replaced: Entry?
        if let key = coalesceKey, let idx = queue.firstIndex(where: { $0.coalesceKey == key }) {
            replaced = queue[idx]
            queue[idx] = entry
        } else {
            queue.append(entry)
        }
        replaced?.onDrop?()
        pump()
        return true
    }

    func pump() {
        guard !running else { return }
        while !queue.isEmpty {
            let head = queue[0]
            if isBlockedFor(head.kind) {
                queue.removeFirst()
                if queue.isEmpty {
                    pumpGen &+= 1
                    pumpScheduled = false
                }
                head.onDrop?()
                continue
            }
            if let shouldRun = head.shouldRun, !shouldRun() {
                queue.removeFirst()
                head.onDrop?()
                continue
            }
            let t = now()
            let wait = remainingFor(head.launchWindow, t)
            if wait > 0 {
                guard !pumpScheduled else { return }
                pumpScheduled = true
                pumpGen &+= 1
                let gen = pumpGen
                schedule(wait + 0.05) { [weak self] in
                    guard let self, self.pumpGen == gen else { return }
                    self.pumpScheduled = false
                    self.pump()
                }
                return
            }
            queue.removeFirst()
            running = true
            stamp(head.kind, t)
            head.work()
            running = false
        }
    }
}
/// The order in which hidden displays end: those already on their way, then the others, the main one last, so no
/// other hidden one becomes main in the middle of its end. Every one stays in the list: one that falls out of it
/// ends at once, beside the others.
func endOrder<D>(_ dying: [D], then stages: [D], isMain: (D) -> Bool) -> [D] {
    dying + stages.filter { !isMain($0) } + stages.filter(isMain)
}

/// The permissions came while the app runs: does the first hidden display wait? Behind a closed lid with no other
/// screen on, until it opens; with one on (the Mac is used closed), only until the displays were quiet for 2.6 s.
func lidHolds(closed: Bool, outside: Bool, quiet: Double) -> Bool {
    closed && (!outside || quiet < DisplayGate.quietSeconds)
}
/// A screen that is not the Mac's own is on. Excludes Chukki virtual displays (0x7AB) and mirrored slaves.
func outsideScreen() -> Bool {
    var n: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    CGGetActiveDisplayList(16, &ids, &n)
    return ids.prefix(Int(n)).contains {
        CGDisplayIsBuiltin($0) == 0
            && isPrimaryRealDisplay(id: $0, vendor: CGDisplayVendorNumber($0), mirrors: CGDisplayMirrorsDisplay($0))
    }
}
/// True when at least one non-virtual primary hardware display (not 0x7AB, not mirrored slave) is active.
func hasRealDisplay(not stages: [CGDirectDisplayID]) -> Bool {
    var n: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    CGGetActiveDisplayList(16, &ids, &n)
    return ids.prefix(Int(n)).contains {
        isPrimaryRealDisplay(
            id: $0, vendor: CGDisplayVendorNumber($0), mirrors: CGDisplayMirrorsDisplay($0), excluded: stages)
    }
}
/// The hidden display before this one may end: the windows' places are all on the new one, and no window is on its way
/// (coming), or it was waited for at 3 looks.
func mayRetire(places: [CGRect], on new: Area, coming: Bool, looks n: Int) -> Bool {
    !places.isEmpty && places.allSatisfy(new.contains) && (!coming || n >= 2)
}
/// Only allow dropping a stage that became the main display when the lid is open, at least one real
/// hardware display is already online, and the Mac is not in the 12 s wake window while panels re-attach.
func mayDropMainStage(lidClosed: Bool, hasReal: Bool, sinceWake: Double) -> Bool {
    !lidClosed && hasReal && sinceWake >= 12.0
}
/// A wide hidden display may take over from one that a page's full screen made narrow (setLive): only on a Mac that
/// nobody has touched for 10 s. Its two display changes hold every screen for a moment, and the first moment with the
/// pointer in no window is the swipe to another desktop, which would stand still for more than a second. Not under a
/// video that plays in sight either: its picture stops while the streams start again.
func maySwapStage(idle: Double, videoInSight: Bool) -> Bool { idle >= 10 && !videoInSight }
/// A display's origin and its size in pixels: what a stream of it depends on.
func stageShape(_ id: CGDirectDisplayID) -> CGRect {
    CGRect(
        origin: CGDisplayBounds(id).origin,
        size: CGSize(width: CGDisplayPixelsWide(id), height: CGDisplayPixelsHigh(id)))
}
/// Every active display with its shape.
func displayShapes() -> [CGDirectDisplayID: CGRect] {
    var n: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    CGGetActiveDisplayList(16, &ids, &n)
    return Dictionary(uniqueKeysWithValues: Set(ids.prefix(Int(n))).map { ($0, stageShape($0)) })
}
/// Snapshot of one display's topology and active mode so pure XDR brightness-fade notifications can be told apart
/// from real display plug/unplug, move, scale, or refresh-rate transitions.
struct DisplayTopologyEntry: Equatable {
    var x, y, width, height: Int
    var pixelWidth, pixelHeight, hz: Int
    var modeID: Int32
}
/// True iff two online display snapshots differ in attached display IDs, bounds, pixel sizes, refresh rates, or mode IDs.
func displayTopologyChanged(
    from previous: [CGDirectDisplayID: DisplayTopologyEntry],
    to current: [CGDirectDisplayID: DisplayTopologyEntry]
) -> Bool {
    previous != current
}
/// True when the topology change between `previous` and `current` is strictly adding or positioning our own
/// newly created virtual stage(s) (`stageIDs`), with zero real-display changes, display removals, or stage resizes.
func isOwnStageCreationTopologyChange(
    from previous: [CGDirectDisplayID: DisplayTopologyEntry],
    to current: [CGDirectDisplayID: DisplayTopologyEntry],
    stageIDs: [CGDirectDisplayID],
    isStage: (CGDirectDisplayID) -> Bool = isChukkiStage
) -> Bool {
    guard !stageIDs.isEmpty else { return false }
    guard previous.filter({ !isStage($0.key) }) == current.filter({ !isStage($0.key) }) else { return false }
    guard Set(previous.keys).isSubset(of: Set(current.keys)) else { return false }
    let stageSet = Set(stageIDs)
    var sawStageDelta = false
    for (id, entry) in current where previous[id] != entry {
        guard stageSet.contains(id), isStage(id) else { return false }
        if let prev = previous[id],
            prev.width != entry.width || prev.height != entry.height
                || prev.pixelWidth != entry.pixelWidth || prev.pixelHeight != entry.pixelHeight
                || prev.hz != entry.hz || prev.modeID != entry.modeID
        {
            return false
        }
        sawStageDelta = true
    }
    return sawStageDelta
}
/// True when `from -> to` display shapes changed only by adding or moving our own virtual stage(s)
/// (`stageIDs`) without changing any real hardware display, removing any display, or resizing a stage.
func isOwnStageCreateOrMoveShapes(
    from previous: [CGDirectDisplayID: CGRect],
    to current: [CGDirectDisplayID: CGRect],
    stageIDs: [CGDirectDisplayID],
    isStage: (CGDirectDisplayID) -> Bool = isChukkiStage
) -> Bool {
    guard !stageIDs.isEmpty else { return false }
    guard previous.filter({ !isStage($0.key) }) == current.filter({ !isStage($0.key) }) else { return false }
    guard Set(previous.keys).isSubset(of: Set(current.keys)) else { return false }
    let stageSet = Set(stageIDs)
    var sawDelta = false
    for (id, rect) in current where previous[id] != rect {
        guard stageSet.contains(id), isStage(id) else { return false }
        if let prev = previous[id], prev.size != rect.size { return false }
        sawDelta = true
    }
    return sawDelta
}
/// Every online display with its bounds, pixel dimensions, refresh rate, and active mode ID.
func displayTopology() -> [CGDirectDisplayID: DisplayTopologyEntry] {
    var n: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    CGGetOnlineDisplayList(16, &ids, &n)
    var out: [CGDirectDisplayID: DisplayTopologyEntry] = [:]
    for id in ids.prefix(Int(n)) {
        let b = CGDisplayBounds(id)
        let mode = CGDisplayCopyDisplayMode(id)
        out[id] = DisplayTopologyEntry(
            x: b.origin.x.isFinite ? Int(b.origin.x.rounded()) : 0,
            y: b.origin.y.isFinite ? Int(b.origin.y.rounded()) : 0,
            width: b.size.width.isFinite ? Int(b.size.width.rounded()) : 0,
            height: b.size.height.isFinite ? Int(b.size.height.rounded()) : 0,
            pixelWidth: mode?.pixelWidth ?? CGDisplayPixelsWide(id),
            pixelHeight: mode?.pixelHeight ?? CGDisplayPixelsHigh(id),
            hz: mode.map { Int($0.refreshRate.rounded()) } ?? 0,
            modeID: mode?.ioDisplayModeID ?? 0)
    }
    return out
}
/// Your displays: every active non-mirrored real display (no 0x7AB virtual stages, no mirrored slaves).
/// With none (lid closed) the main one, whatever it is.
func realDisplays(not stages: [CGDirectDisplayID]) -> [CGRect] {
    var n: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &n)
    guard n > 0 else { return [CGDisplayBounds(CGMainDisplayID())] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
    CGGetActiveDisplayList(n, &ids, &n)
    let real = ids.prefix(Int(n)).filter {
        isPrimaryRealDisplay(
            id: $0, vendor: CGDisplayVendorNumber($0), mirrors: CGDisplayMirrorsDisplay($0), excluded: stages)
    }
    return (real.isEmpty ? [CGMainDisplayID()] : real).map { CGDisplayBounds($0) }
}
/// What tells one mode of a screen from another: its number in that screen's list, with its points, its pixels and
/// its rate. Neither alone: 115 modes of a 4K screen had 103 different sizes and rates, and nobody says the number
/// stays for good.
struct ScreenMode: Equatable {
    var number: Int32
    var width, height, pixelWidth, pixelHeight, hz: Int
}
extension ScreenMode {
    init(_ m: CGDisplayMode) {
        self.init(
            number: m.ioDisplayModeID, width: m.width, height: m.height, pixelWidth: m.pixelWidth,
            pixelHeight: m.pixelHeight, hz: Int(m.refreshRate.rounded()))
    }
}
/// A screen as you have it: its mode, and its top-left point among your screens.
struct ScreenState: Equatable {
    var mode: ScreenMode
    var x, y: Int
}
/// Each of your screens (no hidden display) as it is now, by the display's number.
func realScreens() -> [CGDirectDisplayID: ScreenState] {
    Dictionary(
        uniqueKeysWithValues: displayShapes().compactMap { id, shape -> (CGDirectDisplayID, ScreenState)? in
            let at = shape.origin
            // not a hidden display, not a mirrored slave, and not a screen that went just now
            guard isPrimaryRealDisplay(id: id, vendor: CGDisplayVendorNumber(id), mirrors: CGDisplayMirrorsDisplay(id)),
                let m = CGDisplayCopyDisplayMode(id), at.x.isFinite,
                at.y.isFinite
            else { return nil }
            return (id, ScreenState(mode: ScreenMode(m), x: Int(at.x), y: Int(at.y)))
        })
}
/// macOS keeps one arrangement for each set of displays, with the mode of every screen in it. Your screens with a
/// hidden display among them are another set than your screens alone, and its copy is as old as the day that set
/// first came. So a 4K screen that you have set to its own 3840x2160 went to 3360x1890 Retina each time the hidden
/// display came (6720x3780 pixels drawn and scaled down, three times as many), and back when it went. Which of your
/// screens left the mode it had before the hidden display came, each with the mode it has now. Only with the same
/// screens on: one that came or went since is your change, not ours to undo. By the mode alone: a place that differs
/// by a point would be "set back" at every start.
func strayed(
    before: [CGDirectDisplayID: ScreenState], now: [CGDirectDisplayID: ScreenState]
) -> [CGDirectDisplayID: ScreenMode] {
    guard Set(before.keys) == Set(now.keys) else { return [:] }
    return now.filter { before[$0.key]?.mode != $0.value.mode }.mapValues(\.mode)
}
/// What to ask macOS for, to undo its switch: nothing if a screen came or went, or if no screen is still in the mode
/// macOS gave it (you chose another since). Else every screen at its place of before, since macOS moves screens to
/// fit the size it gave one of them, also those that kept their mode. The mode of before only for a screen that is
/// still in the switched one.
func screensBack(
    before: [CGDirectDisplayID: ScreenState], now: [CGDirectDisplayID: ScreenState],
    switched: [CGDirectDisplayID: ScreenMode]
) -> [(CGDirectDisplayID, ScreenState)] {
    guard Set(before.keys) == Set(now.keys), switched.contains(where: { now[$0.key]?.mode == $0.value }) else {
        return []
    }
    return before.keys.sorted().compactMap { i in
        guard let was = before[i], let mode = now[i]?.mode else { return nil }
        return (i, ScreenState(mode: mode == switched[i] ? was.mode : mode, x: was.x, y: was.y))
    }
}
/// Puts screens back as they were, mode and place (macOS had moved the 4K screen for the size it gave it, and at its
/// own size again it would lie over the next screen), and macOS keeps that for the set of displays that is on now:
/// the next time this set comes, nothing changes. So it is one display change for each set (a hidden display has one
/// of a few numbers, and each number is a set of its own), not two at every start. A mode you choose for a screen
/// while Chukki is open is saved by macOS for that set alone and is undone here the next time: choose it with Chukki
/// closed. Each mode is looked up again in the screen's list of today, the one with the Retina modes in it (a
/// screen's own mode can be missing from the short list): one that is not there any more is not asked for.
func setScreens(
    _ screens: [(CGDirectDisplayID, ScreenState)], stageOrigins: [(CGDirectDisplayID, CGPoint)] = []
) -> Bool {
    let all = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
    let found = screens.compactMap { id, want in
        (CGDisplayCopyAllDisplayModes(id, all) as? [CGDisplayMode])?.first { ScreenMode($0) == want.mode }
            .map { (id, $0, want) }
    }
    guard !screens.isEmpty, found.count == screens.count else { return false }
    var cfg: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return false }
    for (id, mode, want) in found {
        // a screen that is in that mode is only moved: nobody says that the same mode asked again costs nothing
        let there = CGDisplayCopyDisplayMode(id).map(ScreenMode.init) == want.mode
        guard there || CGConfigureDisplayWithDisplayMode(cfg, id, mode, nil) == .success,
            CGConfigureDisplayOrigin(cfg, id, Int32(clamping: want.x), Int32(clamping: want.y)) == .success
        else {
            CGCancelDisplayConfiguration(cfg)
            return false
        }
    }
    // Include stage origins in the same transaction so keepScreenModes never triggers a second placeDisplays 50 ms later.
    for (id, p) in stageOrigins where p.x.isFinite && p.y.isFinite {
        CGConfigureDisplayMirrorOfDisplay(cfg, id, kCGNullDirectDisplay)
        CGConfigureDisplayOrigin(cfg, id, Int32(clamping: Int(p.x.rounded())), Int32(clamping: Int(p.y.rounded())))
    }
    return CGCompleteDisplayConfiguration(cfg, .permanently) == .success
}
/// Puts displays at the given top-left points, for this app's lifetime only. keep: macOS keeps them for this set of
/// displays. Corner to corner, so the pointer
/// cannot wander from one to the next. Marks DisplayGate on success so concurrent display reconfigurations never overlap.
/// size: what a hidden display was made for. Without HiDPI macOS starts it in a mode of its own choice (1344x1512 for
/// 3920x4410, beside a 4K screen), and every window stopped at that height. Set here, in the one change that moves it.
@discardableResult func placeDisplays(
    _ at: [(CGDirectDisplayID, CGPoint)], size: CGSize? = nil, markAsStageCreate: Bool = false, keep: Bool = false
) -> Bool {
    guard !at.isEmpty else { return false }
    var cfg: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return false }
    for (id, p) in at {
        guard p.x.isFinite, p.y.isFinite else {
            CGCancelDisplayConfiguration(cfg)
            return false
        }
        CGConfigureDisplayMirrorOfDisplay(cfg, id, kCGNullDirectDisplay)
        if let size, CGDisplayBounds(id).size != size,
            let mode = (CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode])?.first(where: {
                $0.width == Int(size.width) && $0.height == Int(size.height)
            })
        {
            CGConfigureDisplayWithDisplayMode(cfg, id, mode, nil)
        }
        CGConfigureDisplayOrigin(cfg, id, Int32(clamping: Int(p.x.rounded())), Int32(clamping: Int(p.y.rounded())))
    }
    let ok = CGCompleteDisplayConfiguration(cfg, keep ? .permanently : .forAppOnly) == .success
    if ok {
        if markAsStageCreate {
            DisplayGate.markStageCreated()
        } else {
            DisplayGate.markChanged(real: true)
        }
    }
    return ok
}
