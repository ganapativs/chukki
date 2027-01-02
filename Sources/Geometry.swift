// Pure maths: camera, flights, level of detail, free spots, menu reach.
import AppKit
import os

/// Lock-protected cache of hot settings read on 120 Hz camera, scroll, drag, clock, and map paths.
/// Refreshed synchronously on UserDefaults/Settings/Accessibility notifications so hot paths never touch
/// UserDefaults or NSWorkspace IPC while still observing immediate updates (including test volatile domains).
final class HotSettings {
    static let shared = HotSettings()

    private struct Values {
        var calm: Bool
        var depth: Bool
        var showMap: Bool
        var mapOpen: Bool
        var clock: Bool
        var guides: Bool
        var snapGrid: Bool
        var ripple: Bool
        var clickFocus: Bool
        var toolbarPlace: String
        var focusBackdrop: String
        var themeLight: Bool
    }

    private let state: OSAllocatedUnfairLock<Values>
    private var observers: [NSObjectProtocol] = []
    private var wsObservers: [NSObjectProtocol] = []

    private init() {
        state = OSAllocatedUnfairLock(initialState: Self.read())
        let nc = NotificationCenter.default
        let handler: (Notification) -> Void = { [weak self] _ in self?.refresh() }
        for name in [UserDefaults.didChangeNotification, Settings.changed] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: nil, using: handler))
        }
        wsObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil, queue: nil, using: handler))
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        wsObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    private static func read() -> Values {
        let s = Settings.shared
        return Values(
            calm: !s.bool(.motion) || SystemPrefsCache.reduceMotion,
            depth: s.bool(.depth),
            showMap: s.bool(.showMap),
            mapOpen: s.bool(.mapOpen),
            clock: s.bool(.clock),
            guides: s.bool(.guides),
            snapGrid: s.bool(.snapGrid),
            ripple: s.bool(.ripple),
            clickFocus: s.bool(.clickFocus),
            toolbarPlace: s.string(.toolbarPlace),
            focusBackdrop: s.string(.focusBackdrop),
            themeLight: s.theme.light
        )
    }

    func refresh() {
        let next = Self.read()
        state.withLock { $0 = next }
    }

    private func readField<T>(_ get: (Values) -> T) -> T {
        state.withLock { get($0) }
    }

    var calm: Bool { readField(\.calm) }
    var depth: Bool { readField(\.depth) }
    var showMap: Bool { readField(\.showMap) }
    var mapOpen: Bool { readField(\.mapOpen) }
    var clock: Bool { readField(\.clock) }
    var guides: Bool { readField(\.guides) }
    var snapGrid: Bool { readField(\.snapGrid) }
    var ripple: Bool { readField(\.ripple) }
    var clickFocus: Bool { readField(\.clickFocus) }
    var toolbarPlace: String { readField(\.toolbarPlace) }
    var focusBackdrop: String { readField(\.focusBackdrop) }
    var themeLight: Bool { readField(\.themeLight) }
}

/// World point p is drawn at p * scale + offset in the view.
struct Camera: Equatable {
    var scale: CGFloat = 0.25
    var offset = CGPoint.zero
    func toWorld(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - offset.x) / scale, y: (p.y - offset.y) / scale) }
    func toView(_ r: CGRect) -> CGRect {
        CGRect(
            x: r.minX * scale + offset.x, y: r.minY * scale + offset.y, width: r.width * scale, height: r.height * scale
        )
    }
    static let minScale: CGFloat = 0.06
    // more while the window with the keyboard has a scale of yours under 100%: up to its own 100% (apply)
    static var maxScale: CGFloat = 1
    mutating func zoom(about p: CGPoint, by f: CGFloat) {
        zoom(about: p, to: min(Camera.maxScale, max(Camera.minScale, scale * f)))
    }
    /// No limit here: the rubber band (band) may take the zoom a little past 6% and 100% while your fingers are
    /// on the trackpad.
    mutating func zoom(about p: CGPoint, to s: CGFloat) {
        let w = toWorld(p)
        scale = s
        offset = CGPoint(x: p.x - w.x * scale, y: p.y - w.y * scale)
    }
    mutating func show(_ r: CGRect, in view: CGSize, maxScale: CGFloat = 1, margin: CGFloat = 0.9) {
        scale = min(maxScale, min(view.width / r.width, view.height / r.height) * margin)
        look(at: CGPoint(x: r.midX, y: r.midY), in: view)
    }
    /// The view a part u (0...1) of the way from this one to b: the zoom in equal ratios, the place by the
    /// zoom's share of its way, so the point under a pinch stands still in between.
    func mixed(_ b: Camera, _ u: CGFloat) -> Camera {
        let s = scale * pow(b.scale / scale, u)
        let k = abs(b.scale - scale) < 1e-6 * scale ? u : (s - scale) / (b.scale - scale)
        return Camera(
            scale: s,
            offset: CGPoint(x: offset.x + (b.offset.x - offset.x) * k, y: offset.y + (b.offset.y - offset.y) * k))
    }
    mutating func look(at c: CGPoint, in view: CGSize) {
        offset = CGPoint(x: (view.width / 2 - c.x * scale).rounded(), y: (view.height / 2 - c.y * scale).rounded())
    }
    /// Moves the view by under half a point, so the corner of world rect r falls on a whole point of the screen
    /// (else the picture is resampled).
    mutating func pin(_ r: CGRect) {
        offset = CGPoint(
            x: (r.minX * scale + offset.x).rounded() - r.minX * scale,
            y: (r.minY * scale + offset.y).rounded() - r.minY * scale)
    }
    /// The same view to the eye: the rest pass rounds a 100% view to whole points (updateLOD), so a landed view
    /// is not == the flight's goal there.
    func near(_ b: Camera) -> Bool {
        abs(log(scale / b.scale)) < 0.001 && abs(offset.x - b.offset.x) <= 1 && abs(offset.y - b.offset.y) <= 1
    }
}

