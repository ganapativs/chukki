// Sizes: how big a window is, two ways. Presets (Desktop, Tablet, Mobile): the real Chrome window gets that size
// and the page lays itself out again. This is not a device emulation: no phone user agent, no touch. Chrome keeps
// its own smallest size. Dragging a corner: your scale of the tile (Tile.zoom), kept with the places, not a Chrome
// resize. Fill Screen fills the available space; where that is not possible it places the windows properly without
// resizing them.
import AppKit
import CoreVideo
import IOSurface

/// The size presets of the strip's Window Size menu, in points. Each is cut to the stage's place (CanvasView.tileSize).
let sizePresets: [(name: String, size: CGSize)] = [
    (Copy.Strip.desktop, CGSize(width: 1680, height: 1050)), (Copy.Strip.laptop, CGSize(width: 1280, height: 800)),
    (Copy.Strip.tablet, CGSize(width: 820, height: 1180)), (Copy.Strip.mobile, CGSize(width: 390, height: 844)),
]

/// Fill Screen's plan: rects (y down from the room's top-left, the strip of `header` above each) for windows of
/// real `sizes` in `room`, `gap` apart. Tries every split into even rows and, with `big`, that window left at full
/// height with the rest in a column; the plan covering most of the room wins; no window grows past its real size.
/// nil: a window would get under `least` of its size.
func fillPlan(_ sizes: [CGSize], in room: CGSize, gap: CGFloat, header: CGFloat, big: Int? = nil, least: CGFloat = 0.2)
    -> [CGRect]?
{
    let n = sizes.count
    let W = room.width
    let H = room.height
    guard n > 0, W > 0, H > 0 else { return nil }
    var best: (rects: [CGRect], cover: CGFloat)?
    func offer(_ r: [CGRect]) {
        guard r.count == n, zip(r, sizes).allSatisfy({ $0.width >= max($1.width * least - 0.5, 1) && $0.height >= 1 })
        else { return }
        let c = r.reduce(0) { $0 + $1.width * $1.height } / (W * H)
        if c > (best?.cover ?? 0) + 0.001 { best = (r, c) }
    }
    for rows in 1...n {  // rows as even as can be: the first ones get one more
        let base = n / rows
        let extra = n % rows
        var groups: [[Int]] = []
        var i = 0
        for k in 0..<rows {
            let c = base + (k < extra ? 1 : 0)
            groups.append(Array(i..<i + c))
            i += c
        }
        // Each row shares one height (aligned tops and bottoms); cap per row at its shortest member and
        // redistribute any spare vertical room to uncapped rows so one short row never wastes screen height.
        var hs = groups.map { g in
            (W - gap * CGFloat(g.count - 1)) / g.reduce(0) { $0 + sizes[$1].width / sizes[$1].height }
        }
        let free = H - CGFloat(rows) * header - gap * CGFloat(rows - 1)
        let rowCaps = groups.map { g in g.map { sizes[$0].height }.min() ?? 1 }
        let sum = hs.reduce(0, +)
        if sum > free { hs = hs.map { $0 * free / sum } }
        hs = zip(hs, rowCaps).map { min($0, $1) }
        var spare = free - hs.reduce(0, +)
        if spare > 1 {
            let rowMax = groups.enumerated().map { i, g in
                let wCap =
                    (W - gap * CGFloat(g.count - 1))
                    / g.reduce(0) { $0 + sizes[$1].width / sizes[$1].height }
                return min(rowCaps[i], wCap)
            }
            for _ in 0..<rows {
                let uncapped = (0..<rows).filter { hs[$0] + 0.5 < rowMax[$0] }
                guard !uncapped.isEmpty else { break }
                let roomSum = uncapped.reduce(CGFloat(0)) { $0 + max(0, rowMax[$1] - hs[$1]) }
                guard roomSum > 0.5 else { break }
                let give = min(spare, roomSum)
                for i in uncapped {
                    let head = max(0, rowMax[i] - hs[i])
                    hs[i] += give * (head / roomSum)
                }
                spare -= give
                if spare <= 1 { break }
            }
        }
        let total = hs.reduce(0, +) + CGFloat(rows) * header + gap * CGFloat(rows - 1)
        var y = (H - total) / 2
        var out = [CGRect](repeating: .zero, count: n)
        for (g, h) in zip(groups, hs) {
            let ws = g.map { (h * sizes[$0].width / sizes[$0].height).rounded() }
            let rw = ws.reduce(0, +) + gap * CGFloat(g.count - 1)
            var x = (W - rw) / 2
            y += header
            for (j, w) in zip(g, ws) {
                out[j] = CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h.rounded())
                x += w + gap
            }
            y += h + gap
        }
        offer(out)
    }
    if let b = big, n >= 2, n <= 4 {  // one window big on the left, the rest in a column at its right
        let rest = (0..<n).filter { $0 != b }
        let m = CGFloat(rest.count)
        var hb = H - header
        var hr = (H - m * header - gap * (m - 1)) / m
        let wb = { hb * sizes[b].width / sizes[b].height }
        let wc = { rest.map { hr * sizes[$0].width / sizes[$0].height }.max()! }
        if wb() + gap + wc() > W {
            let f = (W - gap) / (wb() + wc())
            hb *= f
            hr *= f
        }
        hb = min(hb, sizes[b].height)
        hr = min(hr, rest.map { sizes[$0].height }.min()!)
        let x0 = ((W - wb() - gap - wc()) / 2).rounded()
        var out = [CGRect](repeating: .zero, count: n)
        out[b] = CGRect(
            x: x0, y: ((H - hb - header) / 2 + header).rounded(), width: wb().rounded(), height: hb.rounded())
        let colH = m * (hr + header) + gap * (m - 1)
        var y = (H - colH) / 2
        for j in rest {
            y += header
            out[j] = CGRect(
                x: (x0 + wb() + gap).rounded(), y: y.rounded(),
                width: (hr * sizes[j].width / sizes[j].height).rounded(), height: hr.rounded())
            y += hr + gap
        }
        offer(out)
    }
    return best?.rects
}

/// A picture of `w` x `h` pixels is of the stream's size `px`: 2 pixels of give (Tile.grown uses it too).
func pictureFits(_ w: Int, _ h: Int, _ px: (w: Int, h: Int)) -> Bool { abs(w - px.w) <= 2 && abs(h - px.h) <= 2 }

/// A layer's picture as it is, at its full size, for the way into and out of focus. An IOSurface is copied into
/// another one (31 MB for a whole screen, about 3 ms: not on the main thread), so the layer takes it with no upload in
/// the frame that shows it. It was cut down to 1280 pixels before and stretched over a screen of 3456: the blur you
/// saw in some zooms.
func copyPicture(_ picture: Any?, contentsRect r: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> (Any, Int, Int)?
{
    guard let s = picture as? IOSurface else {
        return snapshotSurface(picture, contentsRect: r, maxDim: .greatestFiniteMagnitude).map {
            ($0, $0.width, $0.height)
        }
    }
    guard s.width > 0, s.height > 0, s.pixelFormat == kCVPixelFormatType_32BGRA else { return nil }
    let cut = CGRect(
        x: (r.minX * CGFloat(s.width)).rounded(), y: ((1 - r.maxY) * CGFloat(s.height)).rounded(),
        width: (r.width * CGFloat(s.width)).rounded(), height: (r.height * CGFloat(s.height)).rounded()
    ).intersection(CGRect(x: 0, y: 0, width: s.width, height: s.height))
    guard cut.width >= 1, cut.height >= 1,
        let to = IOSurface(properties: [
            .width: Int(cut.width), .height: Int(cut.height), .bytesPerElement: 4, .pixelFormat: s.pixelFormat,
        ]),
        let from = s.lockedPixels()
    else { return nil }
    defer { s.unlock(options: .readOnly, seed: nil) }
    guard s.bytesPerRow >= s.width * 4, to.lock(options: [], seed: nil) == kIOReturnSuccess else { return nil }
    for y in 0..<to.height {
        memcpy(
            to.baseAddress + y * to.bytesPerRow,
            from + (Int(cut.minY) + y) * s.bytesPerRow + Int(cut.minX) * 4, to.width * 4)
    }
    to.unlock(options: [], seed: nil)
    let ref = unsafeBitCast(s, to: IOSurfaceRef.self)
    if let space = IOSurfaceCopyValue(ref, kIOSurfaceColorSpace) {
        IOSurfaceSetValue(unsafeBitCast(to, to: IOSurfaceRef.self), kIOSurfaceColorSpace, space)
    }
    return (to, to.width, to.height)
}

private let snapSRGB = CGColorSpace(name: CGColorSpace.sRGB)!
private let snapP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? snapSRGB
private let snapBGRA = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

/// Reads the IOSurface's declared RGB color space when present so CoreGraphics skips gamut conversion during
/// downscaling, falling back to Display P3.
private func surfaceColorSpace(_ s: IOSurface) -> CGColorSpace {
    let ref = unsafeBitCast(s, to: IOSurfaceRef.self)
    if let val = IOSurfaceCopyValue(ref, kIOSurfaceColorSpace) {
        if CFGetTypeID(val) == CFStringGetTypeID(),
            let cs = CGColorSpace(name: unsafeBitCast(val, to: CFString.self)), cs.model == .rgb
        {
            return cs
        }
        if CFGetTypeID(val) == CFDataGetTypeID(),
            let cs = CGColorSpace(iccData: unsafeBitCast(val, to: CFData.self)), cs.model == .rgb
        {
            return cs
        }
    }
    return snapP3
}

/// Captures a bounded crisp CGImage snapshot from an IOSurface or CGImage (Saver.swift's small pictures).
/// Uses a zero-copy CGDataProvider wrap while the IOSurface is read-locked and draws into matching native
/// little-endian BGRA in the source color space so CoreGraphics skips both channel swizzles and gamut conversion.
func snapshotSurface(
    _ surface: Any?, contentsRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), maxDim: CGFloat = 1280
)
    -> CGImage?
{
    let fullRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    if !(surface is IOSurface), let cg = asCGImage(surface) {
        if contentsRect == fullRect, CGFloat(max(cg.width, cg.height)) <= maxDim { return cg }
        let iw = CGFloat(cg.width)
        let ih = CGFloat(cg.height)
        let crop = CGRect(
            x: (contentsRect.minX * iw).rounded(),
            y: ((1 - contentsRect.maxY) * ih).rounded(),
            width: max(1, (contentsRect.width * iw).rounded()),
            height: max(1, (contentsRect.height * ih).rounded())
        ).intersection(CGRect(x: 0, y: 0, width: iw, height: ih))
        guard !crop.isNull,
            let cropped = crop.width < iw - 1 || crop.height < ih - 1 ? cg.cropping(to: crop) : cg
        else { return nil }
        let scale = min(1, maxDim / CGFloat(max(cropped.width, cropped.height)))
        if scale >= 1 { return cropped }
        let dw = max(1, Int((CGFloat(cropped.width) * scale).rounded()))
        let dh = max(1, Int((CGFloat(cropped.height) * scale).rounded()))
        let dstSpace = (cropped.colorSpace?.model == .rgb ? cropped.colorSpace : nil) ?? snapP3
        // A row of the shrunk picture holds its pixels and nothing more (dw * 4, here and below). Left to
        // CoreGraphics, a row ends in spare bytes when the width is no multiple of 8, and the tile is drawn slanted.
        guard
            let dst = CGContext(
                data: nil, width: dw, height: dh, bitsPerComponent: 8, bytesPerRow: dw * 4,
                space: dstSpace, bitmapInfo: snapBGRA)
        else { return cropped }
        dst.interpolationQuality = .medium
        dst.draw(cropped, in: CGRect(x: 0, y: 0, width: dw, height: dh))
        return dst.makeImage() ?? cropped
    }
    guard let s = surface as? IOSurface else { return nil }
    let w = s.width
    let h = s.height
    guard w > 0, h > 0, s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241 else {
        return nil
    }
    guard let base = s.lockedPixels() else { return nil }
    defer { IOSurfaceUnlock(s, .readOnly, nil) }
    let bpr = IOSurfaceGetBytesPerRow(s)
    guard bpr >= w * 4, bpr * h > 0 else { return nil }
    let space = surfaceColorSpace(s)
    guard
        let provider = CGDataProvider(dataInfo: nil, data: base, size: bpr * h, releaseData: { _, _, _ in }),
        let wrapped = CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: snapBGRA),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { return nil }
    let iw = CGFloat(w)
    let ih = CGFloat(h)
    let crop = CGRect(
        x: (contentsRect.minX * iw).rounded(),
        y: ((1 - contentsRect.maxY) * ih).rounded(),
        width: max(1, (contentsRect.width * iw).rounded()),
        height: max(1, (contentsRect.height * ih).rounded())
    ).intersection(CGRect(x: 0, y: 0, width: iw, height: ih))
    guard !crop.isNull,
        let cropped = crop.width < iw - 1 || crop.height < ih - 1 ? wrapped.cropping(to: crop) : wrapped
    else { return nil }
    let scale = min(1, maxDim / CGFloat(max(cropped.width, cropped.height)))
    let dw = max(1, Int((CGFloat(cropped.width) * scale).rounded()))
    let dh = max(1, Int((CGFloat(cropped.height) * scale).rounded()))
    let bprOut = dw * 4
    let byteCount = bprOut * dh
    guard byteCount > 0, let rawBuf = calloc(1, byteCount) else { return nil }
    guard
        let dst = CGContext(
            data: rawBuf, width: dw, height: dh, bitsPerComponent: 8, bytesPerRow: bprOut,
            space: space, bitmapInfo: snapBGRA)
    else {
        free(rawBuf)
        return nil
    }
    dst.interpolationQuality = .medium
    dst.draw(cropped, in: CGRect(x: 0, y: 0, width: dw, height: dh))
    guard
        let outProvider = CGDataProvider(
            dataInfo: nil, data: rawBuf, size: byteCount,
            releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) })
    else {
        free(rawBuf)
        return nil
    }
    // Zero-copy ownership transfer: CGImage owns rawBuf via outProvider instead of copying out of CGContext.
    return CGImage(
        width: dw, height: dh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bprOut, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: snapBGRA),
        provider: outProvider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
}

