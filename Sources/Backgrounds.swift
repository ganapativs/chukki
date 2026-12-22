// Backgrounds: the theme's background (one layer group fixed to the window, with optional far/mid/near 3D parallax
// planes), the grid that moves with the canvas, and the depth effect. DESIGN.md section 2. While the view moves,
// layoutGrid() sets one position and layoutDepth() sets at most two opacities plus up to three CATransform3D matrices.
// Every picture is pre-baked at rest on Backgrounds.queue and kept in a byte-bounded LRU cache.
import AppKit
import CoreImage
import ScreenCaptureKit

/// Strength of a grid dot or line of rank r (0 = finest, 3 = every 8th) when the finer level has come in by u
/// (0...1). At each zoom doubling rank r becomes r-1 as u goes 0 to 1, so nothing pops. Every 4th dot of the
/// visible level is brighter (`major`).
func gridAlpha(_ r: Int, _ u: CGFloat, minor: CGFloat, major: CGFloat) -> CGFloat {
    [minor * u, minor, minor + (major - minor) * u, major][min(max(r, 0), 3)]
}

/// Deterministic 64-bit SplitMix PRNG so every procedural world and variant (0...7) renders the exact same geometry
/// across runs without external assets.
private struct WorldRNG {
    private var state: UInt64

    init(kind: WorldKind, variant: Int) {
        let k = UInt64(WorldKind.allCases.firstIndex(of: kind) ?? 0) &+ 1
        let v = UInt64(min(max(variant, 0), 7))
        state = (k &* 0x9E37_79B9_7F4A_7C15) ^ (v &* 0xBF58_476D_1CE4_E5B9) ^ 0x94D0_49BB_1331_11EB
        for _ in 0..<4 { _ = next() }
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> CGFloat {
        CGFloat(next() >> 11) / CGFloat(1 << 53)
    }

    mutating func range(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        lo + (hi - lo) * unit()
    }

    mutating func signed(_ span: CGFloat) -> CGFloat {
        (unit() * 2 - 1) * span
    }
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

    /// One pre-baked depth layer of a 3D world. Negative `depth` recedes behind the window plane (far = -1.0,
    /// mid = -0.35); positive `depth` floats forward (near = +0.38).
    struct ParallaxPlane {
        let image: CGImage
        let depth: CGFloat
        let opacity: Float
    }

    // MARK: Memory-Bounded LRU Cache & Pressure Relief

    /// Hard cap on pre-baked multi-plane world images (48 MB) and micro-texture tiles (4 MB). Least-recently-used
    /// entries drop automatically when switching worlds or scrubbing variants, and all drop on memory pressure.
    static let maxCacheBytes = 48 * 1024 * 1024
    private static let maxMicroTileBytes = 4 * 1024 * 1024
    private static let maxPlaneEntries = 20
    private static let cacheLock = NSLock()
    private static var planeStore: [String: (planes: [ParallaxPlane], bytes: Int)] = [:]
    private static var planeOrder: [String] = []
    private static var planeBytes = 0
    private static var microStore: [String: (image: CGImage, bytes: Int)] = [:]
    private static var microOrder: [String] = []
    private static var microBytes = 0
    private static var pressureSource: DispatchSourceMemoryPressure?

    static var cachedBytes: Int {
        cacheLock.withLock { planeBytes + microBytes }
    }

    /// Drops all cached procedural planes, seamless micro-tiles, texture tiles, and Core Image pools.
    static func clearCache() {
        cacheLock.withLock {
            planeStore.removeAll()
            planeOrder.removeAll()
            planeBytes = 0
            microStore.removeAll()
            microOrder.removeAll()
            microBytes = 0
        }
        tileLock.withLock { tiles.removeAll() }
        ci.clearCaches()
    }

    static func installMemoryPressureMonitorIfNeeded() {
        cacheLock.withLock {
            guard pressureSource == nil else { return }
            let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
            src.setEventHandler { clearCache() }
            src.resume()
            pressureSource = src
        }
    }

    private static func imageCost(_ img: CGImage) -> Int {
        max(1, img.bytesPerRow * img.height)
    }

    private static func cachedPlanes(for key: String) -> [ParallaxPlane]? {
        cacheLock.withLock {
            guard let hit = planeStore[key] else { return nil }
            if let idx = planeOrder.firstIndex(of: key) {
                planeOrder.remove(at: idx)
            }
            planeOrder.append(key)
            return hit.planes
        }
    }

    private static func storePlanes(_ planes: [ParallaxPlane], for key: String) {
        let cost = planes.reduce(0) { $0 + imageCost($1.image) }
        guard cost <= maxCacheBytes else { return }
        installMemoryPressureMonitorIfNeeded()
        cacheLock.withLock {
            if let old = planeStore.removeValue(forKey: key) {
                planeBytes -= old.bytes
                planeOrder.removeAll { $0 == key }
            }
            while (!planeOrder.isEmpty && planeBytes + cost > maxCacheBytes) || planeOrder.count >= maxPlaneEntries {
                let victim = planeOrder.removeFirst()
                if let dropped = planeStore.removeValue(forKey: victim) {
                    planeBytes -= dropped.bytes
                }
            }
            planeStore[key] = (planes, cost)
            planeOrder.append(key)
            planeBytes += cost
        }
    }

    private static func cachedMicroTile(for key: String, build: () -> CGImage?) -> CGImage? {
        if let hit = cacheLock.withLock({ () -> CGImage? in
            guard let entry = microStore[key] else { return nil }
            if let idx = microOrder.firstIndex(of: key) { microOrder.remove(at: idx) }
            microOrder.append(key)
            return entry.image
        }) {
            return hit
        }
        guard let img = build() else { return nil }
        let cost = imageCost(img)
        guard cost <= maxMicroTileBytes else { return img }
        cacheLock.withLock {
            if let old = microStore.removeValue(forKey: key) {
                microBytes -= old.bytes
                microOrder.removeAll { $0 == key }
            }
            while !microOrder.isEmpty && microBytes + cost > maxMicroTileBytes {
                let victim = microOrder.removeFirst()
                if let dropped = microStore.removeValue(forKey: victim) {
                    microBytes -= dropped.bytes
                }
            }
            microStore[key] = (img, cost)
            microOrder.append(key)
            microBytes += cost
        }
        return img
    }

    // MARK: Settings Readers (decoupled from SettingKey enum additions on sibling branches)

    /// User-selected deterministic world seed in 0...7 (key "bgVariant", default 0).
    static func variantSetting(_ s: Settings) -> Int {
        let raw = s.d.string(forKey: "bgVariant")?.trimmingCharacters(in: .whitespaces) ?? ""
        guard let n = Int(raw) else { return 0 }
        return min(max(n, 0), 7)
    }

    /// User-selected parallax strength in 0...1 (key "bgParallax" stored as 0...100 integer string, default 0.60).
    static func parallaxSetting(_ s: Settings) -> CGFloat {
        guard let obj = s.d.object(forKey: "bgParallax") else { return 0.60 }
        let raw: Double?
        if let num = obj as? NSNumber {
            raw = num.doubleValue
        } else if let str = obj as? String {
            let trimmed = str.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return 0.60 }
            raw = Double(trimmed)
        } else {
            raw = nil
        }
        guard let val = raw, val.isFinite else { return 0.60 }
        let unit = val > 1.0 || (obj as? String)?.contains(".") == false ? val / 100.0 : val
        return CGFloat(min(max(unit, 0), 1))
    }

    /// User-selected directional light angle in 0..<360 (key "bgLightAngle" or "lightAngle"), falling back to the
    /// theme's natural studio or sun angle.
    static func lightAngleSetting(_ s: Settings, for th: Theme) -> CGFloat {
        let text =
            (s.d.string(forKey: "bgLightAngle") ?? s.d.string(forKey: "lightAngle"))?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !text.isEmpty, let deg = Double(text), deg.isFinite else { return th.lightAngle }
        let rem = CGFloat(deg).truncatingRemainder(dividingBy: 360)
        return rem < 0 ? rem + 360 : rem
    }

    // MARK: CoreGraphics Helpers