/// A window's edge is the canvas's, not Chrome's: there you drag your scale of the window (Sizes.swift). Chrome's
/// own resize border lies in the same points, and a drag at the corner of a window near full screen resized the
/// real window. So the pointer is in the window only inside `inPage`.
let edgeBand: CGFloat = 4
/// Narrower edge band in Near-Full so brushing a page's side scrollbar or sidebar does not bounce out of the tile.
let nearFullEdgeBand: CGFloat = 2
let cornerBand: CGFloat = 12
let gripOut: CGFloat = 8
/// Your scale of a window. Over 100% too: every window starts at 100%, and with that as the limit a drag outward
/// did nothing.
let scales: ClosedRange<CGFloat> = 0.1...2
/// k: how large the window is shown. Over 100% the bands grow with it, or the pointer stood on Chrome's own border.
func atCorner(_ p: CGPoint, of f: CGRect, _ k: CGFloat = 1) -> Bool {
    let c = cornerBand * max(1, k)
    return min(p.x - f.minX, f.maxX - p.x) < c && min(p.y - f.minY, f.maxY - p.y) < c
}
func inPage(_ p: CGPoint, of f: CGRect, _ k: CGFloat = 1, band: CGFloat = edgeBand) -> Bool {
    let e = band * max(1, k)
    return f.insetBy(dx: e, dy: e).contains(p) && !atCorner(p, of: f, k)
}
/// p at the next whole point away from f's middle. macOS cuts a jump's target to whole points: out at 1626.6 past
/// an edge at 1626.4 landed on 1626, inside, and the pointer went in again 8 ms later (right and bottom edge, 2 of
/// 5 runs).
func outward(_ p: CGPoint, of f: CGRect) -> CGPoint {
    CGPoint(x: p.x.rounded(p.x > f.midX ? .up : .down), y: p.y.rounded(p.y > f.midY ? .up : .down))
}
/// The part of f's edge at p (view points, y up), up to `gripOut` points outside it: -1, 0 or 1 on each axis. Not
/// the top edge: the title is there.
func grip(_ p: CGPoint, of f: CGRect, _ k: CGFloat = 1) -> (dx: CGFloat, dy: CGFloat)? {
    guard f.insetBy(dx: -gripOut, dy: -gripOut).contains(p), !inPage(p, of: f, k) else { return nil }
    let dx: CGFloat = p.x < f.midX ? -1 : 1
    let dy: CGFloat = p.y < f.midY ? -1 : 1
    if atCorner(p, of: f, k) { return (dx, dy) }
    if min(p.x - f.minX, f.maxX - p.x) < edgeBand * max(1, k) { return (dx, 0) }
    return dy < 0 ? (0, -1) : nil
}
/// Focus: the window lies edge to edge and the pointer reaches your screen's edges, but never Chrome's resize
/// border: the last 16 points of your screen are the 12 points inside that border. Outside `[edgeBand, w - edgeBand]`
/// the mapping stays 1:1 linear so overflowing menus never stretch by 4/3. d: from the window's edge, w: its length.
/// `edgeIn` is the way back.
func edgeOut(_ d: CGFloat, _ w: CGFloat) -> CGFloat {
    if d < edgeBand { return d - edgeBand }
    if d > w - edgeBand { return w + (d - (w - edgeBand)) }
    return d < 16 ? (d - edgeBand) * 4 / 3 : d > w - 16 ? w - (w - d - edgeBand) * 4 / 3 : d
}
func edgeIn(_ s: CGFloat, _ w: CGFloat) -> CGFloat {
    s < 16 ? edgeBand + s * 3 / 4 : s > w - 16 ? w - edgeBand - (w - s) * 3 / 4 : s
}
/// Frame f of display a, on display b: as far from the same edges in parts of the free space, no larger than b. A
/// shelf along the bottom stays one.
func homeFrame(_ f: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
    let w = min(f.width, b.width)
    let h = min(f.height, b.height)
    let part = { (at: CGFloat, free: CGFloat) -> CGFloat in free > 1 ? min(max(at / free, 0), 1) : 0.5 }
    return CGRect(
        x: (b.minX + part(f.minX - a.minX, a.width - f.width) * (b.width - w)).rounded(),
        y: (b.minY + part(f.minY - a.minY, a.height - f.height) * (b.height - h)).rounded(), width: w, height: h)
}

/// The toolbar or the map (bar, view points) is hidden while the pointer is in a tile whose view rect covers part
/// of it; with the pointer in no tile (tile nil) it shows. The old 80-point reveal made the page under both bars
/// (about 5.5%, the bottom corners) impossible to click.
func barHidden(_ tile: CGRect?, bar: CGRect) -> Bool { tile?.intersects(bar) ?? false }

