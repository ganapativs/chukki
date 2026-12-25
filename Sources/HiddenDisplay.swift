// Hidden display: the stage where the real Chrome windows live.
import AppKit

// MARK: hidden display (the stage where the real Chrome windows live)
/// The stage's refresh rate, fixed for the run: Chrome paints every window on the stage at this rate, and a switch
/// at run time does not work (a stage made at 60 then set to 120 gave 87 to 94 frames a second, one made at 120
/// gave 119 to 121). Windows out of view are under lids and do not paint. On a 60 Hz screen a 120 Hz stage made
/// Chrome paint twice the frames the screen shows (about 1.5x the paint cost, 8 ms more lag). So the stage runs at
/// the canvas screen's rate: 120 when it does 100 or more, else 60. First read in main.swift (main thread).
// 60 only with the built-in panel as the main display. With the lid closed a 120 Hz panel is not in the list, and a
// rate read then would hold for the whole run.
let stageHz =
    // A desktop Mac on a 60 Hz screen keeps 60. A lid opened later on a 120 Hz panel stays at 60 until the next
    // launch (a "stage:" row says so).
    CommandLine.arguments.contains("--stage60") || (canvasScreen()?.maximumFramesPerSecond ?? 120) < 100 ? 60 : 120

/// The screen the canvas lives on: your fastest real screen (a 120 Hz built-in beats a 60 Hz external), the
/// menu-bar screen on a tie. Never the stage. Taking the window size from the last-clicked screen once grew the
/// stage to 15368x6500 at 1x with an external 4K display added, and the canvas went full screen on it.
func canvasScreen() -> NSScreen? {
    let real = NSScreen.screens.filter { $0.localizedName != stageName }
    // max keeps the first of equals: screens[0] has the menu bar
    return real.max { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond } ?? NSScreen.screens.first
}
/// A display with no hardware, w x h points, Retina, one mode at stageHz. It exists while the returned object is alive.
let stageName = "Chukki stage"  // the hidden display's name
func makeHiddenDisplay(_ w: Int, _ h: Int, _ i: Int) -> CGVirtualDisplay? {  // i: which one, a few numbers from 0
    guard w > 0, h > 0, i >= 0 else { return nil }
    let desc = CGVirtualDisplayDescriptor()
    desc.queue = DispatchQueue.main
    desc.name = stageName
    desc.maxPixelsWide = UInt32(w * 2)
    desc.maxPixelsHigh = UInt32(h * 2)
    desc.sizeInMillimeters = CGSize(width: Double(w) * 0.31, height: Double(h) * 0.31)
    desc.vendorID = 0x7AB
    desc.productID = 0x7AB
    // one identity for each always: every new one is a ColorSync profile for good (frkcn/terminal-app)
    desc.serialNum = UInt32(i + 1)
    guard let d = CGVirtualDisplay(descriptor: desc) else { return nil }
    let ok = d.apply(stageMode(w, h))
    if ok { DisplayGate.markChanged() }
    return ok ? d : nil
}
/// One mode, w x h points, Retina, at stageHz. One only: given several, macOS started the stage at the biggest
/// (13840x6550 pixels for 3480x1145) and the shrink moved every Chrome window. It only ever gets smaller while the app
/// runs (narrowStage): a grow left the grown part with no pictures.
func stageMode(_ w: Int, _ h: Int) -> CGVirtualDisplaySettings {
    let s = CGVirtualDisplaySettings()
    s.hiDPI = 1
    s.modes = [CGVirtualDisplayMode(width: UInt(w), height: UInt(h), refreshRate: CGFloat(stageHz))]
    return s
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
    private var at = -99.0, due = false
    /// How long this notice's look waits; nil: one is on its way already.
    mutating func wait(_ now: Double) -> Double? {
        guard !due else { return nil }
        due = true
        return max(0, at + 0.1 - now)
    }
    mutating func looked(_ now: Double) {
        at = now
        due = false
    }
}
/// Single owner of the 2.6 s WindowServer quiet window: macOS display and full-screen transitions must stay at
/// least 2.6 s apart so WindowServer never deadlocks.
enum DisplayGate {
    static let quietSeconds: Double = 2.6
    private static let lock = NSLock()
    private static var _lastChange: Double = 0
    static var lastChange: Double {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _lastChange
        }
        set {
            lock.lock()
            _lastChange = newValue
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
        if real { _lastReal = max(_lastReal, now) }
        lock.unlock()
    }
    static func elapsed(at now: Double = CACurrentMediaTime()) -> Double { now - lastChange }
    static func remaining(at now: Double = CACurrentMediaTime()) -> Double { max(0, quietSeconds - elapsed(at: now)) }
    static func isQuiet(at now: Double = CACurrentMediaTime()) -> Bool { elapsed(at: now) > quietSeconds }
    /// Makes one display or full-screen change: now if it is quiet, else as soon as it is. Looked at again after
    /// each wait, because another change can come during it.
    static func whenQuiet(_ change: @escaping () -> Void) {
        if isQuiet() { return change() }
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining() + 0.05) { whenQuiet(change) }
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
/// A screen that is not the Mac's own is on. A hidden display is none (vendor 0x7AB): one can still be on its way out.
func outsideScreen() -> Bool {
    var n: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    CGGetActiveDisplayList(16, &ids, &n)
    return ids.prefix(Int(n)).contains { CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) != 0x7AB }
}
/// True when at least one non-virtual hardware display (vendor != 0x7AB) is currently active.
func hasRealDisplay(not stages: [CGDirectDisplayID]) -> Bool {
    var n: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    CGGetActiveDisplayList(16, &ids, &n)
    return ids.prefix(Int(n)).contains { !stages.contains($0) && CGDisplayVendorNumber($0) != 0x7AB }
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
/// Your displays: every active one but the hidden ones. With none (lid closed) the main one, whatever it is.
func realDisplays(not stages: [CGDirectDisplayID]) -> [CGRect] {
    var n: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &n)
    guard n > 0 else { return [CGDisplayBounds(CGMainDisplayID())] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
    CGGetActiveDisplayList(n, &ids, &n)
    let real = ids.prefix(Int(n)).filter { !stages.contains($0) && CGDisplayVendorNumber($0) != 0x7AB }
    return (real.isEmpty ? [CGMainDisplayID()] : real).map { CGDisplayBounds($0) }
}
/// Puts displays at the given top-left points, for this app's lifetime only. Corner to corner, so the pointer
/// cannot wander from one to the next.
@discardableResult func placeDisplays(_ at: [(CGDirectDisplayID, CGPoint)]) -> Bool {
    guard !at.isEmpty else { return false }
    var cfg: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return false }
    for (id, p) in at {
        guard p.x.isFinite, p.y.isFinite else {
            CGCancelDisplayConfiguration(cfg)
            return false
        }
        CGConfigureDisplayMirrorOfDisplay(cfg, id, kCGNullDirectDisplay)
        CGConfigureDisplayOrigin(cfg, id, Int32(clamping: Int(p.x.rounded())), Int32(clamping: Int(p.y.rounded())))
    }
    return CGCompleteDisplayConfiguration(cfg, .forAppOnly) == .success
}
