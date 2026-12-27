// Meter: View > Show Frame Rate, a box at the top right with the frame rate at each step from Chrome to your eyes.
// Off at each start: its look at your screen is one more capture.
import AppKit
import ScreenCaptureKit

extension CanvasView {
    /// A point of the view in CG's screen points.
    func cgPoint(_ p: CGPoint) -> CGPoint {
        guard let w = window else { return .zero }
        let s = w.convertPoint(toScreen: convert(p, to: nil))
        return CGPoint(x: s.x, y: mainTop() - s.y)
    }
    @objc func toggleMeter() {
        if let b = fpsBox {
            sink(b, Tokens.panelClose)
            fpsBox = nil
            fpsText = []
            fpsLows = []
            settled = false
            NativeMeter.shared.stop()
            return log("meter: off")
        }
        guard Settings.shared.bool(.debugMode) else {
            return log("meter: refused while Debug Mode is off")
        }
        // As wide as the widest numbers, so it does not move as they change: what happens at each step, a
        // divider, what to look out for.
        let words = (1...2).map { _ in textLabel("", Tokens.caption, ink) }
        let widest = [
            fpsLine([
                (Copy.Meter.chrome, "120", nil), (Copy.Meter.canvas, "120", nil), (Copy.Meter.display, "120", nil),
            ]),
            fpsLine([(Copy.Meter.low, "120", nil), (Copy.Meter.gap, "999 ms", nil), (Copy.Meter.delay, "99 ms", nil)]),
        ]
        let ws = zip(words, widest).map { l, t -> CGFloat in
            l.attributedStringValue = t
            return l.fittingSize.width.rounded(.up)
        }
        let w = 14 + ws[0] + 25 + ws[1] + 14
        let (box, content) = glass(NSSize(width: w, height: 28), radius: 14)
        let line = NSBox(frame: NSRect(x: 14 + ws[0] + 12, y: 8, width: 1, height: 12))
        line.boxType = .separator
        content.addSubview(line)
        for (l, (x, w)) in zip(words, [(14, ws[0]), (14 + ws[0] + 25, ws[1])]) {
            l.frame = NSRect(x: x, y: 7, width: w, height: 14)
            content.addSubview(l)
        }
        box.toolTip = Copy.Meter.tip
        fpsBox = box
        placeMeter()
        addSubview(box)
        rise(box)
        fpsText = words
        settled = false  // the mini player makes room
        // Your whole canvas but the strip with this box. ponytail: the rectangle of now; turn it off and on
        // after you move the canvas to another screen
        if window != nil, bounds.width > 0, bounds.height > 44 {
            let top = cgPoint(CGPoint(x: 0, y: bounds.height))
            NativeMeter.shared.start(
                CGRect(x: top.x, y: top.y + 44, width: bounds.width, height: bounds.height - 44), label: "")
        }
        log("meter: on")
        fpsShow(chrome: 0, canvas: 0, delay: nil)
    }
    /// At the top right; in focus mode Chrome's own buttons are there, so it is at the bottom right, above the
    /// map when that shows.
    func placeMeter() {
        guard let b = fpsBox else { return }
        let full = immersed
        let at = NSPoint(
            x: bounds.width - b.frame.width - 16,
            y: full ? (barsUp ? (map?.frame.maxY ?? 4) + 12 : 16) : bounds.height - 28 - 12)
        b.autoresizingMask = [.minXMargin, full ? .maxYMargin : .minYMargin]
        if b.frame.origin != at { b.setFrameOrigin(at) }
    }
    /// The names quiet, the numbers strong, each in a column as wide as 3 digits.
    private func fpsLine(_ parts: [(String, String, NSColor?)]) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let s = NSMutableAttributedString()
        for (name, value, c) in parts {
            s.append(
                NSAttributedString(
                    string: (s.length > 0 ? "   " : "") + name + " ",
                    attributes: [.font: font, .foregroundColor: ink.withAlphaComponent(Tokens.inkSecondary)]))
            s.append(
                NSAttributedString(
                    string: value + String(repeating: "\u{2007}", count: max(0, 3 - value.count)),
                    // a figure space is as wide as a digit
                    attributes: [.font: font, .foregroundColor: c ?? ink.withAlphaComponent(Tokens.inkPrimary)]))
        }
        return s
    }
    /// Once a second (report). chrome: new pictures Chrome drew on the hidden display; canvas: those this app
    /// put on its canvas; the display's: those the window server showed on your screen.
    func fpsShow(chrome: Int, canvas: Int, delay: Double?) {
        guard let box = fpsBox, fpsText.count >= 2 else { return }
        let d = NativeMeter.shared.take()
        let gap = Double(d.longest + 1) * NativeMeter.shared.currentPeriod
        // the last 10 seconds in which the page really moved
        if chrome > 60 { fpsLows = (fpsLows + [d.new]).suffix(10) }
        // the fault to look for: Chrome draws them, your screen does not show them
        let bad = chrome > 60 && Double(d.new) < Double(chrome) * 0.8
        fpsText[0].attributedStringValue = fpsLine([
            (Copy.Meter.chrome, "\(chrome)", nil), (Copy.Meter.canvas, "\(canvas)", nil),
            (Copy.Meter.display, "\(d.new)", bad ? .systemRed : nil),
        ])
        fpsText[1].attributedStringValue = fpsLine([
            (Copy.Meter.low, fpsLows.min().map(String.init) ?? "\u{2013}", nil),
            (Copy.Meter.gap, d.new > 1 ? "\(Int(gap)) ms" : "\u{2013}", nil),
            (Copy.Meter.delay, delay.map { "\(Int($0.rounded())) ms" } ?? "\u{2013}", nil),
        ])
        let l = fpsText[1]
        l.sizeToFit()
        // on the right margin: "9 ms" is shorter than "999 ms"
        l.setFrameOrigin(NSPoint(x: box.bounds.width - 14 - l.frame.width, y: l.frame.minY))
        if d.new > 1 {
            log(
                "meter: chrome=\(chrome) canvas=\(canvas) display=\(d.new) idle=\(d.idle) unseen=\(d.skipped) gap=\(Int(gap))ms delay=\(delay.map { String(format: "%.1f", $0) } ?? "-")ms"
            )
        }
    }
}