/// The front thing at view point p: a window of this app, a bar that shows, a tile (index, back to front) or
/// nothing. One rule for every "what is under the pointer" question. A bar lies over the tile under it, so its
/// buttons must win there.
enum Under: Equatable {
    case own, bar
    case tile(Int)
    case empty
}
func under(_ p: CGPoint, bars: [CGRect], own: [CGRect], tilesBackToFront: [CGRect]) -> Under {
    if own.contains(where: { $0.contains(p) }) { return .own }
    if bars.contains(where: { $0.contains(p) }) { return .bar }
    return frontmost(p, tilesBackToFront).map(Under.tile) ?? .empty
}
/// Whose the pointer is, as one value: in a window, or on the canvas with a window that is still yours (and maybe a
/// spot to go back to by itself), or free. One value, so "in one window and still away from another" or "a spot to
/// go back to with no window" cannot be written. W: the window (a Tile; an Int in selfCheck).
enum Hold<W: Equatable>: Equatable {
    case free
    case inside(W)
    case away(W, Spot?)
    var inside: W? {
        if case .inside(let w) = self { return w }
        return nil
    }
    var away: W? {
        if case .away(let w, _) = self { return w }
        return nil
    }
    var spot: Spot? {
        if case .away(_, let s) = self { return s }
        return nil
    }
}
/// Where the pointer was in the window (0...1), where it was put on your screen, and when: back in there within 20
/// s if no hand moved it (resumeTile).
struct Spot: Equatable { var u, v: CGFloat, at: CGPoint, since: Double }
enum HoldEvent<W> {
    case enter(W)  // a click on the tile, a move or a scroll over the window that is yours, the hot key, the resume
    // not by your ask: its edge, a finger touch, a system key, a Space change, Settings over it. The window
    // stays yours
    case out
    // another app in front or the system's screenshot: yours, with the spot to go back to; or it got the
    // keyboard with the pointer on the canvas (focusOn): yours, no spot
    case paused(W, Spot?)
    case spotDone  // the spot was used, or its 20 s are over
    case end  // by your ask (a key, the overview, a jump), or the window is gone: nothing is yours
    case clickOutside  // a click on the canvas outside the window
    case gone(W)  // that window closed while the pointer was on the canvas
}
/// Every change of the hold, with no effect of its own: the callers warp, log and focus (CanvasView+Pointer.swift).
/// From away, only enter, end, clickOutside and gone lead elsewhere, so a window keeps focus until you click
/// outside it.
func holdStep<W: Equatable>(_ s: Hold<W>, _ e: HoldEvent<W>) -> Hold<W> {
    switch (s, e) {
    case (_, .enter(let w)): return .inside(w)
    case (.inside(let w), .out): return .away(w, nil)
    case (_, .paused(let w, let p)): return .away(w, p)
    case (.away(let w, _), .spotDone): return .away(w, nil)
    case (_, .end), (.away, .clickOutside): return .free
    case (.away(let w, _), .gone(let g)) where w == g: return .free
    // free: out, spotDone, clickOutside, gone; inside: spotDone, clickOutside, gone (leaveTile ends it, with
    // its row); away: out, gone of another window
    case (.free, _), (.inside, _), (.away, _): return s
    }
}
/// The words an "out:" row may give (endInside). A new way out of a window needs a new word here; the gate fails a
/// run on any other word. Function names come from #function, without their labels (exitWord). The front may go to
/// a tile's app: yours has it, or the app that had it when you asked still does.
func frontAllowed(own: Bool, now: pid_t?, then: pid_t?) -> Bool { own || then != nil && now == then }
let exitWhys: Set<String> = [
    "overview", "no stage", "off the stage", "own window", "bar", "drag", "top", "screenshot", "edge", "system key",
    "pinch",
    "fingers", "space", "other app", "closed", "minimized",
    "hotKey", "smartMagnify", "reached", "openModal", "goHistory", "run", "request", "jumpItem", "fanItem",
    "unstackItem", "takeOut", "swapSplitPair", "renameFocus",
    "layoutItem", "renameItem", "makeMap", "accessibilityChildren", "startLoader", "fanOut", "testZoom", "openApp",
    "letGo", "go", "goVideo", "fitItem", "moveOut", "shareLink", "other window", "header", "handoff",
]
/// #function's caller name without its labels: "hotKey(_:)" is "hotKey".
func exitWord(_ f: String) -> String { String(f.prefix { $0 != "(" }) }
/// The front one of the rects that hold p; the list goes from back to front. The first in dictionary
/// order could lie under another tile.
func frontmost(_ p: CGPoint, _ backToFront: [CGRect]) -> Int? { backToFront.lastIndex { $0.contains(p) } }

typealias Steering = (from: Camera, to: Camera, t0: Double, dur: Double)
enum Motion {
    case rest
    case steered(Steering)
    case flying(Fly)
}

/// Mutually exclusive pointer-press state on the canvas (replaces 7 overlapping booleans/optionals).
/// Impossible combinations (e.g. pressing a bar while dragging a tile or pressing an opener) cannot be represented.
enum PressMode<W> {
    case idle
    case bar
    case map
    case opener(W)
    case mark(W)
    case tile(W, header: Bool)
    case aborted

