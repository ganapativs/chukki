// Backgrounds: the theme's background (one layer group fixed to the window), the grid that moves with the canvas,
// and the depth effect. DESIGN.md section 2. While the view moves, layoutGrid() sets one position and layoutDepth()
// at most two opacities. Every picture is made at rest.
import AppKit
import CoreImage
import ScreenCaptureKit

/// Strength of a grid dot or line of rank r (0 = finest, 3 = every 8th) when the finer level has come in by u
/// (0...1). At each zoom doubling rank r becomes r-1 as u goes 0 to 1, so nothing pops. Every 4th dot of the
/// visible level is brighter (`major`).
func gridAlpha(_ r: Int, _ u: CGFloat, minor: CGFloat, major: CGFloat) -> CGFloat {
    [minor * u, minor, minor + (major - minor) * u, major][min(max(r, 0), 3)]
}

enum Backgrounds {
    // pictures over 4 ms are made here, never on the main thread
    static let queue = DispatchQueue(label: "chukki.backgrounds", qos: .userInitiated)
    static let ci = CIContext(options: [.cacheIntermediates: false])
    static var why = ""  // queue only: why the last Glass picture was not made
    // queue only: the last wallpaper ScreenCaptureKit gave (or its cached copy, for a swatch): Glass's only
    // source
    static var wall: CIImage?
    static let wallFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Chukki/wallpaper.jpg")