/// Pure thread-safe IOSurface reflow probes callable from both capture queues (`Tile.swift`) and main thread.
enum SurfaceProbe {
    static func isGutterFrame(_ s: IOSurface, oldSize: CGSize, newSize: CGSize) -> Bool {
        guard newSize.width > oldSize.width * 1.25 || newSize.height > oldSize.height * 1.25 else { return false }
        let w = s.width
        let h = s.height
        guard w > 32, h > 32, newSize.width > 1, newSize.height > 1,
            s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241
        else { return false }
        guard let ptr = s.lockedPixels() else { return false }
        defer { IOSurfaceUnlock(s, .readOnly, nil) }
        let bpr = IOSurfaceGetBytesPerRow(s)
        guard bpr >= w * 4 else { return false }
        let sx = Double(w) / Double(newSize.width)
        let sy = Double(h) / Double(newSize.height)
        let wide = newSize.width > oldSize.width * 1.25
        let x0 = wide ? min(max(0, Int((oldSize.width + 24) * sx)), w - 2) : Int(Double(w) * 0.15)
        let x1 = wide ? min(max(x0 + 1, Int((newSize.width - 24) * sx)), w - 1) : Int(Double(w) * 0.85)
        let y0 = wide ? min(max(0, Int(120 * sy)), h - 2) : min(max(0, Int((oldSize.height + 24) * sy)), h - 2)
        let y1 =
            wide
            ? min(max(y0 + 1, Int((newSize.height - 60) * sy)), h - 1)
            : min(max(y0 + 1, Int((newSize.height - 24) * sy)), h - 1)
        guard x1 > x0, y1 > y0 else { return false }
        var minB: UInt8 = 255, maxB: UInt8 = 0
        var minG: UInt8 = 255, maxG: UInt8 = 0
        var minR: UInt8 = 255, maxR: UInt8 = 0
        for gy in 0..<4 {
            let py = y0 + (y1 - y0) * gy / 3
            let row = ptr + py * bpr
            for gx in 0..<4 {
                let px = x0 + (x1 - x0) * gx / 3
                let off = px * 4
                let b = row[off]
                let g = row[off + 1]
                let r = row[off + 2]
                if b < minB { minB = b }
                if b > maxB { maxB = b }
                if g < minG { minG = g }
                if g > maxG { maxG = g }
                if r < minR { minR = r }
                if r > maxR { maxR = r }
            }
        }
        return Int(maxR - minR) <= 3 && Int(maxG - minG) <= 3 && Int(maxB - minB) <= 3
    }

    /// The browser has the new, smaller size but has not laid the page out for it: the picture is the old one cut off, pixel
    /// for pixel. 32 rows of the page are compared; a video or a caret may differ in some. nil: the two have not the same
    /// scale.
    static func isOldLayout(_ s: IOSurface, _ old: IOSurface, oldSize: CGSize, newSize: CGSize) -> Bool? {
        guard newSize.width > 1, oldSize.width > 1, s.width > 128, s.height > 64, old.width >= s.width,
            s.pixelFormat == old.pixelFormat, s.bytesPerElement == 4,
            abs(CGFloat(old.width) / oldSize.width - CGFloat(s.width) / newSize.width) < 0.01,
            let a = s.lockedPixels()
        else { return nil }
        defer { s.unlock(options: .readOnly, seed: nil) }
        guard let b = old.lockedPixels() else { return nil }
        defer { old.unlock(options: .readOnly, seed: nil) }
        let h = min(s.height, old.height)
        let n = (s.width - 64) * 4  // the window's own edge is new
        let same = (0..<32).count { i in
            let y = h / 4 + h * 2 / 3 * i / 32
            return memcmp(a + y * s.bytesPerRow, b + y * old.bytesPerRow, n) == 0
        }
        return same >= 24
    }

    static func surfaceSignature(_ s: IOSurface) -> [UInt8] {
        let w = s.width
        let h = s.height
        guard w > 16, h > 16, s.pixelFormat == kCVPixelFormatType_32BGRA || s.pixelFormat == 0x4247_5241 else {
            return []
        }
        guard let ptr = s.lockedPixels() else { return [] }
        defer { IOSurfaceUnlock(s, .readOnly, nil) }
        let bpr = IOSurfaceGetBytesPerRow(s)
        guard bpr >= w * 4 else { return [] }
        var sig: [UInt8] = []
        sig.reserveCapacity(48)
        for gy in 0..<4 {
            let py = Int(Double(h) * (0.15 + 0.70 * Double(gy) / 3.0))
            let row = ptr + min(max(0, py), h - 1) * bpr
            for gx in 0..<4 {
                let px = Int(Double(w) * (0.15 + 0.70 * Double(gx) / 3.0))
                let off = min(max(0, px), w - 1) * 4
                sig.append(row[off + 2])
                sig.append(row[off + 1])
                sig.append(row[off])
            }
        }
        return sig
    }

    static func signatureDelta(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count, !a.isEmpty else { return 255 }
        var total = 0
        for i in a.indices { total += abs(Int(a[i]) - Int(b[i])) }
        return total / a.count
    }
}

/// Detects Chrome's pre-reflow gutter frame when expanding a narrow mobile/tablet window into desktop/Focus size:
/// the newly exposed right-hand region is a flat uniform void until Blink commits the wider layout.
func isGutterFrame(_ s: IOSurface, oldSize: CGSize, newSize: CGSize) -> Bool {
    SurfaceProbe.isGutterFrame(s, oldSize: oldSize, newSize: newSize)
}

/// Samples a compact 16-point RGB fingerprint across the window body to detect Blink's post-shrink reflow commit.
func surfaceSignature(_ s: IOSurface) -> [UInt8] {
    SurfaceProbe.surfaceSignature(s)
}

/// Mean per-channel RGB delta between two surface signatures.
func signatureDelta(_ a: [UInt8], _ b: [UInt8]) -> Int {
    SurfaceProbe.signatureDelta(a, b)
}

/// Per-tile coalesced AX resize state: guarantees at most 1 in-flight `axSet(size:)` per tile on `axQueue`
/// ("latest target wins") so live side-resize and rapid Split/Focus transitions never build an AX backlog.
private struct PendingAXResize {
    let ax: AXUIElement
    let pos: CGPoint
    let size: CGSize
    let want: CGSize
    let kind: Kind
    /// land: the size it keeps. side: its side is dragged (sideBy). half: the seam beside it moves, and its pictures say
    /// what size it has (Tile.room), so nobody asks.
    enum Kind { case land, side, half }
}
private let axResizeLock = NSLock()
private var axResizeInFlight = Set<CGWindowID>()
private var axResizeLatest: [CGWindowID: PendingAXResize] = [:]
private var sideDragOrigin: [CGWindowID: (size: CGSize, centre: CGPoint)] = [:]

extension CanvasView {
    func cancelCoalescedResize(_ id: CGWindowID) {
        axResizeLock.lock()
        axResizeLatest[id] = nil
        axResizeLock.unlock()
        sideDragOrigin[id] = nil
    }