    var isBar: Bool {
        if case .bar = self { return true }
        return false
    }
    var isMap: Bool {
        if case .map = self { return true }
        return false
    }
    var isMapOrBar: Bool {
        switch self {
        case .bar, .map: return true
        default: return false
        }
    }
    var isAborted: Bool {
        if case .aborted = self { return true }
        return false
    }
    var opener: W? {
        if case .opener(let w) = self { return w }
        return nil
    }
    var mark: W? {
        if case .mark(let w) = self { return w }
        return nil
    }
    var tile: W? {
        if case .tile(let w, _) = self { return w }
        return nil
    }
    var onHeader: Bool {
        if case .tile(_, let h) = self { return h }
        return false
    }
}
/// A camera move you did not make by hand (fit all, fly to a tile, a coast, a zoom that springs back).
/// Tokens.Flight is its recipe. Three parts each on a damped spring (damping z) x(t) = x1 + (d0 cos(s t) + (v0 + f
/// d0) / s sin(s t)) e^(-f t), d0 = x0 - x1, f = z w, s = w sqrt(1 - z^2): from rest it passes the goal by 0.007%
/// of the way. A new flight starts with the speed the view has now (v0, from `around`), so a jump during a jump
/// does not stop.
// The parts: the screen place of one world point and ln zoom. The point is the one that ends at `about`; on the way
// out it is the one in the middle now, so a window goes to its place on the straight line it came in on (following
// the view's end, a small window 7.6 times its size went 465 points the wrong way first). A long flight (over 1.2
// view widths, zoom under 2x) moves the middle world point instead and its zoom dips on sin(pi p) (the arc), so
// both ends stay in view. p = progress; its speed is 0 at the start, so the arc adds nothing to a taken-over speed.
struct Fly {
    // fresh: from rest, not on the screen yet. Its clock starts with its first frame (tick)
    var t0: Double, fresh = false
    let to: Camera, w: CGFloat, fade: CGFloat, sway: CGFloat, mid: CGPoint, focal: CGPoint, arc: CGFloat, long: Bool
    // Scalar 3-tuples instead of [CGFloat] arrays: zero heap allocations per 120 Hz flight frame.
    let x1: (CGFloat, CGFloat, CGFloat), d0: (CGFloat, CGFloat, CGFloat), k: (CGFloat, CGFloat, CGFloat), coasting: Bool
    // 95% of the way: the landing's pictures were asked for, and the streams may change now (tick,
    // streamMayChange)
    var near = false
    /// response: a fixed response in s (else by distance). coast: a pure decay at this rate, v0 = -coast d0 (a
    /// flick that slows down, never turns back).
    init(
        from: Camera, around: (Camera, Camera)? = nil, to: Camera, view: CGSize, at t0: Double, about: CGPoint? = nil,
        response: CGFloat? = nil, coast: CGFloat? = nil
    ) {
        let F = Tokens.Flight.self
        let W = view.width
        let m = CGPoint(x: view.width / 2, y: view.height / 2)
        let h = 0.001  // around: the views 1 ms before and after (glide)
        let a = from.toWorld(m)
        let b = to.toWorld(m)
        let zoom = abs(log2(to.scale / from.scale))
        let D = hypot(b.x - a.x, b.y - a.y) * max(from.scale, to.scale)
        let long = D > F.arcFrom * W
        let arc = response == nil && coast == nil && long && zoom < 1 ? log(max(F.arcDepth, F.arcFrom * W / D)) : 0
        let mid = arc == 0 ? about ?? m : m
        let focal = (about == nil && to.scale < from.scale ? from : to).toWorld(mid)
        let r =
            response
            ?? min(
                max(F.response + F.perDoubling * log2(max(D, 0.6 * W * zoom) / (F.arcFrom * W)), F.response),
                F.responseMax)
        let w = coast ?? 2 * .pi / r
        let comps = { (c: Camera) -> (CGFloat, CGFloat, CGFloat) in
            let p =
                arc != 0
                ? c.toWorld(mid) : CGPoint(x: focal.x * c.scale + c.offset.x, y: focal.y * c.scale + c.offset.y)
            return (p.x, p.y, log(c.scale))
        }
        let x0 = comps(from)
        let x1 = comps(to)
        let d0 = (x0.0 - x1.0, x0.1 - x1.1, x0.2 - x1.2)
        let v: (CGFloat, CGFloat, CGFloat)
        if coast != nil {
            v = (-w * d0.0, -w * d0.1, -w * d0.2)
        } else if let a = around {
            let c1 = comps(a.1)
            let c0 = comps(a.0)
            let inv = 1 / CGFloat(2 * h)
            v = ((c1.0 - c0.0) * inv, (c1.1 - c0.1) * inv, (c1.2 - c0.2) * inv)
        } else {
            v = (0, 0, 0)
        }
        self.t0 = t0
        self.to = to
        self.w = w
        self.mid = mid
        self.focal = focal
        self.arc = arc
        self.long = long
        let fade = coast ?? w * F.damping
        let sway = coast != nil ? 0 : w * sqrt(1 - F.damping * F.damping)
        self.fade = fade
        self.sway = sway
        self.x1 = x1
        self.d0 = d0
        self.k =
            sway == 0
            ? (0, 0, 0) : ((v.0 + fade * d0.0) / sway, (v.1 + fade * d0.1) / sway, (v.2 + fade * d0.2) / sway)
        coasting = coast != nil
    }
    /// The camera at time `now`. nil = arrived: every part within 0.5 point (0.0005 of ln zoom), and its speed
    /// cannot take it out of that again (a damped spring never gains energy).
    func camera(at now: Double) -> Camera? {
        let t = CGFloat(max(0, now - t0))
        let e = exp(-fade * t)
        let c0 = cos(sway * t)
        let s0 = sin(sway * t)
        let posTol: CGFloat = arc != 0 ? 0.5 / to.scale : 0.5
        let o0 = (d0.0 * c0 + k.0 * s0) * e
        let o1 = (d0.1 * c0 + k.1 * s0) * e
        let o2 = (d0.2 * c0 + k.2 * s0) * e
        let swE = sway * e
        let v0 = (k.0 * c0 - d0.0 * s0) * swE - fade * o0
        let v1 = (k.1 * c0 - d0.1 * s0) * swE - fade * o1
        let v2 = (k.2 * c0 - d0.2 * s0) * swE - fade * o2
        let invW = 1 / w
        if hypot(o0, v0 * invW) < posTol && hypot(o1, v1 * invW) < posTol && hypot(o2, v2 * invW) < 0.0005 {
            return nil
        }
        let p0 = x1.0 + o0
        let p1 = x1.1 + o1
        let p2 = x1.2 + o2
        var c = to
        if arc != 0 {
            c.scale = exp(p2 + arc * sin(.pi * progress(at: now)))
            c.offset = CGPoint(x: mid.x - p0 * c.scale, y: mid.y - p1 * c.scale)
        } else {
            c.scale = exp(p2)
            c.offset = CGPoint(x: p0 - focal.x * c.scale, y: p1 - focal.y * c.scale)
        }
        return c
    }
    /// How far along a flight from rest is at `now`, 0...1 (the depth dim lifts at 0.95).
    func progress(at now: Double) -> CGFloat {
        let t = CGFloat(max(0, now - t0))
        return 1 - (cos(sway * t) + (sway == 0 ? 0 : fade / sway * sin(sway * t))) * exp(-fade * t)
    }
}