    static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    static func cg(_ c: [NSColor]) -> CGGradient {
        CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: c.map(\.cgColor) as CFArray, locations: nil)!
    }
    static func cg(_ stops: [(NSColor, CGFloat)]) -> CGGradient {
        let locs = stops.map(\.1)
        return locs.withUnsafeBufferPointer { ptr in
            CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                colors: stops.map { $0.0.cgColor } as CFArray,
                locations: ptr.baseAddress)!
        }
    }

    // MARK: 120 FPS 0%-Idle-CPU Multi-Plane 3D Parallax Engine

    private struct HostState {
        weak var host: CALayer?
        var planeLayers: [CALayer] = []
        var depths: [CGFloat] = []
        var themeStrength: CGFloat = 1.0
        var bleed: CGFloat = 80
        var lastSignature: (Int, Int, Int, Int, Int, Bool) = (0, 0, 0, 0, 10000, true)
    }

    private static let parallaxLock = NSLock()
    private static var hosts: [ObjectIdentifier: HostState] = [:]
    private static var primaryHostID: ObjectIdentifier?

    /// Bleed margin around a host layer so 3D tilt (up to 2.5 deg at m34 = -1/900) plus differential XY translation
    /// never exposes an uncovered border seam.
    static func parallaxBleed(for bounds: CGRect) -> CGFloat {
        max(72, (max(bounds.width, bounds.height) * 0.062).rounded(.up))
    }

    /// Attaches or updates 2 to 3 pre-baked procedural planes inside `host`, disabling implicit Core Animation
    /// actions so frame and transform updates commit instantaneously in the render server.
    static func attachParallaxPlanes(
        _ planes: [ParallaxPlane],
        in host: CALayer,
        bounds: CGRect,
        backingScale: CGFloat = 2,
        parallaxStrength: CGFloat = 1.0
    ) {
        let bleed = parallaxBleed(for: bounds)
        let planeFrame = bounds.insetBy(dx: -bleed, dy: -bleed)
        let stillActions: [String: CAAction] = [
            "position": NSNull(), "bounds": NSNull(), "frame": NSNull(),
            "contents": NSNull(), "opacity": NSNull(), "transform": NSNull(), "hidden": NSNull(),
        ]

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.contents = nil
        host.masksToBounds = true

        let id = ObjectIdentifier(host)
        var existing = parallaxLock.withLock { hosts[id]?.planeLayers ?? [] }
        if existing.count != planes.count || existing.contains(where: { $0.superlayer !== host }) {
            existing.forEach { $0.removeFromSuperlayer() }
            existing = planes.map { _ in
                let l = CALayer()
                l.actions = stillActions
                l.magnificationFilter = .linear
                l.minificationFilter = .linear
                host.addSublayer(l)
                return l
            }
        }

        for (i, plane) in planes.enumerated() {
            let l = existing[i]
            l.transform = CATransform3DIdentity
            l.frame = planeFrame
            l.contents = plane.image
            l.contentsScale = backingScale
            l.opacity = plane.opacity
            l.isOpaque = i == 0 && plane.opacity >= 0.999
        }
        CATransaction.commit()

        let state = HostState(
            host: host,
            planeLayers: existing,
            depths: planes.map(\.depth),
            themeStrength: min(max(parallaxStrength, 0), 1),
            bleed: bleed,
            lastSignature: (Int.min, Int.min, Int.min, Int.min, Int.min, false))
        parallaxLock.withLock {
            hosts = hosts.filter { $0.value.host != nil }
            hosts[id] = state
            if primaryHostID == nil { primaryHostID = id }
        }
    }

    /// Resize existing parallax sublayers synchronously during window frame changes before new bitmaps arrive.
    static func resizeParallaxPlanes(in host: CALayer, bounds: CGRect) {
        let id = ObjectIdentifier(host)
        let layers = parallaxLock.withLock { hosts[id]?.planeLayers ?? [] }
        guard !layers.isEmpty else { return }
        let bleed = parallaxBleed(for: bounds)
        let planeFrame = bounds.insetBy(dx: -bleed, dy: -bleed)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in layers {
            let current = l.transform
            l.transform = CATransform3DIdentity
            l.frame = planeFrame
            l.transform = current
        }
        CATransaction.commit()
        parallaxLock.withLock { hosts[id]?.bleed = bleed }
    }

    /// Removes any attached parallax plane sublayers when switching to a single-layer theme (Graphite, Halftone, Void).
    static func detachParallaxPlanes(from host: CALayer) {
        let id = ObjectIdentifier(host)
        let layers = parallaxLock.withLock { () -> [CALayer] in
            let old = hosts.removeValue(forKey: id)?.planeLayers ?? []
            return old
        }
        guard !layers.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers.forEach { $0.removeFromSuperlayer() }
        host.masksToBounds = false
        CATransaction.commit()
    }

    static func registerPrimaryParallaxHost(_ host: CALayer) {
        parallaxLock.withLock { primaryHostID = ObjectIdentifier(host) }
    }

    static func hasParallaxPlanes(in host: CALayer) -> Bool {
        let id = ObjectIdentifier(host)
        return parallaxLock.withLock { !(hosts[id]?.planeLayers.isEmpty ?? true) }
    }

    /// Pure 3D transform solver for `depths`. Perspective uses `m34 = -1/900`, differential XY shift across depth
    /// planes, and combined 3D tilt strictly capped at 2.4 degrees (under the 2.5-degree vestibular ceiling).
    /// Returns identity transforms automatically when `calm == true` or `intensity <= 0`.
    static func computeParallaxTransforms(
        cameraOffset: CGPoint,
        scale: CGFloat,
        pointer: CGPoint = CGPoint(x: 0.5, y: 0.5),
        intensity: CGFloat = 0.6,
        calm: Bool = calm,
        depths: [CGFloat] = [-1.0, -0.35, 0.38]
    ) -> [CATransform3D] {
        let strength = min(max(intensity, 0), 1)
        guard !calm, strength > 0.0005, !depths.isEmpty else {
            return Array(repeating: CATransform3DIdentity, count: depths.count)
        }
        let panX = CGFloat(tanh(Double(cameraOffset.x) / 900.0))
        let panY = CGFloat(tanh(Double(cameraOffset.y) / 900.0))
        let safeScale = max(Double(scale), 0.05)
        let zoomPull = CGFloat(tanh(log2(safeScale / 0.5) * 0.45))
        let px = min(max((pointer.x - 0.5) * 2.0, -1.0), 1.0)
        let py = min(max((pointer.y - 0.5) * 2.0, -1.0), 1.0)

        // Cap combined 2-axis tilt magnitude strictly <= 2.4 degrees (0.041888 rad < 2.5 deg).
        let maxTiltRad: CGFloat = 2.2 * .pi / 180.0
        let capRad: CGFloat = 2.4 * .pi / 180.0
        var tiltX = -strength * maxTiltRad * min(max(0.62 * py + 0.38 * panY, -1.0), 1.0)
        var tiltY = strength * maxTiltRad * min(max(0.62 * px + 0.38 * panX, -1.0), 1.0)
        let mag = hypot(tiltX, tiltY)
        if mag > capRad, mag > 0 {
            let k = capRad / mag
            tiltX *= k
            tiltY *= k
        }

        return depths.map { d in
            // Normalize depth [-1.0 ... +0.5] into positive differential mobility [0.24 ... 0.92] so far sky moves
            // least, mid structures move moderately, and near ridges or specular veins shift the most.
            let mobility = min(max(0.24 + (d + 1.0) * 0.48, 0.16), 1.0)
            let dx = (panX * 28.0 + px * 14.0) * mobility * strength
            let dy = (panY * 22.0 + py * 11.0) * mobility * strength
            let dz = d * 22.0 * strength
            let zoomScale = 1.0 + zoomPull * 0.024 * mobility * strength

            var t = CATransform3DIdentity
            t.m34 = -1.0 / 900.0
            t = CATransform3DTranslate(t, dx, dy, dz)
            t = CATransform3DRotate(t, tiltX, 1, 0, 0)
            t = CATransform3DRotate(t, tiltY, 0, 1, 0)
            t = CATransform3DScale(t, zoomScale, zoomScale, 1)
            return t
        }
    }

    /// Updates ONLY `CATransform3D` on the pre-baked backdrop sublayers inside `CATransaction.setDisableActions(true)`.
    /// Does zero work at rest when inputs match the previous quantized state, and resets immediately to identity when
    /// `calm == true`.
    static func applyParallax(
        in host: CALayer? = nil,
        cameraOffset: CGPoint,
        scale: CGFloat,
        pointer: CGPoint = CGPoint(x: 0.5, y: 0.5),
        intensity: CGFloat = 0.6,
        calm: Bool = calm
    ) {
        let targetID: ObjectIdentifier? = host.map(ObjectIdentifier.init) ?? parallaxLock.withLock { primaryHostID }
        guard let id = targetID else { return }
        let snapshot = parallaxLock.withLock { hosts[id] }
        guard let state = snapshot, let hostLayer = state.host, !state.planeLayers.isEmpty else { return }

        // Accept either unit 0...1 coordinates or view-space point coordinates inside hostLayer.bounds.
        var unitPtr = pointer
        if (pointer.x > 1.001 || pointer.y > 1.001 || pointer.x < -0.001 || pointer.y < -0.001),
            hostLayer.bounds.width > 1, hostLayer.bounds.height > 1
        {
            unitPtr = CGPoint(
                x: min(max(pointer.x / hostLayer.bounds.width, 0), 1),
                y: min(max(pointer.y / hostLayer.bounds.height, 0), 1))
        } else {
            unitPtr = CGPoint(x: min(max(pointer.x, 0), 1), y: min(max(pointer.y, 0), 1))
        }

        let effective = min(max(intensity, 0), 1) * state.themeStrength
        let inactive = calm || effective <= 0.0005
        let sig: (Int, Int, Int, Int, Int, Bool) =
            inactive
            ? (0, 0, 5000, 5000, 10000, true)
            : (
                Int((cameraOffset.x * 4).rounded()),
                Int((cameraOffset.y * 4).rounded()),
                Int((unitPtr.x * 2000).rounded()),
                Int((unitPtr.y * 2000).rounded()),
                Int((log2(max(scale, 0.05)) * 2000 + effective * 1000).rounded()),
                false
            )
        if state.lastSignature == sig { return }

        let transforms = computeParallaxTransforms(
            cameraOffset: cameraOffset,
            scale: scale,
            pointer: unitPtr,
            intensity: effective,
            calm: inactive,
            depths: state.depths)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (layer, transform) in zip(state.planeLayers, transforms) {
            layer.transform = transform
        }
        CATransaction.commit()

        parallaxLock.withLock { hosts[id]?.lastSignature = sig }
    }

    // MARK: Backdrop, Multi-Plane Baker & Swatches

    /// Pre-bakes the 3 alpha-composited parallax planes (`far`, `mid`, `near`) of a procedural `.world` theme,
    /// returning cached planes from the memory-bounded LRU store when available.
    static func planes(
        _ th: Theme,
        size: CGSize,
        variant: Int? = nil,
        lightAngle: CGFloat? = nil,
        scale: CGFloat = 1
    ) -> [ParallaxPlane] {
        guard case .world(var recipe) = th.backdrop else { return [] }
        let v = min(max(variant ?? th.variant, 0), 7)
        if let lightAngle {
            let rem = lightAngle.truncatingRemainder(dividingBy: 360)
            recipe.lightAngle = rem < 0 ? rem + 360 : rem
        }
        let reqW = max(24, size.width * max(scale, 1))
        let reqH = max(24, size.height * max(scale, 1))
        // Cap offscreen world plane dimensions to 1360 px on the long edge so 3 RGBA planes stay ~13 MB and bake in
        // a few milliseconds while remaining crisp behind Retina tiles; swatches (300x200) bake at exact 1:1 pixels.
        let maxSide: CGFloat = 1360
        let down = max(reqW, reqH) > maxSide ? maxSide / max(reqW, reqH) : 1
        let pw = max(24, Int((reqW * down).rounded()))
        let ph = max(16, Int((reqH * down).rounded()))

        let key =
            "\(recipe.kind.rawValue)|v\(v)|a\(Int(recipe.lightAngle.rounded()))|"
            + "\(hexText(th.base)),\(hexText(recipe.tone)),\(hexText(recipe.accent))|\(pw)x\(ph)"
        if let hit = cachedPlanes(for: key) { return hit }

        let built = renderWorldPlanes(base: th.base, light: th.light, recipe: recipe, variant: v, width: pw, height: ph)
        if !built.isEmpty { storePlanes(built, for: key) }
        return built
    }

    /// The picture of a bitmap theme for `size` points. A texture is its tile, a mesh a quarter of the size (a
    /// stretched blur), Halftone 1 pixel per `cell` points (nearest filter), Glass a quarter (a blur), and a
    /// procedural 3D world its composited planes. nil: Glass without a readable desktop picture.
    static func backdrop(
        _ th: Theme,
        size: CGSize,
        shoot: CGRect? = nil,
        at: CGPoint = .zero,
        cell: CGFloat = 1,
        scale: CGFloat = 1,
        variant: Int? = nil,
        lightAngle: CGFloat? = nil
    ) -> CGImage? {
        if let t = th.texture { return tile(t.kind, t.color) }
        let v = min(max(variant ?? th.variant, 0), 7)
        switch th.backdrop {
        case .mesh(let blobs, let a):
            let positioned = v == 0 ? blobs : blobs.enumerated().map { $1.shifted(variant: v, index: $0) }
            return mesh(CGSize(width: size.width / 4, height: size.height / 4), th.base, positioned, a)
        case .halftone(let lit):
            let cols = max(8, Int((size.width / cell).rounded(.up)))
            let rows = max(8, Int((size.height / cell).rounded(.up)))
            let origin =
                v == 0 || at != .zero
                ? at
                : CGPoint(
                    x: 0.5 + 0.36 * cos(CGFloat(v) * .pi / 4),
                    y: 0.5 + 0.36 * sin(CGFloat(v) * .pi / 4))
            guard let raw = halftone(CGSize(width: cols, height: rows), at: origin, base: th.base, lit: lit) else {
                return nil
            }
            guard scale > 1 else { return raw }
            // Bake exact integer-pixel blocks once off the main thread so Space swipes filter smoothly with
            // zero nearest-neighbor moire flicker while staying razor-sharp at 1:1 rest.
            let pw = max(8, Int((size.width * scale).rounded()))
            let ph = max(8, Int((size.height * scale).rounded()))
            guard let c = context(pw, ph) else { return raw }
            c.interpolationQuality = .none
            c.draw(raw, in: CGRect(x: 0, y: 0, width: pw, height: ph))
            return c.makeImage() ?? raw
        case .glass:
            return glass(CGSize(width: size.width / 4, height: size.height / 4), shoot: shoot)
        case .world:
            let layers = planes(th, size: size, variant: v, lightAngle: lightAngle, scale: scale)
            guard let first = layers.first else { return nil }
            if layers.count == 1 { return first.image }
            let w = first.image.width
            let h = first.image.height
            guard let c = context(w, h) else { return first.image }
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            for p in layers {
                c.setAlpha(CGFloat(p.opacity))
                c.draw(p.image, in: rect)
            }
            c.setAlpha(1)
            return c.makeImage() ?? first.image
        default:
            return nil
        }
    }

    /// A theme in small for its swatch in Settings (150x100 points at 2x Retina = 300x200 pixels): its light or
    /// multi-plane 3D world rendered razor-sharp, its grid as at 50% zoom, and one small tile with shadow and edge.
    static func swatch(
        _ th: Theme,
        size: CGSize,
        scale: CGFloat,
        gradient: Gradient,
        grid: GridStyle,
        cell: CGFloat = 1,
        variant: Int? = nil,
        lightAngle: CGFloat? = nil
    ) -> CGImage? {
        let pw = max(16, Int((size.width * scale).rounded()))
        let ph = max(16, Int((size.height * scale).rounded()))
        guard let c = context(pw, ph) else { return nil }
        c.scaleBy(x: scale, y: scale)  // points from here, y up
        let all = CGRect(origin: .zero, size: size)
        var th = th
        let v = variant ?? (th.variant != 0 ? th.variant : variantSetting(Settings.shared))
        let angle = lightAngle ?? lightAngleSetting(Settings.shared, for: th)

        if th.multiPlane {
            let layers = planes(th, size: size, variant: v, lightAngle: angle, scale: scale)
            if !layers.isEmpty {
                c.interpolationQuality = .high
                for p in layers {
                    c.setAlpha(CGFloat(p.opacity))
                    // Subtle studio framing offset across depth planes so the 2x swatch conveys multi-plane relief.
                    let shift = p.depth * 1.6
                    let r = all.insetBy(dx: -2.5, dy: -2.5).offsetBy(dx: shift, dy: -shift * 0.5)
                    c.draw(p.image, in: r)
                }
                c.setAlpha(1)
            } else {
                c.setFillColor(th.base.cgColor)
                c.fill(all)
            }
        } else {
            let pic =
                th.bitmap
                ? backdrop(
                    th, size: th.name == "Halftone" ? size : CGSize(width: 600, height: 400), cell: cell, variant: v)
                : nil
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
                // Glass without a desktop picture shows Graphite, as the canvas does
                if th.bitmap { th = Theme.all[0] }
                c.setFillColor(th.base.cgColor)
                c.fill(all)
                light(c, th, all, gradient)
            }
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

    /// One step up, down or none per pixel, the same every time, preventing 8-bit dark gradient banding.
    static func grain(_ c: CGContext, seed: UInt32 = 0x9E37_79B9) {
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return }
        var s: UInt32 = seed == 0 ? 0x9E37_79B9 : seed
        for y in 0..<c.height {
            let row = p + y * c.bytesPerRow
            for x in 0..<c.width {
                s ^= s << 13
                s ^= s >> 17
                s ^= s << 5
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

    // MARK: 12 Handcrafted Multi-Plane Procedural World Generators

    private static func makePlane(
        _ w: Int, _ h: Int, depth: CGFloat, opacity: Float = 1, draw: (CGContext, CGFloat, CGFloat) -> Void
    ) -> ParallaxPlane? {
        guard let c = context(w, h) else { return nil }
        draw(c, CGFloat(w), CGFloat(h))
        guard let img = c.makeImage() else { return nil }
        return ParallaxPlane(image: img, depth: depth, opacity: opacity)
    }

    /// Soft smoothstep radial falloff so glows dissolve into dark obsidian or bright daylight stone with zero rim.
    private static func drawSoftGlow(
        _ c: CGContext, center: CGPoint, radiusX: CGFloat, radiusY: CGFloat, color: NSColor, alpha: CGFloat
    ) {
        guard radiusX > 1, radiusY > 1, alpha > 0.001 else { return }
        let stops: [(NSColor, CGFloat)] = (0...8).map { i in
            let u = CGFloat(i) / 8
            let w = 1 - u * u * (3 - 2 * u)
            return (color.withAlphaComponent(alpha * w), u)
        }
        c.saveGState()
        c.translateBy(x: center.x, y: center.y)
        c.scaleBy(x: radiusX, y: radiusY)
        c.drawRadialGradient(cg(stops), startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
        c.restoreGState()
    }

    private static func lightVector(_ degrees: CGFloat) -> CGPoint {
        let rad = degrees * .pi / 180
        return CGPoint(x: sin(rad), y: cos(rad))
    }

    private static func renderWorldPlanes(
        base: NSColor, light: Bool, recipe: WorldRecipe, variant: Int, width w: Int, height h: Int
    ) -> [ParallaxPlane] {
        let seedSalt = UInt32(truncatingIfNeeded: (variant + 1) * 0x45D9F3B)
        switch recipe.kind {
        case .thar: return renderThar(base: base, recipe: recipe, variant: variant, w: w, h: h, salt: seedSalt)
        case .yamuna: return renderYamuna(base: base, recipe: recipe, variant: variant, w: w, h: h, salt: seedSalt)
        case .khadi: return renderKhadi(base: base, recipe: recipe, variant: variant, w: w, h: h, salt: seedSalt)
        case .kolar: return renderKolar(base: base, recipe: recipe, variant: variant, w: w, h: h, salt: seedSalt)
        case .kintsugi: return renderKintsugi(base: base, recipe: recipe, variant: variant, w: w, h: h, salt: seedSalt)
        case .borealis: return renderBorealis(base: base, recipe: recipe, variant: variant, w: w, h: h, salt: seedSalt)
        case .gridline: return renderGridline(base: base, recipe: recipe, variant: variant, w: w, h: h, salt: seedSalt)
        case .spiti: return renderSpiti(base: base, recipe: recipe, variant: variant, w: w, h: h, salt: seedSalt)
        case .monolith: return renderMonolith(base: base, recipe: recipe, variant: variant, w: w, h: h, salt: seedSalt)
        case .prism: return renderPrism(base: base, recipe: recipe, variant: variant, w: w, h: h, salt: seedSalt)
        case .matcha: return renderMatcha(base: base, recipe: recipe, variant: variant, w: w, h: h)
        case .limestone: return renderLimestone(base: base, recipe: recipe, variant: variant, w: w, h: h)
        }
    }

    // 1. THAR: 3-plane 3D desert dune ridges at golden-obsidian dusk with wind-swept specular crest lines.
    private static func renderThar(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int, salt: UInt32
    ) -> [ParallaxPlane] {
        var rng = WorldRNG(kind: .thar, variant: variant)
        let lv = lightVector(recipe.lightAngle)
        let sunX = 0.5 + 0.34 * lv.x + rng.signed(0.05)
        let horizonY = 0.46 + rng.signed(0.03)
        let warmMid = mix(recipe.tone, over: base, recipe.toneAlpha)
        let warmCrest = mix(recipe.accent, over: warmMid, recipe.accentAlpha)
        let deepShadow = mix(.black, over: base, 0.42)

        func duneCurve(baseY: CGFloat, amp: CGFloat, phase: CGFloat, skew: CGFloat, width: CGFloat, height: CGFloat)
            -> [CGPoint]
        {
            let steps = 48
            return (0...steps).map { i in
                let u = CGFloat(i) / CGFloat(steps)
                let wave1 = sin((u * 1.45 + phase) * .pi * 2)
                let wave2 = 0.42 * sin((u * 2.9 - phase * 1.3 + skew) * .pi * 2)
                // Asymmetric barchan crest profile via sharpened wave peak
                let shaped = wave1 + wave2 + 0.18 * sin((u * 0.7 + phase) * .pi * 2)
                let y = (baseY + amp * shaped) * height
                return CGPoint(x: u * width, y: y)
            }
        }

        func fillDune(
            _ c: CGContext, pts: [CGPoint], width: CGFloat, height: CGFloat, litTop: NSColor, litBot: NSColor,
            shadow: NSColor, crestColor: NSColor, crestAlpha: CGFloat, sunUnitX: CGFloat, ripples: Bool
        ) {
            guard let first = pts.first else { return }
            let body = CGMutablePath()
            body.move(to: CGPoint(x: 0, y: 0))
            body.addLine(to: first)
            for p in pts.dropFirst() { body.addLine(to: p) }
            body.addLine(to: CGPoint(x: width, y: 0))
            body.closeSubpath()

            let maxY = pts.map(\.y).max() ?? height * 0.4
            c.saveGState()
            c.addPath(body)
            c.clip()
            c.drawLinearGradient(
                cg([(litTop, 0), (litBot, 0.7), (shadow, 1)]),
                start: CGPoint(x: width * sunUnitX, y: maxY),
                end: CGPoint(x: width * (1 - sunUnitX * 0.4), y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

            // Smooth leeward slip-face shadow quads dropping diagonally from ridge slopes turned away from the sun.
            let slipOffset = (lv.x >= 0 ? -1.45 : 1.45) * height * 0.24
            c.setFillColor(shadow.withAlphaComponent(0.72).cgColor)
            for i in 1..<pts.count {
                let slope = pts[i].y - pts[i - 1].y
                let inShadow = lv.x >= 0 ? slope > 0 : slope < 0
                if inShadow {
                    let q = CGMutablePath()
                    q.move(to: pts[i - 1])
                    q.addLine(to: pts[i])
                    q.addLine(to: CGPoint(x: pts[i].x + slipOffset, y: 0))
                    q.addLine(to: CGPoint(x: pts[i - 1].x + slipOffset, y: 0))
                    q.closeSubpath()
                    c.addPath(q)
                    c.fillPath()
                }
            }

            if ripples {
                c.setStrokeColor(crestColor.withAlphaComponent(0.08).cgColor)
                c.setLineWidth(max(0.8, width / 1200))
                for r in 1...11 {
                    let drop = CGFloat(r) * height * 0.014
                    let rp = CGMutablePath()
                    rp.move(to: CGPoint(x: first.x, y: first.y - drop))
                    for p in pts.dropFirst() {
                        rp.addLine(to: CGPoint(x: p.x, y: p.y - drop * (0.8 + 0.35 * sin(p.x / max(width, 1) * 9))))
                    }
                    c.addPath(rp)
                    c.strokePath()
                }
            }
            c.restoreGState()

            // Wind-swept specular crest highlight strongest near the sun's azimuth.
            let lw = max(1.0, width / 950)
            c.saveGState()
            c.setLineCap(.round)
            for i in 1..<pts.count {
                let midU = (pts[i].x + pts[i - 1].x) / (2 * max(width, 1))
                let sunFalloff = exp(-pow((midU - sunUnitX) * 2.1, 2))
                let a = crestAlpha * (0.28 + 0.72 * sunFalloff)
                c.setStrokeColor(crestColor.withAlphaComponent(a).cgColor)
                c.setLineWidth(lw * (0.75 + 0.55 * sunFalloff))
                c.move(to: pts[i - 1])
                c.addLine(to: pts[i])
                c.strokePath()
            }
            c.restoreGState()
        }

        let pFar = rng.range(0.05, 0.92)
        let pMid = rng.range(0.08, 0.94)
        let pNear = rng.range(0.04, 0.88)
        let sFar = rng.range(0.1, 0.8)
        let sMid = rng.range(0.1, 0.9)
        let sNear = rng.range(0.1, 0.9)

        let far = makePlane(w, h, depth: -1.0) { c, fw, fh in
            let rect = CGRect(x: 0, y: 0, width: fw, height: fh)
            c.drawLinearGradient(
                cg([(base, 0), (mix(warmMid, over: base, 0.55), 1 - horizonY), (warmMid, 1)]),
                start: CGPoint(x: fw * 0.5, y: fh),
                end: CGPoint(x: fw * 0.5, y: 0),
                options: [])
            drawSoftGlow(
                c, center: CGPoint(x: fw * sunX, y: fh * horizonY),
                radiusX: fw * 0.58, radiusY: fh * 0.34, color: recipe.accent, alpha: recipe.accentAlpha * 0.92)
            let distant = duneCurve(
                baseY: horizonY - 0.04, amp: 0.038, phase: pFar, skew: sFar, width: fw, height: fh)
            fillDune(
                c, pts: distant, width: fw, height: fh,
                litTop: mix(warmCrest, over: base, 0.65), litBot: mix(warmMid, over: base, 0.45),
                shadow: base, crestColor: recipe.accent, crestAlpha: 0.24, sunUnitX: sunX, ripples: false)
            _ = rect
            grain(c, seed: 0x51A7_1201 ^ salt)
        }

        let mid = makePlane(w, h, depth: -0.35) { c, fw, fh in
            let ridge = duneCurve(
                baseY: horizonY - 0.14, amp: 0.068, phase: pMid, skew: sMid, width: fw, height: fh)
            fillDune(
                c, pts: ridge, width: fw, height: fh,
                litTop: warmCrest, litBot: warmMid, shadow: deepShadow,
                crestColor: recipe.accent, crestAlpha: 0.46, sunUnitX: sunX, ripples: false)
            // Subtle wind-blown dusk dust veil in the trough between mid and near dunes.
            drawSoftGlow(
                c, center: CGPoint(x: fw * sunX, y: fh * (horizonY - 0.18)),
                radiusX: fw * 0.65, radiusY: fh * 0.13, color: recipe.accent, alpha: recipe.accentAlpha * 0.45)
        }

        let near = makePlane(w, h, depth: 0.40) { c, fw, fh in
            let fg = duneCurve(
                baseY: 0.18, amp: 0.058, phase: pNear, skew: sNear, width: fw, height: fh)
            fillDune(
                c, pts: fg, width: fw, height: fh,
                litTop: mix(warmCrest, over: base, 0.78), litBot: base, shadow: deepShadow,
                crestColor: recipe.accent, crestAlpha: 0.52, sunUnitX: sunX, ripples: true)
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 2. YAMUNA: Serene dawn river reflection, cool ivory-slate mist, Pietra Dura water reflection silhouettes,
    //    and warm saffron horizon breath.
    private static func renderYamuna(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int, salt: UInt32
    ) -> [ParallaxPlane] {
        var rng = WorldRNG(kind: .yamuna, variant: variant)
        let lv = lightVector(recipe.lightAngle)
        let axisX = 0.5 + rng.signed(0.08)
        let sunX = 0.5 + 0.28 * lv.x
        let hy = 0.47 + rng.signed(0.025)
        let mistSlate = mix(recipe.tone, over: base, recipe.toneAlpha)
        let saffronMist = mix(recipe.accent, over: mistSlate, recipe.accentAlpha)
        let archCount = 3 + (variant % 3) * 2  // 3, 5, or 7 symmetric reflection bays

        let far = makePlane(w, h, depth: -1.0) { c, fw, fh in
            // Symmetric pre-dawn sky and mirrored river plane meeting at the misty horizon.
            c.drawLinearGradient(
                cg([
                    (base, 0), (mistSlate, 1 - hy - 0.04), (saffronMist, 1 - hy), (mistSlate, 1 - hy + 0.07), (base, 1),
                ]),
                start: CGPoint(x: fw * 0.5, y: fh),
                end: CGPoint(x: fw * 0.5, y: 0),
                options: [])
            // Warm saffron dawn breath spreading low across the river horizon.
            drawSoftGlow(
                c, center: CGPoint(x: fw * sunX, y: fh * hy),
                radiusX: fw * 0.62, radiusY: fh * 0.22, color: recipe.accent, alpha: recipe.accentAlpha * 0.90)
            grain(c, seed: 0x7A21_4419 ^ salt)
        }

        let mid = makePlane(w, h, depth: -0.34) { c, fw, fh in
            let hLine = fh * hy
            // Whisper-soft marble silhouette reflection in the river below the mist line, broken by water ripples.
            c.saveGState()
            c.clip(to: CGRect(x: 0, y: 0, width: fw, height: hLine))

            let spanW = fw * 0.46
            let centerX = fw * axisX
            let bayW = spanW / CGFloat(archCount)

            // Rippled horizontal scanline reflection of marble dome & cusped arches shimmering on calm river water.
            let scanRows = 54
            for s in 0..<scanRows {
                let v = CGFloat(s) / CGFloat(scanRows)
                let y = hLine * (1 - v * 0.84)
                let rippleShift = sin(v * 34 + CGFloat(variant) * 1.3) * fw * 0.012 * (0.3 + v)
                let shimmer = 0.55 + 0.45 * cos(v * 46 - CGFloat(variant))
                guard shimmer > 0.32 else { continue }
                let rowH = max(1.0, (hLine * 0.84 / CGFloat(scanRows)) * 0.72)

                for i in 0..<archCount {
                    let bx = centerX - spanW / 2 + (CGFloat(i) + 0.5) * bayW
                    let isCenter = i == archCount / 2
                    let maxDepthV: CGFloat = isCenter ? 0.76 : 0.48
                    guard v < maxDepthV else { continue }
                    let u = v / maxDepthV
                    // Mughal onion-dome & plinth profile mirrored smoothly into the river
                    let profile: CGFloat
                    if u < 0.28 {
                        profile = 1.0
                    } else if u < 0.82 {
                        let domeU = (u - 0.28) / 0.54
                        profile = sin((1 - domeU * 0.75) * .pi * 0.5) * 0.92
                    } else {
                        let spireU = (u - 0.82) / 0.18
                        profile = max(0.04, (1 - spireU) * 0.22)
                    }
                    let halfW = bayW * (isCenter ? 0.44 : 0.32) * profile
                    let alpha = (isCenter ? 0.30 : 0.20) * (1 - u * 0.65) * shimmer
                    c.setFillColor(saffronMist.withAlphaComponent(alpha).cgColor)
                    c.fill(CGRect(x: bx - halfW + rippleShift, y: y, width: halfW * 2, height: rowH))
                }
            }

            // Pietra Dura 8-point geometric star-inlay water lattice foreshortened in perspective on the river surface.
            let starColor = mix(recipe.accent, over: .white, 0.35)
            c.setStrokeColor(starColor.withAlphaComponent(0.14).cgColor)
            c.setLineWidth(max(0.8, fw / 1200))
            let rows = 3
            for r in 0..<rows {
                let v = (CGFloat(r) + 0.6) / CGFloat(rows + 1)
                let py = hLine * (1 - pow(v, 1.35) * 0.82)
                let persp = 0.55 + 0.65 * pow(v, 1.2)
                let count = archCount + r * 2
                for j in 0..<count {
                    let px = centerX + (CGFloat(j) - CGFloat(count - 1) / 2) * bayW * 0.72 * persp
                    let radX = bayW * 0.22 * persp
                    let radY = radX * 0.34  // foreshortened on water
                    let oct = CGMutablePath()
                    let points = 8
                    for p in 0...(points * 2) {
                        let a = CGFloat(p) * .pi / CGFloat(points) + CGFloat(variant) * 0.2
                        let rad = p % 2 == 0 ? 1.0 : 0.46
                        let pt = CGPoint(x: px + cos(a) * radX * rad, y: py + sin(a) * radY * rad)
                        if p == 0 { oct.move(to: pt) } else { oct.addLine(to: pt) }
                    }
                    c.addPath(oct)
                    c.strokePath()
                }
            }

            // Horizontal river ripple breaks erasing thin bands across the reflection for authentic water shimmer.
            for k in 0..<28 {
                let u = CGFloat(k) / 28
                let ry = hLine * (1 - u * u)
                let rw = fw * (0.25 + 0.65 * u)
                let rx = centerX - rw / 2 + sin(CGFloat(k * 3 + variant)) * fw * 0.08
                c.setFillColor(base.withAlphaComponent(0.26).cgColor)
                c.fill(CGRect(x: rx, y: ry, width: rw, height: max(1.0, fh * 0.003 * (0.5 + u))))
            }
            c.restoreGState()
        }

        let near = makePlane(w, h, depth: 0.34) { c, fw, fh in
            // Drifting pre-dawn mist ribbons and faint saffron water glints.
            for i in 0..<4 {
                let mx = fw * (0.2 + 0.22 * CGFloat(i) + rng.signed(0.06))
                let my = fh * (hy - 0.08 + 0.055 * CGFloat(i))
                drawSoftGlow(
                    c, center: CGPoint(x: mx, y: my),
                    radiusX: fw * 0.36, radiusY: fh * 0.055,
                    color: i % 2 == 0 ? mistSlate : recipe.accent,
                    alpha: i % 2 == 0 ? 0.22 : recipe.accentAlpha * 0.45)
            }
            c.setFillColor(recipe.accent.withAlphaComponent(0.22).cgColor)
            for _ in 0..<22 {
                let gx = fw * (0.18 + rng.unit() * 0.64)
                let gy = fh * (0.06 + rng.unit() * (hy - 0.08))
                let gw = fw * rng.range(0.008, 0.026)
                c.fill(CGRect(x: gx, y: gy, width: gw, height: max(0.9, fh / 900)))
            }
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 3. KHADI: Tactile hand-spun cotton loom weave with micro-slub warp & weft threads in deep charcoal-indigo.
    private static func renderKhadi(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int, salt: UInt32
    ) -> [ParallaxPlane] {
        let lv = lightVector(recipe.lightAngle)
        let clothTone = mix(recipe.tone, over: base, recipe.toneAlpha)
        let yarnHighlight = mix(recipe.accent, over: clothTone, recipe.accentAlpha)

        let tileKey = "khadi|v\(variant)|\(hexText(base))|\(hexText(recipe.tone))|\(hexText(recipe.accent))"
        let weaveTile = cachedMicroTile(for: tileKey) {
            let side = 256
            guard let tc = context(side, side) else { return nil }
            var rng = WorldRNG(kind: .khadi, variant: variant)
            let count = 24 + (variant % 4) * 4  // 24, 28, 32, or 36 threads per tile (exact periodic seam)
            let pitch = CGFloat(side) / CGFloat(count)

            let warpSlubPhase = (0..<count).map { _ in rng.range(0, .pi * 2) }
            let weftSlubPhase = (0..<count).map { _ in rng.range(0, .pi * 2) }
            let warpTone = (0..<count).map { _ in rng.range(0.65, 1.0) }
            let weftTone = (0..<count).map { _ in rng.range(0.65, 1.0) }

            for row in 0..<count {
                for col in 0..<count {
                    let cx = (CGFloat(col) + 0.5) * pitch
                    let cy = (CGFloat(row) + 0.5) * pitch
                    let u = CGFloat(col) / CGFloat(count) * .pi * 2
                    let v = CGFloat(row) / CGFloat(count) * .pi * 2
                    // Hand-spun slub thickness swells organically along each yarn while repeating cleanly at 2*pi.
                    let warpW = pitch * (0.56 + 0.18 * sin(v * 2 + warpSlubPhase[col]))
                    let weftW = pitch * (0.56 + 0.18 * sin(u * 2 + weftSlubPhase[row]))
                    let warpOver = (row + col + variant) % 2 == 0

                    if warpOver {
                        // Under-passing weft segment + contact notch shadow + over-passing vertical warp crown
                        tc.setFillColor(clothTone.withAlphaComponent(0.35 * weftTone[row]).cgColor)
                        tc.fill(CGRect(x: cx - pitch * 0.5, y: cy - weftW * 0.5, width: pitch, height: weftW))
                        tc.setFillColor(NSColor(white: 0, alpha: 0.34).cgColor)
                        tc.fill(
                            CGRect(x: cx - warpW * 0.5 - 0.8, y: cy - weftW * 0.5, width: warpW + 1.6, height: weftW))
                        tc.setFillColor(yarnHighlight.withAlphaComponent(0.55 * warpTone[col]).cgColor)
                        tc.fill(CGRect(x: cx - warpW * 0.5, y: cy - pitch * 0.5, width: warpW, height: pitch))
                        tc.setFillColor(recipe.accent.withAlphaComponent(0.14 * warpTone[col]).cgColor)
                        tc.fill(CGRect(x: cx - warpW * 0.16, y: cy - pitch * 0.5, width: warpW * 0.32, height: pitch))
                    } else {
                        tc.setFillColor(clothTone.withAlphaComponent(0.35 * warpTone[col]).cgColor)
                        tc.fill(CGRect(x: cx - warpW * 0.5, y: cy - pitch * 0.5, width: warpW, height: pitch))
                        tc.setFillColor(NSColor(white: 0, alpha: 0.34).cgColor)
                        tc.fill(
                            CGRect(x: cx - warpW * 0.5, y: cy - weftW * 0.5 - 0.8, width: warpW, height: weftW + 1.6))
                        tc.setFillColor(yarnHighlight.withAlphaComponent(0.52 * weftTone[row]).cgColor)
                        tc.fill(CGRect(x: cx - pitch * 0.5, y: cy - weftW * 0.5, width: pitch, height: weftW))
                        tc.setFillColor(recipe.accent.withAlphaComponent(0.13 * weftTone[row]).cgColor)
                        tc.fill(CGRect(x: cx - pitch * 0.5, y: cy - weftW * 0.16, width: pitch, height: weftW * 0.32))
                    }
                }
            }
            return tc.makeImage()
        }

        let far = makePlane(w, h, depth: -0.75) { c, fw, fh in
            c.setFillColor(base.cgColor)
            c.fill(CGRect(x: 0, y: 0, width: fw, height: fh))
            drawSoftGlow(
                c, center: CGPoint(x: fw * (0.5 + 0.35 * lv.x), y: fh * (0.5 + 0.35 * lv.y)),
                radiusX: fw * 0.78, radiusY: fh * 0.78, color: clothTone, alpha: 0.88)
            grain(c, seed: 0x33B1_90C7 ^ salt)
        }

        let mid = makePlane(w, h, depth: -0.15) { c, fw, fh in
            if let weaveTile {
                let tileSpan = max(96, min(fw, fh) * 0.22).rounded()
                c.draw(weaveTile, in: CGRect(x: 0, y: 0, width: tileSpan, height: tileSpan), byTiling: true)
            }
        }

        let near = makePlane(w, h, depth: 0.28) { c, fw, fh in
            // Raking indigo sheen + sparse raw hand-spun cotton lint micro-slubs.
            drawSoftGlow(
                c, center: CGPoint(x: fw * (0.5 + 0.42 * lv.x), y: fh * (0.5 + 0.42 * lv.y)),
                radiusX: fw * 0.55, radiusY: fh * 0.45, color: recipe.accent, alpha: recipe.accentAlpha * 0.52)
            var rng = WorldRNG(kind: .khadi, variant: variant)
            c.setStrokeColor(recipe.accent.withAlphaComponent(0.16).cgColor)
            c.setLineCap(.round)
            c.setLineWidth(max(0.8, fw / 1100))
            for _ in 0..<36 {
                let x = rng.unit() * fw
                let y = rng.unit() * fh
                let horizontal = rng.unit() > 0.5
                let len = fw * rng.range(0.010, 0.032)
                c.move(to: CGPoint(x: x, y: y))
                c.addLine(to: CGPoint(x: x + (horizontal ? len : 0), y: y + (horizontal ? 0 : len)))
                c.strokePath()
            }
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 4. KOLAR: Subterranean dark basalt strata with fine brushed 24k gold veins whose specular highlight shifts
    //    across the veins with parallax angle.
    private static func renderKolar(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int, salt: UInt32
    ) -> [ParallaxPlane] {
        var rng = WorldRNG(kind: .kolar, variant: variant)
        let lv = lightVector(recipe.lightAngle)
        let basaltMid = mix(recipe.tone, over: base, recipe.toneAlpha)
        let goldWash = mix(recipe.accent, over: basaltMid, recipe.accentAlpha)

        // Diagonal geological foliation dip (never horizontal) so auriferous quartz-gold veins bed naturally into
        // sheared subterranean hornblende-basalt strata, visually distinct from Kintsugi's radial ceramic seams.
        let dipSign: CGFloat = variant % 2 == 0 ? 1 : -1
        let dipSlope = dipSign * rng.range(0.34, 0.58)

        struct Vein {
            let pts: [CGPoint]
            let weight: CGFloat
        }
        var veins: [Vein] = []
        let bandCount = 4 + (variant % 2)
        for b in 0..<bandCount {
            let baseIntercept = -0.18 + (CGFloat(b) + 0.4 + rng.signed(0.14)) / CGFloat(bandCount) * 1.15
            // Multi-strand brushed auriferous ore cluster bedding along the basalt foliation angle
            let strands = 2 + (b + variant) % 2
            for st in 0..<strands {
                let offset = CGFloat(st) * 0.018 + rng.signed(0.01)
                var pts: [CGPoint] = []
                let segs = 22
                var wander: CGFloat = 0
                for s in 0...segs {
                    let u = -0.06 + 1.12 * CGFloat(s) / CGFloat(segs)
                    wander = wander * 0.72 + rng.signed(0.022)
                    let y = baseIntercept + offset + u * dipSlope + wander
                    pts.append(CGPoint(x: u, y: y))
                }
                veins.append(Vein(pts: pts, weight: st == 0 ? 1.05 : 0.58))
            }
        }

        let strataSteps = 8
        let strataRidges: [[CGPoint]] = (0..<strataSteps).map { i in
            let yStart = -0.25 + CGFloat(i) * 0.21
            return (0...16).map { s in
                let u = -0.05 + 1.10 * CGFloat(s) / 16.0
                let jag = sin(u * 11 + CGFloat(i * 2 + variant)) * 0.016
                return CGPoint(x: u, y: yStart + u * dipSlope + jag)
            }
        }

        let far = makePlane(w, h, depth: -0.85) { c, fw, fh in
            c.setFillColor(base.cgColor)
            c.fill(CGRect(x: 0, y: 0, width: fw, height: fh))
            for ridge in strataRidges {
                guard let f = ridge.first else { continue }
                let poly = CGMutablePath()
                poly.move(to: CGPoint(x: f.x * fw, y: f.y * fh))
                for pt in ridge.dropFirst() { poly.addLine(to: CGPoint(x: pt.x * fw, y: pt.y * fh)) }
                for pt in ridge.reversed() { poly.addLine(to: CGPoint(x: pt.x * fw, y: (pt.y + 0.16) * fh)) }
                poly.closeSubpath()
                c.saveGState()
                c.addPath(poly)
                c.clip()
                let yMid = (f.y + 0.5 * dipSlope) * fh
                c.drawLinearGradient(
                    cg([(basaltMid.withAlphaComponent(0.75), 0), (base.withAlphaComponent(0.95), 1)]),
                    start: CGPoint(x: fw * 0.5 - dipSlope * fw * 0.2, y: yMid + fh * 0.14),
                    end: CGPoint(x: fw * 0.5 + dipSlope * fw * 0.2, y: yMid - fh * 0.08),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                c.restoreGState()
            }
            drawSoftGlow(
                c, center: CGPoint(x: fw * (0.5 + 0.34 * lv.x), y: fh * (0.5 + 0.34 * lv.y)),
                radiusX: fw * 0.65, radiusY: fh * 0.55, color: goldWash, alpha: 0.48)
            grain(c, seed: 0x8F02_1D4E ^ salt)
        }

        let mid = makePlane(w, h, depth: -0.22) { c, fw, fh in
            let scaleW = max(1.0, fw / 1050)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            let goldBody = mix(recipe.accent, over: basaltMid, 0.62)
            for v in veins {
                let path = CGMutablePath()
                guard let f = v.pts.first else { continue }
                path.move(to: CGPoint(x: f.x * fw, y: f.y * fh))
                for p in v.pts.dropFirst() { path.addLine(to: CGPoint(x: p.x * fw, y: p.y * fh)) }

                c.saveGState()
                c.translateBy(x: -lv.x * scaleW, y: -lv.y * scaleW)
                c.setStrokeColor(NSColor(white: 0, alpha: 0.55).cgColor)
                c.setLineWidth(2.3 * v.weight * scaleW)
                c.addPath(path)
                c.strokePath()
                c.restoreGState()

                c.setStrokeColor(goldBody.withAlphaComponent(0.68 * v.weight + 0.12).cgColor)
                c.setLineWidth(1.15 * v.weight * scaleW)
                c.addPath(path)
                c.strokePath()
            }
        }

        let near = makePlane(w, h, depth: 0.38) { c, fw, fh in
            // Brushed 24k specular metallic highlight segments + crystalline gold ore flecks shifting with parallax
            let scaleW = max(0.9, fw / 1100)
            let glint = mix(.white, over: recipe.accent, 0.28)
            c.setLineCap(.round)
            for (vi, v) in veins.enumerated() {
                for i in 1..<v.pts.count where (i + vi + variant) % 3 != 1 {
                    let a = CGPoint(x: v.pts[i - 1].x * fw, y: v.pts[i - 1].y * fh)
                    let b = CGPoint(x: v.pts[i].x * fw, y: v.pts[i].y * fh)
                    let align = abs((b.x - a.x) * lv.y - (b.y - a.y) * lv.x) / max(1, hypot(b.x - a.x, b.y - a.y))
                    c.setStrokeColor(glint.withAlphaComponent((0.22 + 0.36 * align) * v.weight).cgColor)
                    c.setLineWidth(0.9 * v.weight * scaleW)
                    c.move(to: a)
                    c.addLine(to: b)
                    c.strokePath()
                }
            }
            var fleckRng = WorldRNG(kind: .kolar, variant: variant)
            c.setFillColor(glint.withAlphaComponent(0.32).cgColor)
            for v in veins {
                for pt in v.pts where fleckRng.unit() > 0.52 {
                    let fx = pt.x * fw + fleckRng.signed(10 * scaleW)
                    let fy = pt.y * fh + fleckRng.signed(6 * scaleW)
                    let r = fleckRng.range(0.7, 1.5) * scaleW
                    c.fillEllipse(in: CGRect(x: fx, y: fy, width: r, height: r))
                }
            }
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 5. KINTSUGI: Deep urushi dark ceramic fractures mended with warm metallic gold joinery paths.
    private static func renderKintsugi(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int, salt: UInt32
    ) -> [ParallaxPlane] {
        var rng = WorldRNG(kind: .kintsugi, variant: variant)
        let lv = lightVector(recipe.lightAngle)
        let urushiSheen = mix(recipe.tone, over: base, recipe.toneAlpha)

        // Asymmetric ceramic fracture graph radiating from 2 impact hubs with organic Bezier curvature.
        let hub1 = CGPoint(x: rng.range(0.24, 0.46), y: rng.range(0.32, 0.68))
        let hub2 = CGPoint(x: rng.range(0.56, 0.78), y: rng.range(0.28, 0.72))

        struct Seam {
            let pts: [CGPoint]
            let gauge: CGFloat
        }
        var seams: [Seam] = []

        func traceSeam(from start: CGPoint, angle: CGFloat, steps: Int, stepLen: CGFloat, gauge: CGFloat) -> [CGPoint] {
            var cur = start
            var dir = angle
            var out = [cur]
            for _ in 0..<steps {
                dir += rng.signed(0.26)
                cur = CGPoint(x: cur.x + cos(dir) * stepLen, y: cur.y + sin(dir) * stepLen)
                out.append(cur)
            }
            return out
        }

        // Bridge seam connecting the two ceramic fracture hubs
        var bridge = [hub1]
        for s in 1...8 {
            let u = CGFloat(s) / 9
            let mx = hub1.x + (hub2.x - hub1.x) * u + rng.signed(0.025)
            let my = hub1.y + (hub2.y - hub1.y) * u + rng.signed(0.032)
            bridge.append(CGPoint(x: mx, y: my))
        }
        bridge.append(hub2)
        seams.append(Seam(pts: bridge, gauge: 1.15))

        for (hub, count) in [(hub1, 4), (hub2, 3)] {
            let baseA = rng.range(0, .pi * 2)
            for i in 0..<count {
                let a = baseA + CGFloat(i) * (.pi * 2 / CGFloat(count)) + rng.signed(0.25)
                let pts = traceSeam(from: hub, angle: a, steps: 9, stepLen: 0.095, gauge: i == 0 ? 1.05 : 0.8)
                seams.append(Seam(pts: pts, gauge: i == 0 ? 1.05 : 0.8))
                if pts.count > 4, rng.unit() > 0.35 {
                    let fork = traceSeam(
                        from: pts[4], angle: a + rng.signed(0.75), steps: 5, stepLen: 0.08, gauge: 0.55)
                    seams.append(Seam(pts: fork, gauge: 0.55))
                }
            }
        }

        let far = makePlane(w, h, depth: -0.75) { c, fw, fh in
            c.setFillColor(base.cgColor)
            c.fill(CGRect(x: 0, y: 0, width: fw, height: fh))
            // Glossy curved urushi bowl reflection arc
            drawSoftGlow(
                c, center: CGPoint(x: fw * (0.5 + 0.32 * lv.x), y: fh * (0.5 + 0.32 * lv.y)),
                radiusX: fw * 0.72, radiusY: fh * 0.58, color: urushiSheen, alpha: 0.90)
            grain(c, seed: 0x6C41_A8B3 ^ salt)
        }

        let mid = makePlane(w, h, depth: -0.15) { c, fw, fh in
            let scaleW = max(1.0, fw / 1000)
            let makiGold = mix(recipe.accent, over: urushiSheen, 0.70)
            c.setLineCap(.round)
            c.setLineJoin(.round)

            for seam in seams {
                guard seam.pts.count >= 2 else { continue }
                let path = CGMutablePath()
                let scaled = seam.pts.map { CGPoint(x: $0.x * fw, y: $0.y * fh) }
                path.move(to: scaled[0])
                for i in 1..<scaled.count {
                    let midPt = CGPoint(
                        x: (scaled[i - 1].x + scaled[i].x) * 0.5, y: (scaled[i - 1].y + scaled[i].y) * 0.5)
                    path.addQuadCurve(to: midPt, control: scaled[i - 1])
                }
                if let last = scaled.last { path.addLine(to: last) }

                // Ceramic shard bevel lip shadow
                c.saveGState()
                c.translateBy(x: -lv.x * 1.4 * scaleW, y: -lv.y * 1.4 * scaleW)
                c.setStrokeColor(NSColor(white: 0, alpha: 0.52).cgColor)
                c.setLineWidth(2.6 * seam.gauge * scaleW)
                c.addPath(path)
                c.strokePath()
                c.restoreGState()

                // Warm urushi-gold joinery seam
                c.setStrokeColor(makiGold.withAlphaComponent(0.76).cgColor)
                c.setLineWidth(1.45 * seam.gauge * scaleW)
                c.addPath(path)
                c.strokePath()
            }

            // Pooled gold lacquer fillets at the triple-fracture hubs
            for hub in [hub1, hub2] {
                let r = 3.2 * scaleW
                c.setFillColor(makiGold.withAlphaComponent(0.82).cgColor)
                c.fillEllipse(in: CGRect(x: hub.x * fw - r, y: hub.y * fh - r, width: r * 2, height: r * 2))
            }
        }

        let near = makePlane(w, h, depth: 0.32) { c, fw, fh in
            // Kinpun powdered-gold specular ridge catchlight & dusted gold flecks hovering along mended joints
            let scaleW = max(0.9, fw / 1050)
            let kinpun = mix(.white, over: recipe.accent, 0.28)
            c.setLineCap(.round)
            for seam in seams where seam.pts.count >= 2 {
                for i in 1..<seam.pts.count {
                    let a = CGPoint(x: seam.pts[i - 1].x * fw, y: seam.pts[i - 1].y * fh)
                    let b = CGPoint(x: seam.pts[i].x * fw, y: seam.pts[i].y * fh)
                    c.setStrokeColor(kinpun.withAlphaComponent(0.28 * seam.gauge).cgColor)
                    c.setLineWidth(0.85 * seam.gauge * scaleW)
                    c.move(to: a)
                    c.addLine(to: b)
                    c.strokePath()
                }
            }
            c.setFillColor(kinpun.withAlphaComponent(0.24).cgColor)
            for seam in seams {
                for pt in seam.pts.dropFirst().dropLast() {
                    let fx = pt.x * fw + rng.signed(8 * scaleW)
                    let fy = pt.y * fh + rng.signed(8 * scaleW)
                    c.fillEllipse(in: CGRect(x: fx, y: fy, width: 1.3 * scaleW, height: 1.3 * scaleW))
                }
            }
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 6. BOREALIS: Multi-curtain 3D magnetic aurora ribbons in polar emerald, teal, and deep night indigo.
    private static func renderBorealis(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int, salt: UInt32
    ) -> [ParallaxPlane] {
        var rng = WorldRNG(kind: .borealis, variant: variant)
        let lv = lightVector(recipe.lightAngle)
        let nightIndigo = mix(recipe.tone, over: base, recipe.toneAlpha)
        let emeraldVeil = recipe.accent
        let polarTeal = mix(recipe.accent, over: recipe.tone, 0.52)

        func drawCurtain(
            _ c: CGContext, fw: CGFloat, fh: CGFloat, baseY: CGFloat, foldPhase: CGFloat, curtainH: CGFloat,
            strength: CGFloat, tiltX: CGFloat
        ) {
            let rays = 112
            let rayW = (fw / CGFloat(rays)) * 1.85
            for i in 0...rays {
                let u = CGFloat(i) / CGFloat(rays)
                // Sinuous geomagnetic curtain fold in 3D space
                let fold = sin((u * 1.35 + foldPhase) * .pi * 2) + 0.45 * cos((u * 2.8 - foldPhase) * .pi * 2)
                let x = u * fw + sin((u * 2.1 + foldPhase) * .pi * 2) * fw * 0.045
                let y0 = (baseY + 0.085 * fold) * fh
                let hRay = curtainH * fh * (0.72 + 0.35 * sin((u * 4.2 + foldPhase * 1.7) * .pi * 2))
                let bunching = 0.55 + 0.45 * abs(cos((u * 1.35 + foldPhase) * .pi * 2))
                let a = recipe.accentAlpha * strength * bunching

                let start = CGPoint(x: x, y: y0)
                let end = CGPoint(x: x + tiltX * hRay * 0.28, y: y0 + hRay)
                c.saveGState()
                let strip = CGMutablePath()
                strip.move(to: CGPoint(x: start.x - rayW, y: start.y - rayW * 0.5))
                strip.addLine(to: CGPoint(x: start.x + rayW, y: start.y - rayW * 0.5))
                strip.addLine(to: CGPoint(x: end.x + rayW * 1.4, y: end.y))
                strip.addLine(to: CGPoint(x: end.x - rayW * 1.4, y: end.y))
                strip.closeSubpath()
                c.addPath(strip)
                c.clip()
                c.drawLinearGradient(
                    cg([
                        (emeraldVeil.withAlphaComponent(0), 0),
                        (emeraldVeil.withAlphaComponent(a * 1.15), 0.12),
                        (polarTeal.withAlphaComponent(a * 0.72), 0.48),
                        (nightIndigo.withAlphaComponent(a * 0.28), 0.82),
                        (nightIndigo.withAlphaComponent(0), 1.0),
                    ]),
                    start: CGPoint(x: start.x, y: start.y - fh * 0.02),
                    end: end,
                    options: [])
                c.restoreGState()
            }
        }

        let phase1 = rng.range(0.0, 0.95)
        let phase2 = phase1 + rng.range(0.28, 0.52)

        let far = makePlane(w, h, depth: -1.0) { c, fw, fh in
            c.drawLinearGradient(
                cg([(base, 0), (mix(nightIndigo, over: base, 0.75), 0.65), (nightIndigo, 1)]),
                start: CGPoint(x: fw * 0.5, y: fh),
                end: CGPoint(x: fw * 0.5, y: 0),
                options: [])
            drawSoftGlow(
                c, center: CGPoint(x: fw * (0.5 + 0.25 * lv.x), y: fh * 0.62),
                radiusX: fw * 0.65, radiusY: fh * 0.35, color: polarTeal, alpha: recipe.accentAlpha * 0.55)
            // High-latitude background stars shining through the upper polar atmosphere
            for _ in 0..<85 {
                let sx = rng.unit() * fw
                let sy = (0.18 + rng.unit() * 0.80) * fh
                let sr = max(0.6, fw / 1300) * rng.range(0.6, 1.35)
                c.setFillColor(NSColor(white: 1, alpha: rng.range(0.14, 0.46)).cgColor)
                c.fillEllipse(in: CGRect(x: sx, y: sy, width: sr, height: sr))
            }
            grain(c, seed: 0x19E2_774C ^ salt)
        }

        let mid = makePlane(w, h, depth: -0.38) { c, fw, fh in
            drawCurtain(
                c, fw: fw, fh: fh, baseY: 0.44, foldPhase: phase1, curtainH: 0.46, strength: 0.95, tiltX: lv.x * 0.6)
        }

        let near = makePlane(w, h, depth: 0.42) { c, fw, fh in
            drawCurtain(
                c, fw: fw, fh: fh, baseY: 0.26, foldPhase: phase2, curtainH: 0.42, strength: 0.82, tiltX: -lv.x * 0.45)
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 7. GRIDLINE: Futuristic 3D perspective horizon plane & vanishing-point elevation mesh.
    private static func renderGridline(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int, salt: UInt32
    ) -> [ParallaxPlane] {
        var rng = WorldRNG(kind: .gridline, variant: variant)
        let lv = lightVector(recipe.lightAngle)
        let hy = 0.55 + rng.signed(0.04)
        let vx = 0.5 + 0.20 * lv.x + rng.signed(0.08)
        let fogSlate = mix(recipe.tone, over: base, recipe.toneAlpha)
        let meshCyan = recipe.accent
        let wavePhase = rng.range(0, .pi * 2)

        let far = makePlane(w, h, depth: -1.0) { c, fw, fh in
            c.drawLinearGradient(
                cg([(base, 0), (fogSlate, 1 - hy), (base, 1)]),
                start: CGPoint(x: fw * 0.5, y: fh),
                end: CGPoint(x: fw * 0.5, y: 0),
                options: [])
            drawSoftGlow(
                c, center: CGPoint(x: fw * vx, y: fh * hy),
                radiusX: fw * 0.52, radiusY: fh * 0.20, color: meshCyan, alpha: recipe.accentAlpha * 0.82)
            // Calm horizon datum hairline
            c.setFillColor(meshCyan.withAlphaComponent(0.20).cgColor)
            c.fill(CGRect(x: 0, y: fh * hy, width: fw, height: max(0.8, fh / 900)))
            grain(c, seed: 0x4D11_C209 ^ salt)
        }

        let mid = makePlane(w, h, depth: -0.36) { c, fw, fh in
            let hLine = fh * hy
            let vp = CGPoint(x: fw * vx, y: hLine)
            let lw = max(0.8, fw / 1150)
            c.saveGState()
            c.clip(to: CGRect(x: 0, y: 0, width: fw, height: hLine))

            // Longitudinal rays converging cleanly toward the vanishing point, fading near the horizon to prevent moire
            let rayCount = 26
            for i in -rayCount...rayCount {
                let bottomX = vp.x + CGFloat(i) * (fw * 0.14)
                let isMajor = i % 4 == 0
                let startPt = CGPoint(x: vp.x + (bottomX - vp.x) * 0.08, y: hLine - hLine * 0.04)
                let endPt = CGPoint(x: bottomX, y: 0)
                c.setStrokeColor(meshCyan.withAlphaComponent(isMajor ? 0.24 : 0.12).cgColor)
                c.setLineWidth(isMajor ? lw * 1.15 : lw * 0.8)
                c.move(to: startPt)
                c.addLine(to: endPt)
                c.strokePath()
            }

            // Foreshortened transverse elevation mesh rows with gentle 3D terrain wave relief
            let rows = 20
            for r in 1...rows {
                let t = CGFloat(r) / CGFloat(rows)
                let depthU = pow(t, 2.25)
                let rowY = hLine * (1 - depthU)
                let amp = fh * 0.022 * depthU
                let isMajor = r % 4 == 0
                let path = CGMutablePath()
                let cols = 44
                for col in 0...cols {
                    let u = CGFloat(col) / CGFloat(cols)
                    let elev = amp * (sin(u * 7.0 + wavePhase + t * 3.0) * 0.65 + cos(u * 13.0 - wavePhase) * 0.35)
                    let pt = CGPoint(x: u * fw, y: rowY + elev)
                    if col == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                c.setStrokeColor(meshCyan.withAlphaComponent((isMajor ? 0.26 : 0.13) * min(1, t * 1.6)).cgColor)
                c.setLineWidth(isMajor ? lw * 1.15 : lw * 0.8)
                c.addPath(path)
                c.strokePath()
            }
            c.restoreGState()
        }

        let near = makePlane(w, h, depth: 0.38) { c, fw, fh in
            // Foreground spatial reticle fiducials (+ marks) floating in the near plane
            let tick = max(3.0, fw / 320)
            c.setStrokeColor(meshCyan.withAlphaComponent(0.24).cgColor)
            c.setLineWidth(max(0.8, fw / 1200))
            for ix in 1...4 {
                for iy in 1...2 {
                    let px = fw * (CGFloat(ix) / 5.0 + rng.signed(0.015))
                    let py = fh * (0.10 + CGFloat(iy - 1) * 0.16)
                    c.move(to: CGPoint(x: px - tick, y: py))
                    c.addLine(to: CGPoint(x: px + tick, y: py))
                    c.move(to: CGPoint(x: px, y: py - tick))
                    c.addLine(to: CGPoint(x: px, y: py + tick))
                    c.strokePath()
                }
            }
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 8. SPITI: High-altitude Himalayan night ridge parallax beneath a realistic magnitude-distributed star dome.
    private static func renderSpiti(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int, salt: UInt32
    ) -> [ParallaxPlane] {
        var rng = WorldRNG(kind: .spiti, variant: variant)
        let lv = lightVector(recipe.lightAngle)
        let airglow = mix(recipe.tone, over: base, recipe.toneAlpha)
        let alpenglow = mix(recipe.accent, over: airglow, recipe.accentAlpha * 1.6)
        let deepRidge = mix(.black, over: base, 0.52)

        // Explicit alternating alpine summits and glacial cols so every Himalayan peak has a crisp pointed arête
        func alpineRange(seedRng: inout WorldRNG, colY: CGFloat, peakAmp: CGFloat, peaks: Int) -> [CGPoint] {
            let total = peaks * 2
            return (0...total).map { i in
                let u = CGFloat(i) / CGFloat(total)
                let jitterX = (i == 0 || i == total) ? 0 : seedRng.signed(0.32 / CGFloat(total))
                let isSummit = i % 2 == 1
                let hVal =
                    isSummit
                    ? colY + peakAmp * seedRng.range(0.52, 1.0)
                    : colY + peakAmp * seedRng.range(0.05, 0.34)
                return CGPoint(x: min(max(u + jitterX, 0), 1), y: hVal)
            }
        }

        let midPeaks = alpineRange(seedRng: &rng, colY: 0.16, peakAmp: 0.22, peaks: 7)
        let nearPeaks = alpineRange(seedRng: &rng, colY: 0.05, peakAmp: 0.13, peaks: 6)
        let milkyTilt = rng.range(-0.35, 0.35)

        let far = makePlane(w, h, depth: -1.0) { c, fw, fh in
            c.drawLinearGradient(
                cg([(base, 0), (mix(airglow, over: base, 0.65), 0.72), (airglow, 1)]),
                start: CGPoint(x: fw * 0.5, y: fh),
                end: CGPoint(x: fw * 0.5, y: 0),
                options: [])

            // Diagonal high-altitude Milky Way dust band across the Bortle-1 sky dome
            for b in 0..<7 {
                let u = CGFloat(b) / 6.0
                let bx = fw * (0.12 + 0.76 * u)
                let by = fh * (0.62 + milkyTilt * (u - 0.5) + sin(u * 4) * 0.04)
                drawSoftGlow(
                    c, center: CGPoint(x: bx, y: by),
                    radiusX: fw * 0.22, radiusY: fh * 0.13, color: recipe.accent, alpha: recipe.accentAlpha * 0.36)
            }

            // Realistic Pogson power-law magnitude distribution: abundant faint M5-6 stars, moderate M3-4 stars
            // with B/A/K stellar colour temperatures, and sparse M1-2 stars with hairline diffraction spikes.
            var starRng = WorldRNG(kind: .spiti, variant: variant)
            let pxScale = max(0.85, fw / 1200)
            let starTints = [hex(0xD8E8FF), hex(0xF5F8FF), hex(0xFFF3E0), recipe.accent]
            for i in 0..<290 {
                let sx = starRng.unit() * fw
                let sy = (0.20 + pow(starRng.unit(), 0.88) * 0.79) * fh
                let magRoll = pow(starRng.unit(), 3.4)  // heavy tail toward faint stars
                let tint = starTints[i % starTints.count]
                if magRoll > 0.86 {
                    // Magnitude 1-2 bright Himalayan star
                    let r = pxScale * starRng.range(1.4, 2.0)
                    drawSoftGlow(
                        c, center: CGPoint(x: sx, y: sy), radiusX: r * 4.5, radiusY: r * 4.5, color: tint, alpha: 0.22)
                    c.setFillColor(tint.withAlphaComponent(0.82).cgColor)
                    c.fillEllipse(in: CGRect(x: sx - r, y: sy - r, width: r * 2, height: r * 2))
                    let spike = r * 4.2
                    c.setStrokeColor(tint.withAlphaComponent(0.32).cgColor)
                    c.setLineWidth(max(0.6, pxScale * 0.65))
                    c.move(to: CGPoint(x: sx - spike, y: sy))
                    c.addLine(to: CGPoint(x: sx + spike, y: sy))
                    c.move(to: CGPoint(x: sx, y: sy - spike))
                    c.addLine(to: CGPoint(x: sx, y: sy + spike))
                    c.strokePath()
                } else if magRoll > 0.42 {
                    let r = pxScale * starRng.range(0.85, 1.3)
                    c.setFillColor(tint.withAlphaComponent(starRng.range(0.36, 0.64)).cgColor)
                    c.fillEllipse(in: CGRect(x: sx - r, y: sy - r, width: r * 2, height: r * 2))
                } else {
                    let r = pxScale * starRng.range(0.55, 0.85)
                    c.setFillColor(tint.withAlphaComponent(starRng.range(0.14, 0.34)).cgColor)
                    c.fillEllipse(in: CGRect(x: sx, y: sy, width: r, height: r))
                }
            }
            grain(c, seed: 0x2F88_E304 ^ salt)
        }

        let mid = makePlane(w, h, depth: -0.38) { c, fw, fh in
            // Faceted trans-Himalayan alpine summits with crisp ridge spines and directional starlight
            let mountain = CGMutablePath()
            mountain.move(to: .zero)
            for pt in midPeaks { mountain.addLine(to: CGPoint(x: pt.x * fw, y: pt.y * fh)) }
            mountain.addLine(to: CGPoint(x: fw, y: 0))
            mountain.closeSubpath()
            c.setFillColor(base.cgColor)
            c.addPath(mountain)
            c.fillPath()

            let sunRight = lv.x >= 0
            for i in stride(from: 1, to: midPeaks.count - 1, by: 2) {
                let leftCol = CGPoint(x: midPeaks[i - 1].x * fw, y: midPeaks[i - 1].y * fh)
                let summit = CGPoint(x: midPeaks[i].x * fw, y: midPeaks[i].y * fh)
                let rightCol = CGPoint(x: midPeaks[i + 1].x * fw, y: midPeaks[i + 1].y * fh)
                let ridgeFoot = CGPoint(x: summit.x + (sunRight ? -fw * 0.025 : fw * 0.025), y: 0)

                // Left flank & right flank divided along the central arête spine descending from the summit
                let leftFace = CGMutablePath()
                leftFace.move(to: leftCol)
                leftFace.addLine(to: summit)
                leftFace.addLine(to: ridgeFoot)
                leftFace.addLine(to: CGPoint(x: leftCol.x, y: 0))
                leftFace.closeSubpath()

                let rightFace = CGMutablePath()
                rightFace.move(to: summit)
                rightFace.addLine(to: rightCol)
                rightFace.addLine(to: CGPoint(x: rightCol.x, y: 0))
                rightFace.addLine(to: ridgeFoot)
                rightFace.closeSubpath()

                c.setFillColor(
                    (sunRight ? airglow.withAlphaComponent(0.28) : alpenglow.withAlphaComponent(0.62)).cgColor)
                c.addPath(leftFace)
                c.fillPath()

                c.setFillColor(
                    (sunRight ? alpenglow.withAlphaComponent(0.62) : airglow.withAlphaComponent(0.28)).cgColor)
                c.addPath(rightFace)
                c.fillPath()

                // Razor snow-dusted arête spine highlight
                c.setStrokeColor(recipe.accent.withAlphaComponent(0.34).cgColor)
                c.setLineWidth(max(0.9, fw / 1100))
                c.move(to: summit)
                c.addLine(to: ridgeFoot)
                c.move(to: summit)
                c.addLine(to: sunRight ? rightCol : leftCol)
                c.strokePath()
            }
        }

        let near = makePlane(w, h, depth: 0.38) { c, fw, fh in
            // Cold Spiti valley mist ribbon + foreground dark craggy shale ridge
            drawSoftGlow(
                c, center: CGPoint(x: fw * 0.5, y: fh * 0.17),
                radiusX: fw * 0.72, radiusY: fh * 0.06, color: airglow, alpha: 0.42)
            let fg = CGMutablePath()
            fg.move(to: .zero)
            for pt in nearPeaks { fg.addLine(to: CGPoint(x: pt.x * fw, y: pt.y * fh)) }
            fg.addLine(to: CGPoint(x: fw, y: 0))
            fg.closeSubpath()
            c.setFillColor(deepRidge.cgColor)
            c.addPath(fg)
            c.fillPath()
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 9. MONOLITH: Isometric brutalist architectural slabs casting long directional raking shadows by lightAngle.
    private static func renderMonolith(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int, salt: UInt32
    ) -> [ParallaxPlane] {
        var rng = WorldRNG(kind: .monolith, variant: variant)
        let lv = lightVector(recipe.lightAngle)
        let concreteMid = mix(recipe.tone, over: base, recipe.toneAlpha)
        let concreteLit = mix(recipe.accent, over: concreteMid, recipe.accentAlpha)
        let concreteDark = mix(.black, over: base, 0.48)

        struct Slab {
            let cx, cy, sx, sy, sz: CGFloat
            let nearLayer: Bool
        }
        var slabs: [Slab] = []
        let count = 7
        for i in 0..<count {
            let col = CGFloat(i % 4)
            let row = CGFloat(i / 4)
            let cx = 0.16 + col * 0.23 + rng.signed(0.05)
            let cy = 0.22 + row * 0.40 + rng.signed(0.08)
            slabs.append(
                Slab(
                    cx: cx, cy: cy,
                    sx: rng.range(0.065, 0.135),
                    sy: rng.range(0.055, 0.115),
                    sz: rng.range(0.10, 0.26),
                    nearLayer: i >= count - 2))
        }
        // Painter's order from back (higher y) to front (lower y)
        slabs.sort { $0.cy > $1.cy }

        func drawSlab(_ c: CGContext, _ s: Slab, fw: CGFloat, fh: CGFloat, arrisAlpha: CGFloat) {
            // Isometric basis vectors
            let ix = CGPoint(x: fw * 0.866, y: -fh * 0.42)
            let iy = CGPoint(x: -fw * 0.866, y: -fh * 0.42)
            let origin = CGPoint(x: s.cx * fw, y: s.cy * fh)
            let hUp = s.sz * fh

            let b0 = origin
            let bR = CGPoint(x: origin.x + ix.x * s.sx, y: origin.y + ix.y * s.sx)
            let bF = CGPoint(x: bR.x + iy.x * s.sy, y: bR.y + iy.y * s.sy)
            let bL = CGPoint(x: origin.x + iy.x * s.sy, y: origin.y + iy.y * s.sy)

            let t0 = CGPoint(x: b0.x, y: b0.y + hUp)
            let tR = CGPoint(x: bR.x, y: bR.y + hUp)
            let tF = CGPoint(x: bF.x, y: bF.y + hUp)
            let tL = CGPoint(x: bL.x, y: bL.y + hUp)

            // Long raking architectural shadow cast strictly opposite lightAngle
            let shLen = hUp * 1.55
            let shVec = CGPoint(x: -lv.x * shLen, y: -lv.y * shLen * 0.62)
            let shadowPoly = CGMutablePath()
            shadowPoly.move(to: bL)
            shadowPoly.addLine(to: bF)
            shadowPoly.addLine(to: bR)
            shadowPoly.addLine(to: CGPoint(x: bR.x + shVec.x, y: bR.y + shVec.y))
            shadowPoly.addLine(to: CGPoint(x: bF.x + shVec.x, y: bF.y + shVec.y))
            shadowPoly.addLine(to: CGPoint(x: bL.x + shVec.x, y: bL.y + shVec.y))
            shadowPoly.closeSubpath()
            c.setFillColor(NSColor(white: 0, alpha: 0.44).cgColor)
            c.addPath(shadowPoly)
            c.fillPath()

            // Directional face shading from lightVector dot product
            let leftDot = max(0, -0.75 * lv.x - 0.35 * lv.y)
            let rightDot = max(0, 0.75 * lv.x - 0.35 * lv.y)
            let leftColor = mix(concreteLit, over: concreteDark, 0.22 + 0.72 * leftDot)
            let rightColor = mix(concreteLit, over: concreteDark, 0.22 + 0.72 * rightDot)
            let topColor = mix(concreteLit, over: concreteMid, 0.65)

            func fillQuad(_ a: CGPoint, _ b: CGPoint, _ d: CGPoint, _ e: CGPoint, _ col: NSColor) {
                let p = CGMutablePath()
                p.move(to: a)
                p.addLine(to: b)
                p.addLine(to: d)
                p.addLine(to: e)
                p.closeSubpath()
                c.setFillColor(col.cgColor)
                c.addPath(p)
                c.fillPath()
            }

            fillQuad(bL, bF, tF, tL, leftColor)
            fillQuad(bF, bR, tR, tF, rightColor)
            fillQuad(t0, tR, tF, tL, topColor)

            // Crisp 1 px chamfered concrete arris rim highlight on sun-facing edges
            c.setStrokeColor(recipe.accent.withAlphaComponent(arrisAlpha).cgColor)
            c.setLineWidth(max(0.9, fw / 1150))
            c.move(to: tL)
            c.addLine(to: tF)
            c.addLine(to: tR)
            c.move(to: tF)
            c.addLine(to: bF)
            c.strokePath()
        }

        let far = makePlane(w, h, depth: -0.90) { c, fw, fh in
            c.setFillColor(base.cgColor)
            c.fill(CGRect(x: 0, y: 0, width: fw, height: fh))
            drawSoftGlow(
                c, center: CGPoint(x: fw * (0.5 + 0.38 * lv.x), y: fh * (0.5 + 0.38 * lv.y)),
                radiusX: fw * 0.75, radiusY: fh * 0.65, color: concreteMid, alpha: 0.85)
            // Board-formed architectural datum joint lines
            c.setStrokeColor(recipe.accent.withAlphaComponent(0.06).cgColor)
            c.setLineWidth(max(0.7, fw / 1300))
            for k in -4...8 {
                let off = CGFloat(k) * fw * 0.16
                c.move(to: CGPoint(x: off, y: 0))
                c.addLine(to: CGPoint(x: off + fw * 0.65, y: fh))
                c.strokePath()
            }
            grain(c, seed: 0x9C30_5B7A ^ salt)
        }

        let mid = makePlane(w, h, depth: -0.30) { c, fw, fh in
            for s in slabs where !s.nearLayer {
                drawSlab(c, s, fw: fw, fh: fh, arrisAlpha: 0.24)
            }
        }

        let near = makePlane(w, h, depth: 0.36) { c, fw, fh in
            for s in slabs where s.nearLayer {
                drawSlab(c, s, fw: fw, fh: fh, arrisAlpha: 0.32)
            }
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 10. PRISM: Refractive optical spectral caustics dispersed over deep velvet obsidian.
    private static func renderPrism(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int, salt: UInt32
    ) -> [ParallaxPlane] {
        var rng = WorldRNG(kind: .prism, variant: variant)
        let lv = lightVector(recipe.lightAngle)
        let sapphire = mix(recipe.tone, over: hex(0x18386E), 0.55)
        let cyanWave = mix(sapphire, over: hex(0x1EA4B8), 0.55)
        let amberWave = mix(recipe.accent, over: hex(0xD48A3B), 0.45)
        let coralWave = recipe.accent
        let spectrum = [sapphire, cyanWave, amberWave, coralWave]

        func drawCausticEnvelope(
            _ c: CGContext, fw: CGFloat, fh: CGFloat, anchor: CGPoint, ctrl1: CGPoint, ctrl2: CGPoint, end: CGPoint,
            spread: CGFloat, strength: CGFloat
        ) {
            c.saveGState()
            c.setBlendMode(.screen)
            let bands = 16
            for b in 0..<bands {
                let u = CGFloat(b) / CGFloat(bands - 1)
                let colIdx = min(spectrum.count - 2, Int(u * CGFloat(spectrum.count - 1)))
                let frac = u * CGFloat(spectrum.count - 1) - CGFloat(colIdx)
                let bandColor = mix(spectrum[colIdx + 1], over: spectrum[colIdx], frac)
                // Tight cusp edge at u = 0 fanning outward by chromatic dispersion (u^1.5)
                let disp = pow(u, 1.45) * spread
                let normal = CGPoint(x: -lv.y, y: lv.x)

                let ribbon = CGMutablePath()
                let p0 = anchor
                let c1a = CGPoint(x: ctrl1.x + normal.x * disp * 0.6, y: ctrl1.y + normal.y * disp * 0.6)
                let c2a = CGPoint(x: ctrl2.x + normal.x * disp * 1.1, y: ctrl2.y + normal.y * disp * 1.1)
                let p1 = CGPoint(x: end.x + normal.x * disp * 0.8, y: end.y + normal.y * disp * 0.8)

                let nextDisp = pow(min(1, u + 0.14), 1.45) * spread
                let c2b = CGPoint(x: ctrl2.x + normal.x * nextDisp * 1.1, y: ctrl2.y + normal.y * nextDisp * 1.1)
                let c1b = CGPoint(x: ctrl1.x + normal.x * nextDisp * 0.6, y: ctrl1.y + normal.y * nextDisp * 0.6)

                ribbon.move(to: p0)
                ribbon.addCurve(to: p1, control1: c1a, control2: c2a)
                ribbon.addCurve(to: p0, control1: c2b, control2: c1b)
                ribbon.closeSubpath()

                let cuspBoost = (1 - u) * (1 - u)
                let alpha = min(0.24, recipe.accentAlpha * strength * (0.28 + 0.65 * cuspBoost))
                c.setFillColor(bandColor.withAlphaComponent(alpha).cgColor)
                c.addPath(ribbon)
                c.fillPath()
            }

            // Razor optical caustic cusp edge where wavefronts focus
            let cusp = CGMutablePath()
            cusp.move(to: anchor)
            cusp.addCurve(to: end, control1: ctrl1, control2: ctrl2)
            c.setStrokeColor(mix(.white, over: cyanWave, 0.45).withAlphaComponent(0.46 * strength).cgColor)
            c.setLineWidth(max(1.1, fw / 900))
            c.addPath(cusp)
            c.strokePath()
            c.restoreGState()
        }

        let a1 = CGPoint(x: rng.range(-0.08, 0.16), y: rng.range(0.15, 0.45))
        let c11 = CGPoint(x: rng.range(0.25, 0.50), y: rng.range(0.55, 0.88))
        let c12 = CGPoint(x: rng.range(0.55, 0.80), y: rng.range(0.15, 0.48))
        let e1 = CGPoint(x: rng.range(0.86, 1.08), y: rng.range(0.52, 0.86))

        let a2 = CGPoint(x: rng.range(0.05, 0.28), y: rng.range(0.62, 0.90))
        let c21 = CGPoint(x: rng.range(0.35, 0.62), y: rng.range(0.12, 0.42))
        let c22 = CGPoint(x: rng.range(0.62, 0.88), y: rng.range(0.55, 0.85))
        let e2 = CGPoint(x: rng.range(0.82, 1.06), y: rng.range(0.14, 0.44))

        let far = makePlane(w, h, depth: -0.92) { c, fw, fh in
            c.setFillColor(base.cgColor)
            c.fill(CGRect(x: 0, y: 0, width: fw, height: fh))
            drawSoftGlow(
                c, center: CGPoint(x: fw * (0.5 + 0.3 * lv.x), y: fh * (0.5 + 0.3 * lv.y)),
                radiusX: fw * 0.62, radiusY: fh * 0.48,
                color: mix(recipe.tone, over: base, recipe.toneAlpha), alpha: 0.82)
            grain(c, seed: 0xAA17_3E5D ^ salt)
        }

        let mid = makePlane(w, h, depth: -0.30) { c, fw, fh in
            drawCausticEnvelope(
                c, fw: fw, fh: fh,
                anchor: CGPoint(x: a1.x * fw, y: a1.y * fh),
                ctrl1: CGPoint(x: c11.x * fw, y: c11.y * fh),
                ctrl2: CGPoint(x: c12.x * fw, y: c12.y * fh),
                end: CGPoint(x: e1.x * fw, y: e1.y * fh),
                spread: min(fw, fh) * 0.26, strength: 1.0)
        }

        let near = makePlane(w, h, depth: 0.40) { c, fw, fh in
            drawCausticEnvelope(
                c, fw: fw, fh: fh,
                anchor: CGPoint(x: a2.x * fw, y: a2.y * fh),
                ctrl1: CGPoint(x: c21.x * fw, y: c21.y * fh),
                ctrl2: CGPoint(x: c22.x * fw, y: c22.y * fh),
                end: CGPoint(x: e2.x * fw, y: e2.y * fh),
                spread: min(fw, fh) * 0.18, strength: 0.78)
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 11. MATCHA (Light): Kyoto stone-ground celadon wash & warm kozo mulberry washi fiber texture.
    private static func renderMatcha(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int
    ) -> [ParallaxPlane] {
        let lv = lightVector(recipe.lightAngle)
        let celadonLight = mix(recipe.tone, over: base, recipe.toneAlpha)
        let sageFiber = mix(recipe.accent, over: base, recipe.accentAlpha)

        let tileKey = "matcha|v\(variant)|\(hexText(base))|\(hexText(recipe.tone))|\(hexText(recipe.accent))"
        let kozoTile = cachedMicroTile(for: tileKey) {
            let side = 256
            guard let tc = context(side, side) else { return nil }
            var rng = WorldRNG(kind: .matcha, variant: variant)
            // Horizontal sugeta bamboo mould laid lines
            let deepSage = mix(recipe.accent, over: hex(0x6D966A), 0.42)
            tc.setFillColor(deepSage.withAlphaComponent(0.11).cgColor)
            for y in stride(from: 0, to: side, by: 7) {
                tc.fill(CGRect(x: 0, y: y, width: side, height: 1))
            }
            // Curved organic kozo mulberry fibers wrapped across all 4 tile edges so seams vanish
            tc.setLineCap(.round)
            let kozoIvory = NSColor(srgbRed: 1.0, green: 0.995, blue: 0.97, alpha: 0.78)
            for i in 0..<105 {
                let x = rng.unit() * CGFloat(side)
                let y = rng.unit() * CGFloat(side)
                let a = rng.range(0, .pi * 2)
                let len = rng.range(14, 38)
                let bend = rng.signed(10)
                let col = i % 2 == 0 ? deepSage.withAlphaComponent(0.24) : kozoIvory
                tc.setStrokeColor(col.cgColor)
                tc.setLineWidth(rng.range(0.75, 1.45))
                for ox in [-side, 0, side] {
                    for oy in [-side, 0, side] {
                        let p0 = CGPoint(x: x + CGFloat(ox), y: y + CGFloat(oy))
                        let p1 = CGPoint(x: p0.x + cos(a) * len, y: p0.y + sin(a) * len)
                        guard
                            max(p0.x, p1.x) >= -12, min(p0.x, p1.x) <= CGFloat(side + 12),
                            max(p0.y, p1.y) >= -12, min(p0.y, p1.y) <= CGFloat(side + 12)
                        else { continue }
                        let ctrl = CGPoint(
                            x: (p0.x + p1.x) * 0.5 - sin(a) * bend,
                            y: (p0.y + p1.y) * 0.5 + cos(a) * bend)
                        tc.move(to: p0)
                        tc.addQuadCurve(to: p1, control: ctrl)
                        tc.strokePath()
                    }
                }
            }
            return tc.makeImage()
        }

        let far = makePlane(w, h, depth: -0.80) { c, fw, fh in
            c.setFillColor(base.cgColor)
            c.fill(CGRect(x: 0, y: 0, width: fw, height: fh))
            drawSoftGlow(
                c, center: CGPoint(x: fw * (0.5 + 0.34 * lv.x), y: fh * (0.5 + 0.34 * lv.y)),
                radiusX: fw * 0.80, radiusY: fh * 0.75, color: celadonLight, alpha: 0.92)
        }

        let mid = makePlane(w, h, depth: -0.18) { c, fw, fh in
            if let kozoTile {
                let tileSpan = max(128, min(fw, fh) * 0.28).rounded()
                c.draw(kozoTile, in: CGRect(x: 0, y: 0, width: tileSpan, height: tileSpan), byTiling: true)
            }
            // Whisper-light stone-mill concentric chasen arcs
            var rng = WorldRNG(kind: .matcha, variant: variant)
            let cx = fw * (0.5 + rng.signed(0.22))
            let cy = fh * (0.5 + rng.signed(0.22))
            let arcColor = mix(recipe.accent, over: hex(0x6D966A), 0.38)
            c.setStrokeColor(arcColor.withAlphaComponent(0.22).cgColor)
            c.setLineWidth(max(1.0, fw / 850))
            for r in 1...8 {
                let rad = min(fw, fh) * (0.10 + CGFloat(r) * 0.082)
                c.addArc(
                    center: CGPoint(x: cx, y: cy), radius: rad,
                    startAngle: rng.range(0, .pi), endAngle: rng.range(.pi * 1.1, .pi * 1.9), clockwise: false)
                c.strokePath()
            }
        }

        let near = makePlane(w, h, depth: 0.26) { c, fw, fh in
            // Gentle Kyoto shoji daylight wash + subtle dappled sage shadow at the opposite edge
            drawSoftGlow(
                c, center: CGPoint(x: fw * (0.5 - 0.38 * lv.x), y: fh * (0.5 - 0.38 * lv.y)),
                radiusX: fw * 0.48, radiusY: fh * 0.40, color: sageFiber, alpha: 0.42)
        }

        return [far, mid, near].compactMap { $0 }
    }

    // 12. LIMESTONE (Light): Warm carved architectural travertine relief with soft studio raking light.
    private static func renderLimestone(
        base: NSColor, recipe: WorldRecipe, variant: Int, w: Int, h: Int
    ) -> [ParallaxPlane] {
        var rng = WorldRNG(kind: .limestone, variant: variant)
        let lv = lightVector(recipe.lightAngle)
        let stoneCrest = mix(recipe.tone, over: base, recipe.toneAlpha)
        let stoneVein = mix(recipe.accent, over: base, recipe.accentAlpha)

        let tileKey = "limestone|v\(variant)|\(hexText(base))|\(hexText(recipe.tone))|\(hexText(recipe.accent))"
        let poreTile = cachedMicroTile(for: tileKey) {
            let side = 256
            guard let tc = context(side, side) else { return nil }
            var prng = WorldRNG(kind: .limestone, variant: variant)
            let poreShadow = mix(recipe.accent, over: hex(0x9C9280), 0.45)
            // Natural elongated sedimentary travertine micro-vugs with upper shadow & lower studio rim light
            for _ in 0..<130 {
                let px = prng.unit() * CGFloat(side)
                let py = prng.unit() * CGFloat(side)
                let pw = prng.range(3.5, 14.0)
                let ph = prng.range(1.1, 2.5)
                for ox in [-side, 0, side] where px + CGFloat(ox) + pw >= 0 && px + CGFloat(ox) <= CGFloat(side) {
                    let rx = px + CGFloat(ox)
                    tc.setFillColor(poreShadow.withAlphaComponent(0.26).cgColor)
                    tc.fillEllipse(in: CGRect(x: rx, y: py, width: pw, height: ph))
                    tc.setFillColor(NSColor(white: 1, alpha: 0.72).cgColor)
                    tc.fillEllipse(in: CGRect(x: rx, y: py - 0.9, width: pw, height: ph * 0.7))
                }
            }
            return tc.makeImage()
        }

        let courses = 6 + (variant % 3)
        let coursePhases = (0..<courses).map { _ in rng.range(0, .pi * 2) }

        let far = makePlane(w, h, depth: -0.80) { c, fw, fh in
            c.setFillColor(base.cgColor)
            c.fill(CGRect(x: 0, y: 0, width: fw, height: fh))
            drawSoftGlow(
                c, center: CGPoint(x: fw * (0.5 + 0.38 * lv.x), y: fh * (0.5 + 0.38 * lv.y)),
                radiusX: fw * 0.82, radiusY: fh * 0.72, color: stoneCrest, alpha: 0.94)
        }

        let mid = makePlane(w, h, depth: -0.20) { c, fw, fh in
            if let poreTile {
                let tileSpan = max(128, min(fw, fh) * 0.28).rounded()
                c.draw(poreTile, in: CGRect(x: 0, y: 0, width: tileSpan, height: tileSpan), byTiling: true)
            }
            // Carved horizontal sedimentary bedding veins & stepped architectural travertine relief ledges
            let lw = max(1.05, fw / 950)
            let carvedShadow = mix(recipe.accent, over: hex(0x9C9280), 0.42)
            for (i, ph) in coursePhases.enumerated() {
                let baseY = (CGFloat(i) + 0.55) / CGFloat(courses) * fh
                let vein = CGMutablePath()
                let band = CGMutablePath()
                let steps = 36
                var rowPts: [CGPoint] = []
                for s in 0...steps {
                    let u = CGFloat(s) / CGFloat(steps)
                    let und = sin(u * 4.5 + ph) * fh * 0.014 + cos(u * 9.0 - ph) * fh * 0.005
                    let pt = CGPoint(x: u * fw, y: baseY + und)
                    rowPts.append(pt)
                    if s == 0 { vein.move(to: pt) } else { vein.addLine(to: pt) }
                }
                if i % 2 == 0, let f = rowPts.first {
                    band.move(to: f)
                    for p in rowPts.dropFirst() { band.addLine(to: p) }
                    for p in rowPts.reversed() { band.addLine(to: CGPoint(x: p.x, y: p.y + fh * 0.055)) }
                    band.closeSubpath()
                    c.setFillColor(stoneVein.withAlphaComponent(0.32).cgColor)
                    c.addPath(band)
                    c.fillPath()
                }

                // Raking carved stone shadow on the lee side of the relief step
                c.saveGState()
                c.translateBy(x: -lv.x * lw * 0.9, y: -lv.y * lw * 1.3)
                c.setStrokeColor(carvedShadow.withAlphaComponent(0.34).cgColor)
                c.setLineWidth(lw * 1.7)
                c.addPath(vein)
                c.strokePath()
                c.restoreGState()

                // Crisp studio catchlight on the lit stone arris
                c.setStrokeColor(NSColor(white: 1, alpha: 0.86).cgColor)
                c.setLineWidth(lw * 1.05)
                c.addPath(vein)
                c.strokePath()
            }
        }

        let near = makePlane(w, h, depth: 0.26) { c, fw, fh in
            // Soft oblique studio skylight louver wash gliding over the carved stone face
            c.saveGState()
            let angle = atan2(lv.x, lv.y)
            c.translateBy(x: fw * 0.5, y: fh * 0.5)
            c.rotate(by: -angle * 0.4)
            for i in -1...1 {
                let cx = CGFloat(i) * fw * 0.36
                drawSoftGlow(
                    c, center: CGPoint(x: cx, y: 0),
                    radiusX: fw * 0.16, radiusY: fh * 0.75,
                    color: i == 0 ? stoneCrest : stoneVein,
                    alpha: i == 0 ? 0.45 : 0.32)
            }
            c.restoreGState()
        }

        return [far, mid, near].compactMap { $0 }
    }
}

// Halftone's spreads (applyTheme): the layers with the new pictures while they spread, the newest last and on top.
// ponytail: file-wide, as there is one canvas; move them to CanvasView's stored state if a second canvas ever comes.
private var spreads: [CALayer] = []
private var inkLook = ("", false, false)  // inkLook: what paintInk last painted for (theme, contrast, solid glass)
private weak var bgHookOwner: CanvasView?
private var bgSettingsObserver: NSObjectProtocol?
private var bgPointerMonitor: Any?
private var worldPlanesReady: (key: String, planes: [Backgrounds.ParallaxPlane])?

extension CanvasView {
    /// Built once in init. Under the world: base colour, the light (two gradients, see layoutDepth) or a
    /// picture or multi-plane 3D parallax layers or a texture's tiles, Glass's dim, the grid, the vignette.
    /// One group fixed to the window, so a theme change is one pour or crossfade of it.
    func makeBackground() {
        let still = Chrome.still("position", "bounds", "contents", "opacity", "hidden", "transform")
        bg.frame = bounds
        bg.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        bg.actions = still
        for l in [wideGlow, glow, backdrop, texHost, dim, gridHost, vignette] {
            l.frame = bounds
            l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            l.actions = still
            bg.addSublayer(l)
        }
        Backgrounds.registerPrimaryParallaxHost(backdrop)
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
        installBackgroundHooks()
    }

    /// Connects customization settings ("bgVariant", "bgParallax", "bgLightAngle") and zero-idle-CPU event-driven
    /// pointer parallax without polling or touching sibling files. Re-registers if a previous owner deallocated.
    private func installBackgroundHooks() {
        if bgHookOwner !== self {
            if let old = bgSettingsObserver {
                NotificationCenter.default.removeObserver(old)
                bgSettingsObserver = nil
            }
            if let old = bgPointerMonitor {
                NSEvent.removeMonitor(old)
                bgPointerMonitor = nil
            }
            bgHookOwner = self
        }
        if bgSettingsObserver == nil {
            bgSettingsObserver = NotificationCenter.default.addObserver(
                forName: Settings.changed, object: nil, queue: .main
            ) { [weak self] note in
                guard let self, let key = note.userInfo?["key"] as? String else { return }
                if key == "bgVariant" || key == "bgLightAngle" || key == "lightAngle" {
                    self.applyTheme(animated: true)
                } else if key == "bgParallax" {
                    self.layoutDepth()
                }
            }
        }
        if bgPointerMonitor == nil {
            bgPointerMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            ) { [weak self] event in
                if let self, !calm, self.inside == nil, self.modal == nil,
                    self.window?.isVisible == true, event.window === self.window,
                    Settings.shared.bool(.depth), Backgrounds.hasParallaxPlanes(in: self.backdrop)
                {
                    let pt = self.convert(event.locationInWindow, from: nil)
                    let strength = Backgrounds.parallaxSetting(Settings.shared)
                    Backgrounds.applyParallax(
                        in: self.backdrop, cameraOffset: self.cam.offset, scale: self.cam.scale,
                        pointer: pt, intensity: strength, calm: calm)
                }
                return event
            }
        }
    }

    /// Puts the chosen theme on: background, multi-plane 3D worlds, grid and ink. A bitmap or multi-plane theme is
    /// pre-baked off the main thread on Backgrounds.queue first; the old background stays until it is ready.
    func applyTheme(animated: Bool = true) {
        let s = Settings.shared
        let chosen = s.theme
        let tint = s.string(Settings.tintKey(chosen))
        // Reduce Transparency: Glass falls back to Graphite
        var th = chosen.name == "Glass" && solidMaterials ? Theme.named("Graphite") : chosen
        let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let variant = Backgrounds.variantSetting(s)
        let lightAngle = Backgrounds.lightAngleSetting(s, for: th)

        if th.bitmap {
            let at = th.name == "Halftone" ? s.halftoneAt : .zero
            let cell = s.halftoneCell
            let size = bounds.size
            let key: String
            if th.texture != nil {
                key = "\(th.name) \(tint)"
            } else if th.multiPlane {
                key =
                    "\(th.name) \(tint) v\(variant) a\(Int(lightAngle.rounded())) \(Int(size.width))x\(Int(size.height))"
            } else {
                let vTag = variant == 0 ? "" : " v\(variant)"
                key =
                    "\(th.name) \(tint)\(vTag) \(Int(size.width))x\(Int(size.height))"
                    + (th.name == "Halftone" ? " \(cell) @\(Int(backing))x \(at.x),\(at.y)" : "")
            }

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
                    if t.multiPlane {
                        let layers = Backgrounds.planes(
                            t, size: size, variant: variant, lightAngle: lightAngle, scale: min(backing, 2))
                        let ms = Int((CACurrentMediaTime() - t0) * 1000)
                        DispatchQueue.main.async {
                            guard let self, self.picWanted == key else { return }
                            let desc =
                                layers.first.map { "\($0.image.width)x\($0.image.height) px x\(layers.count)" }
                                ?? "not made"
                            log("theme: \(t.name) 3D planes \(desc) in \(ms) ms off the main thread")
                            worldPlanesReady = (key, layers)
                            self.picKey = key
                            self.picture = layers.first?.image
                            self.applyTheme(animated: animated)
                        }
                    } else {
                        let img = Backgrounds.backdrop(
                            t, size: size, shoot: shoot, at: at, cell: cell,
                            scale: t.name == "Halftone" ? backing : 1,
                            variant: variant, lightAngle: lightAngle)
                        let ms = Int((CACurrentMediaTime() - t0) * 1000)
                        let why = Backgrounds.why
                        DispatchQueue.main.async {
                            guard let self, self.picWanted == key else { return }
                            log(
                                "theme: \(t.name) background \(img.map { "\($0.width)x\($0.height) px" } ?? "not made") in \(ms) ms off the main thread"
                                    + (img == nil ? "; \(why): Graphite's background instead" : ""))
                            worldPlanesReady = nil
                            self.picKey = key
                            self.picture = img
                            if t.name == "Glass" {
                                Settings.shared.glassNote = img == nil ? Copy.Pref.glassFallback : ""
                            }
                            self.applyTheme(animated: animated)
                        }
                    }
                }
                return
            }
            if picture == nil { th = Theme.named("Graphite") }  // Glass without a readable desktop picture
        }

        let style = s.gridStyle
        let look =
            "\(th.name) \(style) \(s.string(.gradient)) \(tint) v\(variant) a\(Int(lightAngle.rounded())) \(picKey ?? "")"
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
        } else if moved {
            // The new light spreads from the click as a circle over the old picture (Tokens.lightSpread), cell-sharp.
            let f = CALayer()
            f.frame = backdrop.frame
            f.contents = picture
            f.contentsScale = backing
            f.magnificationFilter = .linear
            f.minificationFilter = .trilinear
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
            spreads.append(f)
            DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.lightSpread) { [weak self] in self?.endSpread(f) }
        } else if animated, let shown = shownLook, look != shownLook {
            // A new theme pours in from the swatch you clicked (signature move 1); a new grid, variant or depth,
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
        vignette.isHidden = !s.bool(.depth) || calm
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

        if th.multiPlane, let ready = worldPlanesReady, ready.key == picKey, !ready.planes.isEmpty {
            Backgrounds.attachParallaxPlanes(
                ready.planes, in: backdrop, bounds: bounds, backingScale: backing,
                parallaxStrength: th.parallaxStrength)
        } else {
            Backgrounds.detachParallaxPlanes(from: backdrop)
            if spreads.isEmpty { backdrop.contents = th.bitmap && th.texture == nil ? picture : nil }
            backdrop.contentsScale = th.name == "Halftone" ? backing : 1
            backdrop.magnificationFilter = .linear
            backdrop.minificationFilter = th.name == "Halftone" ? .trilinear : .linear
        }

        putTexture(th)
        dim.isHidden = th.name != "Glass"
        // Black at 0.45 turns a light theme's corners grey, like dirt on the page. Light themes get a weak
        // warm-neutral edge tint instead.
        let edge = th.light ? hex(0x8C7650, 0.10) : NSColor(white: 0, alpha: 0.45)
        vignette.colors = [edge.withAlphaComponent(0).cgColor, edge.withAlphaComponent(0).cgColor, edge.cgColor]
        let g = (style: style, color: th.gridColor, minor: th.minor, major: th.major)
        if gridLook != g {
            gridLook = g
            gridPictures = [:]
            gridStep = -1
            gridP = -1
        }
        gridRows.isHidden = style == .off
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
    /// corner in 360 ms. Clones multi-plane 3D sublayers too so pouring between 3D worlds preserves full depth.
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
            } else if l === backdrop, let planes = l.sublayers, !planes.isEmpty {
                c = CALayer()
                c.masksToBounds = true
                for pl in planes {
                    let copy = CALayer()
                    // Copy bounds, position, and anchorPoint before transform so CALayer.frame stays exact when
                    // an active parallax transform is present.
                    copy.bounds = pl.bounds
                    copy.position = pl.position
                    copy.anchorPoint = pl.anchorPoint
                    copy.contents = pl.contents
                    copy.contentsScale = pl.contentsScale
                    copy.opacity = pl.opacity
                    copy.transform = pl.transform
                    copy.magnificationFilter = pl.magnificationFilter
                    copy.minificationFilter = pl.minificationFilter
                    c.addSublayer(copy)
                }
            } else if let g = l as? CAGradientLayer {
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
        Settings.shared.set(.halftoneAt, "\(p.x / bounds.width),\(1 - p.y / bounds.height)")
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
        guard Settings.shared.bool(.ripple), !calm, !gridRows.isHidden, let cell = gridPictures[gridStep],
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
                height: out / R.radius)
            ring.addEllipse(in: l.bounds)
            if i > 0 { ring.addEllipse(in: l.bounds.insetBy(dx: w, dy: w)) }
            m.path = ring
            m.fillRule = .evenOdd
            l.mask = m
            l.shouldRasterize = true
            // the masked ring is drawn once; each frame of its move is then one composite, not a masked pass
            l.rasterizationScale = k
            // A scale about the click: this ring's outer edge goes out by R.push points, less the
            // farther out (0 at the last ring), and never by more than R.stretch of its radius.
            let push = min(R.push * (1 - CGFloat(i) / CGFloat(R.rings - 1)), R.stretch * out) / out
            let a = CAKeyframeAnimation(keyPath: "transform.scale")
            let inOut = CAMediaTimingFunction(name: .easeInEaseOut)
            a.values = [1, 1 + push, 1 - push * 0.35, 1]
            a.keyTimes = [0, 0.3, 0.68, 1]
            a.timingFunctions = [inOut, inOut, easeOut]
            a.duration = R.ring
            a.beginTime = now + Double(i) * R.gap
            l.add(a, forKey: "ripple")
            host.addSublayer(l)
        }
        let hole = CAShapeLayer()
        let h = CGMutablePath()
        h.addRect(bounds)
        h.addEllipse(in: CGRect(x: p.x - R.radius, y: p.y - R.radius, width: 2 * R.radius, height: 2 * R.radius))
        hole.path = h
        hole.fillRule = .evenOdd
        gridHost.mask = hole
        bg.insertSublayer(host, above: gridHost)
        rippleHost = host
        rippleCam = cam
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

    /// The theme's ink on the app's own text and icons: name strips, HUD, toolbar, map. Light themes switch the
    /// window's glass and menus to `.aqua`.
    func paintInk(_ th: Theme) {
        ink = th.ink
        shadowRest = th.shadow
        shadowLift = th.light ? 0.4 : 1  // Paper/Matcha/Limestone: soft shadow. Void: no shadow
        // every theme has a hairline edge (Theme.edge); Increase Contrast lifts it
        tileEdge = highContrast ? max(th.edge, 0.3) : th.edge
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
        for t in loaders { t.label.foregroundColor = th.ink(Tokens.inkSecondary).cgColor }
        repaintMarks()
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
            if let content { machine(content, th, system: system) }
            for case let b as Press in content?.subviews ?? [] where b.image != nil {
                b.contentTintColor = th.ink(Tokens.inkPrimary)
                b.hoverInk = th.ink
            }
        }
        paintLock()
        paintZen(th)
        mini?.paintPipBar(th)
        if let b = playBar {
            playBar = nil
            b.removeFromSuperview()
            layoutPlay()
        }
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
        let i = min(7, max(0, Int(log2(p / 20) * 8)))
        if i != gridStep {
            gridStep = i
            if gridPictures[i] == nil {
                let q = 20 * pow(2, (CGFloat(i) + 0.5) / 8)
                let u = (q - 20) / 20
                let n = Int((16 * q).rounded())
                let k = CGFloat(n) / (8 * q)
                let g = gridLook
                let rank = { (a: Int) in a % 8 == 0 ? 3 : a % 4 == 0 ? 2 : a % 2 == 0 ? 1 : 0 }
                if let c = Backgrounds.context(n, n) {
                    if g.style == .lines {
                        for a in 0..<8 {
                            c.setFillColor(
                                g.color.withAlphaComponent(gridAlpha(rank(a), u, minor: g.minor, major: g.major))
                                    .cgColor)
                            c.fill(CGRect(x: CGFloat(a) * q * k, y: 0, width: 1, height: CGFloat(n)))
                            c.fill(CGRect(x: 0, y: CGFloat(a) * q * k, width: CGFloat(n), height: 1))
                        }
                    } else {
                        for a in 0...8 {
                            for b in 0...8 {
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
        }
        gridRows.position = CGPoint(x: start(cam.offset.x), y: start(cam.offset.y))
    }

    /// Per frame, in apply()'s transaction: the vignette grows as you zoom out (0 at 100%, full at 20%), Glass's dim
    /// deepens as you zoom in (0.20 to 0.50), radial lamps pull back, and multi-plane 3D worlds update their
    /// pre-baked plane CATransform3D matrices with zero bitmap allocation.
    func layoutDepth() {
        let u = Float(min(max(log(cam.scale / 0.2) / log(5), 0), 1))  // 0 at 20% zoom, 1 at 100%
        if !vignette.isHidden, abs(vignette.opacity - (1 - u)) > 0.004 { vignette.opacity = 1 - u }
        if !wideGlow.isHidden, abs(glow.opacity - u) > 0.004 { glow.opacity = u }
        if !dim.isHidden, abs(dim.opacity - (0.2 + 0.3 * u)) > 0.004 { dim.opacity = 0.2 + 0.3 * u }

        if Backgrounds.hasParallaxPlanes(in: backdrop) {
            let s = Settings.shared
            let depthOn = s.bool(.depth) && !calm
            let ptr = window != nil && bounds.width > 1 ? viewPoint(seenAt) : CGPoint(x: 0.5, y: 0.5)
            let strength = depthOn ? Backgrounds.parallaxSetting(s) : 0
            Backgrounds.applyParallax(
                in: backdrop, cameraOffset: cam.offset, scale: cam.scale,
                pointer: ptr, intensity: strength, calm: !depthOn)
        }
    }

    /// Depth on a jump (Tokens.Flight): on a long flight the other tiles fade to 0.72 and back from 95% of the
    /// way (tick). Additive render-server animations, so a hidden name strip stays hidden.
    func depthDip(except t: Tile) {
        guard Settings.shared.bool(.depth), !calm, fly?.long == true || dipped else { return }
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
        settled = false
        playBar?.place()
        layoutToolbar()
        if pickBar != nil { layoutPickBar() }
        lens.bounds = bounds
        lens.position = CGPoint(x: bounds.midX, y: bounds.midY)
        guard bg.superlayer != nil else { return }
        endRipple()
        gridP = -1
        layoutGrid()
        if Backgrounds.hasParallaxPlanes(in: backdrop) {
            Backgrounds.resizeParallaxPlanes(in: backdrop, bounds: bounds)
        }
        if Settings.shared.theme.texture != nil { putTexture(Settings.shared.theme) }
        if !inLiveResize, Settings.shared.theme.bitmap, !systemAsleep, !lidClosed(),
            !stageIDs.contains(CGMainDisplayID())
        {
            applyTheme(animated: false)
        }
    }
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if Settings.shared.theme.bitmap, !systemAsleep, !lidClosed(), !stageIDs.contains(CGMainDisplayID()) {
            applyTheme(animated: false)
        }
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
}

#if HOOKS
    func worldsCheck() {
        // 1. All 24 themes, unique names, categories, and light-theme classification.
        assert(Theme.all.count == 24, "24 handcrafted themes: got \(Theme.all.count)")
        let expectedNames = [
            "Graphite", "Blueprint", "Dusk", "Ember", "Tide", "Dawn",
            "Topo", "Wave", "Halftone", "Glass", "Void", "Paper",
            "Thar", "Yamuna", "Khadi", "Kolar", "Kintsugi", "Borealis",
            "Gridline", "Spiti", "Monolith", "Prism", "Matcha", "Limestone",
        ]
        assert(Theme.all.map(\.name) == expectedNames, "all 24 worlds present in canonical order")
        for cat in ThemeCategory.allCases {
            assert(!cat.displayName.isEmpty, "ThemeCategory.\(cat) has displayName")
            assert(Theme.all.contains { $0.category == cat }, "ThemeCategory.\(cat) is populated")
        }
        assert(
            Theme.all.filter(\.light).allSatisfy { $0.category == .light }
                && Theme.all.filter { $0.category == .light }.allSatisfy(\.light),
            "every light theme is categorized under .light and vice versa")

        // 2. Custom tint WCAG AA >= 4.5:1 enforcement across every colourable theme, including hostile white/black/yellow.
        let colourable = Theme.all.filter { !$0.colours.isEmpty }
        assert(colourable.count == 21, "21 of 24 themes expose custom colour wells (all except Dusk, Glass, Void)")
        for th in colourable {
            for probe in [hex(0xFFFFFF), hex(0x000000), hex(0xFFE600), hex(0x0033FF)] {
                let tinted = th.wearing(Array(repeating: probe, count: th.colours.count))
                let tertiary = Tokens.inks(light: tinted.light).tertiary
                for surface in tinted.surfaces {
                    let ratio = contrast(tinted.ink, tertiary, on: surface)
                    assert(ratio >= 4.5, "\(th.name) wearing \(hexText(probe)) dropped to \(ratio):1")
                }
            }
        }

        // 3. Deterministic variants (0...7), lightAngle response, 3-plane procedural output, and 2x Retina swatches.
        Backgrounds.clearCache()
        assert(Backgrounds.cachedBytes == 0, "clearCache empties LRU plane and micro-tile stores")

        let sampleSize = CGSize(width: 240, height: 150)
        for th in Theme.all where th.multiPlane {
            let planes0 = Backgrounds.planes(th, size: sampleSize, variant: 0)
            assert(planes0.count == 3, "\(th.name) renders 3 parallax planes (far, mid, near)")
            assert(
                planes0[0].depth < planes0[1].depth && planes0[1].depth < planes0[2].depth,
                "\(th.name) planes are ordered far -> mid -> near")
        }

        // Determinism: same variant produces identical bits; different variants (0...7) shift the world geometry.
        let thar = Theme.named("Thar")
        if let a0 = Backgrounds.backdrop(thar, size: sampleSize, variant: 0)?.dataProvider?.data as Data?,
            let b0 = Backgrounds.backdrop(thar, size: sampleSize, variant: 0)?.dataProvider?.data as Data?,
            let v3 = Backgrounds.backdrop(thar, size: sampleSize, variant: 3)?.dataProvider?.data as Data?,
            let v7 = Backgrounds.backdrop(thar, size: sampleSize, variant: 7)?.dataProvider?.data as Data?
        {
            assert(a0 == b0, "variant 0 is bit-for-bit deterministic")
            assert(a0 != v3 && v3 != v7 && a0 != v7, "variants 0, 3, and 7 produce distinct dune compositions")
        } else {
            assertionFailure("Thar backdrop images were not generated")
        }

        // Light angle shifts directional raking shadows on Monolith.
        let mono = Theme.named("Monolith")
        if let l45 = Backgrounds.backdrop(mono, size: sampleSize, variant: 1, lightAngle: 45)?.dataProvider?.data
            as Data?,
            let l225 = Backgrounds.backdrop(mono, size: sampleSize, variant: 1, lightAngle: 225)?.dataProvider?.data
                as Data?
        {
            assert(l45 != l225, "Monolith raking shadows respond to lightAngle")
        } else {
            assertionFailure("Monolith backdrop images were not generated")
        }

        // All 24 themes render crisp 300x200 2x Retina swatches.
        for th in Theme.all {
            let sw = Backgrounds.swatch(
                th, size: CGSize(width: 150, height: 100), scale: 2,
                gradient: .dusk, grid: th.gridStyle(nil), variant: 2)
            assert(sw != nil && sw?.width == 300 && sw?.height == 200, "\(th.name) 2x swatch is 300x200 px")
        }

        // LRU cache stays strictly within maxCacheBytes and clears cleanly on memory relief.
        assert(
            Backgrounds.cachedBytes > 0 && Backgrounds.cachedBytes <= Backgrounds.maxCacheBytes,
            "LRU cache tracks bytes within cap: \(Backgrounds.cachedBytes)")

        // 4. 3D Parallax CATransform3D invariants: m34 = -1/900, differential XY shift, tilt <= 2.5 deg, calm identity.
        let host = CALayer()
        host.bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let borealisPlanes = Backgrounds.planes(.named("Borealis"), size: sampleSize, variant: 0)
        Backgrounds.attachParallaxPlanes(borealisPlanes, in: host, bounds: host.bounds, parallaxStrength: 1.0)
        assert(host.sublayers?.count == 3, "attachParallaxPlanes installs 3 plane sublayers")

        Backgrounds.applyParallax(
            in: host,
            cameraOffset: CGPoint(x: 640, y: -420),
            scale: 0.85,
            pointer: CGPoint(x: 1.0, y: 0.0),
            intensity: 1.0,
            calm: false)
        let subs = host.sublayers!
        for sub in subs {
            assert(sub.animationKeys() == nil, "applyParallax disables implicit CAAnimations")
            assert(abs(sub.transform.m34 - (-1.0 / 900.0)) < 1e-6, "perspective m34 is -1/900")
            // Rotation matrix upper-left normal Z component cos(tiltX)*cos(tiltY) >= cos(2.5 deg)
            let totalTiltRad = acos(min(max(sub.transform.m33, -1), 1))
            let totalTiltDeg = totalTiltRad * 180 / .pi
            assert(totalTiltDeg <= 2.5001, "3D tilt \(totalTiltDeg) deg exceeds 2.5 deg ceiling")
        }
        assert(
            abs(subs[2].transform.m41) > abs(subs[1].transform.m41)
                && abs(subs[1].transform.m41) > abs(subs[0].transform.m41),
            "near plane shifts further than mid plane, and mid further than far plane")

        // Calm / Reduce Motion resets every plane immediately to CATransform3DIdentity.
        Backgrounds.applyParallax(
            in: host,
            cameraOffset: CGPoint(x: 640, y: -420),
            scale: 0.85,
            pointer: CGPoint(x: 1.0, y: 0.0),
            intensity: 1.0,
            calm: true)
        assert(subs.allSatisfy { CATransform3DIsIdentity($0.transform) }, "calm == true resets transforms to identity")

        // Frame budget check: 400 parallax updates must complete well within CI budget.
        let t0 = CACurrentMediaTime()
        for i in 0..<400 {
            let f = CGFloat(i)
            Backgrounds.applyParallax(
                in: host,
                cameraOffset: CGPoint(x: f * 3, y: -f * 2),
                scale: 0.5 + 0.001 * f,
                pointer: CGPoint(x: (i % 100) == 0 ? 0.2 : 0.7, y: 0.4),
                intensity: 0.75,
                calm: false)
        }
        let dtMs = (CACurrentMediaTime() - t0) * 1000
        assert(dtMs < 40.0, "400 applyParallax calls took \(dtMs) ms")

        Backgrounds.detachParallaxPlanes(from: host)
        assert((host.sublayers ?? []).isEmpty, "detachParallaxPlanes removes plane sublayers")
        Backgrounds.clearCache()
        assert(Backgrounds.cachedBytes == 0, "clearCache resets cachedBytes to 0")
    }
#endif
