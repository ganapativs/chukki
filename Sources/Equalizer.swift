// The equalizer of the playing bar (PlayBar.swift). The sound comes from ScreenCaptureKit, under the Screen
// Recording permission the app has: 16 kHz, one channel, from the browser (or the music app) alone, with no picture
// asked for. The bars move up to 60 times a second; the sums are done only when new sound has come, and the frames
// between glide. Paused, hidden, out of sight, Reduce Motion or Low Power Mode: no capture, no clock, nothing.
import Accelerate
import AppKit
import ScreenCaptureKit

/// How loud each band is, 0 to 1, from the newest 64 ms. Every buffer is made once.
final class Spectrum {
    static let size = 1024, rate = 16000.0, bands = 33
    /// The band's edges in bins: equal steps of pitch from 60 Hz to 7.5 kHz.
    static let edges = (0...bands).map { 60 * pow(7500 / 60, Double($0) / Double(bands)) * Double(size) / rate }
    private let setup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!
    private var hann = [Float](repeating: 0, count: size), x = [Float](repeating: 0, count: size),
        re = [Float](repeating: 0, count: size / 2), im = [Float](repeating: 0, count: size / 2),
        power = [Float](repeating: 0, count: size / 2)
    private var top: Float = -40  // the loudest band of the last seconds: a page turned down still fills the bars
    init() { vDSP_hann_window(&hann, vDSP_Length(Spectrum.size), Int32(vDSP_HANN_DENORM)) }
    deinit { vDSP_destroy_fftsetup(setup) }

    func levels(_ heard: [Float], _ dt: Float, into out: inout [Float]) {
        let half = Spectrum.size / 2
        vDSP_vmul(heard, 1, hann, 1, &x, 1, vDSP_Length(Spectrum.size))
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var s = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                x.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &s, 1, vDSP_Length(half))
                }
                vDSP_fft_zrip(setup, &s, 1, 10, FFTDirection(FFT_FORWARD))
                s.imagp[0] = 0  // the half rate lies packed there
                vDSP_zvmags(&s, 1, &power, 1, vDSP_Length(half))
            }
        }
        var most: Float = -120
        for b in 0..<Spectrum.bands {
            let lo = Spectrum.edges[b]
            let hi = Spectrum.edges[b + 1]
            let mid = (lo + hi) / 2
            let n = Int(mid)
            let part = Float(mid - Double(n))
            // a band narrower than a bin: between its neighbours, so the low bars are not copies of
            // each other
            var p = power[n] * (1 - part) + power[min(n + 1, half - 1)] * part
            if hi - lo > 1 {
                for k in Int(lo.rounded(.up))..<max(Int(hi.rounded(.up)), Int(lo.rounded(.up)) + 1) where k < half {
                    p = max(p, power[k])
                }
            }
            // music falls about 3 dB an octave: lifted, all bars take part
            out[b] = 10 * log10(p / Float(half * half) + 1e-12) + 3 * Float(log2(mid / Spectrum.edges[0]))
            most = max(most, out[b])
        }
        top = max(top - 4 * dt, most, -50)
        for b in 0..<Spectrum.bands { out[b] = min(max((out[b] - top + 36) / 36, 0), 1) }
    }
}

/// A bar and its peak mark: up with the sound, down as a weight falls. The mark waits 0.35 s at the top, then
/// drops, as Winamp's did.
struct Bar {
    var at: Float = 0, peak: Float = 0, fall: Float = 0, wait: Float = 0
    mutating func step(_ to: Float, _ dt: Float) {
        at += (to - at) * (1 - exp(-dt / (to > at ? 0.025 : 0.11)))
        if at < 0.004 { at = 0 }
        if at >= peak {
            peak = at
            fall = 0
            wait = 0.35
        } else if wait > 0 {
            wait -= dt
        } else {
            fall += 2.2 * dt
            peak = max(at, peak - fall * dt)
        }
    }
}

/// The newest samples of what the given apps play.
final class Ears: NSObject, SCStreamOutput, SCStreamDelegate {
    private static let queue = DispatchQueue(label: "chukki.ears", qos: .userInitiated)
    private static let setupQueue = DispatchQueue(label: "chukki.ears.setup", qos: .utility)
    /// Main-thread hook matching `CanvasView.lidAway` so audio stream starts stay blocked while the lid is falling.
    static var isLidAway: (() -> Bool)?

    /// Minimum wait before starting an audio SCStream so `replayd` never collides with Space or display fences.
    static func startDelay(displayGateRemaining: Double, sinceSpaceChange: Double) -> Double {
        let spaceWait = sinceSpaceChange >= 0 && sinceSpaceChange < 0.5 ? 0.5 - sinceSpaceChange : 0
        return max(max(0, displayGateRemaining), spaceWait)
    }

    /// Enters `group` and leaves once every start/stop block already queued on `Ears.setupQueue` has run.
    static func drainSetup(in group: DispatchGroup) {
        setupQueue.async(group: group) {}
    }
    private let lock = NSLock()
    private var ring = [Float](repeating: 0, count: Spectrum.size), head = 0, fresh = false  // under lock
    private var stream: SCStream?, run = 0  // under Tile.lock: a stream that comes after stop is never started
    private var apps: Set<String> = [], notBefore = 0.0  // main thread

    private static func isBlocked() -> Bool {
        Tile.lock.lock()
        let quitting = Tile.quitting
        Tile.lock.unlock()
        if quitting || Tile.held { return true }
        if Thread.isMainThread {
            return (Tile.isSystemAsleep?() ?? false) || (Ears.isLidAway?() ?? false)
        }
        return false
    }

    func start(_ ids: Set<String>) {
        // held: you stopped the sharing in the menu bar
        guard ids != apps, !Self.isBlocked(), CACurrentMediaTime() >= notBefore else { return }
        stop()
        apps = ids
        Tile.lock.lock()
        let mine = run
        Tile.lock.unlock()
        scheduleStart(ids, mine: mine)
    }