/// The rubber band past a zoom limit, on ln zoom: inside [lo, hi] the zoom follows your hand; past a limit it gives
/// at 0.55 of your hand's speed and less, and never more than `band` (ln 1.25) past it. Monotonic, so a hand that
/// turns back comes back at once.
func band(_ x: CGFloat) -> CGFloat {
    let lo = log(Camera.minScale)
    let hi = log(Camera.maxScale)
    let d = Tokens.Flight.band
    let k = Tokens.Flight.bandGive
    let soft = { (o: CGFloat) in o * d * k / (d + k * o) }
    return x > hi ? hi + soft(x - hi) : x < lo ? lo - soft(lo - x) : x
}
/// The hand position that band() shows at y: a gesture that starts while the view is past a limit goes on from
/// there, with no jump.
func unband(_ y: CGFloat) -> CGFloat {
    let lo = log(Camera.minScale)
    let hi = log(Camera.maxScale)
    let d = Tokens.Flight.band
    let k = Tokens.Flight.bandGive
    let hard = { (o: CGFloat) in o * d / (k * max(d - o, 1e-6)) }
    if y >= hi + d { return hi }
    if y <= lo - d { return lo }
    return y > hi ? hi + hard(min(y - hi, d * 0.999)) : y < lo ? lo - hard(min(lo - y, d * 0.999)) : y
}
/// See CanvasView+LOD.swift:5. A stream's size or rate changes only while the view rests (or in the last 5% of a
/// flight, where it barely moves); a tile with no stream yet gets its first one at once. Changing during a flight
/// gave 69 slow commits in 12 flights in, 1 in 12 out.
func streamMayChange(_ wanted: LOD, _ lod: LOD, moving: Bool) -> Bool { wanted != lod && (!moving || lod.res == 0) }
let easeOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)  // fast first, soft end
// 1 - (1 - u)^3: the depth dim, whose value now is worked out in code (depthNow)
let cubicOut = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.68, 1)
// Settings > Appearance > Animations is off, or the Mac's own Reduce motion is on: nothing flies, grows or fades
// (Tokens.time)
var calm: Bool { HotSettings.shared.calm }

/// Level of detail: how much of the full 2x picture a tile captures, and how often.
/// This keeps capture cost tied to screen size, not to the number of tiles.
struct LOD: Equatable {
    var res: CGFloat  // fraction of the full 2x resolution
    var fps: Int
    static let steps: [CGFloat] = [0.125, 0.1875, 0.25, 0.375, 0.5, 0.75, 1]
    /// visible = fraction of the tile that is inside the view, 0...1. The rate of a fast window your pointer is
    /// not in (the one with the keyboard, a moving page): every stage frame at about 100%, 60 from 40%, 30
    /// below. Each picture is a copy in the window server, which also draws your pointer. For a page that
    /// repaints all of itself, the window server sat at 59 to 75% at any zoom with 120 a second, against 42 to
    /// 45% for Chrome alone.
    static func rate(zoom: CGFloat) -> Int { zoom >= 0.9 ? stageHz : zoom >= 0.4 ? min(60, stageHz) : min(30, stageHz) }
    static func pick(zoom: CGFloat, visible: CGFloat, near: Bool = false) -> LOD {
        let res = steps.first { $0 >= zoom } ?? 1  // smallest step that is still sharp at this zoom
        // Off screen: 1 picture a second. Small when far away; at the view's sharpness when it is one
        // screen away or less, so a pan shows it sharp with no change of its stream.
        guard visible > 0 else { return LOD(res: near ? res : 0.125, fps: 1) }
        // Only the tile you work in is fast (120, set in updateLOD). The others are for a look, not for
        // work: every picture of every tile is work for the system's window server. Measured on battery: 4
        // tiles at 57 pictures a second each put the window server at 96% of one core and cost 10% of the
        // battery in under 10 minutes.
        return LOD(res: res, fps: visible < 0.25 ? 5 : zoom >= 0.5 ? 20 : zoom >= 0.2 ? 10 : 5)
    }
}

/// The middle nearest to c where a window of this size, its title with it, lies `gap` clear of the others' real outlines.
/// The one below takes all windows for equally large.
func freeSpot(near c: CGPoint, clearOf others: [CGRect], size: CGSize, gap: CGFloat = 40) -> CGPoint {
    let head = CanvasView.header
    let blocked = others.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height + head) }
    func free(_ p: CGPoint) -> Bool {
        let r = CGRect(
            x: p.x - size.width / 2 - gap, y: p.y - size.height / 2 - gap, width: size.width + 2 * gap,
            height: size.height + head + 2 * gap
        ).insetBy(dx: 0.5, dy: 0.5)
        return !blocked.contains { $0.intersects(r) }
    }
    if free(c) { return c }
    // Beside, over or under one of them. The 12 nearest lines each way: this runs while you drag.
    var xs: [CGFloat] = [c.x]
    var ys: [CGFloat] = [c.y]
    for o in blocked {
        xs += [o.minX - gap - size.width / 2, o.maxX + gap + size.width / 2]
        ys += [o.minY - gap - head - size.height / 2, o.maxY + gap + size.height / 2]
    }
    xs.sort { abs($0 - c.x) < abs($1 - c.x) }
    ys.sort { abs($0 - c.y) < abs($1 - c.y) }
    var best: CGPoint?
    var least = CGFloat.infinity
    for x in xs.prefix(12) {
        for y in ys.prefix(12) {
            let p = CGPoint(x: x, y: y)
            let d = hypot(x - c.x, y - c.y)
            if d < least, free(p) { (best, least) = (p, d) }
        }
    }
    return best ?? freeSpot(near: c, among: others.map { CGPoint(x: $0.midX, y: $0.midY) }, size: size)
}