    private func enqueueCoalescedResize(_ id: CGWindowID, tile t: Tile, order: PendingAXResize) {
        axResizeLock.lock()
        axResizeLatest[id] = order
        let startWorker = axResizeInFlight.insert(id).inserted
        axResizeLock.unlock()
        guard startWorker else { return }
        // The browser's own queue, and one size at a time: on one queue for all, a window that got a new size at each
        // frame held back the other half of a split until the hand let go.
        let queue = Self.pidAXQueue(for: t.pid ?? 0)
        func step() {
            queue.async { [weak self, weak t] in
                axResizeLock.lock()
                guard let next = axResizeLatest.removeValue(forKey: id) else {
                    axResizeInFlight.remove(id)
                    axResizeLock.unlock()
                    return
                }
                axResizeLock.unlock()
                let t0 = CACurrentMediaTime()
                axSet(next.ax, size: next.size)
                if next.kind == .half {
                    SeamRun.count(CACurrentMediaTime() - t0)
                    return step()
                }
                axSet(next.ax, at: next.pos)
                // If a newer target arrived while the browser laid out, skip reading stale frame and apply the latest.
                axResizeLock.lock()
                let supersededBeforeFrame = axResizeLatest[id] != nil
                axResizeLock.unlock()
                if supersededBeforeFrame { return step() }
                let got = axFrame(next.ax)?.size ?? next.size
                // Keep id in-flight until after axFrame returns so two workers never overlap and clobber sizePin.
                axResizeLock.lock()
                let supersededAfterFrame = axResizeLatest[id] != nil
                if !supersededAfterFrame { axResizeInFlight.remove(id) }
                axResizeLock.unlock()
                if supersededAfterFrame { return step() }
                DispatchQueue.main.async { [weak self, weak t] in
                    func applyFinishedResize() {
                        guard let self, let t, self.tiles[id] === t, self.page?.id != id else { return }
                        if next.kind == .side {
                            guard self.resizing?.tile === t else { return }
                            self.takeSize(t, got)
                            self.wake()
                            return
                        }
                        if self.fly.map({ !$0.near }) == true,
                            self.window?.occlusionState.contains(.visible) == true
                        {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: applyFinishedResize)
                            return
                        }
                        guard t.want == nil || t.want == next.want else { return }
                        // the seam moves again: the next end has the size that counts
                        if t.room != nil, self.isSplitGliding(t) { return }
                        log("size: window \(id) is \(Int(got.width))x\(Int(got.height))")
                        t.want = nil
                        self.takeSize(t, got)
                        self.wake()
                        t.staged = false
                        self.stageIt(t)  // puts it at its place and gives every tile there its part of the stage
                    }
                    applyFinishedResize()
                }
            }
        }
        step()
    }
    /// The real window takes the size its half has now, while the seam moves.
    func followHalf(_ t: Tile, _ size: CGSize) {
        guard t.room != nil, let ax = t.ax, let at = place(t)?.origin else { return }
        enqueueCoalescedResize(
            t.id, tile: t, order: PendingAXResize(ax: ax, pos: at, size: size, want: size, kind: .half))
    }

    func isResizeInFlight(_ id: CGWindowID) -> Bool {
        axResizeLock.lock()
        defer { axResizeLock.unlock() }
        return axResizeInFlight.contains(id)
    }

    /// The tile's model frame from its size and zoom, around `centre` (its own centre if nil). Inside the
    /// caller's transaction or none: no implicit motion. moving: the tile springs or follows the hand. The
    /// title then only shrinks and the ring's width waits (layoutLabel); the pass at rest (updateLOD) gives the
    /// exact widths.
    func setSize(_ t: Tile, size: CGSize? = nil, zoom: CGFloat? = nil, centre: CGPoint? = nil, moving: Bool = false) {
        if let size {
            // the part first, as in takeSize: the old part in the new shape is a stretched picture, and a still
            // page sends no better one
            if let r = t.region { t.region = CGRect(origin: r.origin, size: size) }
            t.size = size
        }
        if let zoom { t.zoom = min(max(zoom, scales.lowerBound), scales.upperBound) }
        let c = centre ?? t.layer.position
        let n = t.shown2
        frameTile(
            t,
            CGRect(
                x: (c.x - n.width / 2).rounded(), y: (c.y - n.height / 2).rounded(), width: n.width, height: n.height),
            moving: moving)
    }
    func frameTile(_ t: Tile, _ r: CGRect, moving: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        t.layer.bounds = CGRect(origin: .zero, size: r.size)
        t.layer.position = CGPoint(x: r.midX, y: r.midY)
        // 10 points at the window's own size: a tile you made small had 37 in focus, over Chrome's buttons
        t.layer.cornerRadius = Chrome.radius * t.zoom
        syncFocusTileScanout(t)
        t.shadow.bounds = t.layer.bounds.insetBy(dx: -Chrome.margin, dy: -Chrome.margin)
        t.shadow.position = t.layer.position
        for l in t.layer.sublayers ?? [] { l.frame = t.layer.bounds }  // the veil, a placeholder's face
        fitSneak(t)
        t.frost?.fit(t.layer.bounds, zoom: t.zoom)
        if isWaking(t) { fitWakeLine(t) }
        layoutLabel(t, moving: moving)
        layoutRing(moving: moving)
        CATransaction.commit()
        settled = false
    }

    // MARK: Window Size: the real window.
    func sizeMenu(_ t: Tile) -> NSMenu {
        let m = NSMenu(title: Copy.Strip.sizes)
        let cap = CanvasView.workSize
        m.autoenablesItems = false
        for (i, p) in sizePresets.enumerated() {
            let s = CGSize(width: min(p.size.width, cap.width), height: min(p.size.height, cap.height))
            let it = m.addItem(
                withTitle: "\(p.name)  \(Int(s.width)) \u{00D7} \(Int(s.height))", action: #selector(sizeItem(_:)),
                keyEquivalent: "")
            it.target = self
            it.tag = Int(t.id)
            it.representedObject = i
            it.image = Copy.icon("size.\(i)")
            it.state = abs(t.size.width - s.width) < 3 && abs(t.size.height - s.height) < 3 ? .on : .off
        }
        let c = m.addItem(withTitle: Copy.Strip.custom, action: #selector(customSizeItem(_:)), keyEquivalent: "")
        c.image = Copy.icon("size.custom")
        c.target = self
        c.tag = Int(t.id)
        guard ownZoom(t) != 1 else { return m }  // Reset Scale only for a tile you scaled (taste 15)
        m.addItem(.separator())
        let z = m.addItem(withTitle: Copy.Strip.resetScale, action: #selector(resetScaleItem(_:)), keyEquivalent: "")
        z.image = Copy.icon("size.reset")
        z.target = self
        z.tag = Int(t.id)
        return m
    }
    @objc func sizeItem(_ i: NSMenuItem) {
        if let t = tiles[CGWindowID(i.tag)], let k = i.representedObject as? Int { yourSize(t, sizePresets[k].size) }
    }
    @objc func resetScaleItem(_ i: NSMenuItem) {
        if let t = tiles[CGWindowID(i.tag)], free(.sizes) {
            if fanned(t.id) {
                fitted[t.id] = (1, t.zoom)
                return savePlaces()
            }
            let z = zooms()
            let seen = focus === t && cam.near(tileView(t))
            morph([t.id: (t.layer.position, 1)])
            registerUndo("Scale", centres(), zooms: z)
            savePlaces()
            if seen { glide(to: tileView(t)) }
        }
    }  // seen: the view was above 100% for your scale
    @objc func customSizeItem(_ i: NSMenuItem) {
        guard let t = tiles[CGWindowID(i.tag)], free(.sizes) else { return }
        showGlassPrompt(
            title: Copy.Strip.customTitle, subtitle: Copy.Strip.customHint,
            initialText: "\(Int(t.size.width)) \u{00D7} \(Int(t.size.height))", confirmTitle: Copy.Strip.resize,
            validate: { s in
                let n = s.split { $0 == "x" || $0 == "X" || $0 == "\u{00D7}" || $0 == "," || $0.isWhitespace }
                    .compactMap(Double.init)
                return (n.count == 2 && n[0] >= 200 && n[1] >= 200) ? nil : Copy.Strip.badSize
            },
            onConfirm: { [weak self] s in
                guard let self, self.tiles[t.id] === t else { return }
                let n = s.split { $0 == "x" || $0 == "X" || $0 == "\u{00D7}" || $0 == "," || $0.isWhitespace }
                    .compactMap(Double.init)
                if n.count == 2 { self.yourSize(t, CGSize(width: n[0], height: n[1])) }
            })
    }
    /// A size you pick. In focus: focus ends, at that size.
    func yourSize(_ t: Tile, _ s: CGSize) {
        guard free(.sizes) else { return }  // Lock.swift
        guard full?.id == t.id else { return resizeWindow(t, to: s) }
        full?.was = CGSize(
            width: min(s.width, CanvasView.workSize.width), height: min(s.height, CanvasView.workSize.height))
        endFull()
        jump(to: t)
    }
    /// In focus, alone or as one of two: its window may be as high as your screen. With the size of a window under a
    /// title, both halves of a split came back 44 points short.
    private func whole(_ t: Tile) -> Bool { fills(t) || split(of: t) != nil }
    /// The real window gets `want` (cut to its place on the stage), at its place's top-left. The tile takes the
    /// size Chrome really gave it.
    func resizeWindow(_ t: Tile, to want: CGSize) {
        let cap = whole(t) ? CanvasView.tileSize : CanvasView.workSize
        let s = CGSize(width: min(want.width, cap.width).rounded(), height: min(want.height, cap.height).rounded())
        guard page?.id != t.id else { return }  // the whole hidden display is its size until its page is out (pageEnd)
        guard let ax = t.ax, !places.isEmpty else { return showToast(Copy.Toast.stillOpening) }
        let at = place(t)?.origin ?? places[t.slot % places.count].origin
        let id = t.id
        log("size: window \(id) asked \(Int(s.width))x\(Int(s.height))")
        if let w = t.want {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if t.want == w {
                    t.slow = true
                    self.wake()
                }
            }
        }
        enqueueCoalescedResize(
            id, tile: t, order: PendingAXResize(ax: ax, pos: at, size: s, want: want, kind: .land))
    }
    static func resizeLivenessTimeout(isLargeReflow: Bool) -> Double { isLargeReflow ? 0.55 : 0.15 }

    /// The real window has size `got` now (a preset, Chrome's smallest size, Chrome's zoom). Filmed at 50 fps
    /// (Desktop to Tablet): the old picture squeezed, then the new one stretched for about 250 ms while the
    /// tile sprang; real Chrome snaps. So the stream changes size at once (Tile.size), the tile keeps its old
    /// frame and picture, and the new size's first picture comes in the same commit as the new frame, no spring
    /// (show). A still page may send none: after 150 ms the tile takes its frame with the newest picture.
    func takeSize(_ t: Tile, _ got: CGSize) {
        let cap =
            page?.id == t.id
            ? (pageWideCrop?.size ?? stageRect(t)?.size ?? t.size)
            : whole(t) ? CanvasView.tileSize : CanvasView.workSize
        // 64: a 0 size from Accessibility gave Int(inf) in a stream size, a trap (BREAK-IT 15)
        let s = CGSize(width: min(max(got.width, 64), cap.width), height: min(max(got.height, 64), cap.height))
        let old = t.size
        if t.room != nil {  // the seam came to rest: its pictures have this size already, nothing to wait for
            t.room = nil
            newShape(t)
            if let r = t.region { t.region = CGRect(origin: place(t)?.origin ?? r.origin, size: s) }
            t.size = s
            t.setLOD(t.lod, priority: true)
            return
        }
        guard s != old else {
            if resizing?.tile !== t { t.sizePin = nil }
            return
        }
        let isLargeReflow =
            max(s.width / max(old.width, 1), old.width / max(s.width, 1)) > 1.25
            || max(s.height / max(old.height, 1), old.height / max(s.height, 1)) > 1.25
        let at = CACurrentMediaTime()
        if directTile === t { endDirect(keep: true) }
        newShape(t)
        t.sizing = (at, nil, old, t.morphHold?.firstSig)
        // a part of the stage: update origin from `place(t)` as well as size so 1-place Split ratio/swap moves align.
        if let r = t.region { t.region = CGRect(origin: place(t)?.origin ?? r.origin, size: s) }
        // into focus: the sharper picture and the new size in one change of the stream, not two 10 to 60 ms
        // apart (tick waits while the size is asked)
        if t.lod.res > 0, t.wanted.fps > 0 { t.lod = t.wanted }
        t.size = s  // the stream changes size now (Tile.size)
        // Large mobile <-> desktop or split reflows get a 0.55 s liveness ceiling so slower PWAs finish laying out
        // instead of flashing pre-reflow frames.
        let wait = Self.resizeLivenessTimeout(isLargeReflow: isLargeReflow)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, let w = t.sizing, w.at == at, self.tiles[t.id] === t else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            t.morphHold = nil
            self.sized(t, late: true)
            if let p = w.last { self.show(t, p) }
            self.fitPicture(t)
            CATransaction.commit()
        }
    }
    /// The picture a tile has, cut to the tile's shape, never stretched. Always from the whole picture: a cut of the cut
    /// before it left a sixth of a page, six times too wide, when the window sent no picture between two sizes.
    func fitPicture(_ t: Tile) {
        guard directTile !== t, let p = pictureWhole(t.layer.contents, t) else { return }
        t.cut(to: part(p.rect, fillPart(p.size, into: t.size)))
    }
    /// The window's part of a picture (unit space, y up) and its size in pixels. nil: no picture, or one grown for a menu.
    func pictureWhole(_ picture: Any?, _ t: Tile) -> (rect: CGRect, size: CGSize)? {
        let all = CGRect(x: 0, y: 0, width: 1, height: 1)
        if let s = picture as? IOSurface {
            guard t.grown(s.width, s.height) == nil else { return nil }
            let cut = Tile.marked(s) ?? CGRect(x: 0, y: 0, width: s.width, height: s.height)
            return (Tile.unit(cut, s), cut.size)
        }
        guard let p = picture, CFGetTypeID(p as CFTypeRef) == CGImage.typeID else { return nil }
        let i = p as! CGImage
        return (all, CGSize(width: i.width, height: i.height))
    }
    func part(_ r: CGRect, _ f: CGRect) -> CGRect {
        CGRect(
            x: r.minX + f.minX * r.width, y: r.minY + f.minY * r.height, width: f.width * r.width,
            height: f.height * r.height)
    }
    /// The tile takes its new size about its centre, no spring: in the commit that shows the first picture of
    /// that size (show), or after 150 ms.
    func sized(_ t: Tile, late: Bool = false) {
        guard let w = t.sizing else { return }
        let keepSeen = currentScreenPointerForReanchor(t)
        t.sizing = nil
        if isSplitGliding(t) {
            t.sizePin = nil
            return
        }
        // Test pre-resize framing against `w.oldSize` because `takeSize` already updated `t.size`.
        let seen =
            focus === t && fly == nil && steering == nil
            && (cam.near(tileView(t, size: w.oldSize)) || cam.near(tileView(t)))
        let a = t.layer.frame
        let oldPicture = t.layer.contents
        let oldRect = t.layer.contentsRect
        let n = t.shown2
        let liveDragging = resizing?.tile === t
        let activePin = t.sizePin ?? (liveDragging ? resizing.map { (a: $0.anchor, dx: $0.dx, dy: $0.dy) } : nil)
        let c = activePin.map { p in
            p.dx == 0 && p.dy == 0
                ? p.a
                : CGPoint(
                    x: p.dx != 0 ? p.a.x + p.dx * n.width / 2 : t.layer.position.x,
                    y: p.dy != 0 ? p.a.y + p.dy * n.height / 2 : t.layer.position.y)
        }  // 0,0: an undo, a is the old middle
        if !liveDragging { t.sizePin = nil }
        // a side's drag: its other side stays where it was, whatever size Chrome gave
        setSize(t, centre: c ?? t.layer.position, moving: liveDragging)
        if !liveDragging {
            grow(t, from: a, oldPicture: oldPicture, oldRect: oldRect)
        }
        if page?.id == t.id {
            cam = tileView(t)
            fly = nil
            steering = nil
            apply()
        } else if !liveDragging, pageCover == nil, pageExiting != t.id, seen, !cam.near(tileView(t)) {
            glide(to: tileView(t))
        }  // Chrome gave another size than asked, or a Near-Full preset changed dimensions
        // Reanchor after final frame and camera snap so the visible cursor stays fixed and `hand` stays aimed.
        // If a non-PageFull tile shrank out from under `keepSeen` at rest, exit cleanly instead of trapping inside.
        if let keepSeen {
            if page?.id != t.id, fly == nil, !screenRect(t).contains(keepSeen) {
                endInside(why: "edge", to: keepSeen, yours: true)
                warp(keepSeen)
                seenAt = keepSeen
            } else {
                reanchorPointerPreservingSeenAt(t, keep: keepSeen)
            }
        }
        log(
            "size: window \(t.id) shown at \(Int(t.size.width))x\(Int(t.size.height)) after \(Int((CACurrentMediaTime() - w.at) * 1000)) ms\(late ? ", no picture of that size came" : "")"
        )
        if !liveDragging {
            if pile(t) != nil, fan == nil, splitPair == nil, full == nil { layPiles() }
            if !canvasZones.isEmpty {
                expandContainingZone(for: t)
                layoutZones()
            }
            scheduleSavePlacesIfChanged()
            DispatchQueue.main.async { [weak self] in
                guard let self, !Tile.quitting else { return }
                self.layoutMap()
            }
        }
    }

    /// Into focus and out of it: small changes (<10%) spring-scale smoothly; large aspect-ratio layout morphs
    /// (e.g. narrow mobile/tablet ↔ full screen) cross-dissolve a ghost of the previous picture while the new
    /// layout fades in, eliminating stretched-pixel flicker completely.
    private func grow(_ t: Tile, from a: CGRect, oldPicture: Any?, oldRect: CGRect) {
        // Full-screen enter/exit snaps atomically behind the opaque cinema curtain so no ghost crossfade or scale wobble runs.
        guard page == nil, pageCover == nil else { return }
        let b = t.layer.frame
        let kx = a.width / max(b.width, 1)
        let ky = a.height / max(b.height, 1)
        guard !calm, t.tilt == 0, kx != 1 || ky != 1 else { return }
        if abs(kx - 1) >= 0.1 || abs(ky - 1) >= 0.1 {
            if let oldPicture, a.width > 1, a.height > 1 {
                let expanding = b.width >= a.width
                let ghost = CALayer()
                ghost.frame = a
                ghost.contents = oldPicture
                ghost.contentsRect = oldRect
                ghost.contentsGravity = .resize
                ghost.cornerRadius = t.layer.cornerRadius
                ghost.cornerCurve = .continuous
                ghost.masksToBounds = true
                ghost.zPosition = t.layer.zPosition + 0.5
                world.insertSublayer(ghost, above: t.layer)
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.18)
                CATransaction.setAnimationTimingFunction(easeOut)
                CATransaction.setCompletionBlock { ghost.removeFromSuperlayer() }
                let fadeOut = CABasicAnimation(keyPath: "opacity")
                fadeOut.fromValue = 1
                fadeOut.toValue = 0
                let scaleOut = CABasicAnimation(keyPath: "transform.scale")
                scaleOut.fromValue = 1
                scaleOut.toValue = expanding ? 1.06 : 0.95
                for anim in [fadeOut, scaleOut] {
                    anim.duration = 0.18
                    anim.timingFunction = easeOut
                }
                ghost.opacity = 0
                ghost.add(fadeOut, forKey: "morphOut")
                ghost.add(scaleOut, forKey: "morphScaleOut")
                let fadeIn = CABasicAnimation(keyPath: "opacity")
                fadeIn.fromValue = 0
                fadeIn.toValue = 1
                let scaleIn = CABasicAnimation(keyPath: "transform.scale")
                scaleIn.fromValue = expanding ? 0.97 : 1.03
                scaleIn.toValue = 1
                for anim in [fadeIn, scaleIn] {
                    anim.duration = 0.18
                    anim.timingFunction = easeOut
                }
                t.layer.add(fadeIn, forKey: "morphIn")
                t.layer.add(scaleIn, forKey: "morphScaleIn")
                CATransaction.commit()
            }
            return
        }
        for (key, from) in [("transform.scale.x", kx), ("transform.scale.y", ky)] {
            let s = Tokens.spring(key, Tokens.panelOpen)
            s.fromValue = from
            s.toValue = 1
            for l in [t.layer, t.shadow] + (focus === t ? [ring] : []) { l.add(s, forKey: key) }
        }
        let s = Tokens.spring("position", Tokens.panelOpen)
        s.isAdditive = true
        s.fromValue = NSValue(point: CGPoint(x: a.minX - b.minX, y: a.maxY - b.maxY))
        s.toValue = NSValue(point: .zero)
        t.strip.add(s, forKey: "grow")
        settleFor(Tokens.panelOpen)
    }

    // MARK: corner drag: your scale of the tile.
    /// The corner or edge of a window under the pointer (view point), while no window has the pointer, at any
    /// zoom: the window, the point that stays (world) and the side that moves. In focus only the corners: the
    /// edges are your screen's.
    func corner(at p: CGPoint) -> (tile: Tile, anchor: CGPoint, dx: CGFloat, dy: CGFloat)? {
        guard inside == nil, drag == nil else { return nil }
        var seenSplits = Set<CGWindowID>()
        for t in reachable.reversed() where t.window != nil && !isHiddenCard(t) && page?.id != t.id {
            if inSplit(t) { return nil }
            if let sp = split(of: t) {
                guard let lt = tiles[sp.left], seenSplits.insert(lt.id).inserted else { continue }
                if let o = lt.opener, !o.isHidden, o.frame.contains(p) { return nil }
                let f = block(lt)
                let v = cam.toView(f)
                guard v.insetBy(dx: -gripOut, dy: -gripOut).contains(p) else { continue }
                guard let g = grip(p, of: v, shown(lt)), !immersed || (g.dx != 0 && g.dy != 0),
                    fan == nil || g.dx == 0 || g.dy == 0
                else { return nil }
                return (
                    lt,
                    CGPoint(
                        x: g.dx > 0 ? f.minX : g.dx < 0 ? f.maxX : f.midX,
                        y: g.dy > 0 ? f.minY : g.dy < 0 ? f.maxY : f.midY),
                    g.dx, g.dy
                )
            }
            let v = cam.toView(t.layer.frame)
            let f = t.layer.frame
            // the front tile under the pointer: no tile behind it counts
            guard v.insetBy(dx: -gripOut, dy: -gripOut).contains(p) else { continue }
            guard let g = grip(p, of: v, shown(t)), !immersed || g.dx != 0 && g.dy != 0,
                fan == nil || g.dx == 0 || g.dy == 0
                // in an open stack only the sides: its layout sets the scale, and would take a corner's
                // back
            else { return nil }
            return (
                t,
                CGPoint(
                    x: g.dx > 0 ? f.minX : g.dx < 0 ? f.maxX : f.midX, y: g.dy > 0 ? f.minY : g.dy < 0 ? f.maxY : f.midY
                ), g.dx, g.dy
            )
        }
        return nil
    }
    private static var cornerCursorKind = 0
    /// Tracks resize direction kind (0 = none, 1..7 = edge/corner, 9 = fallback) so `NSCursor.set()` fires only on transitions.
    func cornerCursor(_ c: (tile: Tile, anchor: CGPoint, dx: CGFloat, dy: CGFloat)?) {
        guard let c else {
            if cornerShown || Self.cornerCursorKind != 0 {
                cornerShown = false
                Self.cornerCursorKind = 0
                NSCursor.arrow.set()
            }
            return
        }
        cornerShown = true
        if #available(macOS 15, *) {
            let kind =
                c.dy == 0
                ? (c.dx > 0 ? 1 : 2)
                : c.dx == 0
                    ? 3 : c.dy > 0 ? (c.dx > 0 ? 4 : 5) : (c.dx > 0 ? 6 : 7)
            Self.cornerCursorKind = kind
            let side: NSCursor.FrameResizePosition =
                c.dy == 0
                ? (c.dx > 0 ? .right : .left)
                : c.dx == 0
                    ? .bottom : c.dy > 0 ? (c.dx > 0 ? .topRight : .topLeft) : (c.dx > 0 ? .bottomRight : .bottomLeft)
            NSCursor.frameResize(position: side, directions: .all).set()
        } else {
            Self.cornerCursorKind = 9
            NSCursor.crosshair.set()
        }
    }
    /// One drag event of a corner: the scale follows the hand from the opposite corner. Within 8 screen points
    /// of a tile's edge in the view the moving edge is pulled in, d' = d * d / 8 (no step at 8, on the edge at
    /// 0); on an edge its guide shows, a new edge gives a tap. Command held: no pull (Guides.swift).
    func resizeBy(_ p: CGPoint) {
        guard let r = resizing, tiles[r.tile.id] === r.tile else {
            if let old = resizing?.tile {
                sizeOutline(nil, old)
                sideDragOrigin.removeValue(forKey: old.id)
            }
            resizing = nil
            shrunk = nil
            return
        }
        if let sp = split(of: r.tile), let lt = tiles[sp.left], let rt = tiles[sp.right] {
            let a = r.anchor
            let h = cam.toWorld(p)
            let w = CGPoint(x: h.x + r.grab.x, y: h.y + r.grab.y)
            let s = layoutNaturalSize(lt)
            let near = 8 / cam.scale
            let rawZ: CGFloat = {
                if r.dx != 0 && r.dy != 0 {
                    return max((w.x - a.x) * r.dx / max(s.width, 1), (w.y - a.y) * r.dy / max(s.height, 1))
                } else if r.dx != 0 {
                    return (w.x - a.x) * r.dx / max(s.width, 1)
                } else {
                    return (w.y - a.y) * r.dy / max(s.height, 1)
                }
            }()
            var z = min(max(rawZ, scales.lowerBound), scales.upperBound)
            let seen = CGRect(
                origin: cam.toWorld(.zero),
                size: CGSize(width: bounds.width / cam.scale, height: bounds.height / cam.scale))
            let cmdOff = NSEvent.modifierFlags.contains(.command)
            var edges: [CGRect] = []
            var xs: [CGFloat] = []
            var ys: [CGFloat] = []
            if !cmdOff {
                for u in tiles.values where u !== lt && u !== rt && !u.closing && u.window != nil {
                    let ef = u.layer.frame
                    if ef.intersects(seen) {
                        edges.append(ef)
                        xs.append(ef.minX)
                        xs.append(ef.maxX)
                        ys.append(ef.minY)
                        ys.append(ef.maxY)
                    }
                }
            }
            func pull(_ v: CGFloat, _ es: [CGFloat]) -> (v: CGFloat, e: CGFloat, on: Bool)? {
                guard let e = es.min(by: { abs($0 - v) < abs($1 - v) }), abs(e - v) < near else { return nil }
                let d = abs(e - v)
                return (e + (v > e ? 1 : -1) * d * d / near, e, d < near / 4)
            }
            var edge: CGPoint?
            let ex = a.x + r.dx * s.width * z
            let ey = a.y + r.dy * s.height * z
            if r.dx != 0, let q = pull(ex, xs) {
                z = abs(q.v - a.x) / max(s.width, 1)
                if q.on { edge = CGPoint(x: q.e, y: .infinity) }
            } else if r.dy != 0, let q = pull(ey, ys) {
                z = abs(q.v - a.y) / max(s.height, 1)
                if q.on { edge = CGPoint(x: .infinity, y: q.e) }
            }
            z = min(max(z, scales.lowerBound), scales.upperBound)
            if let edge, edge != resizeEdge { haptic(.snap) }
            resizeEdge = edge
            if z != lt.zoom, z == scales.lowerBound || z == scales.upperBound { haptic(.limit) }
            let n = CGSize(width: (s.width * z).rounded(), height: (s.height * z).rounded())
            let f = CGRect(
                x: r.dx != 0 ? (a.x + (r.dx - 1) / 2 * n.width).rounded() : (a.x - n.width / 2).rounded(),
                y: r.dy != 0 ? (a.y + (r.dy - 1) / 2 * n.height).rounded() : (a.y - n.height / 2).rounded(),
                width: n.width, height: n.height)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            lt.zoom = z
            rt.zoom = z
            let ls = lt.size
            let rs = rt.size
            let lPos = leftSpot(sp, mid: CGPoint(x: f.midX, y: f.midY), zoom: z)
            let lf = CGRect(
                x: (lPos.x - ls.width * z / 2).rounded(), y: (lPos.y - ls.height * z / 2).rounded(),
                width: (ls.width * z).rounded(), height: (ls.height * z).rounded())
            frameTile(lt, lf, moving: true)
            if let b = besideLeft(sp) {
                let rf = CGRect(
                    x: (b.at.x - rs.width * b.zoom / 2).rounded(), y: (b.at.y - rs.height * b.zoom / 2).rounded(),
                    width: (rs.width * b.zoom).rounded(), height: (rs.height * b.zoom).rounded())
                frameTile(rt, rf, moving: true)
            }
            if lt.opener != nil { showOpeners() }
            CATransaction.commit()
            var g: [Guide] = []
            if let e = edge?.x, e.isFinite {
                let m = edges.filter { $0.minX == e || $0.maxX == e } + [f]
                g = [
                    Guide(
                        a: CGPoint(x: e, y: m.map(\.minY).min()!), b: CGPoint(x: e, y: m.map(\.maxY).max()!), gap: nil)
                ]
            }
            if let e = edge?.y, e.isFinite {
                let m = edges.filter { $0.minY == e || $0.maxY == e } + [f]
                g = [
                    Guide(
                        a: CGPoint(x: m.map(\.minX).min()!, y: e), b: CGPoint(x: m.map(\.maxX).max()!, y: e), gap: nil)
                ]
            }
            showGuides(g)
            lastMove = CACurrentMediaTime()
            return
        }
        if r.dx == 0 || r.dy == 0 { return sideBy(p, r) }
        if full?.id == r.tile.id {
            shrunk = full?.was
            full = nil
            fadeBars()
        }  // out of focus by its corner: it gets its own size back when you let go
        let t = r.tile
        let a = r.anchor
        let h = cam.toWorld(p)
        let w = CGPoint(x: h.x + r.grab.x, y: h.y + r.grab.y)
        let s = t.size
        let near = 8 / cam.scale
        var z = min(
            max(max((w.x - a.x) * r.dx / s.width, (w.y - a.y) * r.dy / s.height), scales.lowerBound), scales.upperBound)
        let seen = CGRect(
            origin: cam.toWorld(.zero), size: CGSize(width: bounds.width / cam.scale, height: bounds.height / cam.scale)
        )
        let cmdOff = NSEvent.modifierFlags.contains(.command)
        var edges: [CGRect] = []
        var xs: [CGFloat] = []
        var ys: [CGFloat] = []
        if !cmdOff {
            for u in tiles.values where u !== t && !u.closing && u.window != nil {
                let ef = u.layer.frame
                if ef.intersects(seen) {
                    edges.append(ef)
                    xs.append(ef.minX)
                    xs.append(ef.maxX)
                    ys.append(ef.minY)
                    ys.append(ef.maxY)
                }
            }
        }
        let ex = a.x + r.dx * s.width * z
        let ey = a.y + r.dy * s.height * z
        func pull(_ v: CGFloat, _ es: [CGFloat]) -> (v: CGFloat, e: CGFloat, on: Bool)? {
            guard let e = es.min(by: { abs($0 - v) < abs($1 - v) }), abs(e - v) < near else { return nil }
            let d = abs(e - v)
            return (e + (v > e ? 1 : -1) * d * d / near, e, d < near / 4)
        }
        var edge: CGPoint?
        if r.dx != 0, let q = pull(ex, xs) {
            z = abs(q.v - a.x) / s.width
            if q.on { edge = CGPoint(x: q.e, y: .infinity) }
        } else if r.dy != 0, let q = pull(ey, ys) {
            z = abs(q.v - a.y) / s.height
            if q.on { edge = CGPoint(x: .infinity, y: q.e) }
        }
        z = min(max(z, scales.lowerBound), scales.upperBound)
        if let edge, edge != resizeEdge { haptic(.snap) }
        resizeEdge = edge
        // as small or as large as it goes
        if z != t.zoom, z == scales.lowerBound || z == scales.upperBound { haptic(.limit) }
        let n = CGSize(width: (s.width * z).rounded(), height: (s.height * z).rounded())
        let f = CGRect(
            x: (a.x + (r.dx - 1) / 2 * n.width).rounded(), y: (a.y + (r.dy - 1) / 2 * n.height).rounded(),
            width: n.width, height: n.height)
        t.zoom = z
        frameTile(t, f, moving: true)
        var g: [Guide] = []  // the guide on the edge, from this tile to the tiles on it
        if let e = edge?.x, e.isFinite {
            let m = edges.filter { $0.minX == e || $0.maxX == e } + [f]
            g = [Guide(a: CGPoint(x: e, y: m.map(\.minY).min()!), b: CGPoint(x: e, y: m.map(\.maxY).max()!), gap: nil)]
        }
        if let e = edge?.y, e.isFinite {
            let m = edges.filter { $0.minY == e || $0.maxY == e } + [f]
            g = [Guide(a: CGPoint(x: m.map(\.minX).min()!, y: e), b: CGPoint(x: m.map(\.maxX).max()!, y: e), gap: nil)]
        }
        showGuides(g)
        lastMove = CACurrentMediaTime()
    }
    /// Edit > Undo Resize after a side's drag: Chrome's old size, the tile's old middle. It registers the way
    /// forward as it runs, which is the redo.
    func sideUndo(_ t: Tile, _ s: CGSize, _ c: CGPoint) {
        let id = t.id
        undoStep("Resize") {
            $0.registerUndo(withTarget: self) { v in
                guard let t = v.tiles[id] else { return }
                v.sideUndo(t, t.size, t.layer.position)
                t.sizePin = (c, 0, 0)
                log("undo: resize, window \(id) back to \(Int(s.width))x\(Int(s.height))")
                if v.full?.id == t.id {
                    v.full?.was = CGSize(
                        width: min(s.width, CanvasView.workSize.width),
                        height: min(s.height, CanvasView.workSize.height))
                    v.endFull()
                    v.jump(to: t)
                } else {
                    v.resizeWindow(t, to: s)
                }
            }
        }
    }
    func resizeEnd() {
        guard let r = resizing else { return }
        guard tiles[r.tile.id] === r.tile else {
            sizeOutline(nil, r.tile)
            sideDragOrigin.removeValue(forKey: r.tile.id)
            resizing = nil
            shrunk = nil
            resizeEdge = nil
            showGuides([])
            return
        }
        // A side drag sends the outline's size to the real window while keeping the opposite side fixed.
        if split(of: r.tile) == nil && (r.dx == 0 || r.dy == 0) {
            let orig = sideDragOrigin.removeValue(forKey: r.tile.id) ?? (r.tile.size, r.tile.layer.position)
            resizing = nil
            sizeOutline(nil, r.tile)
            if let k = r.tile.sideAsk, k.size != orig.size || r.tile.size != k.size {
                if k.size != orig.size { sideUndo(r.tile, orig.size, orig.centre) }
                r.tile.sizePin = (r.anchor, r.dx, r.dy)
                log("size: window \(r.tile.id) side drag to \(Int(k.size.width))x\(Int(k.size.height))")
                let alreadySized = r.tile.size == k.size
                yourSize(r.tile, k.size)
                if alreadySized || r.tile.size != orig.size {
                    log(
                        "size: window \(r.tile.id) shown at \(Int(r.tile.size.width))x\(Int(r.tile.size.height)) after 0 ms"
                    )
                    if !canvasZones.isEmpty { expandContainingZone(for: r.tile) }
                    savePlaces()
                    layoutMap()
                }
            }
            r.tile.sideAsk = nil
            if let w = window { cornerCursor(corner(at: convert(w.mouseLocationOutsideOfEventStream, from: nil))) }
            return
        }
        resizing = nil
        resizeEdge = nil
        showGuides([])
        registerUndo("Scale", r.before, zooms: r.zooms)
        log("scale: window \(r.tile.id) at \(Int(r.tile.zoom * 100))%")
        if let was = shrunk {  // its title was above the screen: the view moves down until you see it
            shrunk = nil
            sizeLanded(r.tile, was)
            var c = cam
            let over = c.toView(r.tile.layer.frame).maxY + CanvasView.header + CanvasView.titleAir - bounds.maxY
            if over > 0 {
                c.offset.y = (c.offset.y - over).rounded()
                glide(to: c)
            }
        }
        if !canvasZones.isEmpty { expandContainingZone(for: r.tile) }
        settled = false
        updateLOD()
        savePlaces()
        layoutMap()
        // still on the corner: its arrow stays
        if let w = window { cornerCursor(corner(at: convert(w.mouseLocationOutsideOfEventStream, from: nil))) }
    }
    /// One drag event of a side (left, right or bottom): the real window's width or height, at the scale you
    /// gave the tile, so width and height can change unevenly. The picture stays as it is while you drag (a
    /// stretched page looked worse than a snap, see takeSize); an outline and the size in points show where it
    /// goes.
    func sideBy(
        _ p: CGPoint,
        _ r: (
            tile: Tile, anchor: CGPoint, dx: CGFloat, dy: CGFloat, before: [CGWindowID: CGPoint],
            zooms: [CGWindowID: CGFloat], grab: CGPoint
        )
    ) {
        let t = r.tile
        let a = r.anchor
        let h = cam.toWorld(p)
        let w = CGPoint(x: h.x + r.grab.x, y: h.y + r.grab.y)
        let f = t.layer.frame
        let z = t.zoom
        let cap = CanvasView.workSize
        // window points; 320: below it Chrome keeps its own smallest size
        let len = { (d: CGFloat, top: CGFloat) in min(max(d / z, 320), top).rounded() }
        let s = CGSize(
            width: r.dx != 0 ? len((w.x - a.x) * r.dx, cap.width) : t.size.width,
            height: r.dy != 0 ? len((w.y - a.y) * r.dy, cap.height) : t.size.height)
        let n = CGSize(width: (s.width * z).rounded(), height: (s.height * z).rounded())
        let o = CGRect(
            x: r.dx != 0 ? a.x + (r.dx - 1) / 2 * n.width : f.minX,
            y: r.dy != 0 ? a.y + (r.dy - 1) / 2 * n.height : f.minY, width: n.width, height: n.height)
        if sideDragOrigin[t.id] == nil {
            sideDragOrigin[t.id] = (t.size, t.layer.position)
        }
        let prevAsk = t.sideAsk?.size
        if prevAsk != s, s.width == 320 || s.height == 320 || s.width == cap.width || s.height == cap.height {
            haptic(.limit)
        }  // as small or as large as it goes
        t.sideAsk = (s, o)
        sizeOutline(o, t, label: "\(Int(s.width)) \u{00D7} \(Int(s.height))")
        if prevAsk != s, s != t.size, page?.id != t.id, let ax = t.ax, !places.isEmpty {
            let at = places[t.slot % places.count].origin
            t.sizePin = (r.anchor, r.dx, r.dy)
            enqueueCoalescedResize(
                t.id, tile: t, order: PendingAXResize(ax: ax, pos: at, size: s, want: s, kind: .side))
        }
        lastMove = CACurrentMediaTime()
    }
    /// The outline of a side's drag, over the tile in the world layer: the accent at 1.5 screen points, the
    /// size in a small capsule at its middle. nil: gone.
    func sizeOutline(_ o: CGRect?, _ t: Tile, label: String = "") {
        guard let world = t.layer.superlayer else { return }
        let old = world.sublayers?.first { $0.name == "sizeOutline" }
        guard let o else {
            old?.removeFromSuperlayer()
            return
        }
        let l =
            old
            ?? {
                let l = CALayer()
                let x = CATextLayer()
                l.name = "sizeOutline"
                l.zPosition = 1000
                l.cornerCurve = .continuous
                x.name = "size"
                x.alignmentMode = .center
                x.cornerCurve = .continuous
                l.addSublayer(x)
                world.addSublayer(l)
                return l
            }()
        let k = 1 / max(cam.scale, 0.05)
        let px = (window?.backingScaleFactor ?? 2) * cam.scale
        let x = l.sublayers?.first as? CATextLayer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.frame = o
        l.cornerRadius = Chrome.radius * t.zoom
        l.borderWidth = 1.5 * k
        l.borderColor = NSColor.controlAccentColor.cgColor
        l.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.06).cgColor
        if let x {
            x.string = label
            x.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            x.fontSize = 12 * k
            x.foregroundColor = NSColor.white.cgColor
            x.backgroundColor = NSColor.controlAccentColor.cgColor
            x.contentsScale = px
            x.cornerRadius = 10 * k
            let s = CGSize(width: 96 * k, height: 20 * k)
            x.frame = CGRect(x: (o.width - s.width) / 2, y: (o.height - s.height) / 2, width: s.width, height: s.height)
        }
        CATransaction.commit()
    }
    func zooms() -> [CGWindowID: CGFloat] {
        Dictionary(uniqueKeysWithValues: tiles.values.filter { $0.window != nil }.map { ($0.id, ownZoom($0)) })
    }

    // MARK: Fill Screen
    /// Aspect-preserving compact packing fallback when a Zone's Fill Screen sub-cell is tighter than `fillPlan`'s
    /// full-screen minimum tile floor. Picks the column count maximizing filled area inside `room` with zero overlap.
    static func packCompactInZone(
        _ sizes: [CGSize], in room: CGSize, gap: CGFloat, header: CGFloat
    ) -> [CGRect] {
        guard !sizes.isEmpty else { return [] }
        let n = sizes.count
        var bestRects: [CGRect] = []
        var bestArea: CGFloat = -1
        for cols in 1...n {
            let rows = (n + cols - 1) / cols
            var rowHeights: [CGFloat] = []
            for r in 0..<rows {
                let start = r * cols
                let end = min(start + cols, n)
                let slice = sizes[start..<end]
                rowHeights.append(slice.map(\.height).max() ?? 1)
            }
            let maxGapsW =
                (0..<rows).map { r -> CGFloat in
                    let start = r * cols
                    let end = min(start + cols, n)
                    return CGFloat(max(0, end - start - 1)) * gap
                }.max() ?? 0
            let sumUnscaledW =
                (0..<rows).map { r -> CGFloat in
                    let start = r * cols
                    let end = min(start + cols, n)
                    return sizes[start..<end].reduce(CGFloat(0)) { $0 + $1.width }
                }.max() ?? 1
            let fixedH = CGFloat(rows) * header + CGFloat(max(0, rows - 1)) * gap
            let sumUnscaledH = max(1, rowHeights.reduce(0, +))
            let availW = max(1, room.width - maxGapsW)
            let availH = max(1, room.height - fixedH)
            let finalK = min(1, availW / max(1, sumUnscaledW), availH / sumUnscaledH)
            // Respect fillPlan's 20% minimum readability floor rather than shrinking Zone windows to ~10%.
            guard finalK >= 0.20 else { continue }
            let area = sizes.reduce(CGFloat(0)) { $0 + ($1.width * finalK) * ($1.height * finalK) }
            guard area > bestArea else { continue }
            bestArea = area
            let totalH =
                rowHeights.reduce(0) { $0 + $1 * finalK } + CGFloat(rows) * header
                + CGFloat(max(0, rows - 1)) * gap
            var y = max(0, (room.height - totalH) / 2) + header
            var rects: [CGRect] = []
            for r in 0..<rows {
                let start = r * cols
                let end = min(start + cols, n)
                let slice = Array(sizes[start..<end])
                let rw =
                    slice.reduce(CGFloat(0)) { $0 + $1.width * finalK }
                    + CGFloat(max(0, slice.count - 1)) * gap
                var x = max(0, (room.width - rw) / 2)
                let rh = rowHeights[r] * finalK
                for s in slice {
                    let w = s.width * finalK
                    let h = s.height * finalK
                    rects.append(CGRect(x: x, y: y + (rh - h) / 2, width: w, height: h))
                    x += w + gap
                }
                y += rh + header + gap
            }
            bestRects = rects
        }
        return bestRects
    }

    /// The windows fill the screen at 100% zoom, each scaled (never past its real size). Too many for that:
    /// Grid, sizes as they are.
    func fillScreen() {
        guard free(.arrange) else { return }
        let target = arrangeTargetScope()
        if case .zone(let zid) = target {
            fillZone(id: zid)
            return
        }
        if splitPair != nil { endSplitPair(animated: false) }
        endFull()
        gather(follow: false)
        let few: Bool
        let o: [Tile]
        switch target {
        case .selection(let ids):
            few = true
            o = ids.compactMap { tiles[$0] }.filter { $0.window != nil && !$0.closing && !isUnder($0) }
        case .canvas:
            few = false
            o = ordered.filter { !isUnder($0) }
        case .zone:
            return
        }
        guard !o.isEmpty, let box = few ? around(o) : allTiles else { return }
        let gap = Tokens.fillGap
        let clear = clearRoom(gap)
        let room = clear.size
        let big = (o.first { $0 === focus } ?? o.max { $0.used < $1.used }).flatMap { f in o.firstIndex { $0 === f } }
        let whole = { (t: Tile) -> CGSize in self.layoutNaturalSize(t) }
        let before = centres()
        let z = zooms()
        let beforeZones = zoneRectSnapshot()
        var to: [CGWindowID: (CGPoint, CGFloat)] = [:]
        var toCentresOnly: [CGWindowID: CGPoint] = [:]
        var toZoomsOnly: [CGWindowID: CGFloat] = [:]
        var nextZones = beforeZones
        var pendingFitted: [CGWindowID: (CGFloat, CGFloat)] = [:]
        var mid: CGPoint
        let left: CGFloat
        let top: CGFloat
        let usedArea: Int
        let targetLeaderIDs = Set(o.map(\.id))
        let completeZoneIDs = Set(
            canvasZones.filter { z in
                let zl = zoneLeaderTiles(z.id)
                return !zl.isEmpty && zl.allSatisfy { targetLeaderIDs.contains($0.id) }
            }.map(\.id))
        if (!few && !canvasZones.isEmpty) || (few && !completeZoneIDs.isEmpty) {
            // Partition leaders into non-empty zones + unzoned tiles so Magic Fit preserves Zone membership
            // and refits each Zone cleanly around its final scaled members (both full canvas and multi-zone selections).
            var remaining = o
            var groups: [(zone: CanvasZone?, leaders: [Tile], naturalSize: CGSize)] = []
            for zone in canvasZones where !few || completeZoneIDs.contains(zone.id) {
                let members = remaining.filter { zone.containsTileFrame(block($0)) }
                guard !members.isEmpty else { continue }
                let mIDs = Set(members.map(\.id))
                remaining.removeAll { mIDs.contains($0.id) }
                let cols = Int(Double(members.count).squareRoot().rounded(.up))
                let rows = (members.count + cols - 1) / cols
                let cellW = members.map { whole($0).width }.max() ?? 800
                let cellH = members.map { whole($0).height }.max() ?? 600
                let natW =
                    CGFloat(cols) * cellW + CGFloat(max(0, cols - 1)) * gap + CanvasZone.sidePadding * 2
                // topPadding already covers the Zone header + top-row strip; only subsequent rows need extra header room.
                let natH =
                    CGFloat(rows) * cellH + CGFloat(max(0, rows - 1)) * (gap + CanvasView.header)
                    + CanvasZone.bottomPadding + CanvasZone.topPadding
                groups.append((zone, members, CGSize(width: natW, height: natH)))
            }
            for t in remaining {
                groups.append((nil, [t], whole(t)))
            }
            // Single Zone covering all canvas windows: use fillZone directly so we don't waste an extra header strip,
            // then clear working scope because filling the entire canvas is global rather than scoped.
            if !few, groups.count == 1, let onlyZone = groups[0].zone {
                fillZone(id: onlyZone.id)
                clearWorkingScope(animated: true)
                return
            }
            let largestZoneIdx =
                groups.enumerated()
                .filter { $0.element.zone != nil }
                .max { $0.element.leaders.count < $1.element.leaders.count }?.offset
            var candidateSuperPlans: [[CGRect]] = []
            if let p = fillPlan(groups.map(\.naturalSize), in: room, gap: gap, header: CanvasView.header, big: nil) {
                candidateSuperPlans.append(p)
            }
            if let bigIdx = largestZoneIdx,
                let p = fillPlan(
                    groups.map(\.naturalSize), in: room, gap: gap, header: CanvasView.header, big: bigIdx)
            {
                candidateSuperPlans.append(p)
            }
            // Also try placing the largest Zone alone on the top row with remaining items side-by-side below:
            // wide Zones (e.g. a tile + Split pair) beside 2 standalone tiles jump from ~22% to ~40-49% zoom.
            // Row 0 is a Zone (no outer header above it since topPadding already includes Zone header + strip).
            if let bigIdx = largestZoneIdx, groups.count >= 3 {
                let nat = groups.map(\.naturalSize)
                let rest = (0..<groups.count).filter { $0 != bigIdx }
                let row1NeedsHeader = rest.contains { groups[$0].zone == nil }
                let row1Hdr = row1NeedsHeader ? CanvasView.header : 0
                let row0H = min(
                    nat[bigIdx].height, room.width / max(0.1, nat[bigIdx].width / max(1, nat[bigIdx].height)))
                let restAspect = rest.reduce(CGFloat(0)) { $0 + nat[$1].width / max(1, nat[$1].height) }
                let row1H = min(
                    rest.map { nat[$0].height }.min() ?? 1,
                    (room.width - gap * CGFloat(max(0, rest.count - 1))) / max(0.1, restAspect))
                let free = max(1, room.height - row1Hdr - gap)
                let scale = (row0H + row1H) > free ? free / max(1, row0H + row1H) : 1
                let h0 = (row0H * scale).rounded(.down)
                let h1 = (row1H * scale).rounded(.down)
                let w0 = (h0 * nat[bigIdx].width / max(1, nat[bigIdx].height)).rounded(.down)
                let ws1 = rest.map { (h1 * nat[$0].width / max(1, nat[$0].height)).rounded(.down) }
                let totalH = h0 + h1 + row1Hdr + gap
                if totalH <= room.height + 1 {
                    var rects = [CGRect](repeating: .zero, count: groups.count)
                    let y0 = max(0, ((room.height - totalH) / 2).rounded())
                    rects[bigIdx] = CGRect(x: ((room.width - w0) / 2).rounded(), y: y0, width: w0, height: h0)
                    let rw1 = ws1.reduce(0, +) + gap * CGFloat(max(0, rest.count - 1))
                    var x1 = ((room.width - rw1) / 2).rounded()
                    let y1 = y0 + h0 + gap + row1Hdr
                    for (j, w) in zip(rest, ws1) {
                        rects[j] = CGRect(x: x1, y: y1, width: w, height: h1)
                        x1 += w + gap
                    }
                    if w0 / max(1, nat[bigIdx].width) >= 0.20,
                        zip(rest, ws1).allSatisfy({ $1 / max(1, nat[$0].width) >= 0.20 })
                    {
                        candidateSuperPlans.append(rects)
                    }
                }
            }
            var bestChoice: (superPlan: [CGRect], subPlans: [Int: [CGRect]], area: CGFloat)?
            for candidate in candidateSuperPlans {
                var subPlans: [Int: [CGRect]] = [:]
                var totalArea: CGFloat = 0
                var allFit = true
                for (gi, (group, cell)) in zip(groups, candidate).enumerated() {
                    if group.zone != nil {
                        let innerW = cell.width - CanvasZone.sidePadding * 2
                        // topPadding already covers row 0's header + strip; count it only once.
                        let innerH =
                            cell.height - CanvasZone.bottomPadding - CanvasZone.topPadding + CanvasView.header
                        guard innerW >= 120, innerH >= 80 else {
                            allFit = false
                            break
                        }
                        let localBig = (group.leaders.first { $0 === focus }).flatMap { f in
                            group.leaders.firstIndex { $0 === f }
                        }
                        let sp: [CGRect]
                        if let exact = fillPlan(
                            group.leaders.map(whole), in: CGSize(width: innerW, height: innerH),
                            gap: gap, header: CanvasView.header, big: localBig)
                        {
                            sp = exact
                        } else {
                            sp = Self.packCompactInZone(
                                group.leaders.map(whole), in: CGSize(width: innerW, height: innerH),
                                gap: gap, header: CanvasView.header)
                        }
                        guard sp.count == group.leaders.count else {
                            allFit = false
                            break
                        }
                        subPlans[gi] = sp
                        totalArea += sp.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
                    } else {
                        totalArea += cell.width * cell.height
                    }
                }
                guard allFit else { continue }
                if bestChoice == nil || totalArea > bestChoice!.area {
                    bestChoice = (candidate, subPlans, totalArea)
                }
            }
            guard let chosenPlan = bestChoice else {
                log("arrange: fill screen, \(o.count) windows cannot fill one screen with zones, placed as a grid")
                return arrange(.grid)
            }
            let superPlan = chosenPlan.superPlan
            let participatingZoneIDs = Set(groups.compactMap { $0.zone?.id })
            let oldBox =
                compositeLayoutBox(leaders: o, zones: beforeZones, participatingZoneIDs: participatingZoneIDs) ?? box
            var baseMid = CGPoint(x: oldBox.midX.rounded(), y: oldBox.midY.rounded())
            mid = baseMid
            top = baseMid.y + room.height / 2
            left = baseMid.x - room.width / 2
            var sumArea = 0
            var plannedBox = CGRect.null
            for (gi, (group, cell)) in zip(groups, superPlan).enumerated() {
                if let zone = group.zone {
                    guard let subPlan = chosenPlan.subPlans[gi], subPlan.count == group.leaders.count else {
                        log("arrange: fill screen, zone members did not fit, placed as a grid")
                        return arrange(.grid)
                    }
                    let zLeft = left + cell.minX + CanvasZone.sidePadding
                    let zTop = top - cell.minY - CanvasZone.topPadding + CanvasView.header
                    var memberRects: [CGRect] = []
                    for (t, r) in zip(group.leaders, subPlan) {
                        let wWhole = whole(t)
                        if let p = split(of: t) {
                            let k = r.width / max(wWhole.width, 1)
                            let mPt = CGPoint(x: zLeft + r.midX, y: zTop - r.midY)
                            to[t.id] = (leftSpot(p, mid: mPt, zoom: k), k)
                            toCentresOnly[t.id] = mPt
                            toZoomsOnly[t.id] = k
                            memberRects.append(
                                CGRect(x: zLeft + r.minX, y: zTop - r.maxY, width: r.width, height: r.height))
                        } else {
                            let c = pile(t) ?? [t]
                            let own = { (m: Tile) -> CGFloat in
                                let sz = m.size
                                return min(r.width / max(sz.width, 1), r.height / max(sz.height, 1), 1)
                            }
                            let out = pileReach(
                                c.map { m in
                                    let sz = m.size
                                    let oz = own(m)
                                    return CGSize(width: sz.width * oz, height: sz.height * oz)
                                },
                                step: pileOffset(1), snug: Tokens.pileSnug)
                            let k = max(min((r.width - out.width) / r.width, (r.height - out.height) / r.height), 0.5)
                            let w = r.width * k
                            let h = r.height * k
                            let ox = zLeft + r.minX
                            let oy = zTop - r.minY - h
                            let tSz = t.size
                            let z = w / max(tSz.width, 1)
                            let cPt = CGPoint(x: ox + w / 2, y: oy + h / 2)
                            to[t.id] = (cPt, z)
                            toCentresOnly[t.id] = cPt
                            toZoomsOnly[t.id] = z
                            memberRects.append(
                                CGRect(x: zLeft + r.minX, y: zTop - r.maxY, width: r.width, height: r.height))
                            for m in c.dropFirst() { pendingFitted[m.id] = (own(m), m.zoom) }
                        }
                        sumArea += Int(r.width * r.height)
                    }
                    let zr = CanvasZone.enclosingRect(for: memberRects)
                    nextZones[zone.id] = zr
                    plannedBox = plannedBox.union(zr)
                } else {
                    let t = group.leaders[0]
                    let r = cell
                    let fPlan = CGRect(x: left + r.minX, y: top - r.maxY, width: r.width, height: r.height)
                    plannedBox = plannedBox.union(fPlan)
                    if let p = split(of: t) {
                        let k = r.width / whole(t).width
                        let mPt = CGPoint(x: left + r.midX, y: top - r.midY)
                        to[t.id] = (leftSpot(p, mid: mPt, zoom: k), k)
                        toCentresOnly[t.id] = mPt
                        toZoomsOnly[t.id] = k
                    } else {
                        let c = pile(t) ?? [t]
                        let own = { (m: Tile) -> CGFloat in
                            let sz = m.size
                            return min(r.width / max(sz.width, 1), r.height / max(sz.height, 1), 1)
                        }
                        let out = pileReach(
                            c.map { m in
                                let sz = m.size
                                let oz = own(m)
                                return CGSize(width: sz.width * oz, height: sz.height * oz)
                            },
                            step: pileOffset(1), snug: Tokens.pileSnug)
                        let k = max(min((r.width - out.width) / r.width, (r.height - out.height) / r.height), 0.5)
                        let w = r.width * k
                        let h = r.height * k
                        let tSz = t.size
                        let z = w / max(tSz.width, 1)
                        let cPt = CGPoint(x: left + r.minX + w / 2, y: top - r.minY - h / 2)
                        to[t.id] = (cPt, z)
                        toCentresOnly[t.id] = cPt
                        toZoomsOnly[t.id] = z
                        for m in c.dropFirst() { pendingFitted[m.id] = (own(m), m.zoom) }
                    }
                    sumArea += Int(r.width * r.height)
                }
            }
            // Recenter the actual planned composite box onto oldBox (0.0 pt drift on repeated Fill clicks).
            var recenter = CGPoint.zero
            if !plannedBox.isNull {
                recenter = CGPoint(
                    x: (oldBox.midX - plannedBox.midX).rounded(),
                    y: (oldBox.midY - plannedBox.midY).rounded())
                if few {
                    let targetAllIDs = Set(o.flatMap { (pile($0) ?? [$0]).map(\.id) })
                    let targetCenters = targetAllIDs.compactMap { tiles[$0]?.layer.position }
                    let unrelatedZoneRects = canvasZones.filter { zone in
                        !completeZoneIDs.contains(zone.id) && !targetCenters.contains { zone.worldRect.contains($0) }
                    }.map(\.worldRect)
                    let others =
                        tiles.values.filter { !targetAllIDs.contains($0.id) }.map(\.layer.frame) + unrelatedZoneRects
                    let d = clearBy(plannedBox.offsetBy(dx: recenter.x, dy: recenter.y), others)
                    recenter.x += d.x
                    recenter.y += d.y
                }
                if recenter != .zero {
                    baseMid = CGPoint(x: baseMid.x + recenter.x, y: baseMid.y + recenter.y)
                    to = to.mapValues { (CGPoint(x: $0.0.x + recenter.x, y: $0.0.y + recenter.y), $0.1) }
                    toCentresOnly = toCentresOnly.mapValues { CGPoint(x: $0.x + recenter.x, y: $0.y + recenter.y) }
                    for zid in participatingZoneIDs {
                        if let zr = nextZones[zid] { nextZones[zid] = zr.offsetBy(dx: recenter.x, dy: recenter.y) }
                    }
                }
            }
            usedArea = sumArea
        } else {
            guard let plan = fillPlan(o.map(whole), in: room, gap: gap, header: CanvasView.header, big: big) else {
                log("arrange: fill screen, \(o.count) windows cannot fill one screen, placed as a grid")
                return arrange(.grid)
            }
            var mPt = CGPoint(x: box.midX.rounded(), y: box.midY.rounded())
            mid = mPt
            top = mid.y + room.height / 2
            left = mid.x - room.width / 2
            var plannedBox = CGRect.null
            for (t, r) in zip(o, plan) {
                plannedBox = plannedBox.union(
                    CGRect(x: left + r.minX, y: top - r.maxY, width: r.width, height: r.height + CanvasView.header))
                if let p = split(of: t) {  // a split fills its cell as the one window it looks like
                    let k = r.width / whole(t).width
                    let mPt2 = CGPoint(x: left + r.midX, y: top - r.midY)
                    to[t.id] = (leftSpot(p, mid: mPt2, zoom: k), k)
                    toCentresOnly[t.id] = mPt2
                    toZoomsOnly[t.id] = k
                    continue
                }
                // A stack gets its cell whole: the top card is cut by what the cards under it reach past
                // it, its title in line with the others of its row.
                let c = pile(t) ?? [t]
                let own = { (m: Tile) -> CGFloat in
                    let sz = m.size
                    return min(r.width / max(sz.width, 1), r.height / max(sz.height, 1), 1)
                }
                let out = pileReach(
                    c.map { m in
                        let sz = m.size
                        let oz = own(m)
                        return CGSize(width: sz.width * oz, height: sz.height * oz)
                    },
                    step: pileOffset(1), snug: Tokens.pileSnug)
                let k = max(min((r.width - out.width) / r.width, (r.height - out.height) / r.height), 0.5)
                let w = r.width * k
                let h = r.height * k
                let tSz = t.size
                let z = w / max(tSz.width, 1)
                let cPt = CGPoint(x: left + r.minX + w / 2, y: top - r.minY - h / 2)
                to[t.id] = (cPt, z)
                toCentresOnly[t.id] = cPt
                toZoomsOnly[t.id] = z
                for m in c.dropFirst() { pendingFitted[m.id] = (own(m), m.zoom) }
            }
            if !plannedBox.isNull {
                // Measure oldBox with the same header allowance as plannedBox so repeated Fill clicks stay at 0.0 pt drift.
                let oldBoxWithHeader = o.map { block($0) }.reduce(CGRect.null) { acc, f in
                    acc.union(CGRect(x: f.minX, y: f.minY, width: f.width, height: f.height + CanvasView.header))
                }
                let anchorBox = oldBoxWithHeader.isNull ? box : oldBoxWithHeader
                var recenter = CGPoint(
                    x: (anchorBox.midX - plannedBox.midX).rounded(),
                    y: (anchorBox.midY - plannedBox.midY).rounded())
                if few {
                    let targetAllIDs = Set(o.flatMap { (pile($0) ?? [$0]).map(\.id) })
                    let targetCenters = targetAllIDs.compactMap { tiles[$0]?.layer.position }
                    let unrelatedZoneRects = canvasZones.filter { zone in
                        !targetCenters.contains { zone.worldRect.contains($0) }
                    }.map(\.worldRect)
                    let others =
                        tiles.values.filter { !targetAllIDs.contains($0.id) }.map(\.layer.frame) + unrelatedZoneRects
                    let d = clearBy(plannedBox.offsetBy(dx: recenter.x, dy: recenter.y), others)
                    recenter.x += d.x
                    recenter.y += d.y
                }
                if recenter != .zero {
                    mPt = CGPoint(x: mPt.x + recenter.x, y: mPt.y + recenter.y)
                    to = to.mapValues { (CGPoint(x: $0.0.x + recenter.x, y: $0.0.y + recenter.y), $0.1) }
                    toCentresOnly = toCentresOnly.mapValues { CGPoint(x: $0.x + recenter.x, y: $0.y + recenter.y) }
                }
            }
            mid = mPt
            usedArea = plan.reduce(0) { $0 + Int($1.width * $1.height) }
        }
        var targetMid = mid
        if !toCentresOnly.isEmpty, (!few && !canvasZones.isEmpty) || (few && !completeZoneIDs.isEmpty) {
            let finalBox: CGRect? = {
                var b: CGRect?
                for (id, zr) in nextZones where !few || completeZoneIDs.contains(id) {
                    b = b?.union(zr) ?? zr
                }
                for t in o {
                    guard let cp = toCentresOnly[t.id] else { continue }
                    let s = layoutNaturalSize(t)
                    let kz = toZoomsOnly[t.id] ?? 1
                    let inZone = nextZones.contains { id, zr in
                        (!few || completeZoneIDs.contains(id)) && zr.contains(cp)
                    }
                    let extraH = inZone ? 0 : CanvasView.header
                    let r = CGRect(
                        x: cp.x - s.width * kz / 2, y: cp.y - s.height * kz / 2, width: s.width * kz,
                        height: s.height * kz + extraH)
                    b = b?.union(r) ?? r
                }
                return b
            }()
            if let finalBox {
                targetMid = CGPoint(x: finalBox.midX.rounded(), y: finalBox.midY.rounded())
            }
        }
        var c = cam
        c.scale = 1
        c.look(at: targetMid, in: bounds.size)
        c.offset.y += clear.midY - bounds.height / 2
        c.pin(CGRect(origin: CGPoint(x: targetMid.x - room.width / 2, y: targetMid.y + room.height / 2), size: .zero))
        // Filling a subset of canvas windows activates Retained Working View; filling all clears it.
        let totalLeaders = ordered.filter { !isUnder($0) }.count
        if isLayoutNoOp(
            leaders: o, toCentres: toCentresOnly, toZooms: toZoomsOnly,
            nextZones: nextZones, beforeZones: beforeZones)
        {
            if few, o.count < totalLeaders {
                let memberIDs = Set(o.flatMap { (pile($0) ?? [$0]).map(\.id) })
                let scopeRect =
                    around(o)
                    ?? CGRect(
                        x: targetMid.x - room.width / 2, y: targetMid.y - room.height / 2, width: room.width,
                        height: room.height)
                let visibleCount = memberIDs.compactMap { tiles[$0] }.filter { !isHiddenCard($0) }.count
                let displayCount = visibleCount > 0 ? visibleCount : o.count
                activeWorkingScope = WorkingScope(
                    kind: .selection(memberIDs), camera: c, worldRect: scopeRect,
                    label: "\(displayCount) \(displayCount == 1 ? "window" : "windows")")
            } else {
                clearWorkingScope(animated: true)
            }
            if !cam.near(c) { glide(to: c) }
            return
        }
        for (id, value) in pendingFitted { fitted[id] = value }
        // the cards under a top ride the same spring at the same time
        layPiles(Tokens.arrange, step: pileOffset(1), after: morph(to))
        if !nextZones.isEmpty { restoreZoneRectSnapshot(nextZones, animated: true) }
        registerUndo("Arrange", before, zooms: z, zones: beforeZones.isEmpty ? nil : beforeZones)
        let roomArea = Int(max(room.width * room.height, 1))
        log("arrange: fill screen, \(o.count) windows, \(usedArea * 100 / roomArea)% of the screen")
        syncLastLayout(.fill)
        layoutMap()
        savePlaces()
        if few, o.count < totalLeaders {
            let memberIDs = Set(o.flatMap { (pile($0) ?? [$0]).map(\.id) })
            let scopeRect =
                around(o)
                ?? CGRect(
                    x: targetMid.x - room.width / 2, y: targetMid.y - room.height / 2, width: room.width,
                    height: room.height)
            let visibleCount = memberIDs.compactMap { tiles[$0] }.filter { !isHiddenCard($0) }.count
            let displayCount = visibleCount > 0 ? visibleCount : o.count
            activeWorkingScope = WorkingScope(
                kind: .selection(memberIDs),
                camera: c,
                worldRect: scopeRect,
                label: "\(displayCount) \(displayCount == 1 ? "window" : "windows")")
        } else {
            clearWorkingScope(animated: true)
        }
        glide(to: c)
    }
    /// Tiles go to new centres and scales on the arrange spring, staggered from the middle of the view out. The
    /// model is set now; the motion is in the render server. Every part rides an additive delta, so a second
    /// morph adds to one still running and nothing jumps. Reduce Motion: no ride, a fade (springMove). The
    /// delay each one waits: layPiles brings the cards under a top along with it.
    @discardableResult func morph(_ to: [CGWindowID: (centre: CGPoint, zoom: CGFloat)]) -> [CGWindowID: Double] {
        let m = cam.toWorld(CGPoint(x: bounds.midX, y: bounds.midY))
        let far = { (t: Tile) in hypot(t.layer.position.x - m.x, t.layer.position.y - m.y) }
        // a dictionary's order is random: sorted, the stagger is a wave
        let all = to.compactMap { id, v in tiles[id].map { ($0, v) } }.sorted { far($0.0) < far($1.0) }
        var waits: [CGWindowID: Double] = [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, (t, v)) in all.enumerated() {
            waits[t.id] = Tokens.stagger(i, all.count, Tokens.staggerArrange)
            fitted[t.id] = nil
            ride(t, to: v.centre, zoom: v.zoom, Tokens.arrange, delay: waits[t.id]!)
        }
        CATransaction.commit()
        settleFor(Tokens.arrange)
        return waits
    }
    /// One window to a new centre and scale, inside the caller's transaction: the model now, everything that
    /// hangs on it on one spring.
    func ride(_ t: Tile, to c: CGPoint, zoom: CGFloat, _ spring: Tokens.Spring, delay d: Double = 0) {
        let s0 = t.layer.bounds.size
        let p0 = t.layer.position
        let strip0 = t.strip.position
        let state0 = t.stateMark.position.x
        let badge0 = t.badge?.position.x
        let opener0 = t.opener?.position
        setSize(t, zoom: zoom, centre: c, moving: true)  // the title only shrinks while the tile springs
        guard !calm else { return springMove(t, by: .zero, spring) }
        // The layers `ls` ride from `by` (plus what a move that has not begun still holds, unbegun) to 0: a
        // point, a size, or one number for position.x.
        func ride(_ ls: [CALayer], _ key: String, _ by: CGPoint) {
            let size = key == "bounds.size"
            let one = key == "position.x"
            let tag = size ? "size" : "move"
            let from = unbegun(ls, tag).reduce(by) { s, v in
                let z = (v as? NSValue)?.sizeValue ?? .zero
                let q: CGPoint =
                    one
                    ? CGPoint(x: (v as? NSNumber)?.doubleValue ?? 0, y: 0)
                    : size ? CGPoint(x: z.width, y: z.height) : (v as? NSValue)?.pointValue ?? .zero
                return CGPoint(x: s.x + q.x, y: s.y + q.y)
            }
            guard from != .zero else { return }
            let a = Tokens.spring(key, spring)
            a.isAdditive = true
            a.fromValue =
                one
                ? NSNumber(value: Double(from.x))
                : size ? NSValue(size: CGSize(width: from.x, height: from.y)) : NSValue(point: from)
            a.toValue = one ? NSNumber(value: 0) : size ? NSValue(size: .zero) : NSValue(point: .zero)
            if d > 0 {
                a.beginTime = CACurrentMediaTime() + d
                a.fillMode = .backwards
            }
            moveSerial += 1
            for l in ls { l.add(a, forKey: "\(tag)\(moveSerial)") }
        }
        let body =
            [t.layer, t.shadow] + (focus === t ? [ring] : []) + (picked === t ? [pickRing] : [])
            + (haloed === t ? [halo] : [])  // the rings ride with the tile
        ride(body, "position", CGPoint(x: p0.x - t.layer.position.x, y: p0.y - t.layer.position.y))
        // the shadow and rings are the tile plus a constant
        ride(body, "bounds.size", CGPoint(x: s0.width - t.layer.bounds.width, y: s0.height - t.layer.bounds.height))
        ride([t.strip], "position", CGPoint(x: strip0.x - t.strip.position.x, y: strip0.y - t.strip.position.y))
        // in the strip, at the tile's right end
        ride([t.stateMark], "position.x", CGPoint(x: state0 - t.stateMark.position.x, y: 0))
        if let b = t.badge, let b0 = badge0 { ride([b], "position.x", CGPoint(x: b0 - b.position.x, y: 0)) }
        if let o = t.opener, let o0 = opener0 {
            ride([o], "position", CGPoint(x: o0.x - o.position.x, y: o0.y - o.position.y))
        }
    }
    /// The part of the view clear of the Command Pill (top-right Minimap and bottom chrome when shown).
    /// Reserves top chrome consistently; bottom chrome expands only while a scope, selection, or zone bar is active.
    func clearRoom(_ air: CGFloat) -> CGRect {
        let isTop = HotSettings.shared.toolbarPlace != "Left"
        let filterH: CGFloat =
            filterLensBar.map { !$0.isHidden && $0.alphaValue > 0.05 ? $0.frame.height + 6 : 0 } ?? 0
        let topBar: CGFloat =
            isTop
            ? max(
                centeredTopSafeInset() + max(toolbar?.frame.height ?? 34, 34) + 14,
                toolbar.map { !$0.isHidden ? bounds.height - $0.frame.minY + 12 : 0 } ?? 0)
                + filterH
            : filterH
        let topMap =
            (HotSettings.shared.showMap
                ? map.map { !$0.isHidden ? bounds.height - $0.frame.minY + 12 : 0 } : nil) ?? 0
        let top = max(air, topBar, topMap)
        let bottomChrome: CGFloat =
            !isTop
            ? (toolbar.map { !$0.isHidden ? $0.frame.maxY + 8 : 48 } ?? 48)
            : (activeWorkingScope != nil || pickBar != nil || selectedZoneID != nil ? 48 : 0)
        let bottom = max(air, bottomChrome)
        return CGRect(x: air, y: bottom, width: bounds.width - 2 * air, height: max(bounds.height - top - bottom, 100))
    }
    /// A window's own scale: the one you gave it, also while a stack shows it fitted under its top card or laid
    /// out (Stacks.swift). Kept with the places and by undo.
    func ownZoom(_ t: Tile) -> CGFloat { fitted[t.id].map { $0.own * (t.zoom / $0.fit) } ?? t.zoom }
}