    private func scheduleStart(_ ids: Set<String>, mine: Int) {
        Tile.lock.lock()
        let stillMine = !Tile.quitting && mine == run
        Tile.lock.unlock()
        guard stillMine else { return }
        guard !Self.isBlocked() else {
            apps = []
            return
        }
        let now = CACurrentMediaTime()
        let delay = Self.startDelay(
            displayGateRemaining: DisplayGate.remainingForStreamStart(at: now),
            sinceSpaceChange: now - Tile.lastSpaceChangeAt)
        if delay > 0.005 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.02) { [weak self] in
                self?.scheduleStart(ids, mine: mine)
            }
            return
        }
        let failed = { [weak self] (why: String) in
            log("eq: no sound, \(why)")
            DispatchQueue.main.async {
                guard let s = self else { return }
                Tile.lock.lock()
                let sameRun = s.run == mine
                Tile.lock.unlock()
                if sameRun {
                    s.stop()
                    s.notBefore = CACurrentMediaTime() + 30
                }
            }
        }  // not sooner: each failed start leaves pipes in replayd (Tile.swift)
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] c, _ in
            guard let self, let c else { return failed("no display") }
            // Never bind Ears' SCStream to Chukki's 0x7AB virtual stage or a mirrored slave display.
            let real = c.displays.filter { !isChukkiStage($0.displayID) && !isMirroredSlave($0.displayID) }
            guard let d = real.first(where: { CGDisplayIsBuiltin($0.displayID) != 0 }) ?? real.first else {
                return failed("no display")
            }
            let heard = c.applications.filter { app in
                ids.contains { app.bundleIdentifier == $0 || app.bundleIdentifier.hasPrefix($0 + ".") }
            }
            guard !heard.isEmpty else { return failed("the app is not in the list") }
            // A picture cannot be refused: the smallest, once a minute with depth 1, of apps whose windows are on
            // other displays, with 16 kHz mono audio matching Spectrum.rate.
            let cfg = SCStreamConfiguration()
            cfg.width = 2
            cfg.height = 2
            cfg.minimumFrameInterval = CMTime(value: 60, timescale: 1)
            cfg.queueDepth = 1
            cfg.showsCursor = false
            cfg.backgroundColor = CGColor.clear
            cfg.capturesAudio = true
            cfg.sampleRate = Int(Spectrum.rate)
            cfg.channelCount = 1
            cfg.excludesCurrentProcessAudio = true
            let s = SCStream(
                filter: SCContentFilter(display: d, including: heard, exceptingWindows: []), configuration: cfg,
                delegate: self)
            do { try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: Ears.queue) } catch {
                return failed(error.localizedDescription)
            }
            Ears.setupQueue.async { [weak self] in  // dedicated queue so up.wait never blocks Tile.setup SCStreams
                guard let self else { return }
                // Serialize brand-new startCapture through Tile.startQueue so Ears never races Tile starts into replayd.
                var retryDelay = 0.0
                Tile.startQueue.sync {
                    let checkNow = CACurrentMediaTime()
                    let inFlightDelay = Self.startDelay(
                        displayGateRemaining: DisplayGate.remainingForStreamStart(at: checkNow),
                        sinceSpaceChange: checkNow - Tile.lastSpaceChangeAt)
                    Tile.lock.lock()
                    let ok = !Tile.quitting && mine == self.run
                    if ok, inFlightDelay <= 0.005 { self.stream = s }
                    Tile.lock.unlock()
                    guard ok else { return }
                    if inFlightDelay > 0.005 {
                        retryDelay = inFlightDelay
                        return
                    }
                    let up = DispatchSemaphore(value: 0)
                    s.startCapture { e in
                        if let e {
                            failed(e.localizedDescription)
                        } else {
                            Tile.lock.lock()
                            let orphan = self.stream !== s
                            Tile.lock.unlock()
                            if orphan { Tile.end(s) }
                        }
                        up.signal()
                    }
                    _ = up.wait(timeout: .now() + 1)
                }
                if retryDelay > 0.005 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay + 0.02) { [weak self] in
                        self?.scheduleStart(ids, mine: mine)
                    }
                }
            }
        }
    }
    func stop() {
        apps = []
        Tile.lock.lock()
        run += 1
        let s = stream
        stream = nil
        Tile.lock.unlock()
        if let s { Ears.setupQueue.async { Tile.end(s) } }
        lock.lock()
        for i in ring.indices { ring[i] = 0 }
        fresh = true
        lock.unlock()  // the bars come down, they do not freeze
    }
    func stream(_ s: SCStream, didStopWithError e: Error) {
        log("eq: the capture ended, \(e.localizedDescription)")
        DispatchQueue.main.async {
            if (e as NSError).code == SCStreamError.Code.userStopped.rawValue, !Tile.held {
                Tile.held = true
                Tile.hold?()
            }
            Tile.lock.lock()
            let current = s === self.stream
            Tile.lock.unlock()
            if current {
                self.stop()
                self.notBefore = CACurrentMediaTime() + 5
            }
        }
    }
    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        try? sb.withAudioBufferList { list, _ in
            guard let b = list.first, let p = b.mData?.assumingMemoryBound(to: Float.self) else { return }
            lock.lock()
            defer { lock.unlock() }
            for i in 0..<Int(b.mDataByteSize) / 4 {
                let sample = p[i]
                ring[head] = sample.isFinite ? sample : 0
                head = (head + 1) % Spectrum.size
            }
            fresh = true
        }
    }
    /// The oldest sample first. false: nothing new since the last ask.
    func newest(into x: inout [Float]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard fresh else { return false }
        fresh = false
        for i in 0..<Spectrum.size { x[i] = ring[(head + i) % Spectrum.size] }
        return true
    }
}

/// The eight looks of the open card. Each draws the same sound in its own way; the part already played is in
/// colour, the rest dim, when the player says where it is.
enum Look: String, CaseIterable {
    case lamps = "Lamps"
    case scope = "Scope"
    case mirror = "Mirror"
    case ribbons = "Ribbons"
    case hills = "Hills"
    case ridges = "Ridges"
    case halftone = "Halftone"
    case beads = "Beads"
    /// Its lines and shapes: filled or a line so wide, and how strong.
    var strands: [(fill: Bool, width: CGFloat, alpha: Float)] {
        switch self {
        case .lamps: return []
        case .scope: return [(false, 1.75, 1)]
        case .mirror: return [(false, 3, 1)]
        case .ribbons: return [(true, 0, 0.4), (true, 0, 0.55), (true, 0, 0.8)]
        case .hills: return [(true, 0, 0.35), (true, 0, 0.95)]
        case .ridges: return [(Bool, CGFloat, Float)](repeating: (false, 1.25, 1), count: 7)
        case .halftone: return [(true, 0, 1)]
        case .beads: return [(true, 0, 0.35), (true, 0, 1)]
        }
    }
}
/// The four of the small bar, which has no room for a graph: five bars, a ring around the cover, the glass that
/// fills as a tide, the cover as a record that turns.
enum SmallLook: String, CaseIterable {
    case bars = "Bars"
    case halo = "Halo"
    case tide = "Tide"
    case record = "Record"
}
enum Inks: String, CaseIterable {
    case classic = "Classic"
    case aurora = "Aurora"
    case sunset = "Sunset"
    case ink = "Ink"
    case cover = "Cover"
    /// Three of the windows' own colours, from left to right and from quiet to loud. cover: the picture's own.
    func colours(_ ink: NSColor, _ cover: [NSColor]) -> [NSColor] {
        let of = { (i: [Int]) in i.compactMap { Tokens.tileColours[$0].color } }
        switch self {
        case .aurora: return of([4, 5, 6])
        case .sunset: return of([2, 1, 7])
        case .ink: return [ink, ink, ink]
        case .cover where cover.count == 3: return cover
        case .classic, .cover: return of([3, 2, 0])  // Winamp's green, yellow, red
        }
    }
}
/// The two strongest hues of a cover (or of an app's icon) and the one between them, bright enough to stand on the
/// glass; a grey picture gives greys.
func coverColours(_ i: CGImage, light: Bool) -> [NSColor] {
    let n = 16
    var px = [UInt8](repeating: 0, count: n * n * 4)
    var sums = [[CGFloat]](repeating: [0, 0, 0, 0], count: 12)
    guard
        let g = CGContext(
            data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return [] }
    g.interpolationQuality = .medium
    g.draw(i, in: CGRect(x: 0, y: 0, width: n, height: n))
    for k in 0..<n * n where px[k * 4 + 3] > 200 {
        let c = (0..<3).map { CGFloat(px[k * 4 + $0]) / 255 }
        let h = NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1)
        let w = h.saturationComponent * h.saturationComponent * h.brightnessComponent
        let b = min(Int(h.hueComponent * 12), 11)
        for j in 0..<3 { sums[b][j] += c[j] * w }
        sums[b][3] += w
    }
    let order = sums.indices.sorted { sums[$0][3] > sums[$1][3] }
    let first = order[0]
    let back = Tokens.solid(light: light)
    guard sums[first][3] > CGFloat(n * n) * 0.01 else {
        return [0.95, 0.8, 0.65].map { NSColor(white: light ? 1 - $0 : $0, alpha: 1).usingColorSpace(.sRGB)! }
    }
    func clear(_ c: NSColor) -> NSColor {
        var c = c
        for _ in 0..<8 where contrast(c, 1, on: back) < 4.5 {
            c = mix(NSColor(white: light ? 0 : 1, alpha: 1), over: c, 0.14)
        }
        return c
    }
    func colour(_ b: Int, _ turn: CGFloat = 0) -> NSColor {
        let s = sums[b]
        let c = NSColor(srgbRed: s[0] / s[3], green: s[1] / s[3], blue: s[2] / s[3], alpha: 1)
        return clear(
            NSColor(
                hue: (c.hueComponent + turn + 1).truncatingRemainder(dividingBy: 1),
                saturation: min(max(c.saturationComponent, 0.45), 0.78),
                brightness: light ? min(c.brightnessComponent, 0.6) : max(c.brightnessComponent, 0.9), alpha: 1))
    }
    let second = order.dropFirst().first {
        sums[$0][3] > sums[first][3] * 0.2 && min(abs($0 - first), 12 - abs($0 - first)) > 1
    }
    let a = colour(first)
    let b = second.map { colour($0) } ?? colour(first, 0.07)
    return [a, clear(mix(b, over: a, 0.5)), b]
}