/// The spot nearest to `c` where a new tile of `size` overlaps none of `centres`, 40 points of air between. When
/// taken, it goes right, left, above or below a tile, in line with it and at arrange()'s pitch: the free one
/// nearest to `c`. Spatial-hashed in O(N) instead of O(N^2) so placing windows among 500+ tiles stays sub-millisecond.
func freeSpot(near c: CGPoint, among centres: [CGPoint], size: CGSize) -> CGPoint {
    guard !centres.isEmpty else { return c }
    let limX = max(size.width + 40, 1)
    let limY = max(size.height + 40, 1)
    if centres.count <= 16 {
        let free = { (p: CGPoint) in
            !centres.contains { abs($0.x - p.x) < limX && abs($0.y - p.y) < limY }
        }
        if free(c) { return c }
        let px = size.width + 120
        let py = size.height + CanvasView.header + 120
        var best = c
        var bestD = CGFloat.infinity
        for o in centres {
            for cand in [
                CGPoint(x: o.x + px, y: o.y), CGPoint(x: o.x - px, y: o.y),
                CGPoint(x: o.x, y: o.y - py), CGPoint(x: o.x, y: o.y + py),
            ] where free(cand) {
                let d = hypot(cand.x - c.x, cand.y - c.y)
                if d < bestD {
                    bestD = d
                    best = cand
                }
            }
        }
        return bestD.isFinite ? best : c
    }
    struct Cell: Hashable { let x: Int, y: Int }
    func key(_ p: CGPoint) -> Cell { Cell(x: Int(floor(p.x / limX)), y: Int(floor(p.y / limY))) }
    var grid: [Cell: [CGPoint]] = Dictionary(minimumCapacity: centres.count)
    for o in centres { grid[key(o), default: []].append(o) }
    func isFree(_ p: CGPoint) -> Bool {
        let k = key(p)
        for dx in -1...1 {
            for dy in -1...1 {
                if let list = grid[Cell(x: k.x + dx, y: k.y + dy)] {
                    for o in list where abs(o.x - p.x) < limX && abs(o.y - p.y) < limY { return false }
                }
            }
        }
        return true
    }
    if isFree(c) { return c }
    let px = size.width + 120
    let py = size.height + CanvasView.header + 120
    var best = c
    var bestD2 = CGFloat.infinity
    for o in centres {
        let cands = (
            CGPoint(x: o.x + px, y: o.y), CGPoint(x: o.x - px, y: o.y),
            CGPoint(x: o.x, y: o.y - py), CGPoint(x: o.x, y: o.y + py)
        )
        for cand in [cands.0, cands.1, cands.2, cands.3] {
            let dx = cand.x - c.x
            let dy = cand.y - c.y
            let d2 = dx * dx + dy * dy
            if d2 < bestD2, isFree(cand) {
                bestD2 = d2
                best = cand
            }
        }
    }
    return bestD2.isFinite ? best : c
}

/// A window closes: does the view now look at empty canvas? It took half the view or more, and no other window has
/// a quarter of it. All in view points.
func leavesBlank(_ gone: CGRect, others: [CGRect], view: CGRect) -> Bool {
    func share(_ r: CGRect) -> CGFloat {
        let s = r.intersection(view)
        return s.isNull ? 0 : s.width * s.height / (view.width * view.height)
    }
    return share(gone) >= 0.5 && !others.contains { share($0) >= 0.25 }
}

