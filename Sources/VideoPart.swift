// VideoPart: where in a window's picture its video plays, from the pictures alone, so it works on every site. The
// capture's own list of changed parts always says the whole window (measured), and asking Chrome for the page's
// elements turns on its page accessibility, a cost on every change of the page. It takes 8 looks a second at 96 x
// 60 points while the window plays sound. The biggest patch that keeps changing is inside the video; from there
// each side goes out to the first line with no detail in it: the gap around a player.
import AppKit
import IOSurface

struct VideoPart {
    static let cols = 96, rows = 60, round = 8  // looks in a round: 1 s
    /// Off-capture utility queue so BFS and edge-grow scans never stall a tile's capture callback.
    static let queue = DispatchQueue(label: "chukki.videopart", qos: .utility)

    /// Reusable per-tile scratch buffers so 8 Hz video-region scans allocate zero heap memory per frame.
    final class Scratch {
        var now = [UInt8](repeating: 0, count: VideoPart.cols * VideoPart.rows)
        var seen = [Bool](repeating: false, count: VideoPart.cols * VideoPart.rows)
        var bfs: [Int] = []
        init() { bfs.reserveCapacity(VideoPart.cols * VideoPart.rows) }
    }

    private(set) var part = CGRect.null  // units, y down. Null: a video whose edges were not found
    private(set) var rounds = 0  // rounds in a row with a moving patch: 2 make a video
    private(set) var stableRounds = 0  // consecutive rounds where a locked video box stayed unchanged
    private(set) var quietRounds = 0  // consecutive rounds with no moving patch (audio-only tabs)
    private(set) var sampleSeq = 0  // monotonic frame counter so onset scans never clobber newer capture reads
    private var was: [UInt8] = [], hits = [UInt8](repeating: 0, count: cols * rows), n = 0, size = (0, 0),
        next = CGRect.null