/// Colour from left to right, seen only where its strands are.
final class Paint {
    let ink = CAGradientLayer(), strands: [CAShapeLayer]
    private let host = CALayer()
    init(_ kinds: [(fill: Bool, width: CGFloat, alpha: Float)]) {
        strands = kinds.map { k in
            let l = CAShapeLayer()
            let white = CGColor(gray: 1, alpha: 1)
            l.fillColor = k.fill ? white : nil
            l.strokeColor = k.fill ? nil : white
            l.lineWidth = k.width
            l.lineCap = .round
            l.lineJoin = .round
            l.opacity = k.alpha
            l.contentsScale = 2
            l.actions = Chrome.still("path", "lineWidth", "opacity", "strokeEnd")
            return l
        }
        strands.forEach(host.addSublayer)
        ink.mask = host
        ink.startPoint = CGPoint(x: 0, y: 0.5)
        ink.endPoint = CGPoint(x: 1, y: 0.5)
        for l in [ink, host] { l.actions = Chrome.still("bounds", "position", "opacity", "colors", "locations") }
    }
    func place(_ r: CGRect) {
        if ink.frame != r {
            ink.frame = r
            host.frame = ink.bounds
        }
    }
    /// part: how much is played, 0 to 1.
    func colour(_ c: [NSColor], _ dim: NSColor, part p: CGFloat) {
        guard c.count >= 3 else { return }
        let at = { (t: CGFloat) -> CGColor in
            (t < 0.5 ? mix(c[1], over: c[0], t * 2) : mix(c[2], over: c[1], t * 2 - 1)).cgColor
        }
        let q = min(max(p, 0), 1)
        ink.colors = [at(0), at(min(q, 0.5)), at(q), dim.cgColor, dim.cgColor]
        ink.locations = [0, min(q, 0.5), q, q, 1].map { NSNumber(value: Double($0)) }
    }
}

/// What a look draws in a box w by h. v, peak: the bands, 0 to 1. raw: the sound itself, -1 to 1. t: seconds. old:
/// the bands of the last moments, the newest first, and how far it is to the next (Ridges).
func lookPaths(
    _ look: Look, _ w: CGFloat, _ h: CGFloat, v: [CGFloat], peak: [CGFloat], raw: [CGFloat], t: CGFloat,
    old: [[CGFloat]], step: CGFloat
) -> [CGPath] {
    let mid = h / 2
    let n = v.count
    func level(_ x: CGFloat, _ v: [CGFloat]) -> CGFloat {
        let f = min(max(x, 0), 1) * CGFloat(n - 1)
        let i = min(Int(f), n - 2)
        let k = f - CGFloat(i)
        let s = k * k * (3 - 2 * k)
        return v[i] + (v[i + 1] - v[i]) * s
    }
    func trace(_ count: Int, into p: CGMutablePath = CGMutablePath(), back: Bool = false, _ f: (CGFloat) -> CGFloat)
        -> CGMutablePath
    {
        for i in 0...count {
            let x = CGFloat(back ? count - i : i) / CGFloat(count)
            let q = CGPoint(x: x * w, y: f(x))
            if p.isEmpty { p.move(to: q) } else { p.addLine(to: q) }
        }
        return p
    }
    func dots(_ count: Int, _ f: (Int) -> (y: CGFloat, r: CGFloat)) -> CGPath {
        let p = CGMutablePath()
        for i in 0..<count {
            let d = f(i)
            let x = (CGFloat(i) + 0.5) * w / CGFloat(count)
            p.addEllipse(in: CGRect(x: x - d.r, y: d.y - d.r, width: 2 * d.r, height: 2 * d.r))
        }
        return p
    }
    func third(_ a: Int, _ b: Int, _ v: [CGFloat]) -> CGFloat { v[a..<b].reduce(0, +) / CGFloat(b - a) }
    let ends = { (x: CGFloat) in min(x, 1 - x, 0.08) / 0.08 }
    switch look {
    case .lamps: return []
    case .scope:
        return [
            trace(raw.count - 1) { x in
                mid + ends(x) * (mid - 1) * raw[min(Int(x * CGFloat(raw.count - 1) + 0.5), raw.count - 1)]
            }
        ]
    case .mirror:
        let p = CGMutablePath()
        let many = 44
        for i in 0..<many {
            let x = (CGFloat(i) + 0.5) * w / CGFloat(many)
            let a = max(level(CGFloat(i) / CGFloat(many - 1), v) * (mid - 1.5), 0.01)
            p.move(to: CGPoint(x: x, y: mid - a))
            p.addLine(to: CGPoint(x: x, y: mid + a))
        }
        return [p]
    case .ribbons:  // low, middle and high notes, each a band of light that turns
        return (0..<3).map { k in
            let a = 1 + (mid - 3) * min(1.8 * third(k * 11, k * 11 + 11, v), 1)
            let f = 1.2 + CGFloat(k) * 0.55
            let turn = t * (2.2 + CGFloat(k) * 0.9) + CGFloat(k) * 2
            let y = { (x: CGFloat, s: CGFloat) in mid + s * a * sin(x * .pi) * sin(x * f * 2 * .pi - turn) }
            let p = trace(44) { max(y($0, 1), y($0, -0.35)) + 0.5 * ends($0) }
            _ = trace(44, into: p, back: true) { min(y($0, 1), y($0, -0.35)) - 0.5 * ends($0) }
            p.closeSubpath()
            return p
        }
    case .hills:
        return [peak, v].map { v in
            let p = trace(99) { 1 + (h - 2) * level($0, v) }
            p.addLine(to: CGPoint(x: w, y: 0))
            p.addLine(to: .zero)
            p.closeSubpath()
            return p
        }
    case .ridges:  // a range of hills in the mist, the sound of now in front: what a nearer line hides is not drawn
        let many = 90
        let high: CGFloat = 24
        let far = CGFloat(old.count)
        var over = [CGFloat](repeating: 0, count: many + 1)
        return old.enumerated().map { k, all in
            let v = all.indices.map { (all[max($0 - 1, 0)] + 2 * all[$0] + all[min($0 + 1, n - 1)]) / 4 }
            let p = CGMutablePath()
            let foot = 1 + (k == 0 ? 0 : CGFloat(k) - 1 + step) * (h - 2 - high) / (far - 1)
            var hid = true
            var was = CGPoint.zero
            for i in 0...many {
                let x = CGFloat(i) / CGFloat(many)
                let y = foot + high * ends(x) * pow(level(x, v), 1.4)
                let q = CGPoint(x: x * w, y: max(y, over[i]))
                let hides = y < over[i]
                if !(hid && hides) {
                    if hid || i == 0 { p.move(to: i == 0 ? q : was) }
                    p.addLine(to: q)
                }
                hid = hides
                was = q
                over[i] = q.y
            }
            return p
        }
    // dots on a screen, as a printed picture's: they swell from the middle line out as the band is loud
    case .halftone:
        let p = CGMutablePath()
        for (i, v) in v.enumerated() {
            for j in 0..<(5 - i % 2) {
                let y = (CGFloat(j) + 0.5 + CGFloat(i % 2) / 2) * h / 5
                let r = 0.7 + 2.6 * min(max((v * 1.9 - abs(y - mid) / mid) / 0.9, 0), 1)
                p.addEllipse(
                    in: CGRect(x: (CGFloat(i) + 0.5) * w / CGFloat(n) - r, y: y - r, width: 2 * r, height: 2 * r))
            }
        }
        return [p]
    case .beads:
        return [v, peak].enumerated().map { k, v in
            dots(n) { i in
                let r: CGFloat = k == 0 ? 1.75 : 2.5
                return (r + (h - 2 * r) * v[i], r)
            }
        }
    }
}