let headDir = {
    let a = CommandLine.arguments
    return a.firstIndex(of: "--head").flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
}()
let headWatch = headDir != nil  // --head <folder for pictures>
/// Tests only. On a page with a still header: in how many pictures the header changed, and where its lower edge lay
/// (pixels of the picture).
struct HeadWatch {
    private var was: [UInt32] = [], n = 0, changed = 0, moved = 0, lo = Int.max, hi = -1, at = 0.0,
        places: [String] = [], saved = 0, old: Data?
    mutating func look(_ s: IOSurface, _ what: String, place: String = "") {
        let w = s.width
        let h = s.height
        let row = s.bytesPerRow
        // full size, 2 pixels a point: the window from its top, or the strip of your screen over it
        guard w > 1000, h >= 118, row >= w * 4,
            s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241 || s.bytesPerElement == 4,
            let pixels = s.lockedPixels()
        else { return }
        defer { s.unlock(options: .readOnly, seed: nil) }
        let p = UnsafeRawPointer(pixels)
        var px: [UInt32] = []
        px.reserveCapacity(20000)
        for y in stride(from: 10, to: 88, by: 3) {
            for x in stride(from: w / 10, to: w * 98 / 100, by: 5) {
                px.append(p.loadUnaligned(fromByteOffset: y * row + x * 4, as: UInt32.self))
            }
        }
        let x = min(w - 1, w * 995 / 1000)
        let c = { (y: Int) in p.loadUnaligned(fromByteOffset: y * row + x * 4, as: UInt32.self) }
        let top = c(41)
        let far = { (a: UInt32, b: UInt32) in
            (0..<3).reduce(0) { $0 + abs(Int(a >> (UInt32($1) * 8) & 255) - Int(b >> (UInt32($1) * 8) & 255)) } > 30
        }
        if let e = (41..<118).first(where: { far(c($0), top) }) {
            lo = min(lo, e)
            hi = max(hi, e)
        }
        // moved: over 2% of the points look different to the eye. A button lit under the pointer is less; a
        // fade by 1 or 2 levels of 765 is only "changed".
        let differs = !was.isEmpty && was != px
        let jumped = differs && zip(was, px).reduce(0) { $0 + (far($1.0, $1.1) ? 1 : 0) } > px.count / 50
        n += 1
        if differs { changed += 1 }
        if jumped { moved += 1 }
        // your screen: the last picture before a change and the first after it, as files
        if place.isEmpty, saved < 12 {
            let now = Data(bytes: p, count: row * 118)
            if jumped, let old {
                for d in [old, now] {
                    HeadWatch.save(d, w, row, saved)
                    saved += 1
                }
            }
            old = now
        }
        was = px
        if !place.isEmpty, !places.contains(place), places.count < 4 { places.append(place) }
        let now = CACurrentMediaTime()
        if at == 0 { at = now }
        guard now - at >= 1 else { return }
        log(
            "header: \(what), \(n) pictures, changed \(changed), moved \(moved), lower edge \(hi < 0 ? "not found" : "\(lo) to \(hi)")\(places.isEmpty ? "" : ", placed \(places.joined(separator: " | "))")"
        )
        n = 0
        changed = 0
        moved = 0
        lo = .max
        hi = -1
        at = now
        places = []
    }
    private static func save(_ d: Data, _ w: Int, _ row: Int, _ n: Int) {
        DispatchQueue.global(qos: .utility).async {
            guard let dir = headDir, let from = CGDataProvider(data: d as CFData),
                let i = CGImage(
                    width: w, height: 118, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(
                        rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                    provider: from, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { return }
            try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: "\(dir)/head-\(String(format: "%02d", n)).png"))
        }
    }
}