    static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    static func cg(_ c: [NSColor]) -> CGGradient {
        CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: c.map(\.cgColor) as CFArray, locations: nil)!
    }

    /// The picture of a bitmap theme for `size` points. A texture is its tile, a mesh a quarter of the size (a
    /// stretched blur), Halftone 1 pixel per `cell` points (nearest filter), Glass a quarter (a blur). nil:
    /// Glass without a readable desktop picture. shoot: the screen whose wallpaper Glass takes (nil = the
    /// last). at: Halftone's light (halftoneAt). cell: 1, 2 or 3 points (halftoneCell).
    static func backdrop(_ th: Theme, size: CGSize, shoot: CGRect? = nil, at: CGPoint = .zero, cell: CGFloat = 1)
        -> CGImage?
    {
        if let t = th.texture { return tile(t.kind, t.color) }
        switch th.backdrop {
        case .mesh(let blobs, let a):
            return mesh(CGSize(width: size.width / 4, height: size.height / 4), th.base, blobs, a)
        case .halftone(let lit):
            return halftone(
                CGSize(width: size.width / cell, height: size.height / cell), at: at, base: th.base, lit: lit)
        case .glass: return glass(CGSize(width: size.width / 4, height: size.height / 4), shoot: shoot)
        default: return nil
        }
    }

    /// A theme in small for its swatch in Settings (150x100 points): its light as a 600x400 point window has
    /// it, scaled down; its grid as at 50% zoom, a little stronger; and one small tile with shadow and edge.
    /// Halftone uses its cell size, a texture its tile at half size.
    static func swatch(
        _ th: Theme, size: CGSize, scale: CGFloat, gradient: Gradient, grid: GridStyle, cell: CGFloat = 1
    ) -> CGImage? {
        guard let c = context(Int(size.width * scale), Int(size.height * scale)) else { return nil }
        c.scaleBy(x: scale, y: scale)  // points from here, y up
        let all = CGRect(origin: .zero, size: size)
        var th = th
        let pic =
            th.bitmap
            ? backdrop(th, size: th.name == "Halftone" ? size : CGSize(width: 600, height: 400), cell: cell) : nil
        if let pic, let t = th.texture {  // the base, and the tile at half size over it at its own strength
            c.setFillColor(th.base.cgColor)
            c.fill(all)
            light(c, th, all, gradient)
            c.setAlpha(t.alpha)
            c.draw(
                pic,
                in: CGRect(
                    x: 0, y: 0, width: CGFloat(pic.width) / Texture.scale / 2,
                    height: CGFloat(pic.height) / Texture.scale / 2), byTiling: true)
            c.setAlpha(1)
        } else if let pic {
            c.interpolationQuality = th.name == "Halftone" ? .none : .high
            c.draw(pic, in: all)
            if th.name == "Glass" {
                c.setFillColor(gray: 0, alpha: 0.2)
                c.fill(all)
            }  // its dim as at 20% zoom
        } else {
            if th.bitmap { th = Theme.all[0] }  // Glass without a desktop picture shows Graphite, as the canvas does
            c.setFillColor(th.base.cgColor)
            c.fill(all)
            light(c, th, all, gradient)
        }
        // The grid as at 50% zoom: 20 points apart, a major line or dot every 4th, from the middle out.
        // Alphas 1.5 times the canvas's, at most 0.45.
        let k = (-4...4).map { CGFloat($0) }
        let alpha = { (major: Bool) in
            th.gridColor.withAlphaComponent(min(0.45, 1.5 * (major ? th.major : th.minor))).cgColor
        }
        let mid = CGPoint(x: size.width / 2, y: size.height / 2)
        let major = { (i: CGFloat) in Int(i) % 4 == 0 }
        for i in k where grid != .off {
            for j in k {
                let p = CGPoint(x: mid.x + 20 * i, y: mid.y + 20 * j)
                if grid == .dots {
                    c.setFillColor(alpha(major(i) && major(j)))
                    c.fillEllipse(in: CGRect(x: p.x - 0.75, y: p.y - 0.75, width: 1.5, height: 1.5))
                }
            }
            if grid == .lines {
                c.setFillColor(alpha(major(i)))
                // on a whole point: one device pixel
                c.fill(CGRect(x: mid.x + 20 * i, y: 0, width: Tokens.hairline, height: size.height))
                c.fill(CGRect(x: 0, y: mid.y + 20 * i, width: size.width, height: Tokens.hairline))
            }
        }
        // One small tile: 64x40 at (70, 20), radius 4, its shadow and its edge (Void: a brighter edge, it
        // has no shadow), and a bar where its name would be.
        let tile = CGRect(x: 70, y: 20, width: 64, height: 40)
        let shape = CGPath(roundedRect: tile, cornerWidth: 4, cornerHeight: 4, transform: nil)
        c.saveGState()
        c.setShadow(
            offset: CGSize(width: 0, height: -3 * scale), blur: 8 * scale,
            color: NSColor(white: 0, alpha: th.light ? 0.18 : 0.5).cgColor)  // shadow values are in pixels
        c.addPath(shape)
        c.setFillColor(th.light ? .white : hex(0x232428).cgColor)
        c.fillPath()
        c.restoreGState()
        c.addPath(
            CGPath(roundedRect: tile.insetBy(dx: 0.25, dy: 0.25), cornerWidth: 4, cornerHeight: 4, transform: nil))
        c.setLineWidth(Tokens.hairline)
        c.setStrokeColor(
            (th.light ? NSColor(white: 0, alpha: 0.10) : NSColor(white: 1, alpha: th.edge > 0 ? 0.18 : 0.10)).cgColor)
        c.strokePath()
        c.setFillColor(th.ink(Tokens.inks(light: th.light).tertiary).cgColor)
        c.fill(CGRect(x: 70, y: 64, width: 22, height: 3))
        return c.makeImage()
    }
    /// The theme's light into `r` of a context, as the canvas's CAGradientLayer draws it.
    static func light(_ c: CGContext, _ th: Theme, _ r: CGRect, _ gradient: Gradient) {
        let at = { (p: CGPoint) in CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height) }
        switch th.backdrop {
        case .radial(let light, let a, let b):  // an ellipse from start with radii end - start, in parts of the size
            c.saveGState()
            c.translateBy(x: at(a).x, y: at(a).y)
            c.scaleBy(x: abs(b.x - a.x) * r.width, y: abs(b.y - a.y) * r.height)
            c.drawRadialGradient(
                cg([light, th.base]), startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1,
                options: .drawsAfterEndLocation)
            c.restoreGState()
        case .axial:
            let (a, b) = gradient.points
            c.drawLinearGradient(
                cg(gradient.shown.colors), start: at(a), end: at(b),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        default: break
        }
    }

    /// A mesh: each blob a radial fade on the base, drawn at a quarter of the window and stretched (a smooth
    /// picture, so the blur is free). One step of noise, so the dark fades do not band: more showed as blotches
    /// once stretched.
    static func mesh(_ size: CGSize, _ base: NSColor, _ blobs: [Blob], _ alpha: CGFloat) -> CGImage? {
        let w = max(8, Int(size.width))
        let h = max(8, Int(size.height))
        guard let c = context(w, h) else { return nil }
        c.setFillColor(base.cgColor)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // 1 - smoothstep: a plain fade has a visible rim where it ends
        let soft = (0...8).map { i -> CGFloat in
            let u = CGFloat(i) / 8
            return 1 - u * u * (3 - 2 * u)
        }
        for b in blobs {
            let at = CGPoint(x: b.x * CGFloat(w), y: b.y * CGFloat(h))
            c.drawRadialGradient(
                cg(soft.map { b.color.withAlphaComponent(alpha * $0) }), startCenter: at, startRadius: 0, endCenter: at,
                endRadius: b.r * CGFloat(w), options: [])
        }
        grain(c)
        return c.makeImage()
    }
    /// A texture's tile in its own colour, alpha-shaped (the cell layer's opacity sets the strength), made once
    /// and kept, so a theme pick or a resize costs nothing. Contours: 384 pt (2.4 MB), height lines of 4 waves
    /// that fit the tile whole, so it joins at its edges. Waves: 4 x 4 fans, 256 x 128 pt (0.5 MB). Made on
    /// `queue` or the swatch's thread; the cache has a lock.
    static var tiles: [String: CGImage] = [:]
    static let tileLock = NSLock()
    static var wanted = ""  // under tileLock: the newest picture asked for (applyTheme)
    static func tile(_ kind: Texture, _ color: NSColor) -> CGImage? {
        tileLock.lock()
        defer { tileLock.unlock() }
        let col = color.usingColorSpace(.sRGB) ?? color
        let key = "\(kind) \(col.redComponent) \(col.greenComponent) \(col.blueComponent)"
        if let t = tiles[key] { return t }
        if tiles.count > 3 { tiles = [:] }  // a colour well sends every step of a drag: 2.4 MB each
        let pt = kind == .contours ? CGSize(width: 384, height: 384) : CGSize(width: 256, height: 128)
        let k = Texture.scale
        let w = Int(pt.width * k)
        let h = Int(pt.height * k)
        guard let c = context(w, h), let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let rgb = [col.redComponent, col.greenComponent, col.blueComponent].map { Double($0) }
        let put = { (q: UnsafeMutablePointer<UInt8>, a: Double) in
            q[0] = UInt8(a * rgb[0] * 255)
            q[1] = UInt8(a * rgb[1] * 255)
            q[2] = UInt8(a * rgb[2] * 255)
            q[3] = UInt8(a * 255)
        }  // premultiplied
        switch kind {
        // a line where the height crosses a level, 1.5 pixels wide whatever the slope; every 5th level at
        // full strength, the rest at 0.6
        case .contours:
            let waves: [(Double, Double, Double, Double)] = [
                (1, 0, 1, 0.3), (0, 2, 0.7, 1.9), (2, 1, 0.5, 4.1), (1, -3, 0.35, 2.4),
            ]  // x waves, y waves, height, phase
            let tau = 2 * Double.pi / Double(w)
            let levels = 9.0
            for y in 0..<h {
                let row = p + y * c.bytesPerRow
                for x in 0..<w {
                    var f = 0.0
                    var gx = 0.0
                    var gy = 0.0
                    for (a, b, amp, ph) in waves {
                        let t = tau * (a * Double(x) + b * Double(y)) + ph
                        f += amp * sin(t)
                        gx += amp * a * tau * cos(t)
                        gy += amp * b * tau * cos(t)
                    }
                    let v = f * levels
                    let n = v.rounded()
                    let d = abs(v - n) / max(1e-6, (gx * gx + gy * gy).squareRoot() * levels)  // pixels from the line
                    put(row + x * 4, min(1, max(0, 1.25 - d)) * (Int(n) % 5 == 0 ? 1 : 0.6))
                }
            }
        // seigaiha, the old Japanese sea: fans of radius 32 pt, each row half a fan along and over the one
        // above; those past the edges are drawn too, so the tile joins
        case .waves:
            c.scaleBy(x: k, y: k)
            c.setStrokeColor(col.cgColor)
            c.setLineWidth(1)
            for j in stride(from: 12, through: -3, by: -1) {
                for i in -1...4 {
                    let at = CGPoint(x: CGFloat(i) * 64 + (j % 2 == 0 ? 0 : 32), y: CGFloat(j) * 16)
                    let ring = { (r: CGFloat) in CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r) }
                    c.setBlendMode(.clear)
                    c.fillEllipse(in: ring(32))
                    c.setBlendMode(.normal)
                    for (r, a) in [(31.5, 1), (23.5, 0.7), (15.5, 0.5), (7.5, 0.35)] as [(CGFloat, CGFloat)] {
                        c.setAlpha(a)
                        c.strokeEllipse(in: ring(r))
                    }
                    c.setAlpha(1)
                }
            }
        }
        let img = c.makeImage()
        tiles[key] = img
        return img
    }
    /// One step up, down or none per pixel, the same every time.
    static func grain(_ c: CGContext) {
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return }
        var s: UInt32 = 0x9E37_79B9
        for y in 0..<c.height {
            let row = p + y * c.bytesPerRow
            for x in 0..<c.width {
                s ^= s << 13
                s ^= s >> 17
                s ^= s << 5  // xorshift: the same grain every time
                let n = Int(s % 3) - 1
                let q = row + x * 4
                q[0] = UInt8(clamping: Int(q[0]) + n)
                q[1] = UInt8(clamping: Int(q[1]) + n)
                q[2] = UInt8(clamping: Int(q[2]) + n)
            }
        }
    }

    /// Halftone: warm print. A Bayer 8x8 dither of lit cells (#3A352E) on #0A0A0A, densest at the lamp `at`
    /// (0...1 from the top left; halftoneAt), coverage 0.6 x (1 - d / 0.8)^1.2. One pixel per cell, nearest
    /// filter. At (0, 0) it gives the same bits as before the lamp could move (selfCheck).
    static let halftoneLit = hex(0x3A352E)
    static let bayer: [UInt8] = [
        0, 32, 8, 40, 2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26, 12, 44, 4, 36, 14, 46, 6, 38, 60, 28, 52, 20, 62,
        30, 54, 22,
        3, 35, 11, 43, 1, 33, 9, 41, 51, 19, 59, 27, 49, 17, 57, 25, 15, 47, 7, 39, 13, 45, 5, 37, 63, 31, 55, 23, 61,
        29, 53, 21,
    ]
    static func halftone(
        _ cells: CGSize, at: CGPoint = .zero, base: NSColor = hex(0x0A0A0A), lit: NSColor = halftoneLit
    ) -> CGImage? {
        let (on, off) = (bytes(lit), bytes(base))
        let w = max(8, Int(cells.width))
        let h = max(8, Int(cells.height))
        let cx = Double(at.x) * Double(w)
        let cy = Double(at.y) * Double(h)
        guard let c = context(w, h), let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for y in 0..<h {
            let row = p + y * c.bytesPerRow
            let dy = Double(y) - cy  // row 0 is the top of the picture
            for x in 0..<w {
                let dx = Double(x) - cx
                let d = ((dx * dx + dy * dy) / Double(w * w + h * h)).squareRoot()
                let v = 0.6 * pow(min(max(1 - d / 0.8, 0), 1), 1.2)
                let k = v * 64 > Double(bayer[(y % 8) * 8 + x % 8]) + 0.5 ? on : off
                let q = row + x * 4
                q[0] = k.0
                q[1] = k.1
                q[2] = k.2
                q[3] = 255
            }
        }
        return c.makeImage()
    }

    static func bytes(_ c: NSColor) -> (UInt8, UInt8, UInt8) {
        let s = c.usingColorSpace(.sRGB) ?? c
        let b = { (v: CGFloat) in UInt8(min(max(v * 255, 0), 255).rounded()) }
        return (b(s.redComponent), b(s.greenComponent), b(s.blueComponent))
    }

    /// Glass: the desktop picture, blurred (60 points of a full-size window) and 1.4x saturated, taken from the
    /// screen (shootWall, 2 s at most). The last one is kept as a small JPEG. The desktop file is never read:
    /// reading it from ~/Downloads blocks on macOS folder privacy and stalls this queue.
    static func glass(_ size: CGSize, shoot: CGRect? = nil) -> CGImage? {
        if let r = shoot, let w = shootWall(on: r, until: DispatchTime.now() + 2) { wall = w }
        // a swatch, or the picture could not be taken: the last one
        if wall == nil, let d = try? Data(contentsOf: wallFile) { wall = CIImage(data: d) }
        guard let w = wall else {
            if shoot == nil { why = "no wallpaper picture taken yet" }
            return nil
        }
        return blurred(w, size)
    }
    static func blurred(_ src: CIImage, _ size: CGSize) -> CGImage? {
        let w = max(8, size.width.rounded())
        let h = max(8, size.height.rounded())
        let k = max(w / src.extent.width, h / src.extent.height)
        let scaled = src.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let e = scaled.extent
        let img = scaled.transformed(by: CGAffineTransform(translationX: w / 2 - e.midX, y: h / 2 - e.midY))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 15).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.4])
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        return ci.createCGImage(img, from: img.extent)
    }
    /// The wallpaper of screen r (global, top-left origin) as macOS draws it: one picture of the "Wallpaper"
    /// window, 640 pixels wide, by ScreenCaptureKit (the app already has Screen Recording). No stream: one
    /// picture per theme pick or Space change, waited for until `end`. The last one is kept as a small JPEG.
    static func shootWall(on r: CGRect, until end: DispatchTime) -> CIImage? {
        var got: CGImage?
        let done = DispatchSemaphore(value: 0)
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in
            let area = { (w: SCWindow) -> CGFloat in
                let i = w.frame.intersection(r)
                return i.isNull ? 0 : i.width * i.height
            }
            // Not matched by owning app: the Dock owns the window up to macOS 26 and WindowManager on
            // macOS 27. It lies below the desktop icons on both.
            guard
                let w = c?.windows.filter({
                    $0.windowLayer < 0 && $0.title?.hasPrefix("Wallpaper") == true && area($0) > 0
                }).max(by: { area($0) < area($1) }),
                w.frame.width > 0
            else {
                done.signal()
                return
            }
            let cfg = SCStreamConfiguration()
            cfg.width = 640
            cfg.height = max(8, Int(640 * w.frame.height / w.frame.width))
            cfg.showsCursor = false
            SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg
            ) { img, _ in
                got = img
                done.signal()
            }
        }
        guard done.wait(timeout: end) == .success, let got else {
            why = "no wallpaper window to take a picture of"
            return nil
        }
        let img = CIImage(cgImage: got)
        try? FileManager.default.createDirectory(
            at: wallFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? ci.jpegRepresentation(of: img, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: [:])?.write(
            to: wallFile, options: .atomic)
        return img
    }
}