/// The equalizer of the bar: card, in the open card; mini, under the cover and the words of the small one. Layers
/// on a clock of their own that stops with the music.
final class Equalizer: NSObject {
    // lamp: from one to the next, 3 lit; age: from one ridge to the next, in seconds
    static let width: CGFloat = 229, height: CGFloat = 36, pitch: CGFloat = 7, lamp: CGFloat = 4, age: CGFloat = 0.1
    static var isOn: Bool { Settings.shared.bool(.equalizer) }
    /// Pure gate for equalizer audio capture and 30–60 Hz animation loop: runs only when enabled, actively playing,
    /// visible, un-suspended, and neither held, calm, nor in Low Power Mode.
    static func shouldRun(
        equalizerOn: Bool, audioPlaying: Bool, barVisible: Bool, held: Bool = false, calm: Bool = false,
        lowPower: Bool = false, suspended: Bool = false
    ) -> Bool {
        equalizerOn && audioPlaying && barVisible && !held && !calm && !lowPower && !suspended
    }
    var isRunning: Bool { goes || link != nil }
    // rail: the thin line of a song that does not sound now
    let card = CALayer(), mini = CALayer(), hole = CALayer(), rail = CALayer()
    private let ears = Ears(), spectrum = Spectrum(), disc: CALayer, inkColour: NSColor
    private var bars = [Bar](repeating: Bar(), count: Spectrum.bands),
        levels = [Float](repeating: 0, count: Spectrum.bands), heard = [Float](repeating: 0, count: Spectrum.size),
        raw = [CGFloat](repeating: 0, count: 132),
        vBuf = [CGFloat](repeating: 0, count: Spectrum.bands),
        peakBuf = [CGFloat](repeating: 0, count: Spectrum.bands)
    private var
        old = [[CGFloat]](repeating: [CGFloat](repeating: 0, count: Spectrum.bands), count: Look.ridges.strands.count),
        oldOrdered = [[CGFloat]](
            repeating: [CGFloat](repeating: 0, count: Spectrum.bands), count: Look.ridges.strands.count),
        oldHead = 0,
        aged: CGFloat = 0
    private var tall: [CALayer] = [], caps: [CALayer] = [], small: [CALayer] = [],
        mirrorBars: [CALayer] = [], mirrorLit: [CGColor] = [],
        paint: Paint?, smallPaint: Paint?,
        link: CADisplayLink?, stopWork: DispatchWorkItem?, motionResumeWork: DispatchWorkItem?,
        last = 0.0, since: Float = 0, time: CGFloat = 0, goes = false
    private var lastHaloRect = CGRect.null, lastHaloRadius: CGFloat = -1, lastHaloWidth: CGFloat = -1,
        lastHaloStrokeEnd: CGFloat = -1, lastDiscAngle = CGFloat.nan, lastDiscScale = CGFloat.nan
    private(set) var look = Look.lamps, smallLook = SmallLook.bars
    // no sound for 1.2 s: a break, a page without sound, a capture that failed
    private(set) var colours: [NSColor] = [], quiet = false
    private let full = CAGradientLayer()
    private var still: Float = 0
    private(set) var cover: [NSColor] = []
    private var demo = false, part: CGFloat = 1, spin: CGFloat = 0, turn: CGFloat = 0, told: CGFloat = 0
    /// Five small bars for each other player in the open card (PlayRow). macOS gives the sound of a whole
    /// browser, not of one page in it, so two pages move alike. ponytail: per page only if Chrome ever plays
    /// each in a process of its own
    var rows: [CALayer] = [] { didSet { if rows != oldValue { fillRows() } } }
    private var rowBars: [CALayer] = []
    private weak var view: NSView?
    private var open: CGFloat = 0, glassSize = CGSize.zero, slot = CGRect.zero
    /// How much of the song is played, 0 to 1. nil: the player does not say, and all is in colour.
    var progress: () -> CGFloat? = { nil }
    /// The sound went away, or came.
    var fades: () -> Void = {}
    /// Called when off-main cover colour extraction finishes updating `cover`.
    var onCoverColours: (() -> Void)?
    /// When true, skips CADisplayLink ticks while occluded or in full-screen video.
    var suspend: () -> Bool = { false }
    /// When true, pauses CADisplayLink during camera flights, pans, or Space swipes without tearing down SCStream.
    var pauseMotion: () -> Bool = { false }
    private static let colourQueue = DispatchQueue(label: "chukki.eq.colours", qos: .utility)
    #if HOOKS
        private(set) var drawn = 0
        var loudest: Float { bars.map(\.at).max() ?? 0 }
    #endif