/// True when none of the live tiles appear inside `view` (used to auto-fit instead of stranding the user on an empty canvas).
func hasVisibleTile(frames: [CGRect], view: CGRect) -> Bool {
    frames.contains { !$0.intersection(view).isNull }
}
/// The part of the stage a tile's picture shows while Chrome's menus reach past its window: the place r grown to
/// take them in, 8 points more, inside the stage. Before, the picture slid to show a submenu and the layout kept
/// shifting. Now the window never moves: the picture grows and the stream shows only Chrome's windows, so the grown
/// part is clear around the menus (Tile.setLOD). nil: nothing reaches over 24 points past an edge (link bubble 1,
/// tooltip 20).
func menuReach(place r: CGRect, popups: [CGRect], stage: CGRect, ahead: [CGRect] = []) -> CGRect? {
    // Run 30: full screen's strips across the whole stage (6920 pt wide) are no menus; they slid the picture
    // 840 pt. A sheet or a file picker can be wider than a small window (390 pt wide), so the cut is 90% of the
    // stage, not the window.
    let popups =
        // A new window cascaded over this one is no menu.
        popups.filter { $0.width < stage.width * 0.9 && !($0.width > r.width * 0.8 && $0.height > r.height * 0.8) }
        // While a menu is open the picture already covers where its submenus open (117 to 131 ms, mostly
        // the stream's resize). ponytail: 400 pt each side and 300 pt down guess Chrome's widest submenu.
        // After the filter, so the cascade rule cannot drop it on a small window.
        + ahead.map { CGRect(x: $0.minX - 400, y: $0.minY, width: $0.width + 800, height: $0.height + 300) }
    var u = r
    var grew = true
    while grew {
        grew = false
        for b in popups where !u.contains(b) && b.intersects(u.insetBy(dx: -8, dy: -8)) {
            u = u.union(b)
            grew = true
        }
    }  // a submenu hangs on a menu that hangs on the window: to a fixed point, whatever the order of the list
    // in the display's corner only a menu's empty shadow margin goes past the window: no new stream for that
    u = u.intersection(stage)
    guard u.minX < r.minX - 24 || u.maxX > r.maxX + 24 || u.minY < r.minY - 24 || u.maxY > r.maxY + 24 else {
        return nil
    }
    let g = u.insetBy(dx: -8, dy: -8).intersection(stage).integral
    return g.isNull || g.isEmpty ? nil : g
}
/// Where the spill layer goes in the world: the grown picture g of the window at stage place r, drawn at the tile's
/// frame f. The stage's y goes down, the world's up.
func spillFrame(tile f: CGRect, place r: CGRect, grown g: CGRect) -> CGRect {
    let k = f.width / r.width  // tile points per stage point: the tile's zoom
    return CGRect(
        x: f.minX + (g.minX - r.minX) * k, y: f.maxY - (g.maxY - r.minY) * k, width: g.width * k, height: g.height * k)
}
/// Chrome's small windows hold the pointer in the tile while one is under it, while a menu (layer
/// 101) of the window at r is open, or while an active system Input Method / Emoji overlay intersects r.
func holdsPointer(
    _ l: [(frame: CGRect, layer: Int)], _ p: CGPoint, place r: CGRect, overlayFrames: [CGRect] = []
) -> Bool {
    l.contains { $0.frame.contains(p) || ($0.layer == 101 && $0.frame.intersects(r)) }
        || overlayFrames.contains { $0.intersects(r) }
}
/// Drops Quick Look's transparent surrounding `layer 9` shadow container (both when enclosing a preview panel
/// and when decoupled as a giant square transition backing) so shadow margins never trigger phantom canvas shifts.
func effectivePopups(_ popups: [(frame: CGRect, layer: Int)]) -> [(frame: CGRect, layer: Int)] {
    popups.filter { outer in
        guard outer.layer == 9 else { return true }
        let enclosesSmaller = popups.contains { inner in
            inner.layer == 9 && outer.frame.contains(inner.frame)
                && outer.frame.width > inner.frame.width + 40
                && outer.frame.height > inner.frame.height + 40
        }
        if enclosesSmaller { return false }
        let isDecoupledSquareBacking =
            abs(outer.frame.width - outer.frame.height) <= 4 && outer.frame.width >= 900
            && popups.contains { $0.layer == 9 && $0.frame != outer.frame }
        return !isDecoupledSquareBacking
    }
}
/// True when `popup` is an overflowing Quick Look (`layer 9`) preview panel that fits inside `tile` and will be
/// clamped back inside it, so `menuReach` and `setAside` should never shift the canvas for its spawn frame.
func isClampableQuickLook(_ popup: (frame: CGRect, layer: Int), inside tile: CGRect) -> Bool {
    popup.layer == 9 && popup.frame.width >= 250 && popup.frame.height >= 250
        && clampOverlayIntoTile(popup.frame, inside: tile) != nil
}
/// Returns a clamped origin frame inside `tile` when an overlay panel fits vertically within the tile but spawns
/// past an edge by more than 4 pt. When wider than a narrow Split half (`frame.width > tile.width`), center-clamps
/// horizontally over `tile`; returns nil when it already fits or is taller than the tile.
func clampOverlayIntoTile(_ frame: CGRect, inside tile: CGRect, margin: CGFloat = 16) -> CGRect? {
    guard frame.height <= tile.height,
        frame.minX < tile.minX - 4 || frame.maxX > tile.maxX + 4
            || frame.minY < tile.minY - 4 || frame.maxY > tile.maxY + 4
    else { return nil }
    let clampedX: CGFloat
    if frame.width <= tile.width {
        let mx = min(margin, max(0, (tile.width - frame.width) / 2))
        clampedX = min(max(frame.minX, tile.minX + mx), tile.maxX - frame.width - mx).rounded()
    } else {
        clampedX = (tile.midX - frame.width / 2).rounded()
    }
    let my = min(margin, max(0, (tile.height - frame.height) / 2))
    let clampedY = min(max(frame.minY, tile.minY + my), tile.maxY - frame.height - my).rounded()
    guard abs(clampedX - frame.minX) > 4 || abs(clampedY - frame.minY) > 4 else { return nil }
    return CGRect(x: clampedX, y: clampedY, width: frame.width, height: frame.height)
}
/// Clamps `p` into the 1 pt interior of each real display and returns the closest clamped point, keeping
/// corner-crossing drags pinned smoothly at the real display corner instead of jumping to a stale cursor point.
func nearestRealPoint(to p: CGPoint, in real: [CGRect]) -> CGPoint? {
    var best: CGPoint?
    var bestDist = CGFloat.greatestFiniteMagnitude
    for r in real where r.width >= 4 && r.height >= 4 {
        let inset = r.insetBy(dx: 1, dy: 1)
        let c = CGPoint(x: min(max(p.x, inset.minX), inset.maxX), y: min(max(p.y, inset.minY), inset.maxY))
        let d = hypot(p.x - c.x, p.y - c.y)
        if d < bestDist {
            bestDist = d
            best = c
        }
    }
    return best
}