    /// What changed because you scrolled is not a video.
    mutating func skip() {
        was.removeAll(keepingCapacity: true)
        n = 0
        stableRounds = 0
        quietRounds = 0
        hits.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
    }
    /// p: BGRA.
    mutating func look(_ p: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ row: Int, scratch: Scratch? = nil) {
        guard w >= 16, h >= 16, row >= w * 4 else { return }
        sampleSeq &+= 1
        if size != (w, h) {
            skip()
            size = (w, h)
        }
        let s = scratch ?? Scratch()
        let count = VideoPart.cols * VideoPart.rows
        if s.now.count != count { s.now = [UInt8](repeating: 0, count: count) }
        s.now.withUnsafeMutableBufferPointer { dst in
            for y in 0..<VideoPart.rows {
                let rowBase = (2 * y + 1) * h / (2 * VideoPart.rows) * row
                let outBase = y * VideoPart.cols
                for x in 0..<VideoPart.cols {
                    dst[outBase + x] = p[rowBase + (2 * x + 1) * w / (2 * VideoPart.cols) * 4 + 1]
                }
            }
        }
        if was.count == count {
            s.now.withUnsafeBufferPointer { cur in
                was.withUnsafeMutableBufferPointer { prev in
                    hits.withUnsafeMutableBufferPointer { hbuf in
                        for i in 0..<count {
                            let c = cur[i]
                            if abs(Int(c) - Int(prev[i])) > 6 { hbuf[i] &+= 1 }
                            prev[i] = c
                        }
                    }
                }
            }
            n += 1
        } else {
            was = s.now
        }
        guard n == VideoPart.round else { return }
        let m = biggest(scratch: s)
        n = 0
        hits.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        guard let m else {
            rounds = 0
            stableRounds = 0
            quietRounds += 1
            next = .null
            return
        }
        quietRounds = 0
        rounds += 1
        let kx = CGFloat(w) / CGFloat(VideoPart.cols)
        let ky = CGFloat(h) / CGFloat(VideoPart.rows)
        let found = VideoPart.grow(
            CGRect(x: m.minX * kx, y: m.minY * ky, width: m.width * kx, height: m.height * ky), p, w, h, row)
        let r = CGRect(
            x: found.minX / CGFloat(w), y: found.minY / CGFloat(h), width: found.width / CGFloat(w),
            height: found.height / CGFloat(h))
        // A dark scene hides an edge: a smaller find inside the known part changes nothing while that
        // part's own gap is still there. Anything else must be seen twice.
        let known = CGRect(
            x: part.minX * CGFloat(w), y: part.minY * CGFloat(h), width: part.width * CGFloat(w),
            height: part.height * CGFloat(h))
        if !part.isNull, part.insetBy(dx: -0.01, dy: -0.01).contains(r),
            known.insetBy(dx: -6, dy: -6).contains(VideoPart.grow(known, p, w, h, row))
        {
            stableRounds += 1
            next = .null
        } else if !next.isNull,
            abs(next.minX - r.minX) + abs(next.minY - r.minY) + abs(next.maxX - r.maxX) + abs(next.maxY - r.maxY) < 0.04
        {
            if !part.isNull,
                abs(part.minX - r.minX) + abs(part.minY - r.minY) + abs(part.maxX - r.maxX) + abs(part.maxY - r.maxY)
                    < 0.04
            {
                stableRounds += 1
            } else {
                stableRounds = 0
            }
            part = r
            next = .null
        } else if part.isNull, rounds == 1, r.width >= 0.40, r.height >= 0.30,
            (1.1...2.4).contains((r.width * CGFloat(w)) / max(r.height * CGFloat(h), 1))
        {
            // Lock in a clean provisional primary landscape video frame immediately so PlayBar and MiniPlayer
            // frame real players on onset; sidebar loops and portrait card grids must survive 2 matching looks.
            part = r
            next = r
            stableRounds = 0
        } else {
            stableRounds = 0
            next = r
        }
    }
    /// The box, in cells, of the biggest patch of cells that changed in 3 looks or more; nil under 1.5% of the
    /// window (a progress bar, an equaliser, a blinking mark, or a 1-2 frame UI fade/hover).
    private func biggest(scratch: Scratch) -> CGRect? {
        let count = hits.count
        if scratch.seen.count != count { scratch.seen = [Bool](repeating: false, count: count) }
        for i in 0..<count { scratch.seen[i] = hits[i] < 3 }
        return VideoPart.patch(seen: &scratch.seen, queue: &scratch.bfs).flatMap {
            $0.1.width * $0.1.height >= 0.015 * CGFloat(count) ? $0.1 : nil
        }
    }
    /// Protected video: macOS leaves it out of every picture, so there is a box of exact black, a fifth of the
    /// window or more and wider than tall. Most dark scenes are not exactly black; a black page has text in its
    /// box.
    static func blackBox(_ p: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ row: Int) -> Bool {
        guard w >= 16, h >= 16, row >= w * 4 else { return false }
        let count = rows * cols
        var lit = [Bool](repeating: false, count: count)
        for y in 0..<rows {
            let rowBase = (2 * y + 1) * h / (2 * rows) * row
            let outBase = y * cols
            for x in 0..<cols {
                let at = rowBase + (2 * x + 1) * w / (2 * cols) * 4
                lit[outBase + x] = p[at] | p[at + 1] | p[at + 2] != 0
            }
        }
        var bfs: [Int] = []
        bfs.reserveCapacity(256)
        guard let (n, box) = patch(seen: &lit, queue: &bfs) else { return false }
        return n * 5 >= count && CGFloat(n) >= 0.9 * box.width * box.height
            && box.width / CGFloat(cols) * CGFloat(w) > box.height / CGFloat(rows) * CGFloat(h)
    }
    /// The same for a video whose place r (pixels) the page itself told: any colour, as what shows is the page behind it.
    /// Only the middle is looked at, where no page keeps its buttons or subtitles, and every point must be the same: a
    /// dark scene has some noise, and a slide has words.
    static func blank(_ p: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ row: Int, in r: CGRect) -> Bool {
        let m = CGRect(
            x: r.minX + r.width * 0.15, y: r.minY + r.height * 0.2, width: r.width * 0.7, height: r.height * 0.55)
        guard row >= w * 4, CGRect(x: 0, y: 0, width: w, height: h).contains(m), m.width >= 32, m.height >= 18 else {
            return false
        }
        var first: (UInt8, UInt8, UInt8)?
        for y in 0..<36 {
            for x in 0..<64 {
                let at =
                    (Int(m.minY) + Int(m.height) * y / 36) * row + (Int(m.minX) + Int(m.width) * x / 64) * 4
                let c = (p[at], p[at + 1], p[at + 2])
                if let first, first != c { return false }
                first = c
            }
        }
        return true
    }
    /// The biggest patch of cells that are not `off` (`seen[i] == false`): how many, and its box in cells.
    private static func patch(seen: inout [Bool], queue: inout [Int]) -> (Int, CGRect)? {
        var best: (Int, CGRect)?
        let cols = VideoPart.cols
        let rows = VideoPart.rows
        for s in seen.indices where !seen[s] {
            queue.removeAll(keepingCapacity: true)
            queue.append(s)
            var k = 0
            var minX = s % cols
            var maxX = minX
            var minY = s / cols
            var maxY = minY
            seen[s] = true
            while let i = queue.popLast() {
                let x = i % cols
                let y = i / cols
                k += 1
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                if x > 0 {
                    let n = i - 1
                    if !seen[n] {
                        seen[n] = true
                        queue.append(n)
                    }
                }
                if x + 1 < cols {
                    let n = i + 1
                    if !seen[n] {
                        seen[n] = true
                        queue.append(n)
                    }
                }
                if y > 0 {
                    let n = i - cols
                    if !seen[n] {
                        seen[n] = true
                        queue.append(n)
                    }
                }
                if y + 1 < rows {
                    let n = i + cols
                    if !seen[n] {
                        seen[n] = true
                        queue.append(n)
                    }
                }
            }
            if k > best?.0 ?? 0 {
                best = (k, CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
            }
        }
        return best
    }
    /// Each side of r (pixels) goes out to the first line with no detail along the other two, or to the
    /// picture's edge. Again until nothing moves: a wider box has longer lines.
    static func grow(_ r: CGRect, _ p: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ row: Int) -> CGRect {
        guard w >= 16, h >= 16, row >= w * 4 else { return r }
        var l = max(0, Int(r.minX))
        var t = max(0, Int(r.minY))
        var e = min(w - 1, Int(r.maxX))
        var b = min(h - 1, Int(r.maxY))
        guard l < e, t < b else { return r }
        /// No step of more than 8 between neighbours of 64 points: a plain colour, or the soft glow some
        /// players throw around them.
        func plain(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Bool {
            var last = -1
            for i in 0..<64 {
                let v = Int(p[(y0 + (y1 - y0) * i / 63) * row + (x0 + (x1 - x0) * i / 63) * 4 + 1])
                if last >= 0, abs(v - last) > 8 { return false }
                last = v
            }
            return true
        }
        for _ in 0..<4 {
            let old = (l, t, e, b)
            while l > 0, !plain(l - 1, t, l - 1, b) { l -= 1 }
            while e < w - 1, !plain(e + 1, t, e + 1, b) { e += 1 }
            while t > 0, !plain(l, t - 1, e, t - 1) { t -= 1 }
            while b < h - 1, !plain(l, b + 1, e, b + 1) { b += 1 }
            if old == (l, t, e, b) { break }
        }
        // The patch is known to a cell only, so it can start a little outside the video: each side comes in
        // over lines that look like the one outside it, 1.5 cells at most.
        func like(_ x0: Int, _ y0: Int, _ u0: Int, _ v0: Int, dx: Int, dy: Int) -> Bool {
            var d = 0
            for i in 0..<64 {
                d += abs(
                    Int(p[(y0 + dy * i / 63) * row + (x0 + dx * i / 63) * 4 + 1])
                        - Int(p[(v0 + dy * i / 63) * row + (u0 + dx * i / 63) * 4 + 1]))
            }
            return d <= 64 * 4
        }
        func trim(_ most: Int, _ same: (Int) -> Bool) -> Int { (0..<most).first { !same($0) } ?? 0 }
        let cx = w * 3 / (2 * cols)
        let cy = h * 3 / (2 * rows)
        let x0 = l
        let y0 = t
        let x1 = e
        let y1 = b
        guard x1 - x0 > 4 * cx, y1 - y0 > 4 * cy else { return CGRect(x: l, y: t, width: e - l + 1, height: b - t + 1) }
        if x0 > 0 { l += trim(cx) { like(x0 + $0, y0, x0 - 1, y0, dx: 0, dy: y1 - y0) } }
        if x1 < w - 1 { e -= trim(cx) { like(x1 - $0, y0, x1 + 1, y0, dx: 0, dy: y1 - y0) } }
        if y0 > 0 { t += trim(cy) { like(x0, y0 + $0, x0, y0 - 1, dx: x1 - x0, dy: 0) } }
        if y1 < h - 1 { b -= trim(cy) { like(x0, y1 - $0, x0, y1 + 1, dx: x1 - x0, dy: 0) } }
        return CGRect(x: l, y: t, width: e - l + 1, height: b - t + 1)
    }
}