    /// disc: the cover, which turns as a record and has the ring.
    init(_ v: NSView?, _ disc: CALayer, ink: NSColor) {
        view = v
        self.disc = disc
        inkColour = ink
        super.init()
        for l in [card, mini, hole, rail, full] {
            l.actions = Chrome.still(
                "bounds", "position", "opacity", "sublayers", "hidden", "transform", "colors", "backgroundColor")
        }
        card.anchorPoint = CGPoint(x: 0, y: 0.5)
        rail.cornerRadius = 2
        rail.masksToBounds = true
        full.startPoint = CGPoint(x: 0, y: 0.5)
        full.endPoint = CGPoint(x: 1, y: 0.5)
        rail.addSublayer(full)
        dress()
    }
    private func dress() {
        dress(
            Look(rawValue: Settings.shared.string(.eqLook)) ?? .mirror,
            SmallLook(rawValue: Settings.shared.string(.eqSmall)) ?? .bars,
            Inks(rawValue: Settings.shared.string(.eqColours)) ?? .classic)
    }
    /// Builds the layers of these looks; at the start and when a setting changed.
    func dress(_ l: Look, _ s: SmallLook, _ inks: Inks) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        look = l
        smallLook = s
        colours = inks.colours(inkColour, cover)
        (card.sublayers ?? []).forEach { $0.removeFromSuperlayer() }
        (mini.sublayers ?? []).forEach { $0.removeFromSuperlayer() }
        tall = []
        caps = []
        small = []
        mirrorBars = []
        mirrorLit = []
        paint = nil
        smallPaint = nil
        lastHaloRect = .null
        lastHaloRadius = -1
        lastHaloWidth = -1
        lastHaloStrokeEnd = -1
        lastDiscAngle = .nan
        lastDiscScale = .nan
        if l == .lamps {
            let lit = Equalizer.column(Equalizer.height, colours, cut: true)
            // a lamp that is off is there too
            let off = Equalizer.column(Equalizer.height, [inkColour, inkColour], cut: true)
            for i in 0..<Spectrum.bands {
                let x = CGFloat(i) * Equalizer.pitch
                layer(off, CGRect(x: x, y: 0, width: 5, height: Equalizer.height), in: card, of: Equalizer.height)
                    .opacity = 0.12
                tall.append(layer(lit, CGRect(x: x, y: 0, width: 5, height: 0), in: card, of: Equalizer.height))
                caps.append(
                    layer(lit, CGRect(x: x, y: 0, width: 5, height: Equalizer.lamp), in: card, of: Equalizer.height))
            }
        } else if l == .mirror {
            // Pre-allocated GPU bar layers avoid 60 Hz CPU CAShapeLayer CGPath rasterization for the default look.
            let many = 44
            let mid = Equalizer.height / 2
            let atColor = { (t: CGFloat) -> CGColor in
                guard self.colours.count >= 3 else { return self.inkColour.cgColor }
                return
                    (t < 0.5
                    ? mix(self.colours[1], over: self.colours[0], t * 2)
                    : mix(self.colours[2], over: self.colours[1], t * 2 - 1)).cgColor
            }
            for i in 0..<many {
                let x = (CGFloat(i) + 0.5) * Equalizer.width / CGFloat(many)
                let col = atColor((CGFloat(i) + 0.5) / CGFloat(many))
                let bar = CALayer()
                bar.actions = Chrome.still("bounds", "position", "backgroundColor", "opacity")
                bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                bar.position = CGPoint(x: x, y: mid)
                bar.bounds = CGRect(x: 0, y: 0, width: 3, height: 3)
                bar.cornerRadius = 1.5
                bar.backgroundColor = col
                card.addSublayer(bar)
                mirrorBars.append(bar)
                mirrorLit.append(col)
            }
        } else {
            let p = Paint(l.strands)
            p.place(CGRect(x: 0, y: 0, width: Equalizer.width, height: Equalizer.height))
            card.addSublayer(p.ink)
            paint = p
        }
        switch s {
        case .bars: small = five(Equalizer.column(14, colours, cut: false), in: mini)
        case .halo: smallPaint = Paint([(false, 1.5, 0.28), (false, 1.5, 1)])
        case .tide:
            smallPaint = Paint([(true, 0, 0.5), (true, 0, 1)])
            smallPaint!.ink.opacity = 0.38  // words lie over it
        case .record: break
        }
        if let p = smallPaint {
            mini.addSublayer(p.ink)
            p.colour(colours, colours[2], part: 1)
        }
        hole.cornerRadius = 2.5
        hole.backgroundColor = Tokens.solid(light: Settings.shared.theme.light).cgColor
        hole.borderWidth = 0.5
        hole.borderColor = inkColour.withAlphaComponent(0.5).cgColor
        rail.backgroundColor = inkColour.withAlphaComponent(0.2).cgColor
        full.colors = colours.map(\.cgColor)
        part = -1
        lay(open, glassSize, slot)
        tell()
        fillRows()
    }
    private func layer(_ c: Any?, _ r: CGRect, in host: CALayer, of full: CGFloat = 1) -> CALayer {
        let l = CALayer()
        l.actions = Chrome.still("bounds", "position", "contentsRect", "contents", "opacity")
        l.anchorPoint = .zero
        l.contents = c
        l.magnificationFilter = .nearest
        l.minificationFilter = .nearest
        l.bounds.size = r.size
        l.position = r.origin
        l.contentsRect.size.height = min(r.height / full, 1)
        host.addSublayer(l)
        return l
    }
    private func five(_ lit: CGImage?, in host: CALayer) -> [CALayer] {
        (0..<5).map { i in
            let l = layer(lit, CGRect(x: CGFloat(i) * 4, y: 0, width: 2.5, height: 2.5), in: host, of: 14)
            l.cornerRadius = 1.25
            l.masksToBounds = true
            return l
        }
    }
    private func fillRows() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let lit = rows.isEmpty ? nil : Equalizer.column(14, colours, cut: false)
        rows.forEach { ($0.sublayers ?? []).forEach { $0.removeFromSuperlayer() } }
        rowBars = rows.flatMap { five(lit, in: $0) }
        draw()
    }
    /// A setting changed: the new look dissolves over the old one.
    func restyle() {
        if !calm {
            for l in [card, mini] {
                let f = CATransition()
                f.duration = Tokens.themeChange
                f.timingFunction = easeOut
                l.add(f, forKey: "look")
            }
        }
        dress()
    }
    /// The cover changed: its colours, for the card's breath of colour and for the Cover setting.
    private var from: CGImage?
    func takes(_ picture: CGImage?) {
        guard picture !== from else { return }
        from = picture
        guard let picture else {
            if !cover.isEmpty {
                cover = []
                if Settings.shared.string(.eqColours) == Inks.cover.rawValue { restyle() }
                onCoverColours?()
            }
            return
        }
        let light = Settings.shared.theme.light
        Self.colourQueue.async { [weak self] in
            let c = coverColours(picture, light: light)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.from === picture else { return }
                guard c != self.cover else { return }
                self.cover = c
                if Settings.shared.string(.eqColours) == Inks.cover.rawValue { self.restyle() }
                self.onCoverColours?()
            }
        }
    }
    /// The song's line in the card's place r. live: 1 the equalizer, 0 the thin line; between them the one is
    /// pressed flat into the other.
    func stand(_ r: CGRect, live: CGFloat, _ says: CGFloat) {
        card.isHidden = live == 0 || !Equalizer.isOn
        card.bounds = CGRect(x: 0, y: 0, width: Equalizer.width, height: Equalizer.height)
        card.position = CGPoint(x: r.minX, y: r.midY)
        card.transform = CATransform3DMakeScale(1, max(live, 0.01), 1)
        card.opacity = Float(says * live)
        rail.frame = CGRect(x: r.minX, y: r.midY - 2, width: r.width, height: 4)
        rail.opacity = Float(says * (1 - live))
        rail.isHidden = rail.opacity == 0
    }
    /// With the bar's own shape: how far the card is open, the glass, and the place of the five bars. The cover
    /// is where it is.
    func lay(_ o: CGFloat, _ glass: CGSize, _ s: CGRect) {
        let seen = (open > 0) != (o > 0) || (open < 1) != (o < 1) || o < 0.1 && (o != open || glass != glassSize)
        open = o
        glassSize = glass
        slot = s
        for (i, l) in small.enumerated() {
            l.position.x = s.minX + CGFloat(i) * 4
            l.position.y = s.minY
        }
        smallPaint?.place(
            CGRect(origin: .zero, size: CGSize(width: smallLook == .halo ? 36 : max(glass.width, 1), height: 36)))
        hole.frame = CGRect(x: disc.position.x - 2.5, y: disc.position.y - 2.5, width: 5, height: 5)
        hole.opacity = smallLook == .record && Equalizer.isOn ? Float(max(0, 1 - o / 0.2)) : 0
        if seen {
            link?.preferredFrameRateRange = Equalizer.pace(o)
            draw()
        }
    }
    /// Its bars stand in glass, which the window server blurs anew at each change under or in it, for as long as a song
    /// plays: at 120 a second that was a blur in every frame. 30 is enough for the five small bars, 60 for the open card.
    static func pace(_ open: CGFloat) -> CAFrameRateRange {
        open > 0
            ? CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            : CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
    }
    /// One column of colour, 2 pixels a point. cut: round lamps 5 wide and 3 high with a dark line between.
    private static func column(_ h: CGFloat, _ c: [NSColor], cut: Bool) -> CGImage? {
        let n = Int(h * 2)
        guard n > 1, c.count >= 2,
            let g = CGContext(
                data: nil, width: cut ? 10 : 1, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        if cut {
            let p = CGMutablePath()
            for k in 0..<Int(h / lamp) {
                p.addRoundedRect(
                    in: CGRect(x: 0, y: CGFloat(k) * lamp * 2, width: 10, height: 6), cornerWidth: 2, cornerHeight: 2)
            }
            g.addPath(p)
            g.clip()
        }
        for y in 0..<n {  // y up
            let t = CGFloat(y) / CGFloat(n - 1) * CGFloat(c.count - 1)
            let i = min(Int(t), c.count - 2)
            g.setFillColor(mix(c[i + 1], over: c[i], t - CGFloat(i)).cgColor)
            g.fill(CGRect(x: 0, y: y, width: 10, height: 1))
        }
        return g.makeImage()
    }

    /// on: it plays and you can see it. The capture goes 3 s after the last need: a jump that hides the bar for
    /// a moment does not start a new one.
    func set(_ on: Bool, _ apps: Set<String>) {
        if !Equalizer.isOn || (on && suspend()) {
            end()
            return
        }
        if on {
            stopWork?.cancel()
            stopWork = nil
            ears.start(apps)
        } else if link == nil {
            let was = part
            tell()
            if part != was { draw() }
        }  // another song, or none moves
        guard on != goes else { return }
        log("eq: \(on ? "on" : "off")")
        if on {
            if link == nil {
                last = 0
                link = view?.displayLink(target: self, selector: #selector(tick(_:)))
                link?.preferredFrameRateRange = Equalizer.pace(open)
                link?.add(to: .main, forMode: .common)
            }
            goes = link != nil
            syncMotionPause()
        } else {
            goes = false
            stopWork?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let s = self, !s.goes else { return }
                s.stopWork = nil
                s.ears.stop()
            }
            stopWork = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
        }
    }
    /// Pauses the equalizer display link during camera motion/swipes so 120 Hz canvas frames never share budget with
    /// the bar, then resumes cleanly as soon as motion settles without restarting the audio stream.
    func syncMotionPause() {
        guard let link else {
            motionResumeWork?.cancel()
            motionResumeWork = nil
            return
        }
        if pauseMotion() {
            if !link.isPaused {
                link.isPaused = true
                last = 0
            }
            if motionResumeWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.motionResumeWork = nil
                    self.syncMotionPause()
                }
                motionResumeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            }
        } else {
            motionResumeWork?.cancel()
            motionResumeWork = nil
            if link.isPaused {
                last = 0
                link.isPaused = false
            }
        }
    }
    /// At once: the bar leaves, or the app quits. The clock holds this object, so it must be ended.
    func end() {
        goes = false
        stopWork?.cancel()
        stopWork = nil
        motionResumeWork?.cancel()
        motionResumeWork = nil
        link?.invalidate()
        link = nil
        ears.stop()
    }

    @objc private func tick(_ l: CADisplayLink) {
        if suspend() {
            // Stop the display link and SCStream immediately instead of firing 30-60 Hz no-ops while hidden/fullscreen.
            end()
            return
        }
        if pauseMotion() {
            syncMotionPause()
            return
        }
        let dt = Float(min(last == 0 ? 1.0 / 60 : l.timestamp - last, 0.1))
        last = l.timestamp
        let new = goes && ears.newest(into: &heard)
        move(dt, new: new)
        #if HOOKS
            drawn += 1
        #endif
        if !goes, spin == 0, bars.allSatisfy({ $0.peak == 0 }) {
            link?.invalidate()
            link = nil
        }  // all have come down
    }
    /// One frame. new: heard holds new sound.
    func move(_ dt: Float, new: Bool) {
        guard dt.isFinite, dt > 0 else { return }
        since += dt
        time += CGFloat(dt)
        if time > 3600 { time = 0 }
        if new {
            spectrum.levels(heard, since, into: &levels)
            since = 0
        } else if demo {
            for i in levels.indices { levels[i] = Equalizer.sample(i, time) }
        } else if !goes {
            for i in levels.indices { levels[i] = 0 }
        }
        for i in bars.indices { bars[i].step(levels[i], dt) }
        still = !goes || bars.contains { $0.at > 0 } ? 0 : still + dt
        if quiet != (still > 1.2) {
            quiet.toggle()
            DispatchQueue.main.async(execute: fades)
        }
        spin += ((goes || demo ? 1 : 0) - spin) * CGFloat(1 - exp(-dt / 0.35))
        if !goes, !demo, spin < 0.01 { spin = 0 }
        turn = (turn + spin * CGFloat(dt) * 3.5).truncatingRemainder(dividingBy: 2 * .pi)  // 33 turns a minute
        // from the first rise through zero, so the picture stands; it glides to the new sound
        if open > 0, look == .scope {
            let start = goes ? (0..<(Spectrum.size - 528)).first { heard[$0] <= 0 && heard[$0 + 1] > 0 } ?? 0 : 0
            let most = CGFloat(max(heard.reduce(0) { max($0, abs($1)) }, 0.02))
            let k = CGFloat(1 - exp(-dt / 0.02))
            for i in raw.indices {
                raw[i] +=
                    ((goes ? CGFloat(heard[start + i * 4]) / most : demo ? Equalizer.tone(i, time) : 0) - raw[i]) * k
            }
        }
        if open > 0, look == .ridges {
            aged += CGFloat(dt) / Equalizer.age
            if aged >= 1 {
                aged = min(aged - 1, 1)
                oldHead = (oldHead - 1 + old.count) % old.count
            }
            for i in bars.indices { old[oldHead][i] = CGFloat(bars[i].at) }
        }
        told += CGFloat(dt)
        if goes, told > 0.1 {
            told = 0
            tell()
        }
        draw()
    }
    /// The part played, in half points: most frames change nothing.
    func tell() {
        let s = progress()
        if full.isHidden != (s == nil) { full.isHidden = s == nil }  // a place nobody knows: the line alone
        let p = (min(max(s ?? 1, 0), 1) * Equalizer.width * 2).rounded() / (Equalizer.width * 2)
        guard p != part else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        part = p
        full.frame = CGRect(x: 0, y: 0, width: Equalizer.width * p, height: 4)
        paint?.colour(colours, inkColour.withAlphaComponent(0.3), part: p)
        for (i, l) in tall.enumerated() {
            let o: Float = p == 1 || (CGFloat(i) * Equalizer.pitch + 2.5) / Equalizer.width <= p ? 1 : 0.35
            if l.opacity != o { l.opacity = o }
        }
        if !mirrorBars.isEmpty {
            let dim = inkColour.withAlphaComponent(0.3).cgColor
            let n = CGFloat(mirrorBars.count)
            for (i, l) in mirrorBars.enumerated() {
                let col = p == 1 || (CGFloat(i) + 0.5) / n <= p ? mirrorLit[i] : dim
                if l.backgroundColor != col { l.backgroundColor = col }
            }
        }
    }
    private func draw() {
        var txOpen = false
        func ensureTx() {
            if !txOpen {
                txOpen = true
                CATransaction.begin()
                CATransaction.setDisableActions(true)
            }
        }
        defer { if txOpen { CATransaction.commit() } }
        func size(_ l: CALayer, _ v: CGFloat, _ full: CGFloat, _ least: CGFloat) {
            let h = max((v * full * 2).rounded() / 2, least)
            guard l.bounds.height != h else { return }  // a bar that stands costs nothing
            ensureTx()
            l.bounds.size.height = h
            l.contentsRect = CGRect(x: 0, y: 0, width: 1, height: h / full)
        }
        if open > 0, !mirrorBars.isEmpty {
            let n = bars.count
            let mid = Equalizer.height / 2
            let many = mirrorBars.count
            for i in 0..<many {
                let x = CGFloat(i) / CGFloat(many - 1)
                let f = min(max(x, 0), 1) * CGFloat(n - 1)
                let idx = min(Int(f), n - 2)
                let k = f - CGFloat(idx)
                let s = k * k * (3 - 2 * k)
                let level = CGFloat(bars[idx].at) + (CGFloat(bars[idx + 1].at) - CGFloat(bars[idx].at)) * s
                let a = max(level * (mid - 1.5), 0.01)
                let h = max(((2 * a + 3) * 2).rounded() / 2, 3)
                let l = mirrorBars[i]
                if l.bounds.height != h {
                    ensureTx()
                    l.bounds.size.height = h
                }
            }
        } else if open > 0, let p = paint {
            ensureTx()
            for i in bars.indices {
                vBuf[i] = CGFloat(bars[i].at)
                peakBuf[i] = CGFloat(bars[i].peak)
            }
            if look == .ridges {
                for k in old.indices {
                    let srcIdx = (oldHead + k) % old.count
                    for i in 0..<Spectrum.bands { oldOrdered[k][i] = old[srcIdx][i] }
                }
            }
            let all = lookPaths(
                look, Equalizer.width, Equalizer.height, v: vBuf,
                peak: peakBuf, raw: raw, t: time, old: look == .ridges ? oldOrdered : old, step: aged)
            for (i, s) in p.strands.enumerated() {
                s.path = all[i]
                if look == .ridges {
                    s.opacity =
                        i == 0 ? 1 : Float(max(1 - (CGFloat(i) - 1 + aged) / CGFloat(p.strands.count - 1), 0)) * 0.85
                }
            }
        } else if open > 0 {
            // whole lamps, one after the other; the loudest of the last moment stays lit by itself and
            // comes down lamp by lamp
            let many = Equalizer.height / Equalizer.lamp
            for i in bars.indices {
                size(tall[i], (CGFloat(bars[i].at) * many).rounded() / many, Equalizer.height, 0)
                let k = (CGFloat(bars[i].peak) * many).rounded() - 1
                let o: Float = k < 0 ? 0 : tall[i].opacity
                if k >= 0, caps[i].position.y != k * Equalizer.lamp {
                    ensureTx()
                    caps[i].position.y = k * Equalizer.lamp
                    caps[i].contentsRect.origin.y = k / many
                }
                if caps[i].opacity != o {
                    ensureTx()
                    caps[i].opacity = o
                }
            }
        }
        func mean(_ a: Int, _ b: Int) -> CGFloat { CGFloat(bars[a..<b].reduce(0) { $0 + $1.at }) / CGFloat(b - a) }
        let on = Equalizer.isOn
        let bass = mean(0, 8)
        if smallLook == .record, on {  // the beat lifts it a little; into the card it comes upright
            let rawA = (turn > .pi ? turn - 2 * .pi : turn) * max(0, 1 - open * 2)
            let rawK = 1 + 0.07 * bass * max(0, 1 - open * 4)
            let a = (rawA * 200).rounded() / 200
            let k = (rawK * 200).rounded() / 200
            if a != lastDiscAngle || k != lastDiscScale {
                ensureTx()
                lastDiscAngle = a
                lastDiscScale = k
                disc.transform = CATransform3DScale(CATransform3DMakeRotation(-a, 0, 0, 1), k, k, 1)
            }
        } else if !CATransform3DIsIdentity(disc.transform) {
            ensureTx()
            lastDiscAngle = .nan
            lastDiscScale = .nan
            disc.transform = CATransform3DIdentity
        }
        func low(_ all: [CALayer]) {
            for (i, l) in all.enumerated() {
                let i = i % 5
                size(l, mean(i * bars.count / 5, (i + 1) * bars.count / 5), 14, 2.5)
            }
        }
        if open > 0 { low(rowBars) }
        guard open < 1 else { return }
        low(small)
        guard let p = smallPaint else { return }
        // the ring starts at the top and runs with the clock: the part played, or all of it; the bass makes
        // it wide
        if smallLook == .halo {
            let rect = CGRect(
                x: disc.position.x - disc.bounds.width / 2, y: disc.position.y - disc.bounds.height / 2,
                width: disc.bounds.width, height: disc.bounds.height
            ).insetBy(dx: -3, dy: -3)
            let rad = disc.cornerRadius + 3
            let strokeW = ((1.25 + 2 * bass) * 8).rounded() / 8
            let end = part < 0 ? 1 : part
            if rect != lastHaloRect || rad != lastHaloRadius {
                ensureTx()
                lastHaloRect = rect
                lastHaloRadius = rad
                let path = Equalizer.ring(rect, rad)
                for (i, s) in p.strands.enumerated() {
                    s.path = path
                    s.lineWidth = i == 1 ? strokeW : 1.25
                }
                lastHaloWidth = strokeW
            } else if strokeW != lastHaloWidth {
                ensureTx()
                lastHaloWidth = strokeW
                p.strands[1].lineWidth = strokeW
            }
            if end != lastHaloStrokeEnd {
                ensureTx()
                lastHaloStrokeEnd = end
                p.strands[1].strokeEnd = end
            }
        } else {  // a tide: two waves, as high as the sound is loud
            let w = glassSize.width
            guard w > 0 else { return }
            ensureTx()
            let loud = mean(0, bars.count)
            for (i, s) in p.strands.enumerated() {
                let k = CGFloat(i)
                let q = CGMutablePath()
                q.move(to: .zero)
                for j in 0...40 {
                    let x = CGFloat(j) / 40 * w
                    q.addLine(
                        to: CGPoint(
                            x: x,
                            y: 3 + loud * 17 * (1.2 - 0.25 * k) + (1 + 3 * bass)
                                * sin(x / (34 + 13 * k) * 2 * .pi - time * (2.6 + 1.3 * k) * (i == 0 ? -1 : 1))))
                }
                q.addLine(to: CGPoint(x: w, y: 0))
                q.closeSubpath()
                s.path = q
            }
        }
    }
    /// A rounded square from the middle of its top, with the clock.
    static func ring(_ r: CGRect, _ c: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.midX, y: r.maxY))
        for (a, b) in [
            (CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.maxX, y: r.minY)),
            (CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.minY)),
            (CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.minX, y: r.maxY)),
            (CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY)),
        ] { p.addArc(tangent1End: a, tangent2End: b, radius: c) }
        p.closeSubpath()
        return p
    }
    /// A song that is none, for the pictures in Settings: no sound is taken for them. They stand, and play
    /// while you point at one.
    static func sample(_ i: Int, _ t: CGFloat) -> Float {
        let x = CGFloat(i)
        let beat = 0.6 + 0.4 * exp(-4 * (t * 2).truncatingRemainder(dividingBy: 1))
        return Float(
            min(
                max(
                    (1.05 - x / 55) * beat * (0.66 + 0.34 * sin(x * 0.9 + t * 5)) * (0.8 + 0.2 * sin(x * 2.3 - t * 3)),
                    0.06), 1))
    }
    static func tone(_ i: Int, _ t: CGFloat) -> CGFloat {
        let x = CGFloat(i) / 10
        return (0.62 * sin(x) + 0.3 * sin(x * 2.7 + t * 4)) * (0.8 + 0.2 * sin(t * 6))
    }
    func sample(_ l: Look, _ s: SmallLook, _ c: [NSColor]) {
        cover = c
        dress(l, s, Inks(rawValue: Settings.shared.string(.eqColours)) ?? .classic)
    }
    func play(_ on: Bool) {
        if !on { pose() }
        demo = on
    }
    func pose() {
        time = 0.5
        turn = 0.6
        aged = 0.4  // on a beat
        for i in bars.indices {
            bars[i].at = Equalizer.sample(i, time)
            bars[i].peak = min(bars[i].at + 0.1, 1)
        }
        for i in raw.indices { raw[i] = Equalizer.tone(i, time) }
        oldHead = 0
        for k in old.indices {
            for i in bars.indices { old[k][i] = CGFloat(Equalizer.sample(i, time - CGFloat(k) * Equalizer.age)) }
        }
        draw()
    }
}