/// The bottom-right corner of the display that reaches furthest right plus down. No display has a point past it on
/// both axes, so the stage put there lies in none.
func outerCorner(_ displays: [CGRect]) -> CGPoint? {
    displays.max { $0.maxX + $0.maxY < $1.maxX + $1.maxY }.map { CGPoint(x: $0.maxX, y: $0.maxY) }
}
/// The place (0 to places - 1) that the fewest of these slots fall on in O(slots + places).
func fewest(_ slots: [Int], places n: Int) -> Int {
    guard n > 0 else { return 0 }
    var counts = [Int](repeating: 0, count: n)
    for s in slots { counts[((s % n) + n) % n] += 1 }
    var best = 0
    for i in 1..<n where counts[i] < counts[best] { best = i }
    return best
}
/// How the parts of the hidden display lie, n of width w: side by side, and in more rows where one would be wider than
/// 7680 points (Apple Silicon's virtual display width limit; wider falls back to a tiny 1920x540 non-Retina mode):
/// 2 on a 3920 point 4K screen stack vertically (1 x 2), 4 on a 1808 point MacBook sit side by side (4 x 1).
func stageGrid(_ n: Int, _ w: CGFloat) -> (across: Int, down: Int) {
    let most = max(1, Int(7680 / max(w, 1)))
    let down = (max(n, 1) + most - 1) / most
    return ((max(n, 1) + down - 1) / down, down)
}
/// The hidden display b in n equal parts, one for each live window.
func stageCut(_ b: CGRect, _ n: Int, _ grid: (across: Int, down: Int)) -> [CGRect] {
    let s = CGSize(width: b.width / CGFloat(grid.across), height: b.height / CGFloat(grid.down))
    return (0..<n).map { i in
        CGRect(
            x: b.minX + s.width * CGFloat(i % grid.across), y: b.minY + s.height * CGFloat(i / grid.across),
            width: s.width, height: s.height)
    }
}
/// How far the view moves aside, in points of the canvas, so that a menu past the window's right edge is on your
/// screen. The window's own display ends there only for the last part (stageCut); at any other macOS sees no edge and
/// opens the menu to the right. at: the menu's right end on the canvas, room: the canvas's width.
func menuAside(_ at: CGFloat, room: CGFloat) -> CGFloat { max(0, at + 8 - room) }
/// How far an open popup or context menu extends past each edge of its window on the stage (in stage points).
struct MenuOverflow: Equatable {
    var left: CGFloat = 0, right: CGFloat = 0, top: CGFloat = 0, bottom: CGFloat = 0
    static let zero = MenuOverflow()
    var isNonZero: Bool { left > 0 || right > 0 || top > 0 || bottom > 0 }
}
/// Computes the canvas camera offset shift `(dx, dy)` needed so a popup/context menu overflowing any edge of its
/// tile stays fully inside the viewport (AppKit y increases upward: bottom is 0, top is `bounds.height`).
func menuAsideShift(
    tileViewRect v: CGRect, overflow: MenuOverflow, scale k: CGFloat, bounds: CGSize, pad: CGFloat = 8
) -> CGPoint {
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    if overflow.right > 0 {
        dx -= menuAside(v.maxX + overflow.right * k, room: bounds.width)
    }
    if overflow.left > 0 {
        dx += max(0, pad - (v.minX - overflow.left * k))
    }
    if overflow.bottom > 0 {
        dy += max(0, pad - (v.minY - overflow.bottom * k))
    }
    if overflow.top > 0 {
        dy -= max(0, (v.maxY + overflow.top * k) + pad - bounds.height)
    }
    return CGPoint(x: dx, y: dy)
}
/// The hidden display.
struct Area {
    var each: [CGRect] = []
    var isEmpty: Bool { each.isEmpty }
    func at(_ p: CGPoint) -> CGRect? { each.first { $0.contains(p) } }
    func contains(_ p: CGPoint) -> Bool { at(p) != nil }
    func contains(_ r: CGRect) -> Bool { each.contains { $0.contains(r) } }
}
/// One part of the hidden display, for a window of size s: 80 points wider, and the shape of your screen, so a page's
/// full screen on it fills yours edge to edge. Its menu bar fits above the window (42 points at 1728x1085).
func stageSize(_ s: CGSize) -> CGSize {
    CGSize(width: s.width + 80, height: ((s.width + 80) * s.height / s.width).rounded())
}
/// The top-left points of n hidden displays of size s: the first at the outer corner of the real ones, each next
/// one at the last one's top right corner. Two of them touch at one point only, and not at a bottom right corner,
/// where a hand pushes most. Where a real display is in the way, at the bottom right corner: past the outer corner
/// there is none. up: from the top right corner, where a new one waits until the one before it has ended.
func stageSpots(_ real: [CGRect], _ s: CGSize, _ n: Int, up: Bool = false) -> [CGPoint] {
    let top = real.max { $0.maxX - $0.minY < $1.maxX - $1.minY }.map { CGPoint(x: $0.maxX, y: $0.minY - s.height) }
    guard var p = up ? top : outerCorner(real) else { return [] }
    var out = [p]
    while out.count < n {
        let up = CGPoint(x: p.x + s.width, y: p.y - s.height)
        let free = !real.contains { $0.insetBy(dx: -1, dy: -1).intersects(CGRect(origin: up, size: s)) }
        p = free ? up : CGPoint(x: p.x + s.width, y: p.y + s.height)
        out.append(p)
    }
    return out
}
/// A hidden display that touches the real ones at points, not along a side: the pointer does not wander across.
func touchesCornersOnly(_ stage: CGRect, _ real: [CGRect]) -> Bool {
    real.allSatisfy {
        let both = $0.insetBy(dx: -1, dy: -1).intersection(stage)
        return both.isNull || both.width <= 1 && both.height <= 1
    }
}
/// A window that went from `o` to `f` goes with your hand, pressed at `d` and now at `p`: you drag it by its browser's
/// header. The hand may be ahead (a window stops at the menu bar, and the window list is some ms old), the window never
/// is: Chrome's address list moves its window 12 points at a press, with the hand at rest.
func goesWithHand(_ f: CGRect, from o: CGRect, press d: CGPoint, hand p: CGPoint) -> Bool {
    let (w, h) = (CGPoint(x: f.minX - o.minX, y: f.minY - o.minY), CGPoint(x: p.x - d.x, y: p.y - d.y))
    let along = { (w: CGFloat, h: CGFloat) in w > min(0, h) - 4 && w < max(0, h) + 4 }
    return abs(f.width - o.width) <= 2 && abs(f.height - o.height) <= 2 && hypot(w.x, w.y) >= 4
        && hypot(h.x, h.y) >= 4 && along(w.x, h.x) && along(w.y, h.y)
}
func near(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 3 && abs(a.minY - b.minY) < 3 && abs(a.width - b.width) < 3 && abs(a.height - b.height) < 3
}