// Halftone's spreads (applyTheme): the layers with the new pictures while they spread, the newest last and on top.
// ponytail: file-wide, as there is one canvas; move them to CanvasView's stored state if a second canvas ever comes.
private var spreads: [CALayer] = []
private var inkLook = ("", false, false)  // inkLook: what paintInk last painted for (theme, contrast, solid glass)

extension CanvasView {
    /// Built once in init. Under the world: base colour, the light (two gradients, see layoutDepth) or a
    /// picture or a texture's tiles, Glass's dim, the grid, the vignette. One group fixed to the window, so a
    /// theme change is one pour or crossfade of it. The grid inside moves with the canvas through its
    /// replicator.
    func makeBackground() {
        let still = Chrome.still("position", "bounds", "contents", "opacity", "hidden")
        bg.frame = bounds
        bg.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        bg.actions = still
        for l in [wideGlow, glow, backdrop, texHost, dim, gridHost, vignette] {
            l.frame = bounds
            l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            l.actions = still
            bg.addSublayer(l)
        }
        // gridHost: a layer of the view's size round the grid, for the ripple's hole (the replicator itself
        // has no size)
        gridHost.addSublayer(gridRows)
        dim.backgroundColor = NSColor.black.cgColor
        vignette.type = .radial
        vignette.startPoint = CGPoint(x: 0.5, y: 0.5)
        vignette.endPoint = CGPoint(x: 1.21, y: 1.21)  // the corners are at radius 1
        vignette.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor, NSColor(white: 0, alpha: 0.45).cgColor]
        vignette.locations = [0, 0.35, 1]
        layer!.insertSublayer(bg, at: 0)
    }

    /// Puts the chosen theme on: background, grid and ink. animated: a 240 ms crossfade of the whole background
    /// (a fade is also right under Reduce Motion). A bitmap theme is drawn off the main thread first; the old
    /// background stays until it is ready, then this runs again.
    func applyTheme(animated: Bool = true) {
        let s = Settings.shared
        let chosen = s.theme
        let tint = s.string(Settings.tintKey(chosen))  // tint: your own colours for this theme
        // Reduce Transparency: Glass falls back to Graphite
        var th = chosen.name == "Glass" && solidMaterials ? Theme.named("Graphite") : chosen
        if th.bitmap {
            let at = th.name == "Halftone" ? s.halftoneAt : .zero
            let cell = s.halftoneCell
            let size = bounds.size
            let key =
                th.texture != nil
                ? "\(th.name) \(tint)"
                : "\(th.name) \(tint) \(Int(size.width))x\(Int(size.height))"
                    + (th.name == "Halftone" ? " \(cell) \(at.x),\(at.y)" : "")  // a tile does not depend on the size
            guard picKey == key else {
                guard picWanted != key, size.width > 0, size.height > 0 else { return }
                picWanted = key
                let screen = window?.screen ?? NSScreen.main
                let t = th
                let shoot =
                    th.name == "Glass" && wallStale
                    ? (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map(
                        CGDisplayBounds) : nil
                if shoot != nil { wallStale = false }
                Backgrounds.tileLock.withLock { Backgrounds.wanted = key }
                Backgrounds.queue.async { [weak self] in
                    // a newer one is asked for: a drag in a colour well never queues up
                    guard Backgrounds.tileLock.withLock({ Backgrounds.wanted == key }) else { return }
                    let t0 = CACurrentMediaTime()
                    let img = Backgrounds.backdrop(t, size: size, shoot: shoot, at: at, cell: cell)
                    let ms = Int((CACurrentMediaTime() - t0) * 1000)
                    let why = Backgrounds.why
                    DispatchQueue.main.async {
                        guard let self, self.picWanted == key else { return }
                        log(
                            "theme: \(t.name) background \(img.map { "\($0.width)x\($0.height) px" } ?? "not made") in \(ms) ms off the main thread"
                                + (img == nil ? "; \(why): Graphite's background instead" : ""))
                        self.picKey = key
                        self.picture = img
                        // said under the swatches (fix list item 6)
                        if t.name == "Glass" { Settings.shared.glassNote = img == nil ? Copy.Pref.glassFallback : "" }
                        self.applyTheme(animated: animated)
                    }
                }
                return
            }
            if picture == nil { th = Theme.named("Graphite") }  // Glass without a readable desktop picture
        }
        let style = s.gridStyle
        let look = "\(th.name) \(style) \(s.string("gradient")) \(tint) \(picKey ?? "")"
        endRipple()  // its rings are cut from the look that goes
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Halftone's light moved (a click on the canvas): the picture's key, the last word of the look, is
        // all that changed.
        let moved =
            animated && th.name == "Halftone" && shownLook?.hasPrefix("Halftone ") == true
            && shownLook?.split(separator: " ").last != look.split(separator: " ").last
        if !moved || calm { endSpread() }  // a spread that runs ends now: its new picture is the look that goes
        if moved, calm {  // Reduce Motion: the picture crossfades (the calm fade)
            let a = CABasicAnimation(keyPath: "contents")
            a.fromValue = backdrop.contents
            a.duration = Tokens.calmFade
            a.timingFunction = easeOut
            backdrop.add(a, forKey: "light")
        } else if moved {  // The new light spreads from the click as a
            // Circle over the old picture (Tokens.lightSpread), cell-sharp. The old picture stays on
            // the backdrop; the new one is on a layer above it, under a plain circle mask that only
            // scales (a path mask over the whole view would be drawn again on each frame).
            let f = CALayer()
            f.frame = backdrop.frame
            f.contents = picture
            f.magnificationFilter = .nearest
            let b = f.bounds
            let p = CGPoint(x: s.halftoneAt.x * b.width, y: (1 - s.halftoneAt.y) * b.height)
            let r =
                [
                    CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY),
                    CGPoint(x: b.maxX, y: b.maxY),
                ].map { hypot($0.x - p.x, $0.y - p.y) }.max()! + 2
            let m = CALayer()
            m.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
            m.position = p
            m.cornerRadius = r
            m.backgroundColor = NSColor.black.cgColor
            let a = CABasicAnimation(keyPath: "transform.scale")
            a.fromValue = 4 / r
            a.toValue = 1
            a.duration = Tokens.lightSpread
            a.timingFunction = Tokens.lightCurve
            m.add(a, forKey: "light")
            f.mask = m
            backdrop.superlayer?.insertSublayer(f, above: spreads.last ?? backdrop)
            spreads.append(f)  // a click during a spread: its circle starts now, over the one that runs
            DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.lightSpread) { [weak self] in self?.endSpread(f) }
        } else if animated, let shown = shownLook, look != shownLook {
            // A new theme pours in from the swatch you clicked (signature move 1); a new grid or depth,
            // and any change under Reduce Motion, crossfades.
            if !calm, !shown.hasPrefix(th.name + " ") {
                pour(from: pourAt ?? CGPoint(x: bounds.midX, y: bounds.midY))
            } else {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = Tokens.themeChange
                fade.timingFunction = easeOut
                bg.add(fade, forKey: "theme")
            }
        }
        pourAt = nil
        bg.backgroundColor = th.base.cgColor
        layer!.backgroundColor = th.base.cgColor
        glow.isHidden = false
        glow.locations = nil
        vignette.isHidden = !s.bool("depth") || calm
        var wide = false
        switch th.backdrop {
        // the lamp, and a wider, dimmer one for the zoomed-out view (layoutDepth): radii 1.8 times, 60% of
        // the light
        case .radial(let light, let a, let b):
            wide = true
            for (l, k, c) in [(glow, 1.0, light), (wideGlow, 1.8, mix(light, over: th.base, 0.6))]
                as [(CAGradientLayer, CGFloat, NSColor)]
            {
                l.type = .radial
                l.colors = [c.cgColor, th.base.cgColor]
                l.locations = nil
                l.startPoint = a
                l.endPoint = CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
            }
        case .axial:
            let g = s.gradient.shown
            glow.type = .axial
            glow.colors = g.colors.map(\.cgColor)
            (glow.startPoint, glow.endPoint) = g.points
        default: glow.isHidden = true
        }
        // the pull-back light is part of the depth effect
        wideGlow.isHidden = !wide || glow.isHidden || vignette.isHidden
        if wideGlow.isHidden { glow.opacity = 1 }
        backdrop.isHidden = !th.bitmap || th.texture != nil
        // a spread puts its picture there at its end (endSpread)
        if spreads.isEmpty { backdrop.contents = th.bitmap && th.texture == nil ? picture : nil }
        putTexture(th)
        // Halftone's cells stay square and sharp
        backdrop.magnificationFilter = th.name == "Halftone" ? .nearest : .linear
        dim.isHidden = th.name != "Glass"
        // Black at 0.45 turns Paper's corners grey, like dirt on the page. Paper gets a weak warm tint
        // instead: the edge of a sheet under a lamp.
        let edge = th.light ? hex(0x8C7650, 0.12) : NSColor(white: 0, alpha: 0.45)
        vignette.colors = [edge.withAlphaComponent(0).cgColor, edge.withAlphaComponent(0).cgColor, edge.cgColor]
        let g = (style: style, color: th.gridColor, minor: th.minor, major: th.major)
        if gridLook != g {
            gridLook = g
            gridPictures = [:]
            gridStep = -1
            gridP = -1
        }
        gridRows.isHidden = style == .off
        // The ink depends on these three only: a grid, depth or colour-well step (gradient) changes none,
        // and paintInk costs 1 to 3 ms (estimated). The light moving needs no ink either.
        let ik = (th.name, highContrast, solidMaterials)
        if !moved, ik != inkLook {
            inkLook = ik
            paintInk(th)
        }
        CATransaction.commit()
        layoutGrid()
        layoutDepth()
        if shownLook != look {
            log(
                "theme: \(th.name), grid \(style.rawValue.lowercased())\(animated && shownLook != nil ? calm || shownLook!.hasPrefix(th.name + " ") ? ", crossfade" : ", pour" : "")"
            )
        }
        shownLook = look
    }

    /// A texture theme's tile, repeated over the window: a cell layer in a row of cells in a column of rows, as
    /// the grid is. Made once per theme and size, never per frame. Only the cell's opacity is the theme's
    /// strength (a replicator with an opacity would draw the whole window off screen). With another theme or
    /// none, the layers go.
    func putTexture(_ th: Theme) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        texHost.sublayers = nil
        guard let t = th.texture, let pic = picture, bounds.width > 0 else {
            texHost.isHidden = true
            return
        }
        texHost.isHidden = false
        let size = CGSize(width: CGFloat(pic.width) / Texture.scale, height: CGFloat(pic.height) / Texture.scale)
        let rows = CAReplicatorLayer()
        let row = CAReplicatorLayer()
        let cell = CALayer()
        for l in [rows, row, cell] {
            l.anchorPoint = .zero
            l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "opacity": NSNull()]
        }
        cell.bounds = CGRect(origin: .zero, size: size)
        cell.contents = pic
        cell.contentsScale = Texture.scale
        cell.opacity = Float(t.alpha)
        cell.magnificationFilter = .nearest
        row.instanceCount = Int((bounds.width / size.width).rounded(.up))
        row.instanceTransform = CATransform3DMakeTranslation(size.width, 0, 0)
        rows.instanceCount = Int((bounds.height / size.height).rounded(.up))
        rows.instanceTransform = CATransform3DMakeTranslation(0, size.height, 0)
        rows.addSublayer(row)
        row.addSublayer(cell)
        texHost.addSublayer(rows)
    }

    /// Signature move 1, the pour (DESIGN.md 12, item 5). In applyTheme's transaction the old look (not its
    /// grid) is copied to a still layer under the grid, and a hole in it grows from point p to the farthest
    /// corner in 520 ms. The new grid fades in at 60%, over 160 ms. Render-server animations only.
    func pour(from p: CGPoint) {
        let old = CALayer()
        old.frame = bounds
        old.backgroundColor = bg.backgroundColor
        for l in [wideGlow, glow, backdrop, texHost, dim] where !l.isHidden {
            let c: CALayer
            if l === texHost {
                c = CALayer()
                for t in l.sublayers ?? [] {
                    t.removeFromSuperlayer()
                    c.addSublayer(t)
                }
            }  // the old tiles go with the old look; putTexture makes the new ones
            else if let g = l as? CAGradientLayer {
                let n = CAGradientLayer()
                n.type = g.type
                n.colors = g.colors
                n.locations = g.locations
                n.startPoint = g.startPoint
                n.endPoint = g.endPoint
                c = n
            } else {
                c = CALayer()
                c.contents = l.contents
                c.magnificationFilter = l.magnificationFilter
                c.backgroundColor = l.backgroundColor
            }
            c.frame = bounds
            c.opacity = l.opacity
            old.addSublayer(c)
        }
        let r =
            [
                CGPoint(x: 0, y: 0), CGPoint(x: bounds.width, y: 0), CGPoint(x: 0, y: bounds.height),
                CGPoint(x: bounds.width, y: bounds.height),
            ].map { hypot($0.x - p.x, $0.y - p.y) }.max()! + 2
        let hole = { (k: CGFloat) -> CGPath in
            let h = CGMutablePath()
            h.addRect(self.bounds)
            h.addEllipse(in: CGRect(x: p.x - k, y: p.y - k, width: 2 * k, height: 2 * k))
            return h
        }
        let m = CAShapeLayer()
        m.fillRule = .evenOdd
        m.path = hole(r)
        let a = CABasicAnimation(keyPath: "path")
        a.fromValue = hole(r * 0.02)
        a.toValue = m.path
        a.duration = Tokens.pour
        a.timingFunction = easeOut
        m.add(a, forKey: "pour")
        old.mask = m
        bg.insertSublayer(old, below: gridHost)
        let g = CABasicAnimation(keyPath: "opacity")
        g.fromValue = 0
        g.toValue = 1
        g.beginTime = CACurrentMediaTime() + Tokens.pour * 0.6
        g.duration = Tokens.pour * 0.4
        g.fillMode = .backwards
        gridRows.add(g, forKey: "pour")
        DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.pour) { old.removeFromSuperlayer() }
    }

    /// A click on the empty canvas (mouseUp): Halftone's light moves there, in any other theme the ripple runs.
    /// Not on a panel, card, toolbar, map or the HUD (subviews; the map and a state card's text send their
    /// clicks to the canvas, see hitTest), not under a modal, not while the pointer is in a tile.
    func clickBackground(at p: CGPoint) {
        guard modal == nil, inside == nil, !subviews.contains(where: { !$0.isHidden && $0.frame.contains(p) }) else {
            return
        }
        poke(at: p)
    }
    /// One click, one circle. Halftone: its light spreads from the click, and that is all; the ripple ran over
    /// it for 0.15 s longer, and a click during a spread waited for its end. Every other theme: the ripple of
    /// its grid.
    func poke(at p: CGPoint) { if Settings.shared.theme.name == "Halftone" { moveLight(to: p) } else { ripple(at: p) } }
    /// Moves Halftone's light to view point p. That is the halftoneAt setting, whose change makes the picture
    /// again off the main thread (applyTheme) and spreads it in. The setting keeps 3 decimals (Settings.set),
    /// so a click on the same spot makes no new picture.
    func moveLight(to p: CGPoint) {
        guard Settings.shared.theme.name == "Halftone", bounds.width > 0, bounds.height > 0 else { return }
        // from the top left, as the picture's rows run
        Settings.shared.set("halftoneAt", "\(p.x / bounds.width),\(1 - p.y / bounds.height)")
    }
    /// A spread's end: its picture goes on the backdrop, and its layer and all below it go, in one transaction,
    /// so no frame shows neither. No f: every spread ends now.
    func endSpread(_ f: CALayer? = nil) {
        guard let i = f.map({ l in spreads.firstIndex { $0 === l } }) ?? spreads.indices.last else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.contents = spreads[i].contents
        spreads[...i].forEach { $0.removeFromSuperlayer() }
        spreads.removeSubrange(...i)
        CATransaction.commit()
    }
    /// The ripple (DESIGN.md 12, item 7). The grid round view point p is cut into Tokens.Ripple.rings rings,
    /// each pushed out and back, later and weaker the farther out. A hole in the real grid hides the still
    /// dots. One picture and ring layers per click, render-server animations. No ripple without a grid (Void,
    /// or off), in Halftone (poke), or with Reduce Motion.
    func ripple(at p: CGPoint) {
        endRipple()
        let R = Tokens.Ripple.self
        let k = window?.backingScaleFactor ?? 2
        // whole device pixels: the rings lie on the still grid's pixels
        let p = CGPoint(x: (p.x * k).rounded() / k, y: (p.y * k).rounded() / k)
        guard Settings.shared.bool("ripple"), !calm, !gridRows.isHidden, let cell = gridPictures[gridStep],
            let c = Backgrounds.context(Int(2 * R.radius * k), Int(2 * R.radius * k))
        else { return }
        c.scaleBy(x: k, y: k)
        c.translateBy(x: R.radius - p.x, y: R.radius - p.y)  // view points from here on
        c.draw(cell, in: CGRect(origin: gridRows.position, size: gridCell.bounds.size), byTiling: true)
        guard let patch = c.makeImage() else { return }
        let host = CALayer()
        let w = R.radius / CGFloat(R.rings)
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in if self?.rippleHost === host { self?.endRipple() } }
        for i in 0..<R.rings {
            let out = CGFloat(i + 1) * w
            let l = CALayer()
            let m = CAShapeLayer()
            let ring = CGMutablePath()
            l.frame = CGRect(x: p.x - out, y: p.y - out, width: 2 * out, height: 2 * out)
            l.contents = patch
            l.contentsRect = CGRect(
                x: 0.5 - out / (2 * R.radius), y: 0.5 - out / (2 * R.radius), width: out / R.radius,
                height: out / R.radius)  // its square of the picture, about the middle
            ring.addEllipse(in: l.bounds)
            if i > 0 { ring.addEllipse(in: l.bounds.insetBy(dx: w, dy: w)) }
            m.path = ring
            m.fillRule = .evenOdd
            l.mask = m
            l.shouldRasterize = true
            // the masked ring is drawn once; each frame of its move is then one composite, not a masked
            // pass
            l.rasterizationScale = k
            // A scale about the click: this ring's outer edge goes out by R.push points, less the
            // farther out (0 at the last ring), and never by more than R.stretch of its radius. Near
            // the click a ring would otherwise grow by a third, and its dots with it, giving a lens and
            // not a wave. The most is about 6 points, 75 points out.
            let push = min(R.push * (1 - CGFloat(i) / CGFloat(R.rings - 1)), R.stretch * out) / out
            let a = CAKeyframeAnimation(keyPath: "transform.scale")
            let inOut = CAMediaTimingFunction(name: .easeInEaseOut)
            // Out, back past rest, settle. The way out starts soft: with a hard start two rings 16 ms
            // apart were up to 3 points apart at their seam, and a dot split.
            a.values = [1, 1 + push, 1 - push * 0.35, 1]
            a.keyTimes = [0, 0.3, 0.68, 1]
            a.timingFunctions = [inOut, inOut, easeOut]
            a.duration = R.ring
            a.beginTime = now + Double(i) * R.gap
            l.add(a, forKey: "ripple")
            host.addSublayer(l)
        }
        let hole = CAShapeLayer()
        let h = CGMutablePath()  // the real grid has a hole where the rings are: each dot shows once
        h.addRect(bounds)
        h.addEllipse(in: CGRect(x: p.x - R.radius, y: p.y - R.radius, width: 2 * R.radius, height: 2 * R.radius))
        hole.path = h
        hole.fillRule = .evenOdd
        gridHost.mask = hole
        bg.insertSublayer(host, above: gridHost)
        rippleHost = host
        rippleCam = cam  // under the vignette, so the rings are lit as the mesh round them
        CATransaction.commit()
    }
    /// The rings go and the real grid is whole again: at the ripple's end, and at once when the view moves, the
    /// window's size changes or a theme comes on.
    func endRipple() {
        guard let h = rippleHost else { return }
        rippleHost = nil
        h.removeFromSuperlayer()
        gridHost.mask = nil
    }

    /// The theme's ink on the app's own text and icons: name strips, HUD, toolbar, map. Paper is light, so the
    /// window's glass and menus are too.
    func paintInk(_ th: Theme) {
        ink = th.ink
        shadowRest = th.shadow
        shadowLift = th.light ? 0.4 : 1  // Paper: shadow 0.24, dragged 0.30. Void: no shadow
        // every theme has a hairline edge (Theme.edge); Increase Contrast lifts it
        tileEdge = highContrast ? max(th.edge, 0.3) : th.edge
        // One look for every mark of the strip: 11 points, medium. Centre: `scope`, a target, which says
        // "bring this to the middle" (the zoom-to-fit glass read as zoom; ; `viewfinder` where the system
        // has none.
        let mark = { (ink: NSColor, symbol: String, what: String) in
            Chrome.mark(ink, symbol, what, size: 11, weight: .medium)
        }
        closeMark = mark(th.ink(Tokens.inkSecondary), "xmark", Copy.Strip.closeMark)
        headMarks = [
            "focus": mark(th.ink(Tokens.inkSecondary), "arrow.up.left.and.arrow.down.right", Copy.Strip.focusMark),
            "more": mark(th.ink(Tokens.inkSecondary), "ellipsis", Copy.Tip.tileMore),
            "pin": mark(Tokens.accent, "bolt.fill", Copy.Strip.pinTip),
            "saver": mark(th.ink(Tokens.inkSecondary), "leaf.fill", Copy.Strip.saver),
            "audio": mark(th.ink(Tokens.inkPrimary), "speaker.wave.2.fill", Copy.Strip.audio),
            "audioPin": mark(Tokens.accent, "speaker.wave.2.fill", Copy.Strip.audioPinTip),
            "recording": mark(.systemRed, "record.circle.fill", Copy.Strip.recording),
        ].compactMapValues { $0 }
        stackMark = Chrome.mark(th.ink(Tokens.inkSecondary), "square.stack", Copy.Strip.stackMark)
        ringWidth = Tokens.focusRing
        paintRing()
        hover(nil)
        layoutRing()  // Increase Contrast: a heavier ring. Read here, not per frame
        window?.appearance = NSAppearance(named: th.light ? .aqua : .darkAqua)
        timeClock.paint(th.ink)
        for t in tiles.values {
            t.label.foregroundColor = th.ink(t === hovered ? Tokens.inkPrimary : Tokens.inkSecondary).cgColor
            t.closer.contents = closeMark
            t.focusMark.contents = headMarks["focus"]
            t.moreMark.contents = headMarks["more"]
            updateStateMark(t)
            t.shadow.opacity = drag?.tile === t ? shadowLift : shadowRest
            paintCap(t)
            paintBadge(t)
            paintOpener(t)
            paintColour(t)
        }
        paintShade()
        // ponytail: a placeholder's face keeps the theme it was made in; it lasts 12 s at most
        for t in loaders { t.label.foregroundColor = th.ink(Tokens.inkSecondary).cgColor }
        repaintMarks()  // a window you moved out stays out for hours
        mapTitle.foregroundColor = th.ink(Tokens.inkPrimary).cgColor
        mapZoom.foregroundColor = th.ink(Tokens.inkPrimary).cgColor
        for (id, l) in mapBlocks {
            l.backgroundColor =
                (tiles[id].flatMap(colour)?.withAlphaComponent(Tokens.mapColour) ?? th.ink(Chrome.mapBlock)).cgColor
        }
        for (panel, radius) in [(map, mapRadius), (toolbar, Tokens.Radius.toolbar)] {
            guard let panel else { continue }
            var content = panel.subviews.first
            var system = false
            if #available(macOS 26.0, *), let g = panel as? NSGlassEffectView {
                content = g.contentView
                system = true
            }
            content?.wantsLayer = true
            content?.layer?.cornerRadius = radius
            // Reduce Transparency: solid, not glass
            content?.layer?.backgroundColor = solidMaterials ? Tokens.solid(light: th.light).cgColor : nil
            // its edge for the new theme and the contrast setting
            if let content { machine(content, th, system: system) }
            for case let b as Press in content?.subviews ?? [] where b.image != nil {
                b.contentTintColor = th.ink(Tokens.inkPrimary)
                b.hoverInk = th.ink
            }
        }
        paintLock()  // closed, it stands on the accent's fill in its own ink
        paintZen(th)
        mini?.paintPipBar(th)
        // The selection bar, the coach line and the state card are made again in the new ink.
        if let b = playBar {
            playBar = nil
            b.removeFromSuperview()
            layoutPlay()
        }  // PlayBar.swift
        if pickBar != nil { layoutPickBar() }
        if coach != nil { showCoach() }
        if stateView != nil {
            shownCard = ""
            checkState()
        }
    }

    // The grid lies on the canvas and moves with it. Zooming out fades every second dot or line, so on screen
    // they stay 20 to 40 points apart and nothing pops. A move is one change of position; a zoom changes one
    // small cached picture, repeated by the system.
    func layoutGrid() {
        guard bounds.width > 0, !gridRows.isHidden else { return }
        var p = 40 * cam.scale  // points on the screen between the finest dots
        while p < 20 { p *= 2 }
        while p >= 40 { p /= 2 }
        let side = 8 * p  // one picture holds 8 x 8 steps
        // 8 pictures for one doubling of the zoom, made once and kept. Between two of them the size of a
        // dot and the fade of the finer level differ by under 5%. Making a new picture on every frame of a
        // zoom cost 0.5 to 1.6 ms of this app's part of each frame.
        let i = min(7, max(0, Int(log2(p / 20) * 8)))
        if i != gridStep {
            gridStep = i
            if gridPictures[i] == nil {
                let q = 20 * pow(2, (CGFloat(i) + 0.5) / 8)
                let u = (q - 20) / 20
                let n = Int((16 * q).rounded())
                let k = CGFloat(n) / (8 * q)  // u: how far the finer level has come in
                let g = gridLook
                // picture index 0 lies on a world multiple of 8 steps
                let rank = { (a: Int) in a % 8 == 0 ? 3 : a % 4 == 0 ? 2 : a % 2 == 0 ? 1 : 0 }
                if let c = Backgrounds.context(n, n) {
                    if g.style == .lines {  // 1 pixel lines; index 8 is index 0 of the next picture
                        for a in 0..<8 {
                            c.setFillColor(
                                g.color.withAlphaComponent(gridAlpha(rank(a), u, minor: g.minor, major: g.major))
                                    .cgColor)
                            c.fill(CGRect(x: CGFloat(a) * q * k, y: 0, width: 1, height: CGFloat(n)))
                            c.fill(CGRect(x: 0, y: CGFloat(a) * q * k, width: CGFloat(n), height: 1))
                        }
                    } else {
                        for a in 0...8 {
                            for b in 0...8 {  // dots on the edges are halves; the next picture draws the other half
                                c.setFillColor(
                                    g.color.withAlphaComponent(
                                        gridAlpha(min(rank(a), rank(b)), u, minor: g.minor, major: g.major)
                                    ).cgColor)
                                c.fillEllipse(
                                    in: CGRect(
                                        x: CGFloat(a) * q * k - 2.2, y: CGFloat(b) * q * k - 2.2, width: 4.4,
                                        height: 4.4))
                            }
                        }
                    }
                    gridPictures[i] = c.makeImage()
                }
            }
            gridCell.contents = gridPictures[i]
        }
        if abs(gridP - p) > 0.001 {
            gridP = p
            gridCell.bounds.size = CGSize(width: side, height: side)
            gridRow.instanceCount = Int(((bounds.width + side) / side).rounded(.up)) + 1
            gridRow.instanceTransform = CATransform3DMakeTranslation(side, 0, 0)
            gridRows.instanceCount = Int(((bounds.height + side) / side).rounded(.up)) + 1
            gridRows.instanceTransform = CATransform3DMakeTranslation(0, side, 0)
        }
        func start(_ o: CGFloat) -> CGFloat {
            let m = o.truncatingRemainder(dividingBy: side)
            return m > 0 ? m - side : m
        }  // a picture's corner lies on a world multiple of 8 steps
        gridRows.position = CGPoint(x: start(cam.offset.x), y: start(cam.offset.y))
    }

    /// Per frame, in apply()'s transaction: the vignette grows as you zoom out (0 at 100%, full at 20%), and
    /// Glass's dim deepens as you zoom in (0.20 to 0.50). Signature move 2, the pull-back light: the lamp of a
    /// radial theme gives way to a wider, dimmer one as you zoom out, like a camera pulling back. One opacity.
    func layoutDepth() {
        let u = Float(min(max(log(cam.scale / 0.2) / log(5), 0), 1))  // 0 at 20% zoom, 1 at 100%
        if !vignette.isHidden, abs(vignette.opacity - (1 - u)) > 0.004 { vignette.opacity = 1 - u }
        if !wideGlow.isHidden, abs(glow.opacity - u) > 0.004 { glow.opacity = u }
        if !dim.isHidden, abs(dim.opacity - (0.2 + 0.3 * u)) > 0.004 { dim.opacity = 0.2 + 0.3 * u }
    }

    /// Depth on a jump (Tokens.Flight): on a long flight the other tiles fade to 0.72 and back from 95% of the
    /// way (tick). Additive render-server animations, so a hidden name strip stays hidden. A short jump does
    /// not dim. A jump while dimmed lifts only its new target (animations start from depthNow, so no flash to
    /// 1).
    func depthDip(except t: Tile) {
        guard Settings.shared.bool("depth"), !calm, fly?.long == true || dipped else { return }
        let F = Tokens.Flight.self
        for o in tiles.values {
            for l in [o.layer, o.strip] { depth(l, to: o === t ? 0 : -F.dim, o === t ? F.dimOut : F.dimIn) }
        }
        dipped = true
    }
    func depthLift() {
        dipped = false
        for o in tiles.values { for l in [o.layer, o.strip] { depth(l, to: 0, Tokens.Flight.dimOut) } }
    }
    /// One layer's dim to `v` (0 = none) from where it is now. A layer already on its way to v keeps its animation.
    func depth(_ l: CALayer, to v: CGFloat, _ d: Double) {
        if let a = l.animation(forKey: "depth") as? CABasicAnimation,
            (a.toValue as? NSNumber).map({ abs(CGFloat($0.doubleValue) - v) < 1e-6 }) == true
        {
            return
        }
        let now = depthNow(l)
        guard abs(now - v) > 1e-6 else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.isAdditive = true
        a.fromValue = now
        a.toValue = v
        a.duration = d
        a.timingFunction = cubicOut
        a.beginTime = CACurrentMediaTime()
        a.fillMode = .both
        a.isRemovedOnCompletion = v == 0
        l.add(a, forKey: "depth")
    }
    /// The dim a layer shows now: its animation's value at this instant, on the same cubic ease-out curve it runs on.
    func depthNow(_ l: CALayer) -> CGFloat {
        guard let a = l.animation(forKey: "depth") as? CABasicAnimation, let f = a.fromValue as? NSNumber,
            let to = a.toValue as? NSNumber, a.duration > 0
        else { return 0 }
        let u = min(max((CACurrentMediaTime() - a.beginTime) / a.duration, 0), 1)
        let e = 1 - pow(1 - u, 3)
        return CGFloat(f.doubleValue + (to.doubleValue - f.doubleValue) * e)
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        settled = false  // the pass at rest sizes the mini player to the new view
        playBar?.place()
        layoutToolbar()
        if pickBar != nil { layoutPickBar() }  // words or symbols, by the room there is
        lens.bounds = bounds
        // its middle is the window's: the 0.985 of a modal shrinks toward it
        lens.position = CGPoint(x: bounds.midX, y: bounds.midY)
        guard bg.superlayer != nil else { return }
        endRipple()
        gridP = -1
        layoutGrid()  // the grid's counts follow the window's size
        // a few layers, so also while you drag the edge
        if Settings.shared.theme.texture != nil { putTexture(Settings.shared.theme) }
        // a bitmap background is made again for the new size, once
        if !inLiveResize, Settings.shared.theme.bitmap { applyTheme(animated: false) }
    }
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if Settings.shared.theme.bitmap { applyTheme(animated: false) }
    }

    /// Glass after a Space change: a new picture of that Space's wallpaper, at rest (no picture while the view
    /// moves or a tile is dragged).
    func glassAgain() {
        guard Settings.shared.theme.name == "Glass", !solidMaterials else { return }
        guard fly == nil, steering == nil, drag == nil else {
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.glassAgain() }
        }
        wallStale = true
        picKey = nil
        picWanted = nil
        applyTheme()
    }
    func settingChanged(_ key: String) {
        let s = Settings.shared
        switch key {
        // a picture that failed (Glass) is tried again when you pick a theme. The pour starts at the
        // pointer: on the swatch, when you clicked one
        case "theme":
            if picture == nil {
                picKey = nil
                picWanted = nil
            }
            // the stage's floor shows in a focused tile's clear corners (a part of the stage)
            floors.forEach { $0.backgroundColor = Tokens.placeholder(light: s.theme.light) }
            // The tile's own colour shows in a window picture's clear corners.
            for t in tiles.values { t.layer.backgroundColor = Tokens.placeholder(light: s.theme.light).cgColor }
            if s.theme.name == "Glass" {
                wallStale = true
                picKey = nil
                picWanted = nil
            }  // a pick of Glass takes the wallpaper again
            if SettingsWindow.window?.isKeyWindow == true, let w = window {
                let p = convert(w.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
                pourAt = CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
            }
            hideBars()
            hideHead()
            applyTheme()  // focus's title is drawn in the old theme's ink
        case "gridStyle", "depth", "halftoneAt", "halftoneCell": applyTheme()
        case _ where key == "gradient" || key.hasPrefix(Settings.tints):
            paintShade()
            applyTheme(animated: false)  // a colour well sends every step of a drag: no crossfade per step
        case "motion":
            applyTheme(animated: false)
            playBar?.hear()
        case "showMap":
            if !Settings.shared.bool("showMap") {
                map?.isHidden = true
                map?.alphaValue = 0
            } else {
                layoutMap()
                shapeMap()
                fadeBars()
            }
            layoutShelf()
        case "mapOpen": overMap(nil)
        case "focusBackdrop":
            updateNearShade()
        case "clock": layoutClock()
        case "toolbarPlace":
            layoutToolbar()
            layoutClock()
            layoutZen()
            fadeBars()
            if pickBar != nil { layoutPickBar() }
        case "liveWindows": setLive()
        case "playBar": layoutPlay()
        case "equalizer", "eqLook", "eqSmall", "eqColours":
            playBar?.restyle()
            if pickBar != nil { layoutPickBar() }  // it stands beside the bar
        case "batterySaver": settled = false  // the next pass at rest asks the battery again
        case "hotKeyMods":
            toolTips()
            if coach != nil { showCoach() }
            switcher?.filter()  // every key cap shows the new modifiers
        default: break
        }
    }
}