#if HOOKS
    func eqCheck() {
        let s = Spectrum()
        var out = [Float](repeating: 0, count: Spectrum.bands)
        for hz in [110.0, 440, 3000] {
            s.levels(
                (0..<Spectrum.size).map { Float(0.2 * sin(2 * .pi * hz * Double($0) / Spectrum.rate)) }, 1.0 / 60,
                into: &out)
            let most = out.indices.max { out[$0] < out[$1] }!
            let bin = hz * Double(Spectrum.size) / Spectrum.rate
            assert(
                abs(Double(most) - Double(Spectrum.edges.lastIndex { $0 <= bin }!)) <= 1 && out[most] > 0.95,
                "a tone of \(hz) Hz stands in its own bar, not \(most)")
            assert(out.filter { $0 > 0.5 }.count < 12, "and not in all of them")
        }
        s.levels([Float](repeating: 0, count: Spectrum.size), 1.0 / 60, into: &out)
        assert(out.allSatisfy { $0 == 0 }, "silence: no bars")
        var b = Bar()
        for _ in 0..<12 { b.step(1, 1.0 / 60) }
        assert(b.at > 0.99, "up in 0.2 s")
        var was = b.peak
        for i in 0..<120 {
            b.step(0, 1.0 / 60)
            assert(b.peak >= b.at && b.peak <= was, "the mark is never under its bar and only falls")
            if i == 15 { assert(b.peak > 0.99, "it waits first") }
            was = b.peak
        }
        assert(b.at == 0 && b.peak == 0, "all down 2 s after the sound: the clock can stop")
        let box = CGRect(x: -0.1, y: -0.1, width: Equalizer.width + 0.2, height: Equalizer.height + 0.2)
        let n = Spectrum.bands
        for look in Look.allCases {
            for v in [0, 0.5, 1] as [CGFloat] {
                for t in [0, 0.13, 7.7] as [CGFloat] {
                    let all = [CGFloat](repeating: v, count: n)
                    let p = lookPaths(
                        look, Equalizer.width, Equalizer.height, v: all, peak: all,
                        raw: [CGFloat](repeating: v, count: 132), t: t,
                        old: [[CGFloat]](repeating: all, count: Look.ridges.strands.count), step: 0.9)
                    assert(p.count == look.strands.count, "\(look): a path for each strand")
                    for (q, k) in zip(p, look.strands) where !q.isEmpty {
                        let r = q.boundingBoxOfPath.insetBy(
                            dx: look == .mirror ? -k.width / 2 + 2 : 0, dy: -k.width / 2)
                        assert(
                            r.minY.isFinite && box.contains(CGRect(x: box.minX, y: r.minY, width: 1, height: r.height))
                                && r.minX >= -0.1 && r.maxX <= Equalizer.width + 0.1,
                            "\(look) at \(v): inside its place, \(r)")
                    }
                }
            }
        }
        // an icon in one colour on black: that colour, readable on both glasses
        for (c, hue) in [((1.0, 0.0, 0.1), 0.98), ((0.1, 0.8, 0.35), 0.39)] as [((CGFloat, CGFloat, CGFloat), CGFloat)]
        {
            let g = CGContext(
                data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            g.setFillColor(CGColor(gray: 0, alpha: 1))
            g.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            g.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
            g.fill(CGRect(x: 8, y: 8, width: 16, height: 16))
            for light in [false, true] {
                let all = coverColours(g.makeImage()!, light: light)
                let d = abs(all[0].hueComponent - hue)
                assert(
                    all.count == 3 && min(d, 1 - d) < 0.05
                        && all.allSatisfy { contrast($0, 1, on: Tokens.solid(light: light)) >= 3 },
                    "the cover's own colour, \(all[0])")
            }
        }
        assert(
            clockText(3725) == "1:02:05" && clockText(84) == "1:24" && clockText(0) == "0:00",
            "the times beside the keys")
        assert(
            Equalizer.ring(CGRect(x: 0, y: 0, width: 30, height: 30), 9).boundingBoxOfPath
                == CGRect(x: 0, y: 0, width: 30, height: 30), "the ring goes around the cover")
    }
#endif