/// Counts what the window server really showed in a rectangle of your screen, as Tile counts a part of the stage:
/// new, idle and not sent frames, and the longest stretch with no new picture.
final class NativeMeter: NSObject, SCStreamOutput {
    static let shared = NativeMeter()
    private static let meterQueue = DispatchQueue(label: "native.meter")
    var stream: SCStream?, timer: Timer?, period = 1000.0 / 120
    let lock = NSLock()
    var complete = 0, idle = 0, skipped = 0, stretch = 0, longest = 0, last: UInt64 = 0, label = "native"
    private var head = HeadWatch()
    var currentPeriod: Double {
        lock.lock()
        defer { lock.unlock() }
        return period
    }

    var run = 0  // under Tile.lock: a stream that comes after stop is never started
    func start(_ rect: CGRect, label: String = "native") {
        stop()  // do=meter on after do=native on: one stream only, or the counts double
        guard rect.width > 0, rect.height > 0 else { return }
        Tile.lock.lock()
        let mine = run
        Tile.lock.unlock()
        self.label = label
        lock.lock()
        last = 0
        stretch = 0
        complete = 0
        idle = 0
        skipped = 0
        longest = 0
        lock.unlock()  // The first native row once held the canvas meter's last 0.46 s (170 frames in 1 s).
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] c, _ in
            guard let self else { return }
            guard
                let d = c?.displays.first(where: {
                    CGDisplayBounds($0.displayID).contains(CGPoint(x: rect.midX, y: rect.midY))
                })
            else { return log("native: no display there") }
            let cfg = SCStreamConfiguration()
            // Half size, not 2x: new or idle comes from the window server's damage, not from the
            // pixels, and a 2x meter is a second 726 Mpx/s stream beside the tile's 826 Mpx/s.
            // ponytail: if a still page reads new frames, go back to 2x.
            cfg.width = max(64, Int(rect.width / 2))
            cfg.height = max(64, Int(rect.height / 2))
            if headWatch {
                cfg.width = max(64, Int(rect.width * 2))
                cfg.height = max(64, Int(rect.height * 2))
            }
            cfg.sourceRect = rect.offsetBy(
                dx: -CGDisplayBounds(d.displayID).minX, dy: -CGDisplayBounds(d.displayID).minY)
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Tile.gate(120)))
            cfg.queueDepth = 3
            cfg.showsCursor = false
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            let hz = CGDisplayCopyDisplayMode(d.displayID)?.refreshRate ?? 0
            let periodMs = 1000.0 / (hz > 0 ? hz.rounded() : 120)  // a ProMotion screen may say 0
            self.lock.lock()
            self.period = periodMs
            self.lock.unlock()
            let s = SCStream(
                filter: SCContentFilter(display: d, excludingWindows: []), configuration: cfg, delegate: nil)
            try? s.addStreamOutput(self, type: .screen, sampleHandlerQueue: NativeMeter.meterQueue)
            // with the tiles' starts and stops, in order: a stop comes after its start, and a quit
            // waits for both (applicationWillTerminate)
            Tile.setup.async {
                Tile.lock.lock()
                let ok = !Tile.quitting && mine == self.run
                if ok { self.stream = s }
                Tile.lock.unlock()
                guard ok else {
                    try? s.removeStreamOutput(self, type: .screen)
                    return
                }
                let up = DispatchSemaphore(value: 0)
                s.startCapture { e in
                    if let e {
                        log("native: capture error \(e.localizedDescription)")
                        Tile.lock.lock()
                        if self.stream === s { self.stream = nil }
                        Tile.lock.unlock()
                        try? s.removeStreamOutput(self, type: .screen)
                    }
                    up.signal()
                }
                _ = up.wait(timeout: .now() + 1)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // the frame-rate box takes the counts itself (take)
                Tile.lock.lock()
                let stillMine = mine == self.run
                Tile.lock.unlock()
                guard stillMine, !label.isEmpty else { return }
                self.timer?.invalidate()
                self.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    let n = self.take()
                    let p = self.currentPeriod
                    log(
                        "\(label): [screen frames: \(n.new) new, \(n.idle) idle, \(n.skipped) not sent; longest stretch without a new picture \(n.longest)] at \(Int(1000 / p)) Hz"
                    )
                }
            }
        }
    }
    /// The counts since the last take.
    func take() -> (new: Int, idle: Int, skipped: Int, longest: Int) {
        lock.lock()
        defer {
            complete = 0
            idle = 0
            skipped = 0
            longest = 0
            lock.unlock()
        }
        return (complete, idle, skipped, longest)
    }
    func stop() {
        timer?.invalidate()
        timer = nil
        Tile.lock.lock()
        run += 1
        let s = stream
        stream = nil
        Tile.lock.unlock()
        if let s { Tile.setup.async { Tile.end(s, output: self) } }
    }

    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard
            let a =
                (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?
                .first,
            let raw = a[.status] as? Int, let st = SCFrameStatus(rawValue: raw), st == .complete || st == .idle,
            let t = (a[.displayTime] as? NSNumber)?.uint64Value
        else { return }
        lock.lock()
        defer { lock.unlock() }
        guard t > last else { return }
        if last > 0 {
            let gap = Double(t - last) / Double(Tile.second) * 1000
            if gap > period * 1.5 {
                let k = Int((gap / period).rounded()) - 1
                skipped += k
                stretch += k
            }
        }
        last = t
        if headWatch, st == .complete,
            let s = CMSampleBufferGetImageBuffer(sb).flatMap({ CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() })
        {
            head.look(unsafeBitCast(s, to: IOSurface.self), "on your screen")
        }
        if st == .complete {
            complete += 1
            longest = max(longest, stretch)
            stretch = 0
        } else {
            idle += 1
            stretch += 1
        }
    }
}
